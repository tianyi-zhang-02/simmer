"""Bench remote inventory and public model transfer. Runs via python3 -I -."""
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import stat
import sys
import tempfile
import time
import select
from urllib.parse import quote
from urllib.request import urlopen, Request
from urllib.error import HTTPError, URLError
from http.client import IncompleteRead
import ssl
import fcntl

HOME = Path.home()

class Pacer:
    """Pace payload bytes. A dedicated input pipe carries live bytes/second updates."""
    def __init__(self, mb, live=False):
        self.control = 0 if live else None
        self.pending = b''
        self.set_rate(int(mb)*1000000)

    def set_rate(self, rate):
        if not 0 <= rate <= 10000000000:
            raise ValueError('Invalid rate limit')
        self.rate = rate
        self.chunk = min(1048576,max(4096,rate//20)) if rate else 1048576
        self.deadline = time.monotonic()

    def poll(self, timeout):
        if self.control is None:
            if timeout>0:
                time.sleep(timeout)
            return False
        if not select.select([self.control],[],[],timeout)[0]:
            return False
        data = os.read(self.control,4096)
        if not data:
            raise InterruptedError('Controller disconnected')
        lines = (self.pending+data).split(b'\n')
        self.pending = lines.pop()
        if len(self.pending)>32:
            raise ValueError('Invalid control input')
        if lines:
            rate = int(lines[-1])
            if rate!=self.rate:
                self.set_rate(rate)
                return True
        return False

    def consume(self, size):
        self.poll(0)
        while self.rate and size>0:
            now = time.monotonic()
            delay = max(self.deadline-now,-0.05)+size/self.rate
            self.deadline = now+delay
            if delay<=0:
                return
            old = self.rate
            if not self.poll(delay):
                return
            size = min(size,max(0,delay-(time.monotonic()-now))*old)

def mounts():
    yield HOME, 'Linux home', HOME / 'Bench' / 'Models'
    seen = {HOME.stat().st_dev}
    if not Path("/proc/mounts").exists(): return
    for line in Path('/proc/mounts').read_text().splitlines():
        src, mount, kind = line.split()[:3]
        mount = Path(mount.replace(r'\040', ' '))
        if not (str(mount).startswith(('/mnt/', '/media/', '/run/media/', '/data/', '/work/')) or
                str(mount) in ('/data','/work','/scratch','/models')):
            continue
        if kind not in ('9p','drvfs','ext4','xfs','btrfs','zfs','exfat','fuseblk','ntfs3','vfat'):
            continue
        try:
            dev = mount.stat().st_dev
        except OSError:
            continue
        if dev in seen:
            continue
        seen.add(dev)
        windows = kind in ('9p','drvfs') and re.fullmatch('/mnt/[a-z]', str(mount))
        title = mount.name.upper() + ': (WSL)' if windows else str(mount)
        yield mount, title, mount / 'Bench' / 'Models'


def writable(dest):
    for path in [dest, *dest.parents]:
        if path.is_symlink():
            return False
    while not dest.exists():
        dest = dest.parent
    return dest.is_dir() and os.access(dest, os.W_OK | os.X_OK)


def drives():
    result = []
    for root, title, dest in mounts():
        try:
            usage = shutil.disk_usage(root)
            result.append(dict(name=title, root=str(root), cache=str(dest), total=usage.total,
                               free=usage.free, writable=writable(dest), device=str(root.stat().st_dev)))
        except OSError:
            continue
    return result


def paths(root):
    yield root / 'Bench' / 'Models', 'cache'
    yield root / 'llm-cache' / 'models', 'folder'
    yield root / 'models', 'folder'
    yield root / '.cache' / 'huggingface' / 'hub', 'cache'
    yield root / '.ollama' / 'models', 'ollama'
    if root == HOME:
        yield root / 'experiments', 'runs'
        if os.getenv('HF_HUB_CACHE') or os.getenv('HF_HOME'):
            yield Path(os.getenv('HF_HUB_CACHE') or os.path.join(os.getenv('HF_HOME'),'hub')), 'cache'
    if root == Path('/mnt/c'):
        # Match only this account, not other Windows profiles.
        for profile in (root / 'Users').glob('*'):
            if profile.name.replace(' ','').lower() == HOME.name.lower():
                yield profile / '.cache' / 'huggingface' / 'hub', 'cache'
                yield profile / '.ollama' / 'models', 'ollama'


def inventory():
    devices = drives()
    items, models, owners, sizes = [], [], {}, {}
    partial = False
    budget = 100000
    seen = set()
    for drive in devices:
        for root, kind in paths(Path(drive['root'])):
            if not root.is_dir() or root.is_symlink() or root.resolve() in seen:
                continue
            seen.add(root.resolve())
            try:
                children = sorted(root.iterdir())
            except OSError:
                partial = True
                continue
            for folder in children:
                if budget <= 0:
                    partial = True
                    break
                if folder.is_symlink() or not folder.is_dir() or folder.name.startswith('.'):
                    continue
                name = folder.name
                repo = kind == 'cache' and name.startswith('models--')
                record = dict(path=str(folder), name=name[8:].replace('--','/') if repo else name,
                              source='Hugging Face' if repo else 'Folder', bytes=0, shared=0,
                              hasWeights=False, missing=[], drive=drive['root'])
                count = allocated = 0
                def account(path, label, weight):
                    try:
                        real = path.resolve(strict=True)
                        if root.resolve() not in real.parents or not real.is_file():
                            raise ValueError()
                        info = real.stat()
                        if weight and not info.st_size:
                            raise ValueError()
                    except (OSError, RuntimeError, ValueError):
                        record['missing'].append(label)
                        return
                    key = (info.st_dev,info.st_ino)
                    owners.setdefault(key,set()).add(record['path'])
                    sizes[key] = info.st_blocks * 512
                    record['hasWeights'] |= weight

                def failed(_):
                    nonlocal partial
                    partial = True
                for base, dirs, files in os.walk(folder, onerror=failed):
                    dirs[:] = [d for d in dirs if d != '.git' and not (Path(base)/d).is_symlink()]
                    budget -= len(dirs) + len(files) + 1
                    if budget < 0:
                        partial = True
                        break
                    for filename in files:
                        file = Path(base)/filename
                        try:
                            meta = file.lstat()
                            if stat.S_ISREG(meta.st_mode):
                                allocated += meta.st_blocks * 512
                                count += 1
                            if kind == 'ollama' and name == 'manifests' and meta.st_size < 262144 and not file.is_symlink():
                                obj = json.loads(file.read_text())
                                tag = file.parent.name + ':' + file.name
                                record = dict(path=str(file),name=tag,source='Ollama',bytes=0,shared=0,
                                              hasWeights=False,missing=[],drive=drive['root'])
                                for layer in obj['layers'] + [obj['config']]:
                                    digest = layer['digest']
                                    if re.fullmatch(r'sha256:[0-9a-f]{64}', digest):
                                        account(root/'blobs'/digest.replace(':','-'),digest,layer.get('mediaType','').endswith('.model'))
                                models.append(record)
                            if kind not in ('cache','folder'):
                                continue
                            rel = file.relative_to(folder)
                            if repo and rel.parts[0] != 'snapshots':
                                continue
                            if not repo and rel.parts[0].startswith('.'):
                                continue
                            weight = file.suffix.lower() in ('.safetensors','.bin','.gguf','.pt','.pth','.onnx','.ckpt')
                            account(file,str(rel),weight)
                            if filename.endswith('.index.json') and root.resolve() in file.resolve().parents and file.stat().st_size < 4000000:
                                for part in set(json.loads(file.read_text()).get('weight_map',{}).values()):
                                    if '/' not in part and not (file.parent/part).is_file():
                                        record['missing'].append(part)
                        except (OSError, ValueError, KeyError, TypeError, RuntimeError):
                            partial = True
                items.append(dict(path=str(folder),drive=drive['root'],bytes=allocated,files=count))
                if repo or (kind in ('cache','folder') and (record['hasWeights'] or record['missing'])):
                    record['missing'] = sorted(set(record['missing']))[:100]
                    models.append(record)
    lookup = {row['path']: row for row in models}
    shared = 0
    for key, refs in owners.items():
        if len(refs)>1:
            shared += sizes[key]
        for path in refs:
            if path in lookup:
                lookup[path]['shared' if len(refs)>1 else 'bytes'] += sizes[key]
    return dict(drives=devices,items=sorted(items,key=lambda i:-i['bytes']),entries=models,
                sharedBytes=shared,partial=partial)


def fetch(req, opener=urlopen):
    target = next((d for d in drives() if d['cache']==req['cache'] and d['device']==req['device'] and d['writable']),None)
    if not target:
        raise ValueError('Drive changed')
    name = req['name']
    if not re.fullmatch(r'[\w.-]+/[\w.-]+',name) or '..' in name or name.startswith('.'):
        raise ValueError('Invalid model name')
    rev = req.get('revision') or 'main'
    if rev != 'main' and not re.fullmatch('[0-9a-f]{40}',rev):
        raise ValueError('Invalid revision')
    base = 'https://huggingface.co/'
    cache = Path(target['cache'])
    identity = json.dumps([name,req.get('file'),rev,req.get('job')])
    state = cache/'.bench-downloads'/hashlib.sha256(identity.encode()).hexdigest()
    if not writable(state):
        raise ValueError('Invalid staging directory')
    state.mkdir(parents=True,exist_ok=True,mode=0o700)
    if state.resolve()!=state or str(state.stat().st_dev)!=target['device']:
        raise ValueError('Drive changed')
    # Lock the job, including the pinned revision, across overlapping SSH sessions.
    fd = os.open(state,os.O_RDONLY|os.O_DIRECTORY|os.O_NOFOLLOW)
    try:
        fcntl.flock(fd,fcntl.LOCK_EX|fcntl.LOCK_NB)
        pin = state/'revision'
        if pin.is_symlink():
            raise ValueError('Invalid revision file')
        if pin.exists():
            pinned = pin.read_text()
            if not re.fullmatch('[0-9a-f]{40}',pinned) or (rev!='main' and rev!=pinned):
                raise ValueError('Invalid saved revision')
            rev = pinned
        with opener(base+'api/models/'+quote(name)+'/revision/'+rev+'?blobs=true',timeout=25) as response:
            info = json.loads(response.read(16777216))
        sha = info['sha']
        if not re.fullmatch('[0-9a-f]{40}',sha) or (rev!='main' and rev!=sha):
            raise ValueError('Revision mismatch')
        dest = cache/('models--'+name.replace('/','--'))/'snapshots'/sha
        work = []
        complete = 0
        for row in info['siblings']:
            path = row['rfilename']
            if req.get('file') and path != req['file']:
                continue
            if any(not p or p in ('.','..') or '\\' in p or ':' in p or p.lower()=='.git' for p in path.split('/')):
                raise ValueError('Invalid file path')
            file = dest/path
            if not writable(file.parent) or file.is_symlink():
                raise ValueError('Invalid destination')
            size = int(row['size'])
            if size < 0:
                raise ValueError('Invalid size')
            tmp = state/(hashlib.sha256(path.encode()).hexdigest()+'.part')
            if tmp.is_symlink():
                raise ValueError('Invalid partial file')
            if file.exists():
                if not file.is_file() or file.stat().st_size != size:
                    raise ValueError('Conflicting file')
                complete += size
                if tmp.exists() and tmp.samefile(file):
                    tmp.unlink()
                continue
            offset = 0
            if tmp.exists():
                meta = tmp.lstat()
                if not stat.S_ISREG(meta.st_mode) or meta.st_nlink!=1 or meta.st_size>size:
                    raise ValueError('Invalid partial file')
                offset = meta.st_size
            work.append((path,file,size,(row.get('lfs') or {}).get('sha256'),tmp,offset))
        if req.get('file') and not any(r['rfilename']==req['file'] for r in info['siblings']):
            raise ValueError('File not found')
        total = complete + sum(item[2] for item in work)
        done = complete + sum(item[-1] for item in work)
        if total-done+256*1024**2 > shutil.disk_usage(target['root']).free:
            raise ValueError('Not enough free space')
        if not pin.exists():
            with tempfile.NamedTemporaryFile(dir=state,delete=False) as saved:
                saved.write(sha.encode())
                saved.flush()
                os.fsync(saved.fileno())
            os.replace(saved.name,pin)
        pacer = Pacer(req.get('limitMB',0),req.get('live')=='1')
        last = time.monotonic()
        print('BENCH_BYTES',done,total,'model',flush=True)
        for path,file,size,checksum,tmp,offset in work:
            file.parent.mkdir(parents=True,exist_ok=True)
            if file.parent.resolve()!=file.parent or str(file.parent.stat().st_dev)!=target['device']:
                raise ValueError('Drive changed')
            digest = hashlib.sha256()
            handle = os.open(tmp,os.O_CREAT|os.O_RDWR|os.O_NOFOLLOW,0o600)
            with os.fdopen(handle,'r+b') as out:
                meta = os.fstat(handle)
                if meta.st_size!=offset or meta.st_nlink!=1 or not stat.S_ISREG(meta.st_mode):
                    raise ValueError('Partial file changed')
                for block in iter(lambda:out.read(1024*1024),b''):
                    digest.update(block)
                if offset < size:
                    url = base+quote(name)+'/resolve/'+sha+'/'+quote(path)
                    request = Request(url,headers={'Range':f'bytes={offset}-','Accept-Encoding':'identity'}) if offset else url
                    with opener(request,timeout=60) as src:
                        if offset and (src.status!=206 or src.headers.get('Content-Range')!=f'bytes {offset}-{size-1}/{size}'):
                            raise ValueError('Range request not honored')
                        while True:
                            data = src.read(pacer.chunk)
                            if not data: break
                            if out.tell()+len(data)>size: raise ValueError('Size mismatch')
                            pacer.consume(len(data))
                            out.write(data)
                            digest.update(data)
                            done += len(data)
                            if time.monotonic()-last>=0.35 or done==total:
                                print('BENCH_BYTES',done,total,'model',flush=True)
                                last = time.monotonic()
                out.flush()
                os.fsync(out.fileno())
                if out.tell()!=size:
                    raise ConnectionError('Interrupted download')
                if checksum and digest.hexdigest()!=checksum:
                    tmp.unlink()
                    if not any(state.glob('*.part')):
                        pin.unlink()
                    raise ValueError('File verification failed')
            os.link(tmp,file)
            tmp.unlink()
        pin.unlink()
        if not any(state.iterdir()):
            state.rmdir()
        print('100%',flush=True)
    finally:
        os.close(fd)


def main(request):
    if request['action']=='download':
        try:
            fetch(request)
        except HTTPError as error:
            if error.code in (408,429,500,502,503,504):
                raise SystemExit(75)
            raise
        except URLError as error:
            if isinstance(error.reason,ssl.SSLError):
                raise
            raise SystemExit(75)
        except (ConnectionError,TimeoutError,IncompleteRead,BlockingIOError):
            raise SystemExit(75)
    else:
        print(json.dumps(inventory() if request['action']=='scan' else drives()))

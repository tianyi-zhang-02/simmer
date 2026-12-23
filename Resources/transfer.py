"""Bench directory transfer. Only the receiver chooses filesystem destinations."""
import base64
import ctypes
import fcntl
from contextlib import contextmanager
import hashlib
import json
import os
from pathlib import Path
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import time

if 'Pacer' not in globals():
    import runpy
    Pacer = runpy.run_path(str(Path(__file__).with_name('remote_library.py')))['Pacer']

BLOCK = 1024 * 1024
LIMIT = 16 * BLOCK
WEIGHTS = ('.bin', '.gguf', '.safetensors', '.pt', '.pth', '.onnx', '.ckpt')


def check(ok, message):
    if not ok:
        raise ValueError(message)


def safe(name):
    check(isinstance(name, str) and len(name) <= 4096 and
          all(part not in ('', '.', '..') and not part.endswith((' ', '.'))
              for part in name.split('/')) and not any(c in name for c in '\\:\0\r\n'),
          'Unsafe file name')
    return name


def inspect_tree(root):
    check(root.is_dir() and root.resolve() == root, 'Missing or redirected source')
    rows, identities = [], {}
    def fail(error):
        raise error
    for folder, dirs, files in os.walk(root, onerror=fail):
        for name in sorted(dirs + files):
            item = Path(folder)/name
            rel = safe(str(item.relative_to(root)))
            info = item.lstat()
            check(info.st_dev == root.stat().st_dev and not name.endswith(('.incomplete','.part'))
                  and not name.startswith('.bench-'), 'Busy or nested source')
            identities[rel] = (info.st_ino,info.st_size,info.st_mtime_ns,info.st_ctime_ns)
            if stat.S_ISDIR(info.st_mode):
                rows.append([rel, 'dir', 0])
            elif stat.S_ISLNK(info.st_mode):
                target = item.resolve(strict=True)
                check(root in target.parents and target.is_file(), 'External or broken model link')
                rows.append([rel, 'link', safe(str(target.relative_to(root)))])
            else:
                check(stat.S_ISREG(info.st_mode), 'Special file in model')
                rows.append([rel, 'file', info.st_size])
            check(len(rows) <= 100000, 'Too many files')
    rows.sort()
    check(any(r[0].lower().endswith(WEIGHTS) and r[1] != 'dir' for r in rows), 'No weights')
    return rows, identities


def prefix_hash(path, length):
    digest = hashlib.sha256()
    if length:
        with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW),'rb') as f:
            while length:
                data = f.read(min(BLOCK,length))
                check(data, 'Incomplete prefix')
                digest.update(data)
                length -= len(data)
    return digest


def send(root, output, reply=None, progress=None, limit=0, live=False):
    pacer = Pacer(limit,live)
    rows, identities = inspect_tree(root)
    token = hashlib.sha256(json.dumps(identities,sort_keys=True).encode()).hexdigest()
    header = json.dumps([token,rows] if reply else rows).encode()
    check(len(header) < LIMIT, 'Manifest too large')
    output.write(header+b'\n')
    output.flush()
    files = [(n,s) for n,k,s in rows if k=='file']
    offsets = json.loads(reply.readline(LIMIT)) if reply else [[0,None]]*len(files)
    check(isinstance(offsets,list) and len(offsets)==len(files), 'Invalid resume response')
    total = sum(s for _,s in files)
    done = 0
    for (_,size),(offset,_) in zip(files,offsets):
        check(type(offset) is int and 0<=offset<=size, 'Invalid offset')
        done += offset
    last = time.monotonic()
    if progress:
        progress(f'BENCH_BYTES {done} {total} model',flush=True)
    for (name,size),(offset,expected) in zip(files,offsets):
        digest = prefix_hash(root/name,offset)
        check(not offset or digest.hexdigest()==expected, 'Saved prefix mismatch')
        with os.fdopen(os.open(root/name, os.O_RDONLY | os.O_NOFOLLOW),'rb') as src:
            src.seek(offset)
            size -= offset
            while size:
                block = src.read(min(size, pacer.chunk))
                check(block, 'Source changed')
                pacer.consume(len(block))
                output.write(block)
                digest.update(block)
                size -= len(block)
                done += len(block)
                if progress and (time.monotonic()-last>=0.35 or done==total):
                    progress(f'BENCH_BYTES {done} {total} model',flush=True)
                    last = time.monotonic()
        output.write(digest.digest())
    check(inspect_tree(root) == (rows, identities), 'Source changed')
    output.write(b'DONE')
    output.flush()


@contextmanager
def staging(dest, key, token):
    if key is None:
        with tempfile.TemporaryDirectory(dir=dest.parent,prefix='.bench-') as tmp:
            yield Path(tmp)
        return
    tmp = dest.parent/('.bench-resume-'+key)
    tmp.mkdir(mode=0o700,exist_ok=True)
    check(tmp.resolve()==tmp and tmp.is_dir() and tmp.stat().st_uid==os.getuid(), 'Unsafe staging area')
    fd = os.open(tmp/'lock',os.O_CREAT|os.O_RDWR|os.O_NOFOLLOW,0o600)
    try:
        fcntl.flock(fd,fcntl.LOCK_EX|fcntl.LOCK_NB)
        check(os.fstat(fd).st_nlink==1 and stat.S_ISREG(os.fstat(fd).st_mode),'Unsafe lock')
        record = tmp/'source'
        if record.exists():
            check(not record.is_symlink() and record.is_file() and record.read_bytes()==token, 'Source changed during interruption')
        else:
            with record.open('xb') as f:
                f.write(token)
        yield tmp
        record.unlink()
        (tmp/'lock').unlink()
        tmp.rmdir()
    finally:
        os.close(fd)


def publish(src, dest):
    # Both platforms support atomic rename with no replacement.
    libc = ctypes.CDLL(None, use_errno=True)
    a, b = os.fsencode(src), os.fsencode(dest)
    status = (libc.renamex_np(a, b, 4) if sys.platform == 'darwin'
              else libc.renameat2(-100, a, -100, b, 1))
    if status:
        raise OSError(ctypes.get_errno(), 'Cannot publish without replacing destination')


def receive(dest, stream=None, source=None, move=False, progress=print, reply=None, key=None, limit=0, live=False):
    pacer = Pacer(limit,live)
    token = None
    check(dest.parent.resolve() == dest.parent and not os.path.lexists(dest), 'Target exists or redirected')
    if source is not None:
        check(source != dest and source not in dest.parents, 'Invalid target')
        rows, identities = inspect_tree(source)
        token = hashlib.sha256(json.dumps([rows,identities],sort_keys=True).encode()).digest()
    else:
        check(not move, 'Cross-machine move blocked')
        data = stream.readline(LIMIT)
        rows = json.loads(data)
        if reply:
            _, rows = rows
            token = hashlib.sha256(data).digest()
    check(isinstance(rows,list) and 0 < len(rows) <= 100000, 'Invalid manifest')
    files, links, dirs = {}, {}, []
    for name,kind,size in rows:
        safe(name)
        if kind == 'dir':
            dirs.append(name)
        elif kind == 'link':
            links[name] = safe(size)
        else:
            check(kind == 'file' and type(size) is int and size >= 0, 'Invalid file')
            files[name] = size
    check(len(files)+len(links)+len(dirs)==len(rows) and all(t in files for t in links.values()), 'Invalid links')
    dirset = set(dirs)
    check(len(set(files)|set(links)|dirset)==len(rows),'Duplicate paths')
    check(all('/' not in n or n.rsplit('/',1)[0] in dirset for n,_,_ in rows),'Missing parent directory')
    total = sum(files.values())
    dest.parent.mkdir(parents=True, exist_ok=True)
    done, last = 0, -1
    with staging(dest,key,token) as tmp:
        stage = tmp/'model'
        stage.mkdir(exist_ok=True)
        check(stage.resolve()==stage,'Unsafe staging folder')
        for name in sorted(dirs):
            item = stage/name
            check(item.resolve()==item,'Redirected directory')
            item.mkdir(exist_ok=True)
        offsets = []
        if reply or key:
            def fail(error):
                raise error
            for folder,subdirs,names in os.walk(stage,onerror=fail):
                for n in subdirs+names:
                    path = Path(folder)/n
                    rel = str(path.relative_to(stage))
                    check(not path.is_symlink() and ((rel in files and path.is_file() and path.stat().st_nlink==1)
                          or (rel in dirset and path.is_dir())), 'Unexpected partial file')
            for name,size in files.items():
                path = stage/name
                length = path.stat().st_size if path.exists() else 0
                check(length<=size, 'Partial file too large')
                offsets.append([length,prefix_hash(path,length).hexdigest() if length else None])
                done += length
        check(shutil.disk_usage(dest.parent).free > total - done + 256*BLOCK, 'Insufficient space')
        if reply:
            reply.write(json.dumps(offsets).encode()+b'\n')
            reply.flush()
        progress(f'BENCH_BYTES {done} {total} model',flush=True)
        last = time.monotonic()
        for i,(name,size) in enumerate(files.items()):
            offset = offsets[i][0] if offsets else 0
            size -= offset
            digest = hashlib.sha256()
            src = stream if source is None else os.fdopen(os.open(source/name, os.O_RDONLY | os.O_NOFOLLOW),'rb')
            try:
                if source is not None and offset:
                    digest = prefix_hash(source/name,offset)
                    check(digest.hexdigest()==offsets[i][1], 'Saved prefix mismatch')
                    src.seek(offset)
                fd = os.open(stage/name,os.O_WRONLY|os.O_CREAT|os.O_APPEND|os.O_NOFOLLOW,0o600)
                with os.fdopen(fd,'ab') as out:
                    info = os.fstat(fd)
                    check(info.st_size==offset and info.st_nlink==1 and stat.S_ISREG(info.st_mode),'Partial file changed')
                    while size:
                        block = src.read(min(pacer.chunk,size))
                        check(block, 'Interrupted')
                        pacer.consume(len(block))
                        out.write(block)
                        if source is not None:
                            digest.update(block)
                        done += len(block)
                        size -= len(block)
                        if time.monotonic()-last>=0.35 or done==total:
                            progress(f'BENCH_BYTES {done} {total} model',flush=True)
                            last = time.monotonic()
                    out.flush()
                    os.fsync(out.fileno())
            finally:
                if source is not None:
                    src.close()
            expected = stream.read(32) if stream is not None else digest.digest()
            check(len(expected)==32, 'Interrupted')
            check(prefix_hash(stage/name,files[name]).digest()==expected, 'Disk checksum mismatch')
        if stream is not None:
            check(stream.read(4)==b'DONE', 'Incomplete transfer')
        else:
            check(inspect_tree(source)==(rows,identities), 'Source changed')
        for name,target in links.items():
            path = stage/name
            try:
                path.symlink_to(os.path.relpath(stage/target,path.parent))
            except OSError:
                os.link(stage/target,path)
        publish(stage,dest)
    if move:
        # Never recursively delete a user folder. Only remove unchanged listed entries.
        progress('99%',flush=True)
        check(inspect_tree(source)==(rows,identities), 'Source changed, copy retained')
        for name in [*links,*files]:
            path = source/name
            info = path.lstat()
            check((info.st_ino,info.st_size,info.st_mtime_ns,info.st_ctime_ns)==identities[name], 'Source changed')
            path.unlink()
        for name in sorted(dirs,reverse=True):
            (source/name).rmdir()
        source.rmdir()
    progress('100%',flush=True)


def worker(req, mode, remote=False, channel=None, reply=None):
    if mode != 'receive':
        source = Path(req['path'])
        base = Path(req['fromRoot'])
        check(base in source.parents and source.resolve()==source and
              str(source.stat().st_dev)==req['fromDevice'], 'Source drive changed')
        if remote:
            check(any(str(root)==str(base) for root,_,_ in mounts()),'Unknown source drive')
            check(any(source.parent==root and kind in ('cache','folder') for root,kind in paths(base)), 'Unknown source')
        else:
            check(source.parent in (Path(req['fromCache']),base/'Bench'/'Models'), 'Unknown source')
        if mode=='send':
            return send(source,channel or sys.stdout.buffer,reply or sys.stdin.buffer,None if remote else print,
                        limit=0 if remote else req.get("limitMB",0),live=not remote and req.get("live",False))
    root = Path(req['root'])
    cache = Path(req['cache'])
    if remote:
        check(any(d['cache']==str(cache) and d['root']==str(root) and d['writable'] for d in drives()),'Unknown drive')
    check(str(root.stat().st_dev)==req['device'], 'Target drive changed')
    parent = cache if req['hf'] else root/'Bench'/'Models'
    dest = parent/safe(Path(req['path']).name)
    check(root in dest.parents and dest.parent.resolve()==dest.parent, 'Invalid destination')
    ancestor = parent
    while not ancestor.exists():
        ancestor = ancestor.parent
    check(ancestor.stat().st_dev==root.stat().st_dev, 'Nested mount')
    key = hashlib.sha256(json.dumps([req.get('peer'),req['path'],req.get('sourceVolume',req['fromDevice']),str(dest)],sort_keys=True).encode()).hexdigest()[:32]
    if mode=='receive':
        return receive(dest,stream=channel or sys.stdin.buffer,reply=reply or sys.stdout.buffer,
                       key=key,progress=(lambda *a,**k: None) if remote else print,
                       limit=0 if remote else req.get('limitMB',0),live=not remote and req.get('live',False))
    check(req['fromDevice']!=req['device'], 'Choose another drive')
    receive(dest,source=source,move=req['move'],key=key,limit=req.get('limitMB',0),live=req.get('live',False))


def run(req):
    ssh = req.pop('ssh')
    mode = req.pop('mode')
    if not ssh:
        return worker(req,'direct')
    here = Path(__file__).parent
    script = (here/'remote_library.py').read_text()+'\n'+Path(__file__).read_text().rsplit('# ENTRY POINT',1)[0]
    script += '\nworker(json.loads(base64.b64decode("'+base64.b64encode(json.dumps(req).encode()).decode()+'")), "'+mode+'", True)'
    ssh = list(ssh)
    ssh.append("""python3 -I -c 'import sys,base64;exec(base64.b64decode(sys.stdin.buffer.readline()))'""")
    with tempfile.TemporaryFile() as errors, subprocess.Popen(
            ssh,stdin=subprocess.PIPE,stdout=None if mode=='direct' else subprocess.PIPE,stderr=errors) as p:
        try:
            try:
                p.stdin.write(base64.b64encode(script.encode())+b'\n')
                p.stdin.flush()
                if mode=='receive':
                    worker(req,'send',channel=p.stdin,reply=p.stdout)
                elif mode=='send':
                    worker(req,'receive',channel=p.stdout,reply=p.stdin)
                p.stdin.close()
                status = p.wait()
            except (BrokenPipeError,ValueError) as error:
                if not isinstance(error,(BrokenPipeError,json.JSONDecodeError)) and str(error) not in ('Interrupted','Incomplete transfer'):
                    raise
                try:
                    status = p.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    raise error
                if status!=255:
                    raise
            if status==255 and mode!='direct':
                errors.seek(0)
                detail = errors.read(16384).lower()
                permanent = (b'host key verification failed',b'permission denied',b'host identification has changed',
                             b'bad configuration',b'bad owner',b'no matching',b'too many authentication failures')
                if not any(reason in detail for reason in permanent):
                    raise SystemExit(75)
            check(status==0,'Remote transfer failed')
            if mode=='receive':
                print('100%',flush=True)
        finally:
            if p.poll() is None:
                p.terminate()


# ENTRY POINT
if __name__ == '__main__':
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(130))
    run(json.loads(sys.stdin.buffer.raw.readline()))

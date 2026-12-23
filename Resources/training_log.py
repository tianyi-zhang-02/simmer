"""Read only scalar training metrics and a small allowlist of run parameters."""
import csv
import datetime
import io
import json
import math
import os
from pathlib import Path
import re
import stat

FILES = ('trainer_state.json', 'metrics.jsonl', 'training_log.jsonl', 'train.jsonl',
         'log.jsonl', 'wandb-history.jsonl', 'metrics.csv', 'progress.csv',
         'results.csv', 'history.csv', 'train.log', 'training.log', 'metrics.json')
CONFIGS = ('training_args.json', 'hparams.json', 'hparams.yaml', 'args.json',
           'config.json', 'config.yaml', 'config.yml')
LIMIT = 16 * 1024 * 1024
PAIR = re.compile(r"""['"]?([a-zA-Z_][\w./-]{0,60})['"]?\s*[:=]\s*['"]?([^,'"\s}\]]{1,256})""")
METRICS = {
    'loss': ('loss','train_loss','training_loss','train_loss_step'),
    'accuracy': ('accuracy','acc','train_acc','train_accuracy','train_acc_step','accuracy_top1','top1_accuracy'),
    'evalLoss': ('eval_loss','val_loss','validation_loss','valid_loss'),
    'evalAccuracy': ('eval_accuracy','val_accuracy','valid_accuracy','validation_accuracy','eval_acc','val_acc','valid_acc','validation_acc'),
    'lr': ('learning_rate','lr','train_learning_rate','train_lr','lr_0'),
}

for key,base in [('loss','loss'),('accuracy','accuracy'),('evalLoss','loss'),('evalAccuracy','accuracy')]:
    split = ('val','eval','validation') if key.startswith('eval') else ('train','training')
    METRICS[key] += tuple(name+'_'+part for part in split for name in ([base,'acc'] if base=='accuracy' else [base]))
SCALARS = set(sum(METRICS.values(),()))
EPOCHS = ('epoch','train_epoch','current_epoch')
BUDGET_STEPS = ('max_steps','total_steps','max_train_steps','num_training_steps','total_training_steps')
BUDGET_EPOCHS = ('num_train_epochs','num_epochs','max_epochs','total_epochs','n_epochs')

def read(path, limit, binary=False):
    if path.is_symlink() or not path.is_file():
        raise ValueError('Choose a regular log file.')
    with os.fdopen(os.open(path, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW), 'rb') as f:
        info = os.fstat(f.fileno())
        if not stat.S_ISREG(info.st_mode) or info.st_size > limit:
            raise ValueError('Log too large or unavailable. Choose a smaller log.')
        data = f.read(limit + 1)
        if len(data) > limit:
            raise ValueError('Log exceeds the size limit.')
        return data if binary else data.decode('utf-8-sig', errors='replace')

def normalize(row):
    result = {}
    for key, value in row.items():
        k = re.sub('[^a-z0-9]+','_',str(key).strip().lower()).strip('_')
        if isinstance(value,dict) and k in ('train','eval','validation','val','metrics','config','args','params','hparams','hyperparameters'):
            for sub,item in normalize(value).items():
                result[(k+'_' if k in ('train','eval','validation','val') else '')+sub] = item
        elif isinstance(value,(str,int,float)) and not isinstance(value,bool):
            result[k] = value
    return result

def number(value):
    try:
        n = float(str(value).rstrip('%'))
        return n if math.isfinite(n) and abs(n) <= 1e15 else None
    except (ValueError, OverflowError):
        return None

def first(row,keys):
    return next((row[k] for k in keys if k in row and row[k] != ''),None)

def parse(text, suffix):
    if suffix == '.json':
        doc = json.loads(text)
        if isinstance(doc, dict):
            yield {k:v for k,v in doc.items() if k not in ('log_history','history','records')}
            for key in ('log_history','history','records'):
                if isinstance(doc.get(key),list): doc=doc[key]; break
        if isinstance(doc,list):
            for obj in doc:
                if isinstance(obj,dict): yield obj
    elif suffix == '.csv':
        yield from csv.DictReader(io.StringIO(text))
    else:
        for line in text.splitlines():
            if not line.strip(): continue
            try:
                obj = json.loads(line)
                if isinstance(obj,dict): yield obj
            except ValueError:
                if suffix not in ('.jsonl','.ndjson'):
                    yield dict(PAIR.findall(line[:8192]))

def scan(raw):
    path = Path(windows_path(raw)).expanduser()
    if not path.is_absolute() or not path.exists() or path.is_symlink():
        raise ValueError('Choose an existing absolute log path or output folder.')
    if path.is_dir():
        candidates=[path/name for name in FILES if (path/name).is_file()]
        if not candidates:
            candidates = binary_logs(path)
            if len(candidates)>1: raise ValueError('Multiple event files. Choose one file directly.')
        if not candidates:
            states=[p for p in path.glob('checkpoint-*/trainer_state.json')
                    if not p.parent.is_symlink() and re.fullmatch(r'checkpoint-\d{1,18}',p.parent.name)]
            if states: candidates=[max(states,key=lambda p:int(p.parent.name.split('-')[1]))]
        if not candidates: raise ValueError('No supported training log found. Select a file directly.')
        log=candidates[0]
    else:
        log=path
    if log.suffix.lower() not in ('.json','.jsonl','.ndjson','.csv','.log','.txt','.wandb') and not log.name.startswith('events.out.tfevents'):
        raise ValueError('Select a TensorBoard, W&B, JSON, JSONL, CSV or text log.')
    # Re-reading a quiet log must not move its ETA forward on every poll.
    modified = log.stat().st_mtime
    result = summarize(log,path,log_rows(log))
    result.setdefault('age',round(max(0.0,time.time()-modified),1))
    return result

def summarize(log,path,items):
    meta={}
    steps={}
    def parameters(row, config=False):
        if config and path:
            parts = [row.get(k) for k in ('wandb_entity','wandb_project','wandb_run_id')]
            if all(isinstance(v,str) and re.fullmatch(r'[^/\s]{1,256}',v) for v in parts):
                meta.setdefault('wandbPath','/'.join(parts))
        name=first(row,('model_name_or_path','model_name','base_model','model_id','model','name_or_path'))
        if isinstance(name,str) and name.strip(): meta.setdefault('model',name[:160])
        batch=number(first(row,('batch_size','train_batch_size','per_device_train_batch_size','micro_batch_size','batch')))
        if batch and batch.is_integer() and 0<batch<1e9: meta.setdefault('batch',int(batch))
        lr=number(first(row,('initial_lr','learning_rate','lr','train_lr','train_learning_rate')))
        if lr is not None and lr>=0: meta.setdefault('learningRate',lr)
        # The training budget, when the run states one. A non-positive value means unset.
        total=number(first(row,BUDGET_STEPS))
        if total and total.is_integer() and 0<total<1e12: meta.setdefault('totalSteps',int(total))
        epochs=number(first(row,BUDGET_EPOCHS+(('epochs',) if config else ())))
        if epochs and 0<epochs<1e6: meta.setdefault('totalEpochs',epochs)
    folders = [log.parent,path if path.is_dir() else log.parent] if path else []
    if log.suffix=='.wandb' and not (log.parent/'files').is_symlink(): folders.insert(0,log.parent/'files')
    for folder in dict.fromkeys(folders):
        for name in CONFIGS:
            cfg=folder/name
            if not cfg.is_file() or cfg==log: continue
            try:
                text=read(cfg,512*1024)
                obj=json.loads(text) if name.endswith('.json') else dict(PAIR.findall(text))
                if not name.endswith('.json'):
                    obj.update(re.findall(r"(?m)^([\w.-]+):[ \t]*\n(?:[ \t]+desc:.*\n)?[ \t]+value:[ \t]*['\"]?([^'\"\n ]+)",text))
                if isinstance(obj,dict): parameters(normalize(obj),True)
            except (ValueError,OSError): pass
    if log.name=='wandb-history.jsonl' and log.parent.name=='files':
        binaries = [p for p in binary_logs(log.parent.parent) if p.suffix=='.wandb']
        if len(binaries)==1:
            try:
                identity = next((r[0] for r in wandb_rows(read(binaries[0],LIMIT,True)) if isinstance(r,tuple)),None)
                if identity: meta['wandbPath'] = identity
            except (ValueError,OSError,AttributeError,TypeError,struct.error): pass
    marks={}
    for item in items:
        if isinstance(item,tuple):
            meta['wandbPath'] = item[0]
            continue
        row=normalize(item)
        parameters(row)
        step=number(first(row,('global_step','train_global_step','step','iteration','iter','steps')))
        if step is None or not step.is_integer() or step<0: continue
        step=int(step)
        epoch=number(first(row,EPOCHS))
        if epoch is not None and 0<=epoch<1e6: marks[step]=epoch
        fields={}
        split=str(first(row,('split','phase','mode','stage'))).lower()
        for key,names in METRICS.items():
            rawValue=first(row,names)
            value=number(rawValue)
            if value is None: continue
            if key in ('accuracy','evalAccuracy'):
                if '%' in str(rawValue) or value>1: value/=100
                if not 0<=value<=1: continue
            if split in ('eval','val','validation','valid') and key in ('accuracy','loss'):
                key='eval'+key.capitalize()
            fields[key]=value
        elapsed=number(first(row,('elapsed_seconds','elapsed_sec','elapsed','time_elapsed','runtime_seconds','time_s','wall_time_s','runtime')))
        if elapsed is not None and elapsed>=0: fields['elapsed']=elapsed
        stamp=first(row,('timestamp','wall_time','timestamp_ms'))
        if stamp is not None:
            t=number(stamp)
            if t is None:
                try: t=datetime.datetime.fromisoformat(str(stamp).replace('Z','+00:00')).timestamp()
                except (ValueError,OSError,OverflowError): pass
            if t is not None and t>1e9: fields['timestamp']=t/1000 if t>=1e12 else t
        if fields: steps.setdefault(step,{'step':step}).update(fields)
        if len(steps)>100000: raise ValueError('Over 100,000 steps. Choose a shorter log.')
    if path and not any(any(k in item for k in METRICS) for item in steps.values()):
        raise ValueError('No metrics with a numeric step or global_step were found.')
    for step,epoch in marks.items():
        if step in steps: steps[step]['epoch']=epoch
    rows=[steps[k] for k in sorted(steps)]
    stamps=[r['timestamp'] for r in rows if 'timestamp' in r]
    # Seconds since the newest reading, on the clock of the machine that wrote the log.
    if stamps and path: meta['age']=round(max(0.0,time.time()-max(stamps)),1)
    for row in rows:
        if 'timestamp' in row:
            row.setdefault('elapsed',row.pop('timestamp')-stamps[0])
    return dict(meta,points=rows,file=log.name)

def main(raw):
    try: result=scan(raw)
    except (OSError,ValueError,csv.Error,RecursionError,TypeError,AttributeError,struct.error) as e:
        result={'error':str(e)[:220] if isinstance(e,ValueError) else 'Cannot read this training log.'}
    print(json.dumps(result,allow_nan=False,separators=(',',':')))


# Minimal scalar readers. Never load a model, plugin, Python object or YAML tag.
import struct
import zlib

def varint(data, pos):
    value = 0
    for shift in range(0,70,7):
        if pos >= len(data): break
        byte = data[pos]
        pos += 1
        value |= (byte & 127) << shift
        if byte < 128: return value,pos
    raise ValueError('Invalid protobuf integer.')

def fields(data):
    pos = 0
    while pos < len(data):
        tag,pos = varint(data,pos)
        wire = tag & 7
        if not tag >> 3 or wire not in (0,1,2,5):
            raise ValueError('Invalid protobuf field.')
        if wire == 0:
            v,pos = varint(data,pos)
        else:
            if wire == 2: n,pos = varint(data,pos)
            else: n = 8 if wire == 1 else 4
            if n > len(data)-pos: raise ValueError('Invalid protobuf length.')
            v = data[pos:pos+n]
            pos += n
        yield tag >> 3,v

def crc_entry(n):
    for _ in range(8): n = (n >> 1) ^ (0x82f63b78 if n & 1 else 0)
    return n

CRC = tuple(map(crc_entry,range(256)))
def masked_crc(data):
    n = 0xffffffff
    for b in data: n = CRC[(n ^ b) & 255] ^ (n >> 8)
    n ^= 0xffffffff
    return (((n >> 15) | (n << 17)) + 0xa282ead8) & 0xffffffff

def tensor(data):
    t = dict(fields(data))
    if any(k == 2 or (k == 3 and v) for k,v in fields(t.get(2,b''))): return
    fmt,key = {1:('<f',5),2:('<d',6),3:('<i',7),9:('<q',10),19:('<e',13)}.get(t.get(1),(None,None))
    if not fmt: return
    raw = t.get(4,t.get(key))
    if isinstance(raw,bytes) and len(raw)==struct.calcsize(fmt):
        return struct.unpack(fmt,raw)[0]
    if isinstance(raw,int) and key in (7,10): return raw

def events(data):
    pos = 0
    while len(data)-pos >= 12:
        n,crc = struct.unpack_from('<QI',data,pos)
        if crc != masked_crc(data[pos:pos+8]): raise ValueError('Invalid TensorBoard record header.')
        pos += 12
        if n+4 > len(data)-pos: break  # writer is still appending
        payload = data[pos:pos+n]
        pos += n+4
        if masked_crc(payload) != struct.unpack_from('<I',data,pos-4)[0]:
            raise ValueError('Invalid TensorBoard record checksum.')
        event = dict(fields(payload))
        if 5 not in event: continue
        for k,value in fields(event[5]):
            if k != 1: continue
            v = dict(fields(value))
            tag = v.get(1,b'').decode('utf8','replace').lower().replace('/','_')
            if tag not in SCALARS and tag not in EPOCHS: continue
            scalar = struct.unpack('<f',v[2])[0] if 2 in v else tensor(v[8]) if 8 in v else None
            if scalar is None: continue
            row = {'step':event.get(2,0),tag:scalar}
            if 1 in event and tag in SCALARS: row['timestamp'] = struct.unpack('<d',event[1])[0]
            yield row

def records(data):
    if data[:7] != b':W&B\xe1\xbe\x00': raise ValueError('Unsupported W&B header.')
    pos = 7
    parts = None
    while pos+7 <= len(data):
        room = 32768-pos%32768
        if room < 7:
            pos += room
            continue
        crc,n,kind = struct.unpack_from('<IHB',data,pos)
        if (crc,n,kind) == (0,0,0):
            pos += room
            continue
        if n+7 > room or kind not in (1,2,3,4): raise ValueError('Invalid W&B block.')
        pos += 7
        if pos+n > len(data): break
        chunk = data[pos:pos+n]
        pos += n
        if zlib.crc32(bytes([kind])+chunk) != crc: raise ValueError('Invalid W&B checksum.')
        if (kind in (1,2)) != (parts is None): raise ValueError('Invalid W&B fragments.')
        if kind == 1: yield chunk
        elif kind == 2: parts = bytearray(chunk)
        else:
            parts.extend(chunk)
            if kind == 4:
                yield bytes(parts)
                parts = None

def wandb_rows(data):
    for record in records(data):
        for kind,entry in fields(record):
            if kind == 17:
                run = dict(fields(entry))
                parts = [run.get(i,b'').decode('utf8','replace') for i in (2,3,1)]
                if all(re.fullmatch(r'[^/\s]{1,256}',part) for part in parts):
                    yield ('/'.join(parts),)
                entry = run.get(4,b'')
            elif kind not in (2,5): continue
            row = {}
            for k,item in fields(entry):
                if k == 2 and kind == 2:
                    row.setdefault('_step',dict(fields(item)).get(1,0))
                if k != 1 or len(item)>65536: continue
                pairs = list(fields(item))
                v = dict(pairs)
                name = v.get(1) or b'/'.join(x for key,x in pairs if key==2)
                key = name.decode('utf8','replace')
                try:
                    if 5 in v: val = (v[5] >> 1) ^ -(v[5] & 1)
                    elif 6 in v: val = struct.unpack('<d',v[6])[0]
                    elif 7 in v: val = v[7].decode()
                    else: val = json.loads(v.get(16,v.get(8,b'null')))
                except (ValueError,RecursionError): continue
                row[key] = val
            if row: yield row

def log_rows(log):
    if log.name.startswith('events.out.tfevents'):
        yield from events(read(log,LIMIT,True))
    elif log.suffix == '.wandb':
        yield from wandb_rows(read(log,LIMIT,True))
    else:
        yield from parse(read(log,LIMIT),log.suffix.lower())


import itertools
import subprocess
import sys
import time

def children(folder):
    if folder.is_symlink() or not folder.is_dir(): return []
    with os.scandir(folder) as entries:
        batch = list(itertools.islice(entries,513))
    if len(batch)>512: raise ValueError('Choose a smaller run folder.')
    return [Path(e.path) for e in batch if not e.is_symlink()]

def binary_logs(folder):
    return [p for p in children(folder) if (p.name.startswith('events.out.tfevents') or
            p.suffix=='.wandb') and p.is_file()]

def windows_path(value):
    if re.match(r'^[A-Za-z]:[\\/]',value):
        return '/mnt/'+value[0].lower()+'/'+value[3:].replace('\\','/')
    return value

def candidates(args,cwd,opened,age,now):
    if re.search(r'--(?:local[_-]rank|rank)[= ]+[1-9]',args): return set()
    def valid(p):
        return (p.is_absolute() and p.is_file() and not p.is_symlink() and
                p.resolve()==p and 0 < p.stat().st_size <= LIMIT)
    writers = {p for p in opened if (p.name.startswith('events.out.tfevents') or
               p.suffix=='.wandb' or p.name in FILES) and valid(p)}
    if writers: return writers
    if age < 0: return set()
    roots = set()
    def add(path):
        if path.is_absolute() and path.is_dir() and path.resolve()==path and path.parent != path:
            roots.add(path)
    flags = r"""(?:^|\s)--(?:output[_-]dir|log(?:ging)?[_-]dir|logdir|save[_-]dir|tensorboard[_-]dir|wandb[_-]dir|default[_-]root[_-]dir)[= ]+(?:"([^"]+)"|'([^']+)'|(\S+))"""
    for match in re.finditer(flags,args):
        val = windows_path(next(x for x in match.groups() if x))
        p = Path(val)
        if p.is_absolute(): add(p)
        elif cwd: add(cwd/p)
    # Match W&B's recorded program for scripts without a conventional training name.
    has_metadata = False
    if cwd and cwd != Path.home() and cwd.parent != cwd and (cwd/'wandb').is_dir() and not (cwd/'wandb').is_symlink():
        specific = set()
        for directory in children(cwd/'wandb'):
            if not re.fullmatch(r'(?:offline-)?run-[\w.-]+',directory.name): continue
            if directory.stat().st_mtime < now-age-3: continue
            info = directory/'files'/'wandb-metadata.json'
            if info.resolve()!=info or not info.is_file(): continue
            has_metadata = True
            try:
                meta = json.loads(read(info,512*1024))
                program = meta.get('program') if isinstance(meta,dict) else None
                if not isinstance(program,str) or not program.endswith('.py'): continue
                script = Path(program)
                if not script.is_absolute(): script = cwd/script
                if not any((cwd/token.strip('"\'')).resolve()==script.resolve()
                           for token in args.split() if token.strip('"\'').endswith('.py')): continue
                for p in binary_logs(directory):
                    if p.suffix=='.wandb' and valid(p) and p.stat().st_mtime >= now-age-3: specific.add(p)
            except (OSError,ValueError,RecursionError): continue
        if specific: return specific
    if not roots and not re.search(r'(?i)(?:^|[ /\\._-])(?:pretrain|train|finetune|fine_tune|sft|train_model)(?:[._ -]|$)',args):
        return set()
    if cwd and cwd != Path.home() and cwd.parent != cwd:
        if not roots:
            add(cwd/'runs')
            add(cwd/'lightning_logs')
            if not has_metadata:
                add(cwd/'wandb')
    found = set()
    visited = set()
    def visit(folder,depth):
        if folder in visited: return
        if len(visited)>=64: raise ValueError('Too many output folders.')
        visited.add(folder)
        for p in children(folder):
            if p.name.startswith('.') or p.name=='latest-run': continue
            if p.name.startswith('events.out.tfevents') or p.suffix=='.wandb' or p.name in FILES:
                if valid(p) and p.stat().st_mtime >= now-age-3 and p.stat().st_ctime >= now-age-3:
                    found.add(p)
            elif depth and p.is_dir() and (p.name in ('runs','wandb','lightning_logs','files','logs','tensorboard')
                    or p.stat().st_mtime >= now-age-3):
                visit(p,depth-1)
    for root in sorted(roots): visit(root,2)
    # A W&B run may also contain an exported history in its files subfolder.
    wandb_dirs = {p.parent for p in found if p.suffix=='.wandb'}
    found = {p for p in found if not (p.name=='wandb-history.jsonl' and p.parent.parent in wandb_dirs)}
    return found

def output(cmd):
    return subprocess.check_output(cmd,timeout=4,stdin=subprocess.DEVNULL,stderr=subprocess.DEVNULL).decode('utf-8-sig','replace')

def windows_args(ids):
    ps='/mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe'
    if not ids or not os.path.isfile(ps): return {}
    select = ' OR '.join('ProcessId='+str(int(pid)) for pid in ids)
    script = """[Console]::OutputEncoding=[System.Text.UTF8Encoding]::new($false)
    Get-CimInstance Win32_Process -Filter '%s' | ForEach-Object {
      if ($_.CreationDate -and $_.CommandLine) {
        [pscustomobject]@{pid=$_.ProcessId;start=$_.CreationDate.ToUniversalTime().Ticks.ToString();args=$_.CommandLine} | ConvertTo-Json -Compress
      }
    }""" % select
    lines = output([ps,'-NoProfile','-NonInteractive','-Command',script]).splitlines()
    rows = (json.loads(line) for line in lines if line.strip())
    return {(int(r['pid']),'windows:'+r['start']):r['args'] for r in rows}

def process_info(row,win):
    pid = str(int(row['pid']))
    identity = row['identity']
    if identity.startswith('windows:'):
        return win.get((int(pid),identity),''),None,[]
    if sys.platform == 'darwin':
        args = output(['/bin/ps','-ww','-p',pid,'-o','command=']).strip()
        cwd,opened,fd,mode = None,[],None,None
        for line in output(['/usr/sbin/lsof','-nP','-a','-p',pid,'-Ffan']).splitlines():
            if line.startswith('f'): fd,mode = line[1:],None
            if line.startswith('a'): mode = line[1:]
            if line.startswith('n/'):
                if fd=='cwd': cwd = Path(line[1:])
                elif mode in ('w','u'): opened.append(Path(line[1:]))
        return args,cwd,opened
    proc = Path('/proc')/pid
    if proc.stat().st_uid != os.getuid(): return '',None,[]
    import shlex
    argv = (proc/'cmdline').read_bytes().decode('utf8','replace').rstrip('\0').split('\0')
    args = ' '.join(a.split('=',1)[0]+'='+shlex.quote(a.split('=',1)[1]) if a.startswith('--') and '=' in a
                    else shlex.quote(a) for a in argv)
    opened = []
    for fd in itertools.islice((proc/'fd').iterdir(),512):
        try:
            p = Path(os.readlink(fd))
            if not (p.name.startswith('events.out.tfevents') or p.suffix=='.wandb' or p.name in FILES): continue
            flags = (proc/'fdinfo'/fd.name).read_text().split('flags:')[1].split()[0]
            if int(flags,8) & os.O_ACCMODE: opened.append(p)
        except (OSError,IndexError,ValueError): pass
    cwd = (proc/'cwd').resolve()
    start = (proc/'stat').read_text().rsplit(')',1)[1].split()[19]
    if Path('/proc/sys/kernel/random/boot_id').read_text().strip()+'-'+start != identity: return '',None,[]
    return args,cwd,opened

def discover(raw):
    rows = json.loads(raw)[:64]
    try:
        win = windows_args([r['pid'] for r in rows if r['identity'].startswith('windows:')])
    except (OSError,ValueError,subprocess.SubprocessError):
        win = {}
    matches = {}
    now = time.time()
    for index,row in enumerate(rows):
        try:
            args,cwd,opened = process_info(row,win)
            found = candidates(args,cwd,opened,row['age'],now)
            if found: matches[index] = found
        except (OSError,ValueError,subprocess.SubprocessError): continue
    result = []
    for i,paths in matches.items():
        path = next(iter(paths))
        unique = len(paths)==1 and sum(path in group for group in matches.values())==1
        result.append(dict(index=i,path=str(path) if unique else None))
    print(json.dumps(result))

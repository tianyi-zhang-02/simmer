"""Stream local download counters without reading model weights."""
import http.client
import json
import os
from pathlib import Path
import re
import sys
import threading
import time


def report(done, total, scope='model'):
    print('BENCH_BYTES',done,total,scope,flush=True)


def ollama(model):
    server = http.client.HTTPConnection('127.0.0.1',11434,timeout=120)
    try:
        server.request('POST','/api/pull',json.dumps(dict(model=model,stream=True)),
                       {'Content-Type':'application/json'})
        response = server.getresponse()
        if response.status != 200:
            raise RuntimeError('Ollama returned HTTP '+str(response.status))
        last, previous = 0, None
        for line in response:
            row = json.loads(line)
            if row.get('error'):
                raise RuntimeError(row['error'])
            if row.get('status') == 'success':
                return
            total, done = row.get('total'),row.get('completed',0)
            layer = row.get('digest')
            if not layer or not isinstance(total,int) or not isinstance(done,int) or total<=0:
                continue
            now = time.monotonic()
            if layer!=previous or now-last>=0.35 or done==total:
                report(done,total,'layer-'+layer.split(':')[-1][:12])
                last, previous = now, layer
        raise ConnectionError('Unexpected EOF from Ollama')
    finally:
        server.close()


def counters(cache, siblings):
    files = {}
    for row in siblings:
        digest = row.lfs.sha256 if row.lfs else row.blob_id
        if not digest or not re.fullmatch('[a-fA-F0-9]{40,64}',digest) or row.size is None:
            return None
        files[cache/digest] = row.size
    return files


def observe(files, stop):
    pending = files.copy()
    total = sum(pending.values())
    complete, previous = 0, -1
    while True:
        partial = 0
        for path,size in list(pending.items()):
            try:
                if path.is_file() and path.stat().st_size==size:
                    complete += pending.pop(path)
                else:
                    partial += min(size,path.with_suffix('.incomplete').stat().st_size)
            except FileNotFoundError:
                continue
        if complete+partial != previous:
            previous = complete+partial
            report(previous,total)
        if not pending or stop.wait(0.5):
            return


def limited_backend(pacer):
    import requests

    def throttle(response, **kwargs):
        if kwargs.get('stream') and response.status_code in (200,206):
            original = response.iter_content

            def limited(chunk_size=1,decode_unicode=False):
                for block in original(chunk_size=min(65536,pacer.chunk,chunk_size or pacer.chunk),decode_unicode=decode_unicode):
                    pacer.consume(len(block))
                    yield block
            response.iter_content = limited
        return response

    def create():
        session = requests.Session()
        session.hooks['response'].append(throttle)
        return session
    return create


def huggingface(model, cache, filename, revision):
    from huggingface_hub import HfApi, hf_hub_download, snapshot_download
    limit = int(os.environ.get('BENCH_LIMIT_MB','0'))
    live = os.environ.get("BENCH_LIVE")=="1"
    if limit or live:
        import runpy
        from huggingface_hub import configure_http_backend
        pacer = runpy.run_path(str(Path(__file__).with_name('remote_library.py')))['Pacer'](limit,live)
        configure_http_backend(backend_factory=limited_backend(pacer))
    info = HfApi().model_info(model,revision=revision or None,files_metadata=True)
    entries = [r for r in info.siblings if not filename or r.rfilename==filename]
    files = counters(Path(cache)/('models--'+model.replace('/','--'))/'blobs',entries)
    stop = threading.Event()
    observer = None
    if files:
        observer = threading.Thread(target=observe,args=(files,stop),daemon=True)
        observer.start()
    try:
        if filename:
            hf_hub_download(model,filename,cache_dir=cache,revision=info.sha)
        else:
            snapshot_download(model,cache_dir=cache,revision=info.sha,max_workers=1 if limit or live else 8)
    finally:
        stop.set()
        if observer:
            observer.join()
    if files:
        report(sum(files.values()),sum(files.values()))


if __name__ == '__main__':
    if sys.argv[1]=='ollama':
        ollama(sys.argv[2])
    else:
        huggingface(*sys.argv[2:])

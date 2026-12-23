import io
import sys
import tempfile
import unittest
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'Resources'))
from transfer import run, send, receive, inspect_tree

class Transfers(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name).resolve()
        self.src = root/'source'
        self.dst = root/'another disk'/'model'
        (self.src/'blobs').mkdir(parents=True)
        (self.src/'blobs'/'abc').write_bytes(b'fixture'*200000)
        (self.src/'model.gguf').symlink_to('blobs/abc')

    def copy(self,**kw):
        receive(self.dst, progress=lambda *a,**kw: None, **kw)

    def data(self):
        output = io.BytesIO()
        send(self.src,output)
        return output.getvalue()

    def test_ssh_protocol(self):
        # A local isolated interpreter emulates the remote endpoint using a temporary home.
        import os
        root = self.src.parent
        remote = root/'remote'
        remote.mkdir()
        local = root/'local'
        cache = local/'Bench'/'Models'
        cache.mkdir(parents=True)
        self.src.rename(cache/'model')
        shim = root/'ssh'
        shim.write_text('#!/bin/sh\nexport HOME="$1"\nexec /bin/sh -c "$2"\n')
        shim.chmod(0o700)
        dev = str(root.stat().st_dev)
        req = dict(ssh=[str(shim),str(remote)],mode='receive',path=str(cache/'model'),hf=False,
                   move=False,fromRoot=str(local),fromCache=str(cache),fromDevice=dev,
                   root=str(remote),cache=str(remote/'Bench'/'Models'),device=dev)
        run(req.copy())
        back = root/'return'
        back.mkdir()
        req.update(ssh=[str(shim),str(remote)],mode='send',path=str(remote/'Bench'/'Models'/'model'),
                   fromRoot=str(remote),root=str(back),cache=str(back/'cache'))
        run(req.copy())
        self.assertEqual((back/'Bench'/'Models'/'model'/'model.gguf').read_bytes(),b'fixture'*200000)

    def exercise_cut(self, direction):
        root = self.src.parent
        remote = root/'remote'
        local = root/'local'
        upload = direction=='upload'
        first, second = (local,remote) if upload else (remote,local)
        cache = first/'Bench'/'Models'
        cache.mkdir(parents=True)
        second.mkdir()
        (self.src/'a.txt').write_bytes(b'a'*10000)
        self.src.rename(cache/'model')
        report = root/'report'
        shim = [sys.executable,str(Path(__file__).with_name('ssh_fixture.py')),str(remote),direction]
        dev = str(root.stat().st_dev)
        req = dict(mode='receive' if upload else 'send',path=str(cache/'model'),hf=False,
                   move=False,fromRoot=str(first),fromCache=str(cache),fromDevice=dev,
                   root=str(second),cache=str(second/'Bench'/'Models'),device=dev)
        with self.assertRaises(SystemExit) as failure:
            run(dict(req,ssh=shim+['1150000',str(report)]))
        self.assertEqual(failure.exception.code,75)
        folder = second/'Bench'/'Models'
        self.assertFalse((folder/'model').exists())
        part = next(folder.glob('.bench-resume-*/model/blobs/abc'))
        saved = part.stat().st_size
        self.assertGreaterEqual(saved,1048576)
        run(dict(req,ssh=shim+['0',str(report)]))
        transferred = int(report.read_text())
        print(direction, 'saved',saved,'retry traffic',transferred)
        self.assertLess(transferred,1400000-saved+80000)
        self.assertEqual((folder/'model'/'model.gguf').read_bytes(),b'fixture'*200000)
        self.assertFalse(list(folder.glob('.bench-resume-*')))

    def test_upload_cut(self):
        self.exercise_cut('upload')

    def test_pull_cut(self):
        self.exercise_cut('pull')

    def test_offline_before_bootstrap(self):
        req = dict(root=str(self.src.parent),cache=str(self.src.parent/'hub'),path='model',hf=False,fromDevice='test',device=str(self.src.stat().st_dev),mode='send',ssh=['/bin/sh','-c','exit 255'])
        with self.assertRaises(SystemExit) as result:
            run(req)
        self.assertEqual(result.exception.code,75)

    def test_bad_host_key_stops(self):
        req = dict(root=str(self.src.parent),cache=str(self.src.parent/'hub'),path='model',hf=False,fromDevice='test',device=str(self.src.stat().st_dev),mode='send',ssh=['/bin/sh','-c','echo "Host key verification failed" >&2; exit 255'])
        with self.assertRaises(ValueError):
            run(req)

    def test_changed_source_stops(self):
        import json
        output = io.BytesIO()
        send(self.src,output,io.BytesIO(b'[[0,null]]\n'))
        key = 'a'*32
        with self.assertRaises(ValueError):
            self.copy(stream=io.BytesIO(output.getvalue()[:-500]),reply=io.BytesIO(),key=key)
        (self.src/'blobs'/'abc').write_bytes(b'changed'*200000)
        output = io.BytesIO()
        send(self.src,output,io.BytesIO(b'[[0,null]]\n'))
        with self.assertRaisesRegex(ValueError,'Source changed'):
            self.copy(stream=io.BytesIO(output.getvalue()),reply=io.BytesIO(),key=key)
        self.assertFalse(self.dst.exists())

    def test_corrupted_prefix_stops(self):
        reply = io.BytesIO(b'[[1024,"invalid"]]\n')
        with self.assertRaisesRegex(ValueError,'prefix mismatch'):
            send(self.src,io.BytesIO(),reply)

    def test_roundtrip(self):
        self.copy(stream=io.BytesIO(self.data()))
        self.assertEqual((self.src/'model.gguf').read_bytes(),(self.dst/'model.gguf').read_bytes())

    def test_interrupted_disk_copy(self):
        def stop(line,**kw):
            if not line.startswith('BENCH_BYTES 0 '):
                raise ConnectionError()
        from unittest.mock import patch
        with self.assertRaises(ConnectionError), patch('transfer.time.monotonic',side_effect=range(100)):
            receive(self.dst,source=self.src,progress=stop,key='disk')
        self.assertEqual(next(self.dst.parent.glob('.bench-resume-*/model/blobs/abc')).stat().st_size,1048576)
        self.copy(source=self.src,key='disk')
        self.assertEqual((self.dst/'model.gguf').read_bytes(),b'fixture'*200000)
        self.assertTrue(self.src.exists())

    def test_move(self):
        self.copy(source=self.src,move=True)
        self.assertFalse(self.src.exists())
        self.assertEqual((self.dst/'model.gguf').stat().st_size,1400000)

    def test_conflict(self):
        self.dst.mkdir(parents=True)
        with self.assertRaises(ValueError): self.copy(source=self.src,move=True)
        self.assertTrue(self.src.exists())

    def test_interrupted(self):
        with self.assertRaises(ValueError): self.copy(stream=io.BytesIO(self.data()[:-150]))
        self.assertFalse(self.dst.exists())
        self.assertFalse(list(self.dst.parent.iterdir()))

    def test_invalid_digest(self):
        with self.assertRaises(ValueError): self.copy(stream=io.BytesIO(self.data().replace(b'fixture',b'changed',1)))
        self.assertFalse(self.dst.exists())

    def test_unsafe_link(self):
        (self.src/'escape').symlink_to('/etc/hosts')
        with self.assertRaises(ValueError): inspect_tree(self.src)

    def test_unsafe_name(self):
        with self.assertRaises(ValueError): self.copy(stream=io.BytesIO(b'[["../escape","file",2]]\n'))

if __name__=='__main__':
    unittest.main()

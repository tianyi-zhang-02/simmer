import io
import json
import hashlib
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
from types import SimpleNamespace

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'Resources'))
import remote_library as lib


class TransferTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve() / 'External Disk'
        self.root.mkdir()
        self.cache = self.root / 'Bench' / 'Models'
        mount = patch.object(lib, 'mounts', lambda: [(self.root, 'External', self.cache)])
        mount.start()
        self.addCleanup(mount.stop)
        self.req = dict(cache=str(self.cache), device=str(self.root.stat().st_dev), name='team/test')
        self.body = b'fixture'
        self.row = dict(rfilename='sub/file.txt', size=len(self.body),
                        lfs=dict(sha256=hashlib.sha256(self.body).hexdigest()))
        self.sha = 'a'*40

    def open(self, url, timeout):
        if '/api/models/' in url:
            return io.BytesIO(json.dumps(dict(sha=self.sha,siblings=[self.row])).encode())
        self.assertIn('/resolve/' + self.sha + '/', url)
        return io.BytesIO(self.body)

    def interrupted(self):
        self.body = b'01234567' * 200000
        self.row.update(size=len(self.body),lfs=dict(sha256=hashlib.sha256(self.body).hexdigest()))
        def first(url,timeout):
            if '/api/models/' in url:
                return self.open(url,timeout)
            return io.BytesIO(self.body[:1100000])
        with self.assertRaises(ConnectionError):
            lib.fetch(self.req,first)
        part = next(self.cache.rglob('*.part'))
        self.assertEqual(part.stat().st_size,1100000)
        return part

    def test_download_resume(self):
        part = self.interrupted()
        def second(request,timeout):
            if isinstance(request,str):
                self.assertIn('/revision/'+self.sha+'?',request)
                return self.open(request,timeout)
            self.assertEqual(request.get_header('Range'),'bytes=1100000-')
            response = io.BytesIO(self.body[1100000:])
            response.status = 206
            response.headers = {'Content-Range':'bytes 1100000-1599999/1600000'}
            return response
        lib.fetch(dict(self.req),second)
        self.assertFalse(part.exists())
        self.assertEqual(next(self.cache.rglob('file.txt')).read_bytes(),self.body)

    def test_server_ignores_range(self):
        part = self.interrupted()
        def second(request,timeout):
            if isinstance(request,str):
                return self.open(request,timeout)
            response = io.BytesIO(self.body)
            response.status = 200
            return response
        with self.assertRaisesRegex(ValueError,'Range request'):
            lib.fetch(self.req,second)
        self.assertEqual(part.stat().st_size,1100000)
        self.assertFalse(list(self.cache.rglob('file.txt')))

    def test_revision_change(self):
        part = self.interrupted()
        self.sha = 'b'*40
        with self.assertRaisesRegex(ValueError,'Revision mismatch'):
            lib.fetch(self.req,self.open)
        self.assertTrue(part.exists())

    def test_invalid_partial_symlink(self):
        part = self.interrupted()
        part.unlink()
        part.symlink_to(self.root)
        with self.assertRaisesRegex(ValueError,'Invalid partial'):
            lib.fetch(self.req,self.open)

    def test_target(self):
        lib.fetch(self.req, self.open)
        lib.fetch(self.req, self.open)
        dest = self.cache / 'models--team--test' / 'snapshots' / self.sha / 'sub/file.txt'
        self.assertEqual(dest.read_bytes(), self.body)
        self.assertEqual(lib.inventory()['entries'][0]['drive'], str(self.root))

    def test_swapped_drive(self):
        with self.assertRaisesRegex(ValueError, 'Drive changed'):
            lib.fetch(dict(self.req, device='gone'), self.open)

    def test_capacity(self):
        with patch.object(lib.shutil,'disk_usage',return_value=SimpleNamespace(total=100,free=0)):
            with self.assertRaisesRegex(ValueError,'Not enough'):
                lib.fetch(self.req, self.open)

    def test_traversal(self):
        self.row['rfilename'] = '../outside'
        with self.assertRaisesRegex(ValueError,'Invalid file path'):
            lib.fetch(self.req, self.open)

    def test_checksum(self):
        self.body = b'corrupt'
        with self.assertRaisesRegex(ValueError,'verification'):
            lib.fetch(self.req, self.open)
        self.assertFalse(any(p.is_file() for p in self.root.rglob('*')))

    def test_link(self):
        (self.root/'Bench').symlink_to(self.root)
        with self.assertRaisesRegex(ValueError,'Drive changed'):
            lib.fetch(self.req, self.open)


if __name__ == '__main__':
    unittest.main()

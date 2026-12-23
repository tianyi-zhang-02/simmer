import io
import json
import sys
import tempfile
import threading
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'Resources'))
import provider_progress as progress


class ProviderTests(unittest.TestCase):
    def test_cache_counters(self):
        with tempfile.TemporaryDirectory() as folder:
            cache = Path(folder)
            first = SimpleNamespace(lfs=None,blob_id='a'*40,size=100)
            second = SimpleNamespace(lfs=SimpleNamespace(sha256='b'*64),size=200)
            files = progress.counters(cache,[first,second,second])
            (cache/first.blob_id).write_bytes(b'x'*100)
            (cache/(second.lfs.sha256+'.incomplete')).write_bytes(b'x'*50)
            stop = threading.Event()
            stop.set()
            with patch.object(progress,'report') as report:
                progress.observe(files,stop)
                report.assert_called_once_with(150,300)

    def test_layers(self):
        rows = [dict(digest='sha256:abc',completed=40,total=80),
                dict(digest='sha256:def',completed=3,total=15),dict(status='success')]
        stream = io.BytesIO(b''.join(json.dumps(x).encode()+b'\n' for x in rows))
        stream.status = 200
        with patch.object(progress.http.client,'HTTPConnection') as http, patch.object(progress,'report') as report:
            http.return_value.getresponse.return_value = stream
            progress.ollama('example')
            self.assertEqual([r.args for r in report.call_args_list],[(40,80,'layer-abc'),(3,15,'layer-def')])
            http.return_value.close.assert_called_once()


if __name__ == '__main__':
    unittest.main()

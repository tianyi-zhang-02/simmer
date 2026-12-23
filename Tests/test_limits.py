import io
import hashlib
import json
import tempfile
import time
import sys
import unittest
from pathlib import Path
from unittest.mock import patch
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'Resources'))
import remote_library as lib
import transfer


class Limits(unittest.TestCase):
    def test_payload_rates(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder).resolve()
            model = root/'test'
            model.mkdir()
            body = b'x'*1000000
            (model/'test.gguf').write_bytes(body)
            drive = dict(cache=str(root/'cache'),root=str(root),device=str(root.stat().st_dev),writable=True)
            request = dict(cache=drive['cache'],device=drive['device'],name='team/repo',limitMB='1')
            row = dict(rfilename='file.bin',size=len(body),lfs=dict(sha256=hashlib.sha256(body).hexdigest()))
            def opener(url,timeout):
                if '/api/' in url:
                    return io.BytesIO(json.dumps(dict(sha='a'*40,siblings=[row])).encode())
                return io.BytesIO(body)
            def measure(label, action):
                start = time.monotonic()
                action()
                elapsed = time.monotonic()-start
                self.assertGreaterEqual(elapsed,0.93)
                print(label,round(len(body)/elapsed/1000000,3),'MB/s')
            with patch.object(lib,'drives',return_value=[drive]):
                measure('download',lambda:lib.fetch(request,opener))
            measure('SSH sender',lambda:transfer.send(model,io.BytesIO(),limit=1))
            measure('disk',lambda:transfer.receive(root/'result',source=model,limit=1))
            self.assertEqual((root/'result'/'test.gguf').read_bytes(),body)

if __name__=='__main__':
    unittest.main()

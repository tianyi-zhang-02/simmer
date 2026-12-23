"""Exercise both sides of the SSH protocol locally with a changing live control pipe."""
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


class LiveBandwidth(unittest.TestCase):
    def test_live_push_and_pull(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp).resolve()
            script = Path(__file__).resolve().parents[1]/'Resources'/'transfer.py'
            remote = root/'remote'
            local = root/'local'
            remote.mkdir()
            folder = local/'Bench'/'Models'/'demo'
            folder.mkdir(parents=True)
            data = b'x'*6000000
            (folder/'test.gguf').write_bytes(data)
            dev = str(root.stat().st_dev)
            shim = root/'ssh'
            shim.write_text('#!/bin/sh\nexport HOME="$1"\nexec /bin/sh -c "$2"\n')
            shim.chmod(0o700)
            for mode in ('receive','send'):
                first,second = (local,remote) if mode=='receive' else (remote,root/'returned')
                second.mkdir(exist_ok=True)
                req = dict(mode=mode,ssh=[str(shim),str(remote)],live=True,limitMB=0,
                           path=str(first/'Bench'/'Models'/'demo'),hf=False,move=False,
                           fromRoot=str(first),fromCache=str(first/'cache'),fromDevice=dev,
                           root=str(second),cache=str(second/'Bench'/'Models'),device=dev)
                with subprocess.Popen([sys.executable,'-I',str(script)],stdin=subprocess.PIPE,stdout=subprocess.PIPE) as proc:
                    proc.stdin.write(json.dumps(req).encode()+b'\n1000000\n')
                    proc.stdin.flush()
                    import time
                    start = changed = None
                    for line in proc.stdout:
                        if not line.startswith(b'BENCH_BYTES '):
                            continue
                        n = int(line.split()[1])
                        now = time.monotonic()
                        if start is None:
                            start = now
                        if not changed and n>=1000000:
                            self.assertGreater(now-start,0.85)
                            changed = now
                            proc.stdin.write(b'5000000\n')
                            proc.stdin.flush()
                    self.assertEqual(proc.wait(timeout=5),0)
                    self.assertIsNotNone(changed)
                    print(mode,'1 → 5 MB/s in one process, remaining time',round(time.monotonic()-changed,2))
                    self.assertLess(time.monotonic()-changed,2.8)
                self.assertEqual((second/'Bench'/'Models'/'demo'/'test.gguf').read_bytes(),data)


if __name__=='__main__':
    unittest.main()

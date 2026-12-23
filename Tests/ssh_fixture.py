"""Local SSH stand-in. Cut only the selected direction after one MiB of data."""
import os
from pathlib import Path
import subprocess
import sys
import threading

home, direction, limit, report, command = sys.argv[1:]
env = dict(os.environ,HOME=home)
with subprocess.Popen(['/bin/sh','-c',command],stdin=subprocess.PIPE,stdout=subprocess.PIPE,env=env) as child:
    def pump(src,dst,kind):
        total = 0
        try:
            while True:
                chunk = os.read(src.fileno(),65536)
                if not chunk:
                    break
                if kind==direction and int(limit) and total+len(chunk)>=int(limit):
                    chunk = chunk[:int(limit)-total]
                    dst.write(chunk)
                    dst.flush()
                    total += len(chunk)
                    break
                dst.write(chunk)
                dst.flush()
                total += len(chunk)
        except BrokenPipeError:
            pass
        finally:
            if kind==direction:
                Path(report).write_text(str(total))
            dst.close()
    t = threading.Thread(target=pump,args=(sys.stdin.buffer,child.stdin,'upload'),daemon=True)
    t.start()
    pump(child.stdout,sys.stdout.buffer,'pull')
    if int(limit):
        child.terminate()
    code = child.wait()
    t.join(timeout=1)
    sys.exit(255 if int(limit) else code)

import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'Resources'))
import wandb_local as local

class LoginTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name)
        self.file = self.home/'.netrc'
        self.entry = 'machine api.wandb.ai login user password fixture\n'

    def test_cloud_only(self):
        self.file.write_text('machine other.example login user password unrelated\ndefault login user password unrelated\n')
        self.assertIsNone(local.lookup({},self.home))
        self.file.write_text(self.entry)
        self.assertEqual(local.lookup({},self.home),'fixture')

    def test_custom_location(self):
        other = self.home/'custom'
        other.write_text(self.entry)
        self.assertEqual(local.lookup(dict(NETRC=str(other)),self.home),'fixture')
        self.file.symlink_to(other)
        self.assertIsNone(local.lookup({},self.home))

    def test_environment(self):
        env = dict(WANDB_API_KEY='example')
        self.assertEqual(local.lookup(env,self.home),'example')
        self.assertIsNone(local.lookup(dict(env,WANDB_BASE_URL='https://private.example'),self.home))
        (self.home/'settings').write_text('[default]\nbase_url=https://other.example\n')
        self.assertIsNone(local.lookup(dict(env,WANDB_CONFIG_DIR=str(self.home)),self.home))

    def test_private_pipe(self):
        self.file.write_text(self.entry)
        command = [sys.executable,'-IB',local.__file__]
        env = dict(HOME=str(self.home),NETRC=str(self.file))
        missing = subprocess.run(command,capture_output=True,env=env)
        self.assertEqual(missing.stdout,b'')
        self.assertEqual(missing.returncode,2)
        received = subprocess.run(command+['--bench-pipe'],capture_output=True,env=env)
        self.assertEqual(received.stdout,b'fixture')
        self.assertFalse(received.stderr)

if __name__=='__main__': unittest.main()

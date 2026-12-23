from contextlib import redirect_stdout
from pathlib import Path
from unittest.mock import Mock
import io
import json
import unittest

RES = Path(__file__).resolve().parents[1]/'Resources'

class RemoteLoginTests(unittest.TestCase):
    def setUp(self):
        ns = self.ns = {'__name__':'bench_test'}
        for name in ('training_log','wandb_cloud','wandb_local','wandb_remote'):
            exec((RES/(name+'.py')).read_text(),ns)
        self.viewer = dict(runs=[],account='alice',names=['lab'])
        ns['catalog'] = Mock(return_value=self.viewer)
        ns['lookup'] = Mock(return_value='fixture-key')
        ns['page'] = Mock(return_value=dict(runs=[],total=2))

    def run_request(self, **args):
        out = io.StringIO()
        with redirect_stdout(out):
            self.ns['remote_cloud'](json.dumps(args))
        self.assertNotIn('fixture-key',out.getvalue())
        return json.loads(out.getvalue())

    def test_wsl(self):
        data = self.run_request(system='WSL',catalog='viewer')
        self.assertEqual(data,self.viewer)
        self.ns['catalog'].assert_called_once_with(dict(key='fixture-key',catalog='viewer'))
        self.assertEqual(self.run_request(system='WSL',expected='alice',project='lab/a')['total'],2)
        self.ns['page'].assert_called_once_with(dict(key='fixture-key',project='lab/a'))

    def test_windows(self):
        self.ns['os'] = Mock()
        self.ns['subprocess'] = Mock()
        self.ns['subprocess'].check_output.return_value = json.dumps(dict(
            home=r'C:\Users\Test',key='fixture-key',netrc=r'D:\Wandb\_netrc')).encode()
        self.assertEqual(self.run_request(system='Windows',catalog='viewer'),self.viewer)
        env,home = self.ns['lookup'].call_args[0]
        self.assertEqual(str(home),'/mnt/c/Users/Test')
        self.assertEqual(env['NETRC'],'/mnt/d/Wandb/_netrc')
        self.assertEqual(env['WANDB_API_KEY'],'fixture-key')

    def test_identity_and_errors(self):
        self.assertIn('changed',self.run_request(system='WSL',expected='bob',project='lab/a')['error'])
        self.assertIn('error',self.run_request(system='WSL',key='fixture-key',catalog='viewer'))
        self.assertIn('error',self.run_request(system='Windows2',catalog='viewer'))
        self.ns['lookup'].return_value = None
        self.assertIn('No W&B',self.run_request(system='WSL',catalog='viewer')['error'])
        self.ns['lookup'].side_effect = RuntimeError('fixture-key')
        self.assertIn('error',self.run_request(system='WSL',catalog='viewer'))
        self.ns['page'].assert_not_called()

if __name__=='__main__': unittest.main()

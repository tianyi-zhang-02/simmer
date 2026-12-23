import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'Resources'))
import training_log as source


class TrainingTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)

    def test_jsonl(self):
        path = self.root/'metrics.jsonl'
        path.write_text('{"model":"test","batch_size":16,"lr":3e-5}\n'
                        '{"step":2,"loss":0.3,"acc":"93%","timestamp":1722222222000}\n'
                        '{"step":1,"train":{"loss":0.8,"accuracy":0.76},"timestamp":1722222221000}\n'
                        '{"step":2,"eval_loss":0.43,"eval_accuracy":0.85}\n'
                        '{"step":2,"loss":0.32}\n{"step":3,"loss":')
        log = source.scan(str(self.root))
        self.assertEqual((log['model'],log['batch'],log['learningRate']),('test',16,3e-5))
        self.assertEqual(log['points'],[dict(step=1,elapsed=0,loss=.8,accuracy=.76),
            dict(step=2,elapsed=1,loss=.32,accuracy=.93,evalLoss=.43,evalAccuracy=.85)])

    def test_trainer(self):
        (self.root/'training_args.json').write_text('{"model_name_or_path":"Qwen3","per_device_train_batch_size":4,"learning_rate":1e-4,"api_key":"secret"}')
        for n in [2,10]:
            d = self.root/f'checkpoint-{n}'
            d.mkdir()
            (d/'trainer_state.json').write_text(json.dumps(dict(global_step=n,log_history=[
                dict(step=n,loss=.25,learning_rate=.00002),dict(step=n,eval_accuracy=.9)])))
        log = source.scan(str(self.root))
        self.assertEqual(log['points'],[dict(step=10,loss=.25,lr=.00002,evalAccuracy=.9)])
        self.assertNotIn('secret',json.dumps(log))
        self.assertEqual(log['learningRate'],.0001)

    def test_csv(self):
        (self.root/'hparams.yaml').write_text('model: foo\nbatch_size: 32\nlearning_rate: 5e-5\n')
        (self.root/'metrics.csv').write_text('global_step,train/loss,val/acc,elapsed_seconds\n0,0.8,,0\n5,,88,4.5\n')
        log = source.scan(str(self.root))
        self.assertEqual(log['batch'],32)
        self.assertEqual(log['points'][1],dict(step=5,evalAccuracy=.88,elapsed=4.5))

    def test_text_and_invalid(self):
        p = self.root/'train.log'
        p.write_text('step=10 loss=2.3e-1 acc=87.5% lr=1e-5\nstep=13 loss=nan\nloss=1.5\n')
        self.assertEqual(source.scan(str(p))['points'],[dict(step=10,loss=.23,accuracy=.875,lr=1e-5)])
        p.write_text('loss: 1.0\n')
        with self.assertRaises(ValueError): source.scan(str(p))
        q = self.root/'log.txt'
        q.symlink_to(p)
        with self.assertRaises(ValueError): source.scan(str(q))


    def test_progress_budget(self):
        import time
        now = time.time()
        (self.root/'config.yaml').write_text('num_train_epochs:\n    value: 3\nmax_steps:\n    value: -1\nepochs:\n    value: 9\n')
        path = self.root/'metrics.jsonl'
        path.write_text(json.dumps(dict(step=10,loss=.9,epoch=.5,timestamp=now-90))+'\n'
                        + json.dumps({'step':20,'loss':.7,'train/epoch':1.0,'timestamp':now-30})+'\n'
                        + json.dumps(dict(step=30,epoch=1.5))+'\n')
        log = source.scan(str(self.root))
        self.assertEqual(log['totalEpochs'],3)
        self.assertNotIn('totalSteps',log)
        self.assertEqual(log['points'],[dict(step=10,loss=.9,epoch=.5,elapsed=0),dict(step=20,loss=.7,epoch=1.0,elapsed=60)])
        self.assertTrue(29 <= log['age'] <= 35)
        # A bare epochs column in a data row is progress, never the budget.
        (self.root/'config.yaml').unlink()
        path.write_text('{"step":1,"loss":0.5,"epochs":4,"max_steps":800}\n')
        log = source.scan(str(self.root))
        self.assertEqual(log['totalSteps'],800)
        self.assertNotIn('totalEpochs',log)
        import os
        os.utime(path,(now-600,now-600))
        self.assertTrue(599 <= source.scan(str(path))['age'] <= 610)
        state = self.root/'checkpoint-40'
        state.mkdir()
        (state/'trainer_state.json').write_text(json.dumps(dict(global_step=40,epoch=.4,max_steps=100,num_train_epochs=1,
            log_history=[dict(step=40,epoch=.4,loss=.3)])))
        path.unlink()
        log = source.scan(str(self.root))
        self.assertEqual((log['totalSteps'],log['totalEpochs']),(100,1))
        self.assertEqual(log['points'],[dict(step=40,loss=.3,epoch=.4)])

    def test_tensorboard(self):
        import struct
        def record(payload):
            size=struct.pack('<Q',len(payload))
            return size+struct.pack('<I',source.masked_crc(size))+payload+struct.pack('<I',source.masked_crc(payload))
        # Event.summary.value with simple_value and a scalar TensorProto.
        simple=b'\x0a\x0aLoss/train\x15'+struct.pack('<f',.5)
        tensor=b'\x0a\x0cval/accuracy\x42\x08\x08\x01\x2a\x04'+struct.pack('<f',.75)
        def field(n,b): return bytes([n*8+2,len(b)])+b
        row=record(b'\x10\x0a'+field(5,field(1,simple)+field(1,tensor)))
        path=self.root/'events.out.tfevents.unit'
        path.write_bytes(row+row[:-5])
        self.assertEqual(source.scan(str(self.root))['points'],[dict(step=10,loss=.5,evalAccuracy=.75)])
        path.write_bytes(row[:-1]+bytes([row[-1]^1]))
        with self.assertRaises(ValueError): source.scan(str(path))

    def test_wandb(self):
        import struct,zlib
        def record(data):
            return struct.pack('<IHB',zlib.crc32(b'\1'+data),len(data),1)+data
        def item(k,v):
            data=b'\x0a'+bytes([len(k)])+k+v
            return b'\x0a'+bytes([len(data)])+data
        row=item(b'_step',b'\x28\x0a')
        row+=item(b'loss',b'\x82\x01\x03' + b'0.5')+item(b'accuracy',b'\x31'+struct.pack('<d',.75))
        payload=record(b'\x08\x01\x12'+bytes([len(row)])+row)
        path=self.root/'run-test.wandb'
        path.write_bytes(b':W&B\xe1\xbe\x00'+payload+payload[:-1])
        (self.root/'files').mkdir()
        (self.root/'files/config.yaml').write_text('batch_size:\n    value: 8\nmodel:\n    value: Test\n')
        log=source.scan(str(self.root))
        self.assertEqual(log['batch'],8)
        self.assertEqual(log['model'],'Test')
        self.assertEqual(log['points'],[dict(step=5,loss=.5,accuracy=.75)])
        path.write_bytes(path.read_bytes()[:10]+b'\xff'+path.read_bytes()[11:])
        with self.assertRaises(ValueError): source.scan(str(path))

    def test_program_metadata(self):
        import time
        root=self.root.resolve()
        path=root/'wandb/offline-run-123-abc/run-abc.wandb'
        path.parent.mkdir(parents=True)
        path.write_bytes(b'x')
        files=path.parent/'files'
        files.mkdir()
        (files/'wandb-metadata.json').write_text(json.dumps({'program':str(root/'custom.py')}))
        self.assertEqual(source.candidates('python custom.py',root,[],1,time.time()),{path})
        self.assertFalse(source.candidates('python train.py',root,[],1,time.time()))

    def test_discovery(self):
        import time,contextlib,io
        from unittest.mock import patch
        root=self.root.resolve()
        path=root/'runs'/'test'/'events.out.tfevents.unit'
        path.parent.mkdir(parents=True)
        path.write_bytes(b'x')
        now=time.time()
        args='python train.py'
        self.assertEqual(source.candidates(args,root,[],1,now),{path})
        self.assertFalse(source.candidates(args,root,[],1,now+300))
        self.assertFalse(source.candidates('python server.py',root,[],1,now))
        self.assertEqual(source.candidates('python task.py --log-dir "'+str(root)+'"',None,[],1,now),{path})
        other=path.with_suffix('.other')
        other.write_bytes(b'y')
        self.assertEqual(source.candidates(args,root,[path],1,now),{path})
        with patch.object(source,'process_info',return_value=(args,root,[])):
            def matches(n):
                out=io.StringIO()
                with contextlib.redirect_stdout(out):
                    source.discover(json.dumps([dict(pid=i+1,age=1,identity='123') for i in range(n)]))
                return [hit['path'] for hit in json.loads(out.getvalue())]
            self.assertEqual(matches(1),[None])
            other.unlink()
            self.assertEqual(matches(2),[None,None])
            self.assertEqual(matches(1),[str(path)])
        self.assertEqual(source.windows_path(r'D:\Models\run 1'),'/mnt/d/Models/run 1')

if __name__ == '__main__':
    unittest.main()

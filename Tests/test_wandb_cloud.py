from pathlib import Path
import json, unittest, struct, zlib
from unittest.mock import Mock

resources = Path(__file__).resolve().parents[1]/'Resources'

class CloudTests(unittest.TestCase):
    def setUp(self):
        self.ns = {}
        exec((resources/'training_log.py').read_text()+(resources/'wandb_cloud.py').read_text(), self.ns)
        self.ns['graphql'] = self.request = Mock()
        self.args = dict(key='test',project='team/project')
        self.node = dict(name='id', displayName='display', createdAt='2026-01-01T00:00:00Z',
                         config=json.dumps({'model':{'value':'small'},'secret':{'value':'private'}}),
                         summaryMetrics='{"_step":4,"loss":0.25,"other":"private"}')

    def test_list(self):
        self.request.return_value = dict(runCount=72,runs=dict(edges=[dict(node=self.node)],
                pageInfo=dict(endCursor='next',hasNextPage=True)))
        page = self.ns['page'](dict(self.args,cursor='before'))
        self.assertEqual(page['cursor'],'next')
        self.assertEqual(page['total'],72)
        self.assertEqual(self.request.call_args[0][2]['cursor'],'before')
        row = page['runs'][0]
        self.assertEqual(row['path'],'team/project/id')
        self.assertEqual(row['summary']['model'],'small')
        self.assertEqual(row['summary']['points'],[dict(step=4,loss=.25)])
        self.assertNotIn('private',json.dumps(page))

    def test_viewer(self):
        self.request.return_value = dict(username='alice',entity='lab',teams=dict(
            edges=[dict(node=dict(name=n)) for n in ['lab','other','other']]),email='private')
        page = self.ns['page'](dict(key='test',catalog='viewer'))
        self.assertEqual(page,dict(account='alice',names=['lab','alice','other'],runs=[]))
        self.assertNotIn('email',self.request.call_args[0][1])
        self.assertNotIn('apiKeys',self.request.call_args[0][1])

    def test_projects(self):
        batch = dict(edges=[dict(node=dict(entityName=e,name=n)) for e,n in
            [('lab','a'),('lab','a'),('other','a'),('lab','b'),('lab','bad/path')]],
            pageInfo=dict(hasNextPage=True,endCursor='second'))
        self.request.return_value = batch
        args = dict(key='test',catalog='projects',entity='lab',cursor='first')
        page = self.ns['page'](args)
        self.assertEqual(page,dict(runs=[],names=['a','b'],cursor='second'))
        self.assertEqual(self.request.call_args[0][2],dict(entity='lab',cursor='first'))
        batch['pageInfo']['endCursor']=None
        with self.assertRaises(ValueError): self.ns['page'](args)
        batch.update(edges=[],pageInfo=dict(hasNextPage=False))
        self.assertEqual(self.ns['page'](args)['names'],[])

    def test_history(self):
        self.request.return_value = dict(run=dict(self.node,history=['{"_step":1,"train/loss":0.6}',
                '{"_step":2,"accuracy":80,"_runtime":4}']))
        log = self.ns['page'](dict(self.args,run='id'))['log']
        self.assertEqual(log['points'],[dict(step=1,loss=.6,metrics={'train/loss':.6}),dict(step=2,accuracy=.8,elapsed=4,metrics={'accuracy':80})])
        self.assertEqual(log['parameters'],{'model':'small'})
        self.assertNotIn('private',json.dumps(log))
        self.assertEqual(self.request.call_args[0][2]['start'],0)
        self.assertEqual(self.request.call_args[0][2]['end'],1500)
        with self.assertRaises(ValueError): self.ns['page'](dict(self.args,run='wrong'))

    def test_paged_history(self):
        self.request.return_value = dict(run=dict(self.node,historyKeys={'lastStep':1500},
            history=['{"_step":1499,"score":-0.7,"api_key":123}']))
        args = dict(self.args,run='id')
        result = self.ns['page'](args)
        self.assertEqual(result['cursor'],'1500')
        self.assertEqual(result['log']['metricNames'],['score'])
        self.assertEqual(result['log']['points'][0]['metrics'],{'score':-.7})
        result = self.ns['page'](dict(args,cursor='1500'))
        self.assertIsNone(result['cursor'])
        self.assertEqual(self.request.call_args[0][2]['start'],1500)
        self.assertEqual(self.request.call_args[0][2]['end'],3000)

    def test_binary_identity(self):
        body=b'\x0a\x02id\x12\x04team\x1a\x07project'
        record=b'\x8a\x01'+bytes([len(body)])+body
        data=b':W&B\xe1\xbe\x00'+struct.pack('<IHB',zlib.crc32(b'\1'+record),len(record),1)+record
        self.assertEqual(list(self.ns['wandb_rows'](data)),[('team/project/id',)])

if __name__ == '__main__': unittest.main()

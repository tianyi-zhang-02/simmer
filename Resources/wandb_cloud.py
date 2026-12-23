
# Shared read-only API client. Authentication is resolved on the selected host.
import base64
import urllib.request
import urllib.error

VIEWER_QUERY = """
query Viewer {
  viewer { username entity teams { edges { node { name } } } }
}"""
PROJECTS_QUERY = """
query Projects($entity:String!, $cursor:String) {
  models(entityName:$entity, after:$cursor, first:100) {
    pageInfo { endCursor hasNextPage }
    edges { node { name entityName } }
  }
}"""
LIST_QUERY = """
query Runs($entity:String!, $project:String!, $cursor:String) {
  project(name:$project,entityName:$entity) {
    runCount
    runs(after:$cursor,first:50,order:"-created_at") {
      pageInfo { endCursor hasNextPage }
      edges { node { name displayName state createdAt heartbeatAt config summaryMetrics } }
    }
  }
}"""
HISTORY_QUERY = """
query RunHistory($entity:String!, $project:String!, $name:String!, $start:Int64!, $end:Int64!) {
  project(name:$project,entityName:$entity) {
    run(name:$name) { name config summaryMetrics historyKeys history(minStep:$start,maxStep:$end,samples:1500) }
  }
}"""

class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self,*args,**kwargs):
        return None

def graphql(key,query,variables):
    token = base64.b64encode(('api:'+key).encode()).decode('ascii')
    req = urllib.request.Request('https://api.wandb.ai/graphql',
        data=json.dumps(dict(query=query,variables=variables)).encode(),
        headers={'Content-Type':'application/json','Authorization':'Basic '+token})
    with urllib.request.build_opener(NoRedirect()).open(req,timeout=10) as response:
        raw = response.read(LIMIT+1)
        if len(raw)>LIMIT: raise ValueError()
        doc = json.loads(raw)
    root = 'viewer' if query == VIEWER_QUERY else 'models' if query == PROJECTS_QUERY else 'project'
    if doc.get('errors') or not (doc.get('data') or {}).get(root): raise PermissionError()
    return doc['data'][root]

def obj(value):
    if isinstance(value,str):
        try: value=json.loads(value)
        except ValueError: return {}
    return value if isinstance(value,dict) else {}

PRIVATE = re.compile(r'(password|passwd|secret|token|credential|api.?key|private.?key|access.?key|authorization|cookie|url|email|environment|^env$|command|args|hostname)',re.I)
def parameters(config):
    output = {}
    def visit(doc,prefix='',depth=0):
        for k,v in doc.items():
            if len(output)>=256: break
            if not isinstance(k,str) or k.startswith('_') or PRIVATE.search(k) or len(k)>100: continue
            label = prefix+k
            if isinstance(v,dict):
                if depth<4: visit(v,label+'.',depth+1)
                continue
            if isinstance(v,list) and all(isinstance(item,(float,int,bool)) for item in v): v=json.dumps(v)
            if not isinstance(v,(str,int,float,bool)): continue
            text = str(v)
            if len(text)>256 or '://' in text or re.search(r'[\w-]{40,}',text): continue
            output[label] = text
    visit(config)
    return output

def cloud_log(path,node):
    config = {k:v.get('value') if isinstance(v,dict) and 'value' in v else v
              for k,v in obj(node.get('config')).items() if not k.startswith('_') and not PRIVATE.search(k)}
    history = 'history' in node
    rows = [obj(line) for line in node.get('history') or []] if history else [obj(node.get('summaryMetrics'))]
    log = summarize(Path('W&B Cloud'),None,itertools.chain([config],rows))
    if history:
        log['parameters'] = parameters(config)
        points = {p['step']:p for p in log['points']}
        names = set()
        for row in rows:
            step = number(first(normalize(row),('global_step','train_global_step','step','iteration','iter','steps')))
            if step is None or not step.is_integer() or step<0: continue
            for k,v in row.items():
                if k.startswith('_') or len(k)>150 or PRIVATE.search(k) or not isinstance(v,(int,float)) or isinstance(v,bool): continue
                if k in ('step','train/global_step','global_step','epoch') or number(v) is None: continue
                if len(names)>=128 and k not in names: continue
                names.add(k)
                points.setdefault(int(step),dict(step=int(step))).setdefault('metrics',{})[k] = v
        log['metricNames'] = sorted(names)
        log['points'] = [points[k] for k in sorted(points)]
        log['file'] = 'W&B Cloud · history'
    log['wandbPath'] = path
    return log

def timestamp(value):
    if not value: return None
    date = datetime.datetime.fromisoformat(value.replace('Z','+00:00'))
    if not date.tzinfo: date=date.replace(tzinfo=datetime.timezone.utc)
    return date.timestamp()

def next_cursor(batch):
    info = batch['pageInfo']
    if not info['hasNextPage']: return None
    if not info.get('endCursor'): raise ValueError()
    return info['endCursor']

def catalog(request):
    key = request['key']
    if request['catalog']=='viewer':
        viewer = graphql(key,VIEWER_QUERY,{})
        user = viewer.get('username')
        teams = [e['node']['name'] for e in (viewer.get('teams') or {}).get('edges',[])]
        names = list(dict.fromkeys(x for x in [viewer.get('entity'),user]+teams if x))
        if not names: raise PermissionError()
        return dict(runs=[],account=user or names[0],names=names)
    entity = request['entity']
    batch = graphql(key,PROJECTS_QUERY,dict(entity=entity,cursor=request.get('cursor')))
    projects = []
    for edge in batch['edges']:
        node = edge['node']
        if node.get('entityName',entity) != entity: continue
        name = node['name']
        if name and '/' not in name: projects.append(name)
    return dict(runs=[],names=list(dict.fromkeys(projects)),cursor=next_cursor(batch))

def page(request):
    if 'catalog' in request: return catalog(request)
    project = request['project']
    entity,name = project.split('/')
    variables = dict(entity=entity,project=name)
    if 'run' in request:
        run = request['run']
        start = int(request.get('cursor') or '0')
        end = start + 1500
        node = graphql(request['key'],HISTORY_QUERY,dict(variables,name=run,start=start,end=end))['run']
        if not node or node['name'] != run: raise ValueError()
        if not isinstance(node.get('history'),list): raise ValueError()
        last = obj(node.get('historyKeys')).get('lastStep')
        more = end <= last if isinstance(last,int) else len(node['history']) >= 1500
        return dict(runs=[],log=cloud_log(project+'/'+run,node),cursor=str(end) if more else None)
    result = graphql(request['key'],LIST_QUERY,dict(variables,cursor=request.get('cursor')))
    batch = result['runs']
    runs = []
    for edge in batch['edges']:
        n = edge['node']
        if not re.fullmatch(r'[^/\s]{1,256}',n['name']): raise ValueError()
        path = project+'/'+n['name']
        runs.append(dict(path=path,name=(n.get('displayName') or n['name'])[:200],
                         state=n.get('state') or 'unknown',created=timestamp(n['createdAt']),
                         heartbeat=timestamp(n.get('heartbeatAt')),summary=cloud_log(path,n)))
    return dict(runs=runs,cursor=next_cursor(batch),total=result.get('runCount'))

def cloud(raw):
    try: result = page(json.loads(raw))
    except urllib.error.HTTPError as e:
        result = {'error': 'W&B HTTP '+str(e.code)+'. Check API key, project access or rate limits.'}
    except PermissionError:
        result = {'error':'W&B rejected this query. Check the API key and entity/project.'}
    except OSError:
        result = {'error':'Cannot reach W&B. Saved runs are still available.'}
    except Exception:
        result = {'error':'Invalid or oversized W&B response.'}
    print(json.dumps(result,allow_nan=False,separators=(',',':')))


# Executed only on the selected SSH machine. PowerShell output is captured
# locally by WSL, never forwarded to the SSH client.
def windows_login():
    ps = '/mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe'
    if not os.path.isfile(ps): raise OSError()
    script = r"""
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
function Setting([string]$name) {
    $v = [Environment]::GetEnvironmentVariable($name,'Process')
    if (!$v) { $v = [Environment]::GetEnvironmentVariable($name,'User') }
    return $v
}
@{home=$env:USERPROFILE;netrc=(Setting 'NETRC');base=(Setting 'WANDB_BASE_URL');
  config=(Setting 'WANDB_CONFIG_DIR');key=(Setting 'WANDB_API_KEY')} | ConvertTo-Json -Compress
"""
    data = subprocess.check_output([ps,'-NoProfile','-NonInteractive','-Command',script],
        timeout=5,stdin=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
    profile = json.loads(data.decode('utf-8-sig'))
    def drive(value):
        if not re.match(r'^[A-Za-z]:[\\/]',value): raise ValueError()
        return Path('/mnt')/value[0].lower()/value[3:].replace('\\','/').lstrip('/')
    home = drive(profile['home'])
    env = {'WANDB_BASE_URL':profile.get('base'),'WANDB_API_KEY':profile.get('key') or ''}
    for name,field in [('NETRC','netrc'),('WANDB_CONFIG_DIR','config')]:
        if profile.get(field): env[name] = str(drive(profile[field]))
    return lookup(env,home)

def remote_page(request):
    source = request.pop('system')
    expected = request.pop('expected','')
    if 'key' in request or source not in ('Windows','WSL'): raise ValueError()
    key = windows_login() if source=='Windows' else lookup(os.environ,Path.home())
    if not key: return dict(error='No W&B Cloud login')
    viewer = catalog(dict(key=key,catalog='viewer'))
    if expected and viewer['account'] != expected:
        return dict(error='Remote W&B account changed. Disconnect and choose a login again.')
    if request.get('catalog')=='viewer': return viewer
    if not expected: raise ValueError()
    return page(dict(request,key=key))

def remote_cloud(raw):
    try:
        result = remote_page(json.loads(raw))
        output = json.dumps(result,allow_nan=False,separators=(',',':'))
    except urllib.error.HTTPError as e:
        output = json.dumps(dict(error='W&B HTTP '+str(e.code)))
    except PermissionError:
        output = json.dumps(dict(error='Remote W&B access denied'))
    except Exception:
        output = json.dumps(dict(error='Remote W&B check unavailable'))
    print(output)

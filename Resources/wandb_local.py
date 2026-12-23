"""Local-only lookup invoked via a private pipe by the Bench sign-in sheet."""
import configparser
import netrc
import os
from pathlib import Path
import stat
import sys

CLOUD = 'https://api.wandb.ai'

def lookup(env, home):
    base = env.get('WANDB_BASE_URL')
    if not base:
        settings = Path(env.get('WANDB_CONFIG_DIR') or home/'.config/wandb')/'settings'
        if settings.is_file():
            cfg = configparser.ConfigParser(interpolation=None)
            cfg.read(settings,encoding='utf8')
            base = cfg.get('default','base_url',fallback=cfg.defaults().get('base_url'))
    if (base or CLOUD).rstrip('/').lower() == CLOUD:
        key = env.get('WANDB_API_KEY','').strip()
        if key: return key
    paths = [Path(env['NETRC']).expanduser()] if env.get('NETRC') else [home/'.netrc',home/'_netrc']
    for path in paths:
        if not path.is_absolute() or not path.exists(): continue
        info = path.lstat()
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_size > 1024*1024:
            return None
        # Never use netrc's default entry or credentials for another service.
        entry = netrc.netrc(str(path)).hosts.get('api.wandb.ai')
        return entry[2] if entry else None

if __name__ == '__main__':
    # Avoid printing a credential when invoked directly from a terminal.
    if sys.argv[1:] != ['--bench-pipe'] or not stat.S_ISFIFO(os.fstat(1).st_mode):
        sys.exit(2)
    try:
        key = lookup(os.environ,Path.home())
        if key and len(key) <= 4096 and not any(c.isspace() for c in key):
            sys.stdout.write(key)
    except (OSError,ValueError,netrc.NetrcParseError,configparser.Error):
        sys.exit(1)

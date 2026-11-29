#!/usr/bin/env bash
# Run on Debian with sudo. Creates only the dedicated yonder role/database.
set -euo pipefail
umask 077
[ "$(id -u)" = 0 ] || { echo 'Run with sudo.' >&2; exit 1; }
apt-get update -qq
DEBIAN_FRONTEND=noninteractive apt-get install -y postgresql postgresql-client
systemctl enable --now postgresql
python3 - <<'PY'
import os
from pathlib import Path
import pwd
import secrets
import subprocess

account = pwd.getpwnam(os.environ.get('SUDO_USER') or 'debian')
deploy_home = Path(account.pw_dir)
config_parent = deploy_home / '.config'
if not config_parent.exists():
    config_parent.mkdir(mode=0o700)
    os.chown(config_parent, account.pw_uid, account.pw_gid)
config = config_parent / 'yonder'
config.mkdir(parents=True, exist_ok=True)
os.chown(config, account.pw_uid, account.pw_gid)
config.chmod(0o700)
env = config / 'postgres.env'
def sql(query):
    return subprocess.check_output(
        ['runuser', '-u', 'postgres', '--', 'psql', '-X', '-At',
         '-v', 'ON_ERROR_STOP=1', '-d', 'postgres'], input=query, text=True).strip()
role_exists = sql("SELECT 1 FROM pg_roles WHERE rolname='yonder';") == '1'
if not env.exists():
    if role_exists:
        raise SystemExit('Role yonder already exists; configure postgres.env with its credentials. No password changed.')
    password = secrets.token_hex(32)
    # Save credentials first so an interrupted setup never loses the password.
    with env.open('x') as f:
        f.write('PGHOST=127.0.0.1\nPGPORT=5432\nPGUSER=yonder\nPGDATABASE=yonder\nPGPASSWORD=' + password + '\n')
    env.chmod(0o600)
    os.chown(env, account.pw_uid, account.pw_gid)
if not role_exists:
    values = dict(line.split('=', 1) for line in env.read_text().splitlines())
    password = values['PGPASSWORD']
    if len(password) != 64 or any(c not in '0123456789abcdef' for c in password):
        raise SystemExit('Expected generated hexadecimal password; configure the role manually.')
    sql("CREATE ROLE yonder LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE PASSWORD '" + password + "';")
if sql("SELECT 1 FROM pg_database WHERE datname='yonder';") != '1':
    subprocess.run(['runuser', '-u', 'postgres', '--', 'createdb', '-O', 'yonder', 'yonder'], check=True)
for directory in [deploy_home / 'yonder-backups', deploy_home / 'yonder-builds']:
    path = Path(directory)
    path.mkdir(exist_ok=True)
    path.chmod(0o700)
    os.chown(path, account.pw_uid, account.pw_gid)
print('PostgreSQL role/database ready. Credentials stored in ' + str(env))
PY

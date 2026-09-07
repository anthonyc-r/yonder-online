# Deploying the game server

The deployment target defaults to `debian@server` (your SSH host alias). Run
commands from the repository root. Override the host with
`SERVER=debian@another-host ./server/scripts/deploy.sh` if needed. The scripts
assume the `debian` account, passwordless sudo, Python 3, Erlang/OTP 27+, rebar3,
rsync and systemd on the target. Releases are built on Linux there.

## Provision PostgreSQL once

```bash
scp server/scripts/setup_postgres.sh debian@server:/home/debian/setup_yonder_postgres.sh
ssh debian@server 'sudo bash /home/debian/setup_yonder_postgres.sh'
```

This installs Debian's PostgreSQL packages, starts/enables PostgreSQL, and creates
the `yonder` database and a dedicated login role without superuser, role-creation
or database-creation privileges. It stores a generated password and connection
settings in `/home/debian/.config/yonder/postgres.env` (mode 0600). Re-running it
preserves existing credentials and data. An existing role without that settings
file requires manual credential configuration; the script does not reset its
password. A fresh Debian cluster listens only on localhost; verify with
`ss -lnt 'sport = :5432'`. Existing PostgreSQL network settings are not changed.

## Prepare a fresh world once

Build and stage the release without stopping the running game:

```bash
./server/scripts/deploy.sh --prepare-only
```

The command prints its unique source directory. On the server, enter that
printed directory, then run:

```bash
set -a
source /home/debian/.config/yonder/postgres.env
set +a
python3 scripts/world_admin.py migrate
python3 scripts/world_admin.py prepare development priv/maps/default.ymap
python3 scripts/world_admin.py publish WORLD_UUID_FROM_PREPARE
python3 scripts/world_admin.py ready
python3 scripts/world_admin.py list
```

Replace `WORLD_UUID_FROM_PREPARE` with the `world_id` printed by `prepare`.
These initialization commands are for a fresh database. For an existing database,
back it up before migrating; do not prepare/publish another world on each deploy.
The configured `world_name` in `server/config/prod.sys.config` must match the
published world (currently `development`).

**Old Mnesia accounts and progress are not migrated.** Moving from the old
release starts a fresh PostgreSQL world. Deployment archives the old installation,
including its `data` directory, after stopping it.

## Deploy

```bash
./server/scripts/deploy.sh
```

The script:

1. Syncs to a unique source directory and builds both admin code and a production
   release, leaving the running installation intact during the build.
2. Loads the saved PostgreSQL settings, checks connectivity and verifies that
   the configured world has a completed, active import. A lock prevents concurrent
   deployments from changing the running installation.
3. Takes a pre-stop database dump, stops the old daemon or systemd service, and
   waits for port 4000 to close.
4. Archives the stopped installation and takes a second database dump, then
   explicitly applies migrations and checks schema/durability readiness.
5. Moves the old installation into the backup directory, installs the staged
   release at `/opt/yonder`, and enables/starts `yonder.service` with the same
   database environment. The service starts on boot and restarts on failure.
6. Waits up to 60 attempts for node ping, the world/database-pool processes and
   the game listener. A startup timeout stops the failed service.

Backups are stored in unique directories under `/home/debian/yonder-backups`.
Builds and staged releases remain under `/home/debian/yonder-builds`; retention
is manual. Backups on the VPS are not an off-server backup policy.

## Status and logs

```bash
ssh debian@server 'sudo systemctl status yonder --no-pager'
ssh debian@server 'sudo journalctl -u yonder -n 100 --no-pager'
ssh debian@server '/opt/yonder/bin/yonder ping'
ssh -t debian@server '/opt/yonder/bin/yonder remote_console'
```

Leave the remote console with **Ctrl-G**, then `q`, then Enter. Do not use `q().`,
which stops the game node. Restart normally with `sudo systemctl restart yonder`.

## Failure recovery

Build, connectivity, missing-world and pre-stop backup failures leave the old
game running. Failures after shutdown leave it stopped for operator recovery;
the script does not automatically roll back a database schema. Check the printed
backup path, logs and database state before restarting anything.

Each successful deployment backup contains `installation.tar.gz`, the original
`installation/` directory, and PostgreSQL dumps. To restore an old installation,
stop `yonder.service`, move the failed `/opt/yonder` aside and copy the archived
installation back to `/opt/yonder`, retaining ownership. For a PostgreSQL-backed
old release, first verify its schema compatibility; if needed restore the dump
into a **new database** using the operations guide and point `postgres.env` at it.
For the archived Mnesia release, its data is in the archived installation; it can
be run with its original `bin/yonder daemon` command after disabling the new
service. Do not run both instances against the same world concurrently.

See [PostgreSQL operations](postgresql-foundation.md#administrative-commands)
for backup/restore commands. Readiness checks are startup checks, not full gameplay
or capacity qualification. Bounded session draining, automatic schema rollback,
and recovery qualification remain outstanding.

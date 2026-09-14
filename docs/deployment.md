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

For the first fishing upgrade of an existing world, use:

```bash
./server/scripts/deploy.sh --backfill-fishing
```

This explicitly classifies the configured active world's committed terrain
after the stopped-server backup and migrations, before starting protocol 33.
It preserves terrain, characters and objects. Use it once: later backfills
replace authored habitat overrides. Ordinary deployments preserve the labels.
The classifier uses compact grids suitable for the 4 GB Debian development
server. SQL migration 018 alone leaves existing habitats unclassified, so fish
will not appear until this step completes.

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
6. Waits up to 600 attempts for node ping, the world/database-pool processes and
   the game listener. A startup timeout stops the failed service.

Backups are stored in unique directories under `/home/debian/yonder-backups`.
Builds and staged releases remain under `/home/debian/yonder-builds`; retention
is manual. Backups on the VPS are not an off-server backup policy.

## Status and logs

```bash
ssh debian@server 'sudo systemctl status yonder --no-pager'
ssh debian@server 'sudo journalctl -u yonder -n 100 --no-pager'
ssh debian@server 'yonder-admin ping'
ssh -t debian@server 'yonder-admin remote_console'
```

Leave the remote console with **Ctrl-G**, then `q`, then Enter. Do not use `q().`,
which stops the game node. Restart normally with `sudo systemctl restart yonder`.

## Production isolation

The game runs as the dedicated `yonder` system account, without sudo privileges.
The release is owned by `root:yonder` and is read-only to the runtime. Production
releases omit source files and strip BEAM debug information; compiled code is
still recoverable by anyone who can read the binaries. Build sources and backups
remain in the deployment account's private home, hidden from the game service.

Deployment provisions `/var/lib/yonder/.erlang.cookie` with a random 256-bit value
and mode 0400, preserving it across releases. Production VM arguments use
`yonder@localhost` and bind Erlang distribution to `127.0.0.1`. Use `yonder-admin`
for local management: it selects the runtime account, home/cookie and working
directory. It requires administrative sudo access. The game protocol remains on
public TCP port 4000. A cold world load can take several minutes after a restart.

The VPS also has separate `yonder-web`, `teacher-planner` and `wealthchat` users.
Their systemd isolation drop-ins expose only each application's directory and
required runtime files. Keep those drop-ins when updating the other applications.
Their accounts cannot read Yonder's release, cookie, source builds or backups.
Web `log`, `tmp` and `storage` directories use the `debian` deployment group and
setgid directories; Yonder's website deploy script restores those permissions.
After deploying Teacher Planner, likewise restore its application group to
`teacher-planner`, its writable directories to `teacher-planner:debian`, and
setgid on writable directories before restarting it. Shared Ruby/gem files must
remain readable by both web accounts. Wealthchat uses a separate random cookie
and `/usr/local/libexec/wealthchat-start` through its isolation drop-in; that
launcher removes the legacy fixed cookie while retaining its Mnesia node name.

The persistent host firewall is installed as `yonder-host-firewall.service`, with
rules in `/etc/nftables.d/yonder-host.nft`. It permits public TCP 22, 80, 443 and
4000, established reply traffic, ICMP and DHCP. Other inbound connections,
including Erlang administration and direct Wealthchat port 8080, are blocked on
IPv4 and IPv6. Wealthchat remains available through its HTTPS nginx proxy.
The tracked templates are in `server/deploy/`. To update an existing installation,
copy the rule file into place, run `sudo nft --check -f` on it, then run
`sudo systemctl reload yonder-host-firewall`. The batch replaces only its own
table and preserves Docker rules; do not flush the whole nftables ruleset.
This host INPUT firewall does not restrict separately published Docker ports.

The September 11, 2026 hardening saved the previous firewall, game unit/VM args,
and a stopped Wealthchat Mnesia backup in `/root/yonder-hardening-backup`.
Restoring old VM arguments or removing isolation/firewall settings would restore
the earlier exposure. These changes do not establish whether prior access occurred.

## Failure recovery

Build, connectivity, missing-world and pre-stop backup failures leave the old
game running. Failures after shutdown leave it stopped for operator recovery;
the script does not automatically roll back a database schema. Check the printed
backup path, logs and database state before restarting anything.

Each successful deployment backup contains `installation.tar.gz`, the original
`installation/` directory, and PostgreSQL dumps. To restore an old installation,
stop `yonder.service`, move the failed `/opt/yonder` aside and copy the archived
installation back to `/opt/yonder` using sudo. Keep the current hardened service,
production VM arguments and cookie, and restore ownership to `root:yonder` with
group read/traverse permissions. For a PostgreSQL-backed
old release, first verify its schema compatibility; if needed restore the dump
into a **new database** using the operations guide and point `postgres.env` at it.
For the archived Mnesia release, its data is in the archived installation; it can
be run with its original `bin/yonder daemon` command after disabling the new
service. Do not run both instances against the same world concurrently.

See [PostgreSQL operations](postgresql-foundation.md#administrative-commands)
for backup/restore commands. Readiness checks are startup checks, not full gameplay
or capacity qualification. Bounded session draining, automatic schema rollback,
and recovery qualification remain outstanding.

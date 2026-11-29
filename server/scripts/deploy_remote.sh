#!/usr/bin/env bash
# Invoked by deploy.sh on the Debian host as debian.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
SRC="$PWD"
MODE="${1:---prepare-only}"
case "$MODE" in --deploy|--prepare-only) ;; *) exit 2 ;; esac
FISHING_BACKFILL="${2:-}"
case "$FISHING_BACKFILL" in ''|--backfill-fishing) ;; *) exit 2 ;; esac
[ "$MODE" != --prepare-only ] || [ -z "$FISHING_BACKFILL" ] || exit 2
exec 9>"${HOME}/.yonder-deploy.lock"
flock -n 9 || { echo 'Another deployment is running.' >&2; exit 1; }
ENV_FILE="${HOME}/.config/yonder/postgres.env"
[ -r "$ENV_FILE" ] || { echo "Provision PostgreSQL first; missing $ENV_FILE" >&2; exit 1; }
set -a
source "$ENV_FILE"
set +a
rebar3 compile
rebar3 as prod tar
ARCHIVE="$SRC/_build/prod/rel/yonder/yonder-0.1.0.tar.gz"
test -f "$ARCHIVE"
sudo -n true
sudo -n bash scripts/setup_runtime.sh
sudo -n install -m 755 scripts/yonder-admin /usr/local/bin/yonder-admin
pg_isready -h "$PGHOST" -p "$PGPORT"
psql -X -v ON_ERROR_STOP=1 -c 'SELECT current_database(), current_user'
STAGE="$(mktemp -d "${HOME}/yonder-builds/release.XXXXXX")"
tar xzf "$ARCHIVE" -C "$STAGE"
if [ "$MODE" = --prepare-only ]; then
  echo "Build prepared at $SRC; release staged at $STAGE. Running game unchanged."
  exit 0
fi
# World creation/publication is deliberately a separate administrative action.
# Check the configured world before stopping any live game.
WORLD_NAME=$(erl +S 2:2 -noshell -eval '{ok,[C]}=file:consult("config/prod.sys.config"), A=proplists:get_value(yonder,C), io:format("~s",[proplists:get_value(world_name,A)]),halt().')
WORLD_COUNT=$(psql -X -At -v ON_ERROR_STOP=1 -v world="$WORLD_NAME" <<'SQL'
SELECT count(*) FROM yonder_worlds w JOIN yonder_world_imports i ON i.world_id=w.id
WHERE w.name=:'world' AND w.active AND i.complete;
SQL
)
[ "$WORLD_COUNT" = 1 ] || { echo "Prepare and publish world $WORLD_NAME before deploying." >&2; exit 1; }
BACKUP="$(mktemp -d "${HOME}/yonder-backups/deploy.XXXXXX")"
echo "Deployment backup: $BACKUP"
trap 'echo "Deployment failed; inspect the running service and backup at $BACKUP before recovery." >&2' ERR
# Take a pre-stop dump so backup failures do not interrupt the running game.
pg_dump --format=custom --file="$BACKUP/before-stop.dump"
if systemctl is-active --quiet yonder; then
  sudo -n systemctl stop yonder
elif [ -x /opt/yonder/bin/yonder ] && /opt/yonder/bin/yonder ping >/dev/null 2>&1; then
  /opt/yonder/bin/yonder stop
fi
for attempt in $(seq 1 30); do
  if ! ss -lntH 'sport = :4000' | grep -q .; then break; fi
  sleep 1
done
if ss -lntH 'sport = :4000' | grep -q .; then
  echo 'Port 4000 is still occupied; refusing to replace the installation.' >&2
  exit 1
fi
# Archive old files (including Mnesia) only after stopping for a consistent copy.
if sudo -n test -d /opt/yonder; then sudo -n tar czf "$BACKUP/installation.tar.gz" -C /opt yonder; fi
pg_dump --format=custom --file="$BACKUP/database.dump"
# Failure leaves the old files intact and the game stopped for operator recovery.
python3 scripts/world_admin.py migrate
if [ "$FISHING_BACKFILL" = --backfill-fishing ]; then
  WORLD_ID=$(psql -X -At -v ON_ERROR_STOP=1 -v world="$WORLD_NAME" <<'SQL'
SELECT id FROM yonder_worlds WHERE name=:'world' AND active;
SQL
)
  python3 scripts/world_admin.py fishing-habitats "$WORLD_ID"
fi
python3 scripts/world_admin.py ready
if [ -e /opt/yonder ]; then sudo -n mv /opt/yonder "$BACKUP/installation"; fi
sudo -n mv "$STAGE" /opt/yonder
# The runtime can read its release, but cannot replace code or read build sources.
sudo -n chown -R root:yonder /opt/yonder
sudo -n chmod -R g+rX,g-w,o-rwx /opt/yonder
sudo -n install -m 644 scripts/yonder.service /etc/systemd/system/yonder.service
sudo -n sed -i "s|EnvironmentFile=.*|EnvironmentFile=$ENV_FILE|" /etc/systemd/system/yonder.service
sudo -n systemd-analyze verify /etc/systemd/system/yonder.service
sudo -n systemctl daemon-reload
sudo -n systemctl enable yonder
sudo -n systemctl start yonder
for attempt in $(seq 1 600); do
  if /usr/local/bin/yonder-admin ping >/dev/null 2>&1 && \
    /usr/local/bin/yonder-admin eval 'is_pid(whereis(yonder_world)) andalso is_pid(whereis(yonder_db_pool)).' | grep -qx true && \
    ss -lntH 'sport = :4000' | grep -q .; then
    echo "Deploy complete. Backup: $BACKUP"
    exit 0
  fi
  sleep 1
done
sudo -n systemctl stop yonder
echo "Startup failed. Game stopped; inspect journalctl -u yonder. Backup: $BACKUP" >&2
exit 1

#!/usr/bin/env bash
# Install only a trusted precompiled release. Database/world must be provisioned.
set -euo pipefail
umask 077
cd "$(dirname "$0")"
INCOMING="$PWD"
exec 9>"$HOME/.yonder-deploy.lock"
flock -n 9 || { echo 'Another deployment is running.' >&2; exit 1; }
test "$(sha256sum release.tar.gz | awk '{print $1}')" = "${1:?Expected SHA-256 required}"
ENV_FILE="$HOME/.config/yonder/postgres.env"
set -a; source "$ENV_FILE"; set +a
mkdir -p "$HOME/yonder-backups"
STAGE=$(mktemp -d "$INCOMING/stage.XXXXXX")
tar xzf release.tar.gz -C "$STAGE"
test -x "$STAGE/bin/yonder"
if find "$STAGE" -type f \( -name '*.erl' -o -name '*.hrl' \) | grep -q .; then
  echo 'Refusing release containing Erlang source.' >&2; exit 1
fi
ERTS=("$STAGE"/erts-*/bin/erl)
test "${#ERTS[@]}" = 1
# Migrations use the incoming release's compiled code and packaged SQL.
admin_db() {
  RELEASE_ROOT="$STAGE" ADMIN_MODE="$1" "${ERTS[0]}" +S 2:2 -noshell -boot "$STAGE/releases/0.1.0/start_clean" -boot_var SYSTEM_LIB_DIR "$STAGE/lib" \
    -pa "$STAGE"/lib/*/ebin -eval '
    application:load(yonder),
    {ok,_}=application:ensure_all_started(epgsql),
    {ok,C}=epgsql:connect(#{host=>os:getenv("PGHOST"),port=>list_to_integer(os:getenv("PGPORT")),
      username=>os:getenv("PGUSER"),password=>os:getenv("PGPASSWORD"),database=>os:getenv("PGDATABASE")}),
    case os:getenv("ADMIN_MODE") of
      "world" ->
        {ok,[Config]}=file:consult(os:getenv("RELEASE_ROOT")++"/releases/0.1.0/sys.config"),
        Name=proplists:get_value(world_name,proplists:get_value(yonder,Config)),
        {ok,_,[{1}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_worlds w JOIN yonder_world_imports i ON i.world_id=w.id WHERE w.name=$1 AND w.active AND i.complete",[Name]);
      "migrate" -> ok=yonder_pg:migrate(C),ok=yonder_pg:ready(C)
    end,epgsql:close(C),halt().'
}
admin_db world
BACKUP=$(mktemp -d "$HOME/yonder-backups/deploy.XXXXXX")
echo "Deployment backup: $BACKUP"
pg_dump -Fc -f "$BACKUP/before-stop.dump"
sudo -n bash setup_runtime.sh
sudo -n install -m 755 yonder-admin /usr/local/bin/yonder-admin
if systemctl is-active --quiet yonder; then sudo -n systemctl stop yonder; fi
if ss -lntH 'sport = :4000' | grep -q .; then
  echo 'Port 4000 still occupied; refusing deployment.' >&2; exit 1
fi
pg_dump -Fc -f "$BACKUP/database.dump"
admin_db migrate
if sudo -n test -d /opt/yonder; then sudo -n mv /opt/yonder "$BACKUP/installation"; fi
sudo -n mv "$STAGE" /opt/yonder
sudo -n chown -R root:yonder /opt/yonder
sudo -n chmod -R g+rX,g-w,o-rwx /opt/yonder
sudo -n install -m 644 yonder.service /etc/systemd/system/yonder.service
sudo -n sed -i "s|EnvironmentFile=.*|EnvironmentFile=$ENV_FILE|" /etc/systemd/system/yonder.service
sudo -n systemd-analyze verify /etc/systemd/system/yonder.service
sudo -n systemctl daemon-reload
sudo -n systemctl enable --now yonder
for attempt in $(seq 1 600); do
  if /usr/local/bin/yonder-admin ping >/dev/null 2>&1 && \
    /usr/local/bin/yonder-admin eval 'is_pid(whereis(yonder_world)) andalso is_pid(whereis(yonder_db_pool)).' | grep -qx true && \
    ss -lntH 'sport = :4000' | grep -q .; then
    echo "Deploy complete. Backup: $BACKUP"; exit 0
  fi
  sleep 1
done
sudo -n systemctl stop yonder
echo "Startup failed; inspect journalctl -u yonder and $BACKUP." >&2
exit 1

#!/usr/bin/env bash
# Deploy the Yonder website to debian@server.
# Puma listens on 127.0.0.1:3001 so it does not clash with Teacher Planner on 3000.
# Usage: ./deploy.sh
set -euo pipefail

SERVER="debian@server"
REMOTE_DIR="/home/debian/yonder-web"
ENV_FILE="/home/debian/yonder-web.env"
SRC_DIR="$(cd "$(dirname "$0")/.." && pwd)"

if [[ "$(basename "$SRC_DIR")" != "web" || -d "$SRC_DIR/client" || -d "$SRC_DIR/server" || ! -f "$SRC_DIR/config.ru" ]]; then
  echo "refusing to sync: $SRC_DIR is not the Rails app (would risk copying client/ or server/)" >&2
  exit 1
fi

echo "==> Syncing $SRC_DIR to $SERVER:$REMOTE_DIR..."
# Only this Rails tree. Client zips, maps, and the Erlang/C++ trees stay off this host path.
rsync -az --delete \
  --exclude '.bundle' \
  --exclude 'log' \
  --exclude 'tmp' \
  --exclude 'storage' \
  --exclude 'vendor/bundle' \
  --exclude '*.zip' \
  --exclude '*.ymap' \
  --exclude '.DS_Store' \
  "$SRC_DIR/" "$SERVER:$REMOTE_DIR/"

echo "==> Remote install..."
ssh "$SERVER" "set -euo pipefail
mkdir -p '$REMOTE_DIR'/{log,tmp/pids,storage}
# Downloads are GitHub Releases, not files on this box.
find '$REMOTE_DIR/storage' '$REMOTE_DIR/public' -type f \( -name '*.zip' -o -name '*.ymap' \) -delete 2>/dev/null || true

if [ ! -f '$ENV_FILE' ]; then
  SECRET=\$(cd '$REMOTE_DIR' && ~/.rbenv/shims/ruby -e 'require \"securerandom\"; puts SecureRandom.hex(64)')
  umask 077
  cat > '$ENV_FILE' <<EOF
RAILS_ENV=production
RAILS_LOG_TO_STDOUT=true
APP_HOSTS=yonder.tonyo.tech
PORT=3001
PUMA_BIND=tcp://127.0.0.1:3001
PIDFILE=$REMOTE_DIR/tmp/pids/server.pid
FORCE_SSL=false
SECRET_KEY_BASE=\$SECRET
EOF
  echo '    wrote $ENV_FILE'
fi

cd '$REMOTE_DIR'
export RBENV_VERSION=4.0.6
export PATH=\"\$HOME/.rbenv/shims:\$HOME/.rbenv/bin:\$PATH\"
set -a
# shellcheck disable=SC1090
source '$ENV_FILE'
set +a
bundle config set --local without 'development:test'
bundle install --quiet
bin/rails tailwindcss:build
bin/rails assets:precompile
bin/rails db:prepare

sudo bash scripts/setup_runtime.sh
sudo cp deploy/yonder-web.service /etc/systemd/system/yonder-web.service
sudo systemctl daemon-reload
sudo systemctl enable --now yonder-web
sudo systemctl restart yonder-web

NGINX_SITE=/etc/nginx/sites-available/yonder.tonyo.tech
if [ ! -f \"\$NGINX_SITE\" ]; then
  sudo cp deploy/nginx/yonder.tonyo.tech.conf \"\$NGINX_SITE\"
  sudo ln -sfn \"\$NGINX_SITE\" /etc/nginx/sites-enabled/yonder.tonyo.tech
  sudo nginx -t
  sudo systemctl reload nginx
fi

if ! sudo test -f /etc/letsencrypt/live/yonder.tonyo.tech/fullchain.pem; then
  sudo certbot --nginx -d yonder.tonyo.tech --non-interactive --agree-tos --redirect --register-unsafely-without-email
fi

if sudo test -f /etc/letsencrypt/live/yonder.tonyo.tech/fullchain.pem; then
  sudo sed -i 's/^FORCE_SSL=.*/FORCE_SSL=true/' '$ENV_FILE'
  sudo systemctl restart yonder-web
fi

sleep 3
ss -lntp | grep 3001
curl -fsS http://127.0.0.1:3001/up >/dev/null
"

echo "==> Site: https://yonder.tonyo.tech"

#!/usr/bin/env bash
# Run as root after installing gems/assets and before restarting Puma.
set -euo pipefail
if ! id yonder-web >/dev/null 2>&1; then
  useradd --system --user-group --home-dir /var/lib/yonder-web --shell /usr/sbin/nologin yonder-web
fi
install -d -m 700 -o yonder-web -g yonder-web /var/lib/yonder-web
APP=/home/debian/yonder-web
chgrp -R yonder-web "$APP"
chmod -R g+rX,o-rwx "$APP"
for sub in log tmp storage; do
  mkdir -p "$APP/$sub"
  chown -R yonder-web:debian "$APP/$sub"
  chmod -R ug+rwX,o-rwx "$APP/$sub"
  find "$APP/$sub" -type d -exec chmod g+s {} +
done
# Installed Ruby and gems are shared read-only between the isolated web apps.
chmod -R a+rX /home/debian/.rbenv/versions/4.0.6

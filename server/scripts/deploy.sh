#!/usr/bin/env bash
# Deploy yonder server to production.
# Builds on the VPS so the bundled ERTS matches Linux (a Mac-built
# include_erts release will fail with "Exec format error").
# Usage: ./deploy.sh
set -euo pipefail

SERVER="debian@51.195.216.102"
REMOTE_SRC="/home/debian/yonder"
REMOTE_DIR="/opt/yonder"
SRC_DIR="$(cd "$(dirname "$0")/.." && pwd)"

echo "==> Syncing source to $SERVER:$REMOTE_SRC..."
rsync -az --delete \
  --exclude '_build' \
  --exclude 'data' \
  --exclude '.rebar3' \
  "$SRC_DIR/" "$SERVER:$REMOTE_SRC/"

echo "==> Building and starting on server..."
# Single remote command (no heredoc). rebar3/escript reads stdin, so a
# piped script would stop after the build and never extract/start.
ssh "$SERVER" "set -euo pipefail
cd '$REMOTE_SRC'
rebar3 as prod tar
TAR='$REMOTE_SRC/_build/prod/rel/yonder/yonder-0.1.0.tar.gz'
test -f \"\$TAR\"
mkdir -p '$REMOTE_DIR'
if [ -x '$REMOTE_DIR/bin/yonder' ]; then
  '$REMOTE_DIR/bin/yonder' stop 2>/dev/null || true
fi
rm -rf '$REMOTE_DIR'/erts-*
tar xzf \"\$TAR\" -C '$REMOTE_DIR'
cd '$REMOTE_DIR'
./bin/yonder daemon
./bin/yonder ping
ss -lntp | grep 4000
"

echo "==> Deploy complete! Server running at 51.195.216.102:4000"

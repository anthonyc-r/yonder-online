#!/usr/bin/env bash
# Deploy yonder server to production
# Usage: ./deploy.sh
set -euo pipefail

SERVER="debian@51.195.216.102"
REMOTE_DIR="/opt/yonder"
RELEASE_TAR="_build/prod/rel/yonder/yonder-0.1.0.tar.gz"

echo "==> Building prod release..."
cd "$(dirname "$0")/.."
rebar3 as prod tar

echo "==> Uploading release to $SERVER..."
ssh "$SERVER" "mkdir -p $REMOTE_DIR"
scp "$RELEASE_TAR" "$SERVER:$REMOTE_DIR/yonder-0.1.0.tar.gz"

echo "==> Extracting and restarting on server..."
ssh "$SERVER" bash <<'EOF'
cd /opt/yonder
# Stop existing if running
./bin/yonder stop 2>/dev/null || true
tar xzf yonder-0.1.0.tar.gz
./bin/yonder daemon
echo "Server started."
EOF

echo "==> Deploy complete! Server running at 51.195.216.102:4000"

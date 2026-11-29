#!/usr/bin/env bash
# Upload a Linux/amd64 production release; never uploads project source.
set -euo pipefail
SERVER="${SERVER:-ubuntu@yonder-server}"
ARCHIVE="${1:?Usage: deploy_release.sh /path/to/yonder-linux-amd64.tar.gz}"
test -f "$ARCHIVE"
SCRIPTS="$(cd "$(dirname "$0")" && pwd)"
REMOTE_HOME=$(ssh "$SERVER" 'printf "%s" "$HOME"')
REMOTE_STAGE="$REMOTE_HOME/yonder-releases/$(date -u +%Y%m%dT%H%M%SZ)-$$"
ssh "$SERVER" "umask 077; mkdir -p '$REMOTE_STAGE'"
scp "$ARCHIVE" "$SERVER:$REMOTE_STAGE/release.tar.gz"
scp "$SCRIPTS/deploy_release_remote.sh" "$SCRIPTS/setup_runtime.sh" \
  "$SCRIPTS/yonder-admin" "$SCRIPTS/yonder.service" "$SERVER:$REMOTE_STAGE/"
EXPECTED=$(shasum -a 256 "$ARCHIVE" | awk '{print $1}')
ssh "$SERVER" "bash '$REMOTE_STAGE/deploy_release_remote.sh' '$EXPECTED'"

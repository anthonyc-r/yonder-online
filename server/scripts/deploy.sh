#!/usr/bin/env bash
# Build on Linux so the bundled ERTS matches the target machine.
# Usage: ./server/scripts/deploy.sh [--prepare-only | --backfill-fishing]
set -euo pipefail
SERVER="${SERVER:-debian@server}"
SRC_DIR="$(cd "$(dirname "$0")/.." && pwd)"
MODE=--deploy
FISHING_BACKFILL=""
for arg in "$@"; do
  case "$arg" in
    --deploy|--prepare-only) MODE="$arg" ;;
    --backfill-fishing) FISHING_BACKFILL="$arg" ;;
    *) echo "Usage: $0 [--prepare-only | --backfill-fishing]" >&2; exit 2 ;;
  esac
done
if [ "$MODE" = --prepare-only ] && [ -n "$FISHING_BACKFILL" ]; then
  echo 'Habitat backfill requires a deployment, not prepare-only.' >&2; exit 2
fi
# A unique source directory avoids overwriting a build from another invocation.
REMOTE_HOME=$(ssh "$SERVER" 'printf "%s" "$HOME"')
REMOTE_SRC="$REMOTE_HOME/yonder-builds/$(date -u +%Y%m%dT%H%M%SZ)-$$"
ssh "$SERVER" "mkdir -p '$REMOTE_SRC'"
rsync -az --exclude '_build' --exclude 'data' --exclude '.rebar3' \
  --exclude '*.crashdump' --exclude '*.dump' --exclude '.env*' \
  "$SRC_DIR/" "$SERVER:$REMOTE_SRC/"
# Execute a file: escript/rebar3 may consume stdin from a piped shell script.
ssh "$SERVER" "bash '$REMOTE_SRC/scripts/deploy_remote.sh' '$MODE' '$FISHING_BACKFILL'"

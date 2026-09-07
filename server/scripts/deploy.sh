#!/usr/bin/env bash
# Build on Linux so the bundled ERTS matches the target machine.
# Usage: ./server/scripts/deploy.sh [--prepare-only]
set -euo pipefail
SERVER="${SERVER:-debian@server}"
SRC_DIR="$(cd "$(dirname "$0")/.." && pwd)"
MODE="${1:---deploy}"
case "$MODE" in --deploy|--prepare-only) ;; *) echo "Usage: $0 [--prepare-only]" >&2; exit 2 ;; esac
# A unique source directory avoids overwriting a build from another invocation.
REMOTE_SRC="/home/debian/yonder-builds/$(date -u +%Y%m%dT%H%M%SZ)-$$"
ssh "$SERVER" "mkdir -p '$REMOTE_SRC'"
rsync -az --exclude '_build' --exclude 'data' --exclude '.rebar3' \
  --exclude '*.crashdump' --exclude '*.dump' --exclude '.env*' \
  "$SRC_DIR/" "$SERVER:$REMOTE_SRC/"
# Execute a file: escript/rebar3 may consume stdin from a piped shell script.
ssh "$SERVER" "bash '$REMOTE_SRC/scripts/deploy_remote.sh' '$MODE'"

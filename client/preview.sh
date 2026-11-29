#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")" && pwd)"
scene="${1:-building}"
if [[ $# -gt 0 ]]; then shift; fi
exec "$root/run.sh" --asset-preview "$scene" "$@"

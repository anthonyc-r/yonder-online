#!/bin/bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
python="${YONDER_TRAILER_PYTHON:-python3}"
if [[ -z "${YONDER_TRAILER_PYTHON:-}" && -x "$project_root/tools/trailer-encoder/bin/python" ]]; then
    python="$project_root/tools/trailer-encoder/bin/python"
fi
if [[ "$(uname -s)" == Darwin ]]; then
    local_layers="$project_root/tools/vulkan/validation/vulkan-validationlayers/1.4.357.0/share/vulkan/explicit_layer.d"
    if [[ -d "$local_layers" && -z "${VK_LAYER_PATH:-}" ]]; then export VK_LAYER_PATH="$local_layers"; fi
fi
exec "$python" "$project_root/client/scripts/render_trailer.py" --build-dir "${YONDER_BUILD_DIR:-$project_root/client/build}" "$@"

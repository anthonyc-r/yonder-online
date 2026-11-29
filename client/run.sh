#!/bin/bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
build_dir="${YONDER_BUILD_DIR:-$project_root/client/build}"
build_type="${YONDER_BUILD_TYPE:-Release}"
cmake -S "$project_root/client" -B "$build_dir" -DCMAKE_BUILD_TYPE="$build_type"
cmake --build "$build_dir" --target yonder_client --config "$build_type" -j 6
binary="$build_dir/bin/yonder_client"
if [[ ! -x "$binary" ]]; then binary="$build_dir/bin/yonder_client.exe"; fi
if [[ ! -x "$binary" ]]; then binary="$build_dir/bin/$build_type/yonder_client.exe"; fi
if [[ "$(uname -s)" == Darwin ]]; then
    # Optional local validation layers; runtime SDK discovery also works on direct launches.
    local_layers="$project_root/tools/vulkan/validation/vulkan-validationlayers/1.4.357.0/share/vulkan/explicit_layer.d"
    if [[ -d "$local_layers" && -z "${VK_LAYER_PATH:-}" ]]; then export VK_LAYER_PATH="$local_layers"; fi
fi
exec "$binary" "$@"

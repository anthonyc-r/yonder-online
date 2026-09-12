#!/bin/bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/../.." && pwd)"
build_dir="${YONDER_VULKAN_BUILD_DIR:-$project_root/client/build-vulkan}"
if [[ ! -f "$build_dir/CMakeCache.txt" ]]; then
    echo "Configure the Vulkan lab first; see client/vulkan/README.md." >&2
    exit 1
fi
cmake --build "$build_dir" --config Release -j 6
binary="$build_dir/yonder_vulkan_lab"
if [[ ! -x "$binary" ]]; then binary="$build_dir/Release/yonder_vulkan_lab.exe"; fi
args=()
if [[ "$(uname -s)" == Darwin ]]; then
    library="$(sed -n 's/^Vulkan_LIBRARY:FILEPATH=//p' "$build_dir/CMakeCache.txt")"
    if [[ -z "$library" ]]; then
        library="$(sed -n 's/^Vulkan_LIBRARY:UNINITIALIZED=//p' "$build_dir/CMakeCache.txt")"
    fi
    if [[ -n "$library" ]]; then args+=(--vulkan-library "$library"); fi
    # Local development toolchain, if present. SDK/system setups retain their configuration.
    local_icd="$project_root/tools/vulkan/MoltenVK/MoltenVK/dynamic/dylib/macOS/MoltenVK_icd.json"
    if [[ -f "$local_icd" && -z "${VK_DRIVER_FILES:-}" && -z "${VK_ICD_FILENAMES:-}" ]]; then
        export VK_DRIVER_FILES="$local_icd"
    fi
    local_layers="$project_root/tools/vulkan/validation/vulkan-validationlayers/1.4.357.0/share/vulkan/explicit_layer.d"
    if [[ -d "$local_layers" && -z "${VK_LAYER_PATH:-}" ]]; then export VK_LAYER_PATH="$local_layers"; fi
fi
exec "$binary" "${args[@]}" "$@"

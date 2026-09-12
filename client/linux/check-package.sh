#!/usr/bin/env bash
# Run from any directory. Requires Xvfb and Mesa; no server/account is needed.
set -euo pipefail
ARCHIVE="$(realpath "${1:?Usage: check-package.sh archive.tar.gz}")"
CHECK="$(mktemp -d)"
trap 'chmod -R u+w "$CHECK"; rm -rf "$CHECK"' EXIT
mkdir -p "$CHECK/moved package" "$CHECK/home" "$CHECK/unrelated working directory"
tar -xzf "$ARCHIVE" -C "$CHECK/moved package"
PACKAGE="$CHECK/moved package/Yonder-linux"
unset LD_LIBRARY_PATH

# Installation must contain compiled Vulkan shaders, never renderer plugins/scripts.
legacy="$(find "$PACKAGE" -type f \( -iname 'libOgre*.so*' -o -iname 'ogre.cfg' -o -name 'plugins.cfg' -o -name 'resources.cfg' \
    -o -name 'RenderSystem_*' -o -name 'Plugin_*' -o -name 'Codec_*' \
    -o -name '*.compositor' -o -name '*.material' -o -name '*.program' \
    -o -name '*.vert' -o -name '*.frag' -o -name '*.hlsl' -o -name '*.inc' \))"
if [[ -n "$legacy" ]]; then
    echo "Legacy renderer files in package: $legacy" >&2
    exit 1
fi
for shader in world.vert world.frag terrain-surface.frag shadow.vert shadow.frag \
    cull.comp reset.comp depth-pyramid.comp outline.vert outline.frag atmosphere.comp atmosphere.frag; do
    [[ -s "$PACKAGE/shaders/$shader.spv" ]] || { echo "Missing shader: $shader" >&2; exit 1; }
done

while IFS= read -r -d '' binary; do
    dependencies="$(ldd "$binary")"
    if [[ "$dependencies" == *'not found'* ]]; then
        echo "$dependencies" >&2
        exit 1
    fi
    rpath="$(patchelf --print-rpath "$binary")"
    if [[ "$rpath" != '$ORIGIN' && "$rpath" != '$ORIGIN/lib' ]]; then
        echo "Non-portable RPATH in $binary: $rpath" >&2
        exit 1
    fi
done < <(find "$PACKAGE" -type f \( -name Yonder -o -name '*.so*' \) -print0)

chmod -R a-w "$PACKAGE"
cd "$CHECK/unrelated working directory"
export YONDER_SETTINGS_DIR="$CHECK/home" SDL_VIDEODRIVER=x11
export XDG_CACHE_HOME="$CHECK/home/.cache"
mkdir -p "$XDG_CACHE_HOME"
# CI uses software Vulkan rendering. Allow cold shader compilation and all 180
# frames (including both resize events) without imposing a hardware-GPU budget.
echo 'Running relocated package: 180 frames with validation and resizing (300s limit).'
if timeout --kill-after=15s 300s xvfb-run -a -s '-screen 0 1280x720x24' \
    "$PACKAGE/Yonder" --demo --frames 180 --validation --resize-test 2>&1 | tee "$CHECK/smoke.log"; then
    :
else
    status=$?
    if [[ "$status" == 124 || "$status" == 137 ]]; then
        echo 'Relocated package smoke test exceeded its 300s limit.' >&2
    else
        echo "Relocated package smoke test failed with exit code $status." >&2
    fi
    exit "$status"
fi
rg -q '^Client frames=180 .* validation_errors=0$' "$CHECK/smoke.log"
if rg -i 'Validation Error|VUID-|^Yonder:|^Asset .*:' "$CHECK/smoke.log"; then exit 1; fi
echo 'Relocated Linux package passed dependency and graphics checks.'

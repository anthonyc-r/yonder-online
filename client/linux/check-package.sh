#!/usr/bin/env bash
# Check a relocated archive without a display, GPU, server or account.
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
for shader in world.vert world.frag bark.frag water.frag ocean-water.frag distant.vert distant.tesc distant.tese terrain-surface.frag shadow.vert shadow.frag \
    cull.comp reset.comp depth-pyramid.comp outline.vert outline.frag atmosphere.comp atmosphere.frag present.frag; do
    [[ -s "$PACKAGE/shaders/$shader.spv" ]] || { echo "Missing shader: $shader" >&2; exit 1; }
done
[[ -s "$PACKAGE/licenses/FidelityFX-FSR2.txt" ]] || { echo 'Missing FSR 2 license' >&2; exit 1; }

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
export YONDER_SETTINGS_DIR="$CHECK/home"
# Verify loader startup without creating a Vulkan window. Visual checks are manual.
"$PACKAGE/Yonder" --help 2>&1 | tee "$CHECK/startup.log"
rg -q '^Yonder Vulkan client' "$CHECK/startup.log"
echo 'Relocated Linux package passed dependency, shader and startup checks.'

#!/usr/bin/env bash
# Run from any directory. Requires Xvfb and Mesa; no server/account is needed.
set -euo pipefail
ARCHIVE="$(realpath "${1:?Usage: check-package.sh archive.tar.gz}")"
CHECK="$(mktemp -d)"
trap 'chmod -R u+w "$CHECK"; rm -rf "$CHECK"' EXIT
mkdir -p "$CHECK/moved package" "$CHECK/home" "$CHECK/unrelated working directory"
tar -xzf "$ARCHIVE" -C "$CHECK/moved package"
PACKAGE="$CHECK/moved package/Yonder-linux"
unset LD_LIBRARY_PATH OGRE_PLUGIN_DIR OGRE_CONFIG_DIR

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
export HOME="$CHECK/home" LIBGL_ALWAYS_SOFTWARE=1 SDL_VIDEODRIVER=x11
export XDG_CACHE_HOME="$CHECK/home/.cache"
mkdir -p "$XDG_CACHE_HOME"
timeout 90s xvfb-run -a -s '-screen 0 1280x720x24' \
    "$PACKAGE/Yonder" --smoke-test 2>&1 | tee "$CHECK/smoke.log"
grep -q 'Yonder graphics smoke test passed' "$CHECK/smoke.log"
test -s "$HOME/.yonder/ogre.log"
if grep -Ei 'error:|OGRE EXCEPTION|failed|does not exist|cannot compile' "$HOME/.yonder/ogre.log"; then
    echo 'Graphics log contains errors; refusing to ship the package.' >&2
    exit 1
fi
echo 'Relocated Linux package passed dependency and graphics checks.'

#!/usr/bin/env bash
# Make a Yonder.app relocatable: sibling dylibs via @loader_path / @executable_path,
# no absolute build-tree rpaths, no CMake leftovers in Contents/MacOS.
set -euo pipefail

APP="${1:?usage: fixup_bundle.sh Yonder.app}"
MACOS="$APP/Contents/MacOS"
test -d "$MACOS"

rm -rf "$MACOS/cmake" "$MACOS/pkgconfig"
rm -f "$MACOS"/*.a "$MACOS"/*.cfg

has_rpath() {
    local bin="$1" rpath="$2"
    otool -l "$bin" | awk -v want="$rpath" '
        /LC_RPATH/ { p=1; next }
        p && /path/ { if ($2 == want) found=1; p=0 }
        END { exit found ? 0 : 1 }
    '
}

add_rpath() {
    local bin="$1" rpath="$2"
    if has_rpath "$bin" "$rpath"; then
        return 0
    fi
    install_name_tool -add_rpath "$rpath" "$bin"
}

strip_abs_rpaths() {
    local bin="$1"
    local paths
    paths=$(otool -l "$bin" | awk '
        /LC_RPATH/ { p=1; next }
        p && /path/ { print $2; p=0 }
    ')
    local p
    for p in $paths; do
        case "$p" in
            /*) install_name_tool -delete_rpath "$p" "$bin" || true ;;
        esac
    done
}

EXE="$MACOS/Yonder"
if [[ ! -f "$EXE" ]]; then
    echo "fixup_bundle: missing $EXE" >&2
    exit 1
fi

strip_abs_rpaths "$EXE"
add_rpath "$EXE" "@executable_path"

shopt -s nullglob
for f in "$MACOS"/*.dylib; do
    if [[ -L "$f" ]]; then
        continue
    fi
    strip_abs_rpaths "$f"
    add_rpath "$f" "@loader_path"
done

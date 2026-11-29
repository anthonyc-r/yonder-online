#!/usr/bin/env bash
# Build a macOS .icns from a square PNG.
set -euo pipefail

SRC="${1:?usage: make_icns.sh icon.png out.icns}"
OUT="${2:?usage: make_icns.sh icon.png out.icns}"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/yonder-iconset.XXXXXX")"
ICONSET="$TMP/Yonder.iconset"
mkdir -p "$ICONSET"

resize() {
    local px="$1" name="$2"
    sips -z "$px" "$px" "$SRC" --out "$ICONSET/$name" >/dev/null
}

resize 16   icon_16x16.png
resize 32   icon_16x16@2x.png
resize 32   icon_32x32.png
resize 64   icon_32x32@2x.png
resize 128  icon_128x128.png
resize 256  icon_128x128@2x.png
resize 256  icon_256x256.png
resize 512  icon_256x256@2x.png
resize 512  icon_512x512.png
resize 1024 icon_512x512@2x.png

mkdir -p "$(dirname "$OUT")"
iconutil -c icns "$ICONSET" -o "$OUT"
rm -rf "$TMP"

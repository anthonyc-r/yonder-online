#!/usr/bin/env bash
# Build a portable Yonder.app and zip it into dist/.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
BUILD="${YONDER_BUILD_DIR:-$ROOT/client/build}"
DIST="$ROOT/dist"
APP_NAME="Yonder.app"

echo "==> Configuring Release client..."
cmake -S "$ROOT/client" -B "$BUILD" -DCMAKE_BUILD_TYPE=Release

echo "==> Building..."
cmake --build "$BUILD" -j "$(sysctl -n hw.ncpu)" --target yonder_client

SRC_APP="$BUILD/bin/$APP_NAME"
test -d "$SRC_APP"

echo "==> Copying to dist..."
rm -rf "$DIST/$APP_NAME" "$DIST/Yonder-macos.zip"
mkdir -p "$DIST"
ditto "$SRC_APP" "$DIST/$APP_NAME"

echo "==> Ad-hoc signing..."
# Unsigned / ad-hoc apps still need a right-click Open the first time on a
# new Mac. A Developer ID + notarization would skip that.
find "$DIST/$APP_NAME" -name '*.dylib' -type f -print0 \
    | xargs -0 -n1 codesign --force --sign - --timestamp=none
codesign --force --sign - --timestamp=none "$DIST/$APP_NAME/Contents/MacOS/Yonder"
codesign --force --sign - --timestamp=none "$DIST/$APP_NAME"

echo "==> Zipping..."
ditto -c -k --keepParent "$DIST/$APP_NAME" "$DIST/Yonder-macos.zip"

echo "==> $DIST/$APP_NAME"
echo "==> $DIST/Yonder-macos.zip"
du -sh "$DIST/$APP_NAME" "$DIST/Yonder-macos.zip"

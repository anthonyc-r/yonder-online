#!/usr/bin/env bash
# Build an extract-and-run Linux archive. Build on the oldest supported distro.
set -euo pipefail
if [[ "$(uname -s)" != Linux ]]; then
    echo 'Build this package on Linux (or run the Package Linux client action).' >&2
    exit 1
fi
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
BUILD="${YONDER_BUILD_DIR:-$ROOT/client/build-linux}"
DIST="$ROOT/dist"
STAGE="$DIST/Yonder-linux"
ARCHIVE="$DIST/Yonder-linux-$(uname -m).tar.gz"
command -v patchelf >/dev/null

cmake -S "$ROOT/client" -B "$BUILD" -G Ninja -DCMAKE_BUILD_TYPE=Release
cmake --build "$BUILD" --target yonder_client --parallel "${CMAKE_BUILD_PARALLEL_LEVEL:-$(nproc)}"

rm -rf "$STAGE"
mkdir -p "$STAGE/lib" "$STAGE/Media"
cmake "-DMANIFEST=$BUILD/linux-package-Release.cmake" "-DSTAGE=$STAGE" \
    -P "$ROOT/client/linux/bundle-libs.cmake"
cp "$BUILD/linux-plugins.cfg" "$STAGE/plugins.cfg"
cp "$ROOT/client/linux/resources.cfg" "$STAGE/"
cp "$ROOT/client/macos/Yonder.png" "$STAGE/"
cp -R "$ROOT/client/assets" "$STAGE/"
cp -R "$BUILD/_deps/ogre-src/Media/Main" "$BUILD/_deps/ogre-src/Media/RTShaderLib" "$STAGE/Media/"
cp "$ROOT/client/linux/README.txt" "$STAGE/"

# Remove build-machine RPATHs from every ELF object, including transitive libs.
patchelf --set-rpath '$ORIGIN/lib' "$STAGE/Yonder"
while IFS= read -r -d '' lib; do
    patchelf --set-rpath '$ORIGIN' "$lib"
done < <(find "$STAGE/lib" -type f -name '*.so*' -print0)

tar -czf "$ARCHIVE" -C "$DIST" Yonder-linux
echo "==> $ARCHIVE"
du -sh "$STAGE" "$ARCHIVE"

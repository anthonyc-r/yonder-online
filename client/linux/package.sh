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
mkdir -p "$STAGE/lib" "$STAGE/Media" "$STAGE/licenses"
cmake "-DMANIFEST=$BUILD/linux-package-Release.cmake" "-DSTAGE=$STAGE" \
    "-DLIBRARY_LIST=$BUILD/linux-bundled-libraries.txt" \
    -P "$ROOT/client/linux/bundle-libs.cmake"
cp "$BUILD/linux-plugins.cfg" "$STAGE/plugins.cfg"
cp "$ROOT/client/linux/resources.cfg" "$STAGE/"
cp "$ROOT/client/macos/Yonder.png" "$STAGE/"
cp -R "$ROOT/client/assets" "$STAGE/"
cp -R "$BUILD/_deps/ogre-src/Media/Main" "$BUILD/_deps/ogre-src/Media/RTShaderLib" "$STAGE/Media/"
cp "$ROOT/client/linux/README.txt" "$STAGE/"
cp "$BUILD/_deps/ogre-src/LICENSE" "$STAGE/licenses/Ogre.txt"
cp "$BUILD/_deps/sdl2-src/LICENSE.txt" "$STAGE/licenses/SDL2.txt"
# Ogre also compiles these dependencies into its own libraries.
for dependency in "$BUILD"/_deps/ogre-build/{pugixml,imgui,freetype}-*; do
    [[ -d "$dependency" ]] || continue
    while IFS= read -r -d '' notice; do
        cp "$notice" "$STAGE/licenses/$(basename "$dependency")-$(basename "$notice")"
    done < <(find "$dependency" -maxdepth 2 -type f \
        \( -iname 'license*' -o -iname 'copying*' -o -name FTL.TXT -o -name GPLv2.TXT \) -print0)
done
# Include distribution copyright notices for the bundled supporting libraries.
if command -v dpkg-query >/dev/null; then
    while IFS= read -r lib; do
        ownership="$(dpkg-query -S "$lib" "$(realpath "$lib")" 2>/dev/null | head -n 1 || true)"
        owner="${ownership%%: /*}"
        package="${owner%%:*}"
        if [[ -n "$package" && -f "/usr/share/doc/$package/copyright" ]]; then
            cp -L "/usr/share/doc/$package/copyright" "$STAGE/licenses/$package.txt"
        fi
    done < "$BUILD/linux-bundled-libraries.txt"
fi

# Remove build-machine RPATHs from every ELF object, including transitive libs.
patchelf --set-rpath '$ORIGIN/lib' "$STAGE/Yonder"
while IFS= read -r -d '' lib; do
    patchelf --set-rpath '$ORIGIN' "$lib"
done < <(find "$STAGE/lib" -type f -name '*.so*' -print0)

tar -czf "$ARCHIVE" -C "$DIST" Yonder-linux
echo "==> $ARCHIVE"
du -sh "$STAGE" "$ARCHIVE"

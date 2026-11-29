#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
build="${YONDER_BUILD_DIR:-$root/client/build}"
cmake -S "$root/client" -B "$build" -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES="${YONDER_MACOS_ARCH:-x86_64}"
cmake --build "$build" --target yonder_client -j "$(sysctl -n hw.ncpu)"
python3 "$root/client/macos/bundle.py" "$build" "$root/dist/Yonder.app"
ditto --norsrc --noextattr -c -k --keepParent "$root/dist/Yonder.app" "$root/dist/Yonder-macos.zip"
echo "$root/dist/Yonder-macos.zip"

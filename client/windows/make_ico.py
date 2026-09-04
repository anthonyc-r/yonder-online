#!/usr/bin/env python3
"""Build a multi-size .ico from a square PNG using PNG-compressed ICO images."""
import struct
import subprocess
import sys
import tempfile
from pathlib import Path


def resize_png(src: Path, dest: Path, px: int) -> None:
    dest.parent.mkdir(parents=True, exist_ok=True)
    try:
        subprocess.run(
            ["sips", "-z", str(px), str(px), str(src), "--out", str(dest)],
            check=True,
            capture_output=True,
        )
        return
    except (FileNotFoundError, subprocess.CalledProcessError):
        pass
    try:
        from PIL import Image
    except ImportError as e:
        raise SystemExit(
            "need sips (macOS) or Pillow to resize the icon PNG"
        ) from e
    img = Image.open(src).convert("RGBA")
    img = img.resize((px, px), Image.Resampling.LANCZOS)
    img.save(dest, format="PNG")


def write_ico(pngs: list[tuple[int, bytes]], dest: Path) -> None:
    count = len(pngs)
    offset = 6 + 16 * count
    buf = bytearray()
    buf += struct.pack("<HHH", 0, 1, count)
    entries = bytearray()
    data = bytearray()
    for px, png in pngs:
        w = 0 if px >= 256 else px
        h = 0 if px >= 256 else px
        entries += struct.pack("<BBBBHHII", w, h, 0, 0, 1, 32, len(png), offset)
        data += png
        offset += len(png)
    dest.parent.mkdir(parents=True, exist_ok=True)
    dest.write_bytes(bytes(buf + entries + data))


def main() -> int:
    if len(sys.argv) != 3:
        print("usage: make_ico.py icon.png out.ico", file=sys.stderr)
        return 2
    src = Path(sys.argv[1])
    dest = Path(sys.argv[2])
    sizes = (16, 32, 48, 256)
    with tempfile.TemporaryDirectory() as tmp:
        pngs = []
        for px in sizes:
            out = Path(tmp) / f"icon_{px}.png"
            resize_png(src, out, px)
            pngs.append((px, out.read_bytes()))
        write_ico(pngs, dest)
    print(dest)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

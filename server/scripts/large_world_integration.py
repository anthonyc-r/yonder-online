#!/usr/bin/env python3
"""Opt-in YMAP v5/v6 import and runtime residency gate; isolated databases only.

Use --extent 32768 --height 64 for a quick 128km-wide smoke test. Omit height
for a full square qualification (about 20GB of source data at 32768 tiles).
Use --source PATH to import and run an existing generated map, including trees.
"""
import argparse
import json
import shutil
from pathlib import Path
import struct
import subprocess
import tempfile
from isolated_pg import IsolatedPostgres


def repeat(out, record, count):
    block = record * 65536
    while count:
        n = min(count, 65536)
        out.write(block[:n * len(record)])
        count -= n


def run(extent=None, height=None, timeout=7200, source=None):
    if source is not None:
        source = source.resolve(strict=True)
        with source.open("rb") as stream:
            magic, version, extent, height = struct.unpack("<4sHHH", stream.read(10))
        if magic != b"YMAP" or not 1 <= version <= 6 or extent < 1 or height < 1:
            raise ValueError("source must be a supported YMAP file")
    height = height or extent
    database = IsolatedPostgres()
    try:
        with database, tempfile.TemporaryDirectory(prefix="yonder-large-world-") as directory:
            path = Path(directory) / "large.ymap"
            if source is not None:
                path.symlink_to(source)
            else:
                write_flat_map(path, extent, height)
            result = subprocess.run(["escript", str(Path(__file__).with_suffix(".escript")), directory, str(extent), str(height)],
                env=database.env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=timeout)
            if result.returncode:
                raise RuntimeError(result.stdout[-10000:])
            report = json.loads(next(line[7:] for line in result.stdout.splitlines() if line.startswith("RESULT ")))
            report["source_bytes"] = path.stat().st_size
            report["source"] = str(source) if source is not None else "synthetic_flat_map"
            return report
    finally:
        # Never remove files while a fixture server may still be running.
        if not database.running:
            shutil.rmtree(database.root)


def write_flat_map(path, extent, height):
    with path.open("wb") as out:
        out.write(struct.pack("<4sHHHfffI", b"YMAP", 5, extent, height, extent/2+.1, height/2+.1, 0, 3))
        out.write(struct.pack("<IQ", 1, (extent+1)*(height+1)*9))
        repeat(out, struct.pack("<iBi", 400, 2, 100), (extent+1)*(height+1))
        chunks = ((extent+31)//32)*((height+31)//32)
        out.write(struct.pack("<IQ", 4, 44+extent*height*9+chunks*2))
        out.write(struct.pack("<HHI32sI", 1, 9, 1, bytes(32), 0))
        repeat(out, bytes([0,12,100,100,0,2,0,100,2]), extent*height)
        repeat(out, bytes(2), chunks)
        out.write(struct.pack("<IQ", 3, extent*height))
        repeat(out, bytes(1), extent*height)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--extent", type=int, choices=[1024,8000,8192,32000,32768], action="append")
    parser.add_argument("--height", type=int)
    parser.add_argument("--source", type=Path, help="existing YMAP to qualify in an isolated database")
    parser.add_argument("--timeout", type=int, default=7200)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    if args.height is not None and not 1 <= args.height <= 65535:
        parser.error("height must be between 1 and 65535 tiles")
    if args.source is not None and (args.extent is not None or args.height is not None):
        parser.error("--source reads dimensions from the map; omit --extent and --height")
    results=[]
    for extent in [None] if args.source is not None else args.extent or [8000,8192]:
        value=run(extent,args.height,args.timeout,args.source);results.append(value);print(json.dumps(value), flush=True)
        args.output.write_text(json.dumps({"passed":all(r["passed"] for r in results),"qualification":False,"worlds":results},indent=2)+"\n")

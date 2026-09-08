#!/usr/bin/env python3
"""Opt-in full 8000/8192 import and runtime residency gate; isolated databases only."""
import argparse
import json
from pathlib import Path
import struct
import subprocess
import tempfile
from isolated_pg import IsolatedPostgres

def run(extent):
    with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-large-world-") as directory:
        path = Path(directory) / "large.ymap"
        count = (extent + 1) ** 2
        with path.open("wb") as out:
            out.write(struct.pack("<4sHHHfffI", b"YMAP", 2, extent, extent, extent/2+.1, extent/2+.1, 0, 1))
            out.write(struct.pack("<II", 1, count*5))
            block = struct.pack("<hBh", 80, 2, 20)*65536
            while count:
                n = min(count, 65536)
                out.write(block[:n*5])
                count -= n
        result = subprocess.run(["escript", str(Path(__file__).with_suffix(".escript")), directory, str(extent)],
            env=database.env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=600)
        if result.returncode:
            raise RuntimeError(result.stdout[-10000:])
        return json.loads(next(line[7:] for line in result.stdout.splitlines() if line.startswith("RESULT ")))
if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--extent", type=int, choices=[8000,8192], action="append")
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    results=[]
    for extent in args.extent or [8000,8192]:
        value=run(extent);results.append(value);print(json.dumps(value), flush=True)
        args.output.write_text(json.dumps({"passed":all(r["passed"] for r in results),"qualification":False,"worlds":results},indent=2)+"\n")

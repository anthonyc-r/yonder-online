#!/usr/bin/env python3
"""Start a temporary PostgreSQL cluster, run integration checks, stop it.

No existing database is used. The data/log directory is retained for debugging.
"""
import argparse
import json
import os
import platform
from pathlib import Path
import shlex
import struct
import subprocess
import sys
import tempfile
import time


def admin_checks(binaries, port, root):
    """Exercise the actual administrative commands, including failed reset rollback."""
    env = dict(os.environ, PGHOST="127.0.0.1", PGPORT=str(port), PGUSER="yonder_test", PGDATABASE="postgres")
    script = str(Path(__file__).with_name("world_admin.py"))

    def admin(*args, success=True):
        result = subprocess.run([sys.executable, script, "--pg-bin", str(binaries), *map(str, args)],
                                env=env, capture_output=True, text=True)
        if success:
            if result.returncode:
                raise RuntimeError(result.stdout + result.stderr)
            return json.loads(result.stdout)
        assert result.returncode != 0, result.stdout

    def query(sql, database="postgres"):
        return subprocess.check_output([str(binaries/"psql"), "-X", "-A", "-t", "--set", "ON_ERROR_STOP=1",
                                        "--dbname", database, "--command", sql], env=env, text=True).strip()

    fixture = root/"map.ymap"
    width, height = 65, 34
    terrain = b"".join(struct.pack("<hBh", x+y, 0, 0) for y in range(height+1) for x in range(width+1))
    trees = struct.pack("<I", 2) + b"".join(struct.pack("<IBBHHHHBB", i+1, 0, 3, x, y, 0, 0, 0, 128)
                                           for i, (x, y) in enumerate([(0, 0), (64, 33)]))
    header = struct.pack("<4sHHHfffI", b"YMAP", 2, width, height, 1.0, 2.0, 0.0, 2)
    fixture.write_bytes(header + struct.pack("<II", 1, len(terrain)) + terrain + struct.pack("<II", 2, len(trees)) + trees)
    first = admin("prepare", "admin-fixture", fixture)
    assert first["chunks"] == 6 and first["trees"] == 2 and not first["active"]
    old = first["world_id"]
    admin("publish", old)
    admin("publish", old, success=False)
    assert query(f"SELECT sum(octet_length(snapshot)) FROM yonder_chunks WHERE world_id='{old}'") == str((width+1)*(height+1)*9)
    assert query(f"SELECT count(*) FROM yonder_entities WHERE world_id='{old}' AND chunk_x=2 AND chunk_y=1") == "1"
    # Invalid terrain leaves a draft and the active world untouched.
    malformed = root/"invalid.ymap"
    damaged = bytearray(fixture.read_bytes())
    damaged[26+8+len(terrain)-3] = 99
    malformed.write_bytes(damaged)
    admin("prepare", "admin-fixture", malformed, success=False)
    assert query(f"SELECT active FROM yonder_worlds WHERE id='{old}'") == "t"
    # Duplicates spanning importer batches must be rejected by indexed storage.
    duplicate = root/"duplicate.ymap"
    duplicate.write_bytes(header + struct.pack("<II", 1, len(terrain)) + terrain + struct.pack("<II", 2, len(trees))
                          + struct.pack("<I", 2) + trees[4:20] + trees[4:20])
    admin("prepare", "admin-fixture", duplicate, success=False)
    assert query("SELECT count(*) FROM yonder_worlds w JOIN yonder_world_imports i ON i.world_id=w.id WHERE NOT i.complete AND w.active") == "0"
    replacement = admin("prepare", "admin-fixture", fixture)["world_id"]
    archive = root/"reset.dump"
    archive.write_bytes(b"do not overwrite")
    admin("reset", old, 1, replacement, archive, success=False)
    assert archive.read_bytes() == b"do not overwrite"
    assert query(f"SELECT active,generation FROM yonder_worlds WHERE id='{old}'") == "t|1"
    saved = root/"reset-success.dump"
    admin("reset", old, 1, replacement, saved)
    assert query(f"SELECT active,generation FROM yonder_worlds WHERE id='{old}'") == "f|2"
    assert query(f"SELECT active FROM yonder_worlds WHERE id='{replacement}'") == "t"
    assert query(f"SELECT count(*) FROM yonder_chunks WHERE world_id='{old}'") == "6"
    admin("restore", saved, "yonder_before_reset")
    assert query(f"SELECT active,generation FROM yonder_worlds WHERE id='{old}'", "yonder_before_reset") == "t|1"
    assert query(f"SELECT active FROM yonder_worlds WHERE id='{replacement}'", "yonder_before_reset") == "f"
    assert admin("list")["worlds"]
    print("PASS bounded import, invalid drafts, indexed trees, archived reset and pre-reset restoration", flush=True)

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pg-bin",default="/usr/local/opt/postgresql@18/bin")
    parser.add_argument("--port",type=int,default=15432)
    parser.add_argument("--output",help="write a machine-readable verification result")
    args = parser.parse_args()
    binaries = Path(args.pg_bin)
    root = Path(tempfile.mkdtemp(prefix="yonder-pg-"))
    data, sockets = root/"data", root/"sockets"
    sockets.mkdir()
    with (root/"initdb.log").open("w") as log:
        subprocess.run([str(binaries/"initdb"),"-D",str(data),"-A","trust","-U","yonder_test","--locale=C","--encoding=UTF8"],stdout=log,stderr=subprocess.STDOUT,check=True)
    options = shlex.join(["-h","127.0.0.1","-p",str(args.port),"-k",str(sockets),"-c","shared_buffers=64MB","-c","max_connections=16"])
    subprocess.run([str(binaries/"pg_ctl"),"-D",str(data),"-l",str(root/"postgres.log"),"-o",options,"-w","start"],check=True)
    print(f"Isolated PostgreSQL artifacts: {root}",flush=True)
    started = time.monotonic()
    passed = False
    try:
        with (root/"integration.log").open("w") as log:
            subprocess.run(["escript",str(Path(__file__).with_suffix(".escript")),str(args.port)],stdout=log,stderr=subprocess.STDOUT,check=True)
        connection = ["-h","127.0.0.1","-p",str(args.port),"-U","yonder_test"]
        subprocess.run([str(binaries/"pg_dump"),*connection,"-Fc","-f",str(root/"backup.dump"),"postgres"],check=True)
        subprocess.run([str(binaries/"createdb"),*connection,"yonder_restore"],check=True)
        subprocess.run([str(binaries/"pg_restore"),*connection,"--exit-on-error","-d","yonder_restore",str(root/"backup.dump")],check=True)
        subprocess.run(["escript",str(Path(__file__).with_suffix(".escript")),str(args.port),"verify","yonder_restore"],check=True)
        admin_checks(binaries, args.port, root)
        passed = True
    finally:
        subprocess.run([str(binaries/"pg_ctl"),"-D",str(data),"-m","fast","-w","stop"],check=True)
        result = {"passed":passed,"elapsed_s":time.monotonic()-started,"artifacts":str(root),
            "qualification":False,"platform":platform.platform(),"python":platform.python_version(),
            "build_revision":subprocess.check_output(["git","rev-parse","HEAD"],text=True).strip(),
            "dirty_worktree":bool(subprocess.check_output(["git","status","--porcelain"],text=True).strip()),
            "postgresql":subprocess.check_output([str(binaries/"postgres"),"--version"],text=True).strip(),
            "gameplay_backend":"postgres","suite":"postgresql-transactions-and-recovery",
            "checks":["durable worn slots and Strength progress", "offline tanning/drying, replay and restored products", "schema readiness and migration replay","bounded pool admission","idempotent concurrent retries",
                "revision and owner/generation fencing","monotonic checkpoints","containment rollback",
                "interrupted transaction retry","pool recovery","backup and restore",
                "bounded map import","archived reset rollback and restoration",
                "atomic terrain and inventory changes","consolidation and concurrent edits",
                "forced simultaneous entity creation","interrupted snapshot consolidation",
                "gameplay transfer plans and asynchronous commit gate",
                "replay refresh and uncertain transfer retries",
                "crafting outcome projection and consumed identity tombstones",
                "canonical seam fill, atomic rollback and retry",
                "wall occupancy uniqueness, concurrent placement rollback and restore",
                "explicit spatial schema upgrade preserves existing records",
                "tree and loose wood transactions, stale revision rollback, replay and restore",
                "death inventory reparenting, life epoch fencing and restore",
                "forage reservation replay, bounded expiry and deletion/recreation fencing",
                "buried root isolation, cold contents, skeleton spill and restore",
                "staggered checkpoints and atomic current-life state loading",
                "concurrent account registration and stable first-join identities",
                "economic condition snapshots and checkpoint revision barriers",
                "deduplicated bounded reads, invalidation and pool failure",
                "byte-budgeted revisioned object and container pages",
                "batched entity locks and checkpoint arrays",
                "live TCP PostgreSQL authentication and restart fencing",
                "live checkpoint scheduling and rejected join recovery",
                "live economic rollback, terrain, consumption and forage",
                "nested corpse recovery, ordered contents, burial and unearthing",
                "runtime epoch fencing and exact cooldown expiry",
                "backup restoration of live gameplay identities and containers"]}
        if args.output:
            Path(args.output).write_text(json.dumps(result,indent=2)+"\n")
        print(json.dumps(result,indent=2),flush=True)

if __name__ == "__main__":
    main()

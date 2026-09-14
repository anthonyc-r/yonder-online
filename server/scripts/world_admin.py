#!/usr/bin/env python3
"""Explicit PostgreSQL world administration. Does not import or delete legacy data.

Connection: PGHOST, PGPORT, PGUSER, PGDATABASE and PGPASSWORD environment variables.
Compile server first. Prepare a map, inspect the returned inactive UUID, then
publish it or reset an existing world using an archived, fenced transaction.
"""
import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys

BRIDGE = Path(__file__).with_suffix(".escript")


def bridge(*args):
    result = subprocess.run(["escript", str(BRIDGE), *map(str, args)],
                            capture_output=True, text=True, check=False)
    # Database/driver logs may precede the structured command result.
    values = [json.loads(line) for line in result.stdout.splitlines() if line.startswith('{"')]
    if not values or result.returncode or not values[-1].get("ok"):
        raise RuntimeError(values[-1].get("error", "administrative command failed") if values else "administrative command failed")
    return values[-1]


def binary(args, name):
    found = str(Path(args.pg_bin) / name) if args.pg_bin else shutil.which(name)
    if not found:
        raise RuntimeError(f"{name} not found; set --pg-bin")
    return found


def archive(args, snapshot=None):
    path = Path(args.archive).resolve()
    # An existing archive is never overwritten. New dumps have private permissions.
    fd = os.open(path, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
    try:
        with os.fdopen(fd, "wb") as output:
            command = [binary(args, "pg_dump"), "--format=custom"]
            if snapshot:
                command += ["--snapshot", snapshot]
            subprocess.run(command, stdout=output, check=True)
            output.flush()
            os.fsync(output.fileno())
        directory = os.open(path.parent, os.O_RDONLY)
        try:
            os.fsync(directory)
        finally:
            os.close(directory)
    except BaseException:
        # No reset commit is sent if dumping or syncing fails.
        raise RuntimeError(f"archive failed; reset not committed; incomplete file retained at {path}")
    return str(path)


def reset(args):
    process = subprocess.Popen(["escript", str(BRIDGE), "reset", args.world,
                                str(args.generation), args.replacement],
                               stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
    try:
        line = process.stdout.readline()
        result = json.loads(line)
        if not result.get("ok"):
            raise RuntimeError(result.get("error", "reset preparation failed"))
        saved = archive(args, result["snapshot"])
        process.stdin.write("commit\n")
        process.stdin.flush()
        try:
            output, _ = process.communicate(timeout=15)
        except subprocess.TimeoutExpired:
            raise RuntimeError("reset outcome uncertain; inspect world UUIDs with list before retrying")
        final = json.loads(output.splitlines()[-1]) if output.strip() else {}
        if process.returncode or not final.get("ok"):
            raise RuntimeError("reset outcome uncertain; inspect world UUIDs with list before retrying")
        return {"ok": True, "archive": saved, "retained_world": args.world,
                "active_world": args.replacement}
    finally:
        if process.poll() is None:
            process.stdin.close()  # EOF rolls back the held world fence.
            try:
                process.wait(timeout=10)
            except subprocess.TimeoutExpired:
                process.terminate()
                process.wait(timeout=10)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pg-bin", help="directory containing pg_dump, createdb and pg_restore")
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("migrate")
    sub.add_parser("ready")
    listing = sub.add_parser("list")
    listing.add_argument("--after", default="", help="last UUID from previous page (64 rows maximum)")
    prepare = sub.add_parser("prepare")
    prepare.add_argument("name")
    prepare.add_argument("map")
    habitats = sub.add_parser("fishing-habitats", help="classify terrain or import habitat only; stop the server first")
    habitats.add_argument("world")
    habitats.add_argument("--map", help="import explicit habitat labels from a matching .ymap")
    publish = sub.add_parser("publish")
    publish.add_argument("world", help="completed inactive import UUID")
    backup = sub.add_parser("backup")
    backup.add_argument("archive")
    replacement = sub.add_parser("reset")
    replacement.add_argument("world", help="old active UUID; retained after reset")
    replacement.add_argument("generation", type=int)
    replacement.add_argument("replacement", help="completed inactive UUID with the same world name")
    replacement.add_argument("archive", help="new archive path; existing files are rejected")
    restore = sub.add_parser("restore")
    restore.add_argument("archive")
    restore.add_argument("database", help="new database name; existing databases are rejected")
    args = parser.parse_args()
    # Make pg_dump and epgsql use the same explicit endpoint/database defaults.
    os.environ.setdefault("PGHOST", "127.0.0.1")
    os.environ.setdefault("PGPORT", "5432")
    os.environ.setdefault("PGUSER", os.environ.get("USER", "yonder"))
    os.environ.setdefault("PGDATABASE", "yonder")
    if args.command == "reset":
        result = reset(args)
    elif args.command == "backup":
        result = {"ok": True, "archive": archive(args)}
    elif args.command == "restore":
        subprocess.run([binary(args, "createdb"), "--", args.database], check=True)
        subprocess.run([binary(args, "pg_restore"), "--exit-on-error", "--single-transaction",
                        "--dbname", args.database, "--", args.archive], check=True)
        result = {"ok": True, "database": args.database}
    elif args.command == "prepare":
        result = bridge("prepare", args.name, str(Path(args.map).resolve()))
    elif args.command == "fishing-habitats":
        result = bridge("fishing-habitats", args.world, *([str(Path(args.map).resolve())] if args.map else []))
    elif args.command == "publish":
        result = bridge("publish", args.world)
    elif args.command == "list":
        result = bridge("list", args.after)
    else:
        result = bridge(args.command)
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    try:
        main()
    except (RuntimeError, OSError, subprocess.SubprocessError, ValueError) as error:
        print(f"Error: {error}", file=sys.stderr)
        sys.exit(1)

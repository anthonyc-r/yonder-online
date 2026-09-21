#!/usr/bin/env python3
"""Local isolated capacity diagnostic with multiple TCP generator processes.

This is a prerequisite gate, not production qualification or a soak.
"""
import argparse
import collections
from contextlib import nullcontext
import hashlib
import json
import os
from pathlib import Path
import shutil
import shlex
import subprocess
import sys
import tempfile
import time

from isolated_pg import IsolatedPostgres
from tcp_load import Histogram, hardware, summarise_server


def merge_histograms(results, name):
    histogram = Histogram()
    for result in results:
        source = result["histograms"][name]
        histogram.maximum = max(histogram.maximum, source["maximum"])
        for bucket, count in source["buckets"].items():
            histogram.buckets[int(bucket)] += count
            histogram.count += count
    return histogram.result()


def population_window(samples, players):
    # Longest contiguous sampled interval with the entire population connected.
    spans, current = [], []
    for sample in samples:
        if sample["sessions"] == players:
            current.append(sample)
        elif current:
            spans.append(current)
            current = []
    if current:
        spans.append(current)
    full = max(spans, key=len, default=[])
    if len(full) < 2:
        return {"seconds": 0, "offered_per_second": 0, "samples": len(full)}
    first, last = full[0], full[-1]
    seconds = (last["timestamp_ms"] - first["timestamp_ms"]) / 1000
    offered = last["counters"].get("movement_offered", 0) - first["counters"].get("movement_offered", 0)
    return {"seconds": seconds, "offered_per_second": offered / seconds,
            "samples": len(full), "offered": offered,
            "world_queue_max": max(s["world"].get("queue", 0) for s in full)}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--players", type=int, default=1000)
    parser.add_argument("--workers", type=int, default=10)
    parser.add_argument("--seconds", type=float, default=120)
    parser.add_argument("--minimum-full-seconds", type=float, default=60)
    parser.add_argument("--layout", choices=["spread", "dense"], default="spread")
    parser.add_argument("--port", type=int, default=14000)
    parser.add_argument("--output-directory", required=True)
    parser.add_argument("--server-host", help="SSH host for an isolated server; generators stay local")
    parser.add_argument("--server-root", help="absolute project root already built on the SSH host")
    parser.add_argument("--direct-host", help="connect generators directly to this host; opens the disposable fixture listener publicly")
    parser.add_argument("--join-interval", type=float, default=.05, help="seconds between global player joins")
    parser.add_argument("--profile", action="store_true", help="profile region CPU for five seconds after ramp-up; diagnostic only")
    args = parser.parse_args()
    if bool(args.server_host) != bool(args.server_root):
        parser.error("--server-host and --server-root are required together")
    if args.direct_host and not args.server_host:
        parser.error("--direct-host requires --server-host")
    if not (1 <= args.workers <= args.players and args.seconds > 0 and args.minimum_full_seconds > 0 and args.join_interval >= 0):
        parser.error("require 1 <= workers <= players and positive durations")
    out = Path(args.output_directory).resolve()
    out.mkdir(parents=True, exist_ok=True)
    if any(out.iterdir()):
        parser.error("output directory must be empty to preserve previous evidence")
    scripts = Path(__file__).resolve().parent
    root = scripts.parent.parent
    source_files = subprocess.check_output(["git", "ls-files", "--cached", "--others",
        "--exclude-standard", "server", "protocol"], cwd=root, text=True).splitlines()
    (out / "source-sha256.json").write_text(json.dumps({name: hashlib.sha256((root / name).read_bytes()).hexdigest()
        for name in sorted(set(source_files)) if (root / name).is_file()}, indent=2) + "\n")
    # Capture provenance before the run: work may continue in the checkout
    # while the isolated remote server is exercising its already-built source.
    build_revision = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=root, text=True).strip()
    tracked_diff = subprocess.check_output(["git", "diff", "HEAD", "--", "server"], cwd=root, text=True)
    (out / "source.diff").write_text(tracked_diff)
    world = Path(tempfile.mkdtemp(prefix="yonder-capacity-"))
    fixture = None
    children, logs, commands = [], [], []
    metadata = {}
    started = time.time()
    try:
        with (nullcontext(None) if args.server_host else IsolatedPostgres()) as database:
            if database:
                metadata["postgres_artifacts"] = str(database.root)
            try:
                server_log = (out / "server.log").open("w")
                logs.append(server_log)
                command = ["escript", str(scripts / "load_fixture.escript"),
                    str(world), str(args.port), str(args.players), args.layout]
                env = dict(database.env if database else os.environ)
                profile_delay = str(round((args.players * args.join_interval + 20) * 1000))
                if args.profile:
                    env.update(YONDER_PROFILE_REGIONS="1", YONDER_PROFILE_DELAY_MS=profile_delay)
                if args.server_host:
                    remote_env = (["YONDER_PROFILE_REGIONS=1", f"YONDER_PROFILE_DELAY_MS={profile_delay}"] if args.profile else [])
                    if args.direct_host:
                        remote_env.append("YONDER_LOAD_PUBLIC=1")
                    command = ["ssh", "-T", "-o", "BatchMode=yes", "-o", "ExitOnForwardFailure=yes"]
                    if not args.direct_host:
                        command += ["-L", f"127.0.0.1:{args.port}:127.0.0.1:{args.port}"]
                    command += [args.server_host, shlex.join((["env"] + remote_env if remote_env else [])
                        + ["python3", str(Path(args.server_root) / "server/scripts/capacity_remote_fixture.py"),
                           str(args.port), str(args.players), args.layout])]
                fixture = subprocess.Popen(command,
                    stdin=subprocess.PIPE, stdout=server_log, stderr=subprocess.STDOUT,
                    text=True, env=env)
                deadline = time.monotonic() + 120
                while time.monotonic() < deadline and fixture.poll() is None:
                    lines = (out / "server.log").read_text().splitlines()
                    for line in lines:
                        if line.startswith("ARTIFACTS "):
                            metadata.update(json.loads(line[10:]))
                    ready = next((line[6:] for line in lines
                                  if line.startswith("READY ")), None)
                    if ready:
                        metadata.update(json.loads(ready))
                        break
                    time.sleep(.1)
                else:
                    raise RuntimeError("fixture did not become ready; inspect server.log")
                offset = 0
                for worker in range(args.workers):
                    count = args.players // args.workers + (worker < args.players % args.workers)
                    command = [sys.executable, str(scripts / "tcp_load.py"), "--host", args.direct_host or "127.0.0.1",
                        "--port", str(args.port), "--players", str(count), "--player-offset", str(offset),
                        "--seconds", str(args.seconds), "--layout", args.layout, "--histograms",
                        "--join-interval", str(args.join_interval),
                        "--output", str(out / f"worker-{worker}.json")]
                    log = (out / f"worker-{worker}.log").open("w")
                    logs.append(log)
                    children.append(subprocess.Popen(command, stdout=log, stderr=subprocess.STDOUT, cwd=root))
                    commands.append(command)
                    offset += count
                print(f"Started {args.workers} generators for {args.players} players", flush=True)
                deadline = time.monotonic() + args.seconds + args.players * args.join_interval + 60
                while any(child.poll() is None for child in children):
                    if time.monotonic() > deadline:
                        raise TimeoutError("generator deadline exceeded")
                    if fixture.poll() is not None:
                        raise RuntimeError("fixture exited during workload")
                    time.sleep(.5)
            finally:
                for child in children:
                    if child.poll() is None:
                        child.terminate()
                        try:
                            child.wait(timeout=5)
                        except subprocess.TimeoutExpired:
                            child.kill()
                            child.wait()
                if fixture and fixture.poll() is None:
                    try:
                        fixture.communicate("stop\n", timeout=10)
                    except subprocess.TimeoutExpired:
                        fixture.kill()
                        fixture.communicate()
                if (world / "metrics.jsonl").exists():
                    shutil.copy2(world / "metrics.jsonl", out / "metrics.jsonl")
            if database:
                shutil.copy2(database.root / "postgres.log", out / "postgres.log")
            elif "world_artifacts" in metadata:
                for source, name in [(Path(metadata["world_artifacts"]) / "metrics.jsonl", "metrics.jsonl"),
                                     (Path(metadata["world_artifacts"]) / "resources.jsonl", "resources.jsonl"),
                                     (Path(metadata["postgres_artifacts"]) / "postgres.log", "postgres.log")]:
                    subprocess.run(["scp", "-q", f"{args.server_host}:{source}", str(out / name)], check=True)
                if args.profile:
                    subprocess.run(["scp", "-q", f"{args.server_host}:{metadata['world_artifacts']}/region-profile.txt",
                        str(out / "region-profile.txt")], check=True)
    finally:
        for log in logs:
            log.close()
        (out / "manifest.json").write_text(json.dumps({"commands": commands,
            "started_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(started)),
            "wall_seconds": time.time() - started, "worker_exit_codes": [p.returncode for p in children],
            "fixture_exit_code": fixture.returncode if fixture else None,
            "world_artifacts": metadata.get("world_artifacts", str(world)), "server": metadata}, indent=2) + "\n")
    results = [json.loads((out / f"worker-{i}.json").read_text()) for i in range(args.workers)]
    counts = collections.Counter()
    for result in results:
        counts.update(result["counts"])
    samples = [json.loads(line) for line in (out / "metrics.jsonl").read_text().splitlines()]
    full = population_window(samples, args.players)
    metrics = summarise_server(out / "metrics.jsonl")
    ack = merge_histograms(results, "authoritative_ack_rtt")
    gates = {
        "movement_correctness": all(r["correctness_passed"] for r in results) and metrics["passed"],
        "all_joined": counts["joined"] == args.players,
        "initial_stream_complete": sum(r["initial_stream"]["count"] for r in results) == args.players,
        "full_population_duration": full["seconds"] >= args.minimum_full_seconds,
        "offered_rate": full["offered_per_second"] >= args.players * 20 * .98,
        "latency": bool(ack["count"] and ack["p95_ms"] < 50 and ack["p99_ms"] < 100),
        "checkpoint_errors": metrics["counters"].get("checkpoint_rows_failed", 0) == 0,
        "clean_shutdown": fixture.returncode == 0 and all(c.returncode == 0 for c in children),
    }
    result = {"diagnostic_passed": all(gates.values()), "qualification": False,
        "gates": gates, "workload": vars(args), "hardware": hardware(), "server": metadata,
        "build_revision": build_revision,
        "tracked_diff": tracked_diff,
        "counts": dict(counts), "full_population": full, "server_metrics": metrics,
        "authoritative_ack_rtt": ack,
        "world_probe_rtt": merge_histograms(results, "world_probe_rtt"),
        "joins": merge_histograms(results, "joins"),
        "first_chunk": merge_histograms(results, "first_chunk"),
        "initial_stream": merge_histograms(results, "initial_stream"),
        "errors": [error for r in results for error in r["errors"]],
        "limits": ("Separate generator host over direct TCP; latency includes network. " if args.direct_host else
            "Separate generator host over SSH tunnel; latency includes network and tunnel overhead. " if args.server_host else "Shared local host. ")
            + f"{metadata.get('schedulers', 'Unknown')} schedulers, flat treeless fixture; no mixed gameplay qualification or soak. Offered-rate gate allows 2% scheduling tolerance."}
    (out / "result.json").write_text(json.dumps(result, indent=2) + "\n")
    print(json.dumps({key: result[key] for key in ["diagnostic_passed", "gates", "full_population", "authoritative_ack_rtt", "errors"]}, indent=2))
    raise SystemExit(0 if result["diagnostic_passed"] else 1)


if __name__ == "__main__":
    main()

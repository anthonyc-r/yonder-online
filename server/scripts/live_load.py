#!/usr/bin/env python3
"""Run movement bots from this computer against an already-running game server.

Uses ordinary load_* accounts. Does not restart, deploy or reset the server.
The workload sends 20 movement inputs/second/bot, matching the original load test.
"""
import argparse
import collections
import datetime
import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile
import time


FAULTS = ("input_timeouts", "unexpected_ack", "unexpected_disconnects",
          "unacknowledged_at_end", "decode_errors")


def snapshot(paths):
    counts, phases, errors = collections.Counter(), collections.Counter(), []
    for path in paths:
        progress = Path(str(path) + ".progress.json")
        source = path if path.exists() else progress
        if not source.exists():
            continue
        data = json.loads(source.read_text())
        counts.update(data.get("counts", {}))
        phases.update(data.get("phase_counts", {}))
        errors.extend(data.get("errors", []))
    return counts, phases, errors


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", default="yonder-server")
    parser.add_argument("--port", type=int, default=4000)
    parser.add_argument("--players", type=int, default=100)
    parser.add_argument("--seconds", type=float, default=300,
                        help="movement duration per bot after login (default: 300)")
    parser.add_argument("--join-interval", type=float, default=.5,
                        help="seconds between logins across all workers (default: .5)")
    parser.add_argument("--output-directory", type=Path,
                        help="new directory for results; defaults to a unique temporary directory")
    args = parser.parse_args()
    if args.players < 1 or not math.isfinite(args.seconds) or args.seconds <= 0:
        parser.error("players and seconds must be positive")
    if not math.isfinite(args.join_interval) or args.join_interval < 0:
        parser.error("join interval must be finite and nonnegative")
    if not 1 <= args.port <= 65535:
        parser.error("port must be between 1 and 65535")
    if args.output_directory:
        root = args.output_directory.resolve()
        root.mkdir(parents=True, exist_ok=False)
    else:
        root = Path(tempfile.mkdtemp(prefix="yonder-live-"))
    harness = Path(__file__).resolve().with_name("tcp_load.py")
    print(f"Target: {args.host}:{args.port}; {args.players} bots from this computer.", flush=True)
    print(f"Each bot walks for {args.seconds:g}s; joins take about "
          f"{(args.players-1)*args.join_interval:g}s. Input rate: 20/s/bot.", flush=True)
    print(f"Results: {root}\nKeep playing on your usual account. Ctrl-C stops the bots.\n"
          "Ping does not determine success. Stops automatically on errors.", flush=True)
    workers, logs, paths = [], [], []
    started = time.monotonic()
    reason = "completed"
    try:
        # Separate processes keep larger populations off a single Python loop.
        for offset in range(0, args.players, 100):
            output = root / f"worker-{offset // 100}.json"
            paths.append(output)
            log = output.with_suffix(".log").open("w")
            logs.append(log)
            workers.append(subprocess.Popen([
                sys.executable, str(harness), "--host", args.host,
                "--port", str(args.port), "--players", str(min(100, args.players-offset)),
                "--player-offset", str(offset), "--seconds", str(args.seconds),
                "--join-interval", str(args.join_interval), "--output", str(output),
            ], stdout=log, stderr=subprocess.STDOUT, start_new_session=True))
        while True:
            counts, phases, errors = snapshot(paths)
            faults = sum(counts[k] for k in FAULTS)
            print(f"{time.monotonic()-started:6.0f}s | joined {counts['joined']}/{args.players}"
                  f" | walking {phases['workload']} | errors {len(errors)}"
                  f" | disconnects {counts['unexpected_disconnects']}"
                  f" | input timeouts {counts['input_timeouts']}", flush=True)
            if errors or faults or any(p.poll() not in (None, 0) for p in workers):
                reason = "errors detected"
                break
            if all(p.poll() is not None for p in workers):
                break
            time.sleep(5)
    except KeyboardInterrupt:
        reason = "stopped by user"
    except Exception:
        reason = "runner failure"
        raise
    finally:
        for worker in workers:
            if worker.poll() is None:
                worker.terminate()
        for worker in workers:
            try:
                worker.wait(timeout=5)
            except subprocess.TimeoutExpired:
                worker.kill()
                worker.wait()
        for log in logs:
            log.close()
        counts, phases, errors = snapshot(paths)
        passed = (reason == "completed" and len(workers) == len(paths)
                  and all(p.returncode == 0 for p in workers)
                  and counts["joined"] == args.players and not errors
                  and not any(counts[k] for k in FAULTS))
        summary = dict(passed=passed, reason=reason, target=f"{args.host}:{args.port}",
                       finished_at=datetime.datetime.now(datetime.timezone.utc).isoformat(),
                       elapsed_seconds=time.monotonic()-started, counts=dict(counts),
                       errors=errors, worker_exit_codes=[p.returncode for p in workers],
                       latency_required=False, input_hz=20,
                       note="Interrupted workers retain progress snapshots, not final reports. "
                            "Test accounts remain in the live world. No server telemetry collected.")
        (root / "summary.json").write_text(json.dumps(summary, indent=2)+"\n")
        print(f"\n{'PASS' if passed else reason.upper()}. Results: {root / 'summary.json'}", flush=True)
    return 0 if passed else 130 if reason == "stopped by user" else 1


if __name__ == "__main__":
    sys.exit(main())

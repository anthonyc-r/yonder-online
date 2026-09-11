#!/usr/bin/env python3
"""SSH-owned disposable capacity fixture. EOF shuts down the game and database."""
import json
import hashlib
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import time

from isolated_pg import IsolatedPostgres
from tcp_load import hardware


def sample_host(stop, destination):
    """Whole-host CPU includes PostgreSQL, game, SSH and existing services."""
    previous = None
    with destination.open("w") as output:
        while not stop.is_set():
            values = [int(n) for n in Path("/proc/stat").read_text().splitlines()[0].split()[1:9]]
            total, idle = sum(values), values[3] + values[4]
            memory = dict((line.split()[0].rstrip(":"), int(line.split()[1]))
                          for line in Path("/proc/meminfo").read_text().splitlines())
            if previous:
                delta = total - previous[0]
                output.write(json.dumps({"timestamp_ms": time.time_ns() // 1000000,
                    "host_cpu_busy_percent": 100 * (1 - (idle - previous[1]) / delta) if delta else 0,
                    "host_cpu_steal_percent": 100 * (values[7] - previous[2]) / delta if delta else 0,
                    "host_cpu_iowait_percent": 100 * (values[4] - previous[3]) / delta if delta else 0,
                    "available_memory_kib": memory["MemAvailable"],
                    "swap_used_kib": memory["SwapTotal"] - memory["SwapFree"]}) + "\n")
                output.flush()
            previous = total, idle, values[7], values[4]
            stop.wait(1)


def main():
    port, players, layout = sys.argv[1:]
    scripts = Path(__file__).resolve().parent
    # Keep large fixture files off a small tmpfs on the target VPS.
    world = Path(tempfile.mkdtemp(prefix="capacity-world-", dir=scripts.parent.parent))
    os.environ["TMPDIR"] = str(world)
    tempfile.tempdir = None
    stop = threading.Event()
    with IsolatedPostgres() as database:
        print("ARTIFACTS " + json.dumps({"world_artifacts": str(world),
            "postgres_artifacts": str(database.root), "hardware": hardware(),
            "source_sha256": {str(p.relative_to(scripts.parent.parent)): hashlib.sha256(p.read_bytes()).hexdigest()
                              for p in sorted((scripts.parent / "src").glob("*.erl"))},
            "build_revision": subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=scripts, text=True).strip()}), flush=True)
        # The escript requires an empty directory; resource output lives outside it.
        game_world = world / "world"
        game_world.mkdir()
        # Report the directory containing both metrics and resource samples.
        print("ARTIFACTS " + json.dumps({"world_artifacts": str(game_world)}), flush=True)
        with subprocess.Popen(["escript", str(scripts / "load_fixture.escript"),
                str(game_world), port, players, layout], env=database.env,
                stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True) as child:
            monitors = []
            def forward_output():
                for line in child.stdout:
                    print(line, end="", flush=True)
                    if line.startswith("READY "):
                        monitor = threading.Thread(target=sample_host,
                            args=(stop, game_world / "resources.jsonl"), daemon=True)
                        monitor.start()
                        monitors.append(monitor)

            reader = threading.Thread(target=forward_output, daemon=True)
            reader.start()
            try:
                for line in sys.stdin:
                    child.stdin.write(line)
                    child.stdin.flush()
                    if line == "stop\n":
                        break
            finally:
                child.stdin.close()
                try:
                    child.wait(timeout=15)
                except subprocess.TimeoutExpired:
                    child.terminate()
                    child.wait(timeout=5)
                stop.set()
                reader.join(timeout=5)
                for monitor in monitors:
                    monitor.join(timeout=5)
            if child.returncode:
                raise SystemExit(child.returncode)


if __name__ == "__main__":
    main()

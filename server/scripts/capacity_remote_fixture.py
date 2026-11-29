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
from capacity_provenance import source_snapshot


def process_stat(text):
    # comm may contain spaces or parentheses. Fields following its final ')'
    # start at Linux stat field 3, regardless of the executable name.
    fields = text[text.rindex(")") + 2:].split()
    return {"start_ticks": int(fields[19]),
            "cpu_ticks": sum(int(fields[i]) for i in (11, 12, 13, 14)),
            "rss_pages": int(fields[21])}


def process_group(root, proc=Path("/proc")):
    """Aggregate one fixture process tree, including reaped-child CPU time."""
    todo, seen = [root], set()
    ticks = rss = pss = 0
    complete = True
    while todo:
        pid = todo.pop()
        if pid in seen:
            continue
        seen.add(pid)
        base = proc / str(pid)
        try:
            before = process_stat((base / "stat").read_text())
            children = [int(p) for p in (base / "task" / str(pid) / "children").read_text().split()]
            rollup = (base / "smaps_rollup").read_text().splitlines()
            after = process_stat((base / "stat").read_text())
            if before["start_ticks"] != after["start_ticks"]:
                complete = False
                continue
            ticks += after["cpu_ticks"]
            rss += after["rss_pages"] * os.sysconf("SC_PAGE_SIZE")
            pss += next(int(line.split()[1]) * 1024 for line in rollup if line.startswith("Pss:"))
            todo.extend(children)
        except (OSError, ValueError, StopIteration):
            # A disappearing process is not silently treated as zero cost.
            complete = False
    return {"cpu_seconds": ticks / os.sysconf("SC_CLK_TCK"),
            "rss_bytes": rss, "pss_bytes": pss, "complete": complete}


def sample_host(stop, destination, game_pid, postgres_pid):
    """Whole-host CPU includes PostgreSQL, game, SSH and existing services."""
    if sys.platform == "darwin":
        from capacity_macos import sample_macos
        return sample_macos(stop, destination, game_pid, postgres_pid)
    previous = None
    with destination.open("w") as output:
        while not stop.is_set():
            values = [int(n) for n in Path("/proc/stat").read_text().splitlines()[0].split()[1:9]]
            total, idle = sum(values), values[3] + values[4]
            memory = dict((line.split()[0].rstrip(":"), int(line.split()[1]))
                          for line in Path("/proc/meminfo").read_text().splitlines())
            groups = {"game": process_group(game_pid), "postgres": process_group(postgres_pid)}
            if previous:
                delta = total - previous[0]
                output.write(json.dumps({"timestamp_ms": time.time_ns() // 1000000,
                    "host_cpu_busy_percent": 100 * (1 - (idle - previous[1]) / delta) if delta else 0,
                    "host_cpu_steal_percent": 100 * (values[7] - previous[2]) / delta if delta else 0,
                    "host_cpu_iowait_percent": 100 * (values[4] - previous[3]) / delta if delta else 0,
                    "fixture_processes": groups,
                    "available_memory_kib": memory["MemAvailable"],
                    "swap_used_kib": memory["SwapTotal"] - memory["SwapFree"]}) + "\n")
                output.flush()
            previous = total, idle, values[7], values[4]
            stop.wait(1)


def main():
    port, players, layout = sys.argv[1:]
    if os.environ.get("YONDER_ERLANG_BIN"):
        runtime_bin = Path(os.environ["YONDER_ERLANG_BIN"])
        if not runtime_bin.is_absolute() or not (runtime_bin / "escript").is_file():
            raise ValueError("fixture runtime must have an absolute escript path")
        os.environ["PATH"]=str(runtime_bin)+os.pathsep+os.environ.get("PATH","")
    scripts = Path(__file__).resolve().parent
    # Keep large fixture files off a small tmpfs on the target VPS.
    world = Path(tempfile.mkdtemp(prefix="capacity-world-", dir=scripts.parent.parent))
    os.environ["TMPDIR"] = str(world)
    tempfile.tempdir = None
    stop = threading.Event()
    source_archive = world / "server-source.zip"
    provenance = source_snapshot(scripts.parent.parent, source_archive)
    with IsolatedPostgres() as database:
        print("ARTIFACTS " + json.dumps({"world_artifacts": str(world),
            "postgres_artifacts": str(database.root), "hardware": hardware(),
            "postgres_version": subprocess.check_output([str(database.bin / "postgres"), "--version"], text=True).strip(),
            "postgres_settings": {"shared_buffers": "64MB", "max_connections": 32},
            **provenance, "source_archive": str(source_archive),
            "beam_sha256": {p.name: hashlib.sha256(p.read_bytes()).hexdigest()
                            for p in sorted((scripts.parent / "_build/default/lib/yonder/ebin").glob("*.beam"))},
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
                            args=(stop, game_world / "resources.jsonl", child.pid,
                                  int((database.root / "data" / "postmaster.pid").read_text().splitlines()[0])), daemon=True)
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

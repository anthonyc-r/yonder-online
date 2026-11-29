#!/usr/bin/env python3
"""Local isolated capacity diagnostic with multiple TCP generator processes.

This is a prerequisite gate, not production qualification or a soak.
"""
import argparse
import collections
from contextlib import contextmanager, nullcontext
import hashlib
import json
import math
import os
from pathlib import Path
import shutil
import shlex
import subprocess
import sys
import tempfile
import threading
import time

from isolated_pg import IsolatedPostgres
from tcp_load import Histogram, hardware, summarise_server, monotonic
from capacity_provenance import source_snapshot
from capacity_latency import latency_window
from capacity_remote_fixture import sample_host


@contextmanager
def prevent_sleep(metadata):
    """Keep local measurements in full wake, with temporary AC/idle assertions.

    Idle prevention alone can leave macOS in maintenance DarkWake. User activity
    promotes it to full wake; assertions end with this run (or this process).
    Sampling-gap validation remains mandatory, including for explicit sleep.
    """
    guard = None
    if sys.platform == "darwin":
        command = ["caffeinate", "-isu", "-w", str(os.getpid())]
        guard = subprocess.Popen(command, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        metadata["local_power_guard"] = {"command": command}
    try:
        yield
    finally:
        if guard is not None:
            guard.terminate()
            try:
                guard.wait(timeout=2)
            except subprocess.TimeoutExpired:
                guard.kill()
                guard.wait(timeout=2)


def diagnostic_player_targets(progress):
    """Keep distinct failed actors ahead of repeated examples from one actor."""
    targets = []
    for field in ("input_timeout_examples", "errors", "unexpected_action_error_examples"):
        for example in progress.get(field, []):
            index = example.get("client")
            if isinstance(index, int) and not isinstance(index, bool) and index > 0:
                player = f"load_{index}"
                if player not in targets:
                    targets.append(player)
                    if len(targets) == 16:
                        return targets
    return targets


def snapshot_failed_fixture(fixture, world, progress=None):
    """Observe only after disqualification; never instrument a passing window."""
    try:
        targets = diagnostic_player_targets(progress or {})
        (world / "movement-diagnostic-targets.json").write_text(json.dumps(targets)+"\n")
        fixture.stdin.write("diagnose\n")
        fixture.stdin.flush()
        deadline = monotonic() + 3
        while not (world / "movement-diagnostics.done").exists() and monotonic() < deadline:
            time.sleep(.05)
    except (OSError, ValueError, AttributeError):
        pass  # A dead fixture must not replace the original failure evidence.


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
            "checkpoint_rows_saved": last["counters"].get("checkpoint_rows_saved",0)-first["counters"].get("checkpoint_rows_saved",0),
            "world_queue_max": max(s["world"].get("queue", 0) for s in full)}


def movement_window(results, scope):
    rows = [r['movement_observation'][scope] for r in results if 'movement_observation' in r]
    bounds = [r['position_bounds_tiles'] for r in rows if r['position_bounds_tiles'] is not None]
    combined = ([min(b[0] for b in bounds), min(b[1] for b in bounds),
                 max(b[2] for b in bounds), max(b[3] for b in bounds)] if bounds else None)
    result = {key: sum(r[key] for r in rows) for key in
              ('players_observed', 'players_crossed_chunks', 'players_crossed_regions',
               'ack_pose_samples', 'chunk_transitions', 'region_transitions', 'observed_distance_tiles')}
    result.update(available=len(rows) == len(results) and bool(rows), position_bounds_tiles=combined,
                  position_span_tiles=[combined[2]-combined[0], combined[3]-combined[1]] if combined else None,
                  player_distance_min_tiles=min((r['player_distance_min_tiles'] for r in rows
                                                 if r['player_distance_min_tiles'] is not None), default=None),
                  player_distance_max_tiles=max((r['player_distance_max_tiles'] for r in rows
                                                 if r['player_distance_max_tiles'] is not None), default=None))
    return result


def server_activity_window(samples):
    if len(samples) < 2:
        return {'available': False, 'samples': len(samples)}
    first, last = samples[0], samples[-1]
    seconds = (last['timestamp_ms']-first['timestamp_ms'])/1000
    if seconds <= 0:
        return {'available': False, 'samples': len(samples)}
    counter_keys = ('region_handoffs_completed', 'handoff_deadline_disconnects',
                    'handoff_join_failures', 'handoff_commit_failures')
    counters = {k: last.get('counters', {}).get(k, 0)-first.get('counters', {}).get(k, 0)
                for k in counter_keys}
    rss = [s.get('rss_bytes') for s in samples]
    return {'available': True, 'samples': len(samples), 'seconds': seconds,
            'regions_min': min(s.get('regions', 0) for s in samples),
            'regions_max': max(s.get('regions', 0) for s in samples),
            'region_queue_max': max(s.get('region_queue_max', 0) for s in samples),
            'world_queue_max': max(s['world'].get('queue', 0) for s in samples),
            'session_queue_sample_max': max((p.get('queue', 0) for s in samples
                                              for p in s.get('session_sample', [])), default=0),
            'run_queue_max': max(s.get('run_queue', 0) for s in samples),
            'vm_memory_max_bytes': max(s['vm_memory']['total'] for s in samples),
            'vm_memory_change_bytes_per_s': (last['vm_memory']['total']-first['vm_memory']['total'])/seconds,
            'rss_max_bytes': max(rss) if all(type(v) is int for v in rss) else None,
            'counter_deltas': counters}


def optional_stat(samples, key, aggregate):
    values = [s.get(key) for s in samples]
    return aggregate(values) if all(type(v) in (int, float) and math.isfinite(v) for v in values) else None


def sampling_continuity(samples, window, maximum_gap_ms=5000):
    """A sleeping/stalled host cannot turn missing samples into measured time.

    Both collectors normally sample once a second. Include the measurement
    boundaries so a sleep at either end is detected too. This identifies an
    invalid measurement, not the cause of the gap (sleep, collector or server).
    """
    start, end = window['start_unix_ms'], window['end_unix_ms']
    times = [s.get('timestamp_ms') for s in samples]
    valid = (end > start and all(type(t) in (int, float) and math.isfinite(t) for t in times)
             and all(b > a for a, b in zip(times, times[1:])))
    if not valid:
        return {'passed': False, 'reason': 'invalid sample timestamps'}
    selected = [t for t in times if start <= t <= end]
    if len(selected) < 2:
        return {'passed': False, 'reason': 'insufficient measurement samples'}
    bounds = [start, *selected, end]
    gap = max(b-a for a, b in zip(bounds, bounds[1:]))
    return {'passed': gap <= maximum_gap_ms, 'samples': len(selected),
            'maximum_gap_ms': gap, 'allowed_gap_ms': maximum_gap_ms}


def resource_window(samples, window, cpus):
    selected = [s for s in samples if window["start_unix_ms"] <= s["timestamp_ms"] <= window["end_unix_ms"]]
    if len(selected) < 2:
        return {"available": False}
    first, last = selected[0], selected[-1]
    seconds = (last["timestamp_ms"] - first["timestamp_ms"]) / 1000
    result = {"available": False, "seconds": seconds, "samples": len(selected),
              "host_cpu_busy_mean_percent": optional_stat(selected, "host_cpu_busy_percent", lambda v: sum(v)/len(v)),
              "host_cpu_busy_max_percent": optional_stat(selected, "host_cpu_busy_percent", max),
              "host_cpu_system_max_percent": optional_stat(selected, "host_cpu_system_percent", max),
              "host_cpu_saturated_samples": sum(s.get("host_cpu_busy_percent", 0) >= 95
                  for s in selected if type(s.get("host_cpu_busy_percent")) in (int, float)),
              "host_cpu_steal_max_percent": optional_stat(selected, "host_cpu_steal_percent", max),
              "host_available_memory_min_bytes": optional_stat(selected, "available_memory_kib", lambda v: min(v)*1024)}
    if seconds <= 0 or any(not all(s.get("fixture_processes", {}).get(k, {}).get("complete", False)
                                    for k in ("game", "postgres")) for s in selected):
        return result
    cpu = {k: last["fixture_processes"][k]["cpu_seconds"] - first["fixture_processes"][k]["cpu_seconds"]
           for k in ("game", "postgres")}
    if any(n < 0 for n in cpu.values()):
        return result
    return {**result, "available": True, "cpu_seconds": cpu,
            "combined_cpu_percent_of_host": sum(cpu.values()) / seconds / cpus * 100,
            "combined_cpu_cores": sum(cpu.values()) / seconds,
            "combined_pss_max_bytes": (max(sum(s["fixture_processes"][k]["pss_bytes"] for k in cpu) for s in selected)
                if all(s["fixture_processes"][k].get("pss_bytes") is not None for s in selected for k in cpu) else None),
            "combined_rss_max_bytes": max(sum(s["fixture_processes"][k]["rss_bytes"] for k in cpu) for s in selected)}


def ecology_lateness_window(samples):
    """Observe durable work age; progress counts alone cannot prove recovery.

    Includes pending publication as reported by the worker. Missing observations
    are unknown, not an empty queue. Qualification also checks sample continuity
    and full player load; this report never substitutes for those checks.
    """
    day = 24 * 3600 * 1000
    if len(samples) < 2:
        return {'available': False}
    ages = []
    for sample in samples:
        due = sample.get('counters', {}).get('ecology_oldest_due_ms')
        if type(due) is not int or due < 0:
            return {'available': False}
        ages.append(max(0, sample['timestamp_ms']-due) if due else 0)
    # Require the final continuous suffix to be caught up: a brief empty head
    # followed by overdue work is not a successful recovery.
    last_overdue = max((i for i, age in enumerate(ages) if age > day), default=-1)
    caught_up = last_overdue < len(samples)-1
    at = samples[last_overdue+1]['timestamp_ms'] if caught_up else None
    elapsed = (at-samples[0]['timestamp_ms'])/1000 if at is not None else None
    return {'available': True, 'maximum_age_seconds': max(ages)/1000,
            'final_age_seconds': ages[-1]/1000, 'normal_within_24_hours': max(ages) <= day,
            'recovered_after_seconds': elapsed,
            'recovery_within_24_hours': caught_up and elapsed <= day/1000,
            'caught_up_observed_seconds': (samples[-1]['timestamp_ms']-at)/1000 if caught_up else 0}


def ecology_activity_window(samples):
    """Warm-up/shutdown work cannot hide a starved full-population worker."""
    keys = ('ecology_job_starts', 'ecology_candidates', 'ecology_transitions',
            'ecology_tree_births', 'ecology_tree_maturations')
    if len(samples) < 2:
        return {'available': False, 'progress': False}
    counters = [sample.get('counters', {}) for sample in samples]
    if any('ecology_job_starts' not in c for c in counters):
        return {'available': False, 'progress': False}
    if any(type(c.get(k, 0)) is not int or c.get(k, 0) < 0 for c in counters for k in keys):
        return {'available': False, 'progress': False}
    if any(b.get(k, 0) < a.get(k, 0) for a, b in zip(counters, counters[1:]) for k in keys):
        return {'available': False, 'progress': False}
    result = {k: counters[-1].get(k, 0)-counters[0].get(k, 0) for k in keys}
    due = counters[-1].get('ecology_oldest_due_ms')
    no_due = type(due) is int and (due == 0 or due > samples[-1]['timestamp_ms'])
    result.update(available=True, no_overdue_work=no_due,
                  oldest_due_ms=due, progress=no_due or any(result[k] > 0 for k in keys[1:]))
    return result


def mixed_activity_window(results, window, players):
    complete_minutes = int((window['end_monotonic']-window['start_monotonic'])//60)
    minutes = {}
    for minute in range(complete_minutes):
        activity = collections.Counter()
        for worker in results:
            activity.update(worker.get('mixed_minute_counts', {}).get(str(minute), {}))
        minutes[str(minute)] = dict(activity)
    # Floors reject an initial burst followed by idle harvesting. They never
    # throttle offered actions or exempt storage failures.
    sustained = bool(minutes) and all(
        row.get('gather', 0) >= players/2 and row.get('craft', 0) >= players/50
        for row in minutes.values())
    return minutes, sustained


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--acceptance-profile", choices=["diagnostic", "local-two-schedulers", "local-500", "target-host"],
                        default="diagnostic", help="explicit evidence profile; does not certify a single run")
    parser.add_argument("--fail-fast", action="store_true", help="abort a failed workload early, retaining partial evidence")
    parser.add_argument("--players", type=int, default=1000)
    parser.add_argument("--workers", type=int, default=10)
    parser.add_argument("--schedulers", type=int, choices=range(1,65), default=2,
                        help="BEAM scheduler count; verified against runtime metadata")
    parser.add_argument("--seconds", type=float, default=120)
    parser.add_argument("--minimum-full-seconds", type=float, default=60)
    parser.add_argument("--warmup",type=float,default=0,help="warm-up after the scheduled last join; retain both total and post-warm-up latency")
    parser.add_argument("--tcp-backend", choices=["inet","socket"], default="inet")
    parser.add_argument("--scheduler-wait",choices=["default","sleep"],default="default",
                        help="diagnose idle spinning: sleep disables scheduler busy waiting, retaining scheduler counts")
    parser.add_argument("--map-tiles", type=int, choices=[512,1024,2048], default=512,
                        help="disposable square fixture size, including larger sparse-world scenarios")
    parser.add_argument("--population-span", type=int,
                        help="centre initial players inside this square, leaving the larger world cold")
    parser.add_argument("--settlement", action="store_true",
                        help="seed 64 completed roofed buildings through ordinary durable storage")
    parser.add_argument("--animals", action="store_true",
                        help="seed one deer per occupied chunk, up to 256, through ordinary durable storage")
    parser.add_argument('--terrain-work', action='store_true',
                        help='include activated-shovel terrain mutations and verify durable corner changes')
    parser.add_argument('--terrain-tools', type=int, default=1, choices=range(1,13),
                        help='finite starting shovels per digging actor; long soaks need replacements')
    parser.add_argument('--quarry-work', action='store_true',
                        help='include ordinary quarrying on exposed rock and verify durable bedrock changes')
    parser.add_argument("--layout", choices=["spread", "dense", "dense-interior"], default="spread",
                        help="dense crosses a region junction; dense-interior crosses chunks within one region")
    parser.add_argument("--scenario",choices=["movement","mixed","travel","login-burst"],default="movement")
    parser.add_argument("--port", type=int, default=14000)
    parser.add_argument("--output-directory", required=True)
    parser.add_argument("--server-host", help="SSH host for an isolated server; generators stay local")
    parser.add_argument("--server-root", help="absolute project root already built on the SSH host")
    parser.add_argument("--erlang-bin", help="absolute directory containing the fixture's escript (on server-host when remote)")
    parser.add_argument("--direct-host", help="connect generators directly to this host; opens the disposable fixture listener publicly")
    parser.add_argument("--join-interval", type=float, default=.05, help="seconds between global player joins")
    parser.add_argument("--protocol",type=int,help="wire version for an archived baseline (normally from fixture metadata)")
    parser.add_argument("--diagnose-movement", action="store_true", help="bounded local stalled-input snapshots; diagnostic only")
    parser.add_argument("--profile", action="store_true", help="profile region CPU for five seconds after ramp-up; diagnostic only")
    parser.add_argument("--jit-perf", action="store_true", help="write Linux JIT symbols for external perf sampling; diagnostic only")
    parser.add_argument("--profile-delay", type=float, help="seconds after fixture readiness to start diagnostic profiling")
    parser.add_argument("--profile-scope",choices=["regions","vm","runtime"],default="regions",help="with --profile, trace region owners/all VM processes, or sample runtime categories and process reductions; diagnostic only")
    parser.add_argument("--ecology-mode", choices=["legacy", "disabled", "normal", "backlog"], default="legacy",
                        help="legacy has no ecology pages; disabled retains ecological data with the worker suspended")
    parser.add_argument("--ecology-epoch-minute",type=int,help="shared UTC-minute fixture anchor for matched succession event identities")
    parser.add_argument("--trees",action="store_true",help="include eight durable mature pines per fixture chunk")
    parser.add_argument('--consume-forage',action='store_true',help='sustain mixed actors with ordinary consumption of gathered berries')
    args = parser.parse_args()
    if args.consume_forage and args.scenario!='mixed':
        parser.error('forage consumption requires the mixed scenario')
    if args.terrain_work and args.scenario!='mixed':
        parser.error('terrain work requires the mixed scenario')
    if args.quarry_work and args.scenario!='mixed':
        parser.error('quarry work requires the mixed scenario')
    if args.population_span is not None and not 64 <= args.population_span <= args.map_tiles:
        parser.error("population span must be between 64 and the fixture map width")
    if args.acceptance_profile in ("local-two-schedulers", "local-500") and args.server_host:
        parser.error("local profiles require a local isolated server")
    if args.acceptance_profile == "local-two-schedulers" and args.schedulers != 2:
        parser.error("local-two-schedulers requires --schedulers 2")
    if args.acceptance_profile == "local-500" and (args.players != 500 or args.minimum_full_seconds < 600):
        parser.error("local-500 requires 500 players and at least 600 measured full-population seconds")
    if bool(args.server_host) != bool(args.server_root):
        parser.error("--server-host and --server-root are required together")
    if args.direct_host and not args.server_host:
        parser.error("--direct-host requires --server-host")
    if args.erlang_bin and not Path(args.erlang_bin).is_absolute():
        parser.error("--erlang-bin must be an absolute directory")
    if args.profile_delay is not None and (not args.profile or not math.isfinite(args.profile_delay) or args.profile_delay < 0):
        parser.error("profile delay requires --profile and finite nonnegative seconds")
    if args.ecology_epoch_minute is not None and not 310000<args.ecology_epoch_minute<2**32:
        parser.error("ecology epoch must leave room for the fixture's real-time history")
    if not (1 <= args.workers <= args.players and args.seconds > 0 and args.minimum_full_seconds > 0 and args.join_interval >= 0):
        parser.error("require 1 <= workers <= players and positive durations")
    if args.warmup<0 or args.seconds-args.players*args.join_interval-args.warmup-2<args.minimum_full_seconds:
        parser.error("duration must include global join ramp, warm-up and minimum full-population measurement")
    out = Path(args.output_directory).resolve()
    out.mkdir(parents=True, exist_ok=True)
    if any(out.iterdir()):
        parser.error("output directory must be empty to preserve previous evidence")
    scripts = Path(__file__).resolve().parent
    root = scripts.parent.parent
    provenance = source_snapshot(root, out / "generator-source.zip")
    (out / "source-sha256.json").write_text(json.dumps(provenance["source_sha256"], indent=2) + "\n")
    # Capture provenance before the run: work may continue in the checkout
    # while the isolated remote server is exercising its already-built source.
    build_revision = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=root, text=True).strip()
    tracked_diff = subprocess.check_output(["git", "diff", "HEAD", "--", "server"], cwd=root, text=True)
    (out / "source.diff").write_text(tracked_diff)
    world = Path(tempfile.mkdtemp(prefix="yonder-capacity-"))
    fixture = None
    children, logs, commands = [], [], []
    monitor_stop, monitor = threading.Event(), None
    metadata = {"generator_source_archive_sha256": provenance["source_archive_sha256"]}
    started = time.time()
    try:
        with prevent_sleep(metadata), (nullcontext(None) if args.server_host else IsolatedPostgres()) as database:
            if database:
                metadata["postgres_artifacts"] = str(database.root)
                metadata["hardware"] = hardware()
                metadata["postgres_version"] = subprocess.check_output([str(database.bin / "postgres"), "--version"], text=True).strip()
                metadata["postgres_settings"] = {"shared_buffers": "64MB", "max_connections": 32}
                metadata.update(provenance)
                metadata["source_archive"] = "generator-source.zip"
                metadata["beam_sha256"] = {p.name: hashlib.sha256(p.read_bytes()).hexdigest()
                    for p in sorted((root / "server/_build/default/lib/yonder/ebin").glob("*.beam"))}
            try:
                server_log = (out / "server.log").open("w")
                logs.append(server_log)
                command = ["escript", str(scripts / "load_fixture.escript"),
                    str(world), str(args.port), str(args.players), args.layout]
                env = dict(database.env if database else os.environ)
                env["ERL_FLAGS"] = env.get("ERL_FLAGS", "") + f" +S {args.schedulers}:{args.schedulers}"
                if args.erlang_bin and not args.server_host:
                    env["PATH"]=args.erlang_bin+os.pathsep+env.get("PATH","")
                env["YONDER_TCP_BACKEND"] = args.tcp_backend
                env["YONDER_SCHEDULER_WAIT"] = args.scheduler_wait
                if args.scheduler_wait=="sleep":
                    env["ERL_FLAGS"]=env.get("ERL_FLAGS","")+" +sbwt none +sbwtdcpu none +sbwtdio none"
                if args.jit_perf:
                    env["ERL_FLAGS"]=env.get("ERL_FLAGS","")+" +JPperf true"
                env["YONDER_LOAD_TILES"] = str(args.map_tiles)
                env["YONDER_LOAD_POPULATION_SPAN"] = str(args.population_span or args.map_tiles)
                env["YONDER_LOAD_SETTLEMENT"] = str(int(args.settlement))
                env["YONDER_LOAD_ANIMALS"] = str(int(args.animals))
                env['YONDER_LOAD_TERRAIN_WORK'] = str(int(args.terrain_work))
                env['YONDER_LOAD_TERRAIN_TOOLS'] = str(args.terrain_tools)
                env['YONDER_LOAD_QUARRY_WORK'] = str(int(args.quarry_work))
                env["YONDER_LOAD_ECOLOGY"] = args.ecology_mode
                if args.ecology_epoch_minute is not None:
                    env['YONDER_ECOLOGY_EPOCH_MINUTE']=str(args.ecology_epoch_minute)
                env["YONDER_LOAD_TREES"] = "1" if args.trees else "0"
                env["YONDER_LOAD_MIXED"] = "1" if args.scenario=='mixed' else "0"
                profile_delay = str(round((args.profile_delay if args.profile_delay is not None else args.players * args.join_interval + args.warmup + 20) * 1000))
                if args.diagnose_movement:
                    env["YONDER_DIAG_MOVEMENT"] = "1"
                if args.profile:
                    env.update(YONDER_PROFILE_REGIONS="1", YONDER_PROFILE_DELAY_MS=profile_delay,YONDER_PROFILE_SCOPE=args.profile_scope)
                if args.server_host:
                    remote_env = (["YONDER_PROFILE_REGIONS=1", f"YONDER_PROFILE_DELAY_MS={profile_delay}",f"YONDER_PROFILE_SCOPE={args.profile_scope}"] if args.profile else [])
                    remote_env.append(f"YONDER_TCP_BACKEND={args.tcp_backend}")
                    remote_env.append(f"YONDER_SCHEDULER_WAIT={args.scheduler_wait}")
                    runtime_flags = (f"+S {args.schedulers}:{args.schedulers} " + ("+sbwt none +sbwtdcpu none +sbwtdio none " if args.scheduler_wait=="sleep" else "")
                                     + ("+JPperf true" if args.jit_perf else "")).strip()
                    if runtime_flags:
                        remote_env.append("ERL_FLAGS="+runtime_flags)
                    remote_env.append(f"YONDER_LOAD_TILES={args.map_tiles}")
                    remote_env.append(f"YONDER_LOAD_POPULATION_SPAN={args.population_span or args.map_tiles}")
                    remote_env.append(f"YONDER_LOAD_SETTLEMENT={int(args.settlement)}")
                    remote_env.append(f"YONDER_LOAD_ANIMALS={int(args.animals)}")
                    remote_env.append(f"YONDER_LOAD_TERRAIN_WORK={int(args.terrain_work)}")
                    remote_env.append(f"YONDER_LOAD_TERRAIN_TOOLS={args.terrain_tools}")
                    remote_env.append(f"YONDER_LOAD_QUARRY_WORK={int(args.quarry_work)}")
                    remote_env.append(f"YONDER_LOAD_ECOLOGY={args.ecology_mode}")
                    if args.ecology_epoch_minute is not None:
                        remote_env.append(f"YONDER_ECOLOGY_EPOCH_MINUTE={args.ecology_epoch_minute}")
                    remote_env.append(f"YONDER_LOAD_TREES={int(args.trees)}")
                    remote_env.append(f"YONDER_LOAD_MIXED={int(args.scenario=='mixed')}")
                    if args.erlang_bin:
                        remote_env.append("YONDER_ERLANG_BIN="+args.erlang_bin)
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
                deadline = monotonic() + 120 * (args.map_tiles/512)**2
                while monotonic() < deadline and fixture.poll() is None:
                    lines = (out / "server.log").read_text().splitlines()
                    for line in lines:
                        if line.startswith("ARTIFACTS "):
                            metadata.update(json.loads(line[10:]))
                    ready = next((line[6:] for line in lines
                                  if line.startswith("READY ")), None)
                    if ready:
                        metadata.update(json.loads(ready))
                        if database and (sys.platform == "darwin" or Path("/proc/stat").is_file()):
                            monitor = threading.Thread(target=sample_host,
                                args=(monitor_stop, world / "resources.jsonl", fixture.pid,
                                      int((database.root / "data/postmaster.pid").read_text().splitlines()[0])), daemon=True)
                            monitor.start()
                        break
                    time.sleep(.1)
                else:
                    raise RuntimeError("fixture did not become ready; inspect server.log")
                offset = 0
                measure_base=monotonic()
                measure_start=measure_base+args.players*args.join_interval+args.warmup+2
                measure_end=measure_base+args.seconds
                metadata["measurement_window"]={"start_monotonic":measure_start,"end_monotonic":measure_end,
                    "start_unix_ms":round((time.time()+measure_start-monotonic())*1000),
                    "end_unix_ms":round((time.time()+measure_end-monotonic())*1000)}
                for worker in range(args.workers):
                    count = args.players // args.workers + (worker < args.players % args.workers)
                    command = [sys.executable, str(scripts / "tcp_load.py"), "--host", args.direct_host or "127.0.0.1",
                        "--port", str(args.port), "--protocol", str(args.protocol or metadata.get("protocol",52)), "--players", str(count), "--player-offset", str(offset),
                        "--seconds", str(args.seconds), "--measure-start",str(measure_start),"--measure-end",str(measure_end), "--layout", args.layout, "--scenario",args.scenario,"--histograms",
                        "--join-interval", str(args.join_interval),
                        "--output", str(out / f"worker-{worker}.json")]
                    if args.terrain_work:
                        command.append('--terrain-work')
                    if args.quarry_work:
                        command.append('--quarry-work')
                    if args.consume_forage:
                        command.append('--consume-forage')
                    log = (out / f"worker-{worker}.log").open("w")
                    logs.append(log)
                    children.append(subprocess.Popen(command, stdout=log, stderr=subprocess.STDOUT, cwd=root))
                    commands.append(command)
                    offset += count
                print(f"Started {args.workers} generators for {args.players} players", flush=True)
                deadline = monotonic() + args.seconds + args.players * args.join_interval + 60
                while any(child.poll() is None for child in children):
                    if monotonic() > deadline:
                        raise TimeoutError("generator deadline exceeded")
                    if fixture.poll() is not None:
                        raise RuntimeError("fixture exited during workload")
                    if args.fail_fast:
                        for worker in range(args.workers):
                            progress_file = out / f"worker-{worker}.json.progress.json"
                            if progress_file.exists():
                                progress = json.loads(progress_file.read_text())
                                fatal_counts = {k: progress.get("counts", {}).get(k, 0) for k in
                                    ("input_timeouts", "unexpected_ack", "unexpected_disconnects", "decode_errors",
                                     "mixed_unexpected_rejections")}
                                if args.ecology_mode != "legacy":
                                    fatal_counts["mixed_storage_rejections"] = progress.get("counts", {}).get("mixed_storage_rejections", 0)
                                if progress.get("errors") or any(fatal_counts.values()):
                                    (out / "diagnostic_abort.json").write_text(json.dumps({
                                        "qualification": False, "worker": worker, "progress": progress}, indent=2)+"\n")
                                    if not args.server_host and not args.diagnose_movement:
                                        snapshot_failed_fixture(fixture, world, progress)
                                    raise RuntimeError("workload failed; details in diagnostic_abort.json")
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
                monitor_stop.set()
                if monitor:
                    monitor.join(timeout=5)
                if (world / "metrics.jsonl").exists():
                    shutil.copy2(world / "metrics.jsonl", out / "metrics.jsonl")
                if (world / "resources.jsonl").exists():
                    shutil.copy2(world / "resources.jsonl", out / "resources.jsonl")
                if (world / "movement-diagnostics.jsonl").exists():
                    shutil.copy2(world / "movement-diagnostics.jsonl", out / "movement-diagnostics.jsonl")
                if (world / "movement-diagnostic-targets.json").exists():
                    shutil.copy2(world / "movement-diagnostic-targets.json", out / "movement-diagnostic-targets.json")
                if args.profile and (world / "region-profile.txt").exists():
                    shutil.copy2(world / "region-profile.txt",out / "region-profile.txt")
                if database and (database.root / "postgres.log").exists():
                    shutil.copy2(database.root / "postgres.log", out / "postgres.log")
            if not database and "world_artifacts" in metadata:
                for source, name in [(Path(metadata["world_artifacts"]) / "metrics.jsonl", "metrics.jsonl"),
                                     (Path(metadata["world_artifacts"]) / "resources.jsonl", "resources.jsonl"),
                                     (Path(metadata["postgres_artifacts"]) / "postgres.log", "postgres.log")]:
                    subprocess.run(["scp", "-q", f"{args.server_host}:{source}", str(out / name)], check=True)
                if args.profile:
                    subprocess.run(["scp", "-q", f"{args.server_host}:{metadata['world_artifacts']}/region-profile.txt",
                        str(out / "region-profile.txt")], check=True)
                if "source_archive" in metadata:
                    destination = out / "server-source.zip"
                    subprocess.run(["scp", "-q", f"{args.server_host}:{metadata['source_archive']}", str(destination)], check=True)
                    if hashlib.sha256(destination.read_bytes()).hexdigest() != metadata["source_archive_sha256"]:
                        raise RuntimeError("server source archive checksum mismatch")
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
    measured_ack=merge_histograms(results,"measured_ack_rtt")
    action_kinds=sorted({k for r in results for k in r.get('measured_action_by_kind',{})})
    action_by_kind={k:merge_histograms([r for r in results if 'action_kind_'+k in r['histograms']],
                                     'action_kind_'+k) for k in action_kinds}
    window=metadata["measurement_window"]
    measured_samples=[s for s in samples if window["start_unix_ms"]<=s["timestamp_ms"]<=window["end_unix_ms"]]
    measured_full=population_window(measured_samples,args.players)
    measured_activity=server_activity_window(measured_samples)
    measured_movement=movement_window(results, 'measured')
    measured_ecology=ecology_activity_window(measured_samples)
    server_latency = latency_window(samples, window)
    resource_file = out / "resources.jsonl"
    resource_samples = [json.loads(line) for line in resource_file.read_text().splitlines()] if resource_file.exists() else []
    resources = resource_window(resource_samples, window, metadata["hardware"]["logical_cpus"])
    continuity = {name: sampling_continuity(rows, window)
                  for name, rows in [('server', samples), ('resources', resource_samples)]}
    gates = {
        "movement_correctness": all(r["correctness_passed"] for r in results) and metrics["passed"],
        "all_joined": counts["joined"] == args.players,
        "initial_stream_complete": sum(r["initial_stream"]["count"] for r in results) == args.players,
        "full_population_duration": full["seconds"] >= args.minimum_full_seconds,
        "offered_rate": full["offered_per_second"] >= args.players * 20 * .98,
        "latency": bool(measured_ack["count"] and measured_ack["p95_ms"] < 50 and measured_ack["p99_ms"] < 100),
        "measured_full_population": measured_full["seconds"]>=args.minimum_full_seconds-2,
        "checkpoint_progress": full.get("checkpoint_rows_saved",0)>=args.players,
        "checkpoint_errors": (metrics["counters"].get("checkpoint_rows_persistence_failed") == 0
            if args.acceptance_profile in ("local-two-schedulers", "local-500")
            else metrics["counters"].get("checkpoint_rows_failed", 0) == 0),
        # Worker exit 1 reports a completed failed diagnostic (including a
        # pre-existing latency miss), not an abnormal process termination.
        # Correctness and workload errors are checked independently above.
        "clean_shutdown": fixture.returncode == 0 and all(c.returncode in (0, 1) and not r["errors"]
            for c, r in zip(children, results)),
    }
    gates["requested_schedulers"] = metadata.get("schedulers") == args.schedulers
    gates['continuous_measurement'] = all(v['passed'] for v in continuity.values())
    if args.scenario == 'travel':
        gates['measured_chunk_crossings'] = measured_movement['available'] and measured_movement['chunk_transitions'] > 0
        gates['measured_region_crossings'] = measured_movement['available'] and measured_movement['region_transitions'] > 0
        gates['completed_region_handoffs'] = measured_activity.get('counter_deltas', {}).get('region_handoffs_completed', 0) > 0
    gates['handoff_errors'] = all(measured_activity.get('counter_deltas', {}).get(key, 0) == 0 for key in
                                  ('handoff_deadline_disconnects', 'handoff_join_failures', 'handoff_commit_failures'))
    if args.acceptance_profile in ("local-two-schedulers", "local-500"):
        movement = server_latency.get("input_to_simulation", {})
        gates["server_latency"] = bool(server_latency["available"] and movement.get("count", 0)
            and movement.get("p95_ms") is not None and movement["p95_ms"] < 50
            and movement.get("p99_ms") is not None and movement["p99_ms"] < 100)
        gates["local_resources"] = bool(resources["available"]
            and resources["combined_rss_max_bytes"] <= 4 * 1024**3)
        if args.acceptance_profile == "local-two-schedulers":
            gates["two_schedulers"] = metadata.get("schedulers") == 2
    if args.ecology_mode in ("normal", "backlog"):
        # This is only a liveness diagnostic. The full 24-hour lateness and
        # recovery requirements need a longer, representative qualification.
        gates["ecology_progress"] = metrics["counters"].get("ecology_transitions", 0) > 0
        gates["ecology_measurement_progress"] = measured_ecology["progress"]
        gates["ecology_reservation"] = metrics["counters"].get("ecology_reserved_bytes", 0) <= 16 * 1024 * 1024
        gates["ecology_cache_budget"] = metrics['counters'].get('ecology_cache_charge',0)<=16*1024*1024
        gates["ecology_job_budget"] = (all(k in metrics['counters'] for k in
            ['ecology_job_candidates_max','ecology_job_input_bytes_max','ecology_job_changed_tiles_max','ecology_job_tree_births_max'])
            and metrics['counters'].get('ecology_job_candidates_max',0)<=1024
            and metrics['counters'].get('ecology_job_input_bytes_max',0)<=65536
            and metrics['counters'].get('ecology_job_changed_tiles_max',0)<=64
            and metrics['counters'].get('ecology_job_tree_births_max',0)<=2)
        if args.ecology_mode == "backlog":
            gates["ecology_backlog_age"] = metrics["counters"].get("ecology_oldest_processed_lateness_ms", 0) >= 180 * 86400000
    if args.scenario=='mixed':
        gates['mixed_progress']=counts['mixed_gather_completed']>0 and counts['mixed_craft_completed']>0
    final = {}
    if args.animals or args.terrain_work or args.quarry_work:
        for line in (out/'server.log').read_text().splitlines():
            if line.startswith('FINAL '):
                final.update(json.loads(line[6:]))
    if args.animals:
        metadata['animal_verification'] = final
        gates['animals_present'] = metadata.get('fixture_animals', 0) > 0
        gates['animal_durable_progress'] = final.get('animals_with_committed_updates', 0) > 0
        gates['animal_movement_progress'] = (len(measured_samples) >= 2 and
            measured_samples[-1].get('counters', {}).get('animal_path_replans', 0) >
            measured_samples[0].get('counters', {}).get('animal_path_replans', 0))
    mixed_minutes = {}
    if args.scenario == 'mixed':
        mixed_minutes, gates['mixed_sustained'] = mixed_activity_window(results, window, args.players)
    if args.terrain_work:
        metadata['terrain_verification'] = final
        gates['terrain_durable_progress'] = final.get('terrain_committed_corners',0)>0
        gates['terrain_sustained'] = bool(mixed_minutes) and all(
            row.get('terrain_dig',0)>=args.players/2 for row in mixed_minutes.values())
    if args.quarry_work:
        metadata['quarry_verification'] = final
        gates['quarry_present'] = metadata.get('fixture_quarry_work') is True
        gates['quarry_durable_progress'] = final.get('quarry_committed_corners',0)>0
        # Rock occupies a quarter of fixture corner columns; players also
        # keep gathering/crafting/travelling and use real mining durations.
        gates['quarry_sustained'] = bool(mixed_minutes) and all(
            row.get('quarry',0)>=max(1,args.players/8) for row in mixed_minutes.values())
    result = {"diagnostic_passed": all(gates.values()), "qualification": False,
        "measured_action_by_kind": action_by_kind,
        "gates": gates, "measured_ecology": measured_ecology,
        "ecology_lateness": ecology_lateness_window(measured_samples),
        "workload": vars(args), "hardware": hardware(), "server": metadata,
        "build_revision": build_revision,
        "tracked_diff": tracked_diff,
        "counts": dict(counts), "mixed_minute_counts": mixed_minutes, "full_population": full, "server_metrics": metrics,
        "movement_observation": {'total': movement_window(results, 'total'), 'measured': measured_movement,
            'limits': 'Successive correlated authoritative ACK positions; distance is sampled path length. '
                      'Geometric region crossings and completed server handoffs are reported separately.'},
        "measured_server_activity": measured_activity,
        "measured_resources": resources, "measured_server_latency": server_latency,
        "sampling_continuity": continuity,
        "generator_resources": [r.get("generator_resources") for r in results],
        "authoritative_ack_rtt": ack,"measured_ack_rtt":measured_ack,"measured_full_population":measured_full,
        "measured_probe_rtt":merge_histograms(results,"measured_probe_rtt"),
        "action_accept_rtt":merge_histograms(results,"action_accept_rtt"),
        "measured_action_accept_rtt":merge_histograms(results,"measured_action_accept_rtt"),
        "world_probe_rtt": merge_histograms(results, "world_probe_rtt"),
        "joins": merge_histograms(results, "joins"),
        "first_chunk": merge_histograms(results, "first_chunk"),
        "initial_stream": merge_histograms(results, "initial_stream"),
        "errors": [error for r in results for error in r["errors"]],
        "unexpected_action_error_examples": [e for r in results for e in r.get("unexpected_action_error_examples", [])],
        "action_error_examples": [example for r in results for example in r.get("action_error_examples", [])],
        "input_timeout_examples": [example for r in results for example in r.get("input_timeout_examples", [])],
        "limits": ("Separate generator host over direct TCP; latency includes network. " if args.direct_host else
            "Separate generator host over SSH tunnel; latency includes network and tunnel overhead. " if args.server_host else "Shared local host. ")
            + f"{metadata.get('schedulers', 'Unknown')} schedulers, flat fixture with {metadata.get('fixture_trees',0)} initial trees; ecology mode {args.ecology_mode}. Ecological packets are decoded by generators. This short diagnostic does not qualify mixed gameplay, six-month succession, CPU overhead or soak. Offered-rate gate allows 2% scheduling tolerance."}
    (out / "result.json").write_text(json.dumps(result, indent=2) + "\n")
    print(json.dumps({key: result[key] for key in ["diagnostic_passed", "gates", "full_population", "authoritative_ack_rtt", "measured_ack_rtt", "errors"]}, indent=2))
    raise SystemExit(0 if result["diagnostic_passed"] else 1)


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""Strict paired ten-minute prerequisite; never certifies the full ecology gate."""
import argparse
import hashlib
import json
import math
from pathlib import Path


def number(value, minimum=0):
    return type(value) in (int, float) and math.isfinite(value) and value >= minimum


def preexisting_storage_rejections(run):
    """A reference may expose a failure that the candidate must eliminate.

    This never exempts lost inputs, disconnects, persistence/checkpoint failures,
    queue growth, unknown errors, or candidate failures. Raw gates remain false.
    """
    counts = run.get('counts', {})
    rejected = counts.get('mixed_storage_rejections', 0)
    known = rejected + sum(counts.get(key, 0) for key in
        ('mixed_expected_exhaustion', 'mixed_expected_terrain', 'mixed_expected_revision', 'mixed_interruptions'))
    return (number(rejected, 1) and counts.get('mixed_mutations_failed') == known
        and run.get('errors') == [] and run.get('server_metrics', {}).get('passed') is True
        and all(counts.get(key, 0) == 0 for key in ('input_timeouts', 'unexpected_ack',
            'unexpected_disconnects', 'unacknowledged_at_end', 'decode_errors', 'mixed_unresolved_at_end')))


def compare(baseline, candidate, profile="target-host"):
    checks, differences, preexisting = {}, {}, []
    a, b = baseline.get("server", {}), candidate.get("server", {})
    wa, wb = baseline.get("workload", {}), candidate.get("workload", {})
    checks["identical_server_hardware"] = bool(a.get("hardware")) and a.get("hardware") == b.get("hardware")
    checks["identical_generator_hardware"] = bool(baseline.get("hardware")) and baseline.get("hardware") == candidate.get("hardware")
    separate_generator = all(
        bool(r.get("server", {}).get("hardware", {}).get("hostname"))
        and bool(r.get("hardware", {}).get("hostname"))
        and r["server"]["hardware"]["hostname"] != r["hardware"]["hostname"]
        and r.get("workload", {}).get("direct_host") for r in (baseline, candidate))
    hw = b.get("hardware", {})
    local = profile == "local-two-schedulers"
    checks["known_profile"] = profile in ("local-two-schedulers", "target-host")
    if local:
        for key in ("postgres_version", "postgres_settings"):
            checks["matched_" + key] = bool(a.get(key)) and a.get(key) == b.get(key)
        checks["explicit_local_profile"] = all(r.get("workload", {}).get("acceptance_profile") == profile
                                              for r in (baseline, candidate))
        checks["shared_local_host"] = all(r.get("server", {}).get("hardware") == r.get("hardware")
            and not r.get("workload", {}).get("server_host") and not r.get("workload", {}).get("direct_host")
            for r in (baseline, candidate))
    else:
        checks["separate_generator"] = separate_generator
        checks["target_host"] = hw.get("logical_cpus") == 2 and 3_500_000_000 <= hw.get("ram_bytes", 0) <= 4 * 1024**3
    for key in ("runtime", "compiler_version", "schedulers", "tcp_backend", "scheduler_wait", "map_sha256", "fixture_trees", "tiles"):
        checks["matched_" + key] = key in a and a.get(key) == b.get(key)
    for key in ("players", "workers", "layout", "scenario", "join_interval", "warmup"):
        checks["matched_workload_" + key] = key in wa and wa.get(key) == wb.get(key)
    checks["matched_population_span"] = wa.get('population_span') == wb.get('population_span')
    checks["matched_settlement"] = wa.get('settlement', False) == wb.get('settlement', False)
    checks["matched_animals"] = wa.get('animals', False) == wb.get('animals', False)
    checks['matched_terrain_work'] = wa.get('terrain_work',False)==wb.get('terrain_work',False)
    checks['matched_terrain_tools'] = wa.get('terrain_tools',1)==wb.get('terrain_tools',1)
    checks['matched_fixture_terrain_tools'] = a.get('fixture_terrain_tools',0)==b.get('fixture_terrain_tools',0)
    checks['matched_quarry_work'] = wa.get('quarry_work',False)==wb.get('quarry_work',False)
    checks['matched_consume_forage'] = wa.get('consume_forage',False)==wb.get('consume_forage',False)
    checks['matched_fixture_terrain_work'] = a.get('fixture_terrain_work',False)==b.get('fixture_terrain_work',False)
    checks['matched_fixture_quarry_work'] = a.get('fixture_quarry_work',False)==b.get('fixture_quarry_work',False)
    checks["matched_fixture_animals"] = a.get('fixture_animals', 0) == b.get('fixture_animals', 0)
    checks["fixed_ecology_epoch"] = wa.get("ecology_epoch_minute") is not None and wa.get("ecology_epoch_minute") == wb.get("ecology_epoch_minute")
    checks["500_players"] = wa.get("players") == wb.get("players") == 500
    # Server sources deliberately differ; workload and measurement code must not.
    for path in ("tcp_load.py", "load_fixture.escript", "capacity_check.py",
                 "capacity_macos.py", "capacity_remote_fixture.py", "capacity_latency.py"):
        name = "server/scripts/" + path
        before = a.get("source_sha256", {}).get(name)
        after = b.get("source_sha256", {}).get(name)
        checks["matched_harness_" + path] = bool(before) and before == after
    checks["unprofiled"] = not any(r.get("workload", {}).get(k, False)
        for r in (baseline, candidate) for k in ("profile", "jit_perf", "diagnose_movement"))

    for label, run in (("baseline", baseline), ("candidate", candidate)):
        server, work = run.get("server", {}), run.get("workload", {})
        full = run.get("measured_full_population", {})
        checks[label + "_ten_minutes"] = number(full.get("seconds"), 600) and number(work.get("warmup"), 1)
        checks[label + "_offered_rate"] = number(full.get("offered_per_second"), 9800)
        checks[label + "_postgres"] = server.get("storage_backend") == "postgres" and server.get("schedulers") == 2
        checks[label + "_compiled_provenance"] = bool(server.get("source_sha256")) and bool(server.get("beam_sha256"))
        gates = run.get("gates", {})
        required = {"movement_correctness", "all_joined", "initial_stream_complete", "full_population_duration",
                    "offered_rate", "latency", "measured_full_population", "checkpoint_progress",
                    "checkpoint_errors", "clean_shutdown"}
        # The candidate must fix pre-existing absolute-latency failures. An
        # improved candidate must not fail solely because its baseline was slow.
        if work.get("scenario") == "mixed":
            required.add("mixed_sustained")
        ignored = {"latency", "server_latency"} if label == "baseline" else set()
        if label == 'baseline' and gates.get('movement_correctness') is False and preexisting_storage_rejections(run):
            ignored.add('movement_correctness')
            preexisting.append('baseline_storage_rejections: '+str(run['counts']['mixed_storage_rejections']))
        checks[label + "_operational_gates"] = required <= gates.keys() and all(
            v is True for k, v in gates.items() if k not in ignored) and run.get("errors") == []
        latency = run.get("measured_ack_rtt", {})
        absolute_movement = number(latency.get("count"), 1) and all(
            number(latency.get(k)) and latency[k] < limit
            for k, limit in (("p95_ms", 50), ("p99_ms", 100)))
        if label == "candidate":
            checks[label + "_absolute_movement"] = absolute_movement
        elif not absolute_movement:
            preexisting.append("baseline_absolute_movement")
        checks[label + "_actions_measured"] = number(run.get("measured_action_accept_rtt", {}).get("count"), 1)
        resources = run.get("measured_resources", {})
        checks[label + "_cpu_memory_measured"] = resources.get("available") is True and all(
            number(resources.get("cpu_seconds", {}).get(k)) for k in ("game", "postgres"))
        memory = resources.get("combined_rss_max_bytes" if local else "combined_pss_max_bytes")
        checks[label + "_host_memory"] = number(memory, 1) and memory <= (4 * 1024**3 if local else hw.get("ram_bytes", 0))
        if local:
            latency = run.get("measured_server_latency", {})
            checks[label + "_server_latency_measured"] = (latency.get("available") is True
                and number(latency.get("seconds"), 600)
                and all(number(latency.get(k, {}).get("count"), 1) for k in ("input_to_simulation", "action_request")))
            movement = latency.get("input_to_simulation", {})
            absolute_server = all(number(movement.get(k)) and movement[k] < limit
                for k, limit in (("p95_ms", 50), ("p99_ms", 100)))
            if label == "candidate":
                checks[label + "_absolute_server_movement"] = absolute_server
            elif not absolute_server:
                preexisting.append("baseline_absolute_server_movement")
        checks[label + "_resource_duration"] = number(resources.get("seconds"), 600)
        counters = run.get("server_metrics", {}).get("counters", {})
        if work.get("ecology_mode") in ("disabled", "normal", "backlog"):
            checks[label + "_ecology_memory"] = number(counters.get("ecology_cache_charge")) and counters["ecology_cache_charge"] <= 16 * 1024**2
            for key, limit in (("ecology_job_input_bytes_max", 65536), ("ecology_job_changed_tiles_max", 64),
                               ("ecology_job_tree_births_max", 2)):
                checks[label + "_" + key] = number(counters.get(key)) and counters[key] <= limit
            if work.get("ecology_mode") != "disabled":
                checks[label + "_ecology_progress"] = number(counters.get("ecology_transitions"), 1)

    for field in ("measured_ack_rtt", "measured_action_accept_rtt"):
        for percentile in ("p95_ms", "p99_ms"):
            before, after = baseline.get(field, {}).get(percentile), candidate.get(field, {}).get(percentile)
            name = field + "_" + percentile
            valid = number(before) and number(after) and before > 0
            checks[name] = valid and after <= before * 1.05
            differences[name + "_percent"] = (after / before - 1) * 100 if valid else None
    if local:
        for field in ("input_to_simulation", "action_request"):
            for percentile in ("p95", "p99"):
                before = baseline.get("measured_server_latency", {}).get(field, {}).get(percentile + "_lower_ms")
                after = candidate.get("measured_server_latency", {}).get(field, {}).get(percentile + "_ms")
                valid = number(before) and number(after) and before > 0
                name = "server_" + field + "_" + percentile
                # Conservative quantile bounds: bucket rounding cannot hide >5%.
                checks[name] = valid and after <= before * 1.05
                differences[name + "_maximum_percent"] = (after / before - 1) * 100 if valid else None
    before = baseline.get("measured_resources", {}).get("combined_cpu_percent_of_host")
    after = candidate.get("measured_resources", {}).get("combined_cpu_percent_of_host")
    valid = number(before) and number(after) and before > 0
    checks["combined_cpu_regression"] = valid and after <= before * 1.05
    differences["combined_cpu_percent"] = (after / before - 1) * 100 if valid else None
    return {"acceptance_profile": profile, "paired_prerequisite_passed": all(checks.values()), "qualification": False,
            "checks": checks, "differences": differences, "preexisting_baseline_failures": preexisting,
            "remaining_evidence": "Three matched pairs per comparison, representative workloads, useful progress, one-hour mixed gameplay, eight-hour soak, and post-content validation remain separate requirements."}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--profile", choices=["target-host", "local-two-schedulers"], default="target-host")
    parser.add_argument("baseline", type=Path)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()
    files = [args.baseline, args.candidate]
    result = compare(*(json.loads(p.read_text()) for p in files), profile=args.profile)
    result["inputs"] = [{"path": str(p.resolve()), "sha256": hashlib.sha256(p.read_bytes()).hexdigest()} for p in files]
    # Do not overwrite earlier evidence accidentally.
    with args.output.open("x") as output:
        output.write(json.dumps(result, indent=2) + "\n")
    print(json.dumps({"paired_prerequisite_passed": result["paired_prerequisite_passed"],
                      "failed_checks": [k for k, v in result["checks"].items() if not v]}, indent=2))
    return 0 if result["paired_prerequisite_passed"] else 1


if __name__ == "__main__":
    raise SystemExit(main())

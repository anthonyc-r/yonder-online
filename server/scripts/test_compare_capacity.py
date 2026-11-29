import copy
import unittest

from compare_capacity import compare


def fixture():
    return {
        "server": {"hardware": {"hostname": "target", "logical_cpus": 2, "ram_bytes": 4 * 1024**3},
                   "runtime": "OTP", "compiler_version": "compiler", "schedulers": 2,
                   "tcp_backend": "inet", "scheduler_wait": "default", "map_sha256": "map",
                   "fixture_trees": 1000, "tiles": 512, "storage_backend": "postgres",
                   "source_sha256": {"server/scripts/" + name: "hash" for name in
                       ("tcp_load.py", "load_fixture.escript", "capacity_check.py", "capacity_macos.py",
                        "capacity_remote_fixture.py", "capacity_latency.py")}, "beam_sha256": {"beam": "hash"}},
        "hardware": {"hostname": "generator", "logical_cpus": 8},
        "workload": {"players": 500, "workers": 5, "layout": "spread", "scenario": "mixed",
                     "join_interval": .15, "warmup": 60, "ecology_epoch_minute": 29000000,
                     "ecology_mode": "normal", "direct_host": "target"},
        "measured_full_population": {"seconds": 600, "offered_per_second": 10000},
        "gates": {key: True for key in ("movement_correctness", "all_joined", "initial_stream_complete",
                  "full_population_duration", "offered_rate", "latency", "measured_full_population",
                  "checkpoint_progress", "checkpoint_errors", "clean_shutdown", "mixed_sustained")},
        "errors": [],
        "measured_ack_rtt": {"count": 6000000, "p95_ms": 30, "p99_ms": 40},
        "measured_action_accept_rtt": {"count": 1000, "p95_ms": 40, "p99_ms": 60},
        "measured_resources": {"available": True, "seconds": 600, "cpu_seconds": {"game": 300, "postgres": 60},
                               "combined_cpu_percent_of_host": 30, "combined_pss_max_bytes": 1024**3},
        "server_metrics": {"counters": {"ecology_cache_charge": 1024**2, "ecology_job_input_bytes_max": 58000,
                           "ecology_job_changed_tiles_max": 64, "ecology_job_tree_births_max": 2,
                           "ecology_transitions": 1000}},
    }


class PairedCapacityTests(unittest.TestCase):
    def test_complete_pair_is_only_a_prerequisite(self):
        result = compare(fixture(), fixture())
        self.assertTrue(result["paired_prerequisite_passed"], result)
        self.assertFalse(result["qualification"])

    def test_incomplete_or_different_evidence_fails_closed(self):
        mutations = [
            lambda r: r["measured_full_population"].update(seconds=599),
            lambda r: r["measured_full_population"].update(offered_per_second=9700),
            lambda r: r["workload"].update(jit_perf=True),
            lambda r: r["workload"].update(diagnose_movement=True),
            lambda r: r["workload"].update(ecology_epoch_minute=None),
            lambda r: r["workload"].update(players=499),
            lambda r: r['workload'].update(terrain_work=True),
            lambda r: r['workload'].update(quarry_work=True),
            lambda r: r['workload'].update(terrain_tools=12),
            lambda r: r['workload'].update(consume_forage=True),
            lambda r: r['server'].update(fixture_terrain_work=True),
            lambda r: r['server'].update(fixture_quarry_work=True),
            lambda r: r['server'].update(fixture_terrain_tools=12),
            lambda r: r["server"].pop("beam_sha256"),
            lambda r: r["server"]["source_sha256"].update({"server/scripts/tcp_load.py": "different"}),
            lambda r: r["hardware"].update(hostname="target"),
            lambda r: r["gates"].update(checkpoint_errors="true"),
            lambda r: r["gates"].pop("all_joined"),
            lambda r: r["gates"].pop("mixed_sustained"),
            lambda r: r["errors"].append({"error": "disconnect"}),
            lambda r: r["measured_resources"].update(available=False),
            lambda r: r["measured_resources"].update(seconds=599),
            lambda r: r["measured_resources"].update(combined_pss_max_bytes=5 * 1024**3),
            lambda r: r["measured_action_accept_rtt"].update(count=0),
            lambda r: r["server_metrics"]["counters"].update(ecology_transitions=0),
            lambda r: r["server_metrics"]["counters"].update(ecology_cache_charge=16 * 1024**2 + 1),
            lambda r: r["server_metrics"]["counters"].update(ecology_job_tree_births_max=3),
        ]
        for index, mutate in enumerate(mutations):
            with self.subTest(index=index):
                candidate = fixture()
                mutate(candidate)
                self.assertFalse(compare(fixture(), candidate)["paired_prerequisite_passed"])
        self.assertFalse(compare({}, {})["paired_prerequisite_passed"])

    def test_candidate_must_meet_relative_and_absolute_limits(self):
        for field, key in (("measured_ack_rtt", "p95_ms"), ("measured_ack_rtt", "p99_ms"),
                           ("measured_action_accept_rtt", "p95_ms"), ("measured_action_accept_rtt", "p99_ms"),
                           ("measured_resources", "combined_cpu_percent_of_host")):
            candidate = fixture()
            candidate[field][key] *= 1.051
            with self.subTest(field=field, key=key):
                self.assertFalse(compare(fixture(), candidate)["paired_prerequisite_passed"])
        baseline = fixture()
        baseline["measured_ack_rtt"]["p95_ms"] = 51
        result = compare(baseline, fixture())
        self.assertTrue(result["paired_prerequisite_passed"])
        self.assertEqual(["baseline_absolute_movement"], result["preexisting_baseline_failures"])
        self.assertFalse(compare(baseline, baseline)["paired_prerequisite_passed"])

    def test_nonfinite_or_boolean_measurements_cannot_pass(self):
        for invalid in (float("inf"), float("nan"), True, -1):
            baseline = fixture()
            baseline["measured_resources"]["combined_cpu_percent_of_host"] = invalid
            candidate = copy.deepcopy(baseline)
            self.assertFalse(compare(baseline, candidate)["paired_prerequisite_passed"])

    def test_disabled_ecology_has_explicit_zero_work_measurements(self):
        baseline = fixture()
        baseline["workload"]["ecology_mode"] = "disabled"
        for key in ("ecology_job_input_bytes_max", "ecology_job_changed_tiles_max", "ecology_job_tree_births_max", "ecology_transitions"):
            baseline["server_metrics"]["counters"][key] = 0
        self.assertTrue(compare(baseline, fixture())["paired_prerequisite_passed"])
        del baseline["server_metrics"]["counters"]["ecology_job_input_bytes_max"]
        self.assertFalse(compare(baseline, fixture())["paired_prerequisite_passed"])


if __name__ == "__main__":
    unittest.main()

import unittest
from unittest.mock import Mock, patch
import tempfile
from pathlib import Path
from capacity_check import merge_histograms, population_window, resource_window, mixed_activity_window, ecology_activity_window, ecology_lateness_window, snapshot_failed_fixture, diagnostic_player_targets, prevent_sleep, movement_window, server_activity_window
from capacity_remote_fixture import process_stat
from tcp_load import MovementObservation, summarise_movement


class CapacityTests(unittest.TestCase):
    def test_scheduler_profiles_reject_mislabelled_or_short_acceptance(self):
        from capacity_check import main
        for flags in (
            ['--acceptance-profile', 'local-two-schedulers', '--schedulers', '8'],
            ['--acceptance-profile', 'local-500', '--players', '50', '--minimum-full-seconds', '600'],
            ['--acceptance-profile', 'local-500', '--players', '500', '--minimum-full-seconds', '60'],
            ['--schedulers', '0'],
        ):
            with patch('sys.argv', ['capacity_check', '--output-directory', '/unused', *flags]), \
                    patch('sys.stderr'), self.assertRaises(SystemExit) as raised:
                main()
            self.assertEqual(2, raised.exception.code)

    def test_power_guard_ends_on_failure_and_is_platform_specific(self):
        with patch("capacity_check.sys.platform", "darwin"), patch("capacity_check.subprocess.Popen") as start:
            metadata = {}
            with self.assertRaisesRegex(RuntimeError, "fixture failure"):
                with prevent_sleep(metadata):
                    self.assertEqual(["caffeinate", "-isu", "-w"], metadata["local_power_guard"]["command"][:3])
                    raise RuntimeError("fixture failure")
            start.return_value.terminate.assert_called_once()
            start.return_value.wait.assert_called_once_with(timeout=2)
        with patch("capacity_check.sys.platform", "linux"), patch("capacity_check.subprocess.Popen") as start:
            metadata = {}
            with prevent_sleep(metadata):
                self.assertEqual({}, metadata)
            start.assert_not_called()

    def test_post_failure_snapshot_is_bounded_and_preserves_original_error(self):
        with tempfile.TemporaryDirectory() as folder:
            world = Path(folder)
            (world / "movement-diagnostics.done").write_text("complete\n")
            fixture = Mock()
            snapshot_failed_fixture(fixture, world, {"input_timeout_examples": [{"client": 107}]*20})
            fixture.stdin.write.assert_called_once_with("diagnose\n")
            fixture.stdin.flush.assert_called_once()
            self.assertEqual('["load_107"]\n', (world / "movement-diagnostic-targets.json").read_text())
            fixture.stdin.write.side_effect = BrokenPipeError()
            snapshot_failed_fixture(fixture, world)

    def test_failure_targets_are_distinct_bounded_and_reject_invalid_ids(self):
        progress = {"input_timeout_examples": [{"client": 107}]*20 + [{"client": 201}],
                    "errors": [{"client": True}, {"client": -1}, {"client": "bad"},
                               *({"client": n} for n in range(1, 30))]}
        targets = diagnostic_player_targets(progress)
        self.assertEqual(["load_107", "load_201", "load_1"], targets[:3])
        self.assertEqual(16, len(targets))
        self.assertEqual(16, len(set(targets)))

    def test_lateness_requires_catchup_not_just_transitions(self):
        day = 86400000
        def sample(t, age):
            return {'timestamp_ms': 200*day+t, 'counters': {
                'ecology_oldest_due_ms': 200*day+t-age, 'ecology_transitions': t}}
        late = [sample(0, 180*day), sample(1000, 179*day)]
        self.assertFalse(ecology_lateness_window(late)['recovery_within_24_hours'])
        recovered = late + [sample(2000, day), sample(3000, 0)]
        report = ecology_lateness_window(recovered)
        self.assertTrue(report['recovery_within_24_hours'])
        self.assertFalse(report['normal_within_24_hours'])
        self.assertEqual(2, report['recovered_after_seconds'])
        self.assertEqual(1, report['caught_up_observed_seconds'])
        self.assertFalse(ecology_lateness_window(recovered+[sample(4000, 2*day)])['recovery_within_24_hours'])
        self.assertFalse(ecology_lateness_window(late+[sample(2*day, 0)])['recovery_within_24_hours'])
        self.assertTrue(ecology_lateness_window(recovered[-2:])['normal_within_24_hours'])
        self.assertFalse(ecology_lateness_window([{}, {}])['available'])

    def test_ecology_must_progress_during_measurement_or_have_no_due_work(self):
        def sample(t, jobs, candidates, due):
            return {'timestamp_ms': t, 'counters': {'ecology_job_starts': jobs,
                    'ecology_candidates': candidates, 'ecology_oldest_due_ms': due}}
        stalled = [sample(100, 10, 600, 50), sample(200, 10, 600, 50)]
        self.assertFalse(ecology_activity_window(stalled)['progress'])
        progressing = stalled + [sample(300, 11, 660, 50)]
        self.assertTrue(ecology_activity_window(progressing)['progress'])
        for due in (0, 400):
            self.assertTrue(ecology_activity_window(stalled+[sample(300, 10, 600, due)])['progress'])
        self.assertFalse(ecology_activity_window(stalled+[sample(300, 1, 60, 0)])['available'])
        missing = [{'timestamp_ms': 100}, {'timestamp_ms': 200}]
        self.assertFalse(ecology_activity_window(missing)['progress'])

    def test_mixed_work_requires_activity_in_every_complete_minute(self):
        window = {'start_monotonic': 100, 'end_monotonic': 228}
        worker = {'mixed_minute_counts': {'0': {'gather': 1000, 'craft': 50}}}
        minutes, passed = mixed_activity_window([worker], window, 500)
        self.assertFalse(passed)
        self.assertEqual({}, minutes['1'])
        worker['mixed_minute_counts']['1'] = {'gather': 250, 'craft': 10}
        self.assertTrue(mixed_activity_window([worker], window, 500)[1])
        worker['mixed_minute_counts']['1']['gather'] = 249
        self.assertFalse(mixed_activity_window([worker], window, 500)[1])

    def test_percentiles_merge_samples_not_worker_percentiles(self):
        results = [{"histograms": {"ack": {"buckets": {"10": 99}, "maximum": 1}}},
                   {"histograms": {"ack": {"buckets": {"1000": 1}, "maximum": 100}}}]
        merged = merge_histograms(results, "ack")
        self.assertEqual(100, merged["count"])
        self.assertEqual(1, merged["p95_ms"])
        self.assertEqual(100, merged["max_ms"])

    def test_population_window_does_not_bridge_disconnects(self):
        def sample(t, n, offered):
            return {"timestamp_ms": t * 1000, "sessions": n,
                    "counters": {"movement_offered": offered}, "world": {"queue": 0}}
        full = population_window([sample(0, 10, 0), sample(1, 10, 200),
                                  sample(2, 9, 390), sample(3, 10, 590),
                                  sample(4, 10, 790), sample(5, 10, 990)], 10)
        self.assertEqual(2, full["seconds"])
        self.assertEqual(200, full["offered_per_second"])

    def test_missing_full_population_is_not_a_pass(self):
        self.assertEqual(0, population_window([], 1000)["seconds"])

    def test_movement_aggregation_counts_players_and_preserves_global_bounds(self):
        workers=[]
        for positions in [[(31.,0.),(32.,0.)],[(255.,20.),(256.,20.)],[(100.,100.)]]:
            observation=MovementObservation()
            for pose in positions:
                observation.add(pose)
            workers.append({'movement_observation':{'measured':summarise_movement([observation])}})
        result=movement_window(workers,'measured')
        self.assertTrue(result['available'])
        self.assertEqual(3,result['players_observed'])
        self.assertEqual(2,result['players_crossed_chunks'])
        self.assertEqual(1,result['players_crossed_regions'])
        self.assertEqual(2,result['observed_distance_tiles'])
        self.assertEqual([31.,0.,256.,100.],result['position_bounds_tiles'])
        self.assertEqual([225.,100.],result['position_span_tiles'])
        self.assertEqual(0,result['player_distance_min_tiles'])
        self.assertFalse(movement_window(workers+[{}],'measured')['available'])
        self.assertFalse(movement_window([],'measured')['available'])

    def test_measured_server_activity_uses_window_deltas_and_marks_missing_rss(self):
        def sample(t,completed,memory,queue):
            return {'timestamp_ms':t*1000,'regions':2,'region_queue_max':queue,
                    'world':{'queue':queue+1},'run_queue':queue,'vm_memory':{'total':memory},
                    'rss_bytes':None,'session_sample':[{'queue':queue}],
                    'counters':{'region_handoffs_completed':completed,'handoff_join_failures':1}}
        result=server_activity_window([sample(10,8,100,3),sample(12,13,108,7)])
        self.assertTrue(result['available'])
        self.assertEqual(5,result['counter_deltas']['region_handoffs_completed'])
        self.assertEqual(0,result['counter_deltas']['handoff_join_failures'])
        self.assertEqual(7,result['region_queue_max'])
        self.assertEqual(8,result['world_queue_max'])
        self.assertEqual(4,result['vm_memory_change_bytes_per_s'])
        self.assertEqual(108,result['vm_memory_max_bytes'])
        self.assertIsNone(result['rss_max_bytes'])
        self.assertFalse(server_activity_window([])['available'])

    def test_process_cpu_includes_reaped_children_and_parses_comm(self):
        fields = ["0"] * 50
        fields[0] = "S"
        for index, value in [(11, 20), (12, 10), (13, 8), (14, 2), (19, 500), (21, 1200)]:
            fields[index] = str(value)
        self.assertEqual({"cpu_ticks": 40, "start_ticks": 500, "rss_pages": 1200},
                         process_stat("123 (worker (a b)) " + " ".join(fields)))

    def test_cpu_comparison_excludes_warmup_and_includes_postgres(self):
        def sample(t, game, pg):
            group = lambda cpu: {"cpu_seconds": cpu, "rss_bytes": 20, "pss_bytes": 10, "complete": True}
            return {"timestamp_ms": t * 1000, "host_cpu_busy_percent": 60,
                    "host_cpu_steal_percent": 0, "available_memory_kib": 100,
                    "fixture_processes": {"game": group(game), "postgres": group(pg)}}
        samples = [sample(0, 0, 0), sample(10, 9, 3), sample(20, 15, 7)]
        measured = resource_window(samples, {"start_unix_ms": 10000, "end_unix_ms": 20000}, 2)
        self.assertTrue(measured["available"])
        self.assertEqual({"game": 6, "postgres": 4}, measured["cpu_seconds"])
        self.assertEqual(50, measured["combined_cpu_percent_of_host"])
        self.assertEqual(20, measured["combined_pss_max_bytes"])
        samples[-1]["fixture_processes"]["postgres"]["complete"] = False
        self.assertFalse(resource_window(samples, {"start_unix_ms": 10000, "end_unix_ms": 20000}, 2)["available"])


if __name__ == "__main__":
    unittest.main()

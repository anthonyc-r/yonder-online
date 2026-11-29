import copy
import os
import signal
import subprocess
import sys
import unittest
from types import SimpleNamespace
from unittest.mock import Mock, patch

from capacity_latency import latency_window
from capacity_check import resource_window, sampling_continuity
from compare_capacity import compare
from test_compare_capacity import fixture


def local_fixture():
    run = fixture()
    run['hardware'] = run['server']['hardware'] = {'hostname': 'local', 'logical_cpus': 20, 'ram_bytes': 64*1024**3}
    run['server'].update(postgres_version='18.6', postgres_settings={'shared_buffers': '64MB', 'max_connections': 32})
    run['workload'].update(acceptance_profile='local-two-schedulers', direct_host=None)
    run['measured_resources'].update(combined_rss_max_bytes=1024**3)
    run['measured_server_latency'] = {'available': True, 'seconds': 600,
        'input_to_simulation': {'count': 10000, 'p95_ms': 25, 'p95_lower_ms': 24.75, 'p99_ms': 30, 'p99_lower_ms': 29.75},
        'action_request': {'count': 1000, 'p95_ms': 20, 'p95_lower_ms': 19.75, 'p99_ms': 25, 'p99_lower_ms': 24.75}}
    return run


class LocalCapacityTests(unittest.TestCase):
    def test_repeatability_collection_does_not_mask_invalid_measurements(self):
        from capacity_local_suite import collectable_comparison
        before, after = local_fixture(), local_fixture()
        after['measured_action_accept_rtt']['p99_ms'] *= 1.10
        comparison = compare(before, after, 'local-two-schedulers')
        self.assertFalse(comparison['paired_prerequisite_passed'])
        self.assertTrue(collectable_comparison(comparison))
        for key in ('candidate_operational_gates', 'matched_workload_players', 'candidate_absolute_movement'):
            invalid = copy.deepcopy(comparison)
            invalid['checks'][key] = False
            self.assertFalse(collectable_comparison(invalid))
        for value in (None, float('nan'), float('inf')):
            comparison['differences']['measured_action_accept_rtt_p99_ms_percent'] = value
            self.assertFalse(collectable_comparison(comparison))

    def test_specialist_profiles_keep_mixed_work_and_use_explicit_fixture_controls(self):
        from capacity_local_suite import fixture_arguments
        profiles = {p: fixture_arguments(p) for p in ('standard', 'settlement', 'cold', 'login-burst', 'animals', 'terrain-work')}
        self.assertIn('--settlement', profiles['settlement'])
        self.assertEqual(['--join-interval', '.15', '--map-tiles', '2048', '--population-span', '512'], profiles['cold'])
        self.assertEqual(['--join-interval', '0'], profiles['login-burst'])
        self.assertIn('--animals', profiles['animals'])
        self.assertIn('--terrain-work', profiles['terrain-work'])
        for flags in profiles.values():
            self.assertFalse({'--players', '--scenario', '--seconds', '--workers'} & set(flags))
        with self.assertRaises(KeyError):
            fixture_arguments('unknown')

    def test_sleep_or_missing_samples_cannot_count_as_measurement(self):
        window = {'start_unix_ms': 0, 'end_unix_ms': 600000}
        samples = [{'timestamp_ms': t} for t in range(0, 600001, 1000)]
        self.assertTrue(sampling_continuity(samples, window)['passed'])
        for invalid in (samples[:10]+samples[30:], samples[10:], samples[:-10],
                        samples[:10]+[samples[9]]+samples[10:], [],
                        [{'timestamp_ms': float('nan')}], [{'timestamp_ms': '1000'}]):
            self.assertFalse(sampling_continuity(invalid, window)['passed'])
        self.assertEqual(21000, sampling_continuity(samples[:10]+samples[30:], window)['maximum_gap_ms'])

    def test_interruption_allows_fixture_cleanup(self):
        from capacity_local_suite import run_child
        child = Mock()
        child.wait.side_effect = [KeyboardInterrupt(), 130]
        child.poll.return_value = None
        with patch('capacity_local_suite.subprocess.Popen', return_value=child) as spawn:
            with self.assertRaises(KeyboardInterrupt):
                run_child(['fixture'], '/tmp', None)
        self.assertTrue(spawn.call_args.kwargs['start_new_session'])
        child.send_signal.assert_called_once_with(signal.SIGINT)
        self.assertEqual(60, child.wait.call_args.kwargs['timeout'])
        child.kill.assert_not_called()

    def test_process_churn_retries_whole_sample_with_a_fixed_bound(self):
        from capacity_macos import MacResources, Timebase
        reader = MacResources.__new__(MacResources)
        reader.roots = {}
        reader.timebase = Timebase(125, 3)
        usage = SimpleNamespace(start=1, child_user=0, child_system=0,
                                user=100, system=20, resident=300)
        reader.children = Mock(return_value=set())
        reader.usage = Mock(side_effect=[OSError('reaped child'), usage, usage])
        result = reader.group(1)
        self.assertTrue(result['complete'])
        self.assertEqual(120*125/3/1e9, result['cpu_seconds'])
        self.assertEqual(120, result['cpu_ticks'])
        self.assertEqual((125, 3), (result['cpu_timebase_numer'], result['cpu_timebase_denom']))
        self.assertEqual(1, result['processes'])
        reader.usage = Mock(side_effect=OSError('continued churn'))
        self.assertFalse(reader.group(1)['complete'])
        self.assertEqual(3, reader.usage.call_count)

    def test_reference_storage_rejection_remains_reported_and_candidate_must_fix_it(self):
        reference, candidate = local_fixture(), local_fixture()
        reference['counts'] = {'mixed_mutations_failed': 3, 'mixed_storage_rejections': 2,
                               'mixed_expected_exhaustion': 1}
        reference['server_metrics']['passed'] = True
        reference['gates']['movement_correctness'] = False
        result = compare(reference, candidate, 'local-two-schedulers')
        self.assertTrue(result['paired_prerequisite_passed'])
        self.assertIn('baseline_storage_rejections: 2', result['preexisting_baseline_failures'])
        self.assertFalse(compare(reference, reference, 'local-two-schedulers')['paired_prerequisite_passed'])
        for key in ('input_timeouts', 'unexpected_ack', 'unexpected_disconnects',
                    'unacknowledged_at_end', 'decode_errors', 'mixed_unresolved_at_end'):
            invalid = copy.deepcopy(reference)
            invalid['counts'][key] = 1
            self.assertFalse(compare(invalid, candidate, 'local-two-schedulers')['paired_prerequisite_passed'])
        reference['counts']['mixed_mutations_failed'] += 1  # Unknown rejection.
        self.assertFalse(compare(reference, candidate, 'local-two-schedulers')['paired_prerequisite_passed'])

    def test_local_profile_is_explicit_and_does_not_relabel_old_evidence(self):
        run = local_fixture()
        self.assertTrue(compare(run, run, 'local-two-schedulers')['paired_prerequisite_passed'])
        self.assertFalse(compare(run, run)['paired_prerequisite_passed'])
        for mutate in (
            lambda r: r['workload'].pop('acceptance_profile'),
            lambda r: r['workload'].update(server_host='remote'),
            lambda r: r['workload'].update(population_span=256),
            lambda r: r['workload'].update(settlement=True),
            lambda r: r['workload'].update(animals=True),
            lambda r: r['server'].update(fixture_animals=256),
            lambda r: r['server'].update(schedulers=3),
            lambda r: r['measured_resources'].update(combined_rss_max_bytes=4*1024**3+1),
            lambda r: r['measured_server_latency'].update(available=False),
            lambda r: r['measured_server_latency']['action_request'].update(p99_ms=27),
            lambda r: r['measured_ack_rtt'].update(p95_ms=51),
        ):
            candidate = copy.deepcopy(run)
            mutate(candidate)
            self.assertFalse(compare(run, candidate, 'local-two-schedulers')['paired_prerequisite_passed'])

    def test_histogram_window_uses_deltas_and_rejects_resets(self):
        def sample(t, count, bins):
            return {'timestamp_ms': t, 'latency_histograms': {key: {'count': count, 'buckets': bins}
                for key in ('input_to_simulation', 'action_request')}}
        samples = [sample(0, 100, [[1000000, 100]]), sample(1000, 101, [[1000000, 100], [250, 1]]),
                   sample(2000, 201, [[1000000, 100], [250, 1], [25000, 100]])]
        window = {'start_unix_ms': 1000, 'end_unix_ms': 2000}
        value = latency_window(samples, window)
        self.assertTrue(value['available'])
        self.assertEqual({'count': 100, 'p95_ms': 25, 'p95_lower_ms': 24.75,
                          'p99_ms': 25, 'p99_lower_ms': 24.75}, value['action_request'])
        samples[2] = sample(2000, 200, [[25000, 200]])
        self.assertFalse(latency_window(samples, window)['available'])

    def test_rss_accounting_does_not_invent_pss_or_host_measurements(self):
        def sample(t):
            return {'timestamp_ms': t*1000, 'host_cpu_busy_percent': 30,
                    'fixture_processes': {key: {'complete': True, 'cpu_seconds': t, 'rss_bytes': 100,
                                               'pss_bytes': None} for key in ('game', 'postgres')}}
        result = resource_window([sample(0), sample(10)], {'start_unix_ms': 0, 'end_unix_ms': 10000}, 20)
        self.assertTrue(result['available'])
        self.assertEqual(200, result['combined_rss_max_bytes'])
        self.assertEqual(2, result['combined_cpu_cores'])
        self.assertEqual(30, result['host_cpu_busy_max_percent'])
        self.assertEqual(0, result['host_cpu_saturated_samples'])
        self.assertIsNone(result['host_cpu_system_max_percent'])
        self.assertIsNone(result['combined_pss_max_bytes'])
        self.assertIsNone(result['host_available_memory_min_bytes'])

    def test_host_saturation_is_reported_without_excusing_failed_player_gates(self):
        samples = [{'timestamp_ms': t*1000, 'host_cpu_busy_percent': busy,
                    'host_cpu_system_percent': busy-5,
                    'fixture_processes': {k: {'complete': True, 'cpu_seconds': t*.01,
                        'rss_bytes': 100, 'pss_bytes': None} for k in ('game', 'postgres')}}
                   for t, busy in enumerate((40, 99.8, 100))]
        report = resource_window(samples, {'start_unix_ms': 0, 'end_unix_ms': 2000}, 20)
        self.assertEqual(100, report['host_cpu_busy_max_percent'])
        self.assertEqual(95, report['host_cpu_system_max_percent'])
        self.assertEqual(2, report['host_cpu_saturated_samples'])
        self.assertEqual(.02, report['combined_cpu_cores'])
        run = local_fixture()
        run['measured_resources'].update(report)
        run['gates']['movement_correctness'] = False
        self.assertFalse(compare(run, run, 'local-two-schedulers')['paired_prerequisite_passed'])

    @unittest.skipUnless(sys.platform == 'darwin', 'native macOS process accounting')
    def test_macos_cpu_timebase_agrees_with_process_time(self):
        import time
        from capacity_macos import MacResources
        reader = MacResources()
        before = time.process_time()
        usage = reader.usage(os.getpid())
        after = time.process_time()
        native = (usage.user+usage.system)*reader.timebase.numer/reader.timebase.denom/1e9
        self.assertGreaterEqual(native, before-.001)
        self.assertLessEqual(native, after+.001)

    @unittest.skipUnless(sys.platform == 'darwin', 'native macOS process accounting')
    def test_macos_counts_reaped_child_cpu_and_excludes_unrelated_processes(self):
        from capacity_macos import MacResources
        reader = MacResources()
        before = reader.group(os.getpid())
        subprocess.run([sys.executable, '-c', 'import time; t=time.process_time();\nwhile time.process_time()-t<0.1: pass'], check=True)
        after = reader.group(os.getpid())
        self.assertTrue(before['complete'] and after['complete'])
        self.assertGreaterEqual(after['cpu_seconds'] - before['cpu_seconds'], .1)
        self.assertGreater(after['rss_bytes'], 0)
        self.assertFalse(reader.group(2147483647)['complete'])


if __name__ == '__main__':
    unittest.main()

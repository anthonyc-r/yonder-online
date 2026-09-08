import unittest
from capacity_check import merge_histograms, population_window


class CapacityTests(unittest.TestCase):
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


if __name__ == "__main__":
    unittest.main()

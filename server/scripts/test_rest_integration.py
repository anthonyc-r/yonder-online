"""Furniture rest through live regional callbacks and isolated PostgreSQL."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from isolated_pg import IsolatedPostgres


class RestIntegration(unittest.TestCase):
    def test_cross_region_occupancy_and_handoff(self):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-rest-handoff-") as directory:
            result = subprocess.run(
                ["escript", str(Path(__file__).with_name("rest_handoff_integration.escript")), directory],
                env=database.env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS rest cross-region", result.stdout)

    def test_timed_rest_and_lifecycle(self):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-rest-") as directory:
            result = subprocess.run(
                ["escript", str(Path(__file__).with_name("rest_integration.escript")), directory],
                env=database.env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS rest live timers", result.stdout)


if __name__ == "__main__":
    unittest.main()

"""Durable climate and conditional ice edits on disposable PostgreSQL."""
from pathlib import Path
import subprocess
import unittest

from isolated_pg import IsolatedPostgres


class ClimateStorage(unittest.TestCase):
    def test_surface_edits_and_retries(self):
        with IsolatedPostgres() as database:
            result = subprocess.run(
                ["escript", str(Path(__file__).with_name("climate_integration.escript"))],
                env=database.env, text=True, stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT, timeout=60)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS climate storage", result.stdout)
            self.assertIn("persisted conditional markers", result.stdout)


if __name__ == "__main__":
    unittest.main()

"""Finite water serving and parent-owned targets in isolated PostgreSQL."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from isolated_pg import IsolatedPostgres


class ServingIntegration(unittest.TestCase):
    def test_finite_serving_and_authority(self):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-serving-") as directory:
            result = subprocess.run(
                ["escript", str(Path(__file__).with_name("serving_integration.escript")), directory],
                env=database.env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS serving", result.stdout)


if __name__ == "__main__":
    unittest.main()

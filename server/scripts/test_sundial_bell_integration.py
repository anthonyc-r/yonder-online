"""Committed sundial readings and nearby bell cues in isolated PostgreSQL."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from isolated_pg import IsolatedPostgres


class SundialBellIntegration(unittest.TestCase):
    def test_authoritative_readings_and_bells(self):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-sundial-bell-") as directory:
            result = subprocess.run(
                ["escript", str(Path(__file__).with_name("sundial_bell_integration.escript")), directory],
                env=database.env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=90)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS sundial and bell", result.stdout)


if __name__ == "__main__":
    unittest.main()

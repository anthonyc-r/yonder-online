"""Atomic death and paced recovery in an isolated world."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from isolated_pg import IsolatedPostgres


class LiveDeaths(unittest.TestCase):
    def test_atomic_death(self):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-death-") as directory:
            result = subprocess.run(["escript", str(Path(__file__).with_name("death_integration.escript")), directory],
                                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=database.env, text=True, timeout=30)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS atomic online/offline death", result.stdout)


if __name__ == "__main__":
    unittest.main()

"""Forage and consumption economic invariants in an isolated world."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from isolated_pg import IsolatedPostgres


class LiveForageConsumption(unittest.TestCase):
    def test_atomic_progress(self):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-forage-consume-") as directory:
            result = subprocess.run(["escript", str(Path(__file__).with_name("forage_consume_integration.escript")), directory],
                                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=database.env, text=True, timeout=30)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS forage reservations", result.stdout)


if __name__ == "__main__":
    unittest.main()

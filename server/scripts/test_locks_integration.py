"""Locks against a disposable PostgreSQL cluster."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from isolated_pg import IsolatedPostgres

class LocksIntegration(unittest.TestCase):
    def test_locks(self):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-locks-") as directory:
            result = subprocess.run(["escript", str(Path(__file__).with_name("locks_integration.escript")), directory],
                                    env=database.env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=120)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS locks", result.stdout)

if __name__ == "__main__": unittest.main()

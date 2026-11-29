"""Traps against a disposable PostgreSQL cluster."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from isolated_pg import IsolatedPostgres

class TrapsIntegration(unittest.TestCase):
    def test_traps(self):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-traps-") as directory:
            result = subprocess.run(["escript", str(Path(__file__).with_name("traps_integration.escript")), directory],
                                    env=database.env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=120)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS traps", result.stdout)

if __name__ == "__main__": unittest.main()

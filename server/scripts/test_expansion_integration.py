"""Expansion transactions against isolated PostgreSQL."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from isolated_pg import IsolatedPostgres

class Expansion(unittest.TestCase):
    def test_expansion_transactions(self):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-expansion-") as directory:
            result = subprocess.run(["escript", str(Path(__file__).with_name("expansion_integration.escript")), directory], env=database.env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS expansion", result.stdout)
if __name__ == "__main__":
    unittest.main()

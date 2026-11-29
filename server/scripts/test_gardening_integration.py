"""Gardening transactions against isolated PostgreSQL."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from isolated_pg import IsolatedPostgres

class Gardening(unittest.TestCase):
    def test_gardening_transactions(self):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-gardening-") as directory:
            result = subprocess.run(["escript", str(Path(__file__).with_name("gardening_integration.escript")), directory], env=database.env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS gardening", result.stdout)
if __name__ == "__main__":
    unittest.main()

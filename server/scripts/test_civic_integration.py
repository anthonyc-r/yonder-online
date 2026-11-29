"""Kingdom transactions against a disposable PostgreSQL service."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from isolated_pg import IsolatedPostgres

class CivicIntegration(unittest.TestCase):
    def test_civic_transactions(self):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-civic-") as directory:
            result = subprocess.run(["escript", str(Path(__file__).with_name("civic_integration.escript")), directory], env=database.env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=120)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS civic restart and live panel", result.stdout)

    def test_compact_refuge(self):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-compact-refuge-") as directory:
            result = subprocess.run(["escript", str(Path(__file__).with_name("compact_refuge_integration.escript")), directory], env=database.env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=120)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS compact refuge", result.stdout)

    def test_refuge_and_reinforcements(self):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-refuge-") as directory:
            result = subprocess.run(["escript", str(Path(__file__).with_name("refuge_integration.escript")), directory], env=database.env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=120)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS quiet refuge repairs", result.stdout)

if __name__ == "__main__":
    unittest.main()

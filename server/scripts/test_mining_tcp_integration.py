"""Mining transactions against isolated PostgreSQL."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from isolated_pg import IsolatedPostgres

class Mining(unittest.TestCase):
    def test_mining_transactions(self):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-mining-") as directory:
            result = subprocess.run(["escript", str(Path(__file__).with_name("mining_tcp_integration.escript")), directory], env=database.env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS mining", result.stdout)
if __name__ == "__main__":
    unittest.main()

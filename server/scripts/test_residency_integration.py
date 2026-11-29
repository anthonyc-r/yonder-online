"""Cold startup, bounded travel, dense paged streaming and maintenance."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from isolated_pg import IsolatedPostgres
class Residency(unittest.TestCase):
    def test_residency_streams_and_maintenance(self):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-residency-") as directory:
            result = subprocess.run(["escript", str(Path(__file__).with_name("residency_integration.escript")), directory],
                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=database.env, text=True, timeout=90)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS bounded 8192-wide travel", result.stdout)
if __name__ == "__main__":
    unittest.main()

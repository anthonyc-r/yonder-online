"""Economic world callbacks and failed commits in an isolated VM/data directory."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from isolated_pg import IsolatedPostgres


class LiveEconomy(unittest.TestCase):
    def test_atomic_economy(self):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-economy-") as directory:
            result = subprocess.run(["escript", str(Path(__file__).with_name("economy_integration.escript")), directory],
                                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=database.env, text=True, timeout=40)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS live fill", result.stdout)


if __name__ == "__main__":
    unittest.main()

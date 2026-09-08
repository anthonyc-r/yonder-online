"""Real PostgreSQL completion barriers for non-transfer gameplay."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from isolated_pg import IsolatedPostgres


class AsyncEconomy(unittest.TestCase):
    def test_storage_delays_preserve_current_simulation(self):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-async-economy-") as directory:
            result = subprocess.run(
                ["escript", str(Path(__file__).with_name("async_economy_integration.escript")), directory],
                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=database.env, text=True, timeout=30)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS async terrain", result.stdout)


if __name__ == "__main__":
    unittest.main()

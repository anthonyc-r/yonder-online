"""Regional authority and replacement races against disposable PostgreSQL."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from isolated_pg import IsolatedPostgres


class Regions(unittest.TestCase):
    def test_fenced_region_writes(self):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-regions-") as directory:
            result = subprocess.run(
                ["escript", str(Path(__file__).with_name("region_integration.escript")), directory],
                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
                timeout=60, env=database.env)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS regional ownership", result.stdout)


if __name__ == "__main__":
    unittest.main()

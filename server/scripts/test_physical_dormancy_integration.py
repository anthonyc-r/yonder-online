"""Physical jobs sleep outside current chunk interest, on an isolated database."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from isolated_pg import IsolatedPostgres


class PhysicalDormancy(unittest.TestCase):
    def test_physical_jobs_sleep_and_resume(self):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-dormancy-") as directory:
            result = subprocess.run(
                ["escript", str(Path(__file__).with_name("physical_dormancy_integration.escript")), directory],
                env=database.env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60,
            )
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS physical dormancy", result.stdout)


if __name__ == "__main__":
    unittest.main()

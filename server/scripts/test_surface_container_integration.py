"""Displayed dry-container transfers and viewer lifecycle in isolated PostgreSQL."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from isolated_pg import IsolatedPostgres


class SurfaceContainerIntegration(unittest.TestCase):
    def test_exact_rows_and_viewer_lifecycle(self):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-surface-container-") as directory:
            result = subprocess.run(
                ["escript", str(Path(__file__).with_name("surface_container_integration.escript")), directory],
                env=database.env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=90)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS surface containers", result.stdout)


if __name__ == "__main__":
    unittest.main()

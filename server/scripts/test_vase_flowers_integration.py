"""Owned vase bouquets, surface rendering and lifecycle in isolated PostgreSQL."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from isolated_pg import IsolatedPostgres


class VaseFlowersIntegration(unittest.TestCase):
    def test_owned_bouquets_and_lifecycle(self):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-vase-flowers-") as directory:
            result = subprocess.run(
                ["escript", str(Path(__file__).with_name("vase_flowers_integration.escript")), directory],
                env=database.env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=80)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS vase flowers", result.stdout)


if __name__ == "__main__":
    unittest.main()

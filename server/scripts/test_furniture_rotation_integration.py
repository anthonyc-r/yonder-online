"""Furniture rotation through real timed actions and isolated PostgreSQL."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from isolated_pg import IsolatedPostgres


class FurnitureRotationIntegration(unittest.TestCase):
    def test_timers_occupancy_and_persistence(self):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-rotation-") as directory:
            result = subprocess.run(
                ["escript", str(Path(__file__).with_name("furniture_rotation_integration.escript")), directory],
                env=database.env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS furniture rotation live timers", result.stdout)


if __name__ == "__main__":
    unittest.main()

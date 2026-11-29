"""Finite reservoir draws through real world timers and isolated PostgreSQL."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from isolated_pg import IsolatedPostgres


class DrawWaterIntegration(unittest.TestCase):
    def test_finite_draw_authority_and_persistence(self):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-draw-water-") as directory:
            result = subprocess.run(
                ["escript", str(Path(__file__).with_name("draw_water_integration.escript")), directory],
                env=database.env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=70)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS draw water", result.stdout)


if __name__ == "__main__":
    unittest.main()

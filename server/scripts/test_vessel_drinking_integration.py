"""Finite carried/ground vessel consumption against isolated PostgreSQL."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from isolated_pg import IsolatedPostgres


class VesselDrinkingIntegration(unittest.TestCase):
    def test_finite_water_authority_and_persistence(self):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-vessel-drink-") as directory:
            result = subprocess.run(
                ["escript", str(Path(__file__).with_name("vessel_drinking_integration.escript")), directory],
                env=database.env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS vessel drinking", result.stdout)


if __name__ == "__main__":
    unittest.main()

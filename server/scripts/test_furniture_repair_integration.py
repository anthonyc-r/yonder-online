"""Ground furniture repair through the live world and isolated PostgreSQL."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from isolated_pg import IsolatedPostgres


class FurnitureRepairIntegration(unittest.TestCase):
    def test_repair_timers_occupants_and_owned_children(self):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-repair-") as directory:
            result = subprocess.run(
                ["escript", str(Path(__file__).with_name("furniture_repair_integration.escript")), directory],
                env=database.env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=90)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS furniture repair", result.stdout)


if __name__ == "__main__":
    unittest.main()

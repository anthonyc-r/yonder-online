"""Exercise live regional combat against disposable PostgreSQL."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from isolated_pg import IsolatedPostgres

class CombatIntegration(unittest.TestCase):
    def test_live_combat(self):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-combat-") as directory:
            result = subprocess.run(["escript", str(Path(__file__).with_name("combat_integration.escript")), directory],
                                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=database.env, text=True, timeout=40)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS combat durable attack", result.stdout)

    def test_pvp(self):
        for layout in ("local", "border", "slope", "slope_border"):
            with self.subTest(layout=layout), IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-pvp-") as directory:
                result = subprocess.run(["escript", str(Path(__file__).with_name("pvp_integration.escript")), directory, layout],
                                        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=database.env, text=True, timeout=40)
                self.assertEqual(result.returncode, 0, result.stdout)
                self.assertIn(f"PASS PvP {layout}", result.stdout)

if __name__ == "__main__":
    unittest.main()

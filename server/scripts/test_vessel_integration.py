"""Vessels transactions against isolated PostgreSQL."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from isolated_pg import IsolatedPostgres

class Vessels(unittest.TestCase):
    def test_debug_boat_drop(self):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-debug-boat-") as directory:
            result = subprocess.run(["escript", str(Path(__file__).with_name("debug_vessel_integration.escript")), directory], env=database.env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS debug boat", result.stdout)

    def test_vessel_transactions(self):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-vessel-") as directory:
            result = subprocess.run(["escript", str(Path(__file__).with_name("vessel_integration.escript")), directory], env=database.env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS vessels", result.stdout)
    def test_populated_galleon_tcp_crossing(self):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-vessel-tcp-") as directory:
            result = subprocess.run(["escript", str(Path(__file__).with_name("vessel_tcp_integration.escript")), directory], env=database.env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=90)
            Path("/tmp/yonder-vessel-tcp.log").write_text(result.stdout)
            self.assertEqual(result.returncode, 0, result.stdout[-20000:])
            self.assertIn("PASS populated galleon", result.stdout)
    def test_two_player_caravel_visibility(self):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-caravel-visibility-") as directory:
            result = subprocess.run(["escript", str(Path(__file__).with_name("vessel_tcp_integration.escript")), directory, "caravel"], env=database.env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=90)
            self.assertEqual(result.returncode, 0, result.stdout[-20000:])
            self.assertIn("PASS populated caravel", result.stdout)
if __name__ == "__main__":
    unittest.main()

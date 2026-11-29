"""Automatic rope placement, traversal and durable recovery against PostgreSQL."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from isolated_pg import IsolatedPostgres


class RappelIntegration(unittest.TestCase):
    def test_rappel(self):
        with IsolatedPostgres() as db, tempfile.TemporaryDirectory(prefix="yonder-rappel-") as directory:
            result = subprocess.run(
                ["escript", str(Path(__file__).with_name("rappel_integration.escript")), directory],
                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=db.env, text=True, timeout=30,
            )
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS 32 degree slope deployment at player position, both climb directions and durable recovery", result.stdout)
            self.assertIn("PASS 43 degree full-length rope recovery immediately downhill and halfway along the line", result.stdout)
            self.assertIn("PASS establishment while climbing on a 76 degree cliff, stationary stamina and grip-loss cancellation", result.stdout)
            self.assertIn("PASS rappel integration", result.stdout)


if __name__ == "__main__":
    unittest.main()

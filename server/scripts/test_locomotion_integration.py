"""Terrain locomotion, durability and handoff against disposable PostgreSQL."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from isolated_pg import IsolatedPostgres

class LocomotionIntegration(unittest.TestCase):
    def test_locomotion(self):
        with IsolatedPostgres() as db, tempfile.TemporaryDirectory(prefix="yonder-locomotion-") as directory:
            result = subprocess.run(["escript", str(Path(__file__).with_name("locomotion_integration.escript")), directory],
                                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=db.env, text=True, timeout=60)
            Path("/tmp/yonder-locomotion-integration.log").write_text(result.stdout)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS locomotion integration", result.stdout)

if __name__ == "__main__":
    unittest.main()

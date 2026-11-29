"""Diving, gathering, stamina and persistence against disposable PostgreSQL."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from isolated_pg import IsolatedPostgres


class DivingIntegration(unittest.TestCase):
    def test_diving(self):
        with IsolatedPostgres() as db, tempfile.TemporaryDirectory(prefix="yonder-diving-") as directory:
            result = subprocess.run(["escript", str(Path(__file__).with_name("diving_integration.escript")), directory],
                                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=db.env, text=True, timeout=60)
            Path("/tmp/yonder-diving-integration.log").write_text(result.stdout)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS diving integration", result.stdout)


if __name__ == "__main__":
    unittest.main()

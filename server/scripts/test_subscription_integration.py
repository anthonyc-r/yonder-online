"""Terrain and object replication follows chunk residency, including seams."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from isolated_pg import IsolatedPostgres


class Subscriptions(unittest.TestCase):
    def test_distant_subscribers(self):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-subscriptions-") as directory:
            result = subprocess.run(
                ["escript", str(Path(__file__).with_name("subscription_integration.escript")), directory],
                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=database.env, text=True, timeout=30)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS chunk subscribers beyond interaction range", result.stdout)


if __name__ == "__main__":
    unittest.main()

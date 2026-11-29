"""Existing and first-time player joins with exhausted local ID caches."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from isolated_pg import IsolatedPostgres


class JoinIdentities(unittest.TestCase):
    def test_existing_and_new_player_identity_pools(self):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-join-ids-") as directory:
            result = subprocess.run(
                ["escript", str(Path(__file__).with_name("join_identity_integration.escript")), directory],
                env=database.env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=45)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS allocation-free", result.stdout)


if __name__ == "__main__":
    unittest.main()

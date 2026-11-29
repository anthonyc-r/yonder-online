"""Committed social dice announcements and persistence in isolated PostgreSQL."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from isolated_pg import IsolatedPostgres


class SocialDiceIntegration(unittest.TestCase):
    def test_committed_social_rolls(self):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-social-dice-") as directory:
            result = subprocess.run(
                ["escript", str(Path(__file__).with_name("social_dice_integration.escript")), directory],
                env=database.env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS social dice", result.stdout)


if __name__ == "__main__":
    unittest.main()

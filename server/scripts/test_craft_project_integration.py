"""Incremental crafting against a disposable PostgreSQL world."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from isolated_pg import IsolatedPostgres


class CraftProjectIntegration(unittest.TestCase):
    def test_timers_competing_contributions_and_restart(self):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-craft-project-") as directory:
            result = subprocess.run(
                ["escript", str(Path(__file__).with_name("craft_project_integration.escript")), directory],
                env=database.env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=100)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS craft project", result.stdout)


if __name__ == "__main__":
    unittest.main()

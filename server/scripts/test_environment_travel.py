"""Weather storage failures must not stop unrelated menus or movement."""
from pathlib import Path
import subprocess
import tempfile
import unittest

from isolated_pg import IsolatedPostgres


class EnvironmentTravel(unittest.TestCase):
    def test_failed_page_yields_and_recovers(self):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-weather-travel-") as directory:
            result = subprocess.run(
                ["escript", str(Path(__file__).with_name("environment_travel_integration.escript")), directory],
                env=database.env, text=True, stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT, timeout=45)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS environment travel", result.stdout)


if __name__ == "__main__":
    unittest.main()

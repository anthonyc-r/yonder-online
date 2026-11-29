"""Progressive table meals and portable lights in an isolated PostgreSQL world."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from isolated_pg import IsolatedPostgres


class SurfaceMealsIntegration(unittest.TestCase):
    def test_progressive_meals_and_extinguishing(self):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-table-meals-") as directory:
            result = subprocess.run(
                ["escript", str(Path(__file__).with_name("surface_meals_integration.escript")), directory],
                env=database.env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=90)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS table meals progressive bites", result.stdout)


if __name__ == "__main__":
    unittest.main()

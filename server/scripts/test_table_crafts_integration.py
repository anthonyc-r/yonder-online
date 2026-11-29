"""Craft and use the new table settings against a live PostgreSQL world."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from isolated_pg import IsolatedPostgres


class TableCrafts(unittest.TestCase):
    def test_craft_place_use_take_and_restart(self):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-table-crafts-") as directory:
            result = subprocess.run(
                ["escript", str(Path(__file__).with_name("table_crafts_integration.escript")), directory],
                env=database.env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=90)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS table crafts", result.stdout)


if __name__ == "__main__":
    unittest.main()

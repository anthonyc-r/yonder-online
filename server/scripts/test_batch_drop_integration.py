"""Atomic batch drops and inventory decay against disposable PostgreSQL."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from isolated_pg import IsolatedPostgres


class BatchDrop(unittest.TestCase):
    def test_batch_drop(self):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-batch-drop-") as directory:
            result = subprocess.run(
                ["escript", str(Path(__file__).with_name("batch_drop_integration.escript")), directory],
                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=database.env, text=True, timeout=40)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS atomic batch drop", result.stdout)


if __name__ == "__main__":
    unittest.main()

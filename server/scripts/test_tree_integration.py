"""Woodcutting transitions against an isolated live world."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from isolated_pg import IsolatedPostgres


class LiveTrees(unittest.TestCase):
    def test_overdue_natural_tree_chop_settles_maturity_atomically(self):
        self.run_fixture("aged")

    def test_atomic_woodcutting(self):
        self.run_fixture()

    def run_fixture(self, *arguments):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-trees-") as directory:
            result = subprocess.run(["escript", str(Path(__file__).with_name("tree_integration.escript")), directory, *arguments],
                                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=database.env, text=True, timeout=30)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS tree damage", result.stdout)


if __name__ == "__main__":
    unittest.main()

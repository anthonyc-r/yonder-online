"""Woodcutting transitions against an isolated live world."""
from pathlib import Path
import subprocess
import tempfile
import unittest


class LiveTrees(unittest.TestCase):
    def test_atomic_woodcutting(self):
        with tempfile.TemporaryDirectory(prefix="yonder-trees-") as directory:
            result = subprocess.run(["escript", str(Path(__file__).with_name("tree_integration.escript")), directory],
                                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=30)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS tree damage", result.stdout)


if __name__ == "__main__":
    unittest.main()

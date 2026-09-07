"""Forage and consumption economic invariants in an isolated world."""
from pathlib import Path
import subprocess
import tempfile
import unittest


class LiveForageConsumption(unittest.TestCase):
    def test_atomic_progress(self):
        with tempfile.TemporaryDirectory(prefix="yonder-forage-consume-") as directory:
            result = subprocess.run(["escript", str(Path(__file__).with_name("forage_consume_integration.escript")), directory],
                                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=30)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS forage reservations", result.stdout)


if __name__ == "__main__":
    unittest.main()

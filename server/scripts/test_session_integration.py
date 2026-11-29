"""Real TCP session admission and responsiveness against a paused world."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from isolated_pg import IsolatedPostgres


class Sessions(unittest.TestCase):
    def test_asynchronous_world_requests(self):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-session-") as directory:
            result = subprocess.run(
                ["escript", str(Path(__file__).with_name("session_integration.escript")), directory],
                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=45, env=database.env)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS asynchronous session FIFO", result.stdout)


if __name__ == "__main__":
    unittest.main()

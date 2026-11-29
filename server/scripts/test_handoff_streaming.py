"""Keep the client's loaded forest across real TCP region handoffs."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from isolated_pg import IsolatedPostgres


class HandoffStreaming(unittest.TestCase):
    def test_retained_forest(self):
        with IsolatedPostgres() as db, tempfile.TemporaryDirectory(prefix="yonder-handoff-") as directory:
            result = subprocess.run(
                ["escript", str(Path(__file__).with_name("handoff_streaming.escript")), directory],
                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=db.env, text=True, timeout=30)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS handoff streaming", result.stdout)


if __name__ == "__main__":
    unittest.main()

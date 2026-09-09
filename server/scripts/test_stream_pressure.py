"""A dense visible window must stream even when its object set exceeds read headroom."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from isolated_pg import IsolatedPostgres


class StreamPressure(unittest.TestCase):
    def test_dense_window_finishes(self):
        with IsolatedPostgres() as db, tempfile.TemporaryDirectory(prefix="yonder-stream-pressure-") as directory:
            result = subprocess.run(
                ["escript", str(Path(__file__).with_name("stream_pressure.escript")), directory],
                env=db.env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=90)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS stream pressure", result.stdout)


if __name__ == "__main__":
    unittest.main()

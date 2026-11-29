"""Delayed PostgreSQL completion must not stall the live simulation owner."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from isolated_pg import IsolatedPostgres


class AsyncTransfers(unittest.TestCase):
    def test_pending_transfers_and_disconnect(self):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-async-transfer-") as directory:
            result = subprocess.run(
                ["escript", str(Path(__file__).with_name("async_transfer_integration.escript")), directory],
                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=database.env, text=True, timeout=30)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS asynchronous transfers", result.stdout)


if __name__ == "__main__":
    unittest.main()

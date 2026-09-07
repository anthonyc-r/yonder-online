"""Real world callbacks in an isolated VM/data directory, without a TCP listener."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from isolated_pg import IsolatedPostgres


class LiveTransfers(unittest.TestCase):
    def test_live_transfers_and_rollback(self):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-transfer-") as directory:
            result = subprocess.run(["escript", str(Path(__file__).with_name("transfer_integration.escript")), directory],
                                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=database.env, text=True, timeout=30)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS live drop", result.stdout)


if __name__ == "__main__":
    unittest.main()

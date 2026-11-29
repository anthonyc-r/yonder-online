"""Durable command identities across real TCP reconnects."""
from pathlib import Path
import subprocess
import os
import tempfile
import unittest
from isolated_pg import IsolatedPostgres


class Commands(unittest.TestCase):
    def test_tcp_replay_and_interruption(self):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-commands-") as directory:
            root = Path(__file__).resolve().parents[2]
            executable = str(Path(directory) / "client-recovery")
            subprocess.run(["c++", "-std=c++17", "-pthread", "-I" + str(root / "client/src"),
                str(root / "client/tests/ServerRecoveryTest.cpp"), str(root / "client/src/NetClient.cpp"),
                str(root / "client/src/Protocol.cpp"), "-o", executable], check=True)
            environment = dict(database.env, YONDER_CLIENT_RECOVERY_BIN=os.environ.get("YONDER_GRAPHICAL_RECOVERY_BIN", executable))
            fixture_directory = Path(directory) / "fixture"
            fixture_directory.mkdir()
            result = subprocess.run(
                ["escript", str(Path(__file__).with_name("command_integration.escript")), str(fixture_directory)],
                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=environment, text=True, timeout=30)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS durable TCP command", result.stdout)
            self.assertIn("PASS real C++ client PostgreSQL recovery", result.stdout)


if __name__ == "__main__":
    unittest.main()

"""Ecological state, storage deadlines and foreground priority on disposable PostgreSQL."""
from pathlib import Path
import subprocess
import tempfile
import time
import unittest
from isolated_pg import IsolatedPostgres


class EcologyStorage(unittest.TestCase):
    def test_live_fields_and_paths(self):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-fields-") as directory:
            result = subprocess.run(["escript", str(Path(__file__).with_name("field_path_streaming.escript")), directory],
                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=database.env, text=True, timeout=60)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS live generated fields and paths", result.stdout)

    def test_abrupt_restart_preserves_committed_work(self):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-ecology-crash-") as directory:
            script = str(Path(__file__).with_name("ecology_crash.escript"))
            with tempfile.TemporaryFile(mode="w+") as log:
                process = subprocess.Popen(["escript", script, "prepare", directory],
                    stdout=log, stderr=subprocess.STDOUT, env=database.env, text=True)
                try:
                    deadline = time.monotonic() + 30
                    while not (Path(directory)/"ready").exists() and process.poll() is None and time.monotonic() < deadline:
                        time.sleep(.02)
                    log.seek(0)
                    self.assertTrue((Path(directory)/"ready").exists(), log.read())
                    process.kill()
                    process.wait(timeout=10)
                    result = subprocess.run(["escript", script, "recover", directory],
                        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=database.env, text=True, timeout=30)
                    self.assertEqual(result.returncode, 0, result.stdout)
                    self.assertIn("PASS ecology abrupt restart", result.stdout)
                finally:
                    if process.poll() is None:
                        process.kill()
                        process.wait(timeout=10)

    def test_quarry_timed_command(self):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-quarry-") as directory:
            result = subprocess.run(
                ["escript", str(Path(__file__).with_name("quarry_streaming.escript")), directory],
                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=database.env, text=True, timeout=60)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS quarry TCP", result.stdout)

    def test_storage_and_admission(self):
        with IsolatedPostgres() as database:
            result = subprocess.run(
                ["escript", str(Path(__file__).with_name("ecology_integration.escript"))],
                stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                env=database.env, text=True, timeout=60,
            )
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS ecology storage", result.stdout)

    def test_live_tree_delivery(self):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-ecology-stream-") as directory:
            result = subprocess.run(
                ["escript", str(Path(__file__).with_name("ecology_streaming.escript")), directory],
                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=database.env, text=True, timeout=60)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS ecology streaming", result.stdout)


if __name__ == "__main__":
    unittest.main()

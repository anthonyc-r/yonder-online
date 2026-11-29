"""Independent regional simulation and TCP handoff against isolated PostgreSQL."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from isolated_pg import IsolatedPostgres


class RegionalSimulation(unittest.TestCase):
    def test_regional_simulation(self):
        with IsolatedPostgres() as db, tempfile.TemporaryDirectory(prefix="yonder-regional-sim-") as directory:
            try:
                result = subprocess.run(["escript", str(Path(__file__).with_name("regional_simulation.escript")), directory],
                                        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=db.env, text=True, timeout=60)
            except subprocess.TimeoutExpired as exc:
                output = exc.stdout or b""
                Path("/tmp/yonder-regional-timeout.log").write_bytes(output.encode() if isinstance(output, str) else output)
                raise
            Path("/tmp/yonder-regional-last.log").write_text(result.stdout)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS regional simulation", result.stdout)

if __name__ == "__main__":
    unittest.main()

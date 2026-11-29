"""Overview query correctness and index regression against isolated PostgreSQL."""
from pathlib import Path
import subprocess
import unittest

from isolated_pg import IsolatedPostgres


class OverviewQueries(unittest.TestCase):
    def test_chunk_local_reads(self):
        with IsolatedPostgres() as database:
            result = subprocess.run(
                ["escript", str(Path(__file__).with_name("overview_integration.escript"))],
                env=database.env, text=True, capture_output=True, timeout=30,
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("PASS overview uses chunk index", result.stdout)


if __name__ == "__main__":
    unittest.main()

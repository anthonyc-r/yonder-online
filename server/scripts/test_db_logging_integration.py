"""A real PostgreSQL deadline produces a bounded shell report and pool recovery."""
from pathlib import Path
import subprocess
import unittest
from isolated_pg import IsolatedPostgres


class DatabaseLogging(unittest.TestCase):
    def test_connection_deadline_report(self):
        with IsolatedPostgres() as database:
            result = subprocess.run(
                ["escript", str(Path(__file__).with_name("db_logging_integration.escript"))],
                env=database.env, text=True, stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT, timeout=30)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS compact database failure reporting", result.stdout)
            self.assertIn("PostgreSQL connection failed", result.stdout)
            self.assertIn("sock_closed", result.stdout)
            self.assertNotIn("oid_db", result.stdout)
            self.assertNotIn("epgsql_codec", result.stdout)
            self.assertLess(len(result.stdout), 8000, result.stdout)


if __name__ == "__main__":
    unittest.main()

"""Concurrent repair transactions against disposable PostgreSQL."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from isolated_pg import IsolatedPostgres


class IdentityIntegration(unittest.TestCase):
    def test_concurrent_hull_repairs(self):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix='yonder-identity-pg-') as folder:
            result = subprocess.run(['escript', str(Path(__file__).with_name('identity_integration.escript')), folder],
                env=database.env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=120)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn('PASS item identity', result.stdout)

if __name__ == '__main__': unittest.main()

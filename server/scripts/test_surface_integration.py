"""Furniture ownership and finite lights through live world callbacks and SQL."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from isolated_pg import IsolatedPostgres


class SurfaceIntegration(unittest.TestCase):
    def test_live_surface_objects(self):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix='yonder-surface-') as folder:
            result = subprocess.run(['escript', str(Path(__file__).with_name('surface_integration.escript')), folder],
                env=database.env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=90)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn('PASS surface live timers', result.stdout)


if __name__ == '__main__':
    unittest.main()

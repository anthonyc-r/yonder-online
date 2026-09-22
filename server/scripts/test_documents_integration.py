"""Documents and exchanges against disposable PostgreSQL, never player data."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from isolated_pg import IsolatedPostgres
class DocumentsIntegration(unittest.TestCase):
    def test_documents_and_trade(self):
        for layout in ('local', 'border', 'border-recovery'):
            with self.subTest(layout=layout), IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix='yonder-writing-') as directory:
                result = subprocess.run(['escript', str(Path(__file__).with_name('documents_integration.escript')), directory, layout], env=database.env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=90)
                self.assertEqual(result.returncode, 0, result.stdout)
                self.assertIn('PASS documents and trade', result.stdout)
if __name__ == '__main__': unittest.main()

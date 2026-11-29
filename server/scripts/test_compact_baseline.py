"""Cold compact worlds activate one durable chunk and retain all edits."""
from pathlib import Path
import subprocess
import unittest
from isolated_pg import IsolatedPostgres


class CompactBaseline(unittest.TestCase):
    def test_activation_and_mutations(self):
        with IsolatedPostgres() as db:
            result = subprocess.run(
                ["escript", str(Path(__file__).with_name("compact_baseline_integration.escript"))],
                env=db.env, text=True, stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT, timeout=45)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS compact baseline", result.stdout)


if __name__ == "__main__":
    unittest.main()

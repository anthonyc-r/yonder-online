"""Wall and burial transactions against an isolated live world."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from isolated_pg import IsolatedPostgres


class LiveObjects(unittest.TestCase):
    def test_atomic_objects(self):
        with IsolatedPostgres() as database, tempfile.TemporaryDirectory(prefix="yonder-objects-") as directory:
            result = subprocess.run(["escript", str(Path(__file__).with_name("object_integration.escript")), directory],
                                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=database.env, text=True, timeout=30)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS wall placement", result.stdout)


if __name__ == "__main__":
    unittest.main()

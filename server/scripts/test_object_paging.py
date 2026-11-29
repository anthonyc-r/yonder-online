"""Chunk paging keeps its semantics when roots and footprints are read separately."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from isolated_pg import IsolatedPostgres


class ObjectPaging(unittest.TestCase):
    def test_chunk_pages(self):
        with IsolatedPostgres() as db, tempfile.TemporaryDirectory(prefix="yonder-paging-") as directory:
            result = subprocess.run(
                ["escript", str(Path(__file__).with_name("object_paging.escript")), directory],
                env=db.env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=30)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS object paging", result.stdout)


if __name__ == "__main__":
    unittest.main()

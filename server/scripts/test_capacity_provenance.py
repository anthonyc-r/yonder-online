import hashlib
from pathlib import Path
import tempfile
import unittest
import zipfile

from capacity_provenance import source_snapshot


class SourceProvenanceTests(unittest.TestCase):
    def test_new_modules_are_preserved_but_runtime_data_is_excluded(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source = root / "server/src/new_module.erl"
            source.parent.mkdir(parents=True)
            source.write_text("source before edit")
            for name in ("server/data/world.sql", "server/scripts/__pycache__/stale.pyc", "server/_build/old.beam"):
                p = root / name
                p.parent.mkdir(parents=True, exist_ok=True)
                p.write_text("excluded")
            archive = root / "source.zip"
            result = source_snapshot(root, archive)
            source.write_text("later edit")
            with zipfile.ZipFile(archive) as z:
                self.assertEqual(["server/src/new_module.erl"], z.namelist())
                self.assertEqual(b"source before edit", z.read(z.namelist()[0]))
                self.assertEqual(result["source_sha256"][z.namelist()[0]], hashlib.sha256(z.read(z.namelist()[0])).hexdigest())
            with self.assertRaises(FileExistsError):
                source_snapshot(root, archive)


if __name__ == "__main__":
    unittest.main()

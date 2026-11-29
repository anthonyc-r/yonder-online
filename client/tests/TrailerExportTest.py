import importlib.util
import json
from pathlib import Path
import tempfile
import unittest

spec = importlib.util.spec_from_file_location("render_trailer", Path(__file__).parents[1] / "scripts/render_trailer.py")
trailer = importlib.util.module_from_spec(spec)
spec.loader.exec_module(trailer)


class CaptureIntegrityTest(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.directory = Path(self.temporary.name)
        self.metadata = dict(shot="sailing", fps=30, frames=3, width=1920, height=1080, validation_errors=0)
        self.write_metadata()
        for n in range(3):
            (self.directory / f"frame-{n:06d}.bmp").touch()

    def write_metadata(self):
        (self.directory / "capture.json").write_text(json.dumps(self.metadata))

    def test_complete_sequence(self):
        self.assertEqual(trailer.capture_metadata(self.directory), self.metadata)

    def test_missing_middle_frame(self):
        (self.directory / "frame-000001.bmp").unlink()
        with self.assertRaisesRegex(RuntimeError, "incomplete"):
            trailer.capture_metadata(self.directory)

    def test_extra_frame(self):
        (self.directory / "frame-000003.bmp").touch()
        with self.assertRaisesRegex(RuntimeError, "incomplete"):
            trailer.capture_metadata(self.directory)

    def test_validation_error_blocks_encoding(self):
        self.metadata["validation_errors"] = 1
        self.write_metadata()
        with self.assertRaisesRegex(RuntimeError, "invalid capture"):
            trailer.capture_metadata(self.directory)

    def test_preserve_existing_video(self):
        destination = self.directory / "sailing.mp4"
        destination.write_bytes(b"existing edit")
        with self.assertRaisesRegex(RuntimeError, "overwrite"):
            trailer.encode("unused", self.directory, destination, "h264")
        self.assertEqual(destination.read_bytes(), b"existing edit")


if __name__ == "__main__":
    unittest.main()

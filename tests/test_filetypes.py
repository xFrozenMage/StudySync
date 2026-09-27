import unittest
from pathlib import Path

from iliascore import filetypes


class FiletypesTest(unittest.TestCase):
    def test_supported_extensions(self):
        self.assertTrue(filetypes.is_supported_file("skript.pdf"))
        self.assertTrue(filetypes.is_supported_file("exercise.zip"))
        self.assertTrue(filetypes.is_supported_file("archive.tar.gz"))
        self.assertTrue(filetypes.is_supported_file("notebook.ipynb"))
        self.assertTrue(filetypes.is_supported_file("main.cpp"))
        self.assertTrue(filetypes.is_supported_file("solution.py"))
        self.assertTrue(filetypes.is_supported_file("slides.pptx"))
        self.assertTrue(filetypes.is_supported_file("data.csv"))

    def test_unsupported_extensions(self):
        self.assertFalse(filetypes.is_supported_file("video.mp4"))
        self.assertFalse(filetypes.is_supported_file("audio.mp3"))
        self.assertFalse(filetypes.is_supported_file("program.exe"))
        self.assertFalse(filetypes.is_supported_file(""))

    def test_get_supported_extension(self):
        self.assertEqual(filetypes.get_supported_extension("path/to/archive.tar.gz"), ".tar.gz")
        self.assertEqual(filetypes.get_supported_extension("code.py"), ".py")
        self.assertEqual(filetypes.get_supported_extension("unknown.xyz"), "")

    def test_detect_magic_bytes(self):
        self.assertEqual(filetypes.detect_magic_bytes(b"%PDF-1.4..."), ".pdf")
        self.assertEqual(filetypes.detect_magic_bytes(b"PK\x03\x04\x14\x00"), ".zip")
        self.assertEqual(filetypes.detect_magic_bytes(b"\x1f\x8b\x08"), ".gz")
        self.assertIsNone(filetypes.detect_magic_bytes(b"hello world"))


if __name__ == "__main__":
    unittest.main()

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


class MedienErkennungTest(unittest.TestCase):
    """Regression: Mediendateien müssen VOR dem Download erkannt werden.

    Vorher lief der Skip erst nach dem vollständigen GET, wodurch Videos bei
    jedem Sync erneut komplett übertragen und dann verworfen wurden.
    """

    def test_video_endungen(self):
        for name in ("VL01.mp4", "VL01.MOV", "aufzeichnung.mkv", "clip.webm",
                     "vortrag.m4v", "stream.wmv", "handy.mts"):
            self.assertTrue(filetypes.is_media_file(name), name)

    def test_audio_endungen(self):
        for name in ("A1.mp3", "A1.m4a", "ton.wav", "aufnahme.flac", "lied.opus"):
            self.assertTrue(filetypes.is_media_file(name), name)

    def test_mime_type_allein_reicht(self):
        self.assertTrue(filetypes.is_media_file("datei_ohne_endung", "video/mp4"))
        self.assertTrue(filetypes.is_media_file("x", "audio/mpeg; charset=binary"))
        self.assertTrue(filetypes.is_media_file("x", "VIDEO/MP4"))

    def test_pdfs_und_archiv_sind_keine_medien(self):
        for name in ("B01.pdf", "code.zip", "folien.pptx", "notebook.ipynb", "bild.png"):
            self.assertFalse(filetypes.is_media_file(name), name)

    def test_pdfs_mit_fremdem_content_type_bleiben_medienfrei(self):
        self.assertFalse(filetypes.is_media_file("folien.pdf", "application/pdf"))
        self.assertFalse(filetypes.is_media_file("daten.zip", "application/zip"))

    def test_leerer_content_type(self):
        self.assertFalse(filetypes.is_media_file("folien.pdf", ""))
        self.assertFalse(filetypes.is_media_file("", ""))

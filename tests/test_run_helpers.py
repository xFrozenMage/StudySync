import unittest

import run


class RunHelpersTest(unittest.TestCase):
    def test_sanitize(self):
        self.assertEqual(run.sanitize("a/b:c*?"), "a_b_c__")
        self.assertEqual(run.sanitize("   "), "kurs")

    def test_classify_link_file(self):
        kind, ref = run.classify_link("https://ilias.uni-freiburg.de/goto.php?cmd=download&ref_id=42")
        self.assertEqual(kind, "file")
        self.assertEqual(ref, 42)

    def test_classify_link_folder(self):
        kind, ref = run.classify_link("https://ilias.uni-freiburg.de/goto.php/fold/99")
        self.assertEqual(kind, "folder")
        self.assertEqual(ref, 99)

    def test_classify_link_course(self):
        kind, ref = run.classify_link("https://ilias.uni-freiburg.de/goto.php/crs/4165011")
        self.assertEqual(kind, "course")
        self.assertEqual(ref, 4165011)

    def test_resolve_folder_url(self):
        self.assertTrue(run.resolve_folder_url("http://extern.de/x").startswith("http"))
        self.assertIn("ilias.uni-freiburg.de", run.resolve_folder_url("ilias.php?ref_id=5&cmd=view"))

    def test_is_valid_pdf(self):
        import tempfile
        from pathlib import Path
        with tempfile.TemporaryDirectory() as d:
            ok = Path(d, "ok.pdf")
            ok.write_bytes(b"%PDF-1.4 falsch")
            kaputt = Path(d, "kaputt.pdf")
            kaputt.write_bytes(b"nur ein text")
            leer = Path(d, "leer.pdf")
            leer.touch()
            self.assertTrue(run._is_valid_pdf(ok))
            self.assertFalse(run._is_valid_pdf(kaputt))
            self.assertFalse(run._is_valid_pdf(leer))
            self.assertFalse(run._is_valid_pdf(Path(d, "fehlt.pdf")))

    def test_finish_download_ueberschreibt_nicht_eigene_datei(self):
        import contextlib
        import io
        import tempfile
        from pathlib import Path

        with tempfile.TemporaryDirectory() as d:
            dest = Path(d, "test.txt")
            dest.write_bytes(b"eigene daten")
            tmp = Path(d, "test.txt.part")
            tmp.write_bytes(b"%PDF-ilias")
            with contextlib.redirect_stdout(io.StringIO()) as out:
                run._finish_download(tmp, dest, "[ok] test.txt", False)
            # Eigene Datei bleibt unangetastet, ILIAS-Version liegt als "(1)" daneben
            self.assertEqual(dest.read_bytes(), b"eigene daten")
            parallel = Path(d, "test (1).txt")
            self.assertEqual(parallel.read_bytes(), b"%PDF-ilias")
            self.assertFalse(tmp.exists())
            self.assertIn("belegt den Namen", out.getvalue())

    def test_finish_download_ersetzt_sync_eigentum(self):
        import contextlib
        import io
        import tempfile
        from pathlib import Path

        from iliascore import versions

        with tempfile.TemporaryDirectory() as d:
            dest = Path(d, "test.txt")
            dest.write_bytes(b"alte sync datei")
            versions.holen().setze(versions.hash_schluessel(dest), "alther")
            tmp = Path(d, "test.txt.part")
            tmp.write_bytes(b"%PDF-neu")
            with contextlib.redirect_stdout(io.StringIO()) as out:
                run._finish_download(tmp, dest, "[ok] test.txt", False)
            # Vom Sync geladene Datei wird normal ersetzt (auch ohne pruefe_version)
            self.assertEqual(dest.read_bytes(), b"%PDF-neu")
            self.assertNotIn("eigene Datei", out.getvalue())


if __name__ == "__main__":
    unittest.main()
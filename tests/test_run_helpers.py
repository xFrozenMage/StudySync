import argparse
import contextlib
import io
import json
import tempfile
import unittest
from pathlib import Path

import iliascore.config as cfgmod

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


class DropZielTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.download = Path(self.tmp.name) / "downloads"
        self.cfg = {
            "download_dir": str(self.download),
            "fach": [
                {
                    "id": 42,
                    "name": "Mathe",
                    "regeln": {"folie": ["vorlesung"], "uebung": ["blatt"], "ausschluss": []},
                }
            ],
        }
        self.fach = self.cfg["fach"][0]

    def tearDown(self):
        self.tmp.cleanup()

    def test_auto_uebung_mit_woche(self):
        src = Path(self.tmp.name) / "Blatt 05.pdf"
        src.write_bytes(b"x")
        vorg = run._drop_ziel(self.fach, self.cfg, src)
        self.assertEqual(vorg["kategorie"], "uebung")
        self.assertEqual(vorg["woche"], 5)
        self.assertTrue(vorg["pfad"].endswith("Uebungen/Woche 05/Blatt 05.pdf"))

    def test_auto_folie(self):
        src = Path(self.tmp.name) / "Vorlesung 3.pdf"
        src.write_bytes(b"x")
        vorg = run._drop_ziel(self.fach, self.cfg, src)
        self.assertEqual(vorg["kategorie"], "folie")
        self.assertIn("Folien", vorg["pfad"])

    def test_ziel_ueberschreibt_automatik(self):
        src = Path(self.tmp.name) / "Vorlesung 3.pdf"
        src.write_bytes(b"x")
        vorg = run._drop_ziel(self.fach, self.cfg, src, ziel="uebung")
        self.assertEqual(vorg["kategorie"], "uebung")
        self.assertTrue(vorg["pfad"].endswith("Uebungen/Vorlesung 3.pdf"))

    def test_kontext_aus_fachordner(self):
        cdir = self.download / "Mathe"
        src = cdir / "Notizen" / "Blatt 06.pdf"
        src.parent.mkdir(parents=True)
        src.write_bytes(b"x")
        vorg = run._drop_ziel(self.fach, self.cfg, src)
        self.assertTrue(vorg["pfad"].endswith("Uebungen/Woche 06/Blatt 06.pdf"))

    def test_freier_pfad(self):
        dst = self.download / "Mathe" / "Folien" / "a.pdf"
        dst.parent.mkdir(parents=True)
        dst.write_bytes(b"x")
        (self.download / "Mathe" / "Folien" / "a (1).pdf").write_bytes(b"y")
        frei = run._freier_pfad(dst)
        self.assertEqual(frei.name, "a (2).pdf")


class CmdSortierenEinzelTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.download = Path(self.tmp.name) / "downloads"
        self.config = {
            "download_dir": str(self.download),
            "fach": [
                {"id": 7, "name": "Physik", "regeln": {"folie": ["vorlesung"], "uebung": ["blatt"], "ausschluss": []}}
            ],
        }
        self.orig_load = cfgmod.load_config
        cfgmod.load_config = lambda: self.config

    def tearDown(self):
        cfgmod.load_config = self.orig_load
        self.tmp.cleanup()

    def _args(self, **kw):
        defaults = dict(fach=None, ausfuehren=False, datei=None, fach_id=None, dry_run=False, ziel=None)
        defaults.update(kw)
        return argparse.Namespace(**defaults)

    def test_dry_run_gibt_json(self):
        src = Path(self.tmp.name) / "Blatt 02.pdf"
        src.write_bytes(b"%PDF-1.4 a")
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            run.cmd_sortieren(self._args(datei=str(src), fach_id=7, dry_run=True))
        obj = json.loads(buf.getvalue().strip())
        self.assertEqual(obj["kategorie"], "uebung")
        self.assertEqual(obj["woche"], 2)
        self.assertTrue(src.exists(), "Dry-Run darf nichts verschieben")

    def test_verschieben_automatik(self):
        src = Path(self.tmp.name) / "Blatt 02.pdf"
        src.write_bytes(b"%PDF-1.4 a")
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            run.cmd_sortieren(self._args(datei=str(src), fach_id=7))
        self.assertIn("ERGEBNIS=ok", buf.getvalue())
        ziel = self.download / "Physik" / "Uebungen" / "Woche 02" / "Blatt 02.pdf"
        self.assertTrue(ziel.exists())
        self.assertFalse(src.exists(), "Quelle muss verschwinden")

    def test_verschieben_umbenannt(self):
        ziel = self.download / "Physik" / "Uebungen" / "Woche 02" / "Blatt 02.pdf"
        ziel.parent.mkdir(parents=True)
        ziel.write_bytes(b"anderer inhalt")
        src = Path(self.tmp.name) / "Blatt 02.pdf"
        src.write_bytes(b"%PDF-1.4 a")
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            run.cmd_sortieren(self._args(datei=str(src), fach_id=7))
        self.assertIn("ERGEBNIS=umbenannt", buf.getvalue())
        self.assertTrue((self.download / "Physik" / "Uebungen" / "Woche 02" / "Blatt 02 (1).pdf").exists())

    def test_duplikat_entfernt(self):
        ziel = self.download / "Physik" / "Uebungen" / "Woche 02" / "Blatt 02.pdf"
        ziel.parent.mkdir(parents=True)
        ziel.write_bytes(b"%PDF-1.4 a")
        src = Path(self.tmp.name) / "Blatt 02.pdf"
        src.write_bytes(b"%PDF-1.4 a")
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            run.cmd_sortieren(self._args(datei=str(src), fach_id=7))
        self.assertIn("ERGEBNIS=duplikat", buf.getvalue())

    def test_ziel_ueberschreibt(self):
        src = Path(self.tmp.name) / "Blatt 02.pdf"
        src.write_bytes(b"%PDF-1.4 a")
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            run.cmd_sortieren(self._args(datei=str(src), fach_id=7, ziel="folie"))
        self.assertIn("ERGEBNIS=ok", buf.getvalue())
        self.assertTrue((self.download / "Physik" / "Folien" / "Blatt 02.pdf").exists())

    def test_fehler_fach_nicht_gefunden(self):
        src = Path(self.tmp.name) / "Blatt 02.pdf"
        src.write_bytes(b"%PDF-1.4 a")
        buf = io.StringIO()
        with self.assertRaises(SystemExit):
            with contextlib.redirect_stdout(buf):
                run.cmd_sortieren(self._args(datei=str(src), fach_id=999))

    def test_fehler_datei_fehlt(self):
        buf = io.StringIO()
        with self.assertRaises(SystemExit):
            with contextlib.redirect_stdout(buf):
                run.cmd_sortieren(self._args(datei="/nicht/vorhanden.pdf", fach_id=7))


if __name__ == "__main__":
    unittest.main()
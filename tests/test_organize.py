import unittest
from pathlib import Path

from iliascore import organize

FACH = {
    "name": "Test/Mathe",
    "regeln": {
        "folie": ["folie", "vorlesung"],
        "uebung": ["uebung", "blatt"],
        "ausschluss": ["musterloesung"],
    },
    "ziel": {"folie": "Folien", "uebung": "Uebungen"},
}


class OrganizeTest(unittest.TestCase):
    def test_sanitize(self):
        self.assertEqual(organize.sanitize("a/b:c*?"), "a_b_c__")

    def test_course_dir(self):
        self.assertEqual(
            organize.course_dir(Path("/root"), FACH),
            Path("/root/Test_Mathe"),
        )

    def test_course_dir_mit_eigenem_pfad(self):
        fach = {**FACH, "pfad": "/Benutzer/Peter/Doku/Minte"}
        self.assertEqual(
            organize.course_dir(Path("/root"), fach),
            Path("/Benutzer/Peter/Doku/Minte"),
        )

    def test_target_path_mit_eigenem_pfad(self):
        fach = {**FACH, "pfad": "/Benutzer/Peter/Doku/Minte"}
        p = organize.target_path(fach, organize.course_dir(Path("/root"), fach), "folien", "vorlesung-01.pdf")
        self.assertEqual(p, Path("/Benutzer/Peter/Doku/Minte/Folien/vorlesung-01.pdf"))

    def test_folie(self):
        p = organize.target_path(FACH, Path("/r"), "folien", "vorlesung-01.pdf")
        self.assertEqual(p, Path("/r/Folien/vorlesung-01.pdf"))

    def test_uebung_mit_woche(self):
        p = organize.target_path(FACH, Path("/r"), "uebungen", "ueblatt03.pdf")
        self.assertEqual(p, Path("/r/Uebungen/Woche 03/ueblatt03.pdf"))

    def test_aussgeschlossen(self):
        p = organize.target_path(FACH, Path("/r"), "uebungen", "Musterloesung Blatt 3-Aufgabe 1.pdf")
        self.assertEqual(p, Path("/r/Sonstiges/Musterloesung Blatt 3-Aufgabe 1.pdf"))

    def test_sonstiges(self):
        p = organize.target_path(FACH, Path("/r"), "", "Infos.pdf")
        self.assertEqual(p, Path("/r/Sonstiges/Infos.pdf"))

    def test_move_file_gleicher_inhalt(self):
        import tempfile
        with tempfile.TemporaryDirectory() as td:
            src = Path(td) / "src.txt"
            dst = Path(td) / "dst.txt"
            src.write_text("Hello World")
            dst.write_text("Hello World")
            res = organize.move_file(src, dst)
            self.assertEqual(res, "skip")
            self.assertFalse(src.exists())
            self.assertTrue(dst.exists())

    def test_move_file_gleiche_groesse_anderer_inhalt(self):
        import tempfile
        with tempfile.TemporaryDirectory() as td:
            src = Path(td) / "src.txt"
            dst = Path(td) / "dst.txt"
            src.write_text("Hello ABC")
            dst.write_text("Hello 123")
            self.assertEqual(src.stat().st_size, dst.stat().st_size)
            res = organize.move_file(src, dst)
            self.assertEqual(res, "ok")
            # src wurde verschoben, nicht gelöscht
            self.assertFalse(src.exists())
            # dst bleibt unberührt
            self.assertEqual(dst.read_text(), "Hello 123")
            # neue Datei mit (1) wurde angelegt
            cand = Path(td) / "dst (1).txt"
            self.assertTrue(cand.exists())
            self.assertEqual(cand.read_text(), "Hello ABC")


if __name__ == "__main__":
    unittest.main()
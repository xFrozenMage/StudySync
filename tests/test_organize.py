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


if __name__ == "__main__":
    unittest.main()
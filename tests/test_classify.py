import unittest

from iliascore import classify


class ClassifyTest(unittest.TestCase):
    def test_normalize(self):
        self.assertEqual(classify.normalize("Folien Blatt "), "folien blatt ")

    def test_matches_any(self):
        self.assertTrue(classify.matches_any("Vorlesungsfolien-07", ["folie", "vorlesung"]))
        self.assertFalse(classify.matches_any("ueblatt01", ["folie"]))

    def test_uebung_vor_folie(self):
        regeln = {
            "folie": ["folie", "vorlesung"],
            "uebung": ["uebung", "blatt", "aufgabe"],
            "ausschluss": [],
        }
        self.assertEqual(classify.classify("ueblatt01", regeln), "uebung")
        self.assertEqual(classify.classify("Vorlesung 5", regeln), "folie")

    def test_ausschluss_gewinnt(self):
        regeln = {
            "folie": ["folie"],
            "uebung": ["blatt"],
            "ausschluss": ["musterloesung"],
        }
        self.assertEqual(classify.classify("Musterloesung Blatt 3-Aufgabe 1", regeln), "sonstiges")

    def test_sonstiges(self):
        regeln = {"folie": ["folie"], "uebung": ["blatt"], "ausschluss": []}
        self.assertEqual(classify.classify("Organisatorisches", regeln), "sonstiges")


if __name__ == "__main__":
    unittest.main()
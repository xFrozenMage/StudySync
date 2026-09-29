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


class EigeneOrdnerTest(unittest.TestCase):
    def basis(self):
        return {
            "folie": ["folie", "skript"],
            "uebung": ["blatt", "aufgabe"],
            "ausschluss": [],
            "eigene": [
                {"ordner": "Muster & Vorlagen", "stichworte": ["muster", "vorlage"]},
            ],
        }

    def test_eigener_ordner_wird_erkannt(self):
        art, ordner = classify.entscheide("Musterloesung 01", self.basis())
        self.assertEqual(art, "eigen")
        self.assertEqual(ordner, "Muster & Vorlagen")

    def test_eigener_ordner_schlaegt_uebung(self):
        # "blatt" waere ein Uebungs-Stichwort - der eigene Ordner gewinnt.
        regelen = self.basis()
        regelen["eigene"][0]["stichworte"] = ["muster"]
        art, ordner = classify.entscheide("Muster Blatt 03", regelen)
        self.assertEqual(art, "eigen")
        self.assertEqual(ordner, "Muster & Vorlagen")

    def test_ausschluss_schlaegt_eigene(self):
        regelen = self.basis()
        regelen["ausschluss"] = ["muster"]
        art, ordner = classify.entscheide("Musterloesung Blatt 3", regelen)
        self.assertEqual(art, "sonstiges")
        self.assertIsNone(ordner)

    def test_ohne_treffer_klassisch(self):
        art, ordner = classify.entscheide("ueblatt01", self.basis())
        self.assertEqual(art, "uebung")
        self.assertIsNone(ordner)

    def test_erster_treffer_gewinnt(self):
        regelen = self.basis()
        regelen["eigene"].insert(0, {"ordner": "Sonderloesungen", "stichworte": ["muster"]})
        art, ordner = classify.entscheide("Muster Blatt 1", regelen)
        self.assertEqual(ordner, "Sonderloesungen")

    def test_regel_ohne_ordnernamen_ignoriert(self):
        regelen = self.basis()
        regelen["eigene"].insert(0, {"ordner": "  ", "stichworte": ["blatt"]})
        art, ordner = classify.entscheide("Muster Blatt 1", regelen)
        self.assertEqual(art, "eigen")
        self.assertEqual(ordner, "Muster & Vorlagen")

    def test_regel_ohne_stichworte_ignoriert(self):
        regelen = self.basis()
        regelen["eigene"].insert(0, {"ordner": "Leer", "stichworte": []})
        art, ordner = classify.entscheide("Muster Blatt 1", regelen)
        self.assertEqual(ordner, "Muster & Vorlagen")

    def test_kaputte_eigene_regeln_werden_uebersprungen(self):
        for kaputt in (None, "text", [1, 2], [None, "x"], [{"stichworte": ["muster"]}]):
            regelen = self.basis()
            regelen["eigene"] = kaputt
            art, _ = classify.entscheide("Muster Blatt 1", regelen)
            self.assertEqual(art, "uebung", msg="kaputt=%r" % (kaputt,))

    def test_umlaut_stichwort_trifft(self):
        regelen = self.basis()
        regelen["eigene"] = [{"ordner": "Muster", "stichworte": ["\u00dcbungsblatt"]}]
        art, ordner = classify.entscheide("Muster\u00fcbungsblatt", regelen)
        self.assertEqual(art, "eigen")
        self.assertEqual(ordner, "Muster")

    def test_classify_unveraendert(self):
        # Die alte 3-Werte-API liefert weiterhin nur die bekannten Kategorien.
        self.assertEqual(classify.classify("Musterloesung", self.basis()), "sonstiges")


if __name__ == "__main__":
    unittest.main()

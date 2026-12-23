import unittest

from iliascore import weekdetect


class WeekdetectTest(unittest.TestCase):
    def test_woche(self):
        self.assertEqual(weekdetect.detect_week("uebungen woche 3"), 3)
        self.assertEqual(weekdetect.detect_week("Blatt Woche 12"), 12)

    def test_woche_null(self):
        self.assertEqual(weekdetect.detect_week("Übungen Woche 0 Blatt 03.pdf"), 0)
        self.assertEqual(weekdetect.detect_week("Woche00"), 0)
        self.assertEqual(weekdetect.detect_week("Week 00"), 0)
        self.assertEqual(weekdetect.detect_week("Woche 0 / Woche 03.pdf"), 3)

    def test_kw(self):
        self.assertEqual(weekdetect.detect_week("kw 07 aufgabe"), 7)
        self.assertIsNone(weekdetect.detect_week("kw 00"))

    def test_ueblatt(self):
        self.assertEqual(weekdetect.detect_week("ueblatt03"), 3)
        self.assertEqual(weekdetect.detect_week("uebungsblatt_10"), 10)
        self.assertEqual(weekdetect.detect_week("Übungsblatt 04.pdf"), 4)
        self.assertEqual(weekdetect.detect_week("Übungsblatt_10.pdf"), 10)
        self.assertEqual(weekdetect.detect_week("Logik Blatt 1.pdf"), 1)

    def test_blatt(self):
        self.assertEqual(weekdetect.detect_week("Blatt 04 (Abgabe Montag)"), 4)
        self.assertEqual(weekdetect.detect_week("Blatt 11-Aufgabe 2"), 11)
        self.assertEqual(weekdetect.detect_week("Blatt0.pdf"), 0)
        self.assertEqual(weekdetect.detect_week("Blatt 0 - Aufgabe 1.pdf"), 0)
        self.assertEqual(weekdetect.detect_week("Blatt 0 / Blatt 03.pdf"), 3)

    def test_exercise_and_sheet(self):
        self.assertEqual(weekdetect.detect_week("exercise-01.pdf"), 1)
        self.assertEqual(weekdetect.detect_week("exercise-14.pdf"), 14)
        self.assertEqual(weekdetect.detect_week("sheet_02.pdf"), 2)
        self.assertEqual(weekdetect.detect_week("assignment_03.zip"), 3)
        self.assertEqual(weekdetect.detect_week("solution-01.pdf"), 1)
        self.assertEqual(weekdetect.detect_week("homework-05.pdf"), 5)
        self.assertEqual(weekdetect.detect_week("serie_06.pdf"), 6)
        self.assertEqual(weekdetect.detect_week("lab07.pdf"), 7)

    def test_custom_keywords(self):
        self.assertEqual(weekdetect.detect_week("tutorium_08.pdf", custom_keywords=["tutorium"]), 8)
        self.assertEqual(weekdetect.detect_week("tutorium_00.pdf", custom_keywords=["tutorium"]), 0)
        self.assertEqual(weekdetect.detect_week("challenge-09.pdf", custom_keywords=["challenge", "aufgabe"]), 9)
        self.assertIsNone(weekdetect.detect_week("unbekannt-09.pdf", custom_keywords=["tutorium"]))

    def test_kein_treffer(self):
        self.assertIsNone(weekdetect.detect_week("Organisatorisches"))
        self.assertIsNone(weekdetect.detect_week("wort woche"))  # ohne Zahl


if __name__ == "__main__":
    unittest.main()

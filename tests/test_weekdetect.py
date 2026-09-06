import unittest

from iliascore import weekdetect


class WeekdetectTest(unittest.TestCase):
    def test_woche(self):
        self.assertEqual(weekdetect.detect_week("uebungen woche 3"), 3)
        self.assertEqual(weekdetect.detect_week("Blatt Woche 12"), 12)

    def test_kw(self):
        self.assertEqual(weekdetect.detect_week("kw 07 aufgabe"), 7)

    def test_ueblatt(self):
        self.assertEqual(weekdetect.detect_week("ueblatt03"), 3)
        self.assertEqual(weekdetect.detect_week("uebungsblatt_10"), 10)

    def test_blatt(self):
        self.assertEqual(weekdetect.detect_week("Blatt 04 (Abgabe Montag)"), 4)
        self.assertEqual(weekdetect.detect_week("Blatt 11-Aufgabe 2"), 11)

    def test_kein_treffer(self):
        self.assertIsNone(weekdetect.detect_week("Organisatorisches"))
        self.assertIsNone(weekdetect.detect_week("wort woche"))  # ohne Zahl


if __name__ == "__main__":
    unittest.main()
import unittest
from datetime import datetime

from autosync import faellig


class FaelligTest(unittest.TestCase):
    def now(self, h, m):
        return datetime(2026, 9, 6, h, m)  # Sonntag

    def test_ohne_plan_nie(self):
        self.assertFalse(faellig({"plan": {}}, "sonntag", self.now(8, 0)))

    def test_kein_eintrag_fuer_tag(self):
        self.assertFalse(faellig({"plan": {"montag": "08:00"}}, "sonntag", self.now(8, 0)))

    def test_falscher_wochentag_zahl(self):
        # Plan-Zeiten sind "HH:MM"; falsch formatiert -> kein Auslösen
        self.assertFalse(faellig({"plan": {"sonntag": "08"}}, "sonntag", self.now(8, 1)))

    def test_vor_zeit_nicht_faellig(self):
        self.assertFalse(faellig({"plan": {"sonntag": "09:00"}}, "sonntag", self.now(8, 59)))

    def test_genau_zeit_faellig(self):
        self.assertTrue(faellig({"plan": {"sonntag": "09:00"}}, "sonntag", self.now(9, 0)))

    def test_nach_zeit_faellig(self):
        self.assertTrue(faellig({"plan": {"sonntag": "09:00"}}, "sonntag", self.now(12, 30)))


if __name__ == "__main__":
    unittest.main()
import unittest
from pathlib import Path

from iliascore import config


class ConfigTest(unittest.TestCase):
    def test_link_id_stabil(self):
        self.assertEqual(config.link_id("http://x.de/kurs"), config.link_id("http://x.de/kurs"))

    def test_link_id_mit_name(self):
        a = config.link_id("http://x.de/kurs", name="Folie")
        b = config.link_id("http://x.de/kurs", name="Blatt")
        self.assertNotEqual(a, b)

    def test_link_id_gleicher_name_gleich(self):
        a = config.link_id("http://x.de/kurs", name="Folie")
        b = config.link_id("http://x.de/kurs", name="Folie")
        self.assertEqual(a, b)

    def test_add_fach_returns_created(self):
        cfg = {"fach": []}
        fach, created = config.add_fach(cfg, 1, "Mathe", quelle="ilias")
        self.assertTrue(created)
        self.assertEqual(len(cfg["fach"]), 1)
        fach2, created2 = config.add_fach(cfg, 1, "Mathe", quelle="ilias")
        self.assertFalse(created2)

    def test_add_fach_web_regeln(self):
        cfg = {"fach": []}
        fach, _ = config.add_fach(cfg, 42, "Web Test", quelle="html", link="http://x.de/kurs")
        self.assertEqual(fach["regeln"], config.DEFAULT_REGELN)
        self.assertEqual(fach["ziel"], config.DEFAULT_ZIEL)

    def test_remove_fach(self):
        cfg = {"fach": []}
        config.add_fach(cfg, 7, "A")
        self.assertIsNotNone(config.remove_fach(cfg, fach_id=7))
        self.assertEqual(len(cfg["fach"]), 0)

    def test_set_regeln(self):
        cfg = {"fach": []}
        fach, _ = config.add_fach(cfg, 1, "X")
        c = config.set_regeln(cfg, fach, folie="folie, skript", uebung="blatt")
        self.assertEqual(c["folie"], ["folie", "skript"])
        self.assertEqual(c["uebung"], ["blatt"])
        self.assertEqual(c["ausschluss"], [])

    def test_set_plan(self):
        cfg = {"fach": []}
        fach, _ = config.add_fach(cfg, 1, "X")
        config.set_plan(cfg, fach, {"montag": "08:00", "dienstag": ""})
        self.assertEqual(fach["plan"], {"montag": "08:00"})

    def test_set_pfad(self):
        cfg = {"fach": []}
        fach, _ = config.add_fach(cfg, 1, "X")
        self.assertIsNone(config.set_pfad(cfg, fach, "  "))
        self.assertEqual(
            config.set_pfad(cfg, fach, "~/berichte"),
            str(Path("~/berichte").expanduser()),
        )
        self.assertIsNone(config.set_pfad(cfg, fach, ""))
        self.assertNotIn("pfad", fach)


if __name__ == "__main__":
    unittest.main()
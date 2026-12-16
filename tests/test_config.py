import unittest
from pathlib import Path

import pytest

from iliascore import config

# `tests/conftest.py` patcht `save_config` für jeden Test, damit niemand die
# echte config.json anfasst. Für die Tests, die das *echte* Speichern prüfen
# wollen, muss die Originalfunktion festgehalten werden – beim Import ist sie
# noch unangetastet.
ECHTE_SAVE_CONFIG = config.save_config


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

    def test_add_fach_mit_pfad(self):
        cfg = {"fach": []}
        fach, _ = config.add_fach(cfg, 1, "Mathe", pfad="/tmp/fach")
        self.assertEqual(fach["pfad"], "/tmp/fach")

    def test_add_fach_pfad_fuehrt_tilde_aus(self):
        cfg = {"fach": []}
        fach, _ = config.add_fach(cfg, 1, "Mathe", pfad="~/Studium")
        self.assertFalse(fach["pfad"].startswith("~"))

    def test_add_fach_ohne_pfad_kein_schluessel(self):
        # Ohne Auswahl bleibt `pfad` komplett weg – sonst stünde der
        # Standardpfad als gespeicherte Ausnahme in der config.json.
        cfg = {"fach": []}
        fach, _ = config.add_fach(cfg, 1, "Mathe")
        self.assertNotIn("pfad", fach)

    def test_add_fach_aktualisiert_bestehenden_pfad(self):
        cfg = {"fach": []}
        config.add_fach(cfg, 1, "Mathe", pfad="/tmp/fach")
        fach, created = config.add_fach(cfg, 1, "Mathe 2")
        self.assertFalse(created)
        self.assertEqual(fach["pfad"], "/tmp/fach")

    def test_add_fach_leerer_pfad_entfernt_ihn(self):
        cfg = {"fach": []}
        config.add_fach(cfg, 1, "Mathe", pfad="/tmp/fach")
        fach, _ = config.add_fach(cfg, 1, "Mathe", pfad="")
        self.assertNotIn("pfad", fach)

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
        # Mehrfach-Slots: Plan-Werte werden als Liste gespeichert (auch Einzel-).
        self.assertEqual(fach["plan"], {"montag": ["08:00"]})

    def test_set_plan_mehrere_zeiten(self):
        cfg = {"fach": []}
        fach, _ = config.add_fach(cfg, 1, "X")
        config.set_plan(cfg, fach, {"freitag": "08:00,18:00"})
        self.assertEqual(fach["plan"], {"freitag": ["08:00", "18:00"]})

    def test_set_plan_mehrfach_liste(self):
        cfg = {"fach": []}
        fach, _ = config.add_fach(cfg, 1, "X")
        config.set_plan(cfg, fach, {"montag": ["07:00", "18:00"]})
        self.assertEqual(fach["plan"], {"montag": ["07:00", "18:00"]})

    def test_set_plan_kaputte_zeiten_werden_verworfen(self):
        cfg = {"fach": []}
        fach, _ = config.add_fach(cfg, 1, "X")
        config.set_plan(cfg, fach, {"montag": "08, 99:00"})
        self.assertEqual(fach["plan"], {})

    def test_plan_zeiten_liest_string_und_liste(self):
        cfg = {"fach": []}
        fach, _ = config.add_fach(cfg, 1, "X")  # plan = {}
        self.assertEqual(config.plan_zeiten(fach, "montag"), [])
        fach["plan"] = {"montag": "08:00"}
        self.assertEqual(config.plan_zeiten(fach, "montag"), ["08:00"])
        fach["plan"] = {"montag": ["08:00", "18:00"]}
        self.assertEqual(config.plan_zeiten(fach, "montag"), ["08:00", "18:00"])

    def test_plan_text_mehrere_zeiten(self):
        self.assertEqual(
            config.plan_text({"plan": {"freitag": ["08:00", "18:00"]}}),
            "freitag 08:00, 18:00",
        )

    def test_vorlage_rundweg(self):
        cfg = {"fach": []}
        fach, _ = config.add_fach(cfg, 1, "X")
        void = config.set_regeln(cfg, fach, folie="folie", uebung="blatt")
        config.set_extraktion(cfg, fach, "Abgabe, Deadline")
        config.set_plan(cfg, fach, {"montag": "08:00"})
        config.set_vorlage(cfg, fach)
        self.assertIn("vorlage", cfg)

        fach2, _ = config.add_fach(cfg, 2, "Y")
        config.vorlage_anwenden(cfg, fach2)
        self.assertEqual(fach2["regeln"], fach["regeln"])
        self.assertEqual(fach2["extraktion"], fach["extraktion"])
        self.assertEqual(fach2["plan"], fach["plan"])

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


    def test_archivieren_und_entarchivieren(self):
        cfg = {"fach": [{"id": 1, "name": "A"}]}
        fach = cfg["fach"][0]
        config.set_archiviert(cfg, fach, True)
        self.assertTrue(fach["archiviert"])
        config.set_archiviert(cfg, fach, False)
        self.assertNotIn("archiviert", fach)

if __name__ == "__main__":
    unittest.main()

# --- Mehrfachquellen -----------------------------------------------------
#
# Zwei Bindungen derselben Quelle sind der eigentliche Grund für die Kennung:
# ohne sie wären beide Chips "ILIAS" und könneder eine nicht vom anderen
# unterschieden werden, etwa bei den Datei-Regeln.

def test_gleiche_quelle_zweimal_hat_zwei_kennungen():
    fach = {"name": "Mathe", "quellen": [
        {"quelle": "ilias", "kurs_id": 1},
        {"quelle": "ilias", "kurs_id": 2},
    ]}
    ids = [config.quelle_bindung_id(fach, q) for q in config.fach_quellen(fach)]
    assert ids == ["0", "1"]


def test_quelle_bindung_via_id_findet_die_richtige():
    fach = {"name": "Mathe", "quellen": [
        {"quelle": "ilias", "kurs_id": 1},
        {"quelle": "ilias", "kurs_id": 2},
    ]}
    assert config.quelle_bindung_via_id(fach, "1")["kurs_id"] == 2
    assert config.quelle_bindung_via_id(fach, "9") is None
    assert config.quelle_bindung_via_id(fach, None) is None


def test_fuer_quelle_nimmt_die_bindung_selbst():
    """Derselbe Quellenname, zwei Kurse: die Plugin-Sicht muss den jeweiligen
    Kurs zeigen, nicht immer den ersten."""
    fach = {"name": "Mathe", "id": 7, "quellen": [
        {"quelle": "ilias", "kurs_id": 1},
        {"quelle": "ilias", "kurs_id": 2},
    ]}
    erster = config.fuer_quelle(fach, "ilias")
    zweiter = config.fuer_quelle(fach, config.fach_quellen(fach)[1])
    assert erster["id"] == 1 and erster["bindung"] == "0"
    assert zweiter["id"] == 2 and zweiter["bindung"] == "1"
    assert zweiter["fach_id"] == 7


def test_gruppiert_nach_quelle_haelt_beide_bindungen():
    gruppen = config.gruppiere_nach_quelle([{"name": "Mathe", "id": 7, "quellen": [
        {"quelle": "ilias", "kurs_id": 1},
        {"quelle": "ilias", "kurs_id": 2},
        {"quelle": "web", "link": "https://x.org/s/tok"},
    ]}])
    assert sorted(gruppen) == ["ilias", "web"]
    assert [s["id"] for s in gruppen["ilias"]] == [1, 2]


def test_add_quelle_bindung_haengt_an_statt_zu_ersetzen():
    """Zweite Webseite an ein Fach: es wird angehängt, nicht ersetzt.

    Web ist bewusst das Beispiel – ILIAS darf das nicht (siehe unten).
    """
    fach = {"name": "Mathe", "quellen": [
        {"quelle": "ilias", "kurs_id": 1},
        {"quelle": "web", "link": "https://web.example/a"},
    ]}
    config.add_quelle_bindung(fach, "web", {"link": "https://web.example/b"})
    quellen = config.fach_quellen(fach)
    assert [q.get("link") for q in quellen] == [None, "https://web.example/a",
                                                "https://web.example/b"]
    assert len(quellen) == 3


def test_add_quelle_bindung_lehnt_einen_zweiten_ilias_kurs_ab():
    fach = {"name": "Mathe", "quellen": [{"quelle": "ilias", "kurs_id": 1}]}
    with pytest.raises(ValueError, match="nur eine ILIAS-Quelle"):
        config.add_quelle_bindung(fach, "ilias", {"kurs_id": 2})
    assert len(config.fach_quellen(fach)) == 1
    assert config.fach_quellen(fach)[0]["kurs_id"] == 1


def test_set_quelle_bindung_aendert_den_ilias_kurs_statt_zu_verdoppeln():
    """Der Weg für einen neuen ILIAS-Kurs: die vorhandene Bindung ändern."""
    fach = {"name": "Mathe", "quellen": [{"quelle": "ilias", "kurs_id": 1}]}
    config.set_quelle_bindung(fach, "ilias", {"kurs_id": 2})
    assert len(config.fach_quellen(fach)) == 1
    assert config.fach_quellen(fach)[0]["kurs_id"] == 2


class UnlesbareConfigTest(unittest.TestCase):
    """Was passiert, wenn config.json beim Lesen unlesbar ist.

    Der alte Stand hat den Fehler verschluckt, `{}` zurückgegeben – und
    `migrate` hat das dann gespeichert, weil Schlüssel fehlten. Ergebnis: ein
    Fächer-Leerstand, nur weil einmal zwei Prozesse gleichzeitig zugegriffen
    haben. Genau das ist der Fehler, den die App einmal „config.json ist
    beschädigt" nennen muss, ohne dass dabei Daten verschwinden.
    """

    def setUp(self):
        self.orig_file = config.CONFIG_FILE
        self.tmp = Path(__import__("tempfile").mkdtemp()) / "config.json"
        config.CONFIG_FILE = self.tmp
        self.addCleanup(setattr, config, "CONFIG_FILE", self.orig_file)

    def test_kaputtes_json_wirft_statt_leer_zu_sein(self):
        self.tmp.write_text('{"fach": [{"id": 1, ')  # abgeschnitten
        with self.assertRaises(config.ConfigUnlesbarFehler):
            config.load_config()

    def test_nichts_wird_ueberschrieben(self):
        kaputt = '{"fach": [{"id": 1, '
        self.tmp.write_text(kaputt)
        with self.assertRaises(config.ConfigUnlesbarFehler):
            config.load_config()
        self.assertEqual(self.tmp.read_text(), kaputt)

    def test_fehlende_datei_ist_kein_fehler(self):
        self.assertEqual(config.load_config()["fach"], [])

    def test_sicherung_entsteht_beim_speichern(self):
        self.tmp.write_text('{"fach": [{"id": 1}], "download_dir": "d"}')
        ECHTE_SAVE_CONFIG({"fach": [{"id": 2}], "download_dir": "d"})
        bak = self.tmp.with_suffix(".json.bak")
        self.assertTrue(bak.exists())
        import json
        self.assertEqual(json.loads(bak.read_text())["fach"][0]["id"], 1)

    def test_sperre_ist_wieder_frei_nach_dem_schreiben(self):
        # Ein hängender Lock würde den nächsten Prozess endlos warten lassen –
        # die App ruft alle paar Sekunden nach.
        ECHTE_SAVE_CONFIG({"fach": [], "download_dir": "d"})
        config.load_config()

"""Ermittlung der Dateiendungen je Quellen-Bindung.

Die Kernzusage: das Fenster der Datei-Regeln zeigt nur, was **diese eine
Bindung** wirklich hergibt – nicht eine globale Liste und nicht eine
Schätzung je Quellen-Plugin.

Die Tests arbeiten bewusst ohne Netz: das Plugin wird durch eine Attrappe
ersetzt. Getestet wird die Mechanik (Cache, TTL, Bindungs-Identität,
Fehlerverhalten, keine Stillveränderung alter Configs) – das Netzlaufverhalten
der vier echten Quellen ist Sache deren eigener Tests.
"""
import json
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from iliascore import config as cfgmod
from iliascore import ermittlung


def fach_mit(name: str, *bindungen) -> dict:
    return {
        "id": 1000 + len(name),
        "name": name,
        "quellen": [dict(b) for b in bindungen],
    }


class CacheTest(unittest.TestCase):

    def test_kaputte_datei_ist_ein_leerer_cache(self):
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / "c.json"
            p.write_text("{ kaputt", encoding="utf-8")
            self.assertEqual(ermittlung.cache_laden(p), {})

    def test_fehlende_datei_ist_ein_leerer_cache(self):
        with tempfile.TemporaryDirectory() as d:
            self.assertEqual(ermittlung.cache_laden(Path(d) / "gibtsnicht.json"), {})

    def test_speichern_und_laden(self):
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / "c.json"
            ermittlung.cache_speichern({"a": {"endungen": [".pdf"]}}, p)
            self.assertEqual(ermittlung.cache_laden(p)["a"]["endungen"], [".pdf"])

    def test_speichern_erhaelt_fremde_eintraege(self):
        """Ein zweiter Lauf (Sync) darf den Cache einer anderen Bindung
        nicht wegräumen – sonst flackert die Oberfläche beim Wechsel."""
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / "c.json"
            ermittlung.cache_speichern({"a": {"endungen": [".pdf"]}}, p)
            ermittlung.cache_speichern({"b": {"endungen": [".py"]}}, p)
            daten = ermittlung.cache_laden(p)
            self.assertEqual(set(daten), {"a", "b"})

    def test_grosse_datei_wird_ignoriert(self):
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / "c.json"
            p.write_bytes(b"x" * (ermittlung.MAX_CACHE_BYTES + 1))
            self.assertEqual(ermittlung.cache_laden(p), {})

    def test_fremde_formatversion_ist_weg(self):
        """Ein Cache, dessen Schlüssel nach einer Änderung anders gebaut wird,
        wäre unlesbarer Ballast. Wegwerfen ist hier richtig: der Cache ist
        Nebenprodukt, nicht Konfiguration."""
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / "c.json"
            p.write_text(json.dumps(
                {"version": ermittlung.VERSION - 1,
                 "bindungen": {"a": {"endungen": [".pdf"]}}}),
                encoding="utf-8")
            self.assertEqual(ermittlung.cache_laden(p), {})
            # Und das nächste Schreiben ersetzt ihn sauber.
            ermittlung.cache_speichern({"b": {"endungen": [".py"]}}, p)
            self.assertEqual(list(ermittlung.cache_laden(p)), ["b"])


class SchluesselTest(unittest.TestCase):
    """Die Identität einer Bindung – nicht des Fachs, nicht der Quelle."""

    def test_zwei_kurse_derselben_quelle_haben_verschiedene_schluessel(self):
        a = fach_mit("Fach", {"quelle": "ilias", "kurs_id": 1})
        b = fach_mit("Fach", {"quelle": "ilias", "kurs_id": 2})
        self.assertNotEqual(ermittlung.schluessel(a, a["quellen"][0]),
                            ermittlung.schluessel(b, b["quellen"][0]))

    def test_zwei_ilias_kurse_an_einem_fach(self):
        """Der eigentliche Grund gegen eine Liste je Plugin."""
        fach = fach_mit("Fach", {"quelle": "ilias", "kurs_id": 1},
                        {"quelle": "ilias", "kurs_id": 2})
        ks = [ermittlung.schluessel(fach, b) for b in fach["quellen"]]
        self.assertEqual(len(set(ks)), 2)

    def test_umbenenntes_fach_behaelt_seinen_schluessel(self):
        fach = {"id": 7, "name": "alt", "quellen": [{"quelle": "ilias", "kurs_id": 5}]}
        neu = {"id": 7, "name": "neu", "quellen": [{"quelle": "ilias", "kurs_id": 5}]}
        self.assertEqual(ermittlung.schluessel(fach, fach["quellen"][0]),
                         ermittlung.schluessel(neu, neu["quellen"][0]))

    def test_gleiche_quelle_anderer_link_ist_anderer_schluessel(self):
        a = fach_mit("F", {"quelle": "web", "link": "https://h/s/a"})
        b = fach_mit("F", {"quelle": "web", "link": "https://h/s/b"})
        self.assertNotEqual(ermittlung.schluessel(a, a["quellen"][0]),
                            ermittlung.schluessel(b, b["quellen"][0]))


class ErmittleTest(unittest.TestCase):

    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.pfad = Path(self.dir.name) / "c.json"
        self.hook_ergebnis = [".pdf"]
        self.aufrufe = 0

    def tearDown(self):
        self.dir.cleanup()

    def _hook(self, fach, opts):
        self.aufrufe += 1
        return list(self.hook_ergebnis)

    def _ermittle(self, fach, bindung=None, **kwargs):
        bindung = bindung or fach["quellen"][0]
        mod = mock.Mock(QUELLE={"quelle": "test", "label": "Test"},
                        ermittle_endungen=self._hook)
        with mock.patch("iliascore.quellen.plugin", return_value=mod), \
             mock.patch("iliascore.quellen.kann_endungen_ermitteln",
                        return_value=True):
            return ermittlung.ermittle(fach, bindung, {"creds": {}},
                                       pfad=self.pfad, **kwargs)

    def test_nur_die_tatsaechlichen_endungen(self):
        """Der Kern: eine Quelle mit .py, .txt und .zip meldet genau diese drei."""
        self.hook_ergebnis = [".py", ".txt", ".zip"]
        fach = fach_mit("F", {"quelle": "test", "kurs_id": 1})
        eintrag = self._ermittle(fach, refresh=True)
        self.assertEqual(eintrag["endungen"], [".py", ".txt", ".zip"])
        nach_typ = {g["typ"]: g["endungen"] for g in eintrag["typen"]}
        self.assertEqual(nach_typ, {"programmierung": [".py"], "text": [".txt"],
                                    "archiv": [".zip"]})

    def test_endungen_werden_normalisiert_und_sortiert(self):
        self.hook_ergebnis = ["PDF", "pdf", ".Py", ""]
        fach = fach_mit("F", {"quelle": "test", "kurs_id": 1})
        eintrag = self._ermittle(fach, refresh=True)
        self.assertEqual(eintrag["endungen"], [".pdf", ".py"])

    def test_unbekannte_endung_landet_unter_sonstiges(self):
        self.hook_ergebnis = [".pdf", ".psb"]
        fach = fach_mit("F", {"quelle": "test", "kurs_id": 1})
        typen = self._ermittle(fach, refresh=True)["typen"]
        letzte = typen[-1]
        self.assertEqual(letzte["typ"], "sonstiges")
        self.assertEqual(letzte["endungen"], [".psb"])

    def test_leere_quelle_ist_leer_nicht_null(self):
        """"Nichts gefunden" und "nicht ermittelt" müssen unterscheidbar sein."""
        self.hook_ergebnis = []
        fach = fach_mit("F", {"quelle": "test", "kurs_id": 1})
        eintrag = self._ermittle(fach, refresh=True)
        self.assertEqual(eintrag["endungen"], [])
        self.assertIsNotNone(eintrag["endungen"])

    def test_zweiter_aufruf_bleibt_ohne_netz(self):
        self.hook_ergebnis = [".pdf"]
        fach = fach_mit("F", {"quelle": "test", "kurs_id": 1})
        self._ermittle(fach, refresh=True)
        self.aufrufe = 0
        zweiter = self._ermittle(fach)
        self.assertEqual(zweiter["endungen"], [".pdf"])
        self.assertEqual(self.aufrufe, 0, "der Hook lief trotz frischem Cache")

    def test_abgelaufener_stand_wird_neu_ermittelt(self):
        self.hook_ergebnis = [".pdf"]
        fach = fach_mit("F", {"quelle": "test", "kurs_id": 1})
        self._ermittle(fach, refresh=True)
        # Stand künstlich altern lassen.
        daten = ermittlung.cache_laden(self.pfad)
        k = ermittlung.schluessel(fach, fach["quellen"][0])
        daten[k]["geprueft"] -= ermittlung.TTL_STD + 10
        ermittlung.cache_speichern(daten, self.pfad)

        self.hook_ergebnis = [".pdf", ".py"]
        eintrag = self._ermittle(fach)
        self.assertEqual(eintrag["endungen"], [".pdf", ".py"])

    def test_refresh_ignoriert_den_frischen_cache(self):
        self.hook_ergebnis = [".pdf"]
        fach = fach_mit("F", {"quelle": "test", "kurs_id": 1})
        self._ermittle(fach, refresh=True)
        self.hook_ergebnis = [".pdf", ".py"]
        eintrag = self._ermittle(fach, refresh=True)
        self.assertEqual(eintrag["endungen"], [".pdf", ".py"])

    def test_ohne_hook_gibt_es_keine_ermittlung(self):
        fach = fach_mit("F", {"quelle": "gibtsnicht", "kurs_id": 1})
        with mock.patch("iliascore.quellen.plugin", return_value=mock.Mock(
                QUELLE={"quelle": "gibtsnicht", "label": "X"})), \
             mock.patch("iliascore.quellen.kann_endungen_ermitteln",
                        return_value=False):
            eintrag = ermittlung.ermittle(fach, fach["quellen"][0], {},
                                          pfad=self.pfad)
        self.assertFalse(eintrag["unterstuetzt"])
        self.assertIsNone(eintrag["endungen"])

    def test_quellenzugangsdaten_werden_getrennt_gereicht(self):
        """ILIAS-Zugangsdaten dürfen nie bei einer anderen Quelle landen."""
        self.hook_ergebnis = [".pdf"]
        gesehen = {}

        def hook(fach, opts):
            gesehen["creds"] = opts.get("creds")
            return [".pdf"]

        mod = mock.Mock(QUELLE={"quelle": "ilias", "label": "ILIAS"},
                        ermittle_endungen=hook)
        fach = fach_mit("F", {"quelle": "ilias", "kurs_id": 1})
        creds = {"ilias": ("df209", "geheim"), "web": ("", "")}
        with mock.patch("iliascore.quellen.plugin", return_value=mod), \
             mock.patch("iliascore.quellen.kann_endungen_ermitteln",
                        return_value=True):
            ermittlung.ermittle(fach, fach["quellen"][0], {"creds": creds},
                                pfad=self.pfad)
        self.assertEqual(gesehen["creds"], ("df209", "geheim"))
        self.assertNotIn("web", gesehen)


class FehlerTest(unittest.TestCase):
    """Ein Discovery-Fehler darf nie einen Zustand zerstören."""

    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.pfad = Path(self.dir.name) / "c.json"
        self.fach = fach_mit("F", {"quelle": "test", "kurs_id": 1})

    def tearDown(self):
        self.dir.cleanup()

    def _ermittle(self, ergebnis, **kwargs):
        def hook(fach, opts):
            if isinstance(ergebnis, Exception):
                raise ergebnis
            return list(ergebnis)
        mod = mock.Mock(QUELLE={"quelle": "test", "label": "Test"},
                        ermittle_endungen=hook)
        with mock.patch("iliascore.quellen.plugin", return_value=mod), \
             mock.patch("iliascore.quellen.kann_endungen_ermitteln",
                        return_value=True):
            return ermittlung.ermittle(self.fach, self.fach["quellen"][0], {},
                                       pfad=self.pfad, **kwargs)

    def test_fehler_wirft_nicht(self):
        eintrag = self._ermittle(RuntimeError("kein Login"))
        self.assertIn("kein Login", eintrag["fehler"])

    def test_letzter_stand_bleibt_erhalten(self):
        self._ermittle([".pdf", ".py"], refresh=True)
        nach_fehler = self._ermittle(RuntimeError("offline"), refresh=True)
        self.assertEqual(nach_fehler["endungen"], [".pdf", ".py"])
        self.assertTrue(nach_fehler["veraltet"])

    def test_ohne_vorwissen_bleibt_es_null(self):
        eintrag = self._ermittle(RuntimeError("offline"))
        self.assertIsNone(eintrag["endungen"])
        self.assertIn("offline", eintrag["fehler"])

    def test_fehlertext_wird_gekuerzt(self):
        eintrag = self._ermittle(RuntimeError("x" * 500))
        self.assertLessEqual(len(eintrag["fehler"]), 200)

    def test_kaputtes_plugin_sprengt_den_cache_nicht(self):
        self._ermittle([".pdf"], refresh=True)
        self._ermittle(RuntimeError("kaputt"), refresh=True)
        # Der Cache ist danach nicht überschrieben worden – der alte Wert
        # steht noch drin.
        roh = ermittlung.cache_laden(self.pfad)
        k = ermittlung.schluessel(self.fach, self.fach["quellen"][0])
        self.assertEqual(roh[k]["endungen"], [".pdf"])


class KeineStillveraenderungTest(unittest.TestCase):
    """Die Discovery darf keine Datei-Regel und keine Vorgabe verschieben."""

    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.pfad = Path(self.dir.name) / "c.json"

    def tearDown(self):
        self.dir.cleanup()

    def test_endungen_null_bleibt_null(self):
        """Ohne Auswahl gilt weiterhin exakt das Verhalten von vorher."""
        from iliascore import filetypes

        fach = fach_mit("F", {"quelle": "test", "kurs_id": 1,
                              "regeln": {"include_stichworte": False}})
        regeln = cfgmod.bindungs_regeln(fach["quellen"][0])
        self.assertNotIn("endungen", regeln)
        self.assertFalse(regeln["include_stichworte"])
        # Und die Vorgabe des Quell-Plugins bleibt, was sie war.
        self.assertIsNone(filetypes.erlaubte_endungen(None))

    def test_leere_auswahl_bleibt_leer(self):
        fach = fach_mit("F", {"quelle": "test", "kurs_id": 1,
                              "regeln": {"endungen": []}})
        self.assertEqual(cfgmod.bindungs_regeln(fach["quellen"][0])["endungen"], [])

    def test_ermittlung_schreibt_nicht_in_die_config(self):
        """Der Cache ist eine eigene Datei – config.json bleibt unberührt."""
        with tempfile.TemporaryDirectory() as d:
            cfg = {"download_dir": d, "fach": []}
            fach, _ = cfgmod.add_fach(cfg, 42, "Testfach", quelle="test",
                                      link="https://x/s/t")
            vorher = json.dumps(cfg, sort_keys=True)

            def hook(f, opts):
                return [".pdf", ".py"]
            mod = mock.Mock(QUELLE={"quelle": "test", "label": "Test"},
                            ermittle_endungen=hook)
            with mock.patch("iliascore.quellen.plugin", return_value=mod), \
                 mock.patch("iliascore.quellen.kann_endungen_ermitteln",
                            return_value=True):
                ermittlung.ermittle(fach, fach["quellen"][0], {}, pfad=self.pfad)
            self.assertEqual(json.dumps(cfg, sort_keys=True), vorher)
            self.assertTrue(self.pfad.exists())


class ErmittleAlleTest(unittest.TestCase):

    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.pfad = Path(self.dir.name) / "c.json"

    def tearDown(self):
        self.dir.cleanup()

    def _lauf(self, ergebnis, faecher, **kwargs):
        def hook(fach, opts):
            return list(ergebnis)
        mod = mock.Mock(QUELLE={"quelle": "test", "label": "Test"},
                        ermittle_endungen=hook)
        with mock.patch("iliascore.quellen.plugin", return_value=mod), \
             mock.patch("iliascore.quellen.kann_endungen_ermitteln",
                        return_value=True):
            return ermittlung.ermittle_alle(faecher, {}, pfad=self.pfad, **kwargs)

    def test_bericht_nennt_alle_bindungen(self):
        faecher = [fach_mit("A", {"quelle": "test", "kurs_id": 1}),
                   fach_mit("B", {"quelle": "test", "kurs_id": 2})]
        bericht = self._lauf([".pdf"], faecher)
        self.assertEqual(len(bericht), 2)
        self.assertEqual({b["fach"] for b in bericht}, {"A", "B"})

    def test_nur_fehlende_lasst_frische_staende_in_ruhe(self):
        faecher = [fach_mit("A", {"quelle": "test", "kurs_id": 1})]
        self._lauf([".pdf"], faecher)
        self.assertEqual(self._lauf([".pdf", ".py"], faecher), [])

    def test_refresh_nimmt_alles_wieder_her(self):
        faecher = [fach_mit("A", {"quelle": "test", "kurs_id": 1})]
        self._lauf([".pdf"], faecher)
        bericht = self._lauf([".pdf", ".py"], faecher, refresh=True)
        self.assertEqual(bericht[0]["endungen"], [".pdf", ".py"])

    def test_quellen_ohne_hook_werden_uebersprungen(self):
        faecher = [fach_mit("A", {"quelle": "test", "kurs_id": 1})]
        with mock.patch("iliascore.quellen.plugin", return_value=mock.Mock(
                QUELLE={"quelle": "test", "label": "T"})), \
             mock.patch("iliascore.quellen.kann_endungen_ermitteln",
                        return_value=False):
            self.assertEqual(ermittlung.ermittle_alle(faecher, {},
                                                       pfad=self.pfad), [])


class FiletypesTest(unittest.TestCase):
    """typen_fuer() – die Gruppierung für die Oberfläche."""

    def test_grenzmenge_wird_nach_typ_gruppiert(self):
        from iliascore import filetypes

        gruppen = filetypes.typen_fuer([".py", ".txt", ".zip"])
        nach_typ = {g["typ"]: g["endungen"] for g in gruppen}
        self.assertEqual(nach_typ["programmierung"], [".py"])
        self.assertEqual(nach_typ["archiv"], [".zip"])
        self.assertEqual(nach_typ["text"], [".txt"])

    def test_leere_menge_liefert_keine_gruppen(self):
        from iliascore import filetypes

        self.assertEqual(filetypes.typen_fuer([]), [])

    def test_reihenfolge_der_typen_bleibt_die_aus_tief(self):
        from iliascore import filetypes

        gruppen = filetypes.typen_fuer([".zip", ".pdf", ".py"])
        self.assertEqual([g["typ"] for g in gruppen][:3],
                         ["dokument", "programmierung", "archiv"])


class BeobachtenTest(unittest.TestCase):
    """Was der Sync beim Auflisten sieht, kommt ohne zweiten Zugriff in den Cache.

    Das ist der Grund, warum die Datei-Regeln nach jedem Sync stimmen können,
    ohne dass die Quelle ein zweites Mal abgefragt wird.
    """

    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.pfad = Path(self.dir.name) / "c.json"

    def tearDown(self):
        self.dir.cleanup()

    def test_beobachtung_ersetzt_den_stand_direkt(self):
        fach = fach_mit("A", {"quelle": "test", "kurs_id": 7})
        bindung = fach["quellen"][0]
        eintrag = ermittlung.beobachte(cfgmod.fuer_quelle(fach, bindung),
                                       [".pdf", ".py"], self.pfad)
        self.assertEqual(eintrag["endungen"], [".pdf", ".py"])
        stand = ermittlung.stand(fach, bindung, self.pfad)
        self.assertEqual(stand["endungen"], [".pdf", ".py"])
        self.assertIsNone(stand["fehler"])
        self.assertFalse(stand["veraltet"])

    def test_leere_beobachtung_ist_leer_nicht_null(self):
        """Der Unterschied ist sichtbar: „nichts gefunden" != „nicht ermittelt"."""
        fach = fach_mit("A", {"quelle": "test", "kurs_id": 7})
        bindung = fach["quellen"][0]
        ermittlung.beobachte(cfgmod.fuer_quelle(fach, bindung), [], self.pfad)
        stand = ermittlung.stand(fach, bindung, self.pfad)
        self.assertEqual(stand["endungen"], [])
        self.assertTrue(stand["endungen"] is not None)

    def test_namen_statt_endungen_werden_erkannt(self):
        fach = fach_mit("A", {"quelle": "test", "kurs_id": 7})
        eintrag = ermittlung.beobachte_namen(
            cfgmod.fuer_quelle(fach, fach["quellen"][0]),
            ["Blatt03.PDF", "uebung.tar.gz", "ohne", "folien.pdf?download=1"],
            self.pfad)
        self.assertEqual(eintrag["endungen"], [".pdf", ".tar.gz"])

    def test_ohne_quelle_wird_nichts_gespeichert(self):
        self.assertIsNone(ermittlung.beobachte({"name": "A"}, [".pdf"], self.pfad))
        self.assertEqual(ermittlung.cache_laden(self.pfad), {})

    def test_beobachtete_sicht_hat_denselben_schluessel(self):
        """Der Kern: das Plugin sieht nur die Sicht, der Cache-Leser das Fach.

        Wären die Schlüssel verschieden, schriebe der Sync in eine Leere und
        die App zeigte dauerhaft „nicht ermittelt".
        """
        fach = fach_mit("A", {"quelle": "ilias", "kurs_id": 4242})
        bindung = fach["quellen"][0]
        sicht = cfgmod.fuer_quelle(fach, bindung)
        ermittlung.beobachte(sicht, [".pdf"], self.pfad)
        self.assertEqual(
            ermittlung.stand(fach, bindung, self.pfad)["endungen"], [".pdf"])

    def test_zwei_ilias_kurse_an_einem_fach_bleiben_getrennt(self):
        fach = fach_mit("A", {"quelle": "ilias", "kurs_id": 1},
                        {"quelle": "ilias", "kurs_id": 2})
        for index, bindung in enumerate(fach["quellen"]):
            sicht = cfgmod.fuer_quelle(fach, bindung)
            ermittlung.beobachte(sicht, [".pdf"] if index == 0 else [".py"],
                                 self.pfad)
        staende = [ermittlung.stand(fach, b, self.pfad)["endungen"]
                   for b in fach["quellen"]]
        self.assertEqual(staende, [[".pdf"], [".py"]])

    def test_beobachtung_spaetere_ermittlung_nicht_noetig(self):
        """Nach einem Sync bleibt der Rückfall beim Sync still."""
        fach = fach_mit("A", {"quelle": "test", "kurs_id": 7})
        ermittlung.beobachte(cfgmod.fuer_quelle(fach, fach["quellen"][0]),
                             [".pdf"], self.pfad)

        def hook(_fach, _opts):
            raise AssertionError("darf nach einer Beobachtung nicht laufen")

        mod = mock.Mock(QUELLE={"quelle": "test", "label": "T"},
                        ermittle_endungen=hook)
        with mock.patch("iliascore.quellen.plugin", return_value=mod), \
             mock.patch("iliascore.quellen.kann_endungen_ermitteln",
                        return_value=True):
            bericht = ermittlung.ermittle_alle([fach], {}, pfad=self.pfad)
        self.assertEqual(bericht, [])

    def test_beobachtung_ueberschreibt_einen_fehlerhaften_altstand(self):
        """Nach einem erfolgreichen Sync ist der alte Fehler erledigt."""
        fach = fach_mit("A", {"quelle": "test", "kurs_id": 7})
        bindung = fach["quellen"][0]

        def kaputt(_fach, _opts):
            raise ValueError("kein Login")

        mod = mock.Mock(QUELLE={"quelle": "test", "label": "T"},
                        ermittle_endungen=kaputt)
        with mock.patch("iliascore.quellen.plugin", return_value=mod), \
             mock.patch("iliascore.quellen.kann_endungen_ermitteln",
                        return_value=True):
            ermittlung.ermittle(fach, bindung, {}, pfad=self.pfad)
        self.assertIsNotNone(ermittlung.stand(fach, bindung, self.pfad)["fehler"])

        ermittlung.beobachte(cfgmod.fuer_quelle(fach, bindung), [".pdf"], self.pfad)
        stand = ermittlung.stand(fach, bindung, self.pfad)
        self.assertEqual(stand["endungen"], [".pdf"])
        self.assertIsNone(stand["fehler"])


class EndungAusNameTest(unittest.TestCase):
    """filetypes.endung_aus_name – die eine Stelle, die Namen liest."""

    def test_query_und_anker_fallen_weg(self):
        from iliascore import filetypes

        self.assertEqual(
            filetypes.endung_aus_name("https://x/Blatt.pdf?download=1"), ".pdf")
        self.assertEqual(filetypes.endung_aus_name("https://x/Blatt.PDF#seite=2"), ".pdf")

    def test_tar_gz_bleibt_ganz(self):
        from iliascore import filetypes

        self.assertEqual(filetypes.endung_aus_name("backup.tar.gz"), ".tar.gz")

    def test_ohne_endung_ist_es_leer(self):
        from iliascore import filetypes

        self.assertEqual(filetypes.endung_aus_name("README"), "")
        self.assertEqual(filetypes.endung_aus_name(""), "")

    def test_endung_aus_unbekanntem_typ_geht_trotzdem(self):
        """Sichtbarkeit vor Ladefähigkeit: `.mp4` muss sichtbar sein."""
        from iliascore import filetypes

        self.assertEqual(filetypes.endung_aus_name("vortrag.mp4"), ".mp4")


if __name__ == "__main__":
    unittest.main()
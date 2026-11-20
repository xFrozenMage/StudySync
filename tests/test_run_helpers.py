import argparse
import contextlib
from email.message import Message
import inspect
import io
import json
import logging
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import iliascore.config as cfgmod
import iliascore.organize as organize
from iliascore import versions

import run


class RunHelpersTest(unittest.TestCase):
    def test_sanitize(self):
        self.assertEqual(run.sanitize("a/b:c*?"), "a_b_c__")
        self.assertEqual(run.sanitize("   "), "kurs")

    def test_classify_link_file(self):
        kind, ref = run.classify_link("https://ilias.uni-freiburg.de/goto.php?cmd=download&ref_id=42")
        self.assertEqual(kind, "file")
        self.assertEqual(ref, 42)

    def test_classify_link_folder(self):
        kind, ref = run.classify_link("https://ilias.uni-freiburg.de/goto.php/fold/99")
        self.assertEqual(kind, "folder")
        self.assertEqual(ref, 99)

    def test_classify_link_course(self):
        kind, ref = run.classify_link("https://ilias.uni-freiburg.de/goto.php/crs/4165011")
        self.assertEqual(kind, "course")
        self.assertEqual(ref, 4165011)

    def test_resolve_folder_url(self):
        self.assertTrue(run.resolve_folder_url("http://extern.de/x").startswith("http"))
        self.assertIn("ilias.uni-freiburg.de", run.resolve_folder_url("ilias.php?ref_id=5&cmd=view"))

    def test_is_valid_pdf(self):
        import tempfile
        from pathlib import Path
        with tempfile.TemporaryDirectory() as d:
            ok = Path(d, "ok.pdf")
            ok.write_bytes(b"%PDF-1.4 falsch")
            kaputt = Path(d, "kaputt.pdf")
            kaputt.write_bytes(b"nur ein text")
            leer = Path(d, "leer.pdf")
            leer.touch()
            self.assertTrue(run._is_valid_pdf(ok))
            self.assertFalse(run._is_valid_pdf(kaputt))
            self.assertFalse(run._is_valid_pdf(leer))
            self.assertFalse(run._is_valid_pdf(Path(d, "fehlt.pdf")))

    def test_finish_download_ueberschreibt_nicht_eigene_datei(self):
        import contextlib
        import io
        import tempfile
        from pathlib import Path

        with tempfile.TemporaryDirectory() as d:
            dest = Path(d, "test.txt")
            dest.write_bytes(b"eigene daten")
            tmp = Path(d, "test.txt.part")
            tmp.write_bytes(b"%PDF-ilias")
            with contextlib.redirect_stdout(io.StringIO()) as out:
                run._finish_download(tmp, dest, "[ok] test.txt", False)
            # Eigene Datei bleibt unangetastet, ILIAS-Version liegt als "(1)" daneben
            self.assertEqual(dest.read_bytes(), b"eigene daten")
            parallel = Path(d, "test (1).txt")
            self.assertEqual(parallel.read_bytes(), b"%PDF-ilias")
            self.assertFalse(tmp.exists())
            self.assertIn("belegt den Namen", out.getvalue())

    def test_finish_download_ersetzt_sync_eigentum(self):
        import contextlib
        import io
        import tempfile
        from pathlib import Path

        from iliascore import versions

        with tempfile.TemporaryDirectory() as d:
            dest = Path(d, "test.txt")
            dest.write_bytes(b"alte sync datei")
            versions.registriere_bestand(dest)
            tmp = Path(d, "test.txt.part")
            tmp.write_bytes(b"%PDF-neu")
            with contextlib.redirect_stdout(io.StringIO()) as out:
                run._finish_download(tmp, dest, "[ok] test.txt", False)
            # Vom Sync geladene Datei wird normal ersetzt (auch ohne pruefe_version)
            self.assertEqual(dest.read_bytes(), b"%PDF-neu")
            self.assertNotIn("eigene Datei", out.getvalue())


class DropZielTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.download = Path(self.tmp.name) / "downloads"
        self.cfg = {
            "download_dir": str(self.download),
            "fach": [
                {
                    "id": 42,
                    "name": "Mathe",
                    "regeln": {"folie": ["vorlesung"], "uebung": ["blatt"], "ausschluss": []},
                }
            ],
        }
        self.fach = self.cfg["fach"][0]

    def tearDown(self):
        self.tmp.cleanup()

    def test_auto_uebung_mit_woche(self):
        src = Path(self.tmp.name) / "Blatt 05.pdf"
        src.write_bytes(b"x")
        vorg = run._drop_ziel(self.fach, self.cfg, src)
        self.assertEqual(vorg["kategorie"], "uebung")
        self.assertEqual(vorg["woche"], 5)
        self.assertTrue(vorg["pfad"].endswith("Uebungen/Woche 05/Blatt 05.pdf"))

    def test_auto_folie(self):
        src = Path(self.tmp.name) / "Vorlesung 3.pdf"
        src.write_bytes(b"x")
        vorg = run._drop_ziel(self.fach, self.cfg, src)
        self.assertEqual(vorg["kategorie"], "folie")
        self.assertIn("Folien", vorg["pfad"])

    def test_ziel_ueberschreibt_automatik(self):
        src = Path(self.tmp.name) / "Vorlesung 3.pdf"
        src.write_bytes(b"x")
        vorg = run._drop_ziel(self.fach, self.cfg, src, ziel="uebung")
        self.assertEqual(vorg["kategorie"], "uebung")
        self.assertTrue(vorg["pfad"].endswith("Uebungen/Vorlesung 3.pdf"))

    def test_kontext_aus_fachordner(self):
        cdir = self.download / "Mathe"
        src = cdir / "Notizen" / "Blatt 06.pdf"
        src.parent.mkdir(parents=True)
        src.write_bytes(b"x")
        vorg = run._drop_ziel(self.fach, self.cfg, src)
        self.assertTrue(vorg["pfad"].endswith("Uebungen/Woche 06/Blatt 06.pdf"))

    def test_freier_pfad(self):
        dst = self.download / "Mathe" / "Folien" / "a.pdf"
        dst.parent.mkdir(parents=True)
        dst.write_bytes(b"x")
        (self.download / "Mathe" / "Folien" / "a (1).pdf").write_bytes(b"y")
        frei = run._freier_pfad(dst)
        self.assertEqual(frei.name, "a (2).pdf")

    def test_vorschue_enthaelt_eigene_ordner(self):
        """Die Vorschau muss eigene Ordner zeigen - sie lief vorher an
        classify.classify() vorbei und wusste nichts von regeln.eigene."""
        self.fach["regeln"]["eigene"] = [
            {"ordner": "Muster & Vorlagen", "stichworte": ["muster"]}
        ]
        src = Path(self.tmp.name) / "Musterloesung Alpha.pdf"
        src.write_bytes(b"x")
        vorg = run._drop_ziel(self.fach, self.cfg, src)
        self.assertEqual(vorg["ordner"], "Muster & Vorlagen")
        self.assertTrue(vorg["pfad"].endswith("Muster & Vorlagen/Musterloesung Alpha.pdf"))

    def test_eigener_ordner_ohne_woche(self):
        """Eigene Ordner sind flach - kein 'Woche XX', auch wenn eine
        Wochennummer im Dateinamen steckt."""
        self.fach["regeln"]["eigene"] = [
            {"ordner": "Muster", "stichworte": ["muster"]}
        ]
        src = Path(self.tmp.name) / "Muster Blatt 07.pdf"
        src.write_bytes(b"x")
        vorg = run._drop_ziel(self.fach, self.cfg, src)
        self.assertIsNone(vorg["woche"])
        self.assertTrue(vorg["pfad"].endswith("Muster/Muster Blatt 07.pdf"))


class EigeneOrdnerCliTest(unittest.TestCase):
    """Tests für --eigene-json und die sichere Normalisierung in config."""

    def test_ohne_argument_bleiben_regeln_erhalten(self):
        eigene, ok = run._parse_eigene_json(None)
        self.assertTrue(ok)
        self.assertIsNone(eigene)

    def test_leeres_array_leert_die_ordner(self):
        eigene, ok = run._parse_eigene_json("[]")
        self.assertTrue(ok)
        self.assertEqual(eigene, [])

    def test_ungueltiges_json_wird_abgelehnt(self):
        eigene, ok = run._parse_eigene_json("{kaputt")
        self.assertFalse(ok)
        self.assertIsNone(eigene)

    def test_kein_array_wird_abgelehnt(self):
        eigene, ok = run._parse_eigene_json('{"ordner": "Muster"}')
        self.assertFalse(ok)
        self.assertIsNone(eigene)

    def test_set_regeln_nur_folie_zerstoe_rt_eigene_nicht(self):
        """Regression: 'fach set-regeln --folie ...' darf die selbst
        benannten Ordner nicht versehentlich leeren."""
        fach = {"regeln": {"eigene": [{"ordner": "Muster", "stichworte": ["muster"]}]}}
        cfgmod.set_regeln({"fach": []}, fach, folie="folie,skript")
        self.assertEqual(fach["regeln"]["eigene"],
                         [{"ordner": "Muster", "stichworte": ["muster"]}])
        self.assertEqual(fach["regeln"]["folie"], ["folie", "skript"])

    def test_normierung_entfernt_reservierte_ordner(self):
        gut = cfgmod.normiere_eigene_ordner([
            {"ordner": "Folien", "stichworte": ["x"]},
            {"ordner": "Muster", "stichworte": ["muster"]},
        ])
        self.assertEqual([e["ordner"] for e in gut], ["Muster"])

    def test_eigener_ordner_kollidiert_nicht_mit_umbenanntem_zielordner(self):
        """Regression: Ein Fach darf seinen Folienordner umbenennen (z. B.
        "Slides"). Ein eigener Ordner mit demselben Namen wuerde sonst
        stillschweigend mit dem echten Zielordner kollidieren - genau das
        meldet jetzt die Warnung in der App."""
        fach = {"ziel": {"folie": "Slides", "uebung": "Uebungen"}}
        r = cfgmod.set_regeln({"fach": []}, fach, eigene=[
            {"ordner": "Slides", "stichworte": ["x"]},
            {"ordner": "Muster", "stichworte": ["muster"]},
        ])
        self.assertEqual([e["ordner"] for e in r["eigene"]], ["Muster"])

    def test_belegte_zielordner_haelt_standardnamen(self):
        fach = {"ziel": {"folie": "Slides"}}
        self.assertEqual(cfgmod.belegte_zielordner(fach), {"Slides", "Uebungen"})

    def test_belegte_zielordner_ohne_ziel_standard(self):
        self.assertEqual(cfgmod.belegte_zielordner({}), {"Folien", "Uebungen"})

    def test_leeres_eigene_json_leert_die_ordner(self):
        fach = {"regeln": {"eigene": [{"ordner": "Muster", "stichworte": ["m"]}]}}
        r = cfgmod.set_regeln({"fach": []}, fach, eigene=[])
        self.assertEqual(r["eigene"], [])

    def test_normierung_entfernt_pfadtraversal(self):
        gut = cfgmod.normiere_eigene_ordner([
            {"ordner": "../Flucht", "stichworte": ["x"]},
        ])
        self.assertEqual(gut, [])

    def test_normierung_entfernt_eintraege_ohne_stichworte(self):
        gut = cfgmod.normiere_eigene_ordner([{"ordner": "Muster", "stichworte": []}])
        self.assertEqual(gut, [])

    def test_normierung_behaelt_reihenfolge_bei_doppelten_namen(self):
        gut = cfgmod.normiere_eigene_ordner([
            {"ordner": "Muster", "stichworte": ["a"]},
            {"ordner": "muster", "stichworte": ["b"]},
        ])
        self.assertEqual(gut, [{"ordner": "Muster", "stichworte": ["a"]}])

    def test_regeln_text_zeigt_eigene_ordner(self):
        fach = {"regeln": {"folie": ["folie"], "uebung": [], "ausschluss": [],
                           "eigene": [{"ordner": "Muster", "stichworte": ["muster"]}]}}
        text = cfgmod.regeln_text(fach)
        self.assertIn("Muster", text)
        self.assertIn("muster", text)


class CmdSortierenEinzelTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.download = Path(self.tmp.name) / "downloads"
        self.config = {
            "download_dir": str(self.download),
            "fach": [
                {"id": 7, "name": "Physik", "regeln": {"folie": ["vorlesung"], "uebung": ["blatt"], "ausschluss": []}}
            ],
        }
        self.orig_load = cfgmod.load_config
        cfgmod.load_config = lambda: self.config

    def tearDown(self):
        cfgmod.load_config = self.orig_load
        self.tmp.cleanup()

    def _args(self, **kw):
        defaults = dict(fach=None, ausfuehren=False, datei=None, fach_id=None, dry_run=False, ziel=None)
        defaults.update(kw)
        return argparse.Namespace(**defaults)

    def test_dry_run_gibt_json(self):
        src = Path(self.tmp.name) / "Blatt 02.pdf"
        src.write_bytes(b"%PDF-1.4 a")
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            run.cmd_sortieren(self._args(datei=str(src), fach_id=7, dry_run=True))
        obj = json.loads(buf.getvalue().strip())
        self.assertEqual(obj["kategorie"], "uebung")
        self.assertEqual(obj["woche"], 2)
        self.assertTrue(src.exists(), "Dry-Run darf nichts verschieben")

    def test_verschieben_automatik(self):
        src = Path(self.tmp.name) / "Blatt 02.pdf"
        src.write_bytes(b"%PDF-1.4 a")
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            run.cmd_sortieren(self._args(datei=str(src), fach_id=7))
        self.assertIn("ERGEBNIS=ok", buf.getvalue())
        ziel = self.download / "Physik" / "Uebungen" / "Woche 02" / "Blatt 02.pdf"
        self.assertTrue(ziel.exists())
        self.assertFalse(src.exists(), "Quelle muss verschwinden")

    def test_verschieben_umbenannt(self):
        ziel = self.download / "Physik" / "Uebungen" / "Woche 02" / "Blatt 02.pdf"
        ziel.parent.mkdir(parents=True)
        ziel.write_bytes(b"anderer inhalt")
        src = Path(self.tmp.name) / "Blatt 02.pdf"
        src.write_bytes(b"%PDF-1.4 a")
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            run.cmd_sortieren(self._args(datei=str(src), fach_id=7))
        self.assertIn("ERGEBNIS=umbenannt", buf.getvalue())
        self.assertTrue((self.download / "Physik" / "Uebungen" / "Woche 02" / "Blatt 02 (1).pdf").exists())

    def test_duplikat_entfernt(self):
        ziel = self.download / "Physik" / "Uebungen" / "Woche 02" / "Blatt 02.pdf"
        ziel.parent.mkdir(parents=True)
        ziel.write_bytes(b"%PDF-1.4 a")
        src = Path(self.tmp.name) / "Blatt 02.pdf"
        src.write_bytes(b"%PDF-1.4 a")
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            run.cmd_sortieren(self._args(datei=str(src), fach_id=7))
        self.assertIn("ERGEBNIS=duplikat", buf.getvalue())

    def test_ziel_ueberschreibt(self):
        src = Path(self.tmp.name) / "Blatt 02.pdf"
        src.write_bytes(b"%PDF-1.4 a")
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            run.cmd_sortieren(self._args(datei=str(src), fach_id=7, ziel="folie"))
        self.assertIn("ERGEBNIS=ok", buf.getvalue())
        self.assertTrue((self.download / "Physik" / "Folien" / "Blatt 02.pdf").exists())

    def test_fehler_fach_nicht_gefunden(self):
        src = Path(self.tmp.name) / "Blatt 02.pdf"
        src.write_bytes(b"%PDF-1.4 a")
        buf = io.StringIO()
        with self.assertRaises(SystemExit):
            with contextlib.redirect_stdout(buf):
                run.cmd_sortieren(self._args(datei=str(src), fach_id=999))

    def test_fehler_datei_fehlt(self):
        buf = io.StringIO()
        with self.assertRaises(SystemExit):
            with contextlib.redirect_stdout(buf):
                run.cmd_sortieren(self._args(datei="/nicht/vorhanden.pdf", fach_id=7))


if __name__ == "__main__":
    unittest.main()

class UmbenennenTest(unittest.TestCase):
    """`fach umbenennen` ändert nur die Beschriftung - aber der Name ist zugleich
    Ordnername, deshalb muss der Ordner mitwandern, sonst läge der neue Sync
    in einem leeren Ordner und die alten Dateien blieben zurück."""

    def _cfg(self, dl: Path, name: str, **extra) -> dict:
        fach = {"id": 1, "name": name, "quelle": "ilias"}
        fach.update(extra)
        return {"download_dir": str(dl), "fach": [fach]}

    def setUp(self):
        # cfgmod.save_config() schreibt in die ECHTE config.json – ohne dieses
        # Umleiten hat der Testlauf die Konfiguration des Nutzers zerstört
        # (config.json ist in .gitignore, `git status` sagt dazu nichts).
        self.orig_save = cfgmod.save_config
        self.geschrieben = []
        cfgmod.save_config = lambda cfg: self.geschrieben.append(json.loads(json.dumps(cfg)))

    def tearDown(self):
        cfgmod.save_config = self.orig_save

    def _aufrufen(self, cfg, neuer_name, **kwargs):
        args = argparse.Namespace(id=1, name=None, neuer_name=neuer_name, **kwargs)
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            run._umbenenne_fach(cfgmod, cfg, args)
        return buf.getvalue()

    def test_umbenennen_bewegt_den_ordner_mit(self):
        with tempfile.TemporaryDirectory() as d:
            dl = Path(d)
            alt = dl / "Altes Fach"
            alt.mkdir()
            (alt / "Folien.pdf").write_text("x")
            cfg = self._cfg(dl, "Altes Fach")

            ausgabe = self._aufrufen(cfg, "Mathe II")

            self.assertEqual(cfg["fach"][0]["name"], "Mathe II")
            self.assertTrue((dl / "Mathe II" / "Folien.pdf").exists())
            self.assertFalse(alt.exists())
            self.assertIn("mitverschoben", ausgabe)

    def test_umbenennen_verschiebt_nicht_wenn_ziel_vorhanden(self):
        """Ein schon existierender Zielordner würde überschrieben - lieber
        stehen lassen und sagen, wo er geblieben ist."""
        with tempfile.TemporaryDirectory() as d:
            dl = Path(d)
            (dl / "Altes Fach").mkdir()
            (dl / "Mathe II").mkdir()
            (dl / "Mathe II" / "wichtig.pdf").write_text("nicht verlieren")
            cfg = self._cfg(dl, "Altes Fach")

            ausgabe = self._aufrufen(cfg, "Mathe II")

            self.assertEqual(cfg["fach"][0]["name"], "Altes Fach")
            self.assertTrue((dl / "Altes Fach").exists(), "alter Ordner muss bleiben")
            self.assertTrue((dl / "Mathe II" / "wichtig.pdf").exists())
            self.assertIn("existiert schon", ausgabe)

    def test_fehlgeschlagener_umzug_laesst_den_namen_stehen(self):
        """Wenn der Ordner nicht mitkam, darf der Name nicht geändert werden –
        sonst zeigt die App auf einen leeren Pfad und die Dateien sind weg."""
        with tempfile.TemporaryDirectory() as d:
            dl = Path(d)
            (dl / "Altes Fach").mkdir()
            (dl / "Altes Fach" / "x.pdf").write_text("x")
            cfg = self._cfg(dl, "Altes Fach")

            with mock.patch.object(
                organize, "verschiebe_fach_ordner",
                return_value=("fehler", "Platte voll", organize.Verschiebung()),
            ):
                ausgabe = self._aufrufen(cfg, "Mathe II")

            self.assertEqual(cfg["fach"][0]["name"], "Altes Fach")
            self.assertTrue((dl / "Altes Fach" / "x.pdf").exists())
            self.assertIn("behält seinen Namen", ausgabe)

    def test_eigener_zielordner_bleibt_stehen(self):
        """Der gewählte Zielordner (die Wurzel) bleibt Absicht – liegt dort
        noch kein Fachordner, wird nichts angelegt oder verschoben."""
        with tempfile.TemporaryDirectory() as d:
            dl = Path(d)
            eigen = dl / "Mein Kram"
            eigen.mkdir()
            (eigen / "x.pdf").write_text("x")
            (dl / "Fachname").mkdir()
            (dl / "Fachname" / "y.pdf").write_text("y")
            cfg = self._cfg(dl, "Fachname", pfad=str(eigen))

            ausgabe = self._aufrufen(cfg, "Kurzname")

            self.assertEqual(cfg["fach"][0]["name"], "Kurzname")
            self.assertTrue((dl / "Fachname" / "y.pdf").exists(), "Standardordner bleibt")
            self.assertTrue((eigen / "x.pdf").exists())
            self.assertIn("Eigener Zielordner bleibt", ausgabe)

    def test_umbenennen_bewegt_ordner_im_eigenen_zielordner_mit(self):
        """`pfad` ist die Wurzel, der Fachordner heißt `<pfad>/<Name>`.

        Blieb er beim Umbenennen liegen, suchte die App danach unter
        `<pfad>/<neuer Name>` und der Dateien-Tab war leer – obwohl die
        Dateien weiterhin im alten Ordner lagen. Genau das passiert nach
        „Speicherort verschieben“ + „Fach umbenennen“.
        """
        with tempfile.TemporaryDirectory() as d:
            dl = Path(d)
            eigen = dl / "Mein Kram"
            alt = eigen / "Altes Fach"
            (alt / "Folien").mkdir(parents=True)
            (alt / "Folien" / "Blatt.pdf").write_text("x")
            cfg = self._cfg(dl, "Altes Fach", pfad=str(eigen))

            ausgabe = self._aufrufen(cfg, "Mathe II")

            neu = eigen / "Mathe II"
            self.assertEqual(cfg["fach"][0]["name"], "Mathe II")
            self.assertTrue((neu / "Folien" / "Blatt.pdf").exists())
            self.assertFalse(alt.exists(), "der alte Fachordner muss mitwandern")
            self.assertIn("mitverschoben", ausgabe)

    def test_umbenennen_mit_eigenem_pfad_zieht_besitzstand_mit(self):
        """Auch im eigenen Zielordner hängt der Besitzstand an absoluten
        Pfaden – sonst gelten die Dateien nach dem Umbenennen als fremd."""
        with tempfile.TemporaryDirectory() as d:
            dl = Path(d)
            eigen = dl / "Mein Kram"
            blatt = eigen / "Altes Fach" / "Folien" / "Blatt.pdf"
            blatt.parent.mkdir(parents=True)
            blatt.write_text("%PDF-1.4 inhalte")
            versions.registriere_bestand(blatt)
            cfg = self._cfg(dl, "Altes Fach", pfad=str(eigen))

            self._aufrufen(cfg, "Mathe II")

            neu = eigen / "Mathe II" / "Folien" / "Blatt.pdf"
            self.assertTrue(neu.exists())
            self.assertIsNotNone(versions.holen().hole(str(neu)))
            self.assertEqual(
                [k for k in versions.holen().schluessel() if "Altes Fach" in k], [])

    def test_eigener_pfad_der_schon_fachordner_ist_bleibt(self):
        """Altbestand: `pfad` zeigt selbst auf den Fachordner (erkennbar an
        Folien/ und Uebungen/). Dessen Name gehört dem Nutzer und bleibt."""
        with tempfile.TemporaryDirectory() as d:
            dl = Path(d)
            ordner = dl / "Mein Fachordner"
            (ordner / "Folien").mkdir(parents=True)
            (ordner / "Uebungen").mkdir()
            (ordner / "Folien" / "x.pdf").write_text("x")
            cfg = self._cfg(dl, "Altes Fach", pfad=str(ordner))

            self._aufrufen(cfg, "Mathe II")

            self.assertEqual(cfg["fach"][0]["name"], "Mathe II")
            self.assertTrue((ordner / "Folien" / "x.pdf").exists())
            self.assertFalse((ordner / "Mathe II").exists())

    def test_unzulaessige_zeichen_wird_abgelehnt(self):
        """Ein '/' im Namen würde den Ordner an anderer Stelle anlegen - das
        darf nicht still passieren."""
        with tempfile.TemporaryDirectory() as d:
            dl = Path(d)
            (dl / "Fach").mkdir()
            cfg = self._cfg(dl, "Fach")

            ausgabe = self._aufrufen(cfg, "Teil/Teil")

            self.assertEqual(cfg["fach"][0]["name"], "Fach", "Name muss unverändert bleiben")
            self.assertIn("Unzulässige Zeichen", ausgabe)

    def test_zielpfade_folgen_dem_neuen_namen(self):
        """'ziel.folie' kann den Fachnamen enthalten - bliebe er stehen,
        entstünden später Ordner wie Folien/<alter Name>/."""
        with tempfile.TemporaryDirectory() as d:
            dl = Path(d)
            cfg = self._cfg(dl, "Altes Fach",
                            ziel={"folie": "Folien/Altes Fach", "uebung": "Uebungen"})

            self._aufrufen(cfg, "Mathe II")

            ziel = cfg["fach"][0]["ziel"]
            self.assertEqual(ziel["folie"], "Folien/Mathe II")
            self.assertEqual(ziel["uebung"], "Uebungen", "fremder Wert bleibt unberührt")

    def test_gleicher_name_ist_noop(self):
        with tempfile.TemporaryDirectory() as d:
            dl = Path(d)
            (dl / "Fach").mkdir()
            cfg = self._cfg(dl, "Fach")

            ausgabe = self._aufrufen(cfg, "Fach")

            self.assertIn("bereits so benannt", ausgabe)
            self.assertTrue((dl / "Fach").exists())

    def test_leerer_name_wird_abgelehnt(self):
        with tempfile.TemporaryDirectory() as d:
            dl = Path(d)
            (dl / "Fach").mkdir()
            cfg = self._cfg(dl, "Fach")

            ausgabe = self._aufrufen(cfg, "   ")

            self.assertEqual(cfg["fach"][0]["name"], "Fach")
            self.assertIn("darf nicht leer sein", ausgabe)

    def test_besitzstand_wandert_beim_umbenennen_mit(self):
        """Regression: umbenennen muss den Besitzstand mitschieben.

        Der Ordner wandert über `Path.rename`, die Cache-Schlüssel sind absolute
        Pfade. Ohne Nachziehen zeigten sie ins Leere, und dann galt jede Datei
        am neuen Ort als Nutzerdatei: `fach dateien` lieferte eine leere Liste und
        das Entfernen des Faches löschte **gar nichts** – genau das ist gemeldet
        worden. Nebenbei wäre auch das Ersetzen beim nächsten Sync ausgefallen.
        """
        with tempfile.TemporaryDirectory() as d:
            dl = Path(d)
            alt = dl / "Altes Fach"
            blatt = alt / "Folien" / "Blatt.pdf"
            blatt.parent.mkdir(parents=True)
            blatt.write_text("%PDF-1.4 inhalte")
            versions.registriere_bestand(blatt)
            cfg = self._cfg(dl, "Altes Fach")

            self._aufrufen(cfg, "Mathe II")

            neu = dl / "Mathe II" / "Folien" / "Blatt.pdf"
            self.assertTrue(neu.exists())
            self.assertIsNotNone(
                versions.holen().hole(str(neu)),
                "die verschobene Datei muss am neuen Ort als StudySync-Eigentum gelten",
            )
            self.assertEqual(
                [k for k in versions.holen().schluessel() if "Altes Fach" in k], [],
                "es darf kein Eintrag auf den alten Ordner zeigen",
            )

    def test_symlinks_werden_beim_umbenennen_nachgezogen(self):
        """Die Übersichts-Links der Altklausuren zeigen absolut – sonst tote Links."""
        with tempfile.TemporaryDirectory() as d:
            dl = Path(d)
            alt = dl / "Altes Fach"
            klausur = alt / "Altklausuren & Pruefungsmaterial" / "WiSe 2021-22" / "K.pdf"
            klausur.parent.mkdir(parents=True)
            klausur.write_text("klausur")
            uebersicht = alt / "Altklausuren & Pruefungsmaterial" / "Uebersicht"
            uebersicht.mkdir()
            (uebersicht / "K.pdf").symlink_to(klausur)
            cfg = self._cfg(dl, "Altes Fach")

            ausgabe = self._aufrufen(cfg, "Mathe II")

            link = dl / "Mathe II" / "Altklausuren & Pruefungsmaterial" / "Uebersicht" / "K.pdf"
            self.assertTrue(link.exists(), "der Link muss nach dem Umbenennen gültig sein")
            self.assertIn("Verweis", ausgabe)

    def test_umbenennen_ohne_fachordner_unter_pfad_aendert_den_besitzstand_nicht(self):
        """Liegt unter `pfad` noch kein Fachordner, gibt es nichts zu verschieben."""
        with tempfile.TemporaryDirectory() as d:
            dl = Path(d)
            alt = dl / "Altes Fach"
            blatt = alt / "Folien" / "Blatt.pdf"
            blatt.parent.mkdir(parents=True)
            blatt.write_text("x")
            versions.registriere_bestand(blatt)
            cfg = self._cfg(dl, "Altes Fach", pfad=str(dl / "eigen"))

            self._aufrufen(cfg, "Mathe II")

            self.assertIsNotNone(versions.holen().hole(str(blatt)),
                                 "der Ordner blieb stehen, also bleibt der Eintrag")


class MedienFruehausstiegTest(unittest.TestCase):
    """Regression: run.download_one() darf Medien nicht erst herunterladen.

    Der eigentliche Fehler war nicht die Erkennung, sondern die Reihenfolge:
    der Skip stand hinter get_pdf(). Damit wurde jedes Video vollständig
    übertragen – bei jedem Sync erneut, weil der "vorhanden"-Check an `sfx`
    hängt und mp4 keins hat.
    """

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.ziel = Path(self.tmp.name) / "downloads"

    def tearDown(self):
        self.tmp.cleanup()

    def _opener(self, body_len, ctype, disp):
        """Opener, der jeden GET mitzählt und die übertragene Menge zählt."""
        self.gets = 0
        self.gelesen = 0
        ziel = self

        class Resp:
            def __init__(self):
                self.rest = body_len

            def __enter__(self):
                return self

            def __exit__(self, *a):
                return False

            def read(self, n=-1):
                menge = self.rest if n is None or n < 0 else min(n, self.rest)
                self.rest -= menge
                ziel.gelesen += menge
                return b"X" * menge

            @property
            def headers(self):
                m = Message()
                m["Content-Type"] = ctype
                m["Content-Length"] = str(body_len)
                m["Content-Disposition"] = disp
                return m

            status = 200

        class Opener:
            def open(inner, req, timeout=None):
                if getattr(req, "method", None) == "HEAD":
                    return Resp()
                ziel.gets += 1
                return Resp()

        return Opener()

    def _sync(self, name, body_len, ctype, disp):
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            run.download_one(self._opener(body_len, ctype, disp),
                             "https://ilias/f", name, self.ziel / name)
        return buf.getvalue()

    def test_video_wird_nicht_heruntergeladen(self):
        out = self._sync("VL01.mp4", 300_000_000, "video/mp4",
                         'attachment; filename="VL01.mp4"')
        self.assertEqual(self.gets, 0, "Video wurde heruntergeladen – genau der Bug")
        self.assertEqual(self.gelesen, 0)
        self.assertIn("Mediendatei", out)
        self.assertIn("286 MB", out)  # Größe aus dem HEAD, ohne Download

    def test_audio_wird_nicht_heruntergeladen(self):
        self._sync("A1.mp3", 60_000_000, "audio/mpeg", 'attachment; filename="A1.mp3"')
        self.assertEqual(self.gets, 0)

    def test_mediendatei_ohne_endung_wird_nicht_heruntergeladen(self):
        out = self._sync("datei", 200_000_000, "video/mp4", "")
        self.assertEqual(self.gets, 0)
        self.assertIn("Mediendatei", out)

    def test_video_ohne_content_type_ueber_endung_erkannt(self):
        self._sync("VL02.mp4", 90_000_000, "", "")
        self.assertEqual(self.gets, 0)

    def test_landauflos_eine_grosse_unbekannte_endung_wird_heruntergeladen(self):
        """Ohne Medienhinweis wird weiter geladen – Magic-Bytes bleiben möglich."""
        self._sync("paket.bin", 1024, "application/octet-stream", "")
        self.assertEqual(self.gets, 1)

    def test_content_length_aus_head_meta(self):
        self.assertEqual(run._content_length("video/mp4;12345;inline"), 12345)
        self.assertEqual(run._content_length(";4096;"), 4096)
        self.assertEqual(run._content_length("video/mp4"), 0)
        self.assertEqual(run._content_length("video/mp4;keine-zahl;"), 0)
        self.assertEqual(run._content_length(""), 0)


class SetPfadTest(unittest.TestCase):
    """`fach set-pfad` soll den vorhandenen Ordner mitnehmen.

    Sonst lädt die App nach dem Wechsel alles ein zweites Mal in den neuen
    Ordner, und der alte steht als Kopie herum – bei einem Fach mit mehreren
    GB Altklausuren ein sehr ärgerlicher Fehler.

    Die Sonderfälle, die hier wirklich zählen:
    * belegter Zielordner -> **nichts** tun, auch die Konfiguration nicht
      anfassen (sonst zeigt sie ins Leere);
    * Fehler beim Verschieben -> dito;
    * Zurücksetzen -> der Ordner wandert zurück nach downloads/<Fachname>.
    """

    def setUp(self):
        self.orig_load = cfgmod.load_config
        self.cfg = {}

    def tearDown(self):
        cfgmod.load_config = self.orig_load

    def _cfg(self, dl: Path, name: str, pfad=None) -> dict:
        fach = {"id": 1, "name": name, "quelle": "ilias"}
        if pfad is not None:
            fach["pfad"] = str(pfad)
        self.cfg = {"download_dir": str(dl), "fach": [fach]}
        cfgmod.load_config = lambda: self.cfg
        return self.cfg

    def _fachordner(self, dl: Path, name: str = "Mathe II") -> Path:
        """Legt einen Fachordner an, wie ihn der Sorter anlegt.

        Beide Sortierordner sind wichtig: `ist_fachordner` erkennt einen
        bestehenden Fachordner daran. Ein Fixture mit nur `Folien/` wäre ein
        Ordner, in den der Sync noch nie gelaufen ist.
        """
        ordner = dl / name
        (ordner / "Folien").mkdir(parents=True)
        (ordner / "Uebungen").mkdir()
        (ordner / "Folien" / "w1.pdf").write_text("a")
        return ordner

    def _aufrufen(self, pfad, ohne_ordner=False):
        args = argparse.Namespace(
            fach_cmd="set-pfad", id=1, name=None, pfad=pfad, ohne_ordner=ohne_ordner
        )
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            run.cmd_fach(args)
        return buf.getvalue()

    def test_ordner_wandert_mit(self):
        with tempfile.TemporaryDirectory() as d:
            dl = Path(d)
            alt = self._fachordner(dl)
            self._cfg(dl, "Mathe II")
            # Gewaehlt wird der uebergeordnete Ordner, gespeichert wird er
            # genau so – und der Fachordner heisst darin wie das Fach. Wer
            # "Desktop" waehlt, bekommt "Desktop/Mathe II/".
            eltern = dl / "externe"

            ausgabe = self._aufrufen(str(eltern))

            ordner = eltern / "Mathe II"
            assert "Ordner verschoben" in ausgabe
            assert (ordner / "Folien" / "w1.pdf").read_text() == "a"
            assert not alt.exists()
            assert self.cfg["fach"][0]["pfad"] == str(eltern)

    def test_belegter_zielordner_aendert_auch_die_konfiguration_nicht(self):
        """Der wichtigste Test: bei Kollision bleibt alles wie vorher.

        Wäre die Konfiguration trotzdem umgeschrieben, läde der nächste Sync in
        einen leeren Ordner – und der alte stünde als Kopie zurück, ohne dass
        irgendjemand etwas gemerkt hätte.
        """
        with tempfile.TemporaryDirectory() as d:
            dl = Path(d)
            alt = self._fachordner(dl)
            self._cfg(dl, "Mathe II")
            # Belegt ist der *Fachordner* am neuen Ort: ../Uni/Mathe II gibt
            # es schon und enthaelt etwas. Genau der Fall, bei dem vorher die
            # Konfiguration trotzdem mitgeschrieben worden waere.
            neu = dl / "Uni" / "Mathe II"
            neu.mkdir(parents=True)
            (neu / "fremd.txt").write_text("wichtig")

            ausgabe = self._aufrufen(str(neu.parent))

            assert "nicht leer" in ausgabe
            assert "behält seinen bisherigen Zielordner" in ausgabe
            assert self.cfg["fach"][0].get("pfad") is None
            assert (alt / "Folien" / "w1.pdf").exists()
            assert (neu / "fremd.txt").read_text() == "wichtig"

    def test_zuruecksetzen_holt_den_ordner_zurueck(self):
        """Zurücksetzen heißt: zurück nach downloads/<Fachname> – samt Ordner."""
        with tempfile.TemporaryDirectory() as d:
            dl = Path(d)
            # Bestand aus einem älteren Stand: der eingetragene Pfad ist hier
            # selbst der Fachordner, ohne den Fachnamen als Unterordner.
            extern = self._fachordner(dl / "extern")
            self._cfg(dl, "Mathe II", pfad=extern)
            erwartet = dl / "Mathe II"

            ausgabe = self._aufrufen("")

            assert "Ordner verschoben" in ausgabe
            assert (erwartet / "Folien" / "w1.pdf").read_text() == "a"
            assert not extern.exists()
            assert "pfad" not in self.cfg["fach"][0]

    def test_ohne_ordner_lasst_die_dateien_stehen(self):
        """Der Weg aus dem Rückfrage-Dialog: nur der Pfad wird eingetragen."""
        with tempfile.TemporaryDirectory() as d:
            dl = Path(d)
            alt = self._fachordner(dl)
            self._cfg(dl, "Mathe II")
            neu = dl / "Uni"

            ausgabe = self._aufrufen(str(neu), ohne_ordner=True)

            assert "Ordner verschoben" not in ausgabe
            assert self.cfg["fach"][0]["pfad"] == str(neu)
            assert (alt / "Folien" / "w1.pdf").exists()
            assert not neu.exists()

    def test_ohne_vorhandenen_ordner_wird_trotzdem_gesetzt(self):
        """Noch nie synchronisiert: es gibt nichts zu tragen, das Ziel gilt."""
        with tempfile.TemporaryDirectory() as d:
            dl = Path(d)
            self._cfg(dl, "Mathe II")
            neu = dl / "Uni"

            ausgabe = self._aufrufen(str(neu))

            assert "nichts zu verschieben" in ausgabe
            assert self.cfg["fach"][0]["pfad"] == str(neu)

    def test_auf_denselben_pfad_wird_nichts_gemacht(self):
        with tempfile.TemporaryDirectory() as d:
            dl = Path(d)
            ziel = dl / "Uni"
            (ziel / "Folien").mkdir(parents=True)
            (ziel / "Uebungen").mkdir()
            self._cfg(dl, "Mathe II", pfad=ziel)

            ausgabe = self._aufrufen(str(ziel))

            assert "Ordner verschoben" not in ausgabe
            assert (ziel / "Folien").is_dir()
            assert self.cfg["fach"][0]["pfad"] == str(ziel)

    def test_fehler_bei_dem_verschieben_aendert_nichts(self):
        with tempfile.TemporaryDirectory() as d:
            dl = Path(d)
            alt = self._fachordner(dl)
            self._cfg(dl, "Mathe II")
            orig = organize.shutil.move
            organize.shutil.move = lambda *a, **k: (_ for _ in ()).throw(OSError("Read-only"))
            try:
                ausgabe = self._aufrufen(str(dl / "Uni"))
            finally:
                organize.shutil.move = orig

            assert "Read-only" in ausgabe
            assert self.cfg["fach"][0].get("pfad") is None
            assert alt.is_dir()


# --- Der gemeldete Fall: Desktop als Speicherort ----------------------------
#
# Ein normaler Nutzerordner ist nie leer. Wäre der gewählte Ordner selbst der
# Fachordner, wäre jeder Speicherortwechsel unbrauchbar: „Desktop“ ist voll,
# also würde nichts passieren, und `Folien/`, `Uebungen/` lägen direkt neben
# den privaten Dateien.


def test_desktop_als_speicherort_funktioniert_trotz_fremder_dateien(tmp_path):
    dl = tmp_path / "downloads"
    alt = dl / "Mathe II"
    (alt / "Folien").mkdir(parents=True)
    (alt / "Uebungen").mkdir()
    (alt / "Folien" / "w1.pdf").write_text("a")
    desktop = tmp_path / "Desktop"
    desktop.mkdir()
    (desktop / "Pasted 2026-09-23.txt").write_text("privat")

    cfg = {"download_dir": str(dl), "fach": [{"id": 1, "name": "Mathe II", "quelle": "ilias"}]}
    orig = cfgmod.load_config
    cfgmod.load_config = lambda: cfg
    try:
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            run.cmd_fach(argparse.Namespace(
                fach_cmd="set-pfad", id=1, name=None,
                pfad=str(desktop), ohne_ordner=False))
        ausgabe = buf.getvalue()
    finally:
        cfgmod.load_config = orig

    # Der Fachordner ist Desktop/Mathe II – und der Desktop selbst bleibt, wie
    # er war: seine privaten Dateien liegen unangetastet daneben.
    assert "Ordner verschoben" in ausgabe
    assert (desktop / "Mathe II" / "Folien" / "w1.pdf").read_text() == "a"
    assert not alt.exists()
    assert not (desktop / "Folien").exists()
    assert (desktop / "Pasted 2026-09-23.txt").read_text() == "privat"
    assert cfg["fach"][0]["pfad"] == str(desktop)


def test_gleichnamiger_fachordner_unter_dem_gewahlten_ordner_kollidiert(tmp_path):
    """`Desktop/Mathe II` gibt es schon und ist nicht leer -> nichts tun."""
    dl = tmp_path / "downloads"
    alt = dl / "Mathe II"
    (alt / "Folien").mkdir(parents=True)
    (alt / "Uebungen").mkdir()
    (alt / "Folien" / "w1.pdf").write_text("a")
    desktop = tmp_path / "Desktop"
    (desktop / "Mathe II").mkdir(parents=True)
    (desktop / "Mathe II" / "fremd.txt").write_text("wichtig")

    cfg = {"download_dir": str(dl), "fach": [{"id": 1, "name": "Mathe II", "quelle": "ilias"}]}
    orig = cfgmod.load_config
    cfgmod.load_config = lambda: cfg
    try:
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            run.cmd_fach(argparse.Namespace(
                fach_cmd="set-pfad", id=1, name=None,
                pfad=str(desktop), ohne_ordner=False))
        ausgabe = buf.getvalue()
    finally:
        cfgmod.load_config = orig

    assert "nicht leer" in ausgabe
    assert "behält seinen bisherigen Zielordner" in ausgabe
    assert "pfad" not in cfg["fach"][0]
    assert (alt / "Folien" / "w1.pdf").exists()
    assert (desktop / "Mathe II" / "fremd.txt").read_text() == "wichtig"


def test_leerer_gleichnamiger_ordner_darf_belegt_werden(tmp_path):
    """`Desktop/Mathe II` existiert, ist aber leer: unkritisch, also okay."""
    dl = tmp_path / "downloads"
    alt = dl / "Mathe II"
    (alt / "Folien").mkdir(parents=True)
    (alt / "Uebungen").mkdir()
    (alt / "Folien" / "w1.pdf").write_text("a")
    (tmp_path / "Desktop" / "Mathe II").mkdir(parents=True)

    cfg = {"download_dir": str(dl), "fach": [{"id": 1, "name": "Mathe II", "quelle": "ilias"}]}
    orig = cfgmod.load_config
    cfgmod.load_config = lambda: cfg
    try:
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            run.cmd_fach(argparse.Namespace(
                fach_cmd="set-pfad", id=1, name=None,
                pfad=str(tmp_path / "Desktop"), ohne_ordner=False))
        ausgabe = buf.getvalue()
    finally:
        cfgmod.load_config = orig

    assert "Ordner verschoben" in ausgabe
    assert (tmp_path / "Desktop" / "Mathe II" / "Folien" / "w1.pdf").read_text() == "a"
    assert not alt.exists()


def test_wechsel_von_altem_pfad_auf_neuen_verschiebt_richtig(tmp_path):
    """Bestand mit eingetragenem Pfad -> neuer Speicherort.

    Deckt ab, dass beim *alten* Pfad die Rückwärtskompatibilität greift (er ist
    selbst der Fachordner) und beim *neuen* die Unterordner-Regel.
    """
    dl = tmp_path / "downloads"
    alt = dl / "extern" / "Mathe II"
    (alt / "Folien").mkdir(parents=True)
    (alt / "Uebungen").mkdir()
    (alt / "Folien" / "w1.pdf").write_text("a")
    neu = tmp_path / "Dokumente"

    cfg = {"download_dir": str(dl),
           "fach": [{"id": 1, "name": "Mathe II", "quelle": "ilias", "pfad": str(alt)}]}
    orig = cfgmod.load_config
    cfgmod.load_config = lambda: cfg
    try:
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            run.cmd_fach(argparse.Namespace(
                fach_cmd="set-pfad", id=1, name=None,
                pfad=str(neu), ohne_ordner=False))
        ausgabe = buf.getvalue()
    finally:
        cfgmod.load_config = orig

    assert "Ordner verschoben" in ausgabe
    assert (neu / "Mathe II" / "Folien" / "w1.pdf").read_text() == "a"
    assert not alt.exists()
    assert cfg["fach"][0]["pfad"] == str(neu)


def test_fach_add_mit_pfad_trägt_direkt_ein(tmp_path):
    """`fach add --pfad` legt den Speicherort beim Anlegen fest.

    Bewusst **kein** Verschieben: ein frisches Fach hat noch keinen Ordner,
    und der entsteht erst beim ersten Sync. Ohne `--pfad` darf auch kein
    Schlüssel entstehen – der Standardpfad ist keine Ausnahme.
    """
    cfg = {"download_dir": str(tmp_path / "downloads"), "fach": []}
    orig = cfgmod.load_config
    cfgmod.load_config = lambda: cfg
    try:
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            run.cmd_fach(argparse.Namespace(
                fach_cmd="add", quelle="ilias", ohne_erkennung=False,
                id=None, kurs="4711", name="Mathe II", link=None,
                feld=[], pfad=str(tmp_path / "Studium")))
        ausgabe = buf.getvalue()

        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            run.cmd_fach(argparse.Namespace(
                fach_cmd="add", quelle="ilias", ohne_erkennung=False,
                id=None, kurs="4712", name="Rechner", link=None,
                feld=[], pfad=None))
    finally:
        cfgmod.load_config = orig

    assert "Ziel:" in ausgabe
    assert cfg["fach"][0]["pfad"] == str(tmp_path / "Studium")
    assert "pfad" not in cfg["fach"][1]
    # Nichts angelegt, nichts verschoben – der Ordner kommt vom Sync.
    assert not (tmp_path / "Studium").exists()


def test_fach_add_behaelt_die_leere_abgabe(tmp_path):
    """Ein neues Fach hat keine Abgabe – und behält das auch.

    Die Vervollständigung für Altbestand darf hier nicht nachhelfen: sie sollt
    nur Fächer füllen, deren `abgaben`-Schlüssel vor der Umstellung noch
    fehlte. Sonst stünde unmittelbar nach dem Anlegen ILIAS als Abgabe-Ort
    da, ohne dass jemand es gewählt hätte – und die Regeln-Karte zeigte
    „kein Abgabe-Ort", während der Abgabe-Reiter ILIAS zeigte.
    """
    cfg = {"download_dir": str(tmp_path / "downloads"), "fach": []}
    orig = cfgmod.load_config
    cfgmod.load_config = lambda: cfg
    try:
        with contextlib.redirect_stdout(io.StringIO()):
            run.cmd_fach(argparse.Namespace(
                fach_cmd="add", quelle="ilias", ohne_erkennung=False,
                id=None, kurs="4711", name="Mathe II", link=None,
                feld=[], pfad=None, keine_endungen=True))
    finally:
        cfgmod.load_config = orig

    fach = cfg["fach"][0]
    assert fach["abgaben"] == []

    # Der Lauf, den jeder Fach-Befehl am Anfang auslöst, bleibt ohne Änderung.
    assert run._abgabe_orte_vervollstaendigen(cfgmod, cfg) is False
    assert fach["abgaben"] == []


class QuellenBindungenTest(unittest.TestCase):
    """Die Kommandos, mit denen die Oberfläche Quellen und Abgabe-Ort pflegt."""

    def setUp(self):
        self.orig = cfgmod.load_config
        self.orig_save = cfgmod.save_config
        self.cfg = {"download_dir": "downloads", "fach": [], "kurse": []}
        cfgmod.load_config = lambda: self.cfg
        self.gespeichert = []
        cfgmod.save_config = lambda cfg: self.gespeichert.append(json.dumps(cfg))
        self.addCleanup(setattr, cfgmod, "load_config", self.orig)
        # save_config ebenfalls zurückgeben – sonst schreibt der nächste Test
        # in diese Liste statt in die Datei und gilt als erfolgreich.
        self.addCleanup(setattr, cfgmod, "save_config", self.orig_save)

    def _args(self, **kwargs):
        basis = dict(ohne_erkennung=False, id=None, kurs=None, link=None,
                     feld=[], pfad=None, name=None, quelle="auto", json=False,
                     bindung=None, keine=False, abgabe=False, standard=False,
                     endungen=None, ausschluss_stichworte=None, kurs_id=None)
        basis.update(kwargs)
        return argparse.Namespace(fach_cmd="quelle-hinzu", **basis)

    def _fach(self, *quellen):
        """Legt das Fach an und hängt jede gewünschte Bindung daran."""
        fach, _ = cfgmod.add_fach(self.cfg, 4711, "Mathe", quelle=quellen[0]["quelle"])
        # Altbestand spielen: so sah ein Fach vor den Abgabe-Möglichkeiten aus.
        # `add_fach` schreibt heute einen leeren `abgaben`-Schlüssel (frisch
        # angelegt = noch keine Abgabe gewählt) – und genau der Schlüssel
        # hält die Vervollständigung an, weil sie nur Altbestand migriert.
        fach.pop("abgaben", None)
        for i, q in enumerate(quellen):
            daten = {k: v for k, v in q.items() if k != "quelle"}
            # Die erste Bindung legt add_fach an – sie wird nur ergänzt.
            if i == 0:
                cfgmod.set_quelle_bindung(fach, q["quelle"], daten)
            else:
                cfgmod.add_quelle_bindung(fach, q["quelle"], daten)
        # Der Abgabe-Ort wird beim Anlegen vervollständigt – sonst wäre in
        # jedem Test schon der erste Fach-Befehl ein Schreibvorgang und
        # "nichts gespeichert" prüfte nichts mehr.
        if run._abgabe_orte_vervollstaendigen(cfgmod, self.cfg):
            cfgmod.save_config(self.cfg)
        self.gespeichert.clear()
        return fach

    def _fuehre(self, args) -> str:
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            run.cmd_fach(args)
        return buf.getvalue()

    # --- Quelle anhängen / abhängen ---

    def test_quelle_hinzu_haengt_zweite_quelle_an(self):
        self._fach({"quelle": "ilias", "kurs_id": 4711},
                   {"quelle": "web", "link": "https://web.example/a"})
        ausgabe = self._fuehre(self._args(id=4711, quelle="html",
                                          link="https://web.example/b"))
        fach = self.cfg["fach"][0]
        self.assertIn("hinzugefügt", ausgabe)
        self.assertEqual(len(fach["quellen"]), 3)
        self.assertEqual(cfgmod.quelle_bindung_id(fach, fach["quellen"][2]), "2")
        self.assertTrue(self.gespeichert)

    def test_quelle_hinzu_aendert_den_ilias_kurs_statt_zu_verdoppeln(self):
        """Der Abgabe-Kurs ist der Quellkurs – zwei ILIAS-Kurse an einem Fach
        wären eine Frage ohne Antwort. Ein erneuter ILIAS-Aufruf schreibt
        deshalb in die vorhandene Bindung."""
        self._fach({"quelle": "ilias", "kurs_id": 4711})
        ausgabe = self._fuehre(self._args(id=4711, quelle="ilias", kurs_id=4712))
        quellen = self.cfg["fach"][0]["quellen"]
        self.assertIn("aktualisiert", ausgabe)
        self.assertEqual([q["kurs_id"] for q in quellen], [4712])
        self.assertTrue(self.gespeichert)

    def test_neuer_ilias_kurs_zieht_den_abgabe_ort_nach(self):
        """Wechselt die Material-Quelle den Kurs, muss der Abgabe-Ort
        mitziehen – sonst zeigt er auf einen Kurs, aus dem nichts mehr geladen
        wird."""
        self._fach({"quelle": "ilias", "kurs_id": 4711})
        self._fuehre(self._args(id=4711, quelle="ilias", kurs_id=4712))
        fach = self.cfg["fach"][0]
        self.assertEqual(fach["quellen"][0]["kurs_id"], 4712)
        self.assertEqual(fach["abgaben"][0]["kurs_id"], 4712)

    def test_abgabe_ort_ohne_ilias_quelle_wird_abgelehnt(self):
        """Ein ILIAS-Abgabe-Ort ohne ILIAS-Material-Quelle hätte keinen Kurs.
        Abgelehnt wird, statt einen Kurs zu erfinden."""
        self._fach({"quelle": "html", "link": "https://web.example/a"})
        ausgabe = self._fuehre(argparse.Namespace(
            fach_cmd="abgabe-hinzu", id=4711, name=None, plattform="ilias",
            kurs_id=None, link=None))
        self.assertIn("ILIAS-Material-Quelle", ausgabe)
        self.assertEqual(self.cfg["fach"][0].get("abgaben"), None)

    def test_abgabe_ort_zweimal_gewahlt_bleibt_einer(self):
        """Der Knopf im Oberflaechen-Alt holte die gleiche Bindung zweimal
        heraus. Dieselbe Moeglichkeit darf die Liste nicht vergroessern."""
        self._fach({"quelle": "ilias", "kurs_id": 4711})
        fach = self.cfg["fach"][0]
        kennung = cfgmod.quelle_bindung_id(fach, fach["quellen"][0])
        for _ in range(3):
            self._fuehre(argparse.Namespace(
                fach_cmd="abgabe-hinzu", id=4711, name=None, plattform="ilias",
                kurs_id=None, link=None, quelle_binding=kennung, feld=[], aktiv=True))
        self.assertEqual(len(self.cfg["fach"][0]["abgaben"]), 1)
        self.assertEqual(self.cfg["fach"][0]["abgaben"][0]["quelle_bindung"], kennung)
        self.assertTrue(self.cfg["fach"][0]["abgaben"][0]["aktiv"])

    def test_abgabe_ort_nimmt_zusatzfelder_entgegen(self):
        """Felder einer Plattform kommen als --feld typ=wert; sie werden
        unveraendert abgelegt, ohne dass das CLI sie erfindet."""
        self._fach({"quelle": "ilias", "kurs_id": 4711})
        self._fuehre(argparse.Namespace(
            fach_cmd="abgabe-hinzu", id=4711, name=None, plattform="ilias",
            kurs_id=None, link=None, quelle_binding=None, feld=["pfad=/moodle/"],
            aktiv=True))
        self.assertEqual(self.cfg["fach"][0]["abgaben"][0]["felder"],
                         {"pfad": "/moodle/"})

    def test_verwaiste_und_doppelte_abgabe_orte_werden_aufgeraeumt(self):
        """Altbestand: Abgabe-Ort ohne Herkunft auf einem Kurs, den das Fach
        gar nicht laedt, und dreifach derselbe darauf. Nach der Umstellung
        bleibt einer, und zwar auf dem Kurs der Material-Quelle."""
        fach, _ = cfgmod.add_fach(self.cfg, 4711, "Mathe", quelle="ilias")
        cfgmod.set_quelle_bindung(fach, "ilias", {"kurs_id": 4711})
        fach["abgaben"] = [
            {"id": "0", "abgabe": "ilias", "kurs_id": 123, "aktiv": True},
            {"id": "1", "abgabe": "ilias", "kurs_id": 4711},
            {"id": "2", "abgabe": "ilias", "kurs_id": 4711},
            {"id": "3", "abgabe": "ilias", "kurs_id": 4711},
        ]
        kennung = cfgmod.quelle_bindung_id(fach, fach["quellen"][0])
        self.assertTrue(run._abgabe_orte_vervollstaendigen(cfgmod, self.cfg))
        ziele = self.cfg["fach"][0]["abgaben"]
        self.assertEqual(len(ziele), 1)
        self.assertEqual(ziele[0]["kurs_id"], 4711)
        self.assertEqual(ziele[0]["quelle_bindung"], kennung)
        self.assertTrue(ziele[0]["aktiv"], "aktiv wandert auf den, der es traegt")
        # Ein zweiter Durchlauf darf daran nichts mehr aendern.
        self.assertFalse(run._abgabe_orte_vervollstaendigen(cfgmod, self.cfg))

    def test_echte_abgabe_orte_bei_zwei_ilias_quellen_bleiben_stehen(self):
        """Altbestand mit zwei ILIAS-Quellen: verschiedene Kurse sind zwei
        verschiedene Moeglichkeiten. Das Aufraeumen darf sie nicht
        zusammenlegen – auch nicht rueckwirkend."""
        fach, _ = cfgmod.add_fach(self.cfg, 4711, "Mathe", quelle="ilias")
        # Der zweite Kurs steht nur in der Datei – neue Bindungen lässt die
        # Regel nicht mehr zu, dieser Altbestand aber muss lesbar bleiben.
        cfgmod.set_quelle_bindung(fach, "ilias", {"kurs_id": 4711})
        fach["quellen"].append({"quelle": "ilias", "kennung": "1",
                                "kurs_id": 4712})
        fach["abgaben"] = [
            {"id": "0", "abgabe": "ilias", "kurs_id": 4711, "aktiv": True},
            {"id": "1", "abgabe": "ilias", "kurs_id": 4712},
        ]
        run._abgabe_orte_vervollstaendigen(cfgmod, self.cfg)
        ziele = self.cfg["fach"][0]["abgaben"]
        self.assertEqual([z["kurs_id"] for z in ziele], [4711, 4712])
        self.assertEqual([z["quelle_bindung"] for z in ziele], ["0", "1"])
        self.assertTrue(ziele[0]["aktiv"])

    def test_quelle_hinzu_nimmt_die_regeln_mit(self):
        self._fach({"quelle": "ilias", "kurs_id": 4711})
        self._fuehre(self._args(id=4711, quelle="web", link="https://cloud.org/s/tok",
                                endungen="PDF,.png", ausschluss_stichworte="loesung"))
        regeln = self.cfg["fach"][0]["quellen"][1]["regeln"]
        self.assertEqual(regeln["endungen"], [".pdf", ".png"])
        self.assertEqual(regeln["ausschluss_stichworte"], ["loesung"])

    def test_letzte_quelle_laesst_sich_nicht_entfernen(self):
        self._fach({"quelle": "ilias", "kurs_id": 4711})
        ausgabe = self._fuehre(argparse.Namespace(
            fach_cmd="quelle-weg", id=4711, name=None, bindung="0"))
        self.assertIn("letzte Quelle", ausgabe)
        self.assertEqual(len(self.cfg["fach"][0]["quellen"]), 1)

    def test_quelle_weg_nimmt_nur_die_gewahlte_bindung(self):
        fach = self._fach({"quelle": "ilias", "kurs_id": 4711},
                          {"quelle": "web", "link": "https://web.example/a"})
        self._fuehre(argparse.Namespace(fach_cmd="quelle-weg", id=4711,
                                        name=None, bindung="0"))
        rest = self.cfg["fach"][0]["quellen"]
        self.assertEqual([q.get("kurs_id") for q in rest], [None])
        self.assertEqual(rest[0]["link"], "https://web.example/a")

    def test_unbekannte_bindung_wird_nicht_erfunden(self):
        self._fach({"quelle": "ilias", "kurs_id": 4711})
        ausgabe = self._fuehre(argparse.Namespace(fach_cmd="quelle-weg", id=4711,
                                                  name=None, bindung="7"))
        self.assertIn("Keine Quelle", ausgabe)
        self.assertFalse(self.gespeichert)

    # --- Reihenfolge ---

    def _ordne(self, reihenfolge):
        return self._fuehre(argparse.Namespace(
            fach_cmd="quellen-ordnen", id=4711, name=None, reihenfolge=reihenfolge))

    def test_quellen_ordnen_aendert_die_reihenfolge(self):
        self._fach({"quelle": "ilias", "kurs_id": 4711},
                   {"quelle": "web", "link": "https://web.example/a"},
                   {"quelle": "web", "link": "https://web.example/b"})
        ausgabe = self._ordne("2,0,1")
        quellen = self.cfg["fach"][0]["quellen"]
        self.assertIn("Reihenfolge", ausgabe)
        # "2,0,1" heißt: die Bindung mit Kennung 2 zuerst, nicht die dritte
        # Quelle der Liste. Genau so, wie die Oberfläche die Kennungen schickt.
        self.assertEqual([q.get("kurs_id") or q.get("link") for q in quellen],
                         ["https://web.example/b", 4711, "https://web.example/a"])

    def test_quellen_ordnen_behaelt_die_regeln_einer_bindung(self):
        """Das Ordnen ist eine Listen-Operation. Würde es die Bindungen neu
        anlegen, verlören Endungen und Stichworte ihren Platz."""
        self._fach({"quelle": "ilias", "kurs_id": 4711,
                    "regeln": {"endungen": [".pdf"]}, "abgabe": True},
                   {"quelle": "web", "link": "https://web.example/a",
                    "regeln": {"ausschluss_stichworte": ["loesung"]}})
        self._ordne("1,0")
        quellen = self.cfg["fach"][0]["quellen"]
        self.assertEqual(quellen[0]["regeln"], {"ausschluss_stichworte": ["loesung"]})
        self.assertEqual(quellen[1]["regeln"], {"endungen": [".pdf"]})
        self.assertTrue(quellen[1]["abgabe"])

    def test_quellen_ordnen_lehnt_unvollstaendige_liste_ab(self):
        self._fach({"quelle": "ilias", "kurs_id": 4711},
                   {"quelle": "web", "link": "https://web.example/a"})
        ausgabe = self._ordne("0")
        self.assertIn("nichts geändert", ausgabe)
        self.assertFalse(self.gespeichert)
        self.assertEqual(len(self.cfg["fach"][0]["quellen"]), 2)

    def test_quellen_ordnen_lehnt_doppelte_und_fremde_kennung_ab(self):
        self._fach({"quelle": "ilias", "kurs_id": 4711},
                   {"quelle": "web", "link": "https://web.example/a"})
        self.assertIn("nur einmal", self._ordne("0,0"))
        self.assertIn("Unbekannte Kennung", self._ordne("0,9"))
        self.assertFalse(self.gespeichert)

    def test_quellen_ordnen_behaelt_die_kennung_einer_bindung(self):
        """Die Kennung ist das, was die Oberfläche speichert. Verschiebt sich
        sie mit, zeigt der nächste Klick auf einen Abgabe-Chip den Nachbarn."""
        self._fach({"quelle": "ilias", "kurs_id": 4711},
                   {"quelle": "web", "link": "https://web.example/a"})
        vorher = {q.get("link") or q.get("kurs_id"): cfgmod.quelle_bindung_id(self.cfg["fach"][0], q)
                  for q in cfgmod.fach_quellen(self.cfg["fach"][0])}
        self._ordne("1,0")
        nachher = {q.get("link") or q.get("kurs_id"): cfgmod.quelle_bindung_id(self.cfg["fach"][0], q)
                   for q in cfgmod.fach_quellen(self.cfg["fach"][0])}
        self.assertEqual(vorher, nachher)
        self.assertEqual(len(set(nachher.values())), 2)

    def test_neue_bindung_bekommt_eine_freie_kennung(self):
        """Ein Löschen und wieder Anlegen darf keine Kennung doppelt vergeben –
        sonst zeigte der Abgabe-Chip auf eine Quelle, die es nicht mehr gibt."""
        self._fach({"quelle": "ilias", "kurs_id": 4711},
                   {"quelle": "web", "link": "https://web.example/a"},
                   {"quelle": "web", "link": "https://web.example/b"})
        self._fuehre(argparse.Namespace(fach_cmd="quelle-weg", id=4711, name=None,
                                        bindung="1"))
        # "html" ist die generische Website-Quelle: ein Nextcloud-Link würde
        # hier bewusst abgelehnt (das prüft _quelle_und_kurs) und es würde nichts
        # zum Prüfen geben.
        self._fuehre(self._args(id=4711, quelle="html", link="https://web.example/c"))
        kennungen = [cfgmod.quelle_bindung_id(self.cfg["fach"][0], q)
                     for q in cfgmod.fach_quellen(self.cfg["fach"][0])]
        self.assertEqual(sorted(kennungen), ["0", "2", "3"])
        self.assertEqual(len(set(kennungen)), 3)

    # --- Abgabe-Ort wird vervollständigt ---

    def test_fach_ohne_abgabe_markierung_bekommt_ilias_als_abgabe_ort(self):
        """Ein Fach aus der Zeit vor den mehreren Quellen hatte implizit seine
        einzige Quelle als Abgabe-Ort. Ohne das Nachziehen hätte es einen
        Abgabe-Reiter ohne Funktion."""
        self._fach({"quelle": "ilias", "kurs_id": 4711})
        self._fuehre(argparse.Namespace(
            fach_cmd="quellen", id=4711, name=None, json=False))
        self.assertTrue(self.cfg["fach"][0]["quellen"][0].get("abgabe"))

    def test_quelle_ohne_abgabe_plattform_bekommt_keine_markierung(self):
        self._fach({"quelle": "web", "link": "https://web.example/a"})
        self._fuehre(argparse.Namespace(
            fach_cmd="quellen", id=4711, name=None, json=False))
        self.assertNotIn("abgabe", self.cfg["fach"][0]["quellen"][0])

    def test_ausdrueckliches_kein_abgabe_ort_bleibt_stehen(self):
        """Wer im Reiter „Kein Abgabe-Ort" wählt, meint das – der nächste
        Fach-Beflag darf es nicht wieder umdrehen."""
        self._fach({"quelle": "ilias", "kurs_id": 4711})
        self._fuehre(argparse.Namespace(fach_cmd="set-abgabe", id=4711, name=None,
                                        bindung=None, keine=True))
        self.gespeichert.clear()
        self._fuehre(argparse.Namespace(
            fach_cmd="quellen", id=4711, name=None, json=False))
        self.assertNotIn("abgabe", self.cfg["fach"][0]["quellen"][0])
        self.assertFalse(self.gespeichert)

    def test_neue_abgabe_quelle_hebt_die_ablehnung_auf(self):
        self._fach({"quelle": "web", "link": "https://web.example/a"})
        self._fuehre(argparse.Namespace(fach_cmd="set-abgabe", id=4711, name=None,
                                        bindung=None, keine=True))
        self._fuehre(self._args(id=4711, quelle="ilias", kurs_id=4711, abgabe=True))
        fach = self.cfg["fach"][0]
        self.assertTrue(fach["quellen"][1].get("abgabe"))
        self.assertNotIn("abgabe_aus", fach)

    # --- Abgabe-Ort ---

    def test_set_abgabe_markiert_genau_eine_bindung(self):
        """Übergang für bereits gespeicherte Fächer mit zwei ILIAS-Quellen.

        Solche Konfigurationen gibt es von früher; neue kann man nicht mehr
        anlegen. Die Kennungen meinen hier Quellen-Bindungen, also wandert
        `abgabe` auf genau eine davon.
        """
        self.cfg["fach"] = [{"id": 4711, "name": "Mathe", "quellen": [
            {"quelle": "ilias", "id": "0", "kurs_id": 4711},
            {"quelle": "ilias", "id": "1", "kurs_id": 4712},
        ]}]
        self._fuehre(argparse.Namespace(fach_cmd="set-abgabe", id=4711, name=None,
                                        bindung="1", keine=False))
        bindungen = self.cfg["fach"][0]["quellen"]
        self.assertFalse(bindungen[0].get("abgabe"))
        self.assertTrue(bindungen[1]["abgabe"])
        self.assertEqual(cfgmod.abgabe_quelle(self.cfg["fach"][0]), "1")

    def test_set_abgabe_ohne_abgabe_plugin_wird_abgelehnt(self):
        """Nextcloud nimmt Dateien entgegen, kann aber nicht hochladen – das
        Fach darf diesen Abgabe-Ort trotzdem nicht speichern."""
        self._fach({"quelle": "ilias", "kurs_id": 4711},
                   {"quelle": "web", "link": "https://cloud.org/s/tok"})
        ausgabe = self._fuehre(argparse.Namespace(fach_cmd="set-abgabe", id=4711,
                                                  name=None, bindung="1", keine=False))
        self.assertIn("kein Abgabe-Plugin", ausgabe)
        self.assertFalse(self.gespeichert)

    def test_set_abgabe_keine_raeumt_alle_markierungen(self):
        self._fach({"quelle": "ilias", "kurs_id": 4711, "abgabe": True})
        self._fuehre(argparse.Namespace(fach_cmd="set-abgabe", id=4711, name=None,
                                        bindung=None, keine=True))
        self.assertNotIn("abgabe", self.cfg["fach"][0]["quellen"][0])

    # --- Datei-Regeln ---

    def test_standard_entfernt_die_regeln_wieder(self):
        fach = self._fach({"quelle": "ilias", "kurs_id": 4711})
        cfgmod.set_quelle_bindung(fach, "ilias", {"regeln": {"endungen": [".pdf"]}})
        self._fuehre(argparse.Namespace(fach_cmd="set-dateiregeln", id=4711,
                                        name=None, bindung="0", endungen=None,
                                        ausschluss_stichworte=None, standard=True))
        # "endungen" fehlt jetzt wieder – das ist der Unterschied zu einer
        # leeren Liste, die "keine Dateien" bedeutet.
        self.assertNotIn("endungen", self.cfg["fach"][0]["quellen"][0].get("regeln", {}))

    def test_leere_endung_liest_sich_als_keine_dateien(self):
        self._fach({"quelle": "ilias", "kurs_id": 4711})
        self._fuehre(argparse.Namespace(fach_cmd="set-dateiregeln", id=4711,
                                        name=None, bindung="0", endungen="",
                                        ausschluss_stichworte=None, standard=False))
        regeln = self.cfg["fach"][0]["quellen"][0]["regeln"]
        self.assertEqual(regeln["endungen"], [])

    def test_set_dateiregeln_behaelt_die_anderen_regeln(self):
        fach = self._fach({"quelle": "ilias", "kurs_id": 4711})
        cfgmod.set_quelle_bindung(fach, "ilias",
                                  {"regeln": {"ausschluss_stichworte": ["muster"]}})
        self._fuehre(argparse.Namespace(fach_cmd="set-dateiregeln", id=4711,
                                        name=None, bindung="0", endungen=".pdf",
                                        ausschluss_stichworte=None, standard=False))
        regeln = self.cfg["fach"][0]["quellen"][0]["regeln"]
        self.assertEqual(regeln["endungen"], [".pdf"])
        self.assertEqual(regeln["ausschluss_stichworte"], ["muster"])

    # --- Anzeige ---

    def test_quellen_json_traegt_die_kennung_und_die_regeln(self):
        self._fach({"quelle": "ilias", "kurs_id": 4711, "abgabe": True},
                   {"quelle": "web", "link": "https://web.example/a"})
        ausgabe = self._fuehre(argparse.Namespace(fach_cmd="quellen", id=4711,
                                                  name=None, json=True))
        daten = json.loads(ausgabe)
        self.assertEqual([b["kennung"] for b in daten["quellen"]], ["0", "1"])
        self.assertTrue(daten["quellen"][0]["abgabe"])
        self.assertFalse(daten["quellen"][1].get("abgabe"))


class IliasEndungenSichtTest(unittest.TestCase):
    """Welche Endung ein ILIAS-Eintrag trägt – ohne die Datei zu berühren.

    Der Kursbaum meldet Links und Titel, und beides mal nicht die Endung:
    „Blatt 3" ohne Endung, `goto.php`-Links, die auf den nächsten Menüpunkt
    zeigen. Was hier falsch herauskäme, landete als Auswahl in config.json.
    """

    def _endung(self, name, href):
        return run._endung_von_ilias_eintrag({"name": name, "href": href})

    def test_titel_endung_gewinnt(self):
        self.assertEqual(self._endung("Blatt04.pdf", "/goto.php?target=_file_1_2/download"),
                         ".pdf")

    def test_href_endung_wenn_der_titel_keine_trägt(self):
        self.assertEqual(self._endung("Blatt 5", "/ilias/fileadmin/Blatt05.pdf"), ".pdf")

    def test_sprungdatei_ist_keine_endung(self):
        """`/goto.php?target=…` zeigt nicht auf eine Datei – `.php` wäre gelogen."""
        self.assertEqual(self._endung("Blatt 3", "/goto.php?target=_file_1_1/download"), "")

    def test_echte_php_datei_bleibt_phi(self):
        self.assertEqual(self._endung("loesung.php", "/goto.php?target=_file_1_3/download"),
                         ".php")

    def test_tar_gz_bleibt_ganz(self):
        self.assertEqual(self._endung("Backup", "/x/backup.tar.gz?download=1"), ".tar.gz")

    def test_ohne_endung_bleibt_es_leer(self):
        self.assertEqual(self._endung("README", "/x/README"), "")

    def test_download_ohne_ende_beobachtet_nichts(self):
        self.assertEqual(self._endung("", "/goto.php?ref_id=9&cmd=download"), "")


class IliasDateinameSichtTest(unittest.TestCase):
    """Die echte Datei – nicht die Endungslose Anzeige in der Zeile.

    In der ILIAS-Version der Uni Freiburg trägt der Titel nur die
    endungslose Kurzfassung („Vorlesungsfolien-2026-04-20") und der Link ein
    `cmd=sendfile` ohne Namen. Beides zusammen führt auf `ilias.php` und damit
    auf keine Endung – so kam bei jedem ILIAS-Fach „0 Endungen" heraus. Der
    Name steht im `aria-label` des Aktions-Knopfes und – als schwächere Quelle –
    als Typ in den Zeileneigenschaften.
    """

    LIVE = {
        "kind": "file",
        "name": "Vorlesungsfolien-2026-04-20",
        "typ": "pdf",
        "href": ("https://ilias.uni-freiburg.de/ilias.php?baseClass="
                 "ilrepositorygui&cmdClass=ilObjFileGUI&cmd=sendfile&ref_id=4207812"),
    }

    def _zeile(self, roh):
        self.assertEqual(run._dateiname_aus_zeile(roh),
                         run.sanitize(roh["datei"]) if roh.get("datei") else "")
        return run._dateiname_aus_zeile(roh)

    def test_echte_zeile_liefert_die_endung(self):
        """Der Live-Fall: kein `.php`, kein leeres Ergebnis, sondern `.pdf`."""
        self.assertEqual(run._endung_von_ilias_eintrag(self.LIVE), ".pdf")

    def test_typ_allein_reicht_wenn_kein_aria_label_da_ist(self):
        self.assertEqual(
            run._endung_von_ilias_eintrag(
                {"name": "Blatt 3", "typ": "mp4", "href": "/ilias.php?ref_id=9&cmd=sendfile"}),
            ".mp4")

    def test_eigenschaftstext_erfindet_keine_endung(self):
        """„Anzahl Seiten: 27" ist kein Dateityp – daraus darf nichts werden."""
        self.assertEqual(
            run._endung_von_ilias_eintrag(
                {"name": "Blatt 3", "typ": "Anzahl Seiten: 27",
                 "href": "/ilias.php?ref_id=9&cmd=sendfile"}),
            "")

    def test_dateiname_der_zeile_ist_der_plattenname(self):
        """Der Sync speichert nach `name` – ohne Endung läge die Datei falsch."""
        roh = {"datei": "Mathe-II-Informatik-SS2026-complete.pdf", "typ": "pdf"}
        self.assertEqual(self._zeile(roh), "Mathe-II-Informatik-SS2026-complete.pdf")

    def test_ohne_aria_label_bleibt_es_beim_titel(self):
        self.assertEqual(run._dateiname_aus_zeile({"datei": "", "typ": "pdf"}), "")

    def test_endung_aus_name_gewinnt_gegen_den_typ(self):
        """Ein echter Dateiname ist belastbarer als der geratene Typ."""
        self.assertEqual(
            run._endung_von_ilias_eintrag(
                {"name": "Anhang.docx", "typ": "pdf",
                 "href": "/ilias.php?ref_id=9&cmd=sendfile"}),
            ".docx")

    def test_endung_ueberlebt_markup_im_label(self):
        """Das Label kann HTML enthalten – die Endung muss trotzdem stimmen.

        Der ILIAS-Seitenkopf trägt `aria-label="Aktionen für <span…>Aktionen
        </span>"`. Wird das Markup nicht entfernt, landet es im Dateinamen, und
        der Sync speichert unter einem Namen, den es im Repository nicht gibt.
        """
        verschmutzt = ('Aktionen für <span class="hidden-xs">Aktionen</span> '
                       "Folien-2026-04-20.pdf")
        name = run.sanitize(verschmutzt.split(" für ", 1)[1])
        self.assertNotIn("<", name)
        self.assertNotIn(">", name)
        self.assertEqual(run._endung_von_ilias_eintrag(
            {"name": name, "typ": "",
             "href": "/ilias.php?ref_id=9&cmd=sendfile"}), ".pdf")

    def test_dateiname_darf_selbst_fuer_enthalten(self):
        """„Skript für Klausur.pdf“ – das zweite „für“ gehört zum Namen."""
        zeile = {"datei": "Skript für Klausur.pdf", "typ": ""}
        self.assertEqual(self._zeile(zeile), run.sanitize("Skript für Klausur.pdf"))
        self.assertEqual(run._endung_von_ilias_eintrag(
            {"name": run.sanitize(zeile["datei"]), "typ": "",
             "href": "/ilias.php?ref_id=9&cmd=sendfile"}), ".pdf")


    def test_ermittlung_sammelt_typen_aus_echten_zeilen(self):
        """Der ganze Baum, nicht nur die oberste Ebene."""
        baum = {
            "/kurs": [
                {"kind": "file", "name": "Vorlesungsfolien-2026-04-20", "typ": "pdf",
                 "href": "/ilias.php?ref_id=1&cmdClass=ilObjFileGUI&cmd=sendfile"},
                {"kind": "folder", "name": "Uebungen", "typ": "",
                 "href": "/ilias.php?ref_id=2&cmdClass=ilObjFolderGUI&cmd=view"},
            ],
            "/ilias.php?ref_id=2&cmdClass=ilObjFolderGUI&cmd=view": [
                {"kind": "file", "name": "Aufgabe-1", "typ": "pdf",
                 "href": "/ilias.php?ref_id=3&cmdClass=ilObjFileGUI&cmd=sendfile"},
            ],
        }

        def sammle(_page, url, _visited):
            return baum.get(url)

        with mock.patch.object(run, "_sammle_eintraege", side_effect=sammle):
            gefunden = run.ermittle_kurs_endungen(None, "/kurs")
        self.assertEqual(gefunden, {".pdf"})


class IliasBeobachtungTest(unittest.TestCase):
    """Der Sync meldet den Kursbaum, nicht nur die gerade geladenen Dateien."""

    BAUM = {
        "/kurs": [
            {"kind": "file", "href": "/x/Blatt01.pdf", "name": "Blatt01.pdf"},
            {"kind": "file", "href": "/goto.php?target=_file_1_2/download", "name": "Blatt 2"},
            {"kind": "folder", "href": "/x/ordner", "name": "Lösung"},
        ],
        "/x/ordner": [
            {"kind": "file", "href": "/x/ordner/backup.tar.gz", "name": "Backup"},
        ],
    }

    def test_endungen_werden_beim_durchlaufen_gesammelt(self):
        gesehen: set[str] = set()

        def sammle(_page, url, _visited, _depth):
            # Der echte Lauf bekommt absolute ILIAS-URLs; hier reicht das Ende.
            for suffix, eintraege in self.BAUM.items():
                if url == suffix or url.endswith(suffix):
                    return eintraege
            return None

        with mock.patch.object(run, "_sammle_eintraege", side_effect=sammle), \
             mock.patch.object(run, "http_opener", return_value=(None, None)), \
             mock.patch.object(run, "download_one", return_value=True):
            run.download_item_recursive(
                None, "/kurs", Path(tempfile.mkdtemp()), set(), 0,
                endungen_gesehen=gesehen,
                fach_regeln={"endungen": [".pdf"]})
        # `.tar.gz` steckt im Unterordner, den die Auswahl gar nicht anfasst –
        # genau deshalb wird der ganze Baum gesammelt und nicht nur der Filter.
        self.assertEqual(gesehen, {".pdf", ".tar.gz"})


class ErmittlungBeimAnlegenTest(unittest.TestCase):
    """`fach add` ermittelt die Endungen einmal – ohne TypeError im Weg."""

    FACH = {"id": 4711, "name": "Test", "quelle": "web", "quellen": [
        {"quelle": "web", "id": "0", "kurs_id": 4711,
         "link": "https://example.invalid/s/abc"}]}

    def _bericht(self):
        with mock.patch("iliascore.ermittlung.ermittle_alle",
                        return_value=[{"fach": "Test", "quelle": "web",
                                       "endungen": [".pdf"], "anzahl": 1,
                                       "fehler": None}]) as m:
            bericht = run._ermittle_bindungen([self.FACH], nur_fehlende=False,
                                              auto_login=False, no_browser=True)
        return bericht, m

    def test_keine_endungen_sind_kein_leerer_bericht(self):
        # Vorher landete `no_browser` in den kwargs von `ermittle_alle`, das
        # die Funktion nicht kennt: TypeError, von der except-Zeile geschluckt,
        # Ergebnis `[]`. Die Oberfläche zeigte danach die globale Liste und
        # niemand erfuhr, dass nie ermittelt wurde.
        bericht, mock_alle = self._bericht()
        self.assertEqual(len(bericht), 1)
        self.assertEqual(bericht[0]["endungen"], [".pdf"])

    def test_no_browser_und_creds_gehoeren_in_opts(self):
        _bericht, mock_alle = self._bericht()
        kwargs = mock_alle.call_args.kwargs
        self.assertIn("opts", kwargs, "opts muss übergeben werden")
        self.assertTrue(kwargs["opts"]["no_browser"])
        self.assertIn("creds", kwargs["opts"])
        # ... und nicht in den kwargs, wo es den Aufruf kippt.
        self.assertNotIn("no_browser", kwargs)

    def test_argumente_passen_zur_echten_signatur(self):
        # Der Aufruf muss auch gegen die echte Signatur halten, nicht nur gegen
        # eine Attrappe: genau daran ist es vorher gescheitert. Geprüft wird die
        # Signatur, nicht das Ergebnis – ein echter Lauf würde die Quelle
        # abfragen, und ein Test darf keine Netzanfrage machen.
        from iliascore import ermittlung
        erlaubt = set(inspect.signature(ermittlung.ermittle_alle).parameters)
        _bericht, mock_alle = self._bericht()
        kwargs = mock_alle.call_args.kwargs
        self.assertTrue(erlaubt.issuperset(kwargs),
                        f"unbekannte Argumente: {set(kwargs) - erlaubt}")
class AsyncioRueckschwaermTest(unittest.TestCase):
    """Playwright-Rauschen beim Abbruch darf die Fehlermeldung nicht zudecken."""

    def _record(self, meldung: str) -> logging.LogRecord:
        return logging.getLogger("asyncio").makeRecord(
            "asyncio", logging.ERROR, __file__, 1, meldung, None, None)

    def test_destroyed_task_verschwindet(self):
        r = self._record("Task was destroyed but it is pending!\n"
                         "task: <Task cancelling name='Task-3' ...>")
        self.assertFalse(run._AsyncioRuemaus().filter(r))

    def test_nicht_abgerufene_future_verschwindet(self):
        r = self._record("Future exception was never retrieved\n"
                         "future: <Future finished exception=TargetClosedError(...)>")
        self.assertFalse(run._AsyncioRuemaus().filter(r))

    def test_echter_fehler_bleibt(self):
        r = self._record("Connection refused")
        self.assertTrue(run._AsyncioRuemaus().filter(r))

    def test_filter_haengt_am_asyncio_logger(self):
        # Ohne das Anbringen am Logger waere der Filter wirkungslos: Die
        # Meldungen entstehen in fremdem Code, nicht über run.py.
        filter_typen = [type(f) for f in logging.getLogger("asyncio").filters]
        self.assertIn(run._AsyncioRuemaus, filter_typen)


class BedingterGetTest(unittest.TestCase):
    """H7: Der HEAD war schon immer da – ausgewertet wurde er nicht.

    Vorher trug `head_pdf` nur content-type/length/disposition ab; die
    Validatoren der Antwort landeten im Müll. Deshalb wurde bei jedem Sync
    jeder Körper noch einmal übertragen und erst danach per SHA-256 als
    identisch erkannt. Jetzt: HEAD-Antwort gegen den gespeicherten Stand –
    bei Übereinstimmung gibt es gar keinen GET.
    """

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.ziel_dir = Path(self.tmp.name) / "downloads"
        self.heads = 0
        self.gets = 0
        self.etag = '"v1"'
        self.last_modified = "Mon, 01 Jan 2026 00:00:00 GMT"

    def tearDown(self):
        self.tmp.cleanup()

    def _opener(self):
        selbst = self

        class Resp:
            status = 200

            def __init__(self, koerper):
                self._koerper = koerper
                self._gelesen = False

            def __enter__(self):
                return self

            def __exit__(self, *a):
                return False

            def read(self, n=-1):
                # Einmal alles, dann leer – so endet die Chunkschleife.
                if self._gelesen:
                    return b""
                self._gelesen = True
                return self._koerper

            @property
            def headers(self):
                m = Message()
                m["Content-Type"] = "application/pdf"
                m["Content-Length"] = str(len(self._koerper))
                m["Content-Disposition"] = 'attachment; filename="Blatt03.pdf"'
                m["Last-Modified"] = selbst.last_modified
                m["ETag"] = selbst.etag
                return m

        class Opener:
            def open(inner, req, timeout=None):
                if getattr(req, "method", None) == "HEAD":
                    selbst.heads += 1
                    return Resp(b"")
                selbst.gets += 1
                return Resp(b"%PDF-1.4 test")

        return Opener()

    def _lauf(self, name="Blatt03.pdf", pruefe_version=False):
        ziel = self.ziel_dir / name
        puffer = io.StringIO()
        with contextlib.redirect_stdout(puffer):
            run.download_one(self._opener(), "https://ilias.example.org/f", name, ziel,
                             pruefe_version)
        return puffer.getvalue(), ziel

    def test_erster_lauf_laedt_komplett(self):
        ausgabe, ziel = self._lauf()
        self.assertEqual((self.heads, self.gets), (1, 1))
        self.assertTrue(ziel.is_file())
        self.assertIn("[ok]", ausgabe)

    def test_vorhandene_datei_zahlt_keinen_request(self):
        """Der Normfall: vorhanden + eigene Datei -> weder HEAD noch GET."""
        self._lauf()
        ausgabe, _ = self._lauf()
        self.assertEqual((self.heads, self.gets), (1, 1))
        self.assertIn("vorhanden", ausgabe)

    def test_wiederhergestellte_identische_datei_bleibt_ohne_besitznahme(self):
        self.ziel_dir.mkdir()
        ziel = self.ziel_dir / 'Blatt03.pdf'
        ziel.write_bytes(b'%PDF-1.4 test')
        vorher = ziel.stat().st_mtime_ns
        self._lauf()
        ausgabe, _ = self._lauf()
        self.assertEqual((self.heads, self.gets), (1, 1))
        self.assertIn('überspringen', ausgabe)
        self.assertEqual(ziel.stat().st_mtime_ns, vorher)
        self.assertFalse(versions.ist_sync_eigentum(ziel))
        self.assertFalse(ziel.with_name('Blatt03 (1).pdf').exists())

    def test_eigene_datei_nutzt_beim_zweiten_sync_die_parallelfassung(self):
        self.ziel_dir.mkdir()
        ziel = self.ziel_dir / 'Blatt03.pdf'
        ziel.write_bytes(b'%PDF-eigene Notizen')
        self._lauf()
        self._lauf()
        self.assertEqual((self.heads, self.gets), (1, 1))
        self.assertEqual(ziel.read_bytes(), b'%PDF-eigene Notizen')
        self.assertEqual(ziel.with_name('Blatt03 (1).pdf').read_bytes(), b'%PDF-1.4 test')
        self.assertFalse(ziel.with_name('Blatt03 (2).pdf').exists())

    def test_identischer_etag_verhindert_den_get(self):
        """Der stille Fall: Übungsblatt wird geprüft, aber nicht übertragen."""
        from iliascore import gueltigkeit

        self._lauf(pruefe_version=True)
        # Ohne diesen Griff würde der lokale Vorab-Skip greifen und der HEAD
        # gar nicht laufen – getestet werden soll ja der Kopf-Schritt.
        with mock.patch.object(gueltigkeit, "MIN_PRUEFABSTAND_S", 0.0):
            ausgabe, _ = self._lauf(pruefe_version=True)
        self.assertEqual(self.heads, 2, "zweiter Lauf braucht den HEAD")
        self.assertEqual(self.gets, 1, "der GET muss entfallen")
        self.assertIn("unverändert (HEAD)", ausgabe)

    def test_geaenderter_etag_loest_neuen_get_aus(self):
        from iliascore import gueltigkeit

        self._lauf(pruefe_version=True)
        self.etag = '"v2"'
        with mock.patch.object(gueltigkeit, "MIN_PRUEFABSTAND_S", 0.0):
            ausgabe, _ = self._lauf(pruefe_version=True)
        self.assertEqual(self.gets, 2, "geänderter Inhalt muss neu geladen werden")
        self.assertNotIn("unverändert (HEAD)", ausgabe)

    def test_ohne_validatoren_bleibt_es_beim_hash(self):
        """Server ohne ETag/Last-Modified: altes Verhalten, kein Rückschritt."""
        self.last_modified = ""
        self.etag = ""
        self._lauf(pruefe_version=True)
        ausgabe, _ = self._lauf(pruefe_version=True)
        self.assertEqual(self.gets, 2, "ohne Validator wird weiter übertragen")
        self.assertNotIn("unverändert (HEAD)", ausgabe)

    def test_vorab_skip_ohne_jeden_request(self):
        """Server ohne Validator: nach kurzer Prüfung gar kein Netz mehr.

        Der Skip sitzt hinter dem „vorhanden“-Check, deshalb wird er hier
        direkt angesprochen: er ist der Netzwerk-freie Ausweg, wenn die Datei
        zwar da ist, aber der Spezialfall `pruefe_version` zutrifft.
        """
        ziel = self.ziel_dir / "Blatt03.pdf"
        ziel.parent.mkdir(parents=True, exist_ok=True)
        ziel.write_bytes(b"%PDF-1.4 vorhanden")
        from iliascore import versions
        versions.registriere_bestand(ziel)
        from iliascore import gueltigkeit
        gueltigkeit.merke(versions.hash_schluessel(ziel), "https://ilias.example.org/f")

        puffer = io.StringIO()
        with contextlib.redirect_stdout(puffer):
            ab = run._zuletzt_geprueft(ziel, "https://ilias.example.org/f", False)
        self.assertTrue(ab, "kürzlich geprüfte Datei muss offline übersprungen werden")
        self.assertIn("kürzlich geprüft", puffer.getvalue())
        self.assertEqual((self.heads, self.gets), (0, 0))

        with contextlib.redirect_stdout(io.StringIO()):
            self.assertFalse(
                run._zuletzt_geprueft(ziel, "https://ilias.example.org/f", True),
                "bei pruefe_version wird weiter geprüft")

    def test_head_meta_traegt_die_validatoren(self):
        meta, status, ctype = run.head_pdf(self._opener(), "https://x/f")
        self.assertEqual(status, 200)
        self.assertEqual(run._validatoren(meta), ("Mon, 01 Jan 2026 00:00:00 GMT", '"v1"'))
        # Die alten Leser hängen an den Semikolons und dürfen nicht verrutschen.
        self.assertEqual(run._content_length(meta), 0)

    def test_validatoren_fehlen_vollstaendig(self):
        self.assertEqual(run._validatoren(""), ("", ""))
        self.assertEqual(run._validatoren("application/pdf;1234;x"), ("", ""))


class AbgabeScanTtlTest(unittest.TestCase):
    """Die Einstellung „Abgabe-Cache automatisch erneuern" bis in den Sync."""

    def test_ohne_wert_gelten_zwoelf_stunden(self):
        self.assertEqual(run._abgabe_scan_ttl(None), 12 * 3600)

    def test_null_bleibt_null_und_wird_nicht_aufgezogen(self):
        self.assertEqual(run._abgabe_scan_ttl(0), 0.0)

    def test_klassische_ttls_werden_uebernommen(self):
        self.assertEqual(run._abgabe_scan_ttl(3600), 3600.0)
        self.assertEqual(run._abgabe_scan_ttl(24 * 3600), 24 * 3600)

    def test_negativer_wert_wird_auf_null_gesetzt(self):
        self.assertEqual(run._abgabe_scan_ttl(-5), 0.0)

    def test_kurs_scan_liest_den_gleichen_wert(self):
        quelle = inspect.getsource(run.download_course_sorted)
        self.assertIn("max_age_seconds=_abgabe_scan_ttl(abgabe_max_age)", quelle)

    def test_sync_steckt_den_wert_in_die_optionen(self):
        quelle = inspect.getsource(run.cmd_sync)
        self.assertIn('"abgabe_max_age": _abgabe_scan_ttl(abgabe_max_age)', quelle)
        self.assertIn("abgabe_max_age=abgabe_max_age", quelle)

    def test_sync_kommando_hat_den_schalter(self):
        quelle = inspect.getsource(run.main)
        self.assertIn('"--abgabe-max-age"', quelle)

    def test_ilias_plugin_gibt_den_wert_durch(self):
        from iliascore.quellen import ilias as ilias_quelle
        quelle = inspect.getsource(ilias_quelle.sync_alle)
        self.assertIn("abgabe_max_age=abgabe_max_age", quelle)
        self.assertIn('get("abgabe_max_age")', quelle)


class NavigationCacheTest(unittest.TestCase):
    URL = "https://ilias.uni-freiburg.de/ilias.php?ref_id=42"
    RAW = [{"href": "/goto.php?target=file_1", "text": "Blatt", "datei": "Blatt.pdf", "typ": "pdf"}]

    def setUp(self):
        from iliascore import navigationcache
        self.cache = navigationcache
        self.page = mock.Mock()
        self.page.eval_on_selector_all.return_value = self.RAW
        self.page.evaluate.return_value = self.RAW
        self.response = mock.Mock(status=200, url=self.URL,
                                  headers={"content-type": "text/html"})
        self.response.text.return_value = "<html>Liste</html>"
        self.page.request.get.return_value = self.response
        self.navigiere = mock.Mock(side_effect=self._navigiere)
        self.warte = mock.Mock()

    def _navigiere(self, page, url, *, antworten):
        antworten.append(self.response)
        return True

    def sammle(self):
        return self.cache.sammle(self.page, self.URL, self.navigiere,
                                 self.warte, run._retry_after_sekunden)

    def test_zweiter_lauf_prueft_frisch_ohne_navigation(self):
        self.assertEqual(self.sammle(), self.RAW)
        self.page.request.get.assert_not_called()
        self.assertTrue(self.cache._pfad(self.URL).exists())
        self.assertEqual(self.sammle(), self.RAW)
        self.assertEqual(self.navigiere.call_count, 1)
        self.page.request.get.assert_called_once_with(self.URL, timeout=45000, max_redirects=0)
        self.response.dispose.assert_called_once()

    def test_neuer_unterordner_laesst_browser_neu_pruefen(self):
        self.sammle()
        erweitert = self.RAW + [{"href": "/goto.php?target=fold_2", "text": "Woche 2", "datei": "", "typ": ""}]
        self.page.evaluate.return_value = erweitert
        self.page.eval_on_selector_all.return_value = erweitert
        self.assertEqual(self.sammle(), erweitert)
        self.assertEqual(self.navigiere.call_count, 2)
        self.assertEqual(self.cache._laden(self.URL)["raw"], erweitert)

    def test_entfernte_datei_wird_nicht_aus_altem_cache_geliefert(self):
        self.sammle()
        self.page.evaluate.return_value = []
        self.page.eval_on_selector_all.return_value = []
        self.assertEqual(self.sammle(), [])
        self.assertEqual(self.navigiere.call_count, 2)
        self.assertIsNone(self.cache._laden(self.URL))

    def test_dynamische_liste_wird_nicht_gecached(self):
        self.page.evaluate.return_value = []
        self.sammle()
        self.sammle()
        self.assertEqual(self.navigiere.call_count, 2)
        self.page.request.get.assert_not_called()

    def test_nach_dreissig_tagen_neue_browser_pruefung(self):
        with mock.patch.object(self.cache.time, "time", return_value=100):
            self.sammle()
        with mock.patch.object(self.cache.time, "time", return_value=100 + self.cache.TTL):
            self.sammle()
        self.assertEqual(self.navigiere.call_count, 2)
        self.page.request.get.assert_not_called()

    def test_beschaedigter_cache_und_getrennte_kurse(self):
        self.cache._pfad(self.URL).parent.mkdir(parents=True, exist_ok=True)
        self.cache._pfad(self.URL).write_text('{"version":')
        self.sammle()
        self.assertIsNotNone(self.cache._laden(self.URL))
        self.assertIsNone(self.cache._laden(self.URL + "0"))

    def test_login_redirect_ist_kein_cache_treffer(self):
        self.sammle()
        self.page.request.get.return_value = mock.Mock(status=302)
        self.page.evaluate.return_value = []
        self.page.eval_on_selector_all.return_value = []
        self.assertEqual(self.sammle(), [])
        self.assertEqual(self.navigiere.call_count, 2)
        self.assertIsNone(self.cache._laden(self.URL))

    def test_netzfehler_verwendet_keinen_alten_inhalt(self):
        self.sammle()
        self.page.request.get.side_effect = RuntimeError("offline")
        self.navigiere.side_effect = None
        self.navigiere.return_value = False
        self.assertIsNone(self.sammle())
        self.assertIsNone(self.cache._laden(self.URL))

    def test_429_wartet_und_wiederholt_ohne_browser(self):
        self.sammle()
        ueberlast = mock.Mock(status=429, headers={"retry-after": "7"}, spec=["status", "headers", "dispose"])
        self.page.request.get.side_effect = [ueberlast, self.response]
        with mock.patch.object(self.cache.time, "sleep") as sleep:
            self.assertEqual(self.sammle(), self.RAW)
        sleep.assert_called_once_with(7.0)
        self.assertEqual(self.navigiere.call_count, 1)
        ueberlast.dispose.assert_called_once()

    def test_anhaltender_503_verwendet_keinen_alten_inhalt(self):
        self.sammle()
        self.page.request.get.return_value = mock.Mock(status=503, headers={}, spec=["status", "headers", "dispose"])
        with mock.patch.object(self.cache.time, "sleep"):
            self.assertIsNone(self.sammle())
        self.assertEqual(self.page.request.get.call_count, 4)
        self.assertEqual(self.navigiere.call_count, 1)

    def test_fehler_beim_speichern_verhindert_den_sync_nicht(self):
        with mock.patch.object(self.cache, "atomic_write_text", side_effect=OSError("voll")):
            self.assertEqual(self.sammle(), self.RAW)


    def test_ilias_sprunglink_lernt_die_endgueltige_ordneradresse(self):
        direkt = "https://ilias.uni-freiburg.de/ilias.php?ref_id=42&baseClass=ilRepositoryGUI"
        self.response.url = direkt
        self.sammle()
        self.assertEqual(self.cache._laden(self.URL)["direkt_url"], direkt)
        self.assertEqual(self.sammle(), self.RAW)
        self.page.request.get.assert_called_once_with(direkt, timeout=45000, max_redirects=0)
        self.assertEqual(self.navigiere.call_count, 1)

    def test_fremde_redirect_domain_wird_nicht_gecached(self):
        self.response.url = "https://anmeldung.example/login"
        self.sammle()
        self.assertIsNone(self.cache._laden(self.URL))


class LoginErkennungTest(unittest.TestCase):
    def test_gastuebersicht_mit_allgemeinem_header_ist_nicht_angemeldet(self):
        page = mock.Mock()
        page.url = run.MEIN_BEREICH_URL
        page.locator.return_value.count.return_value = 0
        page.content.return_value = '<div class="ilHeader">Meine Kurse</div>'

        def warte(selector, **kwargs):
            if '.ilHeader' in selector:
                return
            raise run.PlaywrightTimeoutError('Kein Anmeldemerkmal')

        page.wait_for_selector.side_effect = warte
        self.assertFalse(run.is_logged_in(page))

    def test_loginseite_gilt_auch_mit_navigation_nicht_als_angemeldet(self):
        page = mock.Mock()
        page.url = run.LOGIN_URL
        self.assertFalse(run.is_logged_in(page))
        page.wait_for_selector.assert_not_called()

    def test_angemeldete_sitzung_mit_logout_link(self):
        page = mock.Mock()
        page.url = run.MEIN_BEREICH_URL
        page.locator.return_value.count.return_value = 0
        self.assertTrue(run.is_logged_in(page))

    def test_ilias10_versteckte_abmelden_aktion_erkennt_login(self):
        page = mock.Mock()
        page.url = run.MEIN_BEREICH_URL
        page.locator.return_value.count.return_value = 0

        def warte(selector, **kwargs):
            if '.glyphicon-logout' in selector and kwargs.get('state') == 'attached':
                return
            raise run.PlaywrightTimeoutError('Abmelden ist im eingeklappten Menü')

        page.wait_for_selector.side_effect = warte
        page.content.return_value = '<button><span class="glyphicon glyphicon-logout"></span>Abmelden</button>'
        self.assertTrue(run.is_logged_in(page))


class KursUebersichtTest(unittest.TestCase):
    def setUp(self):
        self.page = mock.Mock()
        self.page.url = 'https://ilias.uni-freiburg.de/ilias.php?baseClass=ilmembershipoverviewgui'
        self.page.locator.return_value.count.return_value = 1

    def test_kurse_gruppen_relative_links_und_duplikate(self):
        self.page.eval_on_selector_all.return_value = [
            {'href': '/goto.php/crs/42', 'name': 'Datenbanken'},
            {'href': '/goto.php/crs/43', 'name': 'Betriebssysteme'},
            {'href': '/goto.php/crs/42', 'name': 'Doppelter Link'},
            {'href': '//ilias.uni-freiburg.de/goto.php/grp/44', 'name': 'Tutorat'},
            {'href': '/goto.php/file/45', 'name': 'Keine Veranstaltung'},
            {'href': '', 'name': 'Kein Link'},
        ]
        self.assertEqual(run.get_courses(self.page), [
            {'id': 42, 'name': 'Datenbanken', 'url': 'https://ilias.uni-freiburg.de/goto.php/crs/42'},
            {'id': 43, 'name': 'Betriebssysteme', 'url': 'https://ilias.uni-freiburg.de/goto.php/crs/43'},
            {'id': 44, 'name': 'Tutorat', 'url': 'https://ilias.uni-freiburg.de/goto.php/grp/44'},
        ])
        self.page.eval_on_selector_all.assert_called_once()
        self.page.wait_for_selector.assert_not_called()
        self.page.goto.assert_not_called()

    def test_klassische_kurs_und_gruppenlinks(self):
        self.page.eval_on_selector_all.side_effect = [[], [
            {'href': '/goto.php?target=crs_12', 'name': 'Kurs A'},
            {'href': '/goto.php?target=_crs_13', 'name': 'Kurs B'},
            {'href': '/goto_crs_14.html', 'name': 'Kurs C'},
            {'href': '/goto_grp_15.html', 'name': 'Gruppe'},
        ]]
        self.assertEqual([c['id'] for c in run.get_courses(self.page)], [12, 13, 14, 15])

    def test_unbenannter_kurs_verwendet_id(self):
        self.page.eval_on_selector_all.return_value = [{'href': '/goto.php/crs/42', 'name': ' '}]
        self.assertEqual(run.get_courses(self.page)[0]['name'], '42')

    def test_veraltete_uebersicht_navigiert_zum_aktuellen_ziel(self):
        self.page.url = 'https://ilias.uni-freiburg.de/ilias.php?baseClass=ilPersonalDesktopGUI&cmd=jumpToSelectedItems'
        self.page.locator.return_value.count.return_value = 0
        self.page.eval_on_selector_all.side_effect = [[], []]
        with mock.patch.object(run, 'goto_with_retry', return_value=True) as goto:
            self.assertEqual(run.get_courses(self.page), [])
        goto.assert_called_once_with(self.page, run.MEIN_BEREICH_URL)
        self.assertIn('baseClass=ilMembershipOverviewGUI', run.MEIN_BEREICH_URL)
        self.page.wait_for_timeout.assert_not_called()
        self.page.wait_for_selector.assert_called_once()

    def test_navigation_scheitert_liefert_keine_alte_kursliste(self):
        self.page.url = 'https://ilias.uni-freiburg.de/anderes'
        self.page.locator.return_value.count.return_value = 0
        with mock.patch.object(run, 'goto_with_retry', return_value=False):
            self.assertEqual(run.get_courses(self.page), [])
        self.page.eval_on_selector_all.assert_not_called()

    def test_leere_liste_nach_einmaligem_timeout(self):
        self.page.locator.return_value.count.return_value = 0
        self.page.wait_for_selector.side_effect = run.PlaywrightTimeoutError('keine Kurse')
        self.page.eval_on_selector_all.side_effect = [[], []]
        self.assertEqual(run.get_courses(self.page), [])
        self.page.wait_for_selector.assert_called_once()

    def test_gueltige_sitzung_nutzt_neue_uebersicht_ohne_erneuten_login(self):
        with tempfile.TemporaryDirectory() as directory:
            session = Path(directory) / 'session.json'
            session.write_text('{"cookies": []}')
            browser, context = mock.Mock(), mock.Mock()
            context.new_page.return_value = self.page
            with mock.patch.object(run, 'get_browser_context', return_value=(browser, context)), \
                 mock.patch.object(run, 'is_logged_in', return_value=True), \
                 mock.patch.object(run, 'try_auto_login') as login:
                result = run.ensure_logged_in(None, storage_state_path=session,
                                              auto_login=True, no_browser_fallback=True)
            self.assertEqual(result, (browser, context, self.page))
            self.page.goto.assert_called_once_with(run.MEIN_BEREICH_URL,
                                                   wait_until='domcontentloaded', timeout=45000)
            login.assert_not_called()

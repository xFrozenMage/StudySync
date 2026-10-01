import argparse
import contextlib
from email.message import Message
import io
import json
import tempfile
import unittest
from pathlib import Path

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
            versions.holen().setze(versions.hash_schluessel(dest), "alther")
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

            self.assertEqual(cfg["fach"][0]["name"], "Mathe II")
            self.assertTrue((dl / "Altes Fach").exists(), "alter Ordner muss bleiben")
            self.assertTrue((dl / "Mathe II" / "wichtig.pdf").exists())
            self.assertIn("existiert schon", ausgabe)

    def test_eigener_zielordner_bleibt_stehen(self):
        """Wer sich einen Zielordner ausgesucht hat, will ihn nicht verschoben
        haben - der ist Absicht, nicht Folge des Namens."""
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

    def test_umbenennen_bei_eigenem_zielordner_aendert_den_besitzstand_nicht(self):
        """Mit gesetztem `pfad` wird nichts verschoben – also auch nichts umgehängt."""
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

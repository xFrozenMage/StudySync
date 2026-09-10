"""Tests für die Versions-Erkennung (Silent Updates).

Ausführung:  venv/bin/python tests/test_versions.py
"""
import os
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))

from iliascore import versions  # noqa: E402


class DateiHashCacheTest(unittest.TestCase):
    def test_runde_reise(self):
        with tempfile.TemporaryDirectory() as tmp:
            pfad = Path(tmp) / "hashes.json"
            cache = versions.DateiHashCache(pfad)
            self.assertIsNone(cache.hole("a.pdf"))
            cache.setze("a.pdf", "abc")
            self.assertEqual(cache.hole("a.pdf"), "abc")
            # Datei existiert wirklich auf der Platte
            self.assertTrue(pfad.exists())
            # Neues Objekt liest denselben Stand wieder ein
            wieder = versions.DateiHashCache(pfad)
            self.assertEqual(wieder.hole("a.pdf"), "abc")

    def test_beschaedigte_datei_wird_toleriert(self):
        with tempfile.TemporaryDirectory() as tmp:
            pfad = Path(tmp) / "hashes.json"
            pfad.write_text("{kaputt", encoding="utf-8")
            cache = versions.DateiHashCache(pfad)
            self.assertIsNone(cache.hole("x"))
            cache.setze("x", "1")

    def test_registriere_viele(self):
        with tempfile.TemporaryDirectory() as tmp:
            cache = versions.DateiHashCache(Path(tmp) / "h.json")
            cache.registriere_viele({"a": "1", "b": "2"})
            wieder = versions.DateiHashCache(Path(tmp) / "h.json")
            self.assertEqual(wieder.hole("a"), "1")
            self.assertEqual(wieder.hole("b"), "2")
            cache.registriere_viele({})  # leerer Aufruf schreibt nicht

    def test_aufraeumen_entfernt_verwaiste_pfade(self):
        with tempfile.TemporaryDirectory() as tmp:
            existerend = Path(tmp) / "vorhanden.pdf"
            existerend.write_bytes(b"%PDF")
            geloescht = Path(tmp) / "geloescht.pdf"  # existiert nicht
            pfad = Path(tmp) / "hashes.json"
            cache = versions.DateiHashCache(pfad)
            cache.setze(str(existerend), "hash-a")
            cache.setze(str(geloescht), "hash-b")
            cache.setze("relativ.pdf", "hash-c")  # existiert auch nicht
            entfernungen = cache.aufraeumen()
            self.assertEqual(entfernungen, 2)
            self.assertEqual(cache.hole(str(existerend)), "hash-a")
            self.assertIsNone(cache.hole(str(geloescht)))
            self.assertIsNone(cache.hole("relativ.pdf"))

    def test_aufraeumen_schreibt_keine_datei_ohne_arbeit(self):
        with tempfile.TemporaryDirectory() as tmp:
            existerend = Path(tmp) / "vorhanden.pdf"
            existerend.write_bytes(b"%PDF")
            pfad = Path(tmp) / "hashes.json"
            cache = versions.DateiHashCache(pfad)
            cache.setze(str(existerend), "hash-a")
            vorher = pfad.stat().st_mtime
            entfernungen = cache.aufraeumen()
            self.assertEqual(entfernungen, 0)
            self.assertEqual(pfad.stat().st_mtime, vorher)


class RegistriereAktualisierungTest(unittest.TestCase):
    def test_erster_kontakt_meldet_kein_update(self):
        with tempfile.TemporaryDirectory() as tmp:
            cache = versions.DateiHashCache(Path(tmp) / "h.json")
            self.assertFalse(versions.registriere_aktualisierung(cache, "pdf", "hash-a"))
            self.assertEqual(cache.hole("pdf"), "hash-a")

    def test_gleicher_hash_kein_update(self):
        with tempfile.TemporaryDirectory() as tmp:
            cache = versions.DateiHashCache(Path(tmp) / "h.json")
            versions.registriere_aktualisierung(cache, "pdf", "hash-a")
            self.assertFalse(versions.registriere_aktualisierung(cache, "pdf", "hash-a"))

    def test_anderer_hash_ist_update(self):
        with tempfile.TemporaryDirectory() as tmp:
            cache = versions.DateiHashCache(Path(tmp) / "h.json")
            versions.registriere_aktualisierung(cache, "pdf", "hash-a")
            self.assertTrue(versions.registriere_aktualisierung(cache, "pdf", "hash-b"))


class MigriereBestehendeDownloadsTest(unittest.TestCase):
    def test_adoptiert_vorhandene_dateien_einmalig(self):
        with tempfile.TemporaryDirectory() as tmp:
            wurzel = Path(tmp) / "downloads"
            unter = wurzel / "Mathe"
            unter.mkdir(parents=True)
            folie = unter / "Folie1.pdf"
            folie.write_bytes(b"%PDF-folie")
            blatt = wurzel / "Blatt.txt"
            blatt.write_text("inhalt", encoding="utf-8")
            marker = Path(tmp) / "marker"
            cache = versions.DateiHashCache(Path(tmp) / "hashes.json")
            anzahl = versions.migriere_bestehende_downloads([wurzel], cache=cache, marker=marker)
            self.assertEqual(anzahl, 2)
            self.assertTrue(marker.exists())
            self.assertEqual(cache.hole(str(folie)), versions.datei_sha256(folie))
            self.assertEqual(cache.hole(str(blatt)), versions.datei_sha256(blatt))

    def test_zweiter_lauf_und_leere_wurzel_sind_no_op(self):
        with tempfile.TemporaryDirectory() as tmp:
            wurzel = Path(tmp) / "downloads"
            marker = Path(tmp) / "marker"
            cache = versions.DateiHashCache(Path(tmp) / "hashes.json")
            self.assertEqual(versions.migriere_bestehende_downloads([wurzel], cache=cache, marker=marker), 0)
            self.assertTrue(marker.exists())
            # Marker verhindert weiteren Durchlauf
            self.assertEqual(versions.migriere_bestehende_downloads([wurzel], cache=cache, marker=marker), 0)

    def test_bekannte_dateien_werden_nicht_erneut_gezaehlt(self):
        with tempfile.TemporaryDirectory() as tmp:
            wurzel = Path(tmp) / "downloads"
            wurzel.mkdir(parents=True)
            a = wurzel / "a.pdf"
            a.write_bytes(b"%PDF-a")
            b = wurzel / "b.pdf"
            b.write_bytes(b"%PDF-b")
            marker = Path(tmp) / "marker"
            cache = versions.DateiHashCache(Path(tmp) / "hashes.json")
            cache.setze(str(a), versions.datei_sha256(a))
            anzahl = versions.migriere_bestehende_downloads([wurzel], cache=cache, marker=marker)
            self.assertEqual(anzahl, 1)
            self.assertEqual(cache.hole(str(a)), versions.datei_sha256(a))
            self.assertEqual(cache.hole(str(b)), versions.datei_sha256(b))


class ErsetzeMitVersionTest(unittest.TestCase):
    def test_neue_datei_kein_update(self):
        with tempfile.TemporaryDirectory() as tmp:
            dest = Path(tmp) / "Uebungsblatt_03.pdf"
            neu = Path(tmp) / "neu_tmp.pdf"
            neu.write_bytes(b"%PDF-neu")
            self.assertEqual(versions.ersetze_mit_version(neu, dest), ("neu", dest))
            self.assertEqual(dest.read_bytes(), b"%PDF-neu")
            # kein Backup ohne Vorgänger
            self.assertFalse((Path(tmp) / "Uebungsblatt_03.v1.pdf").exists())

    def test_geaenderter_inhalt_backup_und_update(self):
        with tempfile.TemporaryDirectory() as tmp:
            dest = Path(tmp) / "Uebungsblatt_03.pdf"
            old = Path(tmp) / "alt_tmp.pdf"
            old.write_bytes(b"%PDF-alt")
            versions.ersetze_mit_version(old, dest)  # Erstkontakt (kein Update)
            self.assertEqual(dest.read_bytes(), b"%PDF-alt")

            neu = Path(tmp) / "neu_tmp.pdf"
            neu.write_bytes(b"%PDF-neu")
            self.assertEqual(versions.ersetze_mit_version(neu, dest), ("update", dest))
            # neue Version liegt am Hauptpfad
            self.assertEqual(dest.read_bytes(), b"%PDF-neu")
            # alte Version als .v1.pdf gesichert
            v1 = Path(tmp) / "Uebungsblatt_03.v1.pdf"
            self.assertTrue(v1.exists())
            self.assertEqual(v1.read_bytes(), b"%PDF-alt")

    def test_ist_sync_eigentum(self):
        with tempfile.TemporaryDirectory() as tmp:
            dest = Path(tmp) / "blatt.pdf"
            self.assertFalse(versions.ist_sync_eigentum(dest))
            versions.holen().setze(versions.hash_schluessel(dest), "h")
            self.assertTrue(versions.ist_sync_eigentum(dest))

    def test_eigene_datei_bleibt_und_ilias_liegt_daneben(self):
        with tempfile.TemporaryDirectory() as tmp:
            dest = Path(tmp) / "Uebungsblatt_03.pdf"
            # Vom Nutzer selbst platziert: existiert, aber kein Cache-Eintrag
            dest.write_bytes(b"%PDF-eigene")
            neu = Path(tmp) / "neu_tmp.pdf"
            neu.write_bytes(b"%PDF-sync")
            status, ziel = versions.ersetze_mit_version(neu, dest)
            self.assertEqual(status, "parallel")
            self.assertEqual(ziel.name, "Uebungsblatt_03 (1).pdf")
            # Ziel bleibt unangetastet; ILIAS-Version daneben abgelegt
            self.assertEqual(dest.read_bytes(), b"%PDF-eigene")
            self.assertEqual(ziel.read_bytes(), b"%PDF-sync")
            # Daneben-Kopie ist als Sync-Eigentum registriert (kein "(2)" im nächsten Lauf)
            self.assertTrue(versions.ist_sync_eigentum(ziel))

    def test_parallel_fall_bleibt_stabil(self):
        with tempfile.TemporaryDirectory() as tmp:
            dest = Path(tmp) / "test.txt"
            dest.write_bytes(b"eigene daten")
            neu = Path(tmp) / "t1.part"
            neu.write_bytes(b"%PDF-neu")
            status, ziel = versions.ersetze_mit_version(neu, dest)
            self.assertEqual(status, "parallel")
            neu2 = Path(tmp) / "t2.part"
            neu2.write_bytes(b"%PDF-neu")
            status2, ziel2 = versions.ersetze_mit_version(neu2, dest)
            # Zweiter Lauf aktualisiert die "(1)"-Kopie in Ruhe statt eine "(2)" zu erzeugen
            self.assertEqual(ziel2, ziel)
            self.assertEqual(status2, "unveraendert")
            self.assertFalse((Path(tmp) / "test (2).txt").exists())
            self.assertTrue(ziel.exists())

    def test_identischer_inhalt_kein_update(self):
        with tempfile.TemporaryDirectory() as tmp:
            dest = Path(tmp) / "blatt.pdf"
            alt = Path(tmp) / "alt.pdf"
            alt.write_bytes(b"%PDF-x")
            self.assertEqual(versions.ersetze_mit_version(alt, dest), ("neu", dest))
            gleiche = Path(tmp) / "gleiche.pdf"
            gleiche.write_bytes(b"%PDF-x")
            self.assertEqual(versions.ersetze_mit_version(gleiche, dest), ("unveraendert", dest))
            self.assertFalse((Path(tmp) / "blatt.v1.pdf").exists())

    def test_naechste_version_nummer(self):
        with tempfile.TemporaryDirectory() as tmp:
            dest = Path(tmp) / "blatt.pdf"
            dest.touch()
            self.assertEqual(versions.naechster_backup_pfad(dest).name, "blatt.v1.pdf")
            (Path(tmp) / "blatt.v1.pdf").touch()
            self.assertEqual(versions.naechster_backup_pfad(dest).name, "blatt.v2.pdf")

    def test_hash_funktionen(self):
        with tempfile.TemporaryDirectory() as tmp:
            p = Path(tmp) / "x"
            p.write_bytes(b"hello")
            self.assertEqual(versions.datei_sha256(p), "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824")
            self.assertEqual(versions.bytes_sha256(b"hello"), versions.datei_sha256(p))


if __name__ == "__main__":
    unittest.main()
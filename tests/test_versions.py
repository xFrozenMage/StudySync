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

def test_lokale_aenderung_bleibt_neben_neuer_datei(tmp_path):
    ziel = tmp_path / "Blatt.pdf"
    ziel.write_bytes(b"%PDF-download")
    versions.registriere_bestand(ziel)
    ziel.write_bytes(b"%PDF-mit-Notizen")
    neu = tmp_path / "neu.part"
    neu.write_bytes(b"%PDF-download")

    status, kopie = versions.ersetze_mit_version(neu, ziel)

    assert status == "parallel"
    assert kopie != ziel
    assert kopie.read_bytes() == b"%PDF-download"
    assert ziel.read_bytes() == b"%PDF-mit-Notizen"
    assert not versions.ist_sync_eigentum(ziel)


def test_fehlgeschlagene_sicherung_laesst_original_stehen(tmp_path, monkeypatch):
    import pytest

    ziel = tmp_path / "Blatt.pdf"
    ziel.write_bytes(b"%PDF-alt")
    versions.registriere_bestand(ziel)
    neu = tmp_path / "neu.part"
    neu.write_bytes(b"%PDF-neu")

    def kein_platz(*args):
        raise OSError("Kein Platz für die Sicherung")

    monkeypatch.setattr(versions.shutil, "copy2", kein_platz)
    with pytest.raises(OSError, match="Kein Platz"):
        versions.ersetze_mit_version(neu, ziel)
    assert ziel.read_bytes() == b"%PDF-alt"


def test_gleichnamige_quellen_erhalten_stabile_getrennte_ziele(tmp_path):
    datei = tmp_path / "Einführung.pdf"
    erste = versions.dokument_ziel(datei, "web:a")
    zweite = versions.dokument_ziel(datei, "web:b")
    assert erste != zweite
    assert versions.dokument_ziel(datei, "web:b") == zweite
    assert versions.dokument_ziel(datei, "web:a") == erste


def test_parallelfassung_reserviert_den_tatsaechlichen_pfad(tmp_path):
    basis = tmp_path / "Blatt.pdf"
    basis.write_bytes(b"Privat")
    erster_pfad = versions.dokument_ziel(basis, "web:erstes-blatt")
    neu = tmp_path / "neu.part"
    neu.write_bytes(b"%PDF-erstes")

    _, parallel = versions.ersetze_mit_version(neu, erster_pfad)

    neu.write_bytes(b"%PDF-erstes")
    assert versions.ersetze_mit_version(neu, erster_pfad) == ("unveraendert", parallel)
    assert versions.dokument_ziel(basis, "web:erstes-blatt") == parallel
    assert versions.dokument_ziel(parallel, "web:zweites-blatt") != parallel
    assert parallel.read_bytes() == b"%PDF-erstes"
    assert basis.read_bytes() == b"Privat"

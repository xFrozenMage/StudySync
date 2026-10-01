"""Tests für den Besitzstand: Welche Dateien im Fachordner sind StudySyncs?

Der Kern der Zusicherung, die das Entfernen eines Faches macht: Gelöscht wird
nur, was der Sync selbst geschrieben hat, und nur wenn der Inhalt seither
unverändert ist. Jeder Test hier prüft eine der drei Möglichkeiten, an der das
schiefgehen kann – zu wenig löschen, zu viel löschen, das Falsche löschen.
"""

import json
import subprocess
import sys
import time
from pathlib import Path

import pytest

from iliascore import manifest, versions
from iliascore.config import add_fach, remove_fach

PROJEKT = Path(__file__).resolve().parent.parent


def _fach(name="Testfach", **felder):
    fach = {"id": 4711, "name": name, "quelle": "ilias", "pfad": None,
            "ziel": {}, "regeln": {}}
    fach.update(felder)
    return fach


def _cache():
    """Eigener Cache je Test – conftest.py sorgt dafür, dass es der in tmp_path ist."""
    return versions.holen()


def _datei(pfad, inhalt="x"):
    pfad.parent.mkdir(parents=True, exist_ok=True)
    pfad.write_text(inhalt, encoding="utf-8")
    return pfad


class TestEigeneDateien:
    def test_registrierte_datei_wird_gemeldet(self, tmp_path):
        fach = _fach()
        cdir = tmp_path / "Testfach"
        pfad = _datei(cdir / "Folien" / "Blatt.pdf", "%PDF-1.4")
        versions.registriere_bestand(pfad)

        eigene, unbekannt = manifest.eigene_dateien(fach, cdir)

        assert [e["rel"] for e in eigene] == ["Folien/Blatt.pdf"]
        assert unbekannt == 0
        assert eigene[0]["sha256"] == versions.datei_sha256(pfad)

    def test_nutzerdatei_im_sorterordner_bleibt_aussen(self, tmp_path):
        """Der Kernfall: `Folien/` ist ein StudySync-Ordner, die Datei darin nicht."""
        fach = _fach()
        cdir = tmp_path / "Testfach"
        versions.registriere_bestand(_datei(cdir / "Folien" / "Blatt.pdf", "%PDF-1.4"))
        _datei(cdir / "Folien" / "meine-notiz.pdf", "selbst geschrieben")

        eigene, unbekannt = manifest.eigene_dateien(fach, cdir)

        assert [e["rel"] for e in eigene] == ["Folien/Blatt.pdf"]
        assert unbekannt == 1, "die Nutzerdatei muss als unbekannt gezählt werden"

    def test_ersetze_datei_gilt_als_fremd(self, tmp_path):
        """Gleicher Name, anderer Inhalt: die Datei ist nicht mehr StudySyncs.

        Genau der Fehler, den ein reiner Namensvergleich machen würde.
        """
        fach = _fach()
        cdir = tmp_path / "Testfach"
        pfad = _datei(cdir / "Folien" / "Blatt.pdf", "%PDF-1.4")
        versions.registriere_bestand(pfad)
        pfad.write_text("ganz andere Datei", encoding="utf-8")

        eigene, unbekannt = manifest.eigene_dateien(fach, cdir)

        assert eigene == []
        assert unbekannt == 1

    def test_dot_ds_store_zaehlt_nicht(self, tmp_path):
        fach = _fach()
        cdir = tmp_path / "Testfach"
        versions.registriere_bestand(_datei(cdir / "Folien" / "Blatt.pdf", "x"))
        _datei(cdir / "Folien" / ".DS_Store", "finder")

        eigene, unbekannt = manifest.eigene_dateien(fach, cdir)

        assert len(eigene) == 1
        assert unbekannt == 0, ".DS_Store gehört dem Finder, nicht uns"

    def test_fehlender_fachordner_ist_leer_und_kein_fehler(self, tmp_path):
        eigene, unbekannt = manifest.eigene_dateien(_fach(), tmp_path / "gibtsnicht")
        assert (eigene, unbekannt) == ([], 0)

    def test_umbenannte_zielordner_werden_beruecksichtigt(self, tmp_path):
        fach = _fach(ziel={"folie": "Slides", "uebung": "Exercises"})
        cdir = tmp_path / "Testfach"
        versions.registriere_bestand(_datei(cdir / "Slides" / "Blatt.pdf", "x"))
        _datei(cdir / "Folien" / "falsch.pdf", "x")

        eigene, unbekannt = manifest.eigene_dateien(fach, cdir)

        assert [e["rel"] for e in eigene] == ["Slides/Blatt.pdf"]
        assert unbekannt == 0, "der alte Standardname ist kein StudySync-Ordner"

    def test_eigener_regelordner_wird_mitgezaehlt(self, tmp_path):
        fach = _fach(regeln={"eigene": [{"ordner": "Muster", "stichworte": ["muster"]}]})
        cdir = tmp_path / "Testfach"
        versions.registriere_bestand(_datei(cdir / "Muster" / "Loesung.pdf", "x"))

        eigene, unbekannt = manifest.eigene_dateien(fach, cdir)

        assert [e["rel"] for e in eigene] == ["Muster/Loesung.pdf"]
        assert unbekannt == 0


class TestSymlinks:
    def test_symlink_wird_ohne_hash_gemeldet(self, tmp_path):
        """Der Übersichtsordner besteht nur aus Links – sie dürfen nicht
        aufgelöst werden, sonst fliegt die Zieldatei doppelt weg."""
        fach = _fach()
        cdir = tmp_path / "Testfach"
        echt = _datei(cdir / "Altklausuren & Pruefungsmaterial" / "Altklausuren"
                      / "SS25" / "Klausur.pdf", "%PDF")
        link = cdir / "Altklausuren & Pruefungsmaterial" / "Alle Altklausuren (Übersicht)" / "Klausur.pdf"
        link.parent.mkdir(parents=True, exist_ok=True)
        link.symlink_to(echt)
        # Beide werden registriert, weil beide-Stellen das auch tun: der
        # Download meldet die echte Datei, der Übersichtsaufbau den Link.
        versions.registriere_bestand(echt)
        versions.registriere_bestand(link)

        eigene, unbekannt = manifest.eigene_dateien(fach, cdir)

        assert unbekannt == 0
        pfade = {e["rel"]: e for e in eigene}
        link_rel = "Altklausuren & Pruefungsmaterial/Alle Altklausuren (Übersicht)/Klausur.pdf"
        assert pfade[link_rel]["symlink"] is True
        assert "sha256" not in pfade[link_rel], "ein Link hat keinen Inhalt zu hashen"
        echt_rel = "Altklausuren & Pruefungsmaterial/Altklausuren/SS25/Klausur.pdf"
        assert "symlink" not in pfade[echt_rel], "eine echte Datei ist kein Link"
        assert pfade[echt_rel]["groesse"] > 0

    def test_registrierter_link_ist_nicht_ueber_aufloesung_gemeldet(self, tmp_path):
        """Auch beim Registrieren darf der Link nicht aufgelöst werden: der
        Cache-Eintrag gehört dem Pfad, nicht dem Ziel."""
        fach = _fach()
        cdir = tmp_path / "Testfach"
        echt = _datei(cdir / "Altklausuren & Pruefungsmaterial" / "Altklausuren" / "Klausur.pdf", "x")
        link = cdir / "Altklausuren & Pruefungsmaterial" / "Uebersicht.pdf"
        link.symlink_to(echt)
        versions.registriere_bestand(link)

        eintrag = _cache().hole(versions.hash_schluessel(link)) or ""
        assert eintrag.startswith(manifest.SYMLINK_MARKE)
        assert versions.hash_schluessel(echt) not in _cache().schluessel()


class TestOrdner:
    def test_studysync_ordner_ohne_doppelte(self, tmp_path):
        """Zielordner doppelt konfiguriert, eigener Ordner gleich benannt."""
        fach = _fach(ziel={"folie": "Slides", "uebung": "Slides"},
                     regeln={"eigene": [{"ordner": "Sonstiges", "stichworte": ["s"]},
                                        {"ordner": "Muster", "stichworte": ["m"]}]})
        namen = manifest.studysync_ordner(fach)
        assert namen == ["Sonstiges", "Altklausuren & Pruefungsmaterial", "Slides", "Muster"]

    def test_falscher_pfad_ist_kein_fachordner(self, tmp_path):
        """`pfad` zeigt auf ein übergeordnetes Verzeichnis.

        Der Pfad darf nie selbst als Fachordner gelten – sonst würde das
        Entfernen eines Faches alle anderen Fächer mitreißen.
        """
        from iliascore.organize import course_dir
        pfad = tmp_path / "downloads"
        fach = _fach(pfad=str(pfad))
        assert course_dir(pfad, fach) == pfad / "Testfach"


class TestVerwerfen:
    def test_verwerfe_raeumt_nur_das_eigene_fach(self, tmp_path):
        fach = _fach()
        cdir = tmp_path / "Testfach"
        versions.registriere_bestand(_datei(cdir / "Folien" / "Blatt.pdf", "x"))
        versions.registriere_bestand(_datei(tmp_path / "Anderes" / "Folien" / "Blatt.pdf", "x"))

        entfernt = manifest.verwerfe(cdir)

        assert entfernt == 1
        assert versions.hash_schluessel(cdir / "Folien" / "Blatt.pdf") not in _cache().schluessel()
        assert versions.hash_schluessel(tmp_path / "Anderes" / "Folien" / "Blatt.pdf") \
            in _cache().schluessel()

    def test_fremder_pfad_mit_gleichem_präfix_bleibt(self, tmp_path):
        """`Testfach2` beginnt mit `Testfach` – ein reiner Stringvergleich
        würde es mit einsammeln."""
        cdir = tmp_path / "Testfach"
        versions.registriere_bestand(_datei(tmp_path / "Testfach2" / "Folien" / "Blatt.pdf", "x"))

        assert manifest.verwerfe(cdir) == 0


class TestCLI:
    def test_fach_dateien_gibt_json_aus(self, tmp_path, monkeypatch, capsys):
        """Die App liest die Liste als eine Zeile `MANIFEST={...}`.

        Ausgabe muss auf stdout und ohne Fremdzeilen sein, sonst findet die
        App das Manifest nicht.
        """
        import run as runmod
        from iliascore import config as cfgmod
        monkeypatch.setattr(cfgmod, "CONFIG_FILE", tmp_path / "config.json")
        cfg = {"download_dir": str(tmp_path / "downloads"), "fach": []}
        (tmp_path / "config.json").write_text(json.dumps(cfg), encoding="utf-8")
        add_fach(cfg, 4711, "Testfach")
        (tmp_path / "config.json").write_text(json.dumps(cfg), encoding="utf-8")

        cdir = tmp_path / "downloads" / "Testfach"
        versions.registriere_bestand(_datei(cdir / "Folien" / "Blatt.pdf", "x"))
        _datei(cdir / "Folien" / "notiz.pdf", "x")

        import argparse
        args = argparse.Namespace(fach_cmd="dateien", id=4711, name=None)
        runmod.cmd_fach(args)

        out = capsys.readouterr().out.strip()
        assert out.startswith("MANIFEST=")
        daten = json.loads(out[len("MANIFEST="):])
        assert [d["rel"] for d in daten["dateien"]] == ["Folien/Blatt.pdf"]
        assert daten["unbekannt"] == 1
        assert "Folien" in daten["studysync_ordner"]

    @pytest.mark.touch_real_config
    def test_fach_remove_verwirft_den_besitzstand(self, tmp_path, monkeypatch):
        # `touch_real_config`: sonst schluckt conftest das Speichern, und der
        # Test könnte nicht prüfen, ob die Konfiguration wirklich bereinigt wird.
        import run as runmod
        import argparse
        from iliascore import config as cfgmod
        monkeypatch.setattr(cfgmod, "CONFIG_FILE", tmp_path / "config.json")
        cfg = {"download_dir": str(tmp_path / "downloads"), "fach": []}
        add_fach(cfg, 4711, "Testfach")
        (tmp_path / "config.json").write_text(json.dumps(cfg), encoding="utf-8")
        cdir = tmp_path / "downloads" / "Testfach"
        versions.registriere_bestand(_datei(cdir / "Folien" / "Blatt.pdf", "x"))

        runmod.cmd_fach(argparse.Namespace(fach_cmd="remove", id=4711, name=None))

        assert versions.hash_schluessel(cdir / "Folien" / "Blatt.pdf") not in _cache().schluessel()
        gespeichert = json.loads((tmp_path / "config.json").read_text(encoding="utf-8"))
        assert gespeichert["fach"] == []


class TestRelativePfade:
    @pytest.mark.parametrize("pfad", ["Folien/Blatt.pdf", "Uebungen/Woche 01/blatt.pdf"])
    def test_pfade_sind_relativ_zum_fachordner(self, tmp_path, pfad):
        """Absolute Pfade im Manifest wären nach einem Ordnerwechsel falsch.

        `fach umbenennen` und der Wechsel des Speicherorts verschieben den
        Ordner; nur relative Pfade überleben das.
        """
        fach = _fach()
        cdir = tmp_path / "Testfach"
        versions.registriere_bestand(_datei(cdir / pfad, "x"))

        eigene, _ = manifest.eigene_dateien(fach, cdir)

        assert eigene[0]["rel"] == pfad
        assert eigene[0]["pfad"] == str(cdir / pfad)


class TestUmzug:
    def test_besitzstand_folgt_dem_verschobenen_ordner(self, tmp_path):
        """Nach `fach pfad` muss der Besitzstand am neuen Ort gelten.

        Sonst hielte der Sync die Dateien für Nutzerdateien: kein Ersetzen mehr,
        und beim Entfernen des Faches blieben sie als „nicht zuordenbar“ stehen.
        """
        alt = tmp_path / "downloads" / "Testfach"
        neu = tmp_path / "Desktop" / "Testfach"
        datei = _datei(alt / "Folien" / "Blatt.pdf", "x")
        versions.registriere_bestand(datei)
        neu.parent.mkdir(parents=True, exist_ok=True)
        alt.rename(neu)

        assert versions.besitz_verschieben(alt, neu) == 1

        eigene, unbekannt = manifest.eigene_dateien(_fach(), neu)
        assert unbekannt == 0
        assert [e["rel"] for e in eigene] == ["Folien/Blatt.pdf"]

    def test_verschobene_ordner_bekommen_keinen_falschen_besitz(self, tmp_path):
        """Nur mitgekommene Dateien werden umgehängt.

        Wäre eine Datei nicht mitgekommen, zeigte ihr alter Schlüssel ins Leere
        und der neue Eintrag gehörte zu etwas, das nicht existiert.
        """
        alt = tmp_path / "downloads" / "Testfach"
        neu = tmp_path / "Desktop" / "Testfach"
        versions.registriere_bestand(_datei(alt / "Folien" / "Blatt.pdf", "x"))
        (alt / "Folien" / "Blatt.pdf").unlink()  # Ordner bleibt, Datei nicht

        assert versions.besitz_verschieben(alt, neu) == 0
        assert not [k for k in _cache().schluessel() if str(neu) in k]

    def test_symlink_wert_wandert_mit(self, tmp_path):
        """Beim Umzug wandert auch das Ziel im Cache-Wert mit, nicht nur der Schlüssel.

        Der Übersichtsordner der Altklausuren besteht aus Symlinks mit absolutem
        Ziel. Bliebe der Wert stehen, behauptete der Besitzstand, der Link zeige
        auf eine Datei, die es nicht mehr gibt.
        """
        alt = tmp_path / "downloads" / "Testfach"
        neu = tmp_path / "downloads" / "Umbenannt"
        ziel = _datei(alt / "Altklausuren & Pruefungsmaterial" / "WiSe 2021-22" / "Klausur.pdf")
        alt.rename(neu)
        neu_ziel = neu / "Altklausuren & Pruefungsmaterial" / "WiSe 2021-22" / "Klausur.pdf"
        link = neu / "Altklausuren & Pruefungsmaterial" / "Uebersicht" / "Klausur.pdf"
        link.parent.mkdir(parents=True, exist_ok=True)
        link.symlink_to(neu_ziel)
        versions.registriere_bestand(link)
        alt_neu_ziel = alt / "Altklausuren & Pruefungsmaterial" / "WiSe 2021-22" / "Klausur.pdf"

        versions.besitz_verschieben(alt_neu_ziel.parent.parent.parent, neu)

        wert = _cache().hole(str(link))
        assert wert == "symlink:" + str(neu_ziel)

    def test_relativer_symlink_wert_bleibt_unangetastet(self, tmp_path):
        """Ein relatives Linkziel bezieht sich auf den Nachbarn und bleibt gültig.

        Es wandert mit dem Link mit – ein „Korrigieren“ auf den neuen
        Fachordnerpfad würde es nur kaputt machen.
        """
        alt = tmp_path / "downloads" / "Testfach"
        neu = tmp_path / "downloads" / "Umbenannt"
        (alt / "Folien").mkdir(parents=True)
        alt.rename(neu)
        link = neu / "Folien" / "Verweis.pdf"
        link.parent.mkdir(parents=True, exist_ok=True)
        link.symlink_to("vorlesung-01.pdf")
        versions.registriere_bestand(link)
        alt_links = alt / "Folien" / "Verweis.pdf"

        versions.besitz_verschieben(alt_links.parent.parent, neu)

        assert _cache().hole(str(link)) == "symlink:vorlesung-01.pdf"

    def test_zwei_prozesse_verlieren_sich_keine_eintraege(self, tmp_path):
        """Zwei Prozesse auf einer Cache-Datei dürfen sich nicht überschreiben.

        Die App startet für jeden Schritt einen eigenen `run.py`-Prozess:
        Altklausuren-Download und ILIAS-Sync, aber auch `fach dateien` und
        `fach remove`. Jeder liest den Cache einmal beim Start. Ohne Merge
        gewinnt der zuletzt schreibende Prozess, und der andere verliert
        seinen ganzen Bestand – die Dateien gelten danach als fremd und
        bleiben beim Entfernen des Faches stehen. Genau das ist der Grund,
        warum frisch geladene Altklausuren nicht mit wegging.
        """
        datei = tmp_path / ".datei_hashes.json"
        alt = tmp_path / "altklausuren"
        neu = tmp_path / "ilias"

        # Prozess A: legt an und wartet, schreibt also zuletzt.
        a = subprocess.Popen(
            [sys.executable, "-c", f"""
import os, sys, time
sys.path.insert(0, {str(PROJEKT)!r})
os.environ["STUDYSYNC_HASH_CACHE"] = {str(datei)!r}
from iliascore import versions
c = versions.holen()
for i in range(3):
    c.setze({str(alt)!r} + f"/folie-{{i}}.pdf", f"hashA{{i}}")
time.sleep(1.0)
c.setze({str(alt)!r} + "/spaeter.pdf", "hashA-late")
"""])
        time.sleep(0.4)
        # Prozess B: liest die Datei, bevor A geschrieben hat, und ergänzt.
        b = subprocess.Popen(
            [sys.executable, "-c", f"""
import os, sys
sys.path.insert(0, {str(PROJEKT)!r})
os.environ["STUDYSYNC_HASH_CACHE"] = {str(datei)!r}
from iliascore import versions
c = versions.holen()
for i in range(2):
    c.setze({str(neu)!r} + f"/blatt-{{i}}.pdf", f"hashB{{i}}")
"""])
        b.wait()
        a.wait()

        daten = json.loads(datei.read_text(encoding="utf-8"))
        assert all(k.startswith(str(alt)) for k in daten if k.startswith(str(alt))), \
            "Altklausuren-Einträge von A fehlen"
        assert sum(1 for k in daten if k.startswith(str(neu))) == 2, \
            "Die ILIAS-Einträge von B wurden von A überschrieben"
        assert f"{alt}/spaeter.pdf" in daten, "A hat seinen späteren Eintrag verloren"

    def test_geloeschter_eintrag_bleibt_geloescht(self, tmp_path):
        """Der Merge darf eine Löschung nicht durch einen alten Stand zurückholen."""
        datei = tmp_path / ".datei_hashes.json"
        datei.write_text(json.dumps({
            "/dl/Testfach/alt.pdf": "h1",
            "/dl/Testfach/bleibt.pdf": "h2",
        }), encoding="utf-8")
        cache = versions.DateiHashCache(datei)

        cache.loesche("/dl/Testfach/alt.pdf")
        cache.setze("/dl/Testfach/neu.pdf", "h3")

        daten = json.loads(datei.read_text(encoding="utf-8"))
        assert "/dl/Testfach/alt.pdf" not in daten
        assert daten["/dl/Testfach/bleibt.pdf"] == "h2"
        assert daten["/dl/Testfach/neu.pdf"] == "h3"

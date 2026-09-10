"""Versions-Erkennung für „stille Updates“ (Silent Updates).

Dozenten tauschen fehlerhafte Übungsblätter gelegentlich kommentarlos gegen
korrigierte PDFs aus. Um das zu bemerken, wird je Zielpfad ein SHA-256-Hash
des zuletzt geladenen Inhalts in einer kleinen JSON-Cache-Datei vorgehalten
(statt nur Existenz bzw. Byte-Größe zu vergleichen). Ändert sich der Hash bei
gleichem Dateinamen, gilt die Datei als aktualisiert:

- Die alte Version wird als „<Name>.v<N>.pdf“ gesichert (Backup).
- Der Aufrufer erhält einen Status-String („update“/„neu“/„unveraendert“) und
  kann so die „Blatt wurde aktualisiert“-Meldung an die App geben.
- Liegt am Ziel bereits eine Datei, die NIE vom Sync geladen wurde (kein
  Cache-Eintrag, also vom Nutzer selbst platziert), bleibt sie unangetastet.
  Der neue Inhalt wird stattdessen als „<Name> (N)<Suffix>“ daneben abgelegt –
  der Aufrufer erhält „parallel“.

Zugriffe sind thread-sicher (Downloads laufen in mehreren Threads); die
Cache-Datei wird atomar geschrieben (Temp + os.replace).
"""
from __future__ import annotations

import hashlib
import json
import os
import shutil
import threading
from pathlib import Path

_CACHE: "DateiHashCache | None" = None
_CACHE_LOCK = threading.Lock()


class DateiHashCache:
    """Thread-sicherer JSON-Hash-Cache: Zielpfad -> SHA-256 des geladenen Inhalts."""

    def __init__(self, pfad: Path):
        self._pfad = Path(pfad)
        self._lock = threading.Lock()
        self._daten: dict[str, str] = {}
        self._laden()

    def _laden(self) -> None:
        try:
            with open(self._pfad, encoding="utf-8") as fh:
                daten = json.load(fh)
            if isinstance(daten, dict):
                self._daten = daten
        except Exception:
            self._daten = {}

    def hole(self, schluessel: str) -> str | None:
        with self._lock:
            return self._daten.get(schluessel)

    def setze(self, schluessel: str, wert: str) -> None:
        with self._lock:
            self._daten[schluessel] = wert
            self._schreibe()

    def registriere_viele(self, eintraege: dict[str, str]) -> None:
        """Registriert viele Pfad->Hash-Einträge mit genau einem Schreibvorgang."""
        with self._lock:
            for k, v in eintraege.items():
                self._daten[k] = v
            if eintraege:
                self._schreibe()

    def aufraeumen(self) -> int:
        """Entfernt Einträge, deren Zielpfad auf der Platte nicht mehr existiert.

        Fächer/Ordner verschwinden zwischen den Semestern (gelöscht/umbenannt);
        ohne Cleanup würde .datei_hashes.json mit jedem gelöschten Übungsblatt
        weiterwachsen. Rückgabe: Anzahl entfernter Einträge (0 = nichts zu tun).
        """
        with self._lock:
            tote = [k for k in self._daten if not _ziel_ist_vorhanden(k)]
            for k in tote:
                del self._daten[k]
            if tote:
                self._schreibe()
            return len(tote)

    def _schreibe(self) -> None:
        tmp = self._pfad.with_name(self._pfad.name + ".tmp")
        try:
            with open(tmp, "w", encoding="utf-8") as fh:
                json.dump(self._daten, fh, ensure_ascii=False, sort_keys=True, indent=2)
                fh.flush()
                os.fsync(fh.fileno())
            os.replace(tmp, self._pfad)
        except Exception:
            try:
                tmp.unlink()
            except Exception:
                pass


def standard_pfad() -> Path:
    """Cache-Datei im Projektverzeichnis (dort liegt auch config.json).

    Dieses Modul liegt in <projekt>/iliascore/ -> zwei Ebenen hoch ist das
    Projektverzeichnis, unabhängig vom Arbeitsverzeichnis (cwd) des Prozesses.
    """
    return Path(__file__).resolve().parent.parent / ".datei_hashes.json"


def holen() -> DateiHashCache:
    """Prozessweiter Singleton des Hash-Cache.

    run.py, htmlpage und weblink laufen im selben Prozess und dürfen NICHT
    jede einen eigenen Cache mit eigener Kopie der Daten halten – sonst
    würden sich die JSON-Schreibvorgänge gegenseitig überschreiben.
    """
    global _CACHE
    with _CACHE_LOCK:
        if _CACHE is None:
            _CACHE = DateiHashCache(standard_pfad())
        return _CACHE


def bytes_sha256(inhalt: bytes) -> str:
    return hashlib.sha256(inhalt).hexdigest()


def datei_sha256(pfad: Path) -> str:
    h = hashlib.sha256()
    with open(pfad, "rb") as fh:
        for stueck in iter(lambda: fh.read(1 << 16), b""):
            h.update(stueck)
    return h.hexdigest()


def hash_schluessel(dest: Path) -> str:
    """Stabiler Cache-Schlüssel für einen Zielpfad (absolute Pfad-String)."""
    return str(dest)


def ist_sync_eigentum(pfad: Path) -> bool:
    """Ob dieser Zielpfad bereits einmal vom Sync geladen wurde.

    Entscheidend ist ein vorhandener Eintrag im Hash-Cache: Nur solche
    Dateien darf der Sync ersetzen bzw. als Silent Update aktualisieren.
    Eine am Ziel liegende Datei ohne Cache-Eintrag stammt vom Nutzer selbst
    und wird nicht angefasst.
    """
    return holen().hole(hash_schluessel(pfad)) is not None


def _ziel_ist_vorhanden(schluessel: str) -> bool:
    """Ob ein Cache-Schlüssel (Zielpfad) noch auf der Platte existiert.

    Relative Schlüssel (aus alten Läufen) werden am aktuellen Arbeitsverzeichnis
    aufgelöst; vorhandene Dateien entscheiden, nicht Ordner.
    """
    pfad = Path(schluessel)
    if not pfad.is_absolute() and not pfad.exists():
        pfad = Path.cwd() / pfad
    return pfad.exists()


def aufraeumen() -> int:
    """Prozessweiten Hash-Cache von verwaisten Zielpfaden befreien.

    Wird einmal pro Sync aufgerufen (run.py); löscht alle Einträge, deren
    Datei nicht mehr existiert, und schreibt den Cache nur bei Änderung.
    """
    return holen().aufraeumen()


def migriere_bestehende_downloads(wurzeln, cache=None, marker=None) -> int:
    """Adoptiert einmalig bereits vorhandene Dateien als Sync-Eigentum.

    Bis zu dieser Version wurden nur Übungsblätter im Hash-Cache registriert;
    andere bereits geladene Dateien (Folien etc.) liegen dort unregistriert.
    Seit der Umstellung „alles registrieren“ dürfen sie deshalb NICHT als
    Nutzer-Dateien eingestuft (und als „(<N>)“ dupliziert) werden. Beim ersten
    Lauf werden alle vorhandenen Dateien der genannten Wurzeln daher einmalig
    in den Cache übernommen.

    Läuft nur einmal (Marker neben der Cache-Datei; zweiter Aufruf = No-op).
    Rückgabe: Anzahl adoptierter Dateien.
    """
    cache = cache if cache is not None else holen()
    marker = marker if marker is not None else standard_pfad().with_name(standard_pfad().name + ".migriert")
    if marker.exists():
        return 0
    eintraege: dict[str, str] = {}
    for wurzel in wurzeln:
        for pfad in wurzel.rglob("*"):
            if not pfad.is_file():
                continue
            schluessel = hash_schluessel(pfad)
            if cache.hole(schluessel) is not None:
                continue
            try:
                eintraege[schluessel] = datei_sha256(pfad)
            except OSError:
                continue
    cache.registriere_viele(eintraege)
    try:
        marker.parent.mkdir(parents=True, exist_ok=True)
        marker.write_text("v1\n")
    except OSError:
        pass
    return len(eintraege)


def registriere_aktualisierung(cache: DateiHashCache, schluessel: str, neuer_hash: str) -> bool:
    """Speichert den neuen Hash und meldet, ob ein Silent Update vorliegt.

    True nur, wenn für diesen Zielpfad schon ein ANDERER Hash bekannt war
    (der Inhalt hat sich also bei gleichem Dateinamen geändert). Beim ersten
    Kontakt (kein Cache-Eintrag) wird nur gemerkt, ohne ein Update zu melden –
    sonst würde jeder Erstlauf nach Einführung der Funktion fälschlich
    „aktualisiert“ melden.
    """
    alter = cache.hole(schluessel)
    geaendert = alter is not None and alter != neuer_hash
    cache.setze(schluessel, neuer_hash)
    return geaendert


def naechster_backup_pfad(pdf: Path) -> Path:
    """Alte Version als „<Name>.v<N><Suffix>“ sichern (nächste freie Nummer)."""
    n = 1
    while True:
        kandidat = pdf.with_name(f"{pdf.stem}.v{n}{pdf.suffix}")
        if not kandidat.exists():
            return kandidat
        n += 1


def sichere_vorgaenger(pdf: Path) -> None:
    """Kopiert eine bestehende Datei als .v<N>-Backup (sofern sie existiert)."""
    if not pdf.is_file():
        return
    backup = naechster_backup_pfad(pdf)
    try:
        shutil.copy2(pdf, backup)
    except Exception:
        pass


def parallel_pfad(dest: Path) -> Path:
    """Nächster „<Name> (<N>)<Suffix>“-Zielpfad neben einer belegten Datei.

    Existierende Kandidaten werden übersprungen, sofern sie NICHT vom Sync
    selbst abgelegt wurden (kein Hash-Cache-Eintrag) – so entsteht keine
    zweite Kopie, wenn die ILIAS-Version bereits am „(<N>)“-Pfad liegt.
    """
    n = 1
    while True:
        kandidat = dest.with_name(f"{dest.stem} ({n}){dest.suffix}")
        if not kandidat.is_file() or ist_sync_eigentum(kandidat):
            return kandidat
        n += 1


def ersetze_mit_version(tmp: Path, dest: Path) -> tuple[str, Path]:
    """Ersetzt dest atomar durch tmp mit Silent-Update-Erkennung.

    Ablauf:
    1. SHA-256 des neuen Inhalts (tmp) berechnen.
    2. Mit dem Cache abgleichen: gleicher Name + anderer Hash => Update.
    3. Im Update-Fall die alte Version als „<Name>.v<N>.pdf“ sichern.
    4. Atomar ersetzen (os.replace).

    Rückgabe: (Status, tatsächlich geschriebener Pfad).
      "update"       – Inhalt geändert; dest ersetzt, alte Version als
                       v<N>-Backup gesichert.
      "unveraendert" – dest existierte bereits mit identischem Inhalt.
      "neu"          – dest wurde neu erstellt.
      "parallel"     – Unter dest liegt eine vom Nutzer selbst platzierte
                       Datei (kein Cache-Eintrag): Sie bleibt unangetastet.
                       Der neue Inhalt wird als „<Name> (N)<Suffix>“ daneben
                       abgelegt (und als Sync-Eigentum registriert, damit er
                       bei späteren Läufen aktualisiert statt dupliziert wird).
    """
    if dest.is_file() and not ist_sync_eigentum(dest):
        ziel = parallel_pfad(dest)
        if ist_sync_eigentum(ziel):
            return _ersetze_sync_eigentum(tmp, ziel), ziel
        os.replace(tmp, ziel)
        registriere_aktualisierung(holen(), hash_schluessel(ziel), datei_sha256(ziel))
        return "parallel", ziel
    return _ersetze_sync_eigentum(tmp, dest), dest


def _ersetze_sync_eigentum(tmp: Path, dest: Path) -> str:
    """Ersetzt eine vom Sync verwaltete Datei (Update-Erkennung)."""
    neuer_hash = datei_sha256(tmp)
    geaendert = registriere_aktualisierung(holen(), hash_schluessel(dest), neuer_hash)
    vorher = dest.is_file()
    if geaendert and vorher:
        sichere_vorgaenger(dest)
    os.replace(tmp, dest)
    if geaendert:
        return "update"
    return "unveraendert" if vorher else "neu"
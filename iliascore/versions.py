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

import contextlib
import hashlib
import json
import os
import shutil
import sqlite3
import uuid
import threading
from pathlib import Path

try:  # Windows hat kein fcntl; dort fällt die Dateisperre auf einen No-Op zurück.
    import fcntl
except ImportError:  # pragma: no cover - nur auf Plattformen ohne fcntl
    fcntl = None

_CACHE: "DateiHashCache | None" = None
_CACHE_LOCK = threading.Lock()

# Marke im Cache-Wert eines Symlinks (der Übersichtsordner der Altklausuren).
# Steht hier und nicht in `manifest`, weil `manifest` dieses Modul braucht und
# ein Rück-Import ein Zyklus wäre. `manifest.SYMLINK_MARKE` ist derselbe Wert.
SYMLINK_MARKE = "symlink:"


@contextlib.contextmanager
def _datei_sperre(pfad: Path):
    """Exklusiver Dateisperr über eine eigene `.lock`-Datei.

    `flock` gehört zum Dateideskriptor, nicht zum Pfad – deshalb die separate
    Lockdatei statt der Cache-Datei selbst: die wird per `os.replace` atomisch
    getauscht und ein Lock auf dem alten Inode würde ins Leere halten.
    """
    if fcntl is None:
        yield
        return
    lock = pfad.with_name(pfad.name + ".lock")
    lock.parent.mkdir(parents=True, exist_ok=True)
    with open(lock, "a+", encoding="utf-8") as fh:
        fcntl.flock(fh.fileno(), fcntl.LOCK_EX)
        try:
            yield
        finally:
            fcntl.flock(fh.fileno(), fcntl.LOCK_UN)


class DateiHashCache:
    """Thread-sicherer JSON-Hash-Cache: Zielpfad -> SHA-256 des geladenen Inhalts.

    Mehrere Prozesse teilen sich eine Cache-Datei. Jeder liest sie einmal beim
    Start und hält danach seinen eigenen Stand im Speicher – ein Schreiben, das
    nur diesen Stand zurückschreibt, überschreibt alles, was ein anderer
    Prozess seitdem eingetragen hat. Deshalb sammelt `_schreibe` die
    Änderungen als Operationen und legt sie über den aktuellen Plattenstand:
    ein Altklausuren-Download und ein ILIAS-Sync dürfen sich nicht gegenseitig
    den Besitzstand wegwerfen, sonst gelten frisch geladene Dateien später
    als fremd und bleiben beim Entfernen des Faches stehen.
    """

    def __init__(self, pfad: Path):
        self._pfad = Path(pfad)
        self._lock = threading.Lock()
        self._daten: dict[str, str] = {}
        # Seit dem letzten Schreiben nicht auf der Platte gewesene Änderungen:
        # Schlüssel -> Wert, geschweiften -> None.
        self._offen: dict[str, str | None] = {}
        self._laden()

    def _laden(self) -> None:
        try:
            with open(self._pfad, encoding="utf-8") as fh:
                daten = json.load(fh)
            if isinstance(daten, dict):
                self._daten = daten
        except Exception:
            self._daten = {}

    def _merk(self, schluessel: str, wert: str | None) -> None:
        self._daten[schluessel] = wert  # type: ignore[assignment]
        if wert is None:
            self._daten.pop(schluessel, None)
        self._offen[schluessel] = wert

    def hole(self, schluessel: str) -> str | None:
        with self._lock:
            return self._daten.get(schluessel)

    def schluessel(self) -> list[str]:
        """Alle bekannten Zielpfade als Liste (Kopie, threadsicher).

        Der Manifest-Aufbau braucht den ganzen Bestand auf einmal, um zu
        entscheiden, welche Datei im Fachordner StudySync gehört. `hole()`
        dafür je Datei aufzurufen gäbe keinen Überblick.
        """
        with self._lock:
            return list(self._daten.keys())

    def setze(self, schluessel: str, wert: str) -> None:
        with self._lock:
            self._merk(schluessel, wert)
            self._schreibe()

    def loesche(self, schluessel: str) -> bool:
        """Einmaliger Eintrag-Entferner. True, wenn es den Eintrag gab."""
        with self._lock:
            if schluessel not in self._daten:
                return False
            self._merk(schluessel, None)
            self._schreibe()
            return True

    def batch_update(self, zu_setzen: dict[str, str], zu_loeschen: list[str]) -> None:
        """Viele Einträge in EINEM Schreibvorgang setzen/entfernen.

        sortieren ruft je Datei sonst registriere_bestand (Schreiben) und
        loesche (Schreiben) auf – jeder Aufruf serialisiert die komplette
        JSON-Datei inklusive fsync. Gebündelt bleibt es bei einem Vorgang.
        """
        with self._lock:
            for k, v in zu_setzen.items():
                self._merk(k, v)
            for k in zu_loeschen:
                self._merk(k, None)
            self._schreibe()

    def loesche_unter(self, praefix: str) -> int:
        """Entfernt alle Einträge, deren Schlüssel mit `praefix` beginnt.

        Für das Entfernen eines Fachs: der Besitzstand zu einem gelöschten
        Fachordner ist wertlos, und ohne das Cleanup hielte der Cache Pfade zu
        Dateien für gültig, die es nicht mehr gibt.
        """
        with self._lock:
            treffer = [k for k in self._daten if str(k).startswith(praefix)]
            for k in treffer:
                self._merk(k, None)
            if treffer:
                self._schreibe()
            return len(treffer)

    def aufraeumen(self) -> int:
        """Entfernt Einträge, deren Zielpfad auf der Platte nicht mehr existiert.

        Fächer/Ordner verschwinden zwischen den Semestern (gelöscht/umbenannt);
        ohne Cleanup würde .datei_hashes.json mit jedem gelöschten Übungsblatt
        weiterwachsen. Rückgabe: Anzahl entfernter Einträge (0 = nichts zu tun).
        """
        with self._lock:
            tote = [k for k in self._daten if not _ziel_ist_vorhanden(k)]
            for k in tote:
                self._merk(k, None)
            if tote:
                self._schreibe()
            return len(tote)

    def _schreibe(self) -> None:
        """Legt die offenen Änderungen über den aktuellen Plattenstand.

        Ganz ohne Merge wären zwei Prozesse, die dieselbe Datei pflegen,
        gegenseitig Datenverluste: der zuletzt schreibende gewinnt und
        überschreibt die Einträge des anderen. Die Sperre macht Lesen und
        Schreiben zu einem Schritt, das Merge rettet die dazwischen
        geschriebenen Zeilen.
        """
        if not self._offen:
            return
        offen, self._offen = self._offen, {}
        with _datei_sperre(self._pfad):
            self._laden()
            for schluessel, wert in offen.items():
                if wert is None:
                    self._daten.pop(schluessel, None)
                else:
                    self._daten[schluessel] = wert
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
                # Schreiben ging schief: die Änderungen wieder vormerken, damit
                # der nächste Versuch sie nicht verliert.
                self._offen = offen


def standard_pfad() -> Path:
    """Cache-Datei im Projektverzeichnis (dort liegt auch config.json).

    Dieses Modul liegt in <projekt>/iliascore/ -> zwei Ebenen hoch ist das
    Projektverzeichnis, unabhängig vom Arbeitsverzeichnis (cwd) des Prozesses.

    `STUDYSYNC_HASH_CACHE` überschreibt den Ort. Der Cache ist Besitzstand, nicht
    nur Cache: Tests dürfen ihn nicht in die Datei des Nutzers schreiben, und
    für Übungsdurchläufe braucht es eine eigene Datei.
    """
    aus_umgebung = os.environ.get("STUDYSYNC_HASH_CACHE")
    if aus_umgebung:
        return Path(aus_umgebung).expanduser()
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
    if not pfad.parent.is_dir():
        # Fehlendes Volume oder vorübergehend nicht erreichbarer Ordner.
        return True
    return os.path.lexists(pfad)


def aufraeumen() -> int:
    """Prozessweiten Hash-Cache von verwaisten Zielpfaden befreien.

    Wird einmal pro Sync aufgerufen (run.py); löscht alle Einträge, deren
    Datei nicht mehr existiert, und schreibt den Cache nur bei Änderung.
    """
    return holen().aufraeumen()


def besitz_verschieben(alt_dir: Path, neu_dir: Path, cache=None) -> int:
    """Hängt den Besitzstand an einen verschobenen Fachordner um.

    Die Cache-Schlüssel sind absolute Pfade. Wird ein Fachordner verschoben
    (`fach pfad`), zeigen sie danach ins Leere – und StudySync hielte die
    Dateien am neuen Ort plötzlich für Nutzerdateien: der Sync dürfte sie nicht
    mehr ersetzen, und beim Entfernen des Faches blieben sie als „nicht
    zuordenbar“ stehen, obwohl sie heruntergeladen wurden.

    Deshalb werden die Schlüssel hier mitgezogen. Nur Einträge unterhalb des
    alten Ordners, und nur die Dateien, die am neuen Ort wirklich existieren:
    ein Eintrag ohne Datei dahinter wäre ohnehin wertlos (siehe `aufraeumen`).

    Bei Symlinks wandert auch der *Wert* mit: er enthält das absolute Ziel, das
    nach dem Verschieben genauso veraltet wäre wie der Schlüssel. Relative Links
    bleiben unangetastet – sie beziehen sich auf ihren Nachbarn und wandern mit
    dem Link selbst mit.

    Der Pfad kann in zwei Schreibweisen im Cache stehen: `haenge_symlinks_um` legt
    die Links mit `resolve()` an (also `/private/tmp/…` statt `/tmp/…`), sonst
    rechnet der Aufrufer mit dem Pfad, wie er ihn bekommen hat. `praefix_varianten`
    sammelt beide, sonst bliebe der Wert unter macOS stehen – praktisch folgenlos,
    weil das Manifest bei Symlinks ohnehin nur die Marke prüft, aber eben doch ein
    Eintrag, der beim nächsten `aufraeumen` als Waise auffällt.
    """
    alt_dir = Path(alt_dir)
    neu_dir = Path(neu_dir)
    alt_varianten = praefix_varianten(alt_dir)
    neu_varianten = praefix_varianten(neu_dir)
    alt_praefix = alt_varianten[0]
    cache = cache if cache is not None else holen()
    with cache._lock:
        treffer = [k for k in cache._daten if str(k).startswith(alt_praefix)]
        umgezogen = 0
        for schluessel in treffer:
            ziel = neu_dir / str(schluessel)[len(alt_praefix):]
            if not (ziel.exists() or ziel.is_symlink()):
                continue  # Datei ist nicht mitgekommen; `aufraeumen` räumt sie ab
            wert = cache._daten[schluessel]
            if wert.startswith(SYMLINK_MARKE):
                wert = SYMLINK_MARKE + _tausche_praefix(
                    wert[len(SYMLINK_MARKE):], alt_varianten, neu_varianten)
            # Über `_merk`, nicht direkt auf `_daten`: sonst bliebe der Umzug
            # unangemerkt und der Merge würde ihn verwerfen.
            cache._merk(schluessel, None)
            cache._merk(str(ziel), wert)
            umgezogen += 1
        if treffer:
            cache._schreibe()
        return umgezogen


def praefix_varianten(pfad: Path) -> list[str]:
    """Der Pfad als Präfix, mit und – falls abweichend – ohne `resolve()`.

    Die Varianten stehen paarweise in derselben Reihenfolge, damit
    `praefix_varianten(alt)[i]` zu `praefix_varianten(neu)[i]` gehört und
    `_tausche_praefix` sie gegeneinander stellen kann.
    """
    pfad = Path(pfad)
    varianten = [str(pfad) + os.sep]
    aufgeloest = str(pfad.resolve()) + os.sep
    if aufgeloest != varianten[0]:
        varianten.append(aufgeloest)
    return varianten


def _tausche_praefix(ziel: str, alt_varianten: list[str], neu_varianten: list[str]) -> str:
    """Ersetzt in einem Pfad den alten Fachordner durch den neuen, wenn darin."""
    for alt, neu in zip(alt_varianten, neu_varianten):
        if ziel.startswith(alt):
            return neu + ziel[len(alt):]
    return ziel


def bestand_hash(pfad: Path | str) -> str | None:
    """Der Besitzstands-Wert einer Datei: Symlink-Marke oder SHA-256.

    Gemeinsamer Kern von `registriere_bestand`: sortieren sammelt die Werte
    für alle Dateien und schreibt sie in EINEM Vorgang (batch_update), statt
    je Datei die komplette JSON-Datei neu zu serialisieren.
    """
    pfad = Path(pfad)
    try:
        return (SYMLINK_MARKE + os.readlink(pfad)) if pfad.is_symlink() else datei_sha256(pfad)
    except OSError:
        return None


def registriere_bestand(pfad: Path | str, cache=None) -> None:
    """Trägt eine von uns erzeugte Bestandsdatei in den Besitzstand ein.

    Bewusst ohne Import von `manifest`: `manifest` braucht `versions`, ein
    Rück-Import wäre ein Zyklus. Die Logik dahinter ist dieselbe.
    """
    pfad = Path(pfad)
    wert = bestand_hash(pfad)
    if wert is None:
        return
    cache = cache if cache is not None else holen()
    schluessel = hash_schluessel(pfad)
    if cache.hole(schluessel) != wert:
        cache.setze(schluessel, wert)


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
        if not os.path.lexists(kandidat):
            return kandidat
        n += 1


def sichere_vorgaenger(pdf: Path) -> None:
    """Kopiert eine bestehende Datei als .v<N>-Backup (sofern sie existiert)."""
    if not pdf.is_file():
        return
    backup = naechster_backup_pfad(pdf)
    try:
        shutil.copy2(pdf, backup)
    except OSError:
        backup.unlink(missing_ok=True)
        raise
    # Die Backup-Datei ist genauso Sync-Eigentum wie das Original, sonst
    # bliebe sie beim Entfernen des Faches als vermeintliche Nutzerdatei
    # liegen (siehe iliascore/manifest.py).
    registriere_bestand(backup)


def melde_version(ziel: Path) -> None:
    print("  [version] " + json.dumps({"datei": ziel.name, "pfad": str(ziel)}, ensure_ascii=False), flush=True)


def temp_download_pfad(dest: Path) -> Path:
    return dest.with_name(f".studysync-download-{uuid.uuid4().hex}.part")


@contextlib.contextmanager
def _dokumentziele():
    datenbank = standard_pfad().with_name(".dokumentziele.sqlite3")
    datenbank.parent.mkdir(parents=True, exist_ok=True)
    with contextlib.closing(sqlite3.connect(datenbank, timeout=30)) as db, db:
        db.execute("CREATE TABLE IF NOT EXISTS ziele (basis TEXT, dokument TEXT, "
                   "pfad TEXT UNIQUE COLLATE NOCASE, PRIMARY KEY(basis,dokument))")
        db.execute("CREATE TABLE IF NOT EXISTS weiterleitungen (von TEXT PRIMARY KEY COLLATE NOCASE, nach TEXT)")
        yield db


def _reserviert(db, pfad: Path) -> bool:
    absolut = str(pfad.absolute())
    return db.execute(
        "SELECT 1 FROM ziele WHERE pfad=? UNION ALL SELECT 1 FROM weiterleitungen WHERE von=?",
        (absolut, absolut),
    ).fetchone() is not None


def dokument_ziel(dest: Path, identitaet: str, *, belegte_meiden: bool = False) -> Path:
    """Dauerhafte Zuordnung auch für gleichnamige Dateien aus verschiedenen Quellen."""
    ident = hashlib.sha256(identitaet.encode()).hexdigest()
    basis = str(dest.absolute())
    with _dokumentziele() as db:
        db.execute("BEGIN IMMEDIATE")
        zeile = db.execute("SELECT pfad FROM ziele WHERE basis=? AND dokument=?", (basis, ident)).fetchone()
        if zeile:
            return dest.with_name(Path(zeile[0]).name)
        ziel = dest
        nummer = 0
        while ((belegte_meiden and (ziel.exists() or ziel.is_symlink()))
               or _reserviert(db, ziel)):
            nummer += 1
            ziel = dest.with_name(f"{dest.stem} [Quelle {nummer + 1}]{dest.suffix}")
        db.execute("INSERT INTO ziele VALUES (?,?,?)", (basis, ident, str(ziel.absolute())))
        return ziel


def parallel_pfad(dest: Path, db=None) -> Path:
    """Nächster „<Name> (<N>)<Suffix>“-Zielpfad neben einer belegten Datei.

    Existierende Kandidaten werden übersprungen, sofern sie NICHT vom Sync
    selbst abgelegt wurden (kein Hash-Cache-Eintrag) – so entsteht keine
    zweite Kopie, wenn die ILIAS-Version bereits am „(<N>)“-Pfad liegt.
    """
    n = 1
    while True:
        kandidat = dest.with_name(f"{dest.stem} ({n}){dest.suffix}")
        if db is not None and _reserviert(db, kandidat):
            n += 1
            continue
        if not os.path.lexists(kandidat) or (
            kandidat.is_file() and not kandidat.is_symlink()
            and bestand_hash(kandidat) == holen().hole(hash_schluessel(kandidat))
            and ist_sync_eigentum(kandidat)
        ):
            return kandidat
        n += 1


def sync_ziel(dest: Path) -> Path:
    """Bereits verwaltete Parallelfassung wiederfinden, sonst Original prüfen.

    Ein freier (N)-Pfad wird erst nach dem Inhaltsvergleich vergeben. So
    führt ein verlorener Besitzstand bei identischen Dateien nicht zu Kopien.
    """
    if dest.is_file() and not ist_sync_eigentum(dest):
        with _dokumentziele() as db:
            kandidat = parallel_pfad(dest, db)
        if kandidat.is_file() and ist_sync_eigentum(kandidat):
            return kandidat
    return dest


def _reserviere_parallelpfad(dest: Path) -> Path:
    with _dokumentziele() as db:
        db.execute("BEGIN IMMEDIATE")
        absolut = str(dest.absolute())
        ziel = parallel_pfad(dest, db)
        ziel_absolut = str(ziel.absolute())
        geaendert = db.execute("UPDATE ziele SET pfad=? WHERE pfad=?", (ziel_absolut, absolut))
        if geaendert.rowcount:
            db.execute("UPDATE weiterleitungen SET nach=? WHERE nach=?", (ziel_absolut, absolut))
            db.execute("INSERT INTO weiterleitungen VALUES (?,?)", (absolut, ziel_absolut))
        return ziel


def ersetze_mit_version(tmp: Path, dest: Path) -> tuple[str, Path]:
    # Gemeinsame Sperre für Konfliktnamen, Sicherung und atomaren Austausch.
    with _datei_sperre(standard_pfad().with_name(".download-abschluss")):
        cache = holen()
        with cache._lock:
            cache._laden()
        # Ein zweiter, bereits laufender Download kann noch den Namen kennen,
        # unter dem der erste Transfer gestartet war.
        with _dokumentziele() as db:
            alias = db.execute("SELECT nach FROM weiterleitungen WHERE von=?",
                               (str(dest.absolute()),)).fetchone()
        ziel = dest.with_name(Path(alias[0]).name) if alias else dest
        return _ersetze_gesperrt(tmp, ziel)


def _ersetze_gesperrt(tmp: Path, dest: Path) -> tuple[str, Path]:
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
    if os.path.lexists(dest) and (dest.is_symlink() or not dest.is_file()):
        return "parallel", _ersetze_gesperrt(tmp, _reserviere_parallelpfad(dest))[1]
    if dest.is_file() and ist_sync_eigentum(dest):
        gespeichert = holen().hole(hash_schluessel(dest))
        if bestand_hash(dest) != gespeichert:
            holen().loesche(hash_schluessel(dest))
    if dest.is_file() and not ist_sync_eigentum(dest):
        if dest.stat().st_size == tmp.stat().st_size and datei_sha256(dest) == datei_sha256(tmp):
            # Gleicher Inhalt beweist keine Herkunft. Nutzerdatei weder
            # überschreiben noch als löschbares Sync-Eigentum registrieren.
            tmp.unlink()
            return "unveraendert", dest
        ziel = _reserviere_parallelpfad(dest)
        if os.path.lexists(ziel):
            status, pfad = _ersetze_gesperrt(tmp, ziel)
            return ("parallel" if status == "neu" else status), pfad
        os.replace(tmp, ziel)
        registriere_aktualisierung(holen(), hash_schluessel(ziel), datei_sha256(ziel))
        return "parallel", ziel
    return _ersetze_sync_eigentum(tmp, dest), dest


def _ersetze_sync_eigentum(tmp: Path, dest: Path) -> str:
    """Ersetzt eine vom Sync verwaltete Datei (Update-Erkennung)."""
    neuer_hash = datei_sha256(tmp)
    vorher = dest.is_file()
    alter_hash = holen().hole(hash_schluessel(dest))
    geaendert = alter_hash is not None and alter_hash != neuer_hash

    if vorher:
        lokal = datei_sha256(dest)
        if lokal == neuer_hash:
            tmp.unlink()
            registriere_aktualisierung(holen(), hash_schluessel(dest), neuer_hash)
            return "unveraendert"
        sichere_vorgaenger(dest)

    # Registrieren erst NACH dem Ersetzen: Schlägt os.replace fehl, wäre der
    # Hash sonst schon aktualisiert und die Datei würde beim nächsten Lauf
    # fälschlich als unverändert übersprungen (Bug 32).
    os.replace(tmp, dest)
    registriere_aktualisierung(holen(), hash_schluessel(dest), neuer_hash)

    if geaendert:
        return "update"
    return "unveraendert" if vorher else "neu"

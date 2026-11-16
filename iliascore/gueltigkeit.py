"""Konditionale HTTP-Prüfungen: Änderungen erkennen, bevor geladen wird.

Der Schwachpunkt jedes Syncs ist der Reihe *erst Netz, dann Hash*: eine
unveränderte Datei wird vollständig übertragen und erst danach festgestellt,
dass sich nichts geändert hat. Dieser Cache dreht die Reihenfolge um – er
merkt sich pro Ziel-Datei die Validatoren der letzten Antwort:

``etag`` / ``last_modified``
    Validatoren, die der Server selbst geliefert hat. Damit lassen sich
    ``If-None-Match`` / ``If-Modified-Since`` mitschicken; ein ``304`` ist
    dann der ganze "Download".
``size``
    Content-Length der letzten Antwort. Zusammen mit ``last_modified``
    erlaubt ein HEAD ohne GET zu entscheiden, ob sich etwas geändert hat.
``geprueft``
    Zeitpunkt der letzten Kontrolle. Für Server ohne Validator: nicht
    öfter als :data:`MIN_PRUEFABSTAND_S` nachfragen, auch wenn gerade
    erst synchronisiert wurde.

Der Cache ist reiner Cache, kein Besitzstand wie `.datei_hashes.json`: Fällt
ein Eintrag weg, wird beim nächsten Lauf einfach wieder geprüft. Deshalb
genügen Merge-beim-Schreiben und ein Atomar-Replace – kein Verlustrisiko.

Schlüssel ist der Zielpfad (``versions.hash_schluessel``), nicht die URL:
darüber entscheiden auch `schnell_unveraendert` und `gleicht`, ob die lokal
vorhandene Datei noch aktuell ist. Die URL wird als Wert mitgeführt, damit
Validatoren einer anderen URL niemals an eine neue geschickt werden.
"""
from __future__ import annotations

import json
import os
import threading
import time
from pathlib import Path

from . import versions
from .versions import _datei_sperre

def _pruefabstand_aus_umgebung() -> float:
    """Prüfabstand aus ``STUDYSYNC_PRUEFABSTAND_S`` (vom App-Einstellungen-
    Regler gesetzt), sonst die Vorgabe von 3 Stunden."""
    roh = os.environ.get("STUDYSYNC_PRUEFABSTAND_S")
    if roh is None:
        return 3 * 3600.0
    try:
        wert = float(roh)
    except (TypeError, ValueError):
        return 3 * 3600.0
    return max(0.0, wert)


# Nicht öfter als alle X Stunden dieselbe Datei überhaupt nachschauen, wenn
# die letzte Prüfung "unverändert" ergab. Der Wert begrenzt die Last auf den
# Server (ILIAS fragt pro Datei nur noch selten an) und verzögert die
# Entdeckung eines Silent Updates um höchstens diese Dauer.
# Übersteuerbar per Umgebungsvariable (Einstellungen → Wartung/Netz).
MIN_PRUEFABSTAND_S: float = _pruefabstand_aus_umgebung()

_CACHE: "MetaCache | None" = None
_CACHE_LOCK = threading.Lock()


def standard_pfad() -> Path:
    """Cache-Datei neben `config.json`; `STUDYSYNC_HTTP_META` überschreibt sie."""
    aus_umgebung = os.environ.get("STUDYSYNC_HTTP_META")
    if aus_umgebung:
        return Path(aus_umgebung).expanduser()
    return Path(__file__).resolve().parent.parent / ".http_meta.json"


class MetaCache:
    """Thread-sicherer Cache der HTTP-Validatoren je Zielpfad.

    Schreibweise wie `versions.DateiHashCache`: Änderungen werden gesammelt
    und über den aktuellen Plattenstand gelegt, damit zwei Prozesse (App und
    LaunchAgent) sich nicht gegenseitig Einträge wegwerfen.
    """

    def __init__(self, pfad: Path):
        self._pfad = Path(pfad)
        self._lock = threading.Lock()
        self._daten: dict[str, dict] = {}
        self._offen: dict[str, dict | None] = {}
        self._laden()

    def _laden(self) -> None:
        try:
            with open(self._pfad, encoding="utf-8") as fh:
                daten = json.load(fh)
            if isinstance(daten, dict):
                self._daten = {k: v for k, v in daten.items() if isinstance(v, dict)}
        except Exception:
            self._daten = {}

    def _merk(self, schluessel: str, wert: dict | None) -> None:
        if wert is None:
            self._daten.pop(schluessel, None)
        else:
            self._daten[schluessel] = wert
        self._offen[schluessel] = wert

    def hole(self, schluessel: str) -> dict | None:
        with self._lock:
            eintrag = self._daten.get(schluessel)
            return dict(eintrag) if isinstance(eintrag, dict) else None

    def merke(self, schluessel: str, url: str | None = None, *,
              etag: str | None = None, last_modified: str | None = None,
              size: int | None = None, inhalt_sha256: str | None = None) -> None:
        """Trägt die Validatoren der gerade gelesenen Antwort ein.

        Nur nicht-leere Werte überschreiben: Ein HEAD, der heute keinen ETag
        liefert, darf den von gestern nicht wegwerfen – ein veralteter ETag
        ist unschädlich (die Gegenstelle antwortet bei geändertem Inhalt
        ohnehin mit 200), ein gelöschter dagegen kostet wieder den 304.
        """
        with self._lock:
            neu = dict(self._daten.get(schluessel) or {})
            if url is not None:
                neu["url"] = url
            if etag:
                neu["etag"] = etag.strip()
            if last_modified:
                neu["last_modified"] = last_modified.strip()
            if size is not None and int(size) > 0:
                neu["size"] = int(size)
            if inhalt_sha256:
                neu["inhalt_sha256"] = inhalt_sha256
            neu["geprueft"] = time.time()
            self._merk(schluessel, neu)
            self._schreibe()

    def pruefzeit(self, schluessel: str) -> float:
        """Zeitpunkt der letzten Prüfung (0.0, wenn nie geprüft)."""
        with self._lock:
            eintrag = self._daten.get(schluessel) or {}
        try:
            return float(eintrag.get("geprueft") or 0.0)
        except (TypeError, ValueError):
            return 0.0

    def aufraeumen(self, vorhandene_pfade: set[str]) -> int:
        """Entfernt Einträge, deren Ziel nicht mehr in `vorhandene_pfade` ist."""
        with self._lock:
            treffer = [k for k in self._daten if k not in vorhandene_pfade]
            for k in treffer:
                self._merk(k, None)
            if treffer:
                self._schreibe()
            return len(treffer)

    def _schreibe(self) -> None:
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
                    json.dump(self._daten, fh, ensure_ascii=False,
                              sort_keys=True, indent=2)
                    fh.flush()
                    os.fsync(fh.fileno())
                os.replace(tmp, self._pfad)
            except Exception:
                try:
                    tmp.unlink()
                except Exception:
                    pass
                self._offen = offen


def holen() -> MetaCache:
    """Prozessweiter Singleton (s. `versions.holen` – gleiche Begründung)."""
    global _CACHE
    with _CACHE_LOCK:
        if _CACHE is None:
            _CACHE = MetaCache(standard_pfad())
        return _CACHE


def reset() -> None:
    """Singleton verwerfen – für Tests und für einen frischen Lauf."""
    global _CACHE
    with _CACHE_LOCK:
        _CACHE = None


# --- öffentliche Prüf-Helfer ----------------------------------------------


def header(headers, name: str) -> str:
    """HTTP-Header fallunabhängig lesen (`headers` ist ein dict)."""
    if not headers:
        return ""
    such = name.lower()
    for k, v in headers.items():
        if str(k).lower() == such:
            return str(v) if v is not None else ""
    return ""


def konditions_headers(schluessel: str, url: str) -> dict:
    """``If-None-Match``/``If-Modified-Since`` für diese URL (sonst leer).

    Nur wenn die gespeicherte URL zur angefragten passt: Validatoren einer
    anderen Ressource an einen fremden Endpunkt zu schicken, wäre nicht nur
    wirkungslos, sondern bei 304 fatal – wir würden eine geänderte Datei für
    unverändert halten.
    """
    eintrag = holen().hole(schluessel)
    if not eintrag:
        return {}
    # Fehlt im Eintrag die URL, obwohl der Aufrufer eine verlangt, passen die
    # Validatoren nicht sicher zu dieser Ressource – leer lassen (Bug 50).
    if url and eintrag.get("url") != url:
        return {}
    etag = (eintrag.get("etag") or "").strip()
    if etag:
        return {"If-None-Match": etag}
    last_modified = (eintrag.get("last_modified") or "").strip()
    if last_modified:
        return {"If-Modified-Since": last_modified}
    return {}


def schnell_unveraendert(schluessel: str, ziel: Path, url: str | None = None) -> bool:
    """True, wenn für diese Datei kürzlich geprüft wurde und alles passte.

    Der Netzwerk-freie Ausweg für Server ohne ETag/Last-Modified: wurde die
    Datei innerhalb von :data:`MIN_PRUEFABSTAND_S` kontrolliert und ist sie
    lokal unverändert vorhanden, wird nicht noch einmal nachgefragt. Das ist
    die Stelle, an der aus einem HEAD je Datei je Sync ein HEAD alle X
    Stunden wird – und aus 400 Ordner-Aufrufen deutlich weniger.

    `url` schützt davor, dass ein umgeschalteter Quellen-Link für die
    Dauer des Intervalls weiterhin als „unverändert“ gilt.
    """
    if not ziel.is_file():
        return False
    if not lokal_bestaetigt(schluessel, ziel):
        return False
    eintrag = holen().hole(schluessel)
    if not eintrag:
        return False
    if url and eintrag.get("url") != url:
        return False
    try:
        pruefzeit = float(eintrag.get("geprueft") or 0.0)
    except (TypeError, ValueError):
        return False
    if pruefzeit <= 0:
        return False
    return (time.time() - pruefzeit) < MIN_PRUEFABSTAND_S


def lokal_bestaetigt(schluessel: str, ziel: Path) -> bool:
    """Downloadbestand oder inhaltlich bestätigte Nutzerdatei, ohne Besitznahme.

    Bei Nutzerdateien den tatsächlichen Inhalt prüfen: Eigene Änderungen
    dürfen auch bei noch gültigem ETag niemals als Serverfassung gelten.
    """
    if not ziel.is_file():
        return False
    if versions.ist_sync_eigentum(ziel):
        return True
    erwartet = (holen().hole(schluessel) or {}).get("inhalt_sha256")
    if not erwartet:
        return False
    try:
        return versions.datei_sha256(ziel) == erwartet
    except OSError:
        return False


def gleicht(schluessel: str, ziel: Path, *, url: str | None = None,
            etag: str | None = None, last_modified: str | None = None,
            size: int | None = None) -> bool:
    """True, wenn die lokal bekannten Validatoren zu frisch gelesenen passen.

    `etag`/`last_modified`/`size` stammen aus dem PROPFIND-Listing
    (Nextcloud) oder der HEAD-Antwort (ILIAS) – die Datei selbst wird dabei
    nicht geladen.

    Entschieden wird ausschließlich über einen echten Validator (`etag` oder
    `last_modified`). Gleiche Bytezahl allein beweist nicht, dass sich nichts
    geändert hat (gleiche Länge, anderer Inhalt) – `size` wird deshalb nur
    mitgeschrieben, nie als alleiniger Beweis gewertet. Für Server ohne
    Validator ist :func:`schnell_unveraendert` der Hebel.
    """
    if not lokal_bestaetigt(schluessel, ziel):
        return False
    eintrag = holen().hole(schluessel)
    if not eintrag:
        return False
    if url and eintrag.get("url") != url:
        return False

    frisch_etag = (etag or "").strip()
    frisch_lm = (last_modified or "").strip()
    bekannt_etag = (eintrag.get("etag") or "").strip()
    bekannt_lm = (eintrag.get("last_modified") or "").strip()

    if frisch_etag:
        return bool(bekannt_etag) and frisch_etag == bekannt_etag
    if frisch_lm:
        return bool(bekannt_lm) and frisch_lm == bekannt_lm
    return False


def merke(schluessel: str, url: str | None = None, **kwargs) -> None:
    """Alias für `holen().merke(...)` (kürzere Aufruferseite)."""
    holen().merke(schluessel, url, **kwargs)


def pruefzeit(schluessel: str) -> float:
    return holen().pruefzeit(schluessel)


def aufraeumen(auch_pfade: set[str] | None = None) -> int:
    """Räumt Einträge zu Zielen auf, die es nicht mehr gibt.

    `auch_pfade` ist die Menge der noch existierenden Cache-Schlüssel aus
    `versions`; fehlt sie, wird nichts entfernt (lieber wachsen lassen als
    Gutes wegwerfen).
    """
    if auch_pfade is None:
        return 0
    return holen().aufraeumen(auch_pfade)

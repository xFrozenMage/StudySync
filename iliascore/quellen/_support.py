"""Laufzeit-Hilfen, die allen Quellen-Plugins gemeinsam dienen.

Zwei Dinge stecken hier drin, die jedes Plugin sonst selbst bauen müsste:

1. Zugangsdaten pro Quelle von stdin (``zugangsdaten(quelle)``).
2. Eine einfache Cookie-Sitzung als Basis für ``auth="form_login"``-Quellen.

Neue Login-Quellen erben also typischerweise nur noch von ``EinfacheSitzung``
und implementieren ``login()`` + ``sync_fach()``.
"""
from __future__ import annotations

import http.cookiejar
import json
import os
import sys
import time
import urllib.parse
import urllib.request
from pathlib import Path

from .. import downloadlimit, tls

# Gecachte Zugangsdaten: {quelle: (benutzer, passwort)}.
_CREDENTIALS: dict[str, tuple[str, str]] | None = None


def _lese_stdin() -> dict[str, tuple[str, str]]:
    """Liest den Credential-Block von stdin.

    Format (neu): eine Zeile JSON
        {"ilias": {"benutzer": "df209", "passwort": "..."}, "moodle": {...}}
    Format (alt, weiterhin gültig): zwei Zeilen Benutzername, Passwort – die
    gelten dann für jede Quelle, die danach fragt.

    Interaktives Terminal (isatty): garantiert kein blockierendes ``read()``
    – sonst hängt ``run.py endungen`` auf EOF und wartet ewig auf Eingabe.
    """
    try:
        if sys.stdin.isatty():
            return {}
        roh = sys.stdin.read()
    except Exception:  # noqa: BLE001
        return {}
    if not roh or not roh.strip():
        return {}
    erste, _, rest = roh.partition("\n")
    try:
        daten = json.loads(erste.strip())
        if isinstance(daten, dict):
            out: dict[str, tuple[str, str]] = {}
            for q, eintrag in daten.items():
                if not isinstance(eintrag, dict):
                    continue
                u = str(eintrag.get("benutzer", "") or "")
                p = str(eintrag.get("passwort", "") or "")
                if u and p:
                    out[str(q)] = (u, p)
            return out
    except (ValueError, TypeError):
        pass
    # Altformat: erste Zeile Benutzername, zweite Passwort.
    benutzer = erste.strip()
    passwort = rest.split("\n", 1)[0].strip() if rest else ""
    if benutzer and passwort:
        return {"*": (benutzer, passwort)}
    return {}


def zugangsdaten(quelle: str) -> tuple[str, str]:
    """(Benutzer, Passwort) für eine Quelle – ("", "") wenn nichts hinterlegt.

    Wird pro Prozess nur einmal von stdin gelesen und dann gepuffert, damit
    mehrere Quellen im selben Lauf sicher dieselben Daten sehen.
    """
    global _CREDENTIALS
    if _CREDENTIALS is None:
        _CREDENTIALS = _lese_stdin()
    eintrag = _CREDENTIALS.get(quelle) or _CREDENTIALS.get("*")
    return eintrag if eintrag else ("", "")


def credential_vorhanden(quelle: str) -> bool:
    u, p = zugangsdaten(quelle)
    return bool(u and p)


def host_erreichbar(host: str, port: int = 443, timeout: float = 5.0) -> bool:
    """Kurzer TCP-Check, bevor eine teure Sitzung aufgebaut wird."""
    import socket

    try:
        with socket.create_connection((host, port), timeout=timeout):
            return True
    except OSError:
        return False


def pruefe_wartung(url: str, status: int | None, body: bytes | str | None,
                   content_type: str = "") -> None:
    """Hebt ``wartung.WartungFehler``, wenn eine Antwort eine Wartungsseite ist.

    Für Quellen außerhalb von ILIAS gedacht: Sie liefern dieselbe
    Verfügbarkeits-/Wartungsseite manchmal mitten im Sync. Dann gilt für die
    ganze Quelle dasselbe Wartungsfenster, statt dass Datei für Datei
    fehlschlägt.
    """
    from urllib.parse import urlparse

    from .. import wartung

    host = (urlparse(url).hostname or "").lower()
    if not host:
        return
    befund = wartung.befund_aus_html(
        body, host=host, status=status, content_type=content_type,
        url=url, min_punkte=3)
    if befund is not None:
        wartung.melde_wartung(befund)
        raise wartung.WartungFehler(befund)


class EinfacheSitzung:
    """Cookie-Sitzung mit 0600-Sessiondatei – Basis für form_login-Quellen.

    Erledigt das, was fast jede HTTP-Anmeldung braucht: Cookie-Jar, TLS,
    Persistenz der Cookies und ein einfaches GET/POST mit Formular-Encoding.
    """

    session_datei_name = "session_quelle.json"
    _USER_AGENT = "StudySync/0.1"

    def __init__(self, host: str, session_file: Path | str | None = None,
                 session_name: str | None = None):
        self.host = host.rstrip("/")
        self._basis = f"https://{self.host}"
        pfad = session_file
        if pfad is None:
            hier = Path(__file__).resolve().parent.parent.parent
            name = session_name or self.session_datei_name
            pfad = hier / name
        self.session_file = Path(pfad)
        self.cookie_jar = http.cookiejar.CookieJar()
        self._opener = self._bau_opener()
        self.lade()

    # --- Aufbau -------------------------------------------------------

    def _bau_opener(self) -> urllib.request.OpenerDirector:
        handler = urllib.request.HTTPCookieProcessor(self.cookie_jar)
        ssl_ctx = tls.default_ssl_context()
        https_handler = urllib.request.HTTPSHandler(context=ssl_ctx)
        return urllib.request.build_opener(handler, https_handler)

    # --- Persistenz ---------------------------------------------------

    def lade(self) -> bool:
        if not self.session_file.exists():
            return False
        try:
            daten = json.loads(self.session_file.read_text(encoding="utf-8"))
            for name, wert in (daten.get("cookies") or {}).items():
                self.cookie_jar.set_cookie(http.cookiejar.Cookie(
                    version=0, name=name, value=wert, port=None, port_specified=False,
                    domain=self.host, domain_specified=True, domain_initial_dot=False,
                    path="/", path_specified=True, secure=True, expires=None,
                    discard=False, comment=None, comment_url=None, rest={}, rfc2109=False,
                ))
            return True
        except Exception:  # noqa: BLE001
            return False

    def speichere(self) -> None:
        from ..config import atomic_write_text

        cookies = {
            c.name: c.value for c in self.cookie_jar
            if c.domain in (self.host, f".{self.host}")
        }
        self.session_file.parent.mkdir(parents=True, exist_ok=True)
        atomic_write_text(self.session_file, json.dumps(
            {"cookies": cookies, "saved_at": time.time()}, indent=2))
        try:
            os.chmod(self.session_file, 0o600)
        except OSError:
            pass

    # --- Cookies ------------------------------------------------------

    def cookie(self, name: str) -> str | None:
        for c in self.cookie_jar:
            if c.name == name and c.domain in (self.host, f".{self.host}"):
                return c.value
        return None

    # --- HTTP ---------------------------------------------------------

    def _request(self, url: str, method: str = "GET", daten: dict | None = None,
                 referer: str | None = None, timeout: float = 30.0) -> str:
        body = urllib.parse.urlencode(daten).encode("utf-8") if daten is not None else None
        req = urllib.request.Request(url, data=body, method=method)
        req.add_header("User-Agent", self._USER_AGENT)
        if referer:
            req.add_header("Referer", referer)
        with self._opener.open(req, timeout=timeout) as resp:
            # Nicht read() ohne Maß: eine Seitenantwort ist eine Liste wie jede
            # andere und bekommt dieselbe Obergrenze.
            return downloadlimit.lies_listung(resp).decode("utf-8", "replace")

    def hole(self, url_or_pfad: str, referer: str | None = None, timeout: float = 30.0) -> str:
        return self._request(self._voll(url_or_pfad), "GET", None, referer, timeout)

    def sende(self, url_or_pfad: str, daten: dict, referer: str | None = None,
              timeout: float = 30.0) -> str:
        return self._request(self._voll(url_or_pfad), "POST", daten, referer, timeout)

    def _voll(self, url_or_pfad: str) -> str:
        if url_or_pfad.startswith("http://") or url_or_pfad.startswith("https://"):
            return url_or_pfad
        return self._basis + (url_or_pfad if url_or_pfad.startswith("/") else "/" + url_or_pfad)

    # --- Von Plugins zu überschreiben ---------------------------------

    def ist_angemeldet(self) -> bool:
        """True, wenn die gespeicherte Sitzung noch gültig ist."""
        raise NotImplementedError

    def login(self, benutzer: str, passwort: str) -> bool:
        raise NotImplementedError

    def anmelde_sitzung(self, quelle: str) -> bool:
        """Sitzung einmal herstellen: vorhandene nutzen, sonst einloggen.

        ``quelle`` ist die Kennung aus QUELLE – sie bestimmt, welche
        Zugangsdaten aus dem Credential-Block verwendet werden.
        """
        if self.ist_angemeldet():
            return True
        u, p = zugangsdaten(quelle)
        if not u or not p:
            return False
        return self.login(u, p)


# --- Datei-Regeln pro Quelle -----------------------------------------
#
# Endungsauswahl und Stichwort-Ausschluss gehören an die Quellen-Bindung,
# nicht ans Fach: zwei Quellen desselben Fachs sollen unterschiedliche
# Dateien liefern dürfen. Jedes Plugin filtert damit vor dem Transfer, damit
# die Auswahl wirklich etwas einspart und nicht nur die Sortierung verändert.

def dateiregeln(fach: dict) -> dict:
    """Die Datei-Regeln aus der Quellen-Sicht (siehe config.fuer_quelle)."""
    regeln = fach.get("dateiregeln")
    return regeln if isinstance(regeln, dict) else {}


def gewaehlte_endungen(fach: dict) -> set[str] | None:
    """Die vom Nutzer gewählten Endungen dieser Bindung – None = keine Wahl.

    Bei None gelten die Standardregeln der Quelle.
    """
    endungen = dateiregeln(fach).get("endungen")
    if endungen is None:
        return None
    from ..filetypes import erlaubte_endungen

    return erlaubte_endungen(endungen)


def ueberspringgrund(name: str, fach: dict) -> str | None:
    """None = herunterladen, sonst der Grund für die Skip-Zeile.

    Der Pfad zählt mit, nicht nur der Dateiname: bei Nextcloud und Daphne
    trägt der Ordnername die Information ("Uebungsblaetter/Loesung.pdf").
    """
    from ..filetypes import datei_ueberspringen, endung_erlaubt

    regeln = dateiregeln(fach)
    if regeln.get("endungen") is None and not endung_erlaubt(name):
        return "Audio/Video im Standard abgewählt"
    return datei_ueberspringen(name, regeln)


def melde_uebersprungen(name: str, grund: str) -> None:
    """Einheitliche Skip-Zeile über alle Quellen.

    Ein gemeinsames Format, weil die App und `logs/letzter_sync.txt` die Zeilen
    nicht unterscheiden können – eine Quelle, die ihre Gründe anders meldet,
    wäre für den Nutzer unsichtbar.
    """
    print(f"  [überspringen] {name} ({grund})")

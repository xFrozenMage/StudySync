"""Klausurendatenbank (KlaDaBa) Anbindung für die Universität Freiburg (db.fachschaft.tf).

Ermöglicht das Suchen, Auflisten und Herunterladen von Altklausuren,
Gedächtnisprotokollen, Zusammenfassungen und Prüfungsmaterialien der Fachschaft
der Technischen Fakultät (TF).

Architektur & Features:
- Öffentliche Suche & Metadaten (479 Kurse, 315 Dozenten, hunderte Submissions)
- Sichere Authentifizierung via Janus SSO (LDAP-Proxy zum zentralen RZ-Konto der Uni)
- Session-Caching in session_fachschaft_db.json mit 0600-Rechten
- Automatischer Kurs-Abgleich (Fuzzy-Matching & Alias-Tabelle für Abkürzungen wie AlgoDat, DBIS)
- Strukturierte Ablage nach den Vorgaben:
    Altklausuren & Pruefungsmaterial/
      ├── Altklausuren/<Semester>/
      ├── Gedaechtnisprotokolle/<Semester>/
      └── Zusammenfassungen & Material/<Semester>/
"""
from __future__ import annotations

import difflib
import html
import http.cookiejar
import json
import os
import re
import time
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import asdict, dataclass, field
from html import unescape
from pathlib import Path
from typing import Any, Callable

from . import downloadlimit
from . import hostlimiter
from . import tls
from . import versions
from .tls import _wartezeit

HOST_DB = "db.fachschaft.tf"
BASE_URL = f"https://{HOST_DB}"
SUBMISSION_URL = f"{BASE_URL}/submission/"
JANUS_HOST = "janus.fachschaft.tf"
JANUS_LOGIN_START = f"{BASE_URL}/accounts/janus/login/?process=login"

HERE = Path(__file__).resolve().parent.parent
DEFAULT_SESSION_FILE = HERE / "session_fachschaft_db.json"
COURSES_CACHE_FILE = HERE / "courses_fachschaft_db.json"
LECTURERS_CACHE_FILE = HERE / "lecturers_fachschaft_db.json"
KLADABA_CACHE_FILE = HERE / "kladaba_katalog_cache.json"

MAIN_FOLDER = "Altklausuren & Pruefungsmaterial"
SUBFOLDER_ALTKLAUSUREN = "Altklausuren"
SUBFOLDER_PROTOKOLLE = "Gedaechtnisprotokolle"
SUBFOLDER_MATERIAL = "Zusammenfassungen & Material"
SUBFOLDER_ALLE = "Alle Altklausuren (Übersicht)"

# Wartezeit zwischen Downloads (s) – schützt den Server vor Überlastung
DOWNLOAD_DELAY_S: float = 0.4

# --- Server-freundliches Abrufen -------------------------------------------
# Der Server ist ein selbst betriebenes Hochschul-Angebot; die Detailseiten
# der Submissions werden sonst ohne Pause nacheinander abgerufen.
FETCH_MIN_ABSTAND_S: float = 0.4
FETCH_VERSUCHE: int = 3
FETCH_BACKOFF_S: float = 2.0
_WARTBARE_HTTP_STATUS = {408, 429, 500, 502, 503, 504}

# Sicherheitsnetz gegen eine kaputte Seitenzahl: die Datenbank hat 20 Zeilen je
# Seite, 25 Seiten sind also bereits 500 Einträge – das reicht für alles, was
# es dort an einem Kurs gibt.
MAX_SUBMISSION_PAGES: int = 25

# Der Katalog braucht pro Seite einen Request mit 0,4 s Abstand, ein Kurs wie
# „Algorithmen und Datenstrukturen“ vier Seiten – zusammen gut vier Sekunden,
# davon gut zwei rein Serverzeit. Deshalb liegt der Katalog auf der Platte.
#
# Der Cache wird trotzdem regelmäßig geprüft, aber billig: Seite 1 genügt als
# Fingerabdruck, weil die Liste neuesten-zuerst sortiert ist. Was sich ändert,
# verschiebt sich auf Seite 1. Ein neuer Eintrag auf einer alten Seite dagegen
# nicht – fällt aber auch nicht auf, weil erst der Download die Detailseite
# liest und dort eine neue Datei sofort mitnimmt.
KLADABA_CACHE_MAX_AGE_S: float = 6 * 3600

_HREF_RE = re.compile(r'<a\s+[^>]*href=["\']([^"\']+)["\'][^>]*>(.*?)</a>', re.IGNORECASE | re.DOTALL)
_CSRF_INPUT_RE = re.compile(r'name=["\']csrfmiddlewaretoken["\']\s+value=["\']([^"\']+)["\']', re.IGNORECASE)
_DOWNLOAD_LINK_RE = re.compile(r'href=["\'](/download/\d+)["\'][^>]*>(.*?)</a>', re.IGNORECASE | re.DOTALL)

# Bekannte Fach-Aliase für TF-Studiengänge (Informatik, MST, ESE, SSE)
KNOWN_COURSE_ALIASES: dict[str, str] = {
    "algodat": "Algorithmen und Datenstrukturen",
    "algo dat": "Algorithmen und Datenstrukturen",
    "ad": "Algorithmen und Datenstrukturen",
    "algotheo": "Algorithmentheorie",
    "algo theo": "Algorithmentheorie",
    "at": "Algorithmentheorie",
    "dbis": "Datenbanken und Informationssysteme",
    "db": "Datenbanken und Informationssysteme",
    "rn": "Rechnernetze und Telematik",
    "rechnernetze": "Rechnernetze und Telematik",
    "syssoft": "Systemsoftware",
    "bs": "Betriebssysteme",
    "swt": "Softwaretechnik",
    "se": "Software Engineering",
    "gti": "Grundlagen der Theoretischen Informatik",
    "ti": "Technische Informatik",
    "ra": "Rechnerarchitektur",
    "la": "Lineare Algebra",
    "linalg": "Lineare Algebra",
    "ana": "Analysis",
    "afm": "Angewandte Festkörpermechanik",
    "mst": "Mikrosystemtechnik",
    "ese": "Embedded Systems Engineering",
    "sse": "Sustainable Systems Engineering",
}


@dataclass
class KlaDaBaFile:
    file_id: int
    url: str
    filename: str
    size_str: str = ""


@dataclass
class Submission:
    id: int
    semester: str
    type_name: str
    course_name: str
    lecturer_name: str
    detail_url: str
    subtype: str = ""
    files: list[KlaDaBaFile] = field(default_factory=list)
    comment: str = ""

    def to_dict(self) -> dict[str, Any]:
        d = asdict(self)
        category, sem_folder = categorize_submission(self.type_name, self.semester)
        d["category"] = category
        d["semester_folder"] = sem_folder
        return d

    @classmethod
    def from_dict(cls, d: dict[str, Any]) -> "Submission":
        return cls(
            id=int(d["id"]),
            semester=d.get("semester", ""),
            type_name=d.get("type_name", ""),
            course_name=d.get("course_name", ""),
            lecturer_name=d.get("lecturer_name", ""),
            detail_url=d.get("detail_url", ""),
            subtype=d.get("subtype", "") or "",
            files=[KlaDaBaFile(**f) for f in (d.get("files") or [])],
            comment=d.get("comment", "") or "",
        )


class AuthenticationRequiredError(Exception):
    """Signalisiert, dass für den Download eine Anmeldung über Janus SSO erforderlich ist."""


class LoginFehler(Exception):
    """Signalisiert fehlgeschlagenen Janus-Login (z. B. falsches Passwort)."""


def normalize_semester(semester: str) -> str:
    """Normalisiert Semesterangaben wie 'WiSe 2021/22' zu 'WiSe 2021-22' für saubere Ordnerpfade."""
    s = (semester or "").strip()
    if not s:
        return "Ohne Semester"
    # Ersetze Slash durch Bindestrich (z. B. 2021/22 -> 2021-22)
    s = s.replace("/", "-")
    # Bereinige mehrfache Leerzeichen
    s = re.sub(r"\s+", " ", s)
    return s


def categorize_submission(type_name: str, semester: str) -> tuple[str, str]:
    """Teilt eine Submission in eine der drei Hauptkategorien und einen Semesterordner ein.

    Liefert: (Hauptkategorie, Semesterordner)
    Kategorien:
    - 'Altklausuren' (Klausuren, Probeklausuren, Prüfungsfragen, Übungen aus KlaDaBa)
    - 'Gedaechtnisprotokolle' (Mündliche Prüfungsprotokolle, Laborprotokolle)
    - 'Zusammenfassungen & Material' (Zusammenfassungen, Skripte, Notizen, Distributionen)
    """
    tn = (type_name or "").lower()
    sem_folder = normalize_semester(semester)

    if any(k in tn for k in ("protocol", "protokoll")):
        return SUBFOLDER_PROTOKOLLE, sem_folder
    elif any(k in tn for k in ("summary", "zusammenfassung", "script", "skript", "distribution", "notizen")):
        return SUBFOLDER_MATERIAL, sem_folder
    else:
        # Standard: Exam, Mock-Exam, Questions, Exercise etc.
        return SUBFOLDER_ALTKLAUSUREN, sem_folder


# Titel und Anfangsbuchstaben, die in Dozentennamen stehen, aber nichts zur
# Unterscheidung beitragen. "Prof. Dr. F. Kuhn" und "Dr. Kuhn" sind derselbe
# Mensch – und "Prof" darf niemals als Suchbegriff für einen anderen Dozenten
# durchrutschen (sonst passt er auf jeden Namen im Katalog).
_TITEL = {
    "prof", "professeur", "professor", "dr", "doctor", "dipl", "ing", "inform",
    "rer", "nat", "phil", "msc", "bsc", "ba", "ma", "mb", "mba", "st", "hon",
    "apl", "pd", "priv", "doz", "senior", "junior", "private", "lecturer",
    "lektor", "andere", "other", "none", "und", "and",
}


def name_tokens(name: str) -> list[str]:
    """Zerlegt einen Dozentennamen in vergleichbare, aussagekräftige Token.

    Titel ("Prof.", "Dr.") und reine Initialen ("F.") fallen weg, damit
    "Prof. Dr. F. Kuhn", "Dr. Kuhn" und "F. Kuhn" dasselbe ergeben. Der letzte
    verbleibende Token ist der Nachname und damit das stärkste Merkmal.
    """
    roh = re.findall(r"[a-zäöüß]+", (name or "").lower())
    return [t for t in roh if t not in _TITEL and len(t) > 1]


def _namen_ueberlappen(a: str, b: str) -> bool:
    """True, wenn zwei Dozentenangaben dieselbe Person bezeichnen können."""
    ta, tb = name_tokens(a), name_tokens(b)
    if not ta or not tb:
        # Ohne aussagekräftigen Namen (z. B. "- Andere -") nur der rohe Text.
        return (a or "").strip().lower() == (b or "").strip().lower()
    if ta == tb:
        return True
    # Nachname identisch -> dieselbe Person (Schreibweise der Vornamen egal).
    if ta[-1] == tb[-1]:
        return True
    # Beide vollständig, aber disjunkt -> verschiedene Personen. Das ist der
    # Fall, der den alten Token-Filter ruiniert hat: "Prof. Dr. Kuhn" gegen
    # "Prof. Dr. F. Kuhn" teilte das Token "Prof" und traf damit jeden.
    return False


def split_lecturers(raw: str) -> list[str]:
    """Zerlegt ein Dozentenfeld in einzelne Namen ("A, B" / "A und B")."""
    if not raw:
        return []
    teile = re.split(r"\s*,\s*|\s+und\s+|\s*&\s*", raw)
    return [t.strip() for t in teile if t.strip()]


def filter_submissions(
    submissions: list[Submission],
    lecturer_names: list[str] | None = None,
    categories: list[str] | None = None,
) -> list[Submission]:
    """Filtert Submissions nach Dozent und/oder Kategorie.

    Dozenten-Filter: Ein Eintrag bleibt, wenn einer seiner Dozenten zum
    gewünschten Namen passt (siehe `_namen_ueberlappen`). Die App übergibt die
    Namen exakt so, wie sie in der Liste stehen – deshalb genügt dieser
    Vergleich, und es gibt keine Meint-durch-Fehlgriff-Fälle mehr.
    """
    ergebnis = list(submissions)

    if lecturer_names:
        ziele = [n for n in lecturer_names if (n or "").strip()]
        if ziele:
            gefiltert = []
            for sub in ergebnis:
                kandidaten = split_lecturers(sub.lecturer_name) or [sub.lecturer_name]
                if any(_namen_ueberlappen(sub_name, ziel)
                       for sub_name in kandidaten for ziel in ziele):
                    gefiltert.append(sub)
            ergebnis = gefiltert

    if categories:
        gewuenscht = {c.strip().lower() for c in categories if (c or "").strip()}
        if gewuenscht:
            ergebnis = [s for s in ergebnis
                        if categorize_submission(s.type_name, s.semester)[0].lower() in gewuenscht]

    return ergebnis


class FachschaftDBSession:
    """Verwaltet Login, OAuth-Handshake und Downloads für db.fachschaft.tf."""

    def __init__(self, session_file: Path | str | None = None):
        self.session_file = Path(session_file or DEFAULT_SESSION_FILE)
        self.cookie_jar = http.cookiejar.CookieJar()
        self._opener: urllib.request.OpenerDirector | None = None
        self._letzter_request_ts = 0.0
        self._rebuild_opener()
        self.load()

    def _rebuild_opener(self) -> None:
        handler = urllib.request.HTTPCookieProcessor(self.cookie_jar)
        ssl_ctx = tls.default_ssl_context()
        https_handler = urllib.request.HTTPSHandler(context=ssl_ctx)
        self._opener = urllib.request.build_opener(handler, https_handler)

    def load(self) -> bool:
        """Lädt gespeicherte Cookies aus session_fachschaft_db.json."""
        if not self.session_file.exists():
            return False
        try:
            data = json.loads(self.session_file.read_text(encoding="utf-8"))
            cookies = data.get("cookies", [])
            for c_info in cookies:
                c = http.cookiejar.Cookie(
                    version=0,
                    name=c_info["name"],
                    value=c_info["value"],
                    port=None,
                    port_specified=False,
                    domain=c_info["domain"],
                    domain_specified=True,
                    domain_initial_dot=c_info["domain"].startswith("."),
                    path=c_info.get("path", "/"),
                    path_specified=True,
                    secure=c_info.get("secure", True),
                    expires=c_info.get("expires"),
                    discard=False,
                    comment=None,
                    comment_url=None,
                    rest={},
                    rfc2109=False,
                )
                self.cookie_jar.set_cookie(c)
            # Authentifiziert, wenn sessionid für db.fachschaft.tf vorhanden ist
            return self.has_db_session()
        except Exception:
            return False

    def save(self) -> None:
        """Speichert alle relevanten Cookies atomar und mit 0600-Rechten."""
        cookies = []
        for c in self.cookie_jar:
            if any(dom in c.domain for dom in (HOST_DB, JANUS_HOST)):
                cookies.append({
                    "name": c.name,
                    "value": c.value,
                    "domain": c.domain,
                    "path": c.path,
                    "secure": c.secure,
                    "expires": c.expires,
                })
        data = {
            "cookies": cookies,
            "saved_at": time.time(),
        }
        self.session_file.parent.mkdir(parents=True, exist_ok=True)
        raw = json.dumps(data, indent=2)
        from .config import atomic_write_text

        atomic_write_text(self.session_file, raw)
        try:
            os.chmod(self.session_file, 0o600)
        except OSError:
            pass

    def get_cookie(self, name: str, domain_substring: str = HOST_DB) -> str | None:
        for c in self.cookie_jar:
            if c.name == name and domain_substring in c.domain:
                return c.value
        return None

    def has_db_session(self) -> bool:
        return bool(self.get_cookie("sessionid", HOST_DB))

    def fetch(self, url: str, referer: str | None = None, timeout: float = 25.0) -> tuple[int, str, str]:
        """Führt einen GET-Request aus. Liefert (status_code, final_url, html_str).

        Rotiert vor jedem Request eine Retries/Backoff-Schleife (transiente
        Status 408/429/5xx) und hält dabei einen Mindestabstand zwischen
        zwei Requests ein (FETCH_MIN_ABSTAND_S), damit die Detailseiten der
        Submissions nicht als Burst auf dem Server landen.
        """
        for versuch in range(1, FETCH_VERSUCHE + 1):
            # Server schonen: Abstand zum vorigen Request wahren.
            jetzt = time.monotonic()
            wartezeit = self._letzter_request_ts + FETCH_MIN_ABSTAND_S - jetzt
            if wartezeit > 0:
                time.sleep(wartezeit)
            # Zusätzlich der zentrale Limiter: Er kennt auch andere Prozesse
            # (App + LaunchAgent) und die Einstellung „Uni-Server schonen“.
            # Der feste Abstand oben bleibt als Untergrenze, damit auch ein
            # abgeschalteter Limiter (Tests) nicht im Sekundentakt fragt.
            hostlimiter.wartez(url)

            req = urllib.request.Request(url, method="GET")
            req.add_header("User-Agent", "StudySync/0.1 (Macintosh; Intel Mac OS X)")
            if referer:
                req.add_header("Referer", referer)
            try:
                with self._opener.open(req, timeout=timeout) as resp:
                    self._letzter_request_ts = time.monotonic()
                    content = resp.read().decode("utf-8", "replace")
                    return resp.status, resp.geturl(), content
            except urllib.error.HTTPError as e:
                self._letzter_request_ts = time.monotonic()
                if e.code in _WARTBARE_HTTP_STATUS and versuch < FETCH_VERSUCHE:
                    time.sleep(_wartezeit(FETCH_BACKOFF_S, versuch, e))
                    continue
                raise
            except (urllib.error.URLError, TimeoutError, ConnectionError, http.client.HTTPException):
                self._letzter_request_ts = time.monotonic()
                if versuch < FETCH_VERSUCHE:
                    time.sleep(_wartezeit(FETCH_BACKOFF_S, versuch))
                    continue
                raise
        raise RuntimeError("fetch(): unerreichbarer Zustand")

    def is_authenticated(self) -> bool:
        """Prüft, ob die aktuelle Session eingeloggt ist (schnelle HEAD/GET-Prüfung)."""
        if not self.has_db_session():
            return False
        try:
            _, final_url, html = self.fetch(BASE_URL, timeout=8.0)
            # Wenn eingeloggt, taucht 'Sign Out' / 'Logout' auf und kein 'Sign In'
            if "/accounts/logout/" in html or "Sign Out" in html:
                return True
            if "Sign In" in html and "/accounts/login/" in html:
                return False
            return True
        except Exception:
            return False

    def login(self, user: str, passwort: str) -> bool:
        """Authentifiziert den Nutzer über das Janus Single-Sign-On mittels RZ-Account.

        Führt den kompletten 3-Wege-OAuth-Handshake automatisiert aus:
        1. GET db.fachschaft.tf/accounts/janus/login/?process=login
           -> Leitet weiter zu janus.fachschaft.tf/accounts/login/?next=...
        2. POST janus.fachschaft.tf/accounts/login/ mit Zugangsdaten & CSRF-Token
        3. Verfolgen des OAuth-Codes zurück zu db.fachschaft.tf/accounts/janus/login/callback/
        4. Speichern der erhaltenen sessionid in session_fachschaft_db.json
        """
        user = (user or "").strip()
        passwort = (passwort or "").strip()
        if not user or not passwort:
            raise LoginFehler("Benutzername und Passwort dürfen nicht leer sein.")

        # Schritt 1: OAuth-Start aufrufen und Weiterleitung zu Janus folgen
        try:
            _, janus_login_url, login_page_html = self.fetch(JANUS_LOGIN_START, timeout=15.0)
        except Exception as e:
            raise LoginFehler(f"Janus-Loginseite konnte nicht aufgerufen werden ({e}).")

        # Prüfen, ob wir bereits eingeloggt waren und schon zurück auf db.fachschaft.tf sind
        parsed_login = urllib.parse.urlparse(janus_login_url)
        if parsed_login.hostname == HOST_DB and self.has_db_session():
            self.save()
            return True

        # CSRF-Token aus Formular oder Cookie extrahieren
        csrf_m = _CSRF_INPUT_RE.search(login_page_html)
        csrf_token = csrf_m.group(1) if csrf_m else self.get_cookie("csrftoken", JANUS_HOST)
        if not csrf_token:
            raise LoginFehler("Kein CSRF-Token auf der Janus-Login-Seite gefunden.")

        # Schritt 2: Formular an Janus senden
        form_data = urllib.parse.urlencode({
            "csrfmiddlewaretoken": csrf_token,
            "login": user,
            "password": passwort,
            "remember": "on",
        }).encode("utf-8")

        post_req = urllib.request.Request(janus_login_url, data=form_data, method="POST")
        post_req.add_header("User-Agent", "StudySync/0.1 (Macintosh; Intel Mac OS X)")
        post_req.add_header("Referer", janus_login_url)
        post_req.add_header("Content-Type", "application/x-www-form-urlencoded")

        try:
            with self._opener.open(post_req, timeout=25.0) as resp:
                final_url = resp.geturl()
                resp_body = resp.read().decode("utf-8", "replace")
        except Exception as e:
            raise LoginFehler(f"Fehler bei der Authentifizierung mit Janus ({e}).")

        # Fehlerüberprüfung
        if "The username and/or password you specified are not correct" in resp_body:
            raise LoginFehler("RZ-Konto Zugangsdaten (Benutzername oder Passwort) nicht korrekt.")

        # Falls ein OAuth-Zustimmungsdialog ("Authorize KlaDaBa?") erscheint:
        if "/o/authorize/" in final_url and 'action="/o/authorize/' in resp_body:
            csrf_auth_m = _CSRF_INPUT_RE.search(resp_body)
            auth_csrf = csrf_auth_m.group(1) if csrf_auth_m else self.get_cookie("csrftoken", JANUS_HOST)
            auth_data = urllib.parse.urlencode({
                "csrfmiddlewaretoken": auth_csrf or "",
                "allow": "Authorize",
            }).encode("utf-8")
            auth_req = urllib.request.Request(final_url, data=auth_data, method="POST")
            auth_req.add_header("Referer", final_url)
            with self._opener.open(auth_req, timeout=15.0) as resp_auth:
                final_url = resp_auth.geturl()

        parsed_final = urllib.parse.urlparse(final_url)
        if (self.has_db_session() or parsed_final.hostname == HOST_DB) and parsed_final.hostname != JANUS_HOST:
            self.save()
            return True

        raise LoginFehler(f"Janus-Login konnte nicht abgeschlossen werden (End-URL: {final_url}).")

    def download_file(
        self,
        url: str,
        dest_path: Path,
        auto_login_creds: tuple[str, str] | None = None,
        progress_cb: Callable[[int, int | None], None] | None = None,
    ) -> Path:
        """Lädt eine Datei von db.fachschaft.tf herunter und speichert sie atomar.

        Wird eine Login-Aufforderung erkannt, versucht die Methode einen Auto-Login,
        sofern Zugangsdaten bereitgestellt wurden.
        """
        full_url = url if url.startswith("http") else f"{BASE_URL}{url}"
        dest_path = Path(dest_path)
        dest_path.parent.mkdir(parents=True, exist_ok=True)
        part_path = dest_path.with_suffix(dest_path.suffix + ".part")

        def _do_request() -> urllib.response.addinfourl:
            hostlimiter.wartez(full_url)
            req = urllib.request.Request(full_url, method="GET")
            req.add_header("User-Agent", "StudySync/0.1 (Macintosh; Intel Mac OS X)")
            req.add_header("Referer", SUBMISSION_URL)
            return self._opener.open(req, timeout=40.0)

        try:
            resp = _do_request()
        except urllib.error.HTTPError as e:
            if e.code in (401, 403) and auto_login_creds:
                self.login(auto_login_creds[0], auto_login_creds[1])
                resp = _do_request()
            else:
                raise

        # Prüfung auf Weiterleitung zum Janus-Login
        parsed_resp = urllib.parse.urlparse(resp.geturl())
        if parsed_resp.hostname == JANUS_HOST or "/accounts/login" in parsed_resp.path:
            if auto_login_creds:
                self.login(auto_login_creds[0], auto_login_creds[1])
                resp = _do_request()
                parsed_after = urllib.parse.urlparse(resp.geturl())
                if parsed_after.hostname == JANUS_HOST or "/accounts/login" in parsed_after.path:
                    raise AuthenticationRequiredError("Janus SSO Login erforderlich für Datei-Download.")
            else:
                raise AuthenticationRequiredError("Janus SSO Login erforderlich für Datei-Download.")

        # Dateiinhalt empfangen und streamen
        total_len = resp.headers.get("Content-Length")
        total_bytes = int(total_len) if total_len and total_len.isdigit() else None
        # Download-Grenze (Bug 34): schon die angekündigte Größe bricht den
        # Download ab, statt Minuten an Bytes zu saugen.
        if downloadlimit.ist_zu_gross(total_bytes):
            raise downloadlimit.ZuGrossError(total_bytes)
        received = 0

        # Sicherheitsprüfung: Wenn der Content-Type text/html ist und die Datei klein ist,
        # handelt es sich möglicherweise um eine Janus-Fehlerseite
        content_type = resp.headers.get("Content-Type", "").lower()
        if "text/html" in content_type and (total_bytes is None or total_bytes < 100_000):
            sample = resp.read()
            if b"Janus" in sample or b"Sign In" in sample or b"login" in sample:
                if not auto_login_creds:
                    raise AuthenticationRequiredError("Janus SSO Login erforderlich (HTML-Login-Antwort erhalten).")
                self.login(auto_login_creds[0], auto_login_creds[1])
                resp = _do_request()
                # Bug 33: Auch die Antwort NACH dem Re-Login muss auf eine
                # Login-Seite geprüft werden – ein fehlgeschlagener Login
                # liefert weiterhin die Janus-Seite, die dann fälschlich als
                # Dateiinhalt gespeichert würde.
                if "text/html" in resp.headers.get("Content-Type", "").lower():
                    sample2 = resp.read()
                    if b"Janus" in sample2 or b"Sign In" in sample2:
                        raise AuthenticationRequiredError("Janus SSO Login fehlgeschlagen.")
                    # Kein Login-Marker: reguläre (kleine) HTML-Datei direkt
                    # ablegen – wie im Nicht-Login-Zweig unten.
                    with open(part_path, "wb") as fh:
                        fh.write(sample2)
                    part_path.replace(dest_path)
                    return dest_path
            else:
                # Trotz HTML als Datei schreiben (manche Skripte/Distributionen sind HTML)
                with open(part_path, "wb") as fh:
                    fh.write(sample)
                part_path.replace(dest_path)
                return dest_path

        try:
            with open(part_path, "wb") as fh:
                while True:
                    chunk = resp.read(64 * 1024)
                    if not chunk:
                        break
                    fh.write(chunk)
                    received += len(chunk)
                    # Chunked-Transfer ohne Content-Length: auch während des
                    # Lesens an der Grenze abbrechen (Bug 34).
                    if downloadlimit.ist_zu_gross(received):
                        raise downloadlimit.ZuGrossError(received)
                    if progress_cb:
                        progress_cb(received, total_bytes)
            part_path.replace(dest_path)
        except Exception:
            if part_path.exists():
                try:
                    part_path.unlink()
                except OSError:
                    pass
            raise

        return dest_path


# ---------------------------------------------------------------------------
# Katalog-Funktionen (Kurse & Dozenten)
# ---------------------------------------------------------------------------

def fetch_courses_and_lecturers(
    session: FachschaftDBSession | None = None,
    force_refresh: bool = False,
) -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
    """Lädt die Liste aller 479 Kurse und 315 Dozenten von db.fachschaft.tf/submission/."""
    # Cache prüfen
    if not force_refresh and COURSES_CACHE_FILE.exists() and LECTURERS_CACHE_FILE.exists():
        try:
            courses = json.loads(COURSES_CACHE_FILE.read_text(encoding="utf-8"))
            lecturers = json.loads(LECTURERS_CACHE_FILE.read_text(encoding="utf-8"))
            if courses and lecturers:
                return courses, lecturers
        except Exception:
            pass

    sess = session or FachschaftDBSession()
    try:
        _, _, html = sess.fetch(SUBMISSION_URL, timeout=15.0)
    except Exception as e:
        # Bei Netzwerkfehler auf alten Cache zurückfallen, falls vorhanden
        if COURSES_CACHE_FILE.exists() and LECTURERS_CACHE_FILE.exists():
            return (
                json.loads(COURSES_CACHE_FILE.read_text(encoding="utf-8")),
                json.loads(LECTURERS_CACHE_FILE.read_text(encoding="utf-8")),
            )
        raise RuntimeError(f"KlaDaBa-Kurskatalog konnte nicht geladen werden ({e}).")

    courses: list[dict[str, Any]] = []
    lecturers: list[dict[str, Any]] = []

    # Kurse parsen
    course_start = html.find('id="id_course"')
    if course_start != -1:
        course_end = html.find("</select>", course_start)
        course_chunk = html[course_start:course_end] if course_end != -1 else html[course_start:]
        for m in re.finditer(r"<option\s+value=['\"](\d+)['\"][^>]*>\s*([^<]+?)\s*</option>", course_chunk):
            cid = int(m.group(1))
            name = m.group(2).strip()
            if name:
                courses.append({"id": cid, "name": name})

    # Dozenten parsen
    lect_start = html.find('id="id_lecturer"')
    if lect_start != -1:
        lect_end = html.find("</select>", lect_start)
        lect_chunk = html[lect_start:lect_end] if lect_end != -1 else html[lect_start:]
        for m in re.finditer(r"<option\s+value=['\"](\d+)['\"][^>]*>\s*([^<]+?)\s*</option>", lect_chunk):
            lid = int(m.group(1))
            name = m.group(2).strip()
            if name:
                lecturers.append({"id": lid, "name": name})

    # Cachen
    from .config import atomic_write_text

    if courses:
        atomic_write_text(COURSES_CACHE_FILE, json.dumps(courses, indent=2, ensure_ascii=False))
    if lecturers:
        atomic_write_text(LECTURERS_CACHE_FILE, json.dumps(lecturers, indent=2, ensure_ascii=False))

    return courses, lecturers


def get_courses() -> list[dict[str, Any]]:
    courses, _ = fetch_courses_and_lecturers()
    return courses


def get_lecturers() -> list[dict[str, Any]]:
    _, lecturers = fetch_courses_and_lecturers()
    return lecturers


def match_course(query: str, courses: list[dict[str, Any]] | None = None) -> dict[str, Any] | None:
    """Findet den passendsten Kurs für einen Fächernamen (inkl. Aliase & Fuzzy-Matching)."""
    q = (query or "").strip().lower()
    if not q:
        return None

    if courses is None:
        courses = get_courses()
    if not courses:
        return None

    # 1. Bekannte Aliase prüfen
    if q in KNOWN_COURSE_ALIASES:
        canonical = KNOWN_COURSE_ALIASES[q].lower()
        for c in courses:
            if c["name"].lower() == canonical:
                return c

    # 2. Exakter Treffer (case-insensitive)
    for c in courses:
        if c["name"].lower() == q:
            return c

    # 3. Substring-Treffer
    for c in courses:
        cn = c["name"].lower()
        if q in cn or cn in q:
            return c

    # 4. Token-Überlappung (z. B. "Datenbanken Informationssysteme" -> "Datenbanken und Informationssysteme")
    q_tokens = set(re.findall(r"\w+", q))
    best_overlap: dict[str, Any] | None = None
    best_count = 0
    for c in courses:
        c_tokens = set(re.findall(r"\w+", c["name"].lower()))
        common = len(q_tokens & c_tokens)
        if common > best_count and common >= 2:
            best_count = common
            best_overlap = c

    if best_overlap:
        return best_overlap

    # 5. Fuzzy Matching mit difflib
    names = [c["name"] for c in courses]
    matches = difflib.get_close_matches(query, names, n=1, cutoff=0.55)
    if matches:
        matched_name = matches[0]
        for c in courses:
            if c["name"] == matched_name:
                return c

    return None


def match_lecturer(query: str, lecturers: list[dict[str, Any]] | None = None) -> dict[str, Any] | None:
    """Findet den passenden Dozenten für einen Namen (z. B. 'Kuhn' -> 'Prof. Dr. F. Kuhn', 'Hannah Bast' -> 'Prof. Dr. H. Bast')."""
    q = (query or "").strip().lower()
    if not q:
        return None

    if lecturers is None:
        lecturers = get_lecturers()

    # 1. Substring-Treffer im vollen Namen
    for l in lecturers:
        if q in l["name"].lower():
            return l

    # 2. Token / Nachnamen-Treffer
    q_tokens = [t for t in re.findall(r"\w+", q) if len(t) > 2]
    for l in lecturers:
        l_tokens = [t for t in re.findall(r"\w+", l["name"].lower()) if len(t) > 2]
        # Wenn der Nachname (letztes Token) übereinstimmt:
        if q_tokens and l_tokens and q_tokens[-1] == l_tokens[-1]:
            return l
        # Wenn mindestens ein signifikantes Token übereinstimmt:
        if any(qt in l_tokens for qt in q_tokens):
            return l

    names = [l["name"] for l in lecturers]
    matches = difflib.get_close_matches(query, names, n=1, cutoff=0.5)
    if matches:
        matched_name = matches[0]
        for l in lecturers:
            if l["name"] == matched_name:
                return l

    return None


# ---------------------------------------------------------------------------
# Submissions & Downloads
# ---------------------------------------------------------------------------

def _iter_cells(table_html: str) -> list[tuple[str, str]]:
    """Liefert (Tag, Innenhtml) aller Tabellenzellen in Dokumentreihenfolge.

    Erfasst sowohl <td> als auch <th>: die Semester-Spalte der echten
    Klausurdatenbank steht als <th scope="row"> in der ersten Spalte. Der
    Back-Reference \\1 stellt sicher, dass schliessendes und oeffnendes
    Tag zusammenpassen, auch wenn eine Zelle Verschachtelung enthaelt.
    """
    return re.findall(
        r"<(t[hd])\b[^>]*>(.*?)</\1>",
        table_html,
        re.DOTALL | re.IGNORECASE,
    )

def _parse_submissions_html(html: str) -> list[Submission]:
    """Parst die Ergebnistabelle einer Submissions-Seite."""
    # Tabelle parsen: Zeilen haben onclick="window.location.href = '/submission/2756/';"
    rows = re.findall(
        r'<tr[^>]*onclick=["\']window\.location\.href\s*=\s*[\'"]([^\'"]+)[\'"];?["\'][^>]*>(.*?)</tr>',
        html,
        re.DOTALL | re.IGNORECASE,
    )

    # Spaltenreihenfolge aus dem Tabellenkopf ableiten, damit die Zuordnung nicht
    # von einer geratenen Position abhängt. Die echte Seite liefert die
    # Semester-Spalte als <th scope="row">, nicht als <td>.
    header_map: dict[str, int] = {}
    thead_m = re.search(r"<thead.*?</thead>", html, re.DOTALL | re.IGNORECASE)
    if thead_m:
        for idx, (_tag, cell_html) in enumerate(
            _iter_cells(thead_m.group(0))
        ):
            name = re.sub(r"\s+", " ", re.sub(r"<[^>]+>", " ", cell_html)).strip().lower()
            if name in ("semester", "type", "course", "lecturer") and name not in header_map:
                header_map[name] = idx

    submissions: list[Submission] = []
    for link, row_html in rows:
        # Submission-ID aus Link extrahieren
        sub_id_m = re.search(r"/submission/(\d+)/?", link)
        if not sub_id_m:
            continue
        sub_id = int(sub_id_m.group(1))

        # Zellen extrahieren
        raw_cells = [cell for _tag, cell in _iter_cells(row_html)]

        def _cell_text(cell_html: str) -> str:
            """Extrahiert den sichtbaren Text einer Tabellenzelle.

            Sonderfall: Bootstrap-Dropdown (mehrere Dozenten) → gibt nur den
            Anzeige-Text des Toggles zurück (erstes <li> wäre redundant).
            """
            # Dropdown-Menü-Struktur: <span class="dropdown-toggle">Name</span>
            # gefolgt von <ul class="dropdown-menu"><li>Name1</li><li>Name2</li></ul>
            # Wir extrahieren alle dropdown-item-Texte und deduplizieren sie.
            items = re.findall(
                r'<a[^>]+class=["\'][^"\']*dropdown-item[^"\']*["\'][^>]*>(.*?)</a>',
                cell_html,
                re.DOTALL | re.IGNORECASE,
            )
            if items:
                # HTML bereinigen, deduplizieren, Reihenfolge beibehalten
                seen_i: set[str] = set()
                clean_items: list[str] = []
                for item in items:
                    t = re.sub(r"<[^>]+>", " ", item)
                    t = re.sub(r"\s+", " ", t).strip()
                    if t and t not in seen_i:
                        seen_i.add(t)
                        clean_items.append(unescape(t))
                return ", ".join(clean_items)
            # Normaler Fall: alle Tags entfernen
            text = re.sub(r"<[^>]+>", " ", cell_html)
            return unescape(re.sub(r"\s+", " ", text).strip())

        cells = [_cell_text(c) for c in raw_cells]

        def _at(field: str) -> str:
            """Liest eine Spalte anhand des Tabellenkopfs, sonst Leerstring."""
            idx = header_map.get(field)
            if idx is not None and idx < len(cells):
                return cells[idx]
            return ""

        semester = _at("semester")
        type_name = _at("type")
        course_name = _at("course")
        lecturer_name = _at("lecturer")

        # Fallback fuer Layouts ohne erkennbaren Tabellenkopf.
        if not header_map:
            # Spalten: Typischerweise [Type, Course, Lecturer] oder
            # [Semester, Type, Course, Lecturer]
            if len(cells) >= 3:
                first = cells[0].lower()
                if any(first.startswith(p) for p in ("sose", "wise", "ws", "ss")):
                    semester = cells[0]
                    type_name = cells[1]
                    course_name = cells[2]
                    lecturer_name = cells[3] if len(cells) > 3 else ""
                else:
                    type_name = cells[0]
                    course_name = cells[1]
                    lecturer_name = cells[2]
                    semester = cells[3] if len(cells) > 3 else ""
            elif len(cells) == 2:
                type_name = cells[0]
                course_name = cells[1]
            else:
                type_name = "Exam"

        sub = Submission(
            id=sub_id,
            semester=semester,
            type_name=type_name,
            course_name=course_name,
            lecturer_name=lecturer_name,
            detail_url=f"{BASE_URL}/submission/{sub_id}/",
        )
        submissions.append(sub)

    return submissions


def _seiten_anzahl(html: str) -> int:
    """Ermittelt die Seitenzahl der Ergebnistabelle („Page 1 of 4“).

    Die Datenbank liefert pro Seite 20 Einträge. Ohne alle Seiten zu holen
    sieht man nur die neuesten – bei Algorithmen und Datenstrukturen endete
    Seite 1 bei WiSe 2019/20, obwohl es bis 1996/97 zurückgeht.
    """
    m = re.search(
        r"Page\s+\d+\s+of\s+(\d+)",
        re.sub(r"<[^>]+>", " ", html),
        re.IGNORECASE,
    )
    if m:
        try:
            return max(1, int(m.group(1)))
        except ValueError:
            return 1
    # Fallback: die 'page='-Links zählen, falls der Text fehlt.
    seiten = {int(p) for p in re.findall(r"[?&]page=(\d+)", html)}
    return max(seiten) if seiten else 1


# --- Katalog-Cache -----------------------------------------------------------
#
# Zweck: die Liste sofort anzeigen, ohne bei jedem Öffnen vier Seiten
# abzuklopfen. Auf der Platte liegt der letzte Stand; geprüft wird billig, weil
# Seite 1 als Fingerabdruck reicht (neueste Einträge zuerst).


def _fingerabdruck(erste_seite: list[Submission], seiten: int) -> str:
    """Kennung des Katalogstands aus Seite 1.

    Bewusst nur Seite 1: die Liste ist neuesten-zuerst sortiert, ein neuer
    Eintrag verschiebt sich also immer dorthin. Änderungen an alten Zeilen
    fallen nicht auf – für die Dateien einer Klausur ist das unkritisch, weil
    erst der Download die Detailseite liest.
    """
    neueste = erste_seite[0].id if erste_seite else 0
    return f"{neueste}:{seiten}:{len(erste_seite)}"


def lade_katalog_cache(course_id: int) -> tuple[list[Submission], str, float] | None:
    """Liest den gespeicherten Katalog. Liefert (submissions, fingerabdruck, cached_at).

    Eine kaputte Datei ist kein Fehler, sondern ein leerer Cache – die Oberfläche
    soll bei einem abgerissenen Schreibvorgang nicht komplett ausfallen.
    """
    if not KLADABA_CACHE_FILE.exists():
        return None
    try:
        daten = json.loads(KLADABA_CACHE_FILE.read_text(encoding="utf-8"))
        eintrag = daten[str(course_id)]
        subs = [Submission.from_dict(d) for d in eintrag["submissions"]]
        return subs, str(eintrag["fingerabdruck"]), float(eintrag["cached_at"])
    except (OSError, ValueError, KeyError, TypeError):
        return None


def speichere_katalog_cache(
    course_id: int,
    submissions: list[Submission],
    fingerabdruck: str,
    cached_at: float | None = None,
) -> None:
    """Schreibt den Katalog atomar. Fehler sind unkritisch – ohne Cache geht's ja auch."""
    try:
        from .config import atomic_write_text

        alle: dict[str, Any] = {}
        if KLADABA_CACHE_FILE.exists():
            try:
                alle = json.loads(KLADABA_CACHE_FILE.read_text(encoding="utf-8"))
                if not isinstance(alle, dict):
                    alle = {}
            except (OSError, ValueError):
                alle = {}
        alle[str(course_id)] = {
            "cached_at": cached_at if cached_at is not None else time.time(),
            "fingerabdruck": fingerabdruck,
            "submissions": [s.to_dict() for s in submissions],
        }
        atomic_write_text(KLADABA_CACHE_FILE, json.dumps(alle, ensure_ascii=False))
    except Exception:
        pass


def hole_katalog(
    course_id: int,
    lecturer_id: int | None = None,
    session: FachschaftDBSession | None = None,
    cache_verwenden: bool = False,
    on_stand: Callable[[list[Submission], str], None] | None = None,
) -> list[Submission]:
    """Holt den Katalog eines Kurses, optional über den Platten-Cache.

    Ablauf mit Cache, nach Zahl der Anfragen sortiert:

    * Cache jünger als `KLADABA_CACHE_MAX_AGE_S`: **0** Anfragen.
    * Cache älter, Fingerabdruck auf Seite 1 unverändert: **1** Anfrage.
    * Fingerabdruck verändert: alle Seiten, also **N** Anfragen.

    `on_stand(subs, "cache"|"frisch")` meldet jeden Stand, den es zu zeigen
    gibt, in der Reihenfolge, in der er vorliegt. Die Oberfläche malt damit
    sofort, statt auf das Ende zu warten; ein zweiter Aufruf ersetzt den ersten.
    Der Aufrufer muss den Rückgabewert nicht selbst auswerten – was `on_stand`
    gesehen hat, ist der vollständige Verlauf.

    Schlägt der Abruf fehl, wird der Cache ausgegeben statt nichts.
    """
    cached = lade_katalog_cache(course_id) if cache_verwenden else None

    if cached is not None:
        subs_alts, fp_alt, cached_at = cached
        if time.time() - cached_at < KLADABA_CACHE_MAX_AGE_S:
            if on_stand:
                on_stand(subs_alts, "cache")
            return subs_alts
    else:
        subs_alts, fp_alt, cached_at = [], "", 0.0

    sess = session or FachschaftDBSession()
    basis = f"{SUBMISSION_URL}?course={course_id}"
    if lecturer_id:
        basis += f"&lecturer={lecturer_id}"

    # Ab hier wird es ohnehin langsam. Liegt ein alter Stand vor, sofort
    # durchgeben – die Oberfläche malt ihn, während geprüft wird. Ohne diesen
    # Aufruf wartet sie bei jedem geänderten Fingerabdruck wieder Sekunden auf
    # ein Ergebnis, das sie schon hat.
    if subs_alts and on_stand:
        on_stand(subs_alts, "cache")

    try:
        _, _, html = sess.fetch(basis, timeout=20.0)
    except Exception:
        # Ohne Netz lieber der alte Stand als eine leere Liste.
        if subs_alts:
            return subs_alts
        raise

    erste_seite = _parse_submissions_html(html)
    seiten = min(_seiten_anzahl(html), MAX_SUBMISSION_PAGES)
    fp_neu = _fingerabdruck(erste_seite, seiten)

    if subs_alts and fp_neu == fp_alt:
        # Nichts Neues auf Seite 1, also die älteren Seiten nicht erneut holen.
        if cache_verwenden:
            speichere_katalog_cache(course_id, subs_alts, fp_alt, cached_at=time.time())
        return subs_alts

    ergebnis = list(erste_seite)
    # `&page=1` weglassen: die Startseite trägt die volle Filter-URL.
    basis_mit_seite = basis + "&page="
    for seite in range(2, seiten + 1):
        _, _, seiten_html = sess.fetch(f"{basis_mit_seite}{seite}", timeout=20.0)
        ergebnis.extend(_parse_submissions_html(seiten_html))

    eindeutig: list[Submission] = []
    gesehen: set[int] = set()
    for sub in ergebnis:
        if sub.id in gesehen:
            continue
        gesehen.add(sub.id)
        eindeutig.append(sub)

    # Ohne `cache_verwenden` wird nichts angefasst: der Aufrufer hat dann
    # ausdrücklich frische Daten verlangt und soll weder etwas bekommen, das
    # jemand anderes geschrieben hat, noch selbst den Cache verändern.
    if cache_verwenden:
        speichere_katalog_cache(course_id, eindeutig, fp_neu)
    if on_stand:
        on_stand(eindeutig, "frisch")
    return eindeutig


def get_submissions(
    course_id: int,
    lecturer_id: int | None = None,
    session: FachschaftDBSession | None = None,
) -> list[Submission]:
    """Fragt alle Submissions zu einem Kurs (und optional Dozenten) ab.

    Folgt der Seitennummerierung der Datenbank, damit auch ältere Semester
    auftauchen. Ohne Cache – für Aufrufer, die garantiert frische Daten
    brauchen. `hole_katalog` ist die Variante mit Zwischenspeicher.
    """
    return hole_katalog(course_id, lecturer_id=lecturer_id, session=session)


def get_submission_detail(submission_id: int, session: FachschaftDBSession | None = None) -> Submission:
    """Lädt die Detailseite einer Submission und ermittelt alle Download-Dateien und Metadaten."""
    sess = session or FachschaftDBSession()
    detail_url = f"{BASE_URL}/submission/{submission_id}/"
    _, _, html_content = sess.fetch(detail_url, timeout=15.0)

    # Metadaten aus der Detail-Karte extrahieren
    def _extract_field(label: str) -> str:
        pattern = rf'<h4[^>]*>.*?{label}:?\s*</h4>\s*</div>\s*<div[^>]*>(.*?)</div>\s*</div>'
        m = re.search(pattern, html_content, re.DOTALL | re.IGNORECASE)
        if m:
            clean = re.sub(r"<[^>]+>", " ", m.group(1)).strip()
            return unescape(re.sub(r"\s+", " ", clean))
        return ""

    semester = _extract_field("Semester")
    type_full = _extract_field("Type")
    course_name = _extract_field("Course")
    lecturer_name = _extract_field("Lecturer")
    comment = _extract_field("Comment")

    type_name = "Exam"
    subtype = ""
    if type_full:
        parts = type_full.split("without", 1)
        if len(parts) == 2:
            type_name = parts[0].strip()
            subtype = "without Solutions"
        else:
            parts = type_full.split("with", 1)
            if len(parts) == 2:
                type_name = parts[0].strip()
                subtype = "with " + parts[1].strip()
            else:
                type_name = type_full.strip()

    # Alle Download-Links (/download/<id>) einsammeln
    files: list[KlaDaBaFile] = []
    seen_ids = set()

    for dl_m in _DOWNLOAD_LINK_RE.finditer(html_content):
        dl_path = dl_m.group(1)
        raw_text = re.sub(r"<[^>]+>", " ", dl_m.group(2)).strip()

        file_id_m = re.search(r"/download/(\d+)", dl_path)
        if not file_id_m:
            continue
        fid = int(file_id_m.group(1))
        if fid in seen_ids:
            continue
        seen_ids.add(fid)

        # Dateiname und Größe trennen (z. B. "ExamFall22.pdf 343.5 KB" oder mehrzeilig).
        # Mit Wortbegrenzung vor der Zahl UND Anker am Textende, damit "3B" in
        # "Tutorium 3B.pdf" nicht als Größe mißdeutet wird (Bug 35) und der
        # Dateiname nicht vorzeitig abgeschnitten wird.
        size_str = ""
        size_m = re.search(r"(?<=\s)(\d+(?:\.\d+)?\s*(?:Bytes|KB|MB|GB|B))\s*$", raw_text, re.IGNORECASE)
        if size_m:
            size_str = size_m.group(1).strip()
            fname_part = raw_text[:size_m.start()].strip()
            fname = fname_part if fname_part else raw_text.strip()
        else:
            lines = [line.strip() for line in raw_text.splitlines() if line.strip()]
            fname = lines[0] if lines else f"submission_{submission_id}_file_{fid}.pdf"
            size_str = lines[1] if len(lines) > 1 else ""

        fname = html.unescape(fname)
        fname = re.sub(r"\s+", " ", fname).strip()
        # Wenn der Dateiname keine Endung hat, .pdf anhängen
        if "." not in fname:
            fname += ".pdf"

        files.append(KlaDaBaFile(
            file_id=fid,
            url=f"{BASE_URL}{dl_path}",
            filename=fname,
            size_str=size_str,
        ))

    return Submission(
        id=submission_id,
        semester=semester,
        type_name=type_name or "Exam",
        course_name=course_name,
        lecturer_name=lecturer_name,
        detail_url=detail_url,
        subtype=subtype,
        files=files,
        comment=comment,
    )


def list_course_documents(
    course_id: int,
    session: FachschaftDBSession | None = None,
    on_progress: Callable[[int, int], None] | None = None,
) -> list[Submission]:
    """Holt die Submissions eines Kurses inklusive Dateilisten.

    Die Übersichtstabelle der KlaDaBa enthält keine Dateinamen – die stehen erst
    auf der Detailseite. Für eine Auswahl-Oberfläche braucht die App diese
    Liste schon vor dem Download (Anzahl Dateien, welcher Eintrag ist schon
    lokal). Jede Detailseite kostet einen Request, deshalb wird der Stand
    zwischengespeichert: `cache` wird in der App für die Session mitgeführt.
    """
    sess = session or FachschaftDBSession()
    subs = get_submissions(course_id=course_id, session=sess)
    ergebnis: list[Submission] = []
    for i, sub in enumerate(subs):
        if on_progress:
            on_progress(i, len(subs))
        try:
            ergebnis.append(get_submission_detail(sub.id, session=sess))
        except Exception:
            # Ohne Detailseite bleibt der Katalogeintrag sichtbar – nur ohne
            # Dateien. Besser als ein fehlender Eintrag in der Liste.
            ergebnis.append(sub)
    if on_progress:
        on_progress(len(subs), len(subs))
    return ergebnis


def download_all_for_course(
    course_id: int,
    target_base_dir: Path | str,
    lecturer_id: int | None = None,
    lecturer_names: list[str] | None = None,
    categories: list[str] | None = None,
    submission_ids: list[int] | None = None,
    session: FachschaftDBSession | None = None,
    auto_login_creds: tuple[str, str] | None = None,
    on_file_done: Callable[[str, Path], None] | None = None,
    on_log: Callable[[str], None] | None = None,
    on_event: Callable[[dict[str, Any]], None] | None = None,
) -> list[Path]:
    """Lädt Altklausuren und Prüfungsmaterialien eines Kurses herunter und sortiert sie.

    Die Auswahl läuft strikt über `submission_ids`: Die App übergibt genau die
    Einträge, die im UI angehakt sind. `lecturer_names` und `categories` sind die
    entsprechenden CLI-Filter für die Handeingabe.

    Struktur:
    <target_base_dir>/Altklausuren & Pruefungsmaterial/
      ├── Altklausuren/<Semester>/<Dateiname>
      ├── Gedaechtnisprotokolle/<Semester>/<Dateiname>
      └── Zusammenfassungen & Material/<Semester>/<Dateiname>

    `on_event` bekommt strukturierte Fortschrittsereignisse (dict) für eine
    echte Oberfläche; `on_log` bleibt für die klassische Textausgabe.
    """
    sess = session or FachschaftDBSession()
    target_base_dir = Path(target_base_dir)

    def log(msg: str) -> None:
        if on_log:
            on_log(msg)
        else:
            print(msg)

    def emit(kind: str, **felder: Any) -> None:
        if on_event:
            on_event({"event": kind, **felder})

    log(f"[*] Suche Materialien für Kurs ID {course_id}...")
    submissions = get_submissions(course_id=course_id, lecturer_id=lecturer_id, session=sess)
    log(f"[+] {len(submissions)} Einträge in der Klausurendatenbank gefunden.")
    emit("katalog", gefunden=len(submissions))

    # Filter: erst die grobe Auswahl, dann exakt die gewünschten IDs.
    if lecturer_names or categories:
        vorher = len(submissions)
        submissions = filter_submissions(submissions, lecturer_names, categories)
        log(f"[*] Gefiltert: {len(submissions)} von {vorher} Einträgen ausgewählt.")
        emit("gefiltert", vorher=vorher, nachher=len(submissions))

    if submission_ids:
        gewuenscht = set(submission_ids)
        bekannt = {s.id for s in submissions}
        fehlend = sorted(gewuenscht - bekannt)
        # Reihenfolge der Auswahl des Nutzers übernehmen, nicht die Katalogreihenfolge.
        nach_id = {s.id: s for s in submissions}
        submissions = [nach_id[i] for i in submission_ids if i in nach_id]
        if fehlend:
            log(f"[!] {len(fehlend)} ausgewählte Einträge sind nicht (mehr) im Katalog: "
                f"{', '.join(map(str, fehlend))}")
        emit("auswahl", gewaehlt=len(submission_ids), verfuegbar=len(submissions), fehlend=fehlend)

    emit("start", gesamt=len(submissions))

    downloaded_files: list[Path] = []
    neu = 0
    vorhanden = 0
    fehler_anzahl = 0
    letzter_pfad: Path | None = None

    for sub in submissions:
        # Detailinformationen mit Download-Links abrufen
        try:
            detail = get_submission_detail(sub.id, session=sess)
        except Exception as e:
            log(f"[!] Konnte Submission {sub.id} nicht laden ({e}).")
            emit("fehler", datei="", submission_id=sub.id, text=f"Eintrag nicht ladbar: {e}")
            fehler_anzahl += 1
            continue

        if not detail.files:
            log(f"    [–] {sub.semester} / {sub.type_name}: keine Datei hinterlegt.")
            emit("leer", submission_id=sub.id, semester=sub.semester, typ=sub.type_name)
            continue

        # Hauptkategorie und Semesterordner bestimmen
        cat_folder, sem_folder = categorize_submission(detail.type_name, detail.semester)
        dest_dir = target_base_dir / MAIN_FOLDER / cat_folder / sem_folder

        for f in detail.files:
            target_file = dest_dir / f.filename
            rel = str(target_file.relative_to(target_base_dir))
            basis = {
                "submission_id": sub.id,
                "datei": f.filename,
                "pfad": rel,
                "semester": detail.semester,
                "typ": detail.type_name,
                "dozent": detail.lecturer_name,
                "kategorie": cat_folder,
            }
            if target_file.exists() and target_file.stat().st_size > 0:
                log(f"    [=] Bereits vorhanden: {rel}")
                downloaded_files.append(target_file)
                vorhanden += 1
                emit("vorhanden", **basis, groesse=target_file.stat().st_size)
                if on_file_done:
                    on_file_done(f.filename, target_file)
                continue

            # Höfliche Pause zwischen echten Downloads (Server-Schutz)
            if neu > 0:
                time.sleep(DOWNLOAD_DELAY_S)

            log(f"    [↓] Lade: {f.filename} ({detail.semester}, {detail.type_name})...")
            emit("laedt", **basis)
            try:
                saved_path = sess.download_file(
                    url=f.url,
                    dest_path=target_file,
                    auto_login_creds=auto_login_creds,
                )
                neu += 1
                downloaded_files.append(saved_path)
                letzter_pfad = saved_path
                versions.registriere_bestand(saved_path)
                groesse = saved_path.stat().st_size if saved_path.exists() else 0
                log(f"    [✓] Gespeichert: {rel}")
                emit("neu", **basis, groesse=groesse)
                if on_file_done:
                    on_file_done(f.filename, saved_path)
            except AuthenticationRequiredError:
                log("[!] Download erfordert Janus-Login. Bitte Zugangsdaten hinterlegen.")
                emit("fehler", **basis, text="Anmeldung erforderlich (Janus).")
                fehler_anzahl += 1
                # Der Abbruch darf weder den Übersichtsordner noch das
                # Abschluss-Event überspringen: sonst bliebe die Oberfläche
                # ohne "fertig" hängen und der Übersichtsordner veraltete
                # (Bug 44).
                _rebuild_overview_folder(target_base_dir / MAIN_FOLDER, log)
                log(f"[+] Fertig! Insgesamt {len(downloaded_files)} Dateien synchronisiert "
                    f"({neu} neu heruntergeladen, {vorhanden} bereits vorhanden).")
                emit("fertig",
                     gesamt=len(downloaded_files),
                     neu=neu,
                     vorhanden=vorhanden,
                     fehler=fehler_anzahl,
                     ordner=str(letzter_pfad.parent) if letzter_pfad else str(target_base_dir / MAIN_FOLDER))
                raise
            except Exception as e:
                log(f"    [!] Fehler beim Download von {f.filename}: {e}")
                emit("fehler", **basis, text=str(e))
                fehler_anzahl += 1

    # --- Übersichtsordner: alle Altklausuren-Dateien als Symlinks hinzufügen ---
    _rebuild_overview_folder(target_base_dir / MAIN_FOLDER, log)

    log(f"[+] Fertig! Insgesamt {len(downloaded_files)} Dateien synchronisiert "
        f"({neu} neu heruntergeladen, {vorhanden} bereits vorhanden).")
    emit("fertig",
         gesamt=len(downloaded_files),
         neu=neu,
         vorhanden=vorhanden,
         fehler=fehler_anzahl,
         ordner=str(letzter_pfad.parent) if letzter_pfad else str(target_base_dir / MAIN_FOLDER))
    return downloaded_files


def _rebuild_overview_folder(main_dir: Path, log: Callable[[str], None] | None = None) -> None:
    """Baut den Übersichtsordner 'Alle Altklausuren (Übersicht)' auf.

    Enthält Symlinks zu allen Dateien aus den drei Kategorieordnern, damit
    man alle Materialien auf einen Blick hat – ohne die Dateien zu duplizieren.
    """
    overview_dir = main_dir / SUBFOLDER_ALLE
    overview_dir.mkdir(parents=True, exist_ok=True)

    # Alle echten Dateien aus den drei Kategorieordnern einsammeln
    category_dirs = [
        main_dir / SUBFOLDER_ALTKLAUSUREN,
        main_dir / SUBFOLDER_PROTOKOLLE,
        main_dir / SUBFOLDER_MATERIAL,
    ]

    linked = 0
    cleaned = 0

    # Veraltete/kaputte Symlinks im Übersichtsordner entfernen
    for existing in list(overview_dir.iterdir()):
        if existing.is_symlink() and not existing.exists():
            existing.unlink()
            cleaned += 1

    # Symlinks für alle gefundenen Dateien erstellen
    for cat_dir in category_dirs:
        if not cat_dir.exists():
            continue
        for real_file in cat_dir.rglob("*"):
            if not real_file.is_file():
                continue
            link_path = overview_dir / real_file.name
            # Bei Namenskonflikt Semester als Suffix ergänzen
            if link_path.exists() or link_path.is_symlink():
                # Prüfe ob der bestehende Symlink schon auf dieselbe Datei zeigt
                if link_path.is_symlink() and link_path.resolve() == real_file.resolve():
                    continue  # Korrekt, überspringen
                # Konflikt: Semesterordner als Suffix einfügen
                sem = real_file.parent.name  # z. B. "SoSe 2022"
                stem = real_file.stem
                suffix = real_file.suffix
                link_path = overview_dir / f"{stem} ({sem}){suffix}"
                if link_path.is_symlink() and link_path.resolve() == real_file.resolve():
                    continue

            try:
                link_path.symlink_to(real_file.resolve())
                linked += 1
                # Die Übersicht besteht nur aus Links. Ohne Eintrag im
                # Besitzstand gelten sie beim Entfernen des Faches als Dateien
                # des Nutzers und die leere Übersicht bliebe zurück.
                versions.registriere_bestand(link_path)
            except OSError:
                pass  # Falls das System Symlinks nicht unterstützt, still ignorieren

    if log:
        log(f"[📋] Übersichtsordner aktualisiert: {linked} Symlinks erstellt, {cleaned} veraltete entfernt.")


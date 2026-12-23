"""DaphneTF Anbindung für die Technische Fakultät (TF) der Universität Freiburg.

Unterstützt Fächer von https://daphne.tf.uni-freiburg.de:
- Automatischer oder sitzungsbasierter Login mit dem Uni-Account (RZ-Konto)
- Session-Caching in session_daphne.json (0600 Zugriffsrechte)
- Auslesen von Kursen und Semestern (/periods/)
- Einsammeln von Übungsblättern, Starter-Code (.zip, .tar.gz, .cpp, .py) und Materialien
- Automatisches Verfolgen verlinkter Vorlesungswebseiten (/links/webseite, Wiki, etc.)
  zum Herunterladen der Vorlesungsfolien
- Vollständige Integration in den Sorter, Versionierung (versions.py) und Fristenerkennung
"""
from __future__ import annotations

import http.cookiejar
import json
import os
import re
import socket
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

from .. import downloadlimit, filetypes, gueltigkeit, hostlimiter, tls, versions
from . import website as htmlpage
from ._support import melde_uebersprungen, pruefe_wartung, ueberspringgrund
from ..organize import Sorter

DAPHNE_HOST = "daphne.tf.uni-freiburg.de"
DAPHNE_BASE = f"https://{DAPHNE_HOST}"
LOGIN_PATH = "/login/"
LOGIN_URL = f"{DAPHNE_BASE}{LOGIN_PATH}?next=/"
PERIODS_URL = f"{DAPHNE_BASE}/periods/"

HERE = Path(__file__).resolve().parent.parent.parent
DEFAULT_SESSION_FILE = HERE / "session_daphne.json"

#: Obergrenze für direkt verlinkte Lehrstuhl-Seiten je Kurs. Ein Kurs, der
#: hundert externe Verweise enthält, soll nicht hundert fremde Server in
#: schneller Folge anfahren – die Folien stehen ohnehin auf den ersten.
MAX_EXT_SEITEN = 20

_HREF_RE = re.compile(r'<a\s+[^>]*href=["\']([^"\']+)["\'][^>]*>(.*?)</a>', re.IGNORECASE | re.DOTALL)
_CSRF_INPUT_RE = re.compile(r'name=["\']csrfmiddlewaretoken["\']\s+value=["\']([^"\']+)["\']', re.IGNORECASE)

QUELLE = {
    "quelle": "daphne",
    "label": "DaphneTF",
    "symbol": "leaf.fill",
    "farbe": "green",
    "reihenfolge": 1,
    "auth": "form_login",
    # DaphneTF hat öffentliche Dateien, nur gewisse Seiten brauchen Login.
    "oeffentlicher_zugriff": True,
    "felder": [{"typ": "name"}, {"typ": "link"}],
    "faehigkeiten": ["download"],
}


def host(fach: dict) -> str:
    return DAPHNE_HOST


def is_supported(link: str) -> bool:
    """True, wenn der Link auf DaphneTF (daphne.tf.uni-freiburg.de) verweist."""
    if not link:
        return False
    try:
        parsed = urllib.parse.urlparse(link.strip())
        host = (parsed.hostname or "").lower()
        return host == DAPHNE_HOST or host.endswith(".tf.uni-freiburg.de") and "daphne" in host
    except Exception:
        return False


def normalize_course_url(link: str) -> str:
    """Normalisiert einen Daphne-Link zu einer vollständigen HTTPS-URL der Kursseite."""
    link = (link or "").strip()
    if not link.startswith("http://") and not link.startswith("https://"):
        if link.startswith("/"):
            link = f"{DAPHNE_BASE}{link}"
        else:
            link = f"{DAPHNE_BASE}/{link}"
    parsed = urllib.parse.urlparse(link)
    parts = [p for p in parsed.path.strip("/").split("/") if p]
    if len(parts) >= 2 and (parts[0].startswith("ss") or parts[0].startswith("ws")):
        return f"{DAPHNE_BASE}/{parts[0]}/{parts[1]}/"
    if not link.endswith("/"):
        link += "/"
    return link


def extract_course_slugs(url: str) -> tuple[str, str]:
    """Extrahiert (period_slug, course_slug) aus einer Daphne-Kurs-URL.

    Z. B. 'https://daphne.tf.uni-freiburg.de/ws2526/AlgoTheo/' -> ('ws2526', 'AlgoTheo')
    """
    parsed = urllib.parse.urlparse(url)
    parts = [p for p in parsed.path.strip("/").split("/") if p]
    period = parts[0] if len(parts) >= 1 else ""
    course = parts[1] if len(parts) >= 2 else ""
    return period, course


class DaphneSession:
    """Verwaltet Login, Session-Cookies und HTTP-Anfragen an DaphneTF."""

    def __init__(self, session_file: Path | str | None = None):
        self.session_file = Path(session_file or DEFAULT_SESSION_FILE)
        self.cookie_jar = http.cookiejar.CookieJar()
        self._opener: urllib.request.OpenerDirector | None = None
        self._rebuild_opener()
        self.load()

    def _rebuild_opener(self) -> None:
        handler = urllib.request.HTTPCookieProcessor(self.cookie_jar)
        ssl_ctx = tls.default_ssl_context()
        https_handler = urllib.request.HTTPSHandler(context=ssl_ctx)
        self._opener = urllib.request.build_opener(handler, https_handler)

    def load(self) -> bool:
        """Lädt gespeicherte Cookies aus session_daphne.json."""
        if not self.session_file.exists():
            return False
        try:
            data = json.loads(self.session_file.read_text(encoding="utf-8"))
            cookies = data.get("cookies", {})
            for name, val in cookies.items():
                c = http.cookiejar.Cookie(
                    version=0,
                    name=name,
                    value=val,
                    port=None,
                    port_specified=False,
                    domain=DAPHNE_HOST,
                    domain_specified=True,
                    domain_initial_dot=False,
                    path="/",
                    path_specified=True,
                    secure=True,
                    expires=None,
                    discard=False,
                    comment=None,
                    comment_url=None,
                    rest={},
                    rfc2109=False,
                )
                self.cookie_jar.set_cookie(c)
            return bool(cookies.get("sessionid"))
        except Exception:
            return False

    def save(self) -> None:
        """Speichert aktuelle Session-Cookies atomar und mit 0600 Rechten."""
        cookies = {}
        for c in self.cookie_jar:
            if c.domain in (DAPHNE_HOST, f".{DAPHNE_HOST}"):
                cookies[c.name] = c.value
        data = {
            "cookies": cookies,
            "saved_at": time.time(),
        }
        self.session_file.parent.mkdir(parents=True, exist_ok=True)
        raw = json.dumps(data, indent=2)
        from ..config import atomic_write_text

        atomic_write_text(self.session_file, raw)
        try:
            os.chmod(self.session_file, 0o600)
        except OSError:
            pass

    def get_cookie(self, name: str) -> str | None:
        for c in self.cookie_jar:
            if c.name == name and c.domain in (DAPHNE_HOST, f".{DAPHNE_HOST}"):
                return c.value
        return None

    def fetch_html(self, url: str, referer: str | None = None, timeout: float = 30.0) -> str:
        """Führt einen GET-Request aus und liefert den decodierten HTML-String."""
        # Zentrale Drosselung je Host: Der Kurs-Aufruf, die Übungsblatt-
        # Detailseiten und die Lehrstuhl-Seiten laufen hier alle über denselben
        # Punkt. Vorher kam die Pause nur dort vor, wo zufällig ein sleep
        # stand – in den Schleifen selbst gar keine.
        hostlimiter.wartez(url)
        req = urllib.request.Request(url, method="GET")
        req.add_header("User-Agent", "StudySync/0.1")
        if referer:
            req.add_header("Referer", referer)
        with self._opener.open(req, timeout=timeout) as resp:
            html = downloadlimit.lies_listung(resp).decode("utf-8", "replace")
            pruefe_wartung(
                resp.geturl() or url, getattr(resp, "status", None), html,
                (resp.headers or {}).get("Content-Type", ""))
            return html

    def is_authenticated(self) -> bool:
        """Prüft, ob die gespeicherte Session aktuell gültig eingeloggt ist."""
        if not self.get_cookie("sessionid"):
            return False
        try:
            html = self.fetch_html(f"{DAPHNE_BASE}/", timeout=10.0)
            # Auf der Startseite existiert im ausgeloggten Zustand 'Please login',
            # im eingeloggten Zustand der Logout-Link / Benutzername.
            return "/logout/" in html or ("Please login" not in html and "/login/" not in html)
        except Exception:
            return False

    def login(self, user: str, passwort: str) -> bool:
        """Führt den Login bei DaphneTF per HTTP POST aus."""
        user = (user or "").strip()
        passwort = (passwort or "").strip()
        if not user or not passwort:
            return False

        # 1. Login-Seite abrufen für CSRF-Token
        try:
            req = urllib.request.Request(LOGIN_URL, method="GET")
            req.add_header("User-Agent", "StudySync/0.1")
            with self._opener.open(req, timeout=15.0) as resp:
                # Bug 69: begrenzt – eine riesige Login-Seite darf den Speicher
                # nicht unbegrenzt füllen.
                login_html = downloadlimit.lies_listung(resp).decode("utf-8", "replace")
        except Exception as e:
            print(f"[!] Daphne-Login: Login-Seite konnte nicht geladen werden ({e}).")
            return False

        csrf_m = _CSRF_INPUT_RE.search(login_html)
        csrf_token = csrf_m.group(1) if csrf_m else self.get_cookie("csrftoken")
        if not csrf_token:
            print("[!] Daphne-Login: Kein CSRF-Token gefunden.")
            return False

        # 2. Formular absenden
        form_data = urllib.parse.urlencode({
            "csrfmiddlewaretoken": csrf_token,
            "username": user,
            "password": passwort,
            "next": "/",
        }).encode("utf-8")

        req_post = urllib.request.Request(f"{DAPHNE_BASE}{LOGIN_PATH}", data=form_data, method="POST")
        req_post.add_header("User-Agent", "StudySync/0.1")
        req_post.add_header("Referer", LOGIN_URL)
        req_post.add_header("Content-Type", "application/x-www-form-urlencoded")

        try:
            with self._opener.open(req_post, timeout=20.0) as resp:
                # Ebenfalls begrenzt (Bug 69) – genau wie beim Login-GET.
                result_html = downloadlimit.lies_listung(resp).decode("utf-8", "replace")
        except Exception as e:
            print(f"[!] Daphne-Login fehlgeschlagen ({e}).")
            return False

        # 3. Überprüfen, ob Login erfolgreich war
        sessionid = self.get_cookie("sessionid")
        ist_erfolg = bool(sessionid) and "Please enter a correct" not in result_html and "is-danger" not in result_html
        if ist_erfolg:
            self.save()
            print("[ok] DaphneTF-Login erfolgreich, Session gespeichert.")
            return True

        print("[!] DaphneTF-Login fehlgeschlagen (falsche Zugangsdaten).")
        return False

    def download_file(self, url: str, referer: str, dest: Path,
                      timeout: float = 300.0) -> tuple[str, Path]:
        """Lädt eine Datei mit Session-Unterstützung und legt sie atomar ab.

        Vor dem Request wird geprüft, ob die Datei lokal bereits als
        unverändert gilt (dann gar kein Netz) und ob Validatoren aus einem
        früheren Lauf vorliegen. Mit ``If-None-Match``/``If-Modified-Since``
        antwortet Daphne auf eine unveränderte Datei mit ``304``; der Körper
        wird nie übertragen. Vorher wurde jede Datei bei jedem Sync erneut
        komplett geladen, obwohl der Server die Entscheidung längst selbst
        treffen konnte.
        """
        dest = versions.sync_ziel(Path(dest))
        schl = versions.hash_schluessel(dest)
        if gueltigkeit.schnell_unveraendert(schl, dest, url):
            return "unveraendert", dest

        # Zentrale Drosselung – auch für den Datei-Download. `fetch_html`
        # drosselt die Seitenaufrufe bereits; die Downloads liefen bisher nur
        # mit einem festen `sleep(0.3)` in der Schleife und ignorierten damit
        # die Einstellung „Uni-Server schonen“.
        hostlimiter.wartez(url)

        alt = gueltigkeit.holen().hole(schl)
        bedingt = (bool(alt) and dest.is_file()
                   and gueltigkeit.lokal_bestaetigt(schl, dest))
        extra = gueltigkeit.konditions_headers(schl, url) if bedingt else {}

        def anfrage(bedingt: bool):
            req = urllib.request.Request(url, method="GET")
            req.add_header("User-Agent", "StudySync/0.1")
            if referer:
                req.add_header("Referer", referer)
            if bedingt:
                for kopf, wert in extra.items():
                    req.add_header(kopf, wert)
            return tls.fetch(
                req, timeout=timeout, max_bytes=downloadlimit.grenze(),
                opener=self._opener,
            )

        status, data, headers = anfrage(bedingt)

        if status == 304:
            if dest.is_file() and gueltigkeit.lokal_bestaetigt(schl, dest):
                gueltigkeit.merke(
                    schl, url,
                    etag=gueltigkeit.header(headers, "ETag"),
                    last_modified=gueltigkeit.header(headers, "Last-Modified"),
                )
                return "unveraendert", dest
            # 304 ohne lokale Datei (dazwischen gelöscht): einmal ohne
            # Bedingung neu anfragen, sonst bliebe die Datei dauerhaft weg.
            status, data, headers = anfrage(False)

        if status != 200:
            raise RuntimeError(f"Download {url}: HTTP {status}")
        if not data:
            raise ValueError("Datei ist leer")
        if dest.suffix.lower() == ".pdf" and not data.startswith(b"%PDF"):
            raise ValueError("kein PDF-Inhalt")

        dest.parent.mkdir(parents=True, exist_ok=True)
        tmp = versions.temp_download_pfad(dest)
        with open(tmp, "wb") as fh:
            fh.write(data)
            fh.flush()
            os.fsync(fh.fileno())

        ergebnis = versions.ersetze_mit_version(tmp, dest)
        _, ziel = ergebnis
        gueltigkeit.merke(
            versions.hash_schluessel(ziel), url,
            etag=gueltigkeit.header(headers, "ETag"),
            last_modified=gueltigkeit.header(headers, "Last-Modified"),
            size=len(data), inhalt_sha256=versions.bytes_sha256(data),
        )
        return ergebnis


def list_periods(session: DaphneSession | None = None) -> list[dict]:
    """Liest alle verfügbaren Semester (/periods/) von DaphneTF aus."""
    sess = session or DaphneSession()
    try:
        html = sess.fetch_html(PERIODS_URL)
    except Exception as e:
        print(f"[!] Daphne-Semester konnten nicht geladen werden: {e}")
        return []

    periods: list[dict] = []
    seen = set()
    for href, text in htmlpage.SeitenLinks(html).links:
        if href.startswith("/") and len(href.strip("/").split("/")) == 1:
            slug = href.strip("/")
            if (slug.startswith("ws") or slug.startswith("ss")) and slug not in seen:
                seen.add(slug)
                full_url = urllib.parse.urljoin(DAPHNE_BASE, href)
                periods.append({"slug": slug, "name": text or slug, "url": full_url})
    return periods


def list_courses(period_url_or_slug: str | None = None, session: DaphneSession | None = None) -> list[dict]:
    """Liest Kurse eines Semesters von DaphneTF aus. Ohne Angabe wird das aktuellste Semester genommen."""
    sess = session or DaphneSession()
    target_url = None

    if period_url_or_slug:
        if period_url_or_slug.startswith("http"):
            target_url = period_url_or_slug
        else:
            target_url = f"{DAPHNE_BASE}/{period_url_or_slug.strip('/')}/"
    else:
        periods = list_periods(sess)
        if periods:
            target_url = periods[0]["url"]
        else:
            target_url = f"{DAPHNE_BASE}/"

    try:
        html = sess.fetch_html(target_url)
    except Exception as e:
        print(f"[!] Daphne-Kurse konnten nicht geladen werden ({e}).")
        return []

    parsed_target = urllib.parse.urlparse(target_url)
    period_slug = parsed_target.path.strip("/").split("/")[0] if parsed_target.path.strip("/") else ""

    courses: list[dict] = []
    seen = set()

    for href, text in htmlpage.SeitenLinks(html).links:
        full_url = urllib.parse.urljoin(target_url, href)
        p = urllib.parse.urlparse(full_url)
        if p.hostname != DAPHNE_HOST:
            continue
        parts = [x for x in p.path.strip("/").split("/") if x]
        # Ein Kurslink hat typischerweise 2 Segmente: /<period>/<course>/
        if len(parts) == 2 and (not period_slug or parts[0] == period_slug):
            course_slug = parts[1]
            if course_slug in seen or course_slug.lower() in ("login", "logout", "periods", "ci", "forum", "imprint"):
                continue
            seen.add(course_slug)
            courses.append({
                "slug": course_slug,
                "name": text or course_slug,
                "period": parts[0],
                "url": normalize_course_url(full_url),
            })
    return courses


def _folder_fuer_daphne_datei(url_or_path: str, link_text: str = "") -> str:
    """Klassifiziert eine Daphne-Datei in Folien, Uebungen oder Sonstiges."""
    combined = f"{url_or_path} {link_text}".lower()
    if any(k in combined for k in ("sheet", "blatt", "uebung", "übung", "exercise", "assignment", "solution", "loesung", "starter", "aufgabe")):
        return "Uebungen"
    if any(k in combined for k in ("folie", "slide", "vorlesung", "lecture", "skript", "kapitel", "chapter")):
        return "Folien"
    # Quellcode-Dateien und Starter-Code gehören standardmäßig zu Übungen
    ext = filetypes.get_supported_extension(url_or_path)
    if ext in (".cpp", ".h", ".c", ".py", ".java", ".ipynb", ".tar.gz", ".zip"):
        return "Uebungen"
    # Fallback: Pfad-Bestandteile
    p = urllib.parse.urlparse(url_or_path).path
    if "/" in p:
        return p.rsplit("/", 1)[0].lstrip("/")
    return ""


def collect_files(course_url: str, session: DaphneSession | None = None, endungen=None,
                  *, mit_medien: bool = False) -> list[tuple[str, str, str]]:
    """Sammelt alle herunterladbaren Dateien eines Daphne-Kurses.

    Rückgabe: Liste von (ordner, dateiname, url), dedupliziert.
    Besucht:
    1. Die Kursseite selbst (direkte Datei-Links wie PDFs, ZIPs, Code)
    2. Unterseiten des Kurses (/sheet/..., /assignments/...)
    3. Verlinkte externe Lehrstuhl-Webseiten (/links/webseite/, Wiki etc.)
    """
    sess = session or DaphneSession()
    course_url = normalize_course_url(course_url)
    parsed_course = urllib.parse.urlparse(course_url)
    course_path = parsed_course.path.rstrip("/") + "/"

    try:
        html = sess.fetch_html(course_url)
    except Exception as e:
        raise RuntimeError(f"Daphne-Kursseite konnte nicht geladen werden: {course_url}") from e

    gefundene_dateien: dict[str, tuple[str, str, str]] = {}
    externe_links: list[str] = []
    interne_subpages: list[str] = []

    # 1. Links auf der Kursseite analysieren
    for href, link_text in htmlpage.SeitenLinks(html).links:
        target = urllib.parse.urljoin(course_url, href)
        t = urllib.parse.urlparse(target)

        # Prüfe, ob es sich direkt um eine unterstützte Datei handelt
        path = urllib.parse.unquote(t.path)
        if t.scheme in ("http", "https") and t.hostname and htmlpage.ist_web_datei(path, endungen, mit_medien=mit_medien):
            name = Path(path).name
            if name:
                folder = _folder_fuer_daphne_datei(path, link_text)
                gefundene_dateien.setdefault(target, (folder, name, target))
            continue
        if filetypes.is_media_file(path):
            continue

        # Ein Host-Name endet nie mit einem Slash. Die alte Bedingung
        # `not t.hostname.endswith("uni-freiburg.de/")` war deshalb immer wahr –
        # nicht "tot", sondern permanent durchlässig, und bei `hostname is None`
        # (z. B. `https:///pfad`) ohnehin ein AttributeError.
        #
        # Neu: erst benennen, was gemeint ist, dann zuordnen. Lehrstuhl- und
        # Institutssiten liegen auf *.uni-freiburg.de (cca.informatik,
        # ad-wiki, tf) – sie bekommen eine eigene Klasse mit Obergrenze, damit
        # ein Kurs mit hundert externen Verweisen nicht hundert fremde Server
        # anfährt. Alles andere wird bewusst ignoriert.
        host = (t.hostname or "").lower()
        if not host:
            continue
        if host == DAPHNE_HOST:
            # Interne Daphne-Links
            if t.path.startswith(course_path):
                subpath = t.path[len(course_path):].strip("/")
                if subpath.startswith("links/"):
                    # Weiterleitungslink zu externer Vorlesungswebsite
                    externe_links.append(target)
                elif any(sub in subpath.lower() for sub in ("sheet", "exercise", "assignment", "material", "uebung")):
                    interne_subpages.append(target)
        elif t.scheme in ("http", "https") and (
                host.endswith(".uni-freiburg.de") or host == "uni-freiburg.de"):
            externe_links.append(target)
        # Alles andere (private Seiten, Suchmaschinen, mailto:) bleibt draußen.

    # 2. Daphne-interne Subpages (z. B. Übungsblatt-Detailseiten) untersuchen.
    # Gedeckelt: beliebig viele interne Links zu verfolgen, hieße beliebig
    # viele Requests – die Obergrenze gilt für interne wie externe Seiten
    # gleichermaßen (Bug 65).
    interne_subpages = list(dict.fromkeys(interne_subpages))
    externe_links = list(dict.fromkeys(externe_links))
    if len(interne_subpages) > MAX_EXT_SEITEN or len(externe_links) > MAX_EXT_SEITEN:
        print(f"[!] Daphne: Maximal {MAX_EXT_SEITEN} interne und externe Unterseiten werden gelesen.")
    for subpage in interne_subpages[:MAX_EXT_SEITEN]:
        try:
            sub_html = sess.fetch_html(subpage, referer=course_url, timeout=15.0)
            for href, link_text in htmlpage.SeitenLinks(sub_html).links:
                target = urllib.parse.urljoin(subpage, href)
                t = urllib.parse.urlparse(target)
                path = urllib.parse.unquote(t.path)
                if t.scheme in ("http", "https") and t.hostname and htmlpage.ist_web_datei(path, endungen, mit_medien=mit_medien):
                    name = Path(path).name
                    if name:
                        folder = _folder_fuer_daphne_datei(path, link_text)
                        gefundene_dateien.setdefault(target, (folder, name, target))
        except Exception:
            continue

    # 3. Externe verlinkte Lehrstuhlseiten verfolgen (für Vorlesungsfolien)
    for ext_link in externe_links[:MAX_EXT_SEITEN]:
        try:
            # Drosselung auch hier: die Lehrstuhl-Seiten liegen auf anderen
            # Hosts als Daphne, bekommen also ihren eigenen Takt – aber immer
            # noch einen. Vorher wurde die Menge in schneller Folge abgearbeitet.
            hostlimiter.wartez(ext_link)
            # Weiterleitungsziel ermitteln (z.B. /links/webseite/ -> https://cca.informatik.../cpp/ss25/)
            req = urllib.request.Request(ext_link, method="GET")
            req.add_header("User-Agent", "StudySync/0.1")
            with sess._opener.open(req, timeout=15.0) as resp:
                final_url = resp.geturl()
                if filetypes.is_media_file("", resp.headers.get("Content-Type", "")):
                    continue
                ext_html = downloadlimit.lies_listung(resp).decode("utf-8", "replace")

            # Nur externe Webseiten durchsuchen, nicht zurück zu Daphne
            if urllib.parse.urlparse(final_url).hostname != DAPHNE_HOST:
                ext_files = htmlpage.parse_pdf_links(ext_html, final_url, endungen, mit_medien=mit_medien)
                for f_folder, f_name, f_url in ext_files:
                    folder = f_folder or _folder_fuer_daphne_datei(f_url, f_name)
                    gefundene_dateien.setdefault(f_url, (folder, f_name, f_url))
        except Exception:
            continue

    return sorted(gefundene_dateien.values())


def sync_fach(fach: dict, target_root: Path, on_file=None, pw=None,
              session: DaphneSession | None = None, credentials: tuple[str, str] | None = None):
    """Synchronisiert ein Daphne-Fach mit dem lokalen Dateisystem."""
    from .. import ermittlung

    sess = session or DaphneSession()

    # Falls nicht authentifiziert und Credentials vorliegen -> Login versuchen
    if credentials and not sess.is_authenticated():
        user, passwort = credentials
        if user and passwort:
            sess.login(user, passwort)

    link = fach.get("link")
    if not link:
        raise ValueError("Daphne-Fach hat keinen Link.")

    auswahl = (fach.get("dateiregeln") or {}).get("endungen")
    files = collect_files(link, session=sess, endungen=filetypes.erlaubte_endungen(auswahl), mit_medien=True)
    # `collect_files` hat den Kurs eben vollständig durchsucht (Kursseite,
    # Unterseiten, verlinkte Lehrstuhlseiten). Die Dateinamen sind damit
    # bekannt – sie nur noch in den Endungen-Cache zu schreiben kostet nichts
    # und erspart der Oberfläche einen zweiten Durchlauf durch den Kurs.
    ermittlung.beobachte_namen(fach, [name for _, name, _ in files])
    if not files:
        print(f"[!] Keine Dateien für Daphne-Kurs {fach.get('name')} gefunden ({link}).")
        if not sess.is_authenticated():
            print("[i] Hinweis: Einige Kurse erfordern einen Login bei DaphneTF für Übungsblätter.")
        return

    sorter = Sorter(fach, target_root)
    fehler = 0
    neu = 0
    skip = 0
    print(f"[i] {len(files)} Dateien für {fach.get('name')} auf DaphneTF / Lehrstuhl-Website gefunden.")

    for folder, name, url in files:
        grund = ueberspringgrund(f"{folder}/{name}", fach)
        if grund:
            skip += 1
            melde_uebersprungen(name, grund)
            continue
        dest = versions.dokument_ziel(sorter.final_dest(folder, name), url)
        try:
            status, ziel = sess.download_file(url, referer=link, dest=dest)
        except Exception as e:
            fehler += 1
            print(f"  [fehler] {name}: {e}")
            continue

        if status == "parallel":
            neu += 1
            if on_file:
                on_file(name, "neu", ziel)
            rel_ziel = ziel.relative_to(target_root) if ziel.is_relative_to(target_root) else ziel
            print(f"  [neu] {rel_ziel} (eigene Datei {dest.name} belegt den Namen)")
        elif status == "update":
            neu += 1
            if on_file:
                on_file(name, "version", ziel)
            versions.melde_version(ziel)
        elif status == "unveraendert":
            skip += 1
            if on_file:
                on_file(name, "skip", dest)
            print(f"  [überspringen] unverändert: {name}")
        else:
            neu += 1
            if on_file:
                on_file(name, "neu", dest)
            rel_ziel = dest.relative_to(target_root) if dest.is_relative_to(target_root) else dest
            print(f"  [neu] {name} -> {rel_ziel}")

        # Kein festes `time.sleep(0.3)` mehr: das Warten sitzt jetzt in
        # `download_file` direkt vor dem Request und folgt damit der
        # Einstellung „Uni-Server schonen“ (0,5 s bzw. 1,5 s je Host).

    print(f"[i] Daphne-Sync abgeschlossen: {neu} neu/aktualisiert, {skip} übersprungen.")
    if fehler:
        raise RuntimeError(f"{fehler} Download(s) fehlgeschlagen.")



def ermittle_endungen(fach: dict, opts: dict | None = None) -> list[str]:
    """Die Endungen, die dieser Daphne-Kurs tatsächlich anbietet.

    Reused `collect_files` und damit genau den Kursbaum-Walk des Syncs – also
    dieselbe Metadaten-Aufzählung inklusive Unterseiten und verlinkter
    Lehrstuhlseiten, aber ohne einen einzigen Download. Die vorhandene Session
    wird weiterverwendet; nur wenn sie abgelaufen ist und Zugangsdaten
    hinterlegt sind, wird neu eingeloggt.
    """
    opts = opts or {}
    link = (fach or {}).get("link")
    if not link:
        raise ValueError("Daphne-Bindung hat keinen Link.")

    sess = opts.get("session") or DaphneSession()
    if not sess.is_authenticated():
        creds = tuple(opts.get("creds") or ())
        if len(creds) >= 2 and creds[0] and creds[1]:
            sess.login(creds[0], creds[1])

    return sorted({e for e in (filetypes.endung_aus_name(n)
                               for _, n, _ in collect_files(link, session=sess, mit_medien=True))
                   if e})


# --- Plugin-Schnittstelle -------------------------------------------


def sync_alle(faecher: list[dict], cfg: dict, opts: dict) -> bool:
    """Alle DaphneTF-Fächer mit EINER Sitzung syncen.

    Die Sitzung wird einmal geladen (session_daphne.json) und nur dann neu
    aufgebaut, wenn sie abgelaufen ist und für diese Quelle Zugangsdaten
    hinterlegt sind. Fehlt beides, läuft der Sync anonym weiter – öffentliche
    Kurse sind ohne Login abrufbar.
    """
    creds = (opts or {}).get("creds") or ("", "")
    on_file = (opts or {}).get("on_file")
    pw = (opts or {}).get("pw")
    ziel = Path(cfg["download_dir"])

    sess = DaphneSession()
    if not sess.is_authenticated():
        if creds[0] and creds[1]:
            sess.login(creds[0], creds[1])
        else:
            print("[i] DaphneTF: keine Zugangsdaten hinterlegt – öffentliche Kurse "
                  "werden anonym geladen, geschützte Inhalte übersprungen.")

    gescheitert = False
    for fach in faecher:
        print(f"[i] DaphneTF-Fach: {fach.get('name')} ({fach.get('link')})")
        try:
            sync_fach(fach, ziel, on_file=on_file, pw=pw, session=sess)
        except Exception as e:
            print(f"[fehler] Daphne-Fach {fach.get('name')}: {e}")
            gescheitert = True
    return not gescheitert


def pruefe_login(creds: tuple[str, str]) -> tuple[bool, str]:
    """Anmeldung testen, ohne die gespeicherte Session zu überschreiben."""
    user, passwort = creds
    if not user or not passwort:
        return False, "Kein Benutzername/Passwort angegeben."
    try:
        # Bug 67: login() ruft bei Erfolg automatisch self.save() auf. Mit
        # der echten Session-Datei würde der Test also genau das tun, was die
        # Docstring-Zusage verbietet – die gespeicherte Session überschreiben.
        # Eine Wegwerf-Datei im Temp-Verzeichnis fängt das ab.
        wegwerf = Path(tempfile.gettempdir()) / "temp_daphne_test.json"
        try:
            sess = DaphneSession(session_file=wegwerf)
            if sess.login(user, passwort):
                return True, f"Angemeldet als {user}."
            return False, "DaphneTF lehnt die Zugangsdaten ab."
        finally:
            try:
                wegwerf.unlink(missing_ok=True)
            except OSError:
                pass
    except Exception as e:  # noqa: BLE001
        return False, f"DaphneTF nicht erreichbar ({e})."

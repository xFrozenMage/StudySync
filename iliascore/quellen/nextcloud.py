"""Web-Quelle: herunterladen von einer freien Website per Link.

Aktuell unterstützt: Nextcloud Public Shares (https://host/index.php/s/<token>).
Die Seite wird einmal Kopf-los geöffnet (kein Login nötig), um Session-Cookie
und Request-Token zu übernehmen. Danach läuft alles über normales HTTP
(WebDAV-PROPFIND für die Ordnerliste, /download?path=&files= für Dateien).
"""
from __future__ import annotations

import os
import re
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

from .. import downloadlimit, tls
from .. import filetypes
from .. import versions
from ..filetypes import SUPPORTED_EXTENSIONS
from ._support import gewaehlte_endungen, melde_uebersprungen, ueberspringgrund

NEXTCLOUD_TOKEN_RE = re.compile(r"/s/([A-Za-z0-9_-]+)")

# Nur diese Endungen werden heruntergeladen (kein Video, Audio, etc.)
KEEP_EXTENSIONS = set(SUPPORTED_EXTENSIONS)

QUELLE = {
    "quelle": "web",
    "label": "Nextcloud",
    "symbol": "arrow.down.doc.fill",
    "farbe": "blue",
    "reihenfolge": 2,
    "auth": "keine",
    "oeffentlicher_zugriff": True,
    "felder": [
        {"typ": "name", "platzhalter": "z. B. Übungsblätter"},
        {"typ": "link", "platzhalter": "https://host/index.php/s/<Token>"},
    ],
    "faehigkeiten": ["download"],
}


def is_supported(link: str) -> bool:
    return bool(NEXTCLOUD_TOKEN_RE.search(link or ""))


def _host_from(link: str) -> str:
    parsed = urllib.parse.urlparse(link)
    if not parsed.scheme:
        raise ValueError(f"Link hat keine URL: {link}")
    return f"{parsed.scheme}://{parsed.netloc}"


def _token_from(link: str) -> str:
    m = NEXTCLOUD_TOKEN_RE.search(link or "")
    if not m:
        raise ValueError("Kein Nextcloud-Share-Token im Link gefunden (Muster /s/<token>).")
    return m.group(1)


def _http(host: str, path: str, method: str = "GET",
          headers: dict | None = None, body: bytes | None = None,
          timeout: float = 60.0, versuche: int = 3, max_bytes: int | None = None):
    url = host + path
    req = urllib.request.Request(url, method=method, data=body)
    req.add_header("User-Agent", "StudySync/0.1")
    for k, v in (headers or {}).items():
        req.add_header(k, v)
    # Retry bei transienten Fehlern (503/Timeout) – Nextcloud antwortet auf
    # PROPFIND Depth:infinity gelegentlich kurz mit 503 („instabil bei 503“).
    return tls.fetch(req, timeout=timeout, versuche=versuche, max_bytes=max_bytes)


class WebSession:
    """Cookie + Request-Token einer geöffneten Share-Seite."""

    def __init__(self, host: str, token: str, cookie: str, request_token: str):
        self.host = host
        self.token = token
        self.cookie = cookie
        self.request_token = request_token

    # --- interne Helfer ----------------------------------------------

    def _headers(self) -> dict:
        return {
            "Cookie": self.cookie,
            "X-Requested-With": "XMLHttpRequest",
            "requesttoken": self.request_token,
        }

    def _throttle(self, interval: float = 2.5):
        dt = time.time() - getattr(self, "_last_request", 0)
        if dt < interval:
            time.sleep(interval - dt)
        self._last_request = time.time()

    def _dav_base(self) -> str:
        return f"/public.php/dav/files/{self.token}"

    def _dav_rel_from_href(self, href: str) -> str | None:
        """WebDAV-<d:href> → relativer Pfad unter dem DAV-Root.

        SabreDAV/Nextcloud liefert je nach Instanz relative Pfade ODER absolute
        URIs (RFC-4918-konform), und zwar mit "<d:href>" oder "<D:href>". Wird
        der URL-Pfad extrahiert, funktioniert beides.
        """
        if not href:
            return None
        path = urllib.parse.urlparse(href).path
        root = self._dav_base()
        if not path.startswith(root + "/"):
            return None
        return urllib.parse.unquote(path[len(root):].lstrip("/"))

    def propfind(self, path: str, depth: str = "1") -> str:
        """PROPFIND; path ist der relative Ordnerpfad unter dem Root."""
        # Pfad-Encoding: 'Ü' -> %C3%9C, Slash bleiben, trailing Slash erhalten
        encoded = urllib.parse.quote(path if not path.endswith("/") else path[:-1], safe="/") + ("/" if path.endswith("/") else "")
        status, data, _ = _http(
            self.host, self._dav_base() + encoded,
            method="PROPFIND",
            headers={**self._headers(), "Depth": depth},
        )
        if status not in (207, 200):
            raise RuntimeError(f"PROPFIND {path}: HTTP {status}")
        return data.decode("utf-8", "replace")

    # --- öffentliche API ----------------------------------------------

    def list_dir(self, rel_path: str = "/") -> tuple[list[str], list[str]]:
        """Gibt (Dateien, Unterordner) eines Ordners zurück (relative Pfade)."""
        self._throttle()
        xml = self.propfind(rel_path)
        dates = []
        ordner = []
        # SabreDAV/Nextcloud liefert je nach Instanz "<d:href>" oder "<D:href>" –
        # und die href kann relativ ODER eine absolute URI sein.
        for href in re.findall(r"<[dD]:href>([^<]*)</[dD]:href>", xml):
            rel = self._dav_rel_from_href(href)
            if rel is None or not rel or rel == rel_path.lstrip("/"):
                continue
            if href.endswith("/"):
                ordner.append(rel.rstrip("/"))
            else:
                dates.append(rel)
        return dates, ordner

    def walk(self, endungen: set[str] | None = None,
             beobachte: list | None = None) -> list[str]:
        """Alle Dateien des Shares (relative Pfade) über einen einzigen
        PROPFIND Depth:infinity auf das Wurzelverzeichnis. Das ist zum einen
        sparsamer, zum anderen stabiler als rekursives Listen einzelner
        Ordner, das der Server teils mit 503 beantwortet.

        ``endungen`` ist die vom Nutzer gewählte Auswahl; ohne sie gilt
        ``KEEP_EXTENSIONS``, also exakt der Stand vor den Datei-Regeln. Der
        Filter sitzt hier bewusst *vor* dem Download statt erst im Sync: sonst
        liefe der Server für Dateien, die ohnehin fliegen, erst noch an.

        ``beobachte`` sammelt alle Namen, die der PROPFIND **überhaupt**
        gesehen hat – auch die, die der Filter gerade verwirft. Das kostet
        nichts: dieselbe Antwort wird ohnehin gelesen, und nur so sieht die
        Oberfläche auch eine Endung, die der Sync gar nicht laden würde.
        """
        erlaubt = KEEP_EXTENSIONS if endungen is None else endungen
        return _alle_pfade(self, lambda name: filetypes.endung_erlaubt(name, erlaubt),
                           beobachte=beobachte)

    def alle_endungen(self) -> set[str]:
        """Welche Endungen in **diesem** Share tatsächlich vorkommen.

        Für die Datei-Regeln: dort soll nur stehen, was dieser eine Share
        hergibt. Ermittelt wird das über denselben einen PROPFIND wie der Sync
        – kein zweiter Durchlauf, kein Download, nur die Endung des Namens.
        Bewusst ohne Filter: eine Endung, die der Sync später doch nicht
        laden würde (``.mp4``), muss hier sichtbar sein, sonst könnte der
        Nutzer sie nicht bewusst einschalten.
        """
        return {e for e in (filetypes.endung_aus_name(n) for n in _alle_pfade(self)) if e}

    def download(self, rel_path: str, dest: Path) -> str:
        """Lädt eine Datei herunter und schreibt sie nach dest.

        Rückgabe: (Status, geschriebener Pfad) von versions.ersetze_mit_version –
        "update"/"unveraendert"/"neu"/"parallel", siehe dort. Eine vom Nutzer
        selbst platzierte Datei bleibt unangetastet; der neue Inhalt landet
        dann als „<Name> (N)“ daneben.
        """
        self._throttle(0.8)
        rel_path = rel_path.split("?")[0]
        folder, _, name = rel_path.rpartition("/")
        params = urllib.parse.urlencode(
            {"path": "/" + folder if folder else "", "files": name}
        )
        status, data, headers = _http(
            self.host,
            f"/index.php/s/{self.token}/download?{params}",
            headers=self._headers(),
            timeout=300.0,
            max_bytes=downloadlimit.grenze(),
        )
        if status != 200:
            raise RuntimeError(f"Download {rel_path}: HTTP {status}")
        dest.parent.mkdir(parents=True, exist_ok=True)
        name = Path(rel_path).name
        suffix = Path(rel_path).suffix.lower()
        if suffix == ".pdf" and not data.startswith(b"%PDF"):
            raise ValueError(f"kein PDF-Inhalt ({len(data)} Bytes): {name}")
        tmp = dest.with_name(dest.name + ".part")
        with open(tmp, "wb") as fh:
            fh.write(data)
            fh.flush()
            os.fsync(fh.fileno())
        return versions.ersetze_mit_version(tmp, dest)


def _alle_pfade(sess, behalte=None, beobachte: list | None = None) -> list[str]:
    """Alle Dateipfade eines Shares aus EINEM Depth:infinity-PROPFIND.

    ``behalte`` ist ein optionaler Filter auf den relativen Pfad. Der PROPFIND
    ist der teure Teil – deshalb teilen sich Sync und Endungs-Ermittlung diesen
    einen Durchlauf hier, statt ihn zu duplizieren. ``sess`` ist bewusst nur
    „irgendwas mit propfind/_throttle", damit die Tests eine Attrappe einsetzen
    können, ohne den Browser zu starten.

    ``beobachte`` bekommt **jeden** Dateinamen dieser Antwort, also auch die,
    die ``behalte`` verwirft. Die Antwort ist dieselbe; nur die Python-Seite
    schaut anders hin. Genau das macht die Beobachtung beim Sync gratis – und
    nur so sieht die Oberfläche eine Endung, die der Filter nicht laden würde.
    """
    sess._throttle()
    xml = sess.propfind("/", depth="infinity")
    dates = []
    # SabreDAV/Nextcloud liefert je nach Instanz "<d:href>" oder "<D:href>"
    # – und die href kann relativ ODER eine absolute URI (https://…) sein.
    for href in re.findall(r"<[dD]:href>([^<]*)</[dD]:href>", xml):
        rel = sess._dav_rel_from_href(href)
        if rel is None or not rel or href.endswith("/"):
            continue
        if beobachte is not None:
            beobachte.append(rel)
        if behalte is None or behalte(rel):
            dates.append(rel)
    return dates


def _requesttoken_from_html(html: str) -> str:
    m = re.search(r'data-requesttoken="([^"]+)"', html)
    if not m:
        raise RuntimeError("Kein requesttoken im HTML gefunden.")
    return m.group(1)


def open_session(link: str, pw=None) -> WebSession:
    """Öffnet die Share-Seite Kopf-los und gibt eine Session zurück.

    pw ist eine (offene) sync_playwright()-Instanz. Wenn nichts übergeben
    wird, wird eine temporäre gestartet. Der Browser wird pro Aufruf
    geschlossen; Session-Cookie + Requesttoken bleiben erhalten.
    """
    token = _token_from(link)
    host = _host_from(link)

    if pw is None:
        # Temporäre Instanz, z.B. für Tests ohne laufende sync_playwright().
        # Wichtig: mit eigenem Context-Manager schließen, sonst bleibt der
        # interne asyncio-Loop hängen (Warnings beim Prozessende).
        from playwright.sync_api import sync_playwright
        with sync_playwright() as temp_pw:
            return _open_with(pw=temp_pw, host=host, token=token, link=link)
    return _open_with(pw=pw, host=host, token=token, link=link)


def _open_with(pw, host: str, token: str, link: str) -> WebSession:
    browser = pw.chromium.launch(headless=True)
    try:
        context = browser.new_context()
        page = context.new_page()
        page.goto(link, wait_until="load", timeout=90_000)
        page.wait_for_timeout(1500)
        html = page.content()
        cookie = "; ".join(
            f"{c['name']}={c['value']}"
            for c in context.cookies()
            if c["name"] not in ("__Host-nc_sameSiteCookielax", "__Host-nc_sameSiteCookiestrict")
        )
    finally:
        browser.close()

    rt = _requesttoken_from_html(html)
    try:
        st, data, _ = _http(
            host, f"/public.php/dav/files/{token}/",
            method="PROPFIND",
            headers={"Cookie": cookie, "X-Requested-With": "XMLHttpRequest", "requesttoken": rt, "Depth": "1"},
        )
        if st not in (207, 200):
            raise RuntimeError(f"PROPFIND-Ersttest: HTTP {st}")
    except urllib.error.HTTPError as e:
        raise RuntimeError(f"Freie Seite nicht lesbar (HTTP {e.code}). Ist der Share öffentlich?") from e

    return WebSession(host, token, cookie, rt)


def ermittle_endungen(fach: dict, opts: dict | None = None) -> list[str]:
    """Die Endungen, die **dieser** Share wirklich enthält.

    Läuft über genau den einen PROPFIND, den der Sync auch macht, und liest
    nur die Namen – kein Download. Damit steht in den Datei-Regeln nicht eine
    Schätzung, sondern der Share-Inhalt: ein Nextcloud-Link mit Übungsblättern
    hat ``.pdf`` und ``.zip``, ein zweiter mit Filmen gar nichts davon.
    """
    link = (fach or {}).get("link")
    if not link:
        raise ValueError("Nextcloud-Bindung hat keinen Link.")
    session = open_session(link, pw=(opts or {}).get("pw"))
    return sorted(session.alle_endungen())


def sync_fach(fach: dict, target_root: Path, on_file=None, pw=None):
    """Lädt alle Dateien eines Nextcloud-Fachs sortiert nach Ziel herunter."""
    from .. import ermittlung
    from ..organize import Sorter

    link = fach.get("link")
    if not link:
        raise ValueError("Web-Fach hat keinen Link.")
    session = open_session(link, pw=pw)
    sorter = Sorter(fach, target_root)

    gesehen: list[str] = []
    baum = session.walk(gewaehlte_endungen(fach), beobachte=gesehen)
    # Der PROPFIND eben hat den ganzen Share gesehen – auch das, was die
    # Auswahl des Nutzers ausschließt. Genau das sind die Endungen, die in
    # den Datei-Regeln stehen sollen, sonst könnte er sie nicht einschalten.
    # Kein zweiter PROPFIND, kein Download.
    ermittlung.beobachte_namen(fach, gesehen)
    if not baum:
        print("[!] Keine Dateien im Share gefunden.")
        return

    neu = 0
    skip = 0
    fehler = 0
    for rel in baum:
        folder, _, name = rel.rpartition("/")
        grund = ueberspringgrund(rel, fach)
        if grund:
            skip += 1
            melde_uebersprungen(name, grund)
            continue
        dest = sorter.final_dest(folder, name)
        try:
            status, ziel = session.download(rel, dest)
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
            print(f"  [version] datei={ziel.name} pfad={ziel}")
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
        time.sleep(0.3)

    print(f"[i] {neu} neu geladen, {skip} übersprungen, {fehler} Fehler.")
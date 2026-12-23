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

from .. import downloadlimit, gueltigkeit, hostlimiter, tls
from .. import filetypes
from .. import versions
from ._support import gewaehlte_endungen, melde_uebersprungen, pruefe_wartung, ueberspringgrund

NEXTCLOUD_TOKEN_RE = re.compile(r"/(?:index\.php/)?s/([A-Za-z0-9_-]+)")

# Header, die niemals an einen fremden Host mitwandern dürfen, wenn ein
# Redirect den Host wechselt (Bug 64): Cookie und requesttoken gehören zur
# eigenen Session, X-Requested-With/Authorization sind ebenfalls sensibel.
_SENSITIVE_HEADER_NAMEN = ("cookie", "requesttoken", "x-requested-with", "authorization")


class _RedirectOhneSensitiveHandler(urllib.request.HTTPRedirectHandler):
    """Wirft sensitive Header bei einem Host-Wechsel während eines Redirects weg.

    urllib kopiert beim Redirect die Header der ursprünglichen Anfrage auf
    den neuen Request – auch ``Cookie`` und ``requesttoken``. Folgt ein
    Share-Link einem Redirect auf eine externe Domain, gingen diese Werte
    sonst unverschlüsselt dorthin mit. Gleicher Host: alles bleibt erhalten.
    """

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        neu = super().redirect_request(req, fp, code, msg, headers, newurl)
        if neu is None:
            return None
        alt_host = urllib.parse.urlparse(req.full_url).netloc
        neu_host = urllib.parse.urlparse(newurl).netloc
        if urllib.parse.urlsplit(req.full_url).scheme == "https" and urllib.parse.urlsplit(newurl).scheme != "https":
            raise ValueError("Unsichere Weiterleitung der Nextcloud-Verbindung.")
        if alt_host != neu_host:
            # remove_header ist case-sensitive und add_header normalisiert die
            # Großschreibung – also selbst groß/klein-unsensibel löschen.
            for name in _SENSITIVE_HEADER_NAMEN:
                for k in [k for k in neu.headers if k.lower() == name]:
                    del neu.headers[k]
        return neu


#: Opener für alle Nextcloud-Anfragen: mit dem Redirect-Handler, der
#: sensitive Header bei Host-Wechseln verwirft (Bug 64).
_OPENER = urllib.request.build_opener(
    _RedirectOhneSensitiveHandler(),
    urllib.request.HTTPSHandler(context=tls.get_shared_ssl_context()),
)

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
    if not link or "://" not in link:
        return False
    # Nur im Pfad suchen: „/s/<token>“ ist ein Pfadelement eines Share-Links
    # und darf nicht irgendwo im Text (z. B. einer Query) auftauchen (Bug 63).
    parsed = urllib.parse.urlparse(link)
    return parsed.scheme in ("http", "https") and bool(parsed.hostname and NEXTCLOUD_TOKEN_RE.search(parsed.path))


def _host_from(link: str) -> str:
    parsed = urllib.parse.urlparse(link)
    if not parsed.scheme:
        raise ValueError(f"Link hat keine URL: {link}")
    match = NEXTCLOUD_TOKEN_RE.search(parsed.path)
    prefix = parsed.path[:match.start()] if match else ""
    return f"{parsed.scheme}://{parsed.netloc}{prefix}"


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
    status, data, headers = tls.fetch(
        req, timeout=timeout, versuche=versuche, max_bytes=max_bytes,
        opener=_OPENER)
    # Wartungsseite statt WebDAV-Antwort (z. B. während eines Nextcloud-Updates):
    # Das Fenster gilt für die ganze Quelle.
    pruefe_wartung(url, status, data, (headers or {}).get("Content-Type", ""))
    return status, data, headers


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
        # Der eigene Abstand gilt prozessintern; der zentrale Limiter bringt
        # zusätzlich die Sperrung gegen einen zweiten Lauf (App + LaunchAgent),
        # den dieses Attribut allein nicht sieht.
        hostlimiter.wartez(self.host)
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
        root = urllib.parse.urlsplit(self.host).path + self._dav_base()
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
            # Liste wie Liste behandeln: der Share-Pfad ist unbegrenzt tief,
            # die Antwort entsprechend potenziell groß.
            max_bytes=downloadlimit.LISTUNG_MAX_BYTES,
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
             beobachte: list | None = None,
             meta: dict | None = None) -> list[str]:
        """Alle Dateien des Shares (relative Pfade) über einen einzigen
        PROPFIND Depth:infinity auf das Wurzelverzeichnis. Das ist zum einen
        sparsamer, zum anderen stabiler als rekursives Listen einzelner
        Ordner, das der Server teils mit 503 beantwortet.

        ``endungen`` ist die vom Nutzer gewählte Auswahl. Im Standard werden
        Audio und Video schon vor dem Download ausgefiltert.

        ``beobachte`` sammelt alle Namen, die der PROPFIND **überhaupt**
        gesehen hat – auch die, die der Filter gerade verwirft. Das kostet
        nichts: dieselbe Antwort wird ohnehin gelesen, und nur so sieht die
        Oberfläche auch eine Endung, die der Sync gar nicht laden würde.

        ``meta`` füllt ``pfad -> {etag, last_modified, size}``. Der PROPFIND
        liefert die Validatoren ohnehin mit; über sie lässt sich im Sync
        entscheiden, ohne *einen* Download-Request zu senden, ob sich eine
        Datei geändert hat. Auch das kostet nichts Extraes.
        """
        return _alle_pfade(self, lambda name: filetypes.endung_erlaubt(name, endungen),
                           beobachte=beobachte, meta=meta)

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

    def _download_pfad(self, rel_path: str) -> str:
        """Pfad-Teil des Download-Endpunkts (host bleibt dran für `_http`)."""
        folder, _, name = rel_path.rpartition("/")
        params = urllib.parse.urlencode(
            {"path": "/" + folder if folder else "", "files": name}
        )
        return f"/index.php/s/{self.token}/download?{params}"

    def download_url(self, rel_path: str) -> str:
        """Der Voll-URL des Download-Endpunkts für einen Share-Pfad.

        Reine String-Rechnung, kein Netz – der Sync braucht die URL, um sie
        als Bezug in den Validatoren-Cache zu schreiben.
        """
        return self.host + self._download_pfad(rel_path)

    def download(self, rel_path: str, dest: Path) -> str:
        """Lädt eine Datei herunter und schreibt sie nach dest.

        Rückgabe: (Status, geschriebener Pfad) von versions.ersetze_mit_version –
        "update"/"unveraendert"/"neu"/"parallel", siehe dort. Eine vom Nutzer
        selbst platzierte Datei bleibt unangetastet; der neue Inhalt landet
        dann als „<Name> (N)“ daneben.

        Mit gespeichertem ETag wird ``If-None-Match`` mitgeschickt; ein
        ``304`` spert die Übertragung des Körpers komplett.
        """
        self._throttle(0.8)
        url = self.download_url(rel_path)
        dest = versions.sync_ziel(dest)
        schl = versions.hash_schluessel(dest)
        extra = gueltigkeit.konditions_headers(schl, url) if gueltigkeit.lokal_bestaetigt(schl, dest) else {}
        status, data, headers = _http(
            self.host,
            self._download_pfad(rel_path),
            headers={**self._headers(), **extra},
            timeout=300.0,
            max_bytes=downloadlimit.grenze(),
        )
        if status == 304:
            if dest.is_file() and gueltigkeit.lokal_bestaetigt(schl, dest):
                gueltigkeit.merke(schl, url,
                                  etag=gueltigkeit.header(headers, "ETag"),
                                  last_modified=gueltigkeit.header(headers, "Last-Modified"))
                return "unveraendert", dest
            # 304 ohne lokale Datei: einmal ohne Bedingung neu laden.
            status, data, headers = _http(
                self.host, self._download_pfad(rel_path),
                headers=self._headers(), timeout=300.0,
                max_bytes=downloadlimit.grenze())
        if status != 200:
            raise RuntimeError(f"Download {rel_path}: HTTP {status}")
        dest.parent.mkdir(parents=True, exist_ok=True)
        name = Path(rel_path).name
        suffix = Path(rel_path).suffix.lower()
        if not data:
            raise ValueError(f"Leere Antwort beim Download: {name}")
        if suffix == ".pdf" and not data.startswith(b"%PDF"):
            raise ValueError(f"kein PDF-Inhalt ({len(data)} Bytes): {name}")
        tmp = versions.temp_download_pfad(dest)
        with open(tmp, "wb") as fh:
            fh.write(data)
            fh.flush()
            os.fsync(fh.fileno())
        ergebnis = versions.ersetze_mit_version(tmp, dest)
        _, ziel = ergebnis
        gueltigkeit.merke(versions.hash_schluessel(ziel), url,
                          etag=gueltigkeit.header(headers, "ETag"),
                          last_modified=gueltigkeit.header(headers, "Last-Modified"),
                          size=len(data), inhalt_sha256=versions.bytes_sha256(data))
        return ergebnis


def _alle_pfade(sess, behalte=None, beobachte: list | None = None,
                meta: dict | None = None) -> list[str]:
    """Alle Dateipfade eines Shares aus EINEM Depth:infinity-PROPFIND.

    ``behalte`` ist ein optionaler Filter auf den relativen Pfad. Der PROPFIND
    ist der teure Teil – deshalb teilen sich Sync und Endungs-Ermittlung diesen
    einen Durchlauf hier, statt ihn zu duplizieren. ``sess`` ist bewusst nur
    „irgendwas mit propfind/_throttle", damit die Tests eine Attrappe einsetzen
    können, ohne den Browser zu starten.

    ``beobachte`` bekommt **jeden** Dateinamen dieser Antwort, also auch die,
    die ``behalte`` verwirft. Die Antwort dieselbe; nur die Python-Seite
    schaut anders hin. Genau das macht die Beobachtung beim Sync gratis – und
    nur so sieht die Oberfläche eine Endung, die der Filter nicht laden würde.

    ``meta`` sammelt pro Pfad die Validatoren der Antwort (``etag``/
    ``last_modified``/``size``). Der Server liefert sie ohnehin mit – ohne
    diese Stelle wären sie unausgewertet und jede unveränderte Datei würde
    beim Sync trotzdem heruntergeladen.
    """
    sess._throttle()
    xml = sess.propfind("/", depth="infinity")
    dates = []
    # SabreDAV/Nextcloud liefert je nach Instanz "<d:href>" oder "<D:href>"
    # – und die href kann relativ ODER eine absolute URI (https://…) sein.
    for eintrag in _lese_eintraege(xml, sess):
        rel = eintrag["rel"]
        if rel is None or not rel or eintrag["ordner"]:
            continue
        if beobachte is not None:
            beobachte.append(rel)
        if meta is not None:
            meta[rel] = {"etag": eintrag["etag"],
                         "last_modified": eintrag["last_modified"],
                         "size": eintrag["size"]}
        if behalte is None or behalte(rel):
            dates.append(rel)
    return dates


def _lese_eintraege(xml: str, sess) -> list[dict]:
    """Alle ``<d:response>``-Blöcke einer PROPFIND-Antwort auslesen.

    Liefert ``{rel, ordner, etag, last_modified, size}`` je Eintrag. Die
    Auswertung geht über ElementTree statt über den href-Regex der Vorversion:
    die Validatoren stehen *im selben* ``<d:response>`` wie der Pfad, und ein
    Regex über den ganzen Dokumenttext könnte sie keinem Pfad zuordnen.

    Schlägt das Parsen fehl (defektes XML), wird auf die alte href-Liste
    zurückgefallen – dann eben ohne Validatoren, aber mit denselben Pfaden.
    """
    import xml.etree.ElementTree as ET

    def lokal(tag) -> str:
        return str(tag).rsplit("}", 1)[-1].lower()

    try:
        wurzel = ET.fromstring(xml)
    except Exception:
        wurzel = None

    eintraege: list[dict] = []
    if wurzel is not None:
        for resp in wurzel.iter():
            if lokal(resp.tag) != "response":
                continue
            href = etag = last_modified = ""
            size: int | None = None
            ist_ordner = False
            for el in resp.iter():
                name = lokal(el.tag)
                text = (el.text or "").strip()
                if name == "href" and not href:
                    href = text
                elif name == "getetag" and not etag:
                    etag = text
                elif name == "getlastmodified" and not last_modified:
                    last_modified = text
                elif name == "getcontentlength" and size is None and text:
                    try:
                        size = int(text)
                    except ValueError:
                        size = None
                elif name == "collection" and (el.text is None):
                    ist_ordner = True
            if not href:
                continue
            eintraege.append({
                "rel": sess._dav_rel_from_href(href),
                "ordner": ist_ordner or href.endswith("/"),
                "etag": etag,
                "last_modified": last_modified,
                "size": size,
            })
        if eintraege:
            return eintraege

    # Fallback: nur die hrefs (alte Regex-Weise), ohne Validatoren.
    for href in re.findall(r"<[dD]:href>([^<]*)</[dD]:href>", xml):
        eintraege.append({
            "rel": sess._dav_rel_from_href(href),
            "ordner": href.endswith("/"),
            "etag": "",
            "last_modified": "",
            "size": None,
        })
    return eintraege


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
        antwort = page.goto(link, wait_until="load", timeout=90_000)
        page.wait_for_timeout(1500)
        html = page.content()
        pruefe_wartung(
            page.url or link,
            int(getattr(antwort, "status", 0) or 0) or None, html, "text/html")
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
    metas: dict[str, dict] = {}
    baum = session.walk(gewaehlte_endungen(fach), beobachte=gesehen, meta=metas)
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
        dest = versions.dokument_ziel(sorter.final_dest(folder, name), session.download_url(rel))
        # Validatoren aus dem PROPFIND gegen den lokalen Stand: ist die Datei
        # unverändert, gibt es hier KEINEN Download-Request. Das ist der
        # eigentliche Zweck des Listings – der Server schickt die ETags
        # ohnehin mit, wir haben sie nur nie ausgewertet.
        eintrag = metas.get(rel) or {}
        dest = versions.sync_ziel(dest)
        schl = versions.hash_schluessel(dest)
        if gueltigkeit.gleicht(schl, dest,
                               url=session.download_url(rel),
                               etag=eintrag.get("etag"),
                               last_modified=eintrag.get("last_modified"),
                               size=eintrag.get("size")):
            skip += 1
            gueltigkeit.merke(schl, session.download_url(rel),
                              etag=eintrag.get("etag"),
                              last_modified=eintrag.get("last_modified"),
                              size=eintrag.get("size"))
            if on_file:
                on_file(name, "skip", dest)
            print(f"  [überspringen] unverändert: {name}")
            continue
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
        time.sleep(0.3)

    print(f"[i] {neu} neu geladen, {skip} übersprungen, {fehler} Fehler.")
    if fehler:
        raise RuntimeError(f"{fehler} Download(s) fehlgeschlagen.")

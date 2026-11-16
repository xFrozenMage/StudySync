"""Allgemeine HTML-Seite: lädt alle PDF-Dateien einer Website ohne Login.

Die gegebene Seite (z.B. eine Wiki-Seite oder Vorlesungsseite) wird per
GET geladen. Alle <a href="...">-Links, deren Ziel auf .pdf endet, werden
aufgelöst (relativ wie absolut, auch auf anderen Hosts) und sortiert
heruntergeladen. Der Ordner-Kontext für den Sorter kommt aus dem URL-Pfad
der Datei, sodass z.B. ".../folien/vorlesung-01.pdf" nach Folien/ und
".../uebungen/blatt-01.pdf" nach Uebungen/ einsortiert wird.
"""
from __future__ import annotations

import os
import re
import time
import urllib.parse
import urllib.request
from pathlib import Path

from .. import filetypes
from .. import downloadlimit, gueltigkeit, hostlimiter, tls
from .. import versions
from ..filetypes import is_supported_file
from ._support import melde_uebersprungen, ueberspringgrund

PDF_SUFFIX = ".pdf"

_HREF_RE = re.compile(r'<a\s+[^>]*href=["\']([^"\']+)["\']', re.IGNORECASE)

# Auskommentierte Zeilen sind keine Links. Ein Regex über den Roh-HTML-Text
# sieht sie aber trotzdem – auf Vorlesungsseiten ist das der Normalfall:
# Blätter, die noch nicht existieren, werden als `<!-- <a href="Blatt3.pdf"> -->`
# vorbereitet. Ohne dieses Entfernen meldet der Sync sie als 404-Fehler.
# Ein nicht geschlossener Kommentar läuft laut HTML-Spezifikation bis zum Ende.
_KOMMENTAR_RE = re.compile(r"<!--.*?(?:-->|\Z)", re.DOTALL)

# Nur Leerzeichen und Steuerzeichen: Sie sind in einem href ungültig und
# lassen `urllib.request` mit `InvalidURL: URL can't contain control
# characters` scheitern, bevor überhaupt ein Request rausgeht. Alles andere
# bleibt unangetastet, damit bereits kodierte URLs (`%20`) nicht doppelt
# kodiert werden.
_UNGUELTIG_RE = re.compile(r"[\x00-\x20\x7f]")


def _kodiere_url(url: str) -> str:
    """Kodiert Leerzeichen/Steuerzeichen, lässt den Rest der URL unverändert."""
    return _UNGUELTIG_RE.sub(lambda m: urllib.parse.quote(m.group(0)), url)

QUELLE = {
    "quelle": "html",
    "label": "Website",
    "symbol": "globe",
    "farbe": "teal",
    "reihenfolge": 3,
    "auth": "keine",
    "oeffentlicher_zugriff": True,
    # Diese Quelle akzeptiert JEDEN http(s)-Link. Sie darf deshalb bei der
    # Link-Erkennung nur zuletzt drankommen, sonst würde sie jede neue,
    # spezifischere Quelle (Moodle, Moodle-Link, ...) verschlucken.
    "fallback": True,
    "felder": [{"typ": "name"}, {"typ": "link"}],
    "faehigkeiten": ["download"],
}


def is_supported(link: str) -> bool:
    parsed = urllib.parse.urlparse(link or "")
    return parsed.scheme in ("http", "https") and bool(parsed.netloc)


def _page_html(link: str, timeout: float = 60.0) -> str:
    # Zentrale Drosselung je Host (auch über Prozesse hinweg) – hier kommen
    # die Seitenaufrufe der Kursliste und der Unterseiten zusammen.
    hostlimiter.wartez(link)
    req = urllib.request.Request(link, method="GET")
    req.add_header("User-Agent", "StudySync/0.1")
    _, data, _ = tls.fetch(req, timeout=timeout,
                           max_bytes=downloadlimit.LISTUNG_MAX_BYTES)
    return data.decode("utf-8", "replace")


def parse_pdf_links(html: str, base: str) -> list[tuple[str, str, str]]:
    """Alle Download-Links im HTML als (ordner, dateiname, url), dedupliziert und sortiert."""
    gefunden: dict[str, tuple[str, str, str]] = {}
    html = _KOMMENTAR_RE.sub("", html)
    for m in _HREF_RE.finditer(html):
        href = m.group(1).strip()
        target = _kodiere_url(urllib.parse.urljoin(base, href))
        t = urllib.parse.urlparse(target)
        if t.scheme not in ("http", "https"):
            continue
        path = urllib.parse.unquote(t.path)
        if not is_supported_file(path):
            continue
        name = Path(path).name
        if not name:
            continue
        folder = path.rsplit("/", 1)[0].lstrip("/") if "/" in path else ""
        gefunden.setdefault(target, (folder, name, target))
    return sorted(gefunden.values())


# Alias für semantische Konsistenz
parse_file_links = parse_pdf_links


def _direct_pdf_entry(link: str) -> tuple[str, str, str] | None:
    """Wenn der Link selbst direkt auf eine unterstützte Datei zeigt: (ordner, name, url)."""
    t = urllib.parse.urlparse(link or "")
    if t.scheme not in ("http", "https") or not t.netloc:
        return None
    path = urllib.parse.unquote(t.path)
    if not is_supported_file(path):
        return None
    name = Path(path).name
    folder = path.rsplit("/", 1)[0].lstrip("/") if "/" in path else ""
    return (folder, name, link)


def collect_pdfs(link: str) -> list[tuple[str, str, str]]:
    """Alle Dateien der Quelle als (ordner, dateiname, url).

    Der Link zeigt entweder direkt auf eine Datei oder auf eine Seite,
    deren direkte Download-Links eingesammelt werden (Unterseiten werden nicht
    gekrochen).
    """
    direkt = _direct_pdf_entry(link)
    if direkt is not None:
        return [direkt]
    html = _page_html(link)
    return parse_pdf_links(html, link)


collect_files = collect_pdfs


def _download(url: str, referer: str, dest: Path, timeout: float = 300.0,
              versuche: int = 3, _bedingt: bool = True) -> str:
    """Lädt eine Datei und legt sie unter dest ab.

    Rückgabe: (Status, geschriebener Pfad) von versions.ersetze_mit_version –
    "update"/"unveraendert"/"neu"/"parallel", siehe dort. Eine vom Nutzer
    selbst platzierte Datei bleibt unangetastet; der neue Inhalt landet dann
    als „<Name> (N)“ daneben.

    Zwei Stufen, bevor Bytes fließen:

    1. :func:`gueltigkeit.schnell_unveraendert` – gar kein Request, wenn die
       Datei vor Kurzem bereits kontrolliert wurde (Server ohne Validator).
    2. ``If-None-Match``/``If-Modified-Since`` – der Server antwortet mit
       ``304`` und schickt nichts; der Körper wird nie übertragen.
    """
    dest = versions.sync_ziel(dest)
    schl = versions.hash_schluessel(dest)
    if gueltigkeit.schnell_unveraendert(schl, dest, url):
        return "unveraendert", dest

    # Erst nach dem lokalen Vorab-Skip drosseln: Wer gar nicht fragt, soll
    # auch nicht warten. Für alle übrigen gilt derselbe Takt wie überall sonst
    # – ersetzt die bisher feste `sleep(0.4)` am Ende der Schleife, die auch
    # dann lief, wenn gar kein Request nötig war.
    hostlimiter.wartez(url)

    alt = gueltigkeit.holen().hole(schl)
    konditional = (_bedingt and bool(alt) and dest.is_file()
                   and gueltigkeit.lokal_bestaetigt(schl, dest))

    req = urllib.request.Request(url, method="GET")
    req.add_header("User-Agent", "StudySync/0.1")
    if referer:
        req.add_header("Referer", referer)
    if konditional:
        for kopf, wert in gueltigkeit.konditions_headers(schl, url).items():
            req.add_header(kopf, wert)

    status, data, headers = tls.fetch(req, timeout=timeout, versuche=versuche,
                                      max_bytes=downloadlimit.grenze())
    if status == 304:
        if gueltigkeit.lokal_bestaetigt(schl, dest):
            # Der Server hat bestätigt: nichts geändert. Nur die Prüfzeit
            # auffrischen – nichts laden, nichts schreiben.
            gueltigkeit.merke(schl, url,
                              etag=gueltigkeit.header(headers, "ETag"),
                              last_modified=gueltigkeit.header(headers, "Last-Modified"))
            return "unveraendert", dest
        # 304 ohne lokale Datei (dazwischen gelöscht): einmal ohne Bedingung
        # neu anfragen. `_bedingt=False` verhindert die Schleife.
        return _download(url, referer, dest, timeout=timeout, versuche=versuche,
                         _bedingt=False)

    if not data or len(data) == 0:
        raise ValueError("Datei ist leer")
    if dest.suffix.lower() == ".pdf" and not data.startswith(b"%PDF"):
        raise ValueError("kein PDF-Inhalt")
    dest.parent.mkdir(parents=True, exist_ok=True)
    tmp = dest.with_name(dest.name + ".part")
    with open(tmp, "wb") as fh:
        fh.write(data)
        fh.flush()
        os.fsync(fh.fileno())
    ergebnis = versions.ersetze_mit_version(tmp, dest)
    # Erst nach dem Ersetzen merken: Bei "parallel" liegt die Datei unter
    # einem anderen Pfad, und der ist es, den der nächste Lauf prüft.
    _, ziel = ergebnis
    gueltigkeit.merke(versions.hash_schluessel(ziel), url,
                      etag=gueltigkeit.header(headers, "ETag"),
                      last_modified=gueltigkeit.header(headers, "Last-Modified"),
                      size=len(data), inhalt_sha256=versions.bytes_sha256(data))
    return ergebnis


def ermittle_endungen(fach: dict, opts: dict | None = None) -> list[str]:
    """Die Endungen, die auf **dieser** Seite verlinkt sind.

    Ein GET auf die Seite, dieselbe Aufzählung wie der Sync – nur ohne den
    Download. Ohne Datei-Anhang (z.B. weil die Seite JS lädt) kommt eine leere
    Liste zurück; der Aufrufer meldet das als „nicht ermittelt", statt eine
    leere Auswahl zu erfinden.
    """
    link = (fach or {}).get("link")
    if not link:
        raise ValueError("Website-Bindung hat keinen Link.")
    return sorted({e for e in (filetypes.endung_aus_name(name)
                               for _, name, _ in collect_pdfs(link)) if e})


def sync_fach(fach: dict, target_root: Path, on_file=None, pw=None):
    """Lädt alle PDFs der Website sortiert nach Ziel herunter.

    pw wird nicht benötigt (kein Login/Browser) und nur der API-Konsistenz
    mit weblink.sync_fach wegen zulässig.
    """
    from .. import ermittlung
    from ..organize import Sorter

    link = fach.get("link")
    if not link:
        raise ValueError("Link-Fach hat keinen Link.")
    pdfs = collect_pdfs(link)
    # Was die Seite verlinkt, gilt auch ohne Download – die Aufzählung oben
    # ist der komplette Bestand. Damit sind die Datei-Regeln dieser Bindung
    # nach jedem Sync aktuell, ohne dass die Seite ein zweites Mal gelesen
    # werden muss.
    ermittlung.beobachte_namen(fach, [name for _, name, _ in pdfs])
    if not pdfs:
        print(f"[!] Keine PDF-Dateien auf {link} gefunden.")
        print("[i] Es werden nur direkte .pdf-Download-Links auf genau dieser Seite eingelesen (keine Unterseiten).")
        print("[i] Prüfe, ob die Seite die PDFs anklickt statt direkt zu verlinken.")
        return

    sorter = Sorter(fach, target_root)
    neu = 0
    skip = 0
    print(f"[i] {len(pdfs)} PDF-Dateien auf der Seite gefunden.")
    for folder, name, url in pdfs:
        grund = ueberspringgrund(f"{folder}/{name}", fach)
        if grund:
            skip += 1
            melde_uebersprungen(name, grund)
            continue
        dest = sorter.final_dest(folder, name)
        try:
            status, ziel = _download(url, referer=link, dest=dest)
        except Exception as e:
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
        # Kein `time.sleep(0.4)` mehr: das Warten sitzt jetzt in `_download`
        # direkt vor dem Request (und deckt damit auch die anderen Quellen ab).

    print(f"[i] {neu} neu geladen, {skip} übersprungen.")
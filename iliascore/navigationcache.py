"""Verifizierter Schnellweg für unveränderte ILIAS-Ordner.

Keine abgelaufenen Inhaltslisten: Auch ein Cache-Treffer benötigt eine frische
Serverantwort. Nur Listen, deren Server-HTML bei einer Browsernavigation mit
dem gerenderten DOM übereinstimmte, dürfen den Seitenaufbau überspringen.
"""
from __future__ import annotations

import hashlib
import json
import os
import time
from pathlib import Path
from urllib.parse import urlparse

from . import hostlimiter, wartung
from .config import atomic_write_text

TTL = 30 * 24 * 3600
VERSION = 2
TREFFER = 0

EXTRAKTOR = """nodes => nodes.map(n => {
            const a = n.querySelector('a[href*="ilias.php"], a[href*="goto.php"], a[href*="_file_"], a[href*="_fold_"]');
            // Der echte Dateiname steht in dieser ILIAS-Version weder im Titel
            // noch im Link: Der Titel ist der Dateiname OHNE Endung
            // („Vorlesungsfolien-2026-04-20"), der Link ein `cmd=sendfile` ohne
            // Namen. Er steht im aria-label des Aktions-Knopfes der Zeile.
            const zeile = n.closest('.il_ContainerListItem') || n.parentElement;
            let datei = '';
            const knopf = zeile && zeile.querySelector('button[aria-label*=" für "]');
            if (knopf) {
                // Das Label kann maschinelles HTML enthalten – der Seitenkopf
                // trägt „Aktionen für <span class="hidden-xs">Aktionen</span>“.
                // Erst die Tags entfernen und die Entitäten lesbar machen, sonst
                // landet der Markup-Text im Dateinamen.
                const roh = (knopf.getAttribute('aria-label') || '')
                    .replace(/<[^>]*>/g, ' ')
                    .replace(/&lt;/g, '<').replace(/&gt;/g, '>')
                    .replace(/&quot;/g, '"').replace(/&amp;/g, '&')
                    .replace(/&#(\\d+);/g, (_, n) => String.fromCharCode(+n))
                    .replace(/\\s+/g, ' ').trim();
                // Der Dateiname steht hinter „für“. Greedy bis zum Ende, nicht
                // lazy: ein Dateiname darf selbst „für“ enthalten
                // („Skript für Klausur.pdf“), das gehört zum Namen.
                const m = roh.match(/\\ für\\s+(.+)$/);
                if (m) { datei = m[1].trim(); }
            }
            // Andere Oberflächen: der Typ steht als erstes `il_ItemProperty`
            // („pdf“ statt „.pdf“). Nur als Ersatz – er ist geraten, nicht belegt.
            let typ = '';
            const prop = zeile && zeile.querySelector('.il_ItemProperties .il_ItemProperty');
            if (prop) { typ = (prop.textContent || '').trim(); }
            return {
                href: a ? a.getAttribute('href') : '',
                text: (n.textContent || '').trim().replace(/\\s+/g, ' ').slice(0, 120),
                datei: datei, typ: typ
            };
        })"""


def standard_verzeichnis() -> Path:
    return Path(os.environ.get("STUDYSYNC_NAVIGATION_CACHE_DIR") or
                Path(__file__).resolve().parent.parent / ".navigation_cache")


def _pfad(url: str) -> Path:
    # Pro URL eine atomare Datei: Gleichzeitige Kurse überschreiben sich nicht.
    return standard_verzeichnis() / (hashlib.sha256(url.encode()).hexdigest() + ".json")


def _laden(url: str) -> dict | None:
    try:
        stand = json.loads(_pfad(url).read_text())
        alter = time.time() - stand["geprueft"]
        if (stand["version"] == VERSION and stand["url"] == url
                and 0 <= alter < TTL and isinstance(stand["raw"], list)
                and stand["raw"]
                and urlparse(stand["direkt_url"])[:2] == urlparse(url)[:2]):
            return stand
    except (OSError, ValueError, KeyError, TypeError):
        pass
    return None


def _verwerfen(url: str) -> None:
    try:
        _pfad(url).unlink(missing_ok=True)
    except OSError:
        pass


def _aus_html(page, html: str) -> list[dict]:
    # Das Server-HTML getrennt vom aktuellen DOM lesen, ohne seine Skripte auszuführen.
    return page.evaluate("html => { const doc = new DOMParser().parseFromString(html, 'text/html'); "
                         "return (" + EXTRAKTOR + ")(Array.from(doc.querySelectorAll('.il_ContainerItemTitle'))); }", html)


def _pruefe_wartungsantwort(antwort, url: str) -> None:
    """Hebt ``WartungFehler``, wenn eine Antwort die Wartungsseite zeigt."""
    try:
        status = int(getattr(antwort, "status", 0) or 0)
    except Exception:  # noqa: BLE001
        return
    if status not in (200, 503, 502, 504):
        return
    try:
        headers = getattr(antwort, "headers", {}) or {}
        ctype = str(headers.get("content-type", "") or "").lower()
    except Exception:  # noqa: BLE001
        ctype = ""
    if status == 200 and "html" not in ctype:
        return
    try:
        text = antwort.text()
    except Exception:  # noqa: BLE001
        text = None
    if not isinstance(text, str) or not text:
        # Ohne lesbaren Körper bleibt es beim bisherigen 503-Umgang
        # (wiederholen bzw. None) – Tests und leere Antworten.
        return
    try:
        end_url = str(getattr(antwort, "url", "") or url)
    except Exception:  # noqa: BLE001
        end_url = url
    host = urlparse(end_url).hostname or urlparse(url).hostname or ""
    befund = wartung.befund_aus_html(
        text, host=host, status=status,
        content_type=ctype or "text/html", url=end_url, min_punkte=2)
    if befund is not None:
        wartung.melde_wartung(befund)
        raise wartung.WartungFehler(befund)


def sammle(page, url: str, navigiere, warte, retry_after) -> list[dict] | None:
    """Frisch prüfen; bei Änderungen/Unsicherheit normal im Browser laden.

    Geänderte Listen werden bewusst erneut mit dem gerenderten DOM verglichen.
    Leere oder per JavaScript ergänzte Listen erhalten keinen Schnellweg.
    Weiterleitungen (insbesondere zum Login) werden nie als Treffer verwendet.
    """
    global TREFFER
    stand = _laden(url)
    if stand is not None:
        for versuch in range(4):
            antwort = None
            try:
                # goto.php/fold/... leitet regulär auf ilias.php weiter.
                # Beim Browserlauf die endgültige URL lernen, statt jeden
                # späteren Schnellweg an diesem normalen Redirect scheitern zu lassen.
                direkt_url = stand["direkt_url"]
                hostlimiter.wartez(direkt_url)
                antwort = page.request.get(direkt_url, timeout=45000, max_redirects=0)
                # Auch der Schnellweg kann auf die Wartungs-/Verfügbarkeitsseite
                # treffen (200 mit anderem HTML oder 503). Das gilt für die
                # ganze Quelle – nicht erst der folgende Browser-Aufruf merkt es.
                _pruefe_wartungsantwort(antwort, direkt_url)
                if antwort.status in (408, 429, 500, 502, 503, 504):
                    # Kein zusätzlicher Browser-Aufruf direkt nach Überlast.
                    if versuch == 3:
                        return None
                    pause = retry_after(antwort)
                    time.sleep(pause if pause > 0 else 2 + versuch * 2)
                    continue
                if (antwort.status == 200
                        and 'text/html' in antwort.headers.get('content-type', '').lower()
                        and _aus_html(page, antwort.text()) == stand["raw"]):
                    TREFFER += 1
                    return stand["raw"]
            except wartung.WartungFehler:
                raise
            except Exception:
                # Netzfehler oder nicht unterstütztes HTML: kein alter Inhalt.
                pass
            finally:
                if antwort is not None:
                    try:
                        antwort.dispose()
                    except Exception:
                        pass
            break
        _verwerfen(url)

    antworten = []
    if not navigiere(page, url, antworten=antworten):
        return None
    warte(page)
    raw = page.eval_on_selector_all(".il_ContainerItemTitle", EXTRAKTOR)
    try:
        antwort = antworten[-1]
        # Nur eigene, erfolgreich geladene Ordner; kein Login/Fehler und
        # kein dynamisch nachgeladener Teilbestand. Monatlich neu verifizieren.
        if (antwort.status == 200 and urlparse(antwort.url)[:2] == urlparse(url)[:2]
                and raw and _aus_html(page, antwort.text()) == raw):
            atomic_write_text(_pfad(url), json.dumps({
                "version": VERSION, "url": url, "direkt_url": antwort.url,
                "geprueft": time.time(), "raw": raw,
            }, ensure_ascii=False))
        else:
            _verwerfen(url)
    except Exception:
        # Das Caching darf einen erfolgreichen normalen Sync nie verhindern.
        _verwerfen(url)
    return raw

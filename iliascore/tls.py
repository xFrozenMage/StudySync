"""Robuste TLS-Verbindungen (SSL-Zertifikate) für Link-Fächer.

Auf macOS fehlt dem System-/Selbstgebauten-Python häufig der CA-Store des
Betriebssystems -> urllib.request schlägt mit
"SSL: CERTIFICATE_VERIFY_FAILED ... local issuer certificate" fehl.
Die Seite funktioniert im Browser, nur Python findet die Wurzelzertifikate
nicht. Lösung: die mitgelieferten Root-Zertifikate aus dem certifi-Paket
verwenden (ist im venv via requirements.txt installiert).
"""
from __future__ import annotations

import http.client
import ssl
import time
import urllib.error
import urllib.request


def default_ssl_context() -> ssl.SSLContext:
    """SSL-Kontext mit gültigem CA-Bundle.

    Bevorzugt die Root-Zertifikate aus certifi (falls im venv installiert).
    Fallback: System-Standard-Kontext (z.B. auf Systemen, wo sowieso alles
    klappt). Wirft erst, wenn gar kein Kontext erzeugbar ist.
    """
    try:
        import certifi
    except ImportError:
        return ssl.create_default_context()
    try:
        return ssl.create_default_context(cafile=certifi.where())
    except Exception:
        return ssl.create_default_context()


def urlopen(req, timeout: float):
    """urllib.request.urlopen mit robustem SSL-Kontext (nur für HTTPS nötig)."""
    import urllib.request

    url = req.full_url if hasattr(req, "full_url") else req
    if url.startswith("https://"):
        return urllib.request.urlopen(req, timeout=timeout, context=default_ssl_context())
    return urllib.request.urlopen(req, timeout=timeout)


# HTTP-Status, die als transient gelten und deshalb wiederholt werden.
_WARTBARE_HTTP_STATUS = {408, 429, 500, 502, 503, 504}


def fetch(req, timeout: float, versuche: int = 3, backoff_sekunden: float = 2.0):
    """Öffnet req, liest die Antwort vollständig und liefert (status, body, headers).

    Wiederholt transiente Fehler (HTTP 408/429/500/502/503/504 sowie Netzwerk-/
    Timeout-Abbrüche – auch noch während des Lesens des Bodys) bis zu
    `versuche`-mal mit exponentiellem Backoff (2s, 4s, …). Dauerhafte Fehler
    (404, SSL, Auth, …) werden sofort weitergereicht. Adressiert damit die
    „instabil bei 503“-Fälle der Link-Fächer (weblink/htmlpage).
    """
    for versuch in range(1, versuche + 1):
        try:
            with urlopen(req, timeout=timeout) as resp:
                return resp.status, resp.read(), dict(resp.headers)
        except urllib.error.HTTPError as e:
            if e.code in _WARTBARE_HTTP_STATUS and versuch < versuche:
                time.sleep(backoff_sekunden ** (versuch - 1))
                continue
            raise
        except (urllib.error.URLError, TimeoutError, ConnectionError, http.client.HTTPException) as e:
            if versuch < versuche:
                time.sleep(backoff_sekunden ** (versuch - 1))
                continue
            raise
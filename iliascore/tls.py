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

from . import downloadlimit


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


#: Der einmal erzeugte Standard-Kontext. Zertifikatsdateien werden sonst pro
#: Anfrage neu von der Festplatte geparst (Bug 48) – gerade die aus certifi
#: sind das mehrfache Lesen nicht wert, und ein SSL-Kontext ist immutable,
#: nachdem er gebaut wurde, also sicher teilbar zwischen Threads.
_DEFAULT_SSL_CTX: ssl.SSLContext | None = None


def get_shared_ssl_context() -> ssl.SSLContext:
    """Der geteilte Standard-Kontext – beim ersten Aufruf einmalig erzeugt."""
    global _DEFAULT_SSL_CTX
    if _DEFAULT_SSL_CTX is None:
        _DEFAULT_SSL_CTX = default_ssl_context()
    return _DEFAULT_SSL_CTX


def urlopen(req, timeout: float, opener=None):
    """urllib.request.urlopen mit robustem, gecachtem SSL-Kontext (nur für HTTPS nötig).

    ``opener`` optional: Aufrufer mit eigenem Opener (z. B. Nextcloud mit
    Redirect-Handler für sensitive Header, Bug 64) reichen ihn hier durch.
    """
    import urllib.request

    if opener is not None:
        return opener.open(req, timeout=timeout)
    url = req.full_url if hasattr(req, "full_url") else req
    if url.startswith("https://"):
        return urllib.request.urlopen(req, timeout=timeout, context=get_shared_ssl_context())
    return urllib.request.urlopen(req, timeout=timeout)


# HTTP-Status, die als transient gelten und deshalb wiederholt werden.
_WARTBARE_HTTP_STATUS = {408, 429, 500, 502, 503, 504}

# Obergrenze fuer die Wartezeit nach einem Retry-After-Hinweis des Servers.
_MAX_RETRY_AFTER_S = 120.0


def _wartezeit(basis: float, versuch: int, e: Exception | None = None) -> float:
    """Wartezeit fuer den naechsten Versuch.

    Respektiert ein ``Retry-After``-Header des Servers (Sekunden oder
    HTTP-Datum), weil der Server damit ueblicherweise genau angibt, ab wann
    wieder lastig werden darf. Faellt auf exponentiellen Backoff zurueck,
    wenn kein Hinweis vorhanden ist. Begrenzt auf _MAX_RETRY_AFTER_S, damit
    ein kaputter Header den Sync nicht endlos blockiert.
    """
    if e is not None:
        headers = getattr(e, "headers", None)
        roh = headers.get("Retry-After") if headers else None
        if roh:
            roh = roh.strip()
            try:
                return min(float(roh), _MAX_RETRY_AFTER_S)
            except ValueError:
                # Retry-After als HTTP-Datum
                try:
                    from email.utils import parsedate_to_datetime
                    datum = parsedate_to_datetime(roh)
                    if datum is None:
                        raise ValueError
                    import datetime as _dt
                    jetzt = _dt.datetime.now(_dt.timezone.utc)
                    if datum.tzinfo is None:
                        datum = datum.replace(tzinfo=_dt.timezone.utc)
                    return max(0.0, min((datum - jetzt).total_seconds(), _MAX_RETRY_AFTER_S))
                except Exception:
                    pass
    # Kap auch für den eigenen Backoff: `basis ** (versuch - 1)` wächst bei
    # höheren `versuche`-Werten ins Absurde (2.0 ** 9 = 512s). Begrenzt wie
    # Retry-After, damit ein künftiger Aufrufer mit mehr Versuchen den Sync
    # nicht stundenlang anhält.
    return min(basis ** (versuch - 1), _MAX_RETRY_AFTER_S)


def fetch(req, timeout: float, versuche: int = 3, backoff_sekunden: float = 2.0,
          max_bytes: int | None = None, opener=None, antwort_url=None):
    """Öffnet req, liest die Antwort vollständig und liefert (status, body, headers).

    Wiederholt transiente Fehler (HTTP 408/429/500/502/503/504 sowie Netzwerk-/
    Timeout-Abbrüche – auch noch während des Lesens des Bodys) bis zu
    `versuche`-mal mit exponentiellem Backoff (2s, 4s, …). Bei 429/503 wird ein
    vom Server gesendeter `Retry-After`-Hinweis beachtet. Dauerhafte Fehler
    (404, SSL, Auth, …) werden sofort weitergereicht. Adressiert damit die
    „instabil bei 503“-Fälle der Link-Fächer (weblink/htmlpage).

    `max_bytes` begrenzt die Antwort: ist die Größe bekannt, wird nicht
    angefangen, sonst beim Lesen abgebrochen. Eine zu große Datei ist kein
    Netzwerkfehler, sondern ein `ZuGrossError` aus :mod:`iliascore.downloadlimit`
    – ohne Wiederholung, denn ein zweiter Versuch würde nur wieder abbruch.

    ``304 Not Modified`` ist kein Fehler: urllib.wirft für jede Statuscode
    außer 2xx/3xx einen ``HTTPError``, für 304 also auch. Ohne diese Stelle
    würde eine konditionale Anfrage (``If-None-Match``) als Ausnahme
    durchgereicht und der Aufrufer müsste sie wie einen Fehler behandeln.
    Hier ist 304 ein erfolgreicher "nichts geändert"-Befund mit leerem Body.
    """
    for versuch in range(1, versuche + 1):
        try:
            # opener nur übergeben, wenn wirklich gesetzt – Tests ersetzen
            # tls.urlopen durch Fakes mit der alten Signatur.
            zusatz = {} if opener is None else {"opener": opener}
            with urlopen(req, timeout=timeout, **zusatz) as resp:
                if antwort_url is not None:
                    antwort_url.append(resp.geturl())
                if max_bytes is None:
                    return resp.status, resp.read(), dict(resp.headers)
                return (resp.status,
                        downloadlimit.lies_mit_grenze(resp, max_bytes),
                        dict(resp.headers))
        except urllib.error.HTTPError as e:
            if e.code == 304:
                return 304, b"", dict(e.headers or {})
            if e.code in _WARTBARE_HTTP_STATUS and versuch < versuche:
                time.sleep(_wartezeit(backoff_sekunden, versuch, e))
                continue
            raise
        except (urllib.error.URLError, TimeoutError, ConnectionError, http.client.HTTPException):
            if versuch < versuche:
                time.sleep(_wartezeit(backoff_sekunden, versuch))
                continue
            raise

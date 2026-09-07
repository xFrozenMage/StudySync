"""Robuste TLS-Verbindungen (SSL-Zertifikate) für Link-Fächer.

Auf macOS fehlt dem System-/Selbstgebauten-Python häufig der CA-Store des
Betriebssystems -> urllib.request schlägt mit
"SSL: CERTIFICATE_VERIFY_FAILED ... local issuer certificate" fehl.
Die Seite funktioniert im Browser, nur Python findet die Wurzelzertifikate
nicht. Lösung: die mitgelieferten Root-Zertifikate aus dem certifi-Paket
verwenden (ist im venv via requirements.txt installiert).
"""
from __future__ import annotations

import ssl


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
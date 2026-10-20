"""Server-Schonung an den Stellen, die vorher ungebremst gefragt haben.

Die Tests prüfen nicht die Wartezeit selbst (dafür ist `test_hostlimiter.py`
zuständig), sondern dass jeder Pfad den Limiter überhaupt benutzt und dass
429/503 nicht als „geladen“ durchgehen.
"""
from email.message import Message
from pathlib import Path

import run
from iliascore import gueltigkeit, hostlimiter, versions
from iliascore.ilias_abgabe import _goto
from iliascore.quellen import daphne


class _Antwort:
    def __init__(self, status: int, retry_after: str | None = None):
        self.status = status
        self._retry_after = retry_after

    def header_value(self, name: str):
        return self._retry_after if name.lower() == "retry-after" else None


class _Seite:
    def __init__(self, antworten):
        self.antworten = list(antworten)
        self.aufrufe = 0

    def goto(self, url, **kwargs):
        self.aufrufe += 1
        return self.antworten.pop(0)


def test_goto_wiederholt_429_und_beachtet_retry_after(monkeypatch):
    monkeypatch.setattr(hostlimiter, "wartez", lambda ziel: 0.0)
    geschlafen: list[float] = []
    monkeypatch.setattr(run.time, "sleep", lambda s: geschlafen.append(s))

    seite = _Seite([_Antwort(429, "0.25"), _Antwort(503), _Antwort(200)])
    assert run.goto_with_retry(seite, "https://ilias.example.org/kurs") is True
    assert seite.aufrufe == 3
    assert geschlafen[0] == 0.25
    assert len(geschlafen) == 2


def test_goto_gibt_nach_letztem_429_auf(monkeypatch):
    monkeypatch.setattr(hostlimiter, "wartez", lambda ziel: 0.0)
    monkeypatch.setattr(run.time, "sleep", lambda s: None)

    seite = _Seite([_Antwort(429, "0"), _Antwort(429, "0")])
    assert run.goto_with_retry(seite, "https://ilias.example.org/kurs",
                              retries=2) is False


def test_head_429_verhindert_den_get(tmp_path, monkeypatch):
    """Ein 429 ist eine Bitte um Pause – kein Freibrief für den GET danach."""
    monkeypatch.setattr(run.time, "sleep", lambda s: None)
    gets = 0

    class Opener:
        def open(self, req, timeout=None):
            if req.get_method() == "HEAD":
                raise run.urllib.error.HTTPError(
                    req.full_url, 429, "Too Many Requests", Message(), None)
            nonlocal gets
            gets += 1
            raise AssertionError("GET darf nach 429 nicht laufen")

    run.download_one(Opener(), "https://ilias.example.org/f",
                     "Blatt.pdf", tmp_path / "Blatt.pdf")

    assert gets == 0


def test_abgabe_navigation_nutzt_den_limiter(monkeypatch):
    gewartet: list[str] = []
    monkeypatch.setattr(hostlimiter, "wartez", lambda ziel: gewartet.append(ziel) or 0.0)

    class Seite:
        def __init__(self):
            self.urls: list[str] = []

        def goto(self, url, **kwargs):
            self.urls.append(url)

    seite = Seite()
    _goto(seite, "https://ilias.uni-freiburg.de/ilias.php?ref_id=1", 30000)
    assert seite.urls == ["https://ilias.uni-freiburg.de/ilias.php?ref_id=1"]
    assert gewartet == ["https://ilias.uni-freiburg.de/ilias.php?ref_id=1"]


def test_daphne_nutzt_304_und_schreibt_nichts(tmp_path, monkeypatch):
    ziel = tmp_path / "blatt.pdf"
    ziel.write_bytes(b"%PDF-1.4 alt")
    versions.registriere_bestand(ziel)
    url = "https://daphne.tf.uni-freiburg.de/ws2526/Algo/blatt.pdf"
    gueltigkeit.merke(versions.hash_schluessel(ziel), url, etag='"v1"')

    gesehen = {}

    def fake_fetch(req, **kwargs):
        gesehen["if_none_match"] = req.get_header("If-none-match")
        return 304, b"", {"ETag": '"v1"'}

    monkeypatch.setattr(gueltigkeit, "MIN_PRUEFABSTAND_S", 0.0)
    monkeypatch.setattr(daphne.tls, "fetch", fake_fetch)
    session = daphne.DaphneSession(session_file=tmp_path / "sess.json")

    status, geschrieben = session.download_file(url, url, ziel)

    assert status == "unveraendert"
    assert geschrieben == ziel
    assert ziel.read_bytes() == b"%PDF-1.4 alt"
    assert gesehen["if_none_match"] == '"v1"'

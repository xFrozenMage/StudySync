"""Die Download-Grenze: große Dateien kommen nicht ins Ziel.

Ein ILIAS-Kurs lädt als ZIP, und ein ZIP über der Grenze kostet Minuten und
Platz für eine Datei, die danach niemand öffnet. Der Abbruch hat zwei Formen,
und beide werden hier geprüft: Die *angekündigte* Größe aus `Content-Length`
muss gar keinen Download auslösen, und beim *Lesen* muss der Abbruch greifen,
wenn der Server die Größe erst am Ende nennt.
"""

import io

import pytest

from iliascore import downloadlimit


class _Resp:
    """Minimaler Response-Ersatz: Header + abschneidbares Lesen."""

    def __init__(self, daten: bytes, content_length: str | None = None):
        self._daten = daten
        self._rest = io.BytesIO(daten)
        self.headers = {}
        if content_length is not None:
            self.headers["Content-Length"] = content_length

    def read(self, n: int = -1) -> bytes:
        return self._rest.read(n)


def test_grenze_von_der_umgebung_lesen(monkeypatch):
    assert downloadlimit.grenze() == downloadlimit.MAX_DOWNLOAD_BYTES
    monkeypatch.setenv("STUDYSYNC_MAX_DOWNLOAD_MB", "2")
    assert downloadlimit.grenze() == 2 * 1024 * 1024
    # Unsinn wird ignoriert, statt den Sync zu brechen.
    monkeypatch.setenv("STUDYSYNC_MAX_DOWNLOAD_MB", "viel")
    assert downloadlimit.grenze() == downloadlimit.MAX_DOWNLOAD_BYTES
    monkeypatch.setenv("STUDYSYNC_MAX_DOWNLOAD_MB", "0")
    assert downloadlimit.grenze() == downloadlimit.MAX_DOWNLOAD_BYTES


def test_bekannte_groesse_wird_gar_nicht_gelesen():
    """Der Kopf sagt 191 MB – es darf kein einziges Byte gelesen werden."""
    resp = _Resp(b"x" * 10, content_length=str(191 * 1024 * 1024))
    with pytest.raises(downloadlimit.ZuGrossError) as err:
        downloadlimit.lies_mit_grenze(resp, 15 * 1024 * 1024)
    assert err.value.groesse == 191 * 1024 * 1024
    assert resp._rest.tell() == 0, "es wurde gelesen, obwohl es nicht musste"


def test_unbekannte_groesse_bricht_beim_lesen_ab():
    """Ohne Content-Length (Chunked Transfer) muss der Abbruch beim Lesen
    kommen – und zwar, bevor die ganze Datei im Speicher liegt."""
    resp = _Resp(b"y" * (3 * 1024 * 1024), content_length=None)
    with pytest.raises(downloadlimit.ZuGrossError):
        downloadlimit.lies_mit_grenze(resp, 1024 * 1024)
    gelesen = resp._rest.tell()
    assert gelesen <= 2 * 1024 * 1024, f"{gelesen} Bytes gelesen"


def test_kleine_datei_kommt_vollstaendig_an():
    inhalt = b"PDF" + b"z" * 5000
    resp = _Resp(inhalt, content_length=str(len(inhalt)))
    assert downloadlimit.lies_mit_grenze(resp, 15 * 1024 * 1024) == inhalt


def test_genau_auf_der_grenze_darf_man_noch_laden():
    inhalt = b"a" * 1000
    resp = _Resp(inhalt, content_length=str(len(inhalt)))
    assert downloadlimit.lies_mit_grenze(resp, 1000) == inhalt


def test_unbekannte_groesse_gilt_nicht_als_zu_gross():
    assert downloadlimit.ist_zu_gross(0) is False
    assert downloadlimit.ist_zu_gross(None) is False
    assert downloadlimit.ist_zu_gross(999) is False


def test_zip_ueber_der_grenze_wird_uebersprungen(monkeypatch, capsys, tmp_path):
    """Der ganze Weg: `download_one` meldet „überspringen", ruft kein `get_pdf`
    und legt nichts an."""
    import run

    monkeypatch.setenv("STUDYSYNC_MAX_DOWNLOAD_MB", "15")
    monkeypatch.setattr(run, "head_pdf", lambda o, href: ("application/zip;209715200;", 200, "application/zip"))
    monkeypatch.setattr(run, "get_pdf", lambda o, href: pytest.fail("darf nicht laden"))
    monkeypatch.setattr(run, "_is_valid_file", lambda p: False)

    ziel = tmp_path / "semester.zip"
    assert run.download_one(None, "http://x/semester.zip", "semester.zip", ziel) is True
    ausgabe = capsys.readouterr().out
    assert "überspringen" in ausgabe
    assert "200 MB" in ausgabe
    assert list(tmp_path.iterdir()) == []


def test_zip_unter_der_grenze_wird_geladen(monkeypatch, tmp_path):
    """Die Grenze darf keinen Normalfall zerlegen: 2 MB müssen ankommen."""
    import run

    monkeypatch.setenv("STUDYSYNC_MAX_DOWNLOAD_MB", "15")
    monkeypatch.setattr(run, "head_pdf", lambda o, href: ("application/zip;2097152;", 200, "application/zip"))
    koerper = b"PK\x03\x04" + b"x" * (2 * 1024 * 1024)
    monkeypatch.setattr(run, "get_pdf", lambda o, href: koerper)
    monkeypatch.setattr(run, "_is_valid_file", lambda p: False)

    ziel = tmp_path / "semester.zip"
    assert run.download_one(None, "http://x/semester.zip", "semester.zip", ziel) is True
    assert ziel.read_bytes() == koerper


def test_zu_gross_waehrend_des_lesens_hinterlaesst_keine_datei(monkeypatch, tmp_path):
    """Bricht der Abbruch erst beim Lesen, darf trotzdem kein `.part` und keine
    Zieldatei zurückbleiben."""
    import run

    monkeypatch.setenv("STUDYSYNC_MAX_DOWNLOAD_MB", "1")
    monkeypatch.setattr(run, "head_pdf", lambda o, href: ("application/zip;", 200, "application/zip"))

    def _gross(opener, href):
        raise downloadlimit.ZuGrossError(4 * 1024 * 1024)

    monkeypatch.setattr(run, "get_pdf", _gross)
    monkeypatch.setattr(run, "_is_valid_file", lambda p: False)

    ziel = tmp_path / "gross.zip"
    assert run.download_one(None, "http://x/gross.zip", "gross.zip", ziel) is True
    assert not ziel.exists()
    assert list(tmp_path.iterdir()) == [], "es liegt noch etwas im Zielordner"
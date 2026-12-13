"""Wiederhergestellte Dateien bleiben erhalten und erzeugen keine Duplikate."""
from unittest import mock

import pytest

from iliascore import gueltigkeit, versions
from iliascore.quellen import daphne, nextcloud, website


@pytest.fixture(params=['website', 'daphne', 'nextcloud'])
def download(request, monkeypatch, tmp_path):
    body = b'%PDF-server'
    transfers = []
    conditional = []

    def response(headers):
        conditional.append(headers)
        if headers.get('If-None-Match') == '"v1"':
            return 304, b'', {'ETag': '"v1"'}
        transfers.append(body)
        return 200, body, {'ETag': '"v1"'}

    def fetch(req, **kwargs):
        return response({k.title(): v for k, v in req.header_items()})

    monkeypatch.setattr(website.tls, 'fetch', fetch)
    if request.param == 'website':
        call = lambda dest: website._download('https://example.org/a.pdf', '', dest)
    elif request.param == 'daphne':
        session = daphne.DaphneSession(tmp_path / 'session.json')
        call = lambda dest: session.download_file('https://example.org/a.pdf', '', dest)
    else:
        session = nextcloud.WebSession('example.org', 'share', '', '')
        monkeypatch.setattr(session, '_throttle', lambda *args: None)
        monkeypatch.setattr(nextcloud, '_http', lambda *args, **kwargs: response(kwargs.get('headers', {})))
        call = lambda dest: session.download('a.pdf', dest)
    return call, transfers, conditional, body


def test_wiederhergestellt_ohne_besitzstand_zwei_syncs(download, tmp_path):
    call, transfers, _, body = download
    dest = tmp_path / 'a.pdf'
    dest.write_bytes(body)
    versions.registriere_bestand(dest)
    dest.unlink()
    versions.holen().aufraeumen()
    dest.write_bytes(body)  # Rückkopieren aus dem Papierkorb
    before = dest.stat().st_mtime_ns
    assert call(dest) == ('unveraendert', dest)
    assert call(dest) == ('unveraendert', dest)
    assert len(transfers) == 1
    assert dest.stat().st_mtime_ns == before
    assert not versions.ist_sync_eigentum(dest)
    assert not dest.with_name('a (1).pdf').exists()


def test_eigene_aenderung_nach_bestaetigung_bleibt_erhalten(download, tmp_path):
    call, transfers, _, body = download
    dest = tmp_path / 'a.pdf'
    dest.write_bytes(body)
    call(dest)
    dest.write_bytes(b'%PDF-eigene Notizen')
    status, parallel = call(dest)
    assert status == 'parallel'
    assert dest.read_bytes() == b'%PDF-eigene Notizen'
    assert not versions.ist_sync_eigentum(dest)
    assert parallel.read_bytes() == body
    assert versions.ist_sync_eigentum(parallel)
    assert call(dest) == ('unveraendert', parallel)
    assert len(transfers) == 2
    assert not dest.with_name('a (2).pdf').exists()


def test_bestaetigte_nutzerdatei_nach_intervall_mit_304(download, tmp_path, monkeypatch):
    call, transfers, requests, body = download
    dest = tmp_path / 'a.pdf'
    dest.write_bytes(body)
    call(dest)
    monkeypatch.setattr(gueltigkeit, 'MIN_PRUEFABSTAND_S', 0)
    assert call(dest) == ('unveraendert', dest)
    assert len(transfers) == 1
    assert requests[-1].get('If-None-Match') == '"v1"'
    assert not versions.ist_sync_eigentum(dest)


def test_website_sync_callback_uebernimmt_keine_identische_nutzerdatei(tmp_path, monkeypatch):
    import run
    from iliascore.organize import Sorter

    body = b'%PDF-wiederhergestellt'
    fach = {'id': 1, 'name': 'Logik', 'quelle': 'html', 'link': 'https://example.org'}
    dest = Sorter(fach, tmp_path).final_dest('', 'Skript.pdf')
    dest.parent.mkdir(parents=True)
    dest.write_bytes(body)
    monkeypatch.setattr(website, 'collect_pdfs', lambda *args, **kwargs: [('', 'Skript.pdf', 'https://example.org/a.pdf')])
    fetch = mock.Mock(return_value=(200, body, {'ETag': '"v1"'}))
    monkeypatch.setattr(website.tls, 'fetch', fetch)
    for _ in range(2):
        website.sync_fach(fach, tmp_path, on_file=run._registriere_quellendatei)
        assert not versions.ist_sync_eigentum(dest)
    assert fetch.call_count == 1
    assert not dest.with_name('Skript (1).pdf').exists()


def test_nextcloud_ausgefuehrter_download_verwendet_vollstaendigen_namen(tmp_path):
    from urllib.parse import parse_qs, urlsplit

    session = nextcloud.WebSession("https://example.org/cloud", "share", "", "")
    ziel = tmp_path / "Tipps?.pdf"
    with mock.patch.object(session, "_throttle"), mock.patch.object(
        nextcloud, "_http", return_value=(200, b"%PDF-Inhalt", {})
    ) as http:
        status, pfad = session.download("Tipps?.pdf", ziel)

    assert status == "neu" and pfad == ziel
    host, pfad = http.call_args.args
    assert host == "https://example.org/cloud"
    assert parse_qs(urlsplit(pfad).query)["files"] == ["Tipps?.pdf"]

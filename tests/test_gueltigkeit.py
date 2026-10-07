"""Konditionale Prüfungen (`.http_meta.json`): Validatoren, Intervall, 304."""
import time

import pytest

from iliascore import gueltigkeit, versions


@pytest.fixture(autouse=True)
def frischer_cache(tmp_path, monkeypatch):
    """Jeder Test beginnt mit leerem Cache und eigenem Zielordner."""
    monkeypatch.setattr(gueltigkeit, "standard_pfad", lambda: tmp_path / "meta.json")
    monkeypatch.setattr(gueltigkeit, "_CACHE", None)
    monkeypatch.setattr(gueltigkeit, "_CACHE_LOCK", __import__("threading").Lock())
    yield


def _ziel(tmp_path, name="Blatt03.pdf", inhalt=b"%PDF-1.4 x"):
    ziel = tmp_path / name
    ziel.write_bytes(inhalt)
    # Nur Dateien, die der Sync selbst geschrieben hat, gelten als geprüft.
    versions.registriere_bestand(ziel)
    return ziel


def test_ohne_eintrag_wird_nichts_uebersprungen(tmp_path):
    ziel = _ziel(tmp_path)
    assert gueltigkeit.schnell_unveraendert("k", ziel, "http://x/a.pdf") is False
    assert gueltigkeit.gleicht("k", ziel, etag='"a"') is False


def test_kuerzlich_geprueft_ohne_validator(tmp_path):
    """Der Netzwerk-freie Ausweg für Server, die nie einen ETag schicken."""
    ziel = _ziel(tmp_path)
    gueltigkeit.merke("k", "http://x/a.pdf")
    assert gueltigkeit.schnell_unveraendert("k", ziel, "http://x/a.pdf") is True


def test_intervall_laeuft_ab(tmp_path, monkeypatch):
    ziel = _ziel(tmp_path)
    gueltigkeit.merke("k", "http://x/a.pdf")
    monkeypatch.setattr(gueltigkeit, "MIN_PRUEFABSTAND_S", 0.0)
    assert gueltigkeit.schnell_unveraendert("k", ziel, "http://x/a.pdf") is False


def test_fremde_url_gilt_nicht(tmp_path):
    """Ein umgeschalteter Quellen-Link darf den alten Stand weiter nutzen."""
    ziel = _ziel(tmp_path)
    gueltigkeit.merke("k", "http://x/alt.pdf")
    assert gueltigkeit.schnell_unveraendert("k", ziel, "http://x/neu.pdf") is False


def test_etag_ent_scheidet(tmp_path):
    ziel = _ziel(tmp_path)
    gueltigkeit.merke("k", "http://x/a.pdf", etag='"v1"')
    assert gueltigkeit.gleicht("k", ziel, url="http://x/a.pdf", etag='"v1"') is True
    assert gueltigkeit.gleicht("k", ziel, url="http://x/a.pdf", etag='"v2"') is False


def test_gleiche_groesse_beweist_nichts(tmp_path):
    """Content-Length allein ist kein Beleg – gleiche Länge, anderer Inhalt."""
    ziel = _ziel(tmp_path, inhalt=b"aaaa")
    gueltigkeit.merke("k", "http://x/a.pdf", size=4)
    assert gueltigkeit.gleicht("k", ziel, url="http://x/a.pdf", size=4) is False


def test_last_modified_als_fallback(tmp_path):
    ziel = _ziel(tmp_path)
    gueltigkeit.merke("k", "http://x/a.pdf", last_modified="Mon, 01 Jan 2026 00:00:00 GMT")
    frisch = "Mon, 01 Jan 2026 00:00:00 GMT"
    assert gueltigkeit.gleicht("k", ziel, url="http://x/a.pdf", last_modified=frisch) is True
    assert gueltigkeit.gleicht("k", ziel, url="http://x/a.pdf",
                               last_modified="Tue, 02 Jan 2026 00:00:00 GMT") is False


def test_leerer_neuer_wert_loescht_nicht_den_alten(tmp_path):
    """Ein HEAD ohne ETag darf den ETag von gestern nicht wegwerfen."""
    ziel = _ziel(tmp_path)
    gueltigkeit.merke("k", "http://x/a.pdf", etag='"v1"', last_modified="LM")
    gueltigkeit.merke("k", "http://x/a.pdf", etag="", last_modified="")
    eintrag = gueltigkeit.holen().hole("k")
    assert eintrag["etag"] == '"v1"'
    assert eintrag["last_modified"] == "LM"
    assert eintrag["geprueft"] > 0


def test_konditionsheaders_bevorzugen_etag(tmp_path):
    gueltigkeit.merke("k", "http://x/a.pdf", etag='"v1"', last_modified="LM")
    assert gueltigkeit.konditions_headers("k", "http://x/a.pdf") == {"If-None-Match": '"v1"'}

    # Ohne ETag, nur mit Datum: der Fallback muss greifen.
    gueltigkeit.merke("k2", "http://x/b.pdf", last_modified="LM")
    assert gueltigkeit.konditions_headers("k2", "http://x/b.pdf") == {"If-Modified-Since": "LM"}


def test_konditionsheaders_fremde_url_sind_leer():
    gueltigkeit.merke("k", "http://x/alt.pdf", etag='"v1"')
    assert gueltigkeit.konditions_headers("k", "http://x/neu.pdf") == {}


def test_cache_ueberlebt_neuladen(tmp_path):
    """Ein abgestuerzter Prozess verliert nur den Prozess-Cache, nicht die Datei."""
    ziel = _ziel(tmp_path)
    gueltigkeit.merke("k", "http://x/a.pdf", etag='"v1"')
    gueltigkeit.reset()
    assert gueltigkeit.holen().hole("k")["etag"] == '"v1"'
    assert gueltigkeit.gleicht("k", ziel, url="http://x/a.pdf", etag='"v1"') is True


def test_pruefzeit_ohne_eintrag_ist_null():
    assert gueltigkeit.pruefzeit("gibt-es-nicht") == 0.0


def test_pruefabstand_aus_umgebung(monkeypatch):
    """Der Prüf-Intervall-Regler kommt als Env-Variable an."""
    monkeypatch.setenv("STUDYSYNC_PRUEFABSTAND_S", "21600")
    assert gueltigkeit._pruefabstand_aus_umgebung() == 21600.0
    monkeypatch.setenv("STUDYSYNC_PRUEFABSTAND_S", "keine-zahl")
    assert gueltigkeit._pruefabstand_aus_umgebung() == 3 * 3600.0
    monkeypatch.setenv("STUDYSYNC_PRUEFABSTAND_S", "-5")
    assert gueltigkeit._pruefabstand_aus_umgebung() == 0.0
    monkeypatch.delenv("STUDYSYNC_PRUEFABSTAND_S")
    assert gueltigkeit._pruefabstand_aus_umgebung() == 3 * 3600.0

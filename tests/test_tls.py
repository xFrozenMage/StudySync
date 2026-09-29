"""Tests fuer das serverfreundliche Retry-Verhalten in iliascore.tls."""
from __future__ import annotations

import io
import urllib.error
from unittest.mock import patch

import pytest

from iliascore import tls


class _Resp:
    def __init__(self, body=b"ok", status=200):
        self._body = body
        self.status = status
        self.headers = {}

    def read(self):
        return self._body

    def __enter__(self):
        return self

    def __exit__(self, *a):
        return False


def test_retry_after_sekunden_wird_respektiert():
    e = urllib.error.HTTPError("u", 429, "Too Many", {"Retry-After": "30"}, None)
    assert tls._wartezeit(2.0, 1, e) == 30.0


def test_retry_after_ist_gedeckelt():
    e = urllib.error.HTTPError("u", 503, "Busy", {"Retry-After": "9999"}, None)
    assert tls._wartezeit(2.0, 1, e) == tls._MAX_RETRY_AFTER_S


def test_ohne_retry_after_exponentieller_backoff():
    e = urllib.error.HTTPError("u", 500, "err", {}, None)
    assert tls._wartezeit(2.0, 1, e) == 1.0
    assert tls._wartezeit(2.0, 2, e) == 2.0
    assert tls._wartezeit(2.0, 3, e) == 4.0


def test_kaputter_retry_after_faellt_zurueck():
    e = urllib.error.HTTPError("u", 503, "Busy", {"Retry-After": "bald"}, None)
    assert tls._wartezeit(2.0, 2, e) == 2.0


def test_429_wird_mit_retry_after_wiederholt():
    fehler = urllib.error.HTTPError("u", 429, "Too Many", {"Retry-After": "5"}, None)
    aufrufe = []

    def fake_urlopen(req, timeout):
        aufrufe.append(timeout)
        if len(aufrufe) == 1:
            raise fehler
        return _Resp(b"ok")

    with patch.object(tls, "urlopen", fake_urlopen), \
            patch("iliascore.tls.time.sleep") as schlaf:
        status, body, _ = tls.fetch("req", timeout=5.0, versuche=3)

    assert status == 200
    assert body == b"ok"
    assert len(aufrufe) == 2
    schlaf.assert_called_once_with(5.0)


def test_404_wird_nicht_wiederholt():
    fehler = urllib.error.HTTPError("u", 404, "Not Found", {}, None)

    def fake_urlopen(req, timeout):
        raise fehler

    with patch.object(tls, "urlopen", fake_urlopen), \
            patch("iliascore.tls.time.sleep") as schlaf:
        with pytest.raises(urllib.error.HTTPError):
            tls.fetch("req", timeout=5.0, versuche=3)

    schlaf.assert_not_called()

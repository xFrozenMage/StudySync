import json
from pathlib import Path
from unittest.mock import MagicMock, patch

import pytest
from iliascore.quellen import daphne


def test_is_supported():
    assert daphne.is_supported("https://daphne.tf.uni-freiburg.de/ws2526/AlgoTheo/")
    assert daphne.is_supported("http://daphne.tf.uni-freiburg.de/ss2026/")
    assert daphne.is_supported("https://daphne.tf.uni-freiburg.de")
    assert not daphne.is_supported("https://ilias.uni-freiburg.de/ilias.php")
    assert not daphne.is_supported("https://google.com")
    assert not daphne.is_supported("")
    assert not daphne.is_supported(None)


def test_normalize_course_url():
    assert daphne.normalize_course_url("https://daphne.tf.uni-freiburg.de/ws2526/AlgoTheo") == "https://daphne.tf.uni-freiburg.de/ws2526/AlgoTheo/"
    assert daphne.normalize_course_url("/ss2026/AlgoDat") == "https://daphne.tf.uni-freiburg.de/ss2026/AlgoDat/"
    assert daphne.normalize_course_url("ws2526/DatabasesInfoSys/") == "https://daphne.tf.uni-freiburg.de/ws2526/DatabasesInfoSys/"


def test_extract_course_slugs():
    period, course = daphne.extract_course_slugs("https://daphne.tf.uni-freiburg.de/ws2526/AlgoTheo/")
    assert period == "ws2526"
    assert course == "AlgoTheo"

    period, course = daphne.extract_course_slugs("https://daphne.tf.uni-freiburg.de/ss2025/ProgrammierenCplusplus")
    assert period == "ss2025"
    assert course == "ProgrammierenCplusplus"


def test_folder_classification():
    assert daphne._folder_fuer_daphne_datei("https://daphne.tf.uni-freiburg.de/media/sheet_01.pdf") == "Uebungen"
    assert daphne._folder_fuer_daphne_datei("https://daphne.tf.uni-freiburg.de/media/uebung_02.pdf") == "Uebungen"
    assert daphne._folder_fuer_daphne_datei("starter_code.zip", "Starter Code Blatt 1") == "Uebungen"
    assert daphne._folder_fuer_daphne_datei("main.cpp") == "Uebungen"
    assert daphne._folder_fuer_daphne_datei("vorlesung_folien_01.pdf") == "Folien"
    assert daphne._folder_fuer_daphne_datei("lecture03.pdf") == "Folien"


def test_session_save_and_load(tmp_path):
    sess_file = tmp_path / "session_daphne.json"
    session = daphne.DaphneSession(session_file=sess_file)

    # Add mock cookie
    import http.cookiejar
    cookie = http.cookiejar.Cookie(
        version=0, name="sessionid", value="secret12345",
        port=None, port_specified=False,
        domain=daphne.DAPHNE_HOST, domain_specified=True, domain_initial_dot=False,
        path="/", path_specified=True,
        secure=True, expires=None, discard=False, comment=None, comment_url=None, rest={}, rfc2109=False
    )
    session.cookie_jar.set_cookie(cookie)
    session.save()

    assert sess_file.exists()
    data = json.loads(sess_file.read_text())
    assert data["cookies"]["sessionid"] == "secret12345"

    # Reload in new session object
    new_session = daphne.DaphneSession(session_file=sess_file)
    assert new_session.get_cookie("sessionid") == "secret12345"


def test_login_success(tmp_path):
    sess_file = tmp_path / "session_daphne.json"
    session = daphne.DaphneSession(session_file=sess_file)

    # Mock GET /login/?next=/
    mock_get_resp = MagicMock()
    mock_get_resp.__enter__.return_value = mock_get_resp
    # Chunked-Read-Semantik, wie downloadlimit.lies_listung sie nutzt (Bug 69).
    mock_get_resp.read.side_effect = [b'<html><input type="hidden" name="csrfmiddlewaretoken" value="token123"></html>', b'']

    # Mock POST /login/
    mock_post_resp = MagicMock()
    mock_post_resp.__enter__.return_value = mock_post_resp
    mock_post_resp.read.side_effect = [b'<html><a href="/logout/">Logout</a></html>', b'']

    # We also simulate cookiejar getting sessionid on POST
    def mock_open(req, timeout=None):
        if req.get_method() == "GET":
            return mock_get_resp
        import http.cookiejar
        c = http.cookiejar.Cookie(
            version=0, name="sessionid", value="sess_ok",
            port=None, port_specified=False,
            domain=daphne.DAPHNE_HOST, domain_specified=True, domain_initial_dot=False,
            path="/", path_specified=True,
            secure=True, expires=None, discard=False, comment=None, comment_url=None, rest={}, rfc2109=False
        )
        session.cookie_jar.set_cookie(c)
        return mock_post_resp

    with patch.object(session._opener, "open", side_effect=mock_open):
        ok = session.login("testuser", "testpassword")
        assert ok is True
        assert session.get_cookie("sessionid") == "sess_ok"
        assert sess_file.exists()


def test_login_failure(tmp_path):
    sess_file = tmp_path / "session_daphne.json"
    session = daphne.DaphneSession(session_file=sess_file)

    mock_get_resp = MagicMock()
    mock_get_resp.__enter__.return_value = mock_get_resp
    # Chunked-Read-Semantik, wie downloadlimit.lies_listung sie nutzt (Bug 69).
    mock_get_resp.read.side_effect = [b'<html><input type="hidden" name="csrfmiddlewaretoken" value="token123"></html>', b'']

    mock_post_resp = MagicMock()
    mock_post_resp.__enter__.return_value = mock_post_resp
    mock_post_resp.read.side_effect = [b'<html><div class="notification is-danger">Please enter a correct username and password.</div></html>', b'']

    with patch.object(session._opener, "open", side_effect=[mock_get_resp, mock_post_resp]):
        ok = session.login("wronguser", "wrongpassword")
        assert ok is False
        assert session.get_cookie("sessionid") is None


def test_collect_files_mock(tmp_path):
    session = daphne.DaphneSession(session_file=tmp_path / "sess.json")

    course_html = """
    <html>
      <body>
        <h1>Algorithm Theory</h1>
        <a href="/ws2526/AlgoTheo/sheet/1/download/">Blatt 1 PDF</a>
        <a href="/ws2526/AlgoTheo/sheet1_code.tar.gz">Blatt 1 Starter</a>
        <a href="/ws2526/AlgoTheo/links/website/">Website</a>
      </body>
    </html>
    """

    website_html = """
    <html>
      <body>
        <h2>Vorlesungsmaterial</h2>
        <a href="slides/vorlesung01.pdf">Vorlesung 1</a>
        <a href="slides/vorlesung02.pdf">Vorlesung 2</a>
      </body>
    </html>
    """

    def mock_fetch(url, referer=None, timeout=None):
        if "links/website" in url:
            return website_html
        return course_html

    mock_redirect_resp = MagicMock()
    mock_redirect_resp.__enter__.return_value = mock_redirect_resp
    mock_redirect_resp.headers = {"Content-Type": "text/html"}
    mock_redirect_resp.geturl.return_value = "https://ac.informatik.uni-freiburg.de/teaching/ws25_26/algo.php"
    # Lesbarer als `read.return_value`: Der Body wird in Chunk-Größe
    # abgefragt (`read(65536)`), und nach dem letzten Stück kommt ein leeres
    # Bytes – so endet die Schleife, statt dieselbe Antwort zu wiederholen.
    _rest = [website_html.encode("utf-8")]

    def _read(n=-1):
        if not _rest:
            return b""
        stueck = _rest.pop(0)
        if n is None or n < 0 or n >= len(stueck):
            return stueck
        _rest.insert(0, stueck[n:])
        return stueck[:n]

    mock_redirect_resp.read.side_effect = _read

    with patch.object(session, "fetch_html", side_effect=mock_fetch), \
         patch.object(session._opener, "open", return_value=mock_redirect_resp):
        files = daphne.collect_files("https://daphne.tf.uni-freiburg.de/ws2526/AlgoTheo/", session=session)

        filenames = [f[1] for f in files]
        assert "sheet1_code.tar.gz" in filenames
        assert "vorlesung01.pdf" in filenames
        assert "vorlesung02.pdf" in filenames


def test_sync_fach_mock(tmp_path):
    session = daphne.DaphneSession(session_file=tmp_path / "sess.json")
    fach = {
        "id": 12345,
        "name": "Algorithm Theory",
        "quelle": "daphne",
        "link": "https://daphne.tf.uni-freiburg.de/ws2526/AlgoTheo/",
        "regeln": {"folie": ["folie", "vorlesung"], "uebung": ["blatt", "sheet"], "ausschluss": []},
        "ziel": {"folie": "Folien", "uebung": "Uebungen"}
    }

    mock_files = [
        ("Uebungen", "blatt01.pdf", "https://daphne.tf.uni-freiburg.de/ws2526/AlgoTheo/blatt01.pdf"),
        ("Folien", "vorlesung01.pdf", "https://ac.informatik.uni-freiburg.de/vorlesung01.pdf"),
    ]

    with patch("iliascore.quellen.daphne.collect_files", return_value=mock_files), \
         patch.object(session, "download_file", return_value=("neu", tmp_path / "ziel")):
        on_file_calls = []
        daphne.sync_fach(fach, tmp_path, on_file=lambda name, st, p: on_file_calls.append((name, st)), session=session)

        assert len(on_file_calls) == 2
        assert on_file_calls[0] == ("blatt01.pdf", "neu")
        assert on_file_calls[1] == ("vorlesung01.pdf", "neu")

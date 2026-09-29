"""Tests für das iliascore.fachschaft_db Modul (KlaDaBa Altklausuren)."""
import http.cookiejar
import json
import os
import stat
from pathlib import Path
from unittest.mock import MagicMock, patch

import pytest

from iliascore import fachschaft_db
from iliascore.fachschaft_db import (
    MAIN_FOLDER,
    SUBFOLDER_ALTKLAUSUREN,
    SUBFOLDER_MATERIAL,
    SUBFOLDER_PROTOKOLLE,
    AuthenticationRequiredError,
    FachschaftDBSession,
    KlaDaBaFile,
    LoginFehler,
    Submission,
    categorize_submission,
    match_course,
    match_lecturer,
    normalize_semester,
)

SAMPLE_SUBMISSIONS_HTML = """
<html>
<body>
  <table>
    <thead><tr><th>Semester</th><th>Type</th><th>Course</th><th>Lecturer</th></tr></thead>
    <tbody>
      <tr onclick="window.location.href = '/submission/2756/';">
        <th scope="row">SoSe 2022</th>
        <td>Exam</td>
        <td>Algorithmentheorie</td>
        <td>Prof. Dr. F. Kuhn</td>
        <td>3</td>
      </tr>
      <tr onclick="window.location.href = '/submission/2252/';">
        <th scope="row">WiSe 2021/22</th>
        <td>Summary</td>
        <td>Algorithmentheorie</td>
        <td>Prof. Dr. F. Kuhn</td>
        <td>1</td>
      </tr>
      <tr onclick="window.location.href = '/submission/2253/';">
        <th scope="row">SoSe 2020</th>
        <td>Protocol (of oral exam)</td>
        <td>Algorithmentheorie</td>
        <td>Prof. Dr. F. Kuhn</td>
        <td>0</td>
      </tr>
    </tbody>
  </table>
</body>
</html>
"""

SAMPLE_DETAIL_HTML = """
<html>
<body>
  <div class="row">
    <div class="col-md-6"><h4>Semester:</h4></div>
    <div class="col-md-6"><p class="fw-bolder text-black">SoSe 2022</p></div>
  </div>
  <div class="row">
    <div class="col-md-6"><h4>Type:</h4></div>
    <div class="col-md-6"><p class="fw-bolder text-black">Exam without Solutions</p></div>
  </div>
  <div class="row">
    <div class="col-md-6"><h4>Course:</h4></div>
    <div class="col-md-6"><p class="fw-bolder text-black">Algorithmentheorie</p></div>
  </div>
  <div class="row">
    <div class="col-md-6"><h4>Lecturer:</h4></div>
    <div class="col-md-6"><p class="fw-bolder text-black">Prof. Dr. F. Kuhn</p></div>
  </div>
  <div>
    <a href="/download/2759">ExamFall22.pdf <span>343.5 KB</span></a>
  </div>
</body>
</html>
"""


def test_normalize_semester():
    assert normalize_semester("SoSe 2022") == "SoSe 2022"
    assert normalize_semester("WiSe 2021/22") == "WiSe 2021-22"
    assert normalize_semester("WS 2020/21") == "WS 2020-21"
    assert normalize_semester("") == "Ohne Semester"
    assert normalize_semester("   ") == "Ohne Semester"
    assert normalize_semester(None) == "Ohne Semester"


def test_categorize_submission():
    # 1. Altklausuren
    cat, sem = categorize_submission("Exam", "SoSe 2022")
    assert cat == SUBFOLDER_ALTKLAUSUREN
    assert sem == "SoSe 2022"

    cat, sem = categorize_submission("Mock-Exam (Probeklausur)", "WiSe 2021/22")
    assert cat == SUBFOLDER_ALTKLAUSUREN
    assert sem == "WiSe 2021-22"

    cat, sem = categorize_submission("Questions", "")
    assert cat == SUBFOLDER_ALTKLAUSUREN
    assert sem == "Ohne Semester"

    # 2. Protokolle
    cat, sem = categorize_submission("Protocol (of oral exam)", "SoSe 2020")
    assert cat == SUBFOLDER_PROTOKOLLE
    assert sem == "SoSe 2020"

    cat, sem = categorize_submission("Protocol (of lab work)", "WS 2019/20")
    assert cat == SUBFOLDER_PROTOKOLLE
    assert sem == "WS 2019-20"

    # 3. Zusammenfassungen & Material
    cat, sem = categorize_submission("Summary", "WiSe 2021/22")
    assert cat == SUBFOLDER_MATERIAL
    assert sem == "WiSe 2021-22"

    cat, sem = categorize_submission("Script", "SoSe 2021")
    assert cat == SUBFOLDER_MATERIAL
    assert sem == "SoSe 2021"

    cat, sem = categorize_submission("Distribution", "SoSe 2018")
    assert cat == SUBFOLDER_MATERIAL
    assert sem == "SoSe 2018"


def test_match_course():
    mock_courses = [
        {"id": 89, "name": "Algorithmentheorie"},
        {"id": 380, "name": "Algorithmen und Datenstrukturen"},
        {"id": 281, "name": "Datenbanken und Informationssysteme"},
        {"id": 96, "name": "Rechnernetze und Telematik"},
        {"id": 131, "name": "Systemsoftware"},
    ]

    # Alias Matching
    assert match_course("AlgoDat", mock_courses)["id"] == 380
    assert match_course("algo dat", mock_courses)["id"] == 380
    assert match_course("algotheo", mock_courses)["id"] == 89
    assert match_course("dbis", mock_courses)["id"] == 281
    assert match_course("syssoft", mock_courses)["id"] == 131

    # Exact case-insensitive
    assert match_course("Algorithmentheorie", mock_courses)["id"] == 89
    assert match_course("algorithmentheorie", mock_courses)["id"] == 89

    # Partial / Substring
    assert match_course("Rechnernetze", mock_courses)["id"] == 96

    # None for completely unknown
    assert match_course("Astronomie 101", mock_courses) is None


def test_match_lecturer():
    mock_lecturers = [
        {"id": 230, "name": "Prof. Dr. F. Kuhn"},
        {"id": 8, "name": "Prof. Dr. S. Albers"},
        {"id": 42, "name": "Prof. Dr. H. Bast"},
    ]

    assert match_lecturer("Kuhn", mock_lecturers)["id"] == 230
    assert match_lecturer("kuhn", mock_lecturers)["id"] == 230
    assert match_lecturer("Hannah Bast", mock_lecturers)["id"] == 42
    assert match_lecturer("Albers", mock_lecturers)["id"] == 8
    assert match_lecturer("Unknown Person", mock_lecturers) is None


def test_parse_submissions():
    mock_session = MagicMock()
    mock_session.fetch.return_value = (200, "https://db.fachschaft.tf/submission/?course=89", SAMPLE_SUBMISSIONS_HTML)

    subs = fachschaft_db.get_submissions(course_id=89, session=mock_session)
    assert len(subs) == 3

    assert subs[0].id == 2756
    assert subs[0].semester == "SoSe 2022"
    assert subs[0].type_name == "Exam"
    assert subs[0].course_name == "Algorithmentheorie"
    assert subs[0].lecturer_name == "Prof. Dr. F. Kuhn"

    assert subs[1].id == 2252
    assert subs[1].semester == "WiSe 2021/22"
    assert subs[1].type_name == "Summary"

    assert subs[2].id == 2253
    assert subs[2].type_name == "Protocol (of oral exam)"


def test_parse_submission_detail():
    mock_session = MagicMock()
    mock_session.fetch.return_value = (200, "https://db.fachschaft.tf/submission/2756/", SAMPLE_DETAIL_HTML)

    detail = fachschaft_db.get_submission_detail(submission_id=2756, session=mock_session)
    assert detail.id == 2756
    assert detail.semester == "SoSe 2022"
    assert detail.type_name == "Exam"
    assert detail.subtype == "without Solutions"
    assert detail.course_name == "Algorithmentheorie"
    assert detail.lecturer_name == "Prof. Dr. F. Kuhn"
    assert len(detail.files) == 1
    assert detail.files[0].file_id == 2759
    assert detail.files[0].filename == "ExamFall22.pdf"
    assert detail.files[0].url == "https://db.fachschaft.tf/download/2759"


def test_session_permissions(tmp_path):
    sess_file = tmp_path / "session_test.json"
    session = FachschaftDBSession(session_file=sess_file)

    # Cookie hinzufügen und speichern
    c = http.cookiejar.Cookie(
        version=0,
        name="sessionid",
        value="test_sess_123",
        port=None,
        port_specified=False,
        domain="db.fachschaft.tf",
        domain_specified=True,
        domain_initial_dot=False,
        path="/",
        path_specified=True,
        secure=True,
        expires=None,
        discard=False,
        comment=None,
        comment_url=None,
        rest={},
        rfc2109=False,
    )
    session.cookie_jar.set_cookie(c)
    session.save()

    assert sess_file.exists()
    mode = stat.S_IMODE(sess_file.stat().st_mode)
    assert mode == 0o600

    # Neu laden
    new_sess = FachschaftDBSession(session_file=sess_file)
    assert new_sess.has_db_session()
    assert new_sess.get_cookie("sessionid") == "test_sess_123"


def test_download_all_for_course(tmp_path):
    target_dir = tmp_path / "Algorithmentheorie"
    target_dir.mkdir(parents=True)

    mock_session = MagicMock()

    # Submissions-Rückgabe
    sub1 = Submission(
        id=2756,
        semester="SoSe 2022",
        type_name="Exam",
        course_name="Algorithmentheorie",
        lecturer_name="Prof. Dr. F. Kuhn",
        detail_url="https://db.fachschaft.tf/submission/2756/",
    )
    sub2 = Submission(
        id=2252,
        semester="WiSe 2021/22",
        type_name="Summary",
        course_name="Algorithmentheorie",
        lecturer_name="Prof. Dr. F. Kuhn",
        detail_url="https://db.fachschaft.tf/submission/2252/",
    )

    with patch("iliascore.fachschaft_db.get_submissions", return_value=[sub1, sub2]):
        with patch("iliascore.fachschaft_db.get_submission_detail") as mock_detail:
            mock_detail.side_effect = [
                Submission(
                    id=2756,
                    semester="SoSe 2022",
                    type_name="Exam",
                    course_name="Algorithmentheorie",
                    lecturer_name="Prof. Dr. F. Kuhn",
                    detail_url="https://db.fachschaft.tf/submission/2756/",
                    files=[KlaDaBaFile(file_id=2759, url="https://db.fachschaft.tf/download/2759", filename="ExamFall22.pdf")],
                ),
                Submission(
                    id=2252,
                    semester="WiSe 2021/22",
                    type_name="Summary",
                    course_name="Algorithmentheorie",
                    lecturer_name="Prof. Dr. F. Kuhn",
                    detail_url="https://db.fachschaft.tf/submission/2252/",
                    files=[KlaDaBaFile(file_id=2204, url="https://db.fachschaft.tf/download/2204", filename="Zusammenfassung.pdf")],
                ),
            ]

            def fake_download(url, dest_path, **kwargs):
                Path(dest_path).parent.mkdir(parents=True, exist_ok=True)
                Path(dest_path).write_bytes(b"%PDF-1.4 Fake PDF Content")
                return Path(dest_path)

            mock_session.download_file.side_effect = fake_download

            downloaded = fachschaft_db.download_all_for_course(
                course_id=89,
                target_base_dir=target_dir,
                session=mock_session,
            )

            assert len(downloaded) == 2

            # Prüfe Ordnerstruktur
            expected_exam = target_dir / MAIN_FOLDER / SUBFOLDER_ALTKLAUSUREN / "SoSe 2022" / "ExamFall22.pdf"
            expected_summary = target_dir / MAIN_FOLDER / SUBFOLDER_MATERIAL / "WiSe 2021-22" / "Zusammenfassung.pdf"

            assert expected_exam.exists()
            assert expected_summary.exists()
            assert expected_exam.read_bytes() == b"%PDF-1.4 Fake PDF Content"


# --- Serverfreundliches Abrufen --------------------------------------------

class _FakeResp:
    def __init__(self, body=b"<html></html>", status=200, url="https://db.fachschaft.tf/x"):
        self._body = body
        self.status = status
        self._url = url
        self.headers = {}

    def read(self):
        return self._body

    def geturl(self):
        return self._url

    def __enter__(self):
        return self

    def __exit__(self, *a):
        return False


def _sle_session():
    s = FachschaftDBSession(session_file=Path(os.devnull))
    return s


def test_fetch_haelt_mindestabstand_zwischen_requests():
    """Zwei aufeinanderfolgende GETs duerfen nicht ohne Pause abfeuern."""
    s = _sle_session()
    with patch.object(s, "_opener") as op:
        op.open.return_value = _FakeResp()
        with patch("iliascore.fachschaft_db.time.sleep") as schlaf:
            # Erster Request: _letzter_request_ts ist 0 -> kein Warten nötig
            s.fetch("https://db.fachschaft.tf/a")
            # Zweiter Request: muss warten
            s.fetch("https://db.fachschaft.tf/b")

    assert schlaf.called
    # Der erste Aufruf darf nicht der gewartete sein (kein Vorlauf vorhanden)
    assert schlaf.call_count >= 1


def test_fetch_wiederholt_503_mit_backoff():
    s = _sle_session()
    fehler = __import__("urllib.error", fromlist=["error"]).HTTPError(
        "u", 503, "Busy", {}, None
    )
    with patch.object(s, "_opener") as op:
        op.open.side_effect = [fehler, _FakeResp()]
        with patch("iliascore.fachschaft_db.time.sleep") as schlaf:
            status, _url, _html = s.fetch("https://db.fachschaft.tf/a")

    assert status == 200
    assert op.open.call_count == 2
    assert schlaf.called


def test_fetch_gibt_404_sofort_weiter():
    s = _sle_session()
    fehler = __import__("urllib.error", fromlist=["error"]).HTTPError(
        "u", 404, "Not Found", {}, None
    )
    with patch.object(s, "_opener") as op:
        op.open.side_effect = fehler
        with patch("iliascore.fachschaft_db.time.sleep") as schlaf:
            with pytest.raises(__import__("urllib.error", fromlist=["error"]).HTTPError):
                s.fetch("https://db.fachschaft.tf/a")

    assert op.open.call_count == 1
    schlaf.assert_not_called()


def test_semester_steht_im_th_von_echtem_html():
    """Regression: echte Seite liefert Semester als <th scope="row">, nicht <td>."""
    html = """
    <table>
      <thead><tr>
        <th>Semester</th><th>Type</th><th>Course</th><th>Lecturer</th><th>Likes</th>
      </tr></thead>
      <tbody>
        <tr onclick="window.location.href = '/submission/999/';">
          <th scope="row">WiSe 2024/25</th>
          <td>Exam</td>
          <td>Algorithms</td>
          <td>Prof. X</td>
          <td>2</td>
        </tr>
      </tbody>
    </table>
    """
    mock = MagicMock()
    mock.fetch.return_value = (200, "u", html)
    subs = fachschaft_db.get_submissions(course_id=1, session=mock)

    assert len(subs) == 1
    assert subs[0].semester == "WiSe 2024/25"
    assert subs[0].type_name == "Exam"
    assert subs[0].course_name == "Algorithms"
    assert subs[0].lecturer_name == "Prof. X"

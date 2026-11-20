"""Tests für das iliascore.fachschaft_db Modul (KlaDaBa Altklausuren)."""
import http.cookiejar
import json
import os
import re
import stat
import time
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
        self._body = __import__("io").BytesIO(body)
        self.status = status
        self._url = url
        self.headers = {}

    def read(self, size=-1):
        return self._body.read(size)

    def close(self):
        self._body.close()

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


# --- Auswahl & Filter -------------------------------------------------------

def _sub(sub_id, typ="Exam", semester="SoSe 2024", dozent="Prof. Dr. F. Kuhn"):
    return Submission(
        id=sub_id, semester=semester, type_name=typ,
        course_name="Algorithmen und Datenstrukturen", lecturer_name=dozent,
        detail_url=f"https://db.fachschaft.tf/submission/{sub_id}/",
    )


def test_titel_stellen_das_keinen_dozenten_unterscheiden():
    """Regression: 'Prof' ist in fast jedem Namen, darf also kein Treffer sein.

    Vorher verglich der Filter alle Wörter mit Länge > 2 – das Token 'prof'
    stand in praktisch jedem Dozentennamen und traf damit den ganzen Kurs.
    """
    assert fachschaft_db.name_tokens("Prof. Dr. F. Kuhn") == ["kuhn"]
    assert fachschaft_db._namen_ueberlappen("Prof. Dr. F. Kuhn", "Dr. Kuhn")
    assert fachschaft_db._namen_ueberlappen("Prof. Dr. Hannah Bast", "Hannah Bast")
    assert not fachschaft_db._namen_ueberlappen("Prof. Dr. F. Kuhn", "Prof. Dr. G. Lausen")


def test_dozentenfilter_trifft_nur_die_gewunschten():
    """Auswahl zweier Dozenten darf nicht den ganzen Kurs mitnehmen."""
    subs = [
        _sub(1, dozent="Prof. Dr. F. Kuhn"),
        _sub(2, dozent="Prof. Dr. F. Kuhn"),
        _sub(3, dozent="Prof. Dr. Hannah Bast"),
        _sub(4, dozent="Prof. Dr. G. Lausen, Prof. Dr. C. Schindelhauer, Prof. Dr. F. Kuhn"),
    ]
    treffer = fachschaft_db.filter_submissions(subs, ["Prof. Dr. F. Kuhn"])
    assert [s.id for s in treffer] == [1, 2, 4]

    beide = fachschaft_db.filter_submissions(subs, ["Prof. Dr. F. Kuhn", "Prof. Dr. Hannah Bast"])
    assert [s.id for s in beide] == [1, 2, 3, 4]


def test_dozentenfilter_teilt_mehrere_namen_eines_eintrags():
    subs = [_sub(9, dozent="Prof. Dr. A. Mustermann, Prof. Dr. B. Beispiel")]
    assert fachschaft_db.filter_submissions(subs, ["Prof. Dr. B. Beispiel"])
    assert fachschaft_db.filter_submissions(subs, ["Prof. Dr. B. Beispiel"])  # gleiche Person
    assert not fachschaft_db.filter_submissions(subs, ["Prof. Dr. C. Dritte"])


def test_kategoriefilter():
    subs = [
        _sub(1, typ="Exam", semester="SoSe 2024"),
        _sub(2, typ="Summary", semester="SoSe 2024"),
        _sub(3, typ="Protocol (of oral exam)", semester="WiSe 2023-24"),
    ]
    klausuren = fachschaft_db.filter_submissions(subs, None, ["Altklausuren"])
    assert [s.id for s in klausuren] == [1]
    material = fachschaft_db.filter_submissions(subs, None, ["Zusammenfassungen & Material"])
    assert [s.id for s in material] == [2]
    beides = fachschaft_db.filter_submissions(subs, None, ["Altklausuren", "Gedaechtnisprotokolle"])
    assert [s.id for s in beides] == [1, 3]


def _detail(sub_id, dateiname="Blatt.pdf"):
    return Submission(
        id=sub_id, semester="SoSe 2024", type_name="Exam",
        course_name="Algorithmen und Datenstrukturen", lecturer_name="Prof. Dr. F. Kuhn",
        detail_url=f"https://db.fachschaft.tf/submission/{sub_id}/",
        files=[KlaDaBaFile(file_id=sub_id, url=f"https://db.fachschaft.tf/download/{sub_id}",
                           filename=dateiname)],
    )


def test_download_laedt_genau_die_ausgewaehlten_eintraege(tmp_path):
    """Regression: Auswahl im UI muss 1:1 das sein, was landet.

    Vorher konnte die Oberfläche nur Dozenten übergeben; ein Eintrag kam dann
    mit, wenn der Name zufällig passte – aus 2 ausgewählten wurden 20.
    """
    ziel = tmp_path / "AlgoDat"
    ziel.mkdir()

    katalog = [_sub(10), _sub(11), _sub(12), _sub(13)]
    details = {s.id: _detail(s.id, f"Blatt{s.id}.pdf") for s in katalog}

    mock_session = MagicMock()

    def fake_download(url, dest_path, **kwargs):
        Path(dest_path).parent.mkdir(parents=True, exist_ok=True)
        Path(dest_path).write_bytes(b"%PDF-1.4")
        return Path(dest_path)

    mock_session.download_file.side_effect = fake_download

    with patch("iliascore.fachschaft_db.get_submissions", return_value=katalog):
        with patch("iliascore.fachschaft_db.get_submission_detail",
                   side_effect=lambda sid, session=None: details[sid]):
            geladen = fachschaft_db.download_all_for_course(
                course_id=89, target_base_dir=ziel,
                submission_ids=[12, 13],
                session=mock_session,
            )

    assert len(geladen) == 2
    assert sorted(p.name for p in geladen) == ["Blatt12.pdf", "Blatt13.pdf"]
    assert mock_session.download_file.call_count == 2


def test_download_meldet_ereignisse_statt_nur_text(tmp_path):
    """Die Oberfläche braucht strukturierte Ereignisse, keine geparsten Zeilen."""
    ziel = tmp_path / "AlgoDat"
    ziel.mkdir()
    katalog = [_sub(20), _sub(21)]

    mock_session = MagicMock()

    def fake_download(url, dest_path, **kwargs):
        Path(dest_path).parent.mkdir(parents=True, exist_ok=True)
        Path(dest_path).write_bytes(b"%PDF-1.4")
        return Path(dest_path)

    mock_session.download_file.side_effect = fake_download
    ereignisse = []

    with patch("iliascore.fachschaft_db.get_submissions", return_value=katalog):
        with patch("iliascore.fachschaft_db.get_submission_detail",
                   side_effect=lambda sid, session=None: _detail(sid)):
            fachschaft_db.download_all_for_course(
                course_id=89, target_base_dir=ziel, submission_ids=[20],
                session=mock_session,
                on_event=ereignisse.append,
            )

    arten = [e["event"] for e in ereignisse]
    assert arten[0] == "katalog"
    assert "auswahl" in arten and "start" in arten
    assert "laedt" in arten and "neu" in arten
    assert arten[-1] == "fertig"

    neu = [e for e in ereignisse if e["event"] == "neu"][0]
    assert neu["datei"] == "Blatt.pdf"
    assert neu["submission_id"] == 20
    assert "Altklausuren" in neu["pfad"]

    fertig = ereignisse[-1]
    assert fertig["neu"] == 1 and fertig["vorhanden"] == 0 and fertig["fehler"] == 0


def test_download_meldt_vorhandene_dateien_als_vorhanden(tmp_path):
    """Beim zweiten Lauf wird nichts neu geladen, aber es wird gemeldet."""
    ziel = tmp_path / "AlgoDat"
    ziel.mkdir()
    katalog = [_sub(30)]
    zielordner = ziel / MAIN_FOLDER / SUBFOLDER_ALTKLAUSUREN / "SoSe 2024"
    zielordner.mkdir(parents=True)
    datei = fachschaft_db.versions.dokument_ziel(zielordner / "Blatt.pdf", "kladaba:30")
    datei.write_bytes(b"%PDF-1.4")
    fachschaft_db.versions.registriere_bestand(datei)

    mock_session = MagicMock()
    ereignisse = []

    with patch("iliascore.fachschaft_db.get_submissions", return_value=katalog):
        with patch("iliascore.fachschaft_db.get_submission_detail",
                   side_effect=lambda sid, session=None: _detail(sid)):
            fachschaft_db.download_all_for_course(
                course_id=89, target_base_dir=ziel, submission_ids=[30],
                session=mock_session, on_event=ereignisse.append,
            )

    mock_session.download_file.assert_not_called()
    arten = [e["event"] for e in ereignisse]
    assert "vorhanden" in arten and "neu" not in arten
    assert ereignisse[-1]["vorhanden"] == 1


def test_download_meldt_unbekannte_auswahl():
    """Eine ID, die es nicht (mehr) gibt, wird benannt statt still ignoriert."""
    ziel = Path("/tmp") / "fachschaft_db_unbekannt"
    mock_session = MagicMock()
    ereignisse = []

    with patch("iliascore.fachschaft_db.get_submissions", return_value=[_sub(40)]):
        with patch("iliascore.fachschaft_db.get_submission_detail",
                   side_effect=lambda sid, session=None: _detail(sid)):
            with patch("iliascore.fachschaft_db._rebuild_overview_folder"):
                fachschaft_db.download_all_for_course(
                    course_id=89, target_base_dir=ziel, submission_ids=[40, 999],
                    session=mock_session, on_event=ereignisse.append,
                )

    auswahl = [e for e in ereignisse if e["event"] == "auswahl"][0]
    assert auswahl["gewaehlt"] == 2
    assert auswahl["verfuegbar"] == 1
    assert auswahl["fehlend"] == [999]


# --- Seitennummerierung -----------------------------------------------------

def _seite(ids, gesamt):
    zeilen = "".join(f"""
      <tr onclick="window.location.href = '/submission/{sid}/';">
        <th scope="row">SoSe 20{sid:02d}</th>
        <td>Exam</td><td>Algorithmen und Datenstrukturen</td><td>Prof. Dr. F. Kuhn</td>
      </tr>""" for sid in ids)
    return f"""<html><body><table>
      <thead><tr><th>Semester</th><th>Type</th><th>Course</th><th>Lecturer</th></tr></thead>
      <tbody>{zeilen}</tbody></table>
      <nav><ul class="pagination">Page 1 of {gesamt}</ul></nav>
    </body></html>"""


def test_seitenanzahl_aus_der_seite():
    assert fachschaft_db._seiten_anzahl("... Page 1 of 4 ...") == 4
    assert fachschaft_db._seiten_anzahl("<div>Page 2 of 17</div>") == 17
    # Ohne Text zählen die 'page='-Links.
    assert fachschaft_db._seiten_anzahl('?page=2&course=1 ?page=4&course=1') == 4
    assert fachschaft_db._seiten_anzahl("keine pagination") == 1


def test_get_submissions_holt_alle_seiten():
    """Regression: nur Seite 1 zu lesen zeigte 20 statt 69 Einträge.

    Bei Algorithmen und Datenstrukturen endete Seite 1 bei WiSe 2019/20,
    obwohl die Datenbank bis 1990/91 zurückgeht.
    """
    mock = MagicMock()
    seiten = {
        "page=1": _seite(range(1, 21), 4),
        "page=2": _seite(range(21, 41), 4),
        "page=3": _seite(range(41, 61), 4),
        "page=4": _seite(range(61, 70), 4),
    }

    def fake_fetch(url, **kwargs):
        for marker, html in seiten.items():
            if marker in url:
                return (200, url, html)
        return (200, url, seiten["page=1"])

    mock.fetch.side_effect = fake_fetch

    subs = fachschaft_db.get_submissions(course_id=380, session=mock)

    assert len(subs) == 69
    assert [s.id for s in subs] == list(range(1, 70))
    assert mock.fetch.call_count == 4
    # Jede Anfrage braucht ihre eigene Seite, sonst kommen die ältesten
    # Einträge nie an.
    assert "page=1" not in mock.fetch.call_args_list[0][0][0]
    assert "page=4" in mock.fetch.call_args_list[3][0][0]


def test_get_submissions_behaelt_doppelte_ids_nur_einmal():
    mock = MagicMock()
    doppelt = _seite([1, 2, 3], 2)

    def fake_fetch(url, **kwargs):
        return (200, url, doppelt)

    mock.fetch.side_effect = fake_fetch

    subs = fachschaft_db.get_submissions(course_id=1, session=mock)
    assert [s.id for s in subs] == [1, 2, 3]


def test_get_submissions_begrenzt_seitenanzahl():
    """Eine kaputte Seitenzahl darf keine Endlosschleife auslösen."""
    mock = MagicMock()
    mock.fetch.return_value = (200, "u", _seite([1, 2], 99_999))

    subs = fachschaft_db.get_submissions(course_id=1, session=mock)
    assert mock.fetch.call_count == fachschaft_db.MAX_SUBMISSION_PAGES
    # Jede Seite liefert dieselben zwei IDs, also bleibt es bei zwei.
    assert [s.id for s in subs] == [1, 2]


def test_get_submissions_behaelt_dozentenfilter_in_der_url():
    mock = MagicMock()
    mock.fetch.return_value = (200, "u", _seite([1], 1))
    fachschaft_db.get_submissions(course_id=7, lecturer_id=99, session=mock)
    for call in mock.fetch.call_args_list:
        assert "course=7" in call[0][0]
        assert "lecturer=99" in call[0][0]


# --- Katalog-Cache -----------------------------------------------------------
#
# Der Cache ist der Grund, warum ein Kurs nach dem ersten Öffnen sofort steht.
# Die Tests decken die drei Stufen getrennt ab, weil jede genau eine eigene
# Zahl von Anfragen bedeutet: 0, 1 oder N.


@pytest.fixture(autouse=True)
def cache_datei(tmp_path, monkeypatch):
    """Legt den Katalog-Cache in ein temporäres Verzeichnis.

    `autouse`, weil sonst ein Test in `cache_verwenden=True` in die echte
    Datei im Projekt schreibt und dem Nutzer seinen gespeicherten Katalog
    wegwirft. Das fällt ohne diesen Umweg nicht auf – der Test wäre grün und
    der Cache beim nächsten Öffnen weg.
    """
    ziel = tmp_path / "kladaba_katalog_cache.json"
    monkeypatch.setattr(fachschaft_db, "KLADABA_CACHE_FILE", ziel)
    return ziel


def _mock_mit(seiten):
    """Ein Session-Ersatz, der `seiten` als Antworten ausliefert.

    `seiten` ist entweder ein einzelnes HTML oder eine Liste von HTML, die
    über ihre Position der Seitenzahl zugeordnet werden – so lassen sich
    Mehrseiter ohne echtes Netz nachstellen.
    """
    mock = MagicMock()
    if isinstance(seiten, str):
        mock.fetch.return_value = (200, "u", seiten)
        return mock

    # Ein dict aus Marker -> HTML, wie es der Paginierungstest benutzt.
    if isinstance(seiten, dict):
        def fake_fetch(url, **kwargs):
            for marker, html in seiten.items():
                if marker in url:
                    return (200, url, html)
            return (200, url, next(iter(seiten.values())))
        mock.fetch.side_effect = fake_fetch
        return mock

    def fake_fetch(url, **kwargs):
        seite = 1
        treffer = re.search(r"[?&]page=(\d+)", url)
        if treffer:
            seite = int(treffer.group(1))
        return (200, url, seiten[min(seite, len(seiten)) - 1])
    mock.fetch.side_effect = fake_fetch
    return mock


def _cache_befuellen(course_id=380, ids=(1, 2, 3), alter_s=0.0, fingerabdruck=None):
    """Legt einen Katalog im Cache ab.

    `alter_s` ist das Alter in Sekunden, nicht der Zeitstempel: 0 heißt
    frisch, ein großer Wert heißt abgelaufen. Genau diese Verwechslung war
    kurz im Test drin und ließ den frischen Cache wie 56 Jahre alt wirken.
    """
    subs = [
        Submission(
            id=i,
            semester=f"SoSe 20{i:02d}",
            type_name="Exam",
            course_name="Algorithmen und Datenstrukturen",
            lecturer_name="Prof. Dr. F. Kuhn",
            detail_url=f"{fachschaft_db.BASE_URL}/submission/{i}/",
        )
        for i in ids
    ]
    fp = fingerabdruck if fingerabdruck is not None else fachschaft_db._fingerabdruck(subs, 1)
    fachschaft_db.speichere_katalog_cache(
        course_id, subs, fp, cached_at=time.time() - alter_s
    )
    return subs


def test_cache_frisch_fragt_nicht_nach():
    """Der Normalfall beim zweiten Öffnen: gar keine Anfrage."""
    _cache_befuellen(alter_s=0.0)  # cached_at = jetzt
    mock = MagicMock()

    subs = fachschaft_db.hole_katalog(380, session=mock, cache_verwenden=True)

    assert mock.fetch.call_count == 0
    assert [s.id for s in subs] == [1, 2, 3]


def test_cache_frisch_meldet_den_stand():
    subs_alt = _cache_befuellen(alter_s=0.0)
    gemeldet = []

    fachschaft_db.hole_katalog(
        380, session=MagicMock(), cache_verwenden=True,
        on_stand=lambda s, q: gemeldet.append(([x.id for x in s], q)),
    )

    # Genau ein Stand, und er ist als Cache markiert – die Oberfläche weiß so,
    # dass das nicht der frische Durchlauf war.
    assert gemeldet == [([1, 2, 3], "cache")]


def test_cache_alt_aktualisiert_einseitigen_katalog():
    """Ein abgelaufener Katalog wird frisch geladen und gemeldet."""
    _cache_befuellen(alter_s=10 * 24 * 3600)
    mock = MagicMock()
    mock.fetch.return_value = (200, "u", _seite([1, 2, 3], 1))
    gemeldet = []

    subs = fachschaft_db.hole_katalog(
        380, session=mock, cache_verwenden=True,
        on_stand=lambda s, q: gemeldet.append(([x.id for x in s], q)),
    )

    assert mock.fetch.call_count == 1
    assert [s.id for s in subs] == [1, 2, 3]
    assert gemeldet == [([1, 2, 3], "cache"), ([1, 2, 3], "frisch")]


def test_cache_alt_verlaengert_und_verhindert_erneute_anfrage():
    """Der unveränderte Stand wird mit neuer Zeit gespeichert – sonst würde
    jeder weitere Aufruf wieder prüfen und nie auf 0 Anfragen kommen."""
    _cache_befuellen(alter_s=10 * 24 * 3600)
    fachschaft_db.hole_katalog(
        380, session=_mock_mit(_seite([1, 2, 3], 1)), cache_verwenden=True
    )

    subs_neu, fp, cached_at = fachschaft_db.lade_katalog_cache(380)
    assert [s.id for s in subs_neu] == [1, 2, 3]
    # Wirklich auf "jetzt" gezogen – sonst fragt der nächste Aufruf wieder nach.
    assert time.time() - cached_at < 60, "Zeitstempel muss erneuert worden sein"

    # Und jetzt ist Schluss: der nächste Aufruf fragt nicht mehr.
    mock = MagicMock()
    fachschaft_db.hole_katalog(380, session=mock, cache_verwenden=True)
    assert mock.fetch.call_count == 0


def test_cache_geraenderter_fingerabdruck_ladet_alle_seiten():
    """Neu auf Seite 1 heißt: es kann sich mehr geändert haben."""
    _cache_befuellen(ids=(5, 6, 7), alter_s=10 * 24 * 3600)
    seiten = {
        "page=1": _seite(range(1, 21), 2),
        "page=2": _seite(range(21, 31), 2),
    }
    mock = _mock_mit(seiten)
    gemeldet = []

    subs = fachschaft_db.hole_katalog(
        380, session=mock, cache_verwenden=True,
        on_stand=lambda s, q: gemeldet.append(([x.id for x in s], q)),
    )

    assert len(subs) == 30
    assert mock.fetch.call_count == 2
    # Reihenfolge ist der Punkt: erst der alte Stand zum Malen, dann der frische.
    assert gemeldet == [([5, 6, 7], "cache"), (list(range(1, 31)), "frisch")]


def test_ohne_cache_kommt_nur_der_frische_stand():
    mock = _mock_mit(_seite([1, 2], 1))
    gemeldet = []

    subs = fachschaft_db.hole_katalog(
        999, session=mock, cache_verwenden=True,
        on_stand=lambda s, q: gemeldet.append(([x.id for x in s], q)),
    )

    assert [s.id for s in subs] == [1, 2]
    assert gemeldet == [([1, 2], "frisch")]


def test_kaputter_cache_stoert_nicht():
    """Eine abgerissene Datei darf die Ansicht nicht leeren."""
    ziel = fachschaft_db.KLADABA_CACHE_FILE
    ziel.write_text('{"380": {"submissions": [{"id":', encoding="utf-8")
    mock = _mock_mit(_seite([1, 2], 1))
    gemeldet = []

    subs = fachschaft_db.hole_katalog(
        380, session=mock, cache_verwenden=True,
        on_stand=lambda s, q: gemeldet.append(([x.id for x in s], q)),
    )

    assert [s.id for s in subs] == [1, 2]
    assert gemeldet == [([1, 2], "frisch")]


def test_cache_bei_netzfehler_liefert_den_alten_stand():
    """Offline ist ein veralteter Katalog mehr wert als eine Fehlermeldung."""
    _cache_befuellen(alter_s=10 * 24 * 3600)
    kaputt = MagicMock()
    kaputt.fetch.side_effect = OSError("kein Netz")

    subs = fachschaft_db.hole_katalog(380, session=kaputt, cache_verwenden=True)

    assert [s.id for s in subs] == [1, 2, 3]


def test_cache_trennt_kurse():
    """Zwei Fächer dürfen sich nicht gegenseitig überschreiben."""
    _cache_befuellen(course_id=380, ids=(1, 2))
    _cache_befuellen(course_id=284, ids=(90, 91, 92))

    a, _, _ = fachschaft_db.lade_katalog_cache(380)
    b, _, _ = fachschaft_db.lade_katalog_cache(284)

    assert [s.id for s in a] == [1, 2]
    assert [s.id for s in b] == [90, 91, 92]


def test_cache_behaelt_dozentenfilter_bei_der_pruefung():
    _cache_befuellen(course_id=7, alter_s=10 * 24 * 3600)
    mock = _mock_mit(_seite([1, 2, 3], 1))

    fachschaft_db.hole_katalog(7, lecturer_id=99, session=mock, cache_verwenden=True)

    for call in mock.fetch.call_args_list:
        assert "course=7" in call[0][0]
        assert "lecturer=99" in call[0][0]


def test_cache_bewahrt_alle_felder_der_ansicht():
    """Was die Zeile im Panel anzeigt, muss den Cache überleben."""
    sub = Submission(
        id=42,
        semester="SoSe 2026",
        type_name="Exam",
        course_name="Algorithmen und Datenstrukturen",
        lecturer_name="Prof. Dr. Kuhn",
        detail_url=f"{fachschaft_db.BASE_URL}/submission/42/",
        subtype="without Solutions",
        comment="mit Lösungen",
    )
    fachschaft_db.speichere_katalog_cache(380, [sub], "fp")

    geladen, _, _ = fachschaft_db.lade_katalog_cache(380)

    assert geladen == [sub], "Hin- und Rückweg muss identisch sein"


def test_get_submissions_liest_den_cache_nicht():
    """Wer frische Daten verlangt, bekommt welche – auch wenn ein Cache da ist.

    Sonst würde ein Aufrufer, der ausdrücklich ohne Cache lädt, trotzdem alte
    Daten bekommen und das nicht merken.
    """
    _cache_befuellen(alter_s=0.0)
    mock = _mock_mit(_seite([100, 200], 1))

    subs = fachschaft_db.get_submissions(course_id=380, session=mock)

    assert mock.fetch.call_count == 1
    assert [s.id for s in subs] == [100, 200]


def test_cache_wird_nur_ueber_hole_katalog_geschrieben():
    """`get_submissions` fasst die Datei nicht an – es verspricht frische Daten.

    Würde es dabei den Cache füllen, wäre das zwar nicht falsch, aber der
    Aufrufer könnte es nicht mehr unterscheiden. Die Trennung ist Teil des
    Vertrags.
    """
    _ = fachschaft_db.get_submissions(course_id=555, session=_mock_mit(_seite([1], 1)))
    assert not fachschaft_db.KLADABA_CACHE_FILE.exists()


def test_hole_katalog_schreibt_den_cache(cache_datei):
    """Gegenprobe: mit `cache_verwenden` wird sehr wohl geschrieben."""
    fachschaft_db.hole_katalog(380, session=_mock_mit(_seite([1], 1)), cache_verwenden=True)
    assert cache_datei.exists()


def test_cache_trennt_unterschiedliche_dozenten():
    _cache_befuellen(course_id=7, ids=(1, 2))
    for dozent, ids in [(20, [10]), (30, [31, 32])]:
        session = _mock_mit(_seite(ids, 1))
        geladen = fachschaft_db.hole_katalog(7, dozent, session, cache_verwenden=True)
        assert [s.id for s in geladen] == ids
        geladen = fachschaft_db.hole_katalog(7, dozent, MagicMock(), cache_verwenden=True)
        assert [s.id for s in geladen] == ids
    assert [s.id for s in fachschaft_db.lade_katalog_cache(7)[0]] == [1, 2]


def test_klausur_pdf_akzeptiert_weder_html_noch_unvollstaendige_antwort(tmp_path):
    import pytest

    sess = _sle_session()
    ziel = tmp_path / "Klausur.pdf"
    html = _FakeResp(b"<html>Serverfehler</html>")
    html.headers["Content-Type"] = "text/html"
    kurz = _FakeResp(b"%PDF-unvollstaendig")
    kurz.headers["Content-Length"] = "300"
    with patch.object(sess._opener, "open", side_effect=[html, kurz]):
        with pytest.raises(ValueError, match="PDF"):
            sess.download_file("/download/1", ziel)
        with pytest.raises(OSError, match="Unvollständige Antwort"):
            sess.download_file("/download/1", ziel)
    assert not list(tmp_path.iterdir())


def test_download_limit_gilt_auch_nach_janus_anmeldung(tmp_path, monkeypatch):
    import pytest

    sess = _sle_session()
    ziel = tmp_path / "Klausur.pdf"
    login = _FakeResp(url="https://janus.fachschaft.tf/accounts/login/")
    gross = _FakeResp(b"<html>" + b"a" * 128 + b"</html>")
    gross.headers["Content-Type"] = "text/html"
    monkeypatch.setattr(fachschaft_db.downloadlimit, "MAX_DOWNLOAD_BYTES", 64)
    with patch.object(sess._opener, "open", side_effect=[login, gross]), patch.object(sess, "login", return_value=True):
        with pytest.raises(fachschaft_db.downloadlimit.ZuGrossError):
            sess.download_file("/download/1", ziel, auto_login_creds=("test", "test"))
    assert not list(tmp_path.iterdir())

"""Tests für iliascore.ilias_abgabe (ILIAS Übungsblatt-Abgabe & Akkordeon-Navigation)."""
import pytest
from pathlib import Path
from unittest.mock import MagicMock

from iliascore import ilias_abgabe


MOCK_EXERCISE_HTML_OPEN = """
<!DOCTYPE html>
<html>
<head><title>Übungen zu Mathematik II</title></head>
<body>
<table class="table ilTable">
  <thead>
    <tr>
      <th>Titel</th><th>Frist</th><th>Status</th><th>Aktionen</th>
    </tr>
  </thead>
  <tbody>
    <tr>
      <td>
        <a href="ilias.php?ref_id=4165099&cmdClass=ilExAssignmentGUI&ass_id=101">Übungsblatt 01</a>
      </td>
      <td>15. Mai 2026, 14:00 Uhr</td>
      <td><span class="badge">Abgegeben</span></td>
      <td><a href="ilias.php?cmd=download&file=blatt01_abgabe.pdf">blatt01_abgabe.pdf</a></td>
    </tr>
    <tr>
      <td>
        <a href="ilias.php?ref_id=4165099&cmdClass=ilExAssignmentGUI&ass_id=102">Übungsblatt 02</a>
      </td>
      <td>22. Mai 2026, 14:00 Uhr</td>
      <td><span class="badge">Offen</span></td>
      <td><a href="ilias.php?ref_id=4165099&cmdClass=ilExAssignmentGUI&ass_id=102&cmd=showOverview">Abgeben</a></td>
    </tr>
    <tr>
      <td>
        <a href="ilias.php?ref_id=4165099&cmdClass=ilExAssignmentGUI&ass_id=103">Übungsblatt 03</a>
      </td>
      <td>29. Mai 2026, 14:00 Uhr</td>
      <td><span class="badge">Frist abgelaufen</span></td>
      <td>-</td>
    </tr>
  </tbody>
</table>
</body>
</html>
"""

MOCK_EXERCISE_HTML_SEMESTER_BREAK = """
<table class="table">
  <tr><td>Übungsblatt 01</td><td>12.05.2026 14:00</td><td>Frist abgelaufen</td></tr>
  <tr><td>Übungsblatt 02</td><td>19.05.2026 14:00</td><td>Frist abgelaufen</td></tr>
  <tr><td>Übungsblatt 03</td><td>26.05.2026 14:00</td><td>Frist abgelaufen</td></tr>
  <tr><td>Übungsblatt 04</td><td>02.06.2026 14:00</td><td>Frist abgelaufen</td></tr>
</table>
"""


def test_extract_week_number():
    assert ilias_abgabe.extract_week_number("Übungsblatt 04") == 4
    assert ilias_abgabe.extract_week_number("Blatt 11") == 11
    assert ilias_abgabe.extract_week_number("Woche 01") == 1
    assert ilias_abgabe.extract_week_number("Exercise 7") == 7
    assert ilias_abgabe.extract_week_number("Sheet 09") == 9
    assert ilias_abgabe.extract_week_number("Hausaufgabe Nr. 3") == 3
    assert ilias_abgabe.extract_week_number("Vorlesungsfolien") is None


def test_parse_exercise_assignments_open():
    assignments = ilias_abgabe.parse_exercise_assignments_page(MOCK_EXERCISE_HTML_OPEN)
    assert len(assignments) == 3

    # Blatt 1: Abgegeben
    a1 = assignments[0]
    assert a1.week == 1
    assert a1.ass_id == 101
    assert a1.status_str == "Abgegeben"
    assert "blatt01_abgabe.pdf" in a1.submitted_files

    # Blatt 2: Offen
    a2 = assignments[1]
    assert a2.week == 2
    assert a2.ass_id == 102
    assert a2.is_open is True
    assert "22. Mai 2026" in a2.deadline_str

    # Blatt 3: Frist abgelaufen
    a3 = assignments[2]
    assert a3.week == 3
    assert a3.is_open is False
    assert a3.status_str == "Frist abgelaufen"


def test_parse_exercise_assignments_semester_break():
    assignments = ilias_abgabe.parse_exercise_assignments_page(MOCK_EXERCISE_HTML_SEMESTER_BREAK)
    assert len(assignments) == 4
    for a in assignments:
        assert a.is_open is False
        assert a.status_str == "Frist abgelaufen"
    assert [a.week for a in assignments] == [1, 2, 3, 4]


def test_course_abgabe_info_serialization():
    g = ilias_abgabe.IliasGroup(ref_id=4165048, title="Übungsgruppe 4", url="https://ilias.uni-freiburg.de/goto.php/grp/4165048")
    a = ilias_abgabe.IliasAssignment(ass_id=1, title="Blatt 1", week=1, is_open=False, status_str="Frist abgelaufen")
    info = ilias_abgabe.IliasCourseAbgabeInfo(
        course_id=4165011,
        course_name="Mathematik II",
        groups=[g],
        selected_group=g,
        exercise_ref_id=4165099,
        exercise_title="Übungen",
        assignments=[a],
    )
    d = info.to_dict()
    assert d["course_id"] == 4165011
    assert len(d["groups"]) == 1
    assert d["groups"][0]["ref_id"] == 4165048
    assert d["selected_group"]["title"] == "Übungsgruppe 4"
    assert len(d["assignments"]) == 1
    assert d["assignments"][0]["week"] == 1


def test_submit_assignment_file_not_found(tmp_path):
    mock_page = MagicMock()
    with pytest.raises(FileNotFoundError):
        ilias_abgabe.submit_assignment(
            mock_page,
            course_ref_id=4165011,
            week_or_title=1,
            file_path=tmp_path / "nicht_vorhanden.pdf",
        )


def test_cache_save_and_load(tmp_path, monkeypatch):
    cache_file = tmp_path / "test_abgaben_cache.json"
    monkeypatch.setattr(ilias_abgabe, "ABGABE_CACHE_FILE", cache_file)

    g = ilias_abgabe.IliasGroup(ref_id=4165048, title="Übungsgruppe 4", url="https://ilias.uni-freiburg.de/goto.php/grp/4165048")
    a = ilias_abgabe.IliasAssignment(ass_id=10, title="Blatt 1", week=1, is_open=False, status_str="Frist abgelaufen")
    info = ilias_abgabe.IliasCourseAbgabeInfo(
        course_id=4165011,
        course_name="Mathematik II",
        groups=[g],
        selected_group=g,
        exercise_ref_id=4165099,
        exercise_title="Übungen",
        assignments=[a],
    )

    ilias_abgabe.save_cached_abgabe_info(info)
    assert cache_file.exists()

    loaded = ilias_abgabe.load_cached_abgabe_info(4165011)
    assert loaded is not None
    assert loaded.course_id == 4165011
    assert loaded.course_name == "Mathematik II"
    assert len(loaded.groups) == 1
    assert loaded.groups[0].ref_id == 4165048
    assert len(loaded.assignments) == 1
    assert loaded.assignments[0].week == 1



# --- Gültigkeit der Abgabe-Liste je Sync (TTL-Gate) -----------------------
#
# Die Einstellung „Abgabe-Cache automatisch erneuern" entscheidet darüber, ob
# der Opportunitäts-Scan beim Sync überhaupt anläuft. 0 = bei jedem Sync,
# None = nie ablaufen lassen (Oberfläche liest nur), >0 = klassische TTL.

def _lege_cache(monkeypatch, tmp_path, kurs_id=4165011, leer=False, alter_s=0.0):
    import time
    monkeypatch.setattr(ilias_abgabe, "ABGABE_CACHE_FILE", tmp_path / "cache.json")
    info = ilias_abgabe.IliasCourseAbgabeInfo(
        course_id=kurs_id,
        course_name="Mathematik II",
        assignments=[] if leer else [ilias_abgabe.IliasAssignment(
            ass_id=1, title="Blatt 1", week=1)],
    )
    info.cached_at = time.time() - alter_s
    ilias_abgabe.save_cached_abgabe_info(info)
    return info


def test_ohne_max_age_veraelt_der_cache_nie(tmp_path, monkeypatch):
    _lege_cache(monkeypatch, tmp_path, alter_s=30 * 86400)
    assert ilias_abgabe.load_cached_abgabe_info(4165011, max_age_seconds=None) is not None


def test_klassische_ttl_faengt_ab(tmp_path, monkeypatch):
    _lege_cache(monkeypatch, tmp_path, alter_s=13 * 3600)
    assert ilias_abgabe.load_cached_abgabe_info(4165011, max_age_seconds=12 * 3600) is None


def test_bei_jedem_sync_verwirft_auch_einen_frischen_cache(tmp_path, monkeypatch):
    """0 = der Scan läuft bei jedem Sync – der Cache darf nichts blockieren."""
    _lege_cache(monkeypatch, tmp_path, alter_s=1)
    assert ilias_abgabe.load_cached_abgabe_info(4165011, max_age_seconds=0) is None


def test_bei_jedem_sync_schont_den_leeren_kurs(tmp_path, monkeypatch):
    """Semesterpause: ein Kurs ohne Übungseinheiten wird weiter auf 7 Tage gestreckt."""
    _lege_cache(monkeypatch, tmp_path, leer=True, alter_s=3 * 86400)
    assert ilias_abgabe.load_cached_abgabe_info(4165011, max_age_seconds=0) is not None


def test_leerer_kurs_nach_sieben_tagen_wird_doch_gescannt(tmp_path, monkeypatch):
    _lege_cache(monkeypatch, tmp_path, leer=True, alter_s=8 * 86400)
    assert ilias_abgabe.load_cached_abgabe_info(4165011, max_age_seconds=0) is None

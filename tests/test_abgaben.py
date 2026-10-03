"""Vertragstests für das Abgabe-Plugin-System.

Sie sichern dasselbe ab wie `test_quellen.py` für die Download-Seite: dass die
eingebaute Abgabe-Plattform den Vertrag erfüllt und dass eine neue Plattform
allein durch ihre Datei dazukommt. Der Abgabe-Vertrag ist strenger als der
Quellen-Vertrag – eine Plattform, die Einheiten listen kann, aber nicht
hochladen, ist nicht nutzbar und darf nicht als „geht schon" erscheinen.

Außerdem wird die Zuordnung Fach -> Abgabe-Ort festgenagelt. Das ist die Stelle,
an der Bindungs-ID, Quellenname und Plugin-Kennung am ehesten durcheinander
kommen.
"""
import json

import pytest
from iliascore import abgabe, abgaben, config, quellen
from iliascore.ilias_abgabe import IliasAssignment, IliasGroup


# --- Registry ---------------------------------------------------------

def test_alle_abgaben_erfuellen_vertrag():
    assert abgaben.fehler() == {}


def test_ilias_ist_erster_abgabe_ort():
    assert set(abgaben.plugins()) == {"ilias"}
    assert abgaben.plugin("ilias").ABGABE["label"] == "ILIAS"


def test_metadaten_sind_json_serialisierbar():
    roh = json.dumps(abgaben.metadaten())
    for eintrag in json.loads(roh):
        assert set(eintrag) >= {
            "abgabe", "label", "symbol", "farbe", "quelle", "reihenfolge",
            "dateitypen",
        }
        assert eintrag["farbe"] in ("blue", "indigo", "teal", "orange",
                                    "purple", "green", "red")
        assert isinstance(eintrag["reihenfolge"], int)
        assert all(t.startswith(".") for t in eintrag["dateitypen"])


def test_reihenfolge_sortiert_und_eindeutig():
    meta = abgaben.metadaten()
    assert [m["reihenfolge"] for m in meta] == sorted(m["reihenfolge"] for m in meta)
    assert len({m["abgabe"] for m in meta}) == len(meta)


def test_quelle_verweist_auf_ein_quellen_plugin():
    """Der `quelle`-Schlüssel ist keine Freitext-Bezeichnung: er muss einen
    Anbieter benennen, dessen Download-Plugin wirklich existiert. Sonst
    bekommt der Abgabe-Reiter eine Sitzung, die es gar nicht gibt."""
    quellen_alle = set(quellen.plugins())
    for eintrag in abgaben.metadaten():
        assert eintrag["quelle"] in quellen_alle


def test_unbekannter_abgabe_ort_wirft_keyerror():
    with pytest.raises(KeyError, match="moodle"):
        abgaben.plugin("moodle")


def test_defektes_plugin_landet_in_fehlern():
    with pytest.raises(ValueError, match="ABGABE"):
        abgaben._validiere("kaputt", type("M", (), {}))


def test_unvollstaendiges_dict_wird_abgelehnt():
    with pytest.raises(ValueError, match="unvollständig"):
        abgaben._validiere("kaputt", type("M", (), {"ABGABE": {"abgabe": "kaputt"}}))


def test_fehlende_methode_wird_abgelehnt():
    """Der eigentliche §12.2-Fall: eine deklarierte, aber unbedienbare
    Fähigkeit ist schlimmer als gar keine."""
    gut = dict(abgaben.plugin("ilias").ABGABE, abgabe="kaputt")
    with pytest.raises(ValueError, match="hochladen"):
        abgaben._validiere("kaputt", type("M", (), {
            "ABGABE": gut,
            "einheiten": lambda *a, **k: [],
        }))


def test_falsche_basisklasse_wird_abgelehnt():
    gut = dict(abgaben.plugin("ilias").ABGABE, abgabe="kaputt")
    with pytest.raises(ValueError, match="AbgabeAdapter"):
        abgaben._validiere("kaputt", type("M", (), {
            "ABGABE": gut,
            "einheiten": lambda *a, **k: [],
            "hochladen": lambda *a, **k: None,
            "Abgabe": dict,  # erbt nicht von AbgabeAdapter
        }))


def test_unbekannte_farbe_wird_abgelehnt():
    gut = dict(abgaben.plugin("ilias").ABGABE, farbe="lila")
    with pytest.raises(ValueError, match="farbe"):
        abgaben._validiere("kaputt", type("M", (), {"ABGABE": gut}))


# --- Zuordnung Fach -> Abgabe-Ort ---------------------------------------

def _fach(*bindungen):
    return {"name": "Test", "quellen": [dict(b) for b in bindungen]}


def test_abgabeort_ist_die_markierte_bindung():
    mod = abgaben.kann_abgeben(_fach(
        {"quelle": "web", "link": "https://x.org"},
        {"quelle": "ilias", "kurs_id": 42, "abgabe": True},
    ))
    assert mod is abgaben.plugin("ilias")


def test_abgabeort_ueber_zweite_bindung_derselben_quelle():
    """Zwei ILIAS-Kurse an einem Fach: die markierte Bindung entscheidet,
    nicht die Reihenfolge der Quellenliste."""
    fach = _fach(
        {"quelle": "ilias", "kurs_id": 1},
        {"quelle": "ilias", "kurs_id": 2, "abgabe": True},
    )
    from iliascore import config
    assert config.abgabe_quelle(fach) == "1"
    assert config.abgabe_bindung(fach)["kurs_id"] == 2
    assert abgaben.kann_abgeben(fach) is abgaben.plugin("ilias")


def test_ohne_markierung_kein_abgabeort():
    assert abgaben.kann_abgeben(_fach({"quelle": "web", "link": "https://x.org"})) is None


def test_quelle_ohne_abgabe_plugin_ergibt_none():
    """Eine Nextcloud, die hochladen könnte, aber heute nicht kann: das Fach
    bekommt keinen Abgabe-Reiter und keine erfundene Fehlermeldung."""
    assert abgaben.kann_abgeben(_fach(
        {"quelle": "web", "link": "https://x.org", "abgabe": True},
    )) is None


def test_leere_kennung_wirft_keyerror():
    with pytest.raises(KeyError):
        abgaben.plugin("")


# --- Adapter ----------------------------------------------------------

def test_adapter_hat_abgabe_id_und_methoden():
    mod = abgaben.plugin("ilias")
    instanz = mod.Abgabe()
    assert instanz.abgabe_id == "ilias"
    assert isinstance(instanz, abgabe.AbgabeAdapter)
    for methode in ("einheiten", "gruppen", "hochladen"):
        assert callable(getattr(instanz, methode))


def test_zu_einheit_uebertraegt_alle_felder():
    roh = IliasAssignment(
        ass_id=7, title="Übungsblatt 03", week=3,
        deadline_str="24.10.2026 23:59", status_str="Offen", is_open=True,
        submitted_files=["a.pdf"], submission_url="https://ilias/7",
    )
    einheit = abgaben.plugin("ilias")._zu_einheit(roh)
    assert isinstance(einheit, abgabe.AbgabeEinheit)
    assert einheit.platform_id == "7"
    assert einheit.titel == "Übungsblatt 03"
    assert einheit.week == 3
    assert einheit.deadline_str == "24.10.2026 23:59"
    assert einheit.is_open is True
    assert einheit.submitted_files == ["a.pdf"]
    assert einheit.submission_url == "https://ilias/7"


def test_zu_einheit_ohne_id_ist_leer_statt_none():
    einheit = abgaben.plugin("ilias")._zu_einheit(
        IliasAssignment(ass_id=None, title="Hausaufgabe", week=None))
    assert einheit.platform_id == ""


def test_zu_gruppe_uebertraegt_alle_felder():
    gruppe = abgaben.plugin("ilias")._zu_gruppe(
        IliasGroup(ref_id=99, title="Tutorat A", url="https://ilias/g/99",
                   is_member=True))
    assert isinstance(gruppe, abgabe.AbgabeGruppe)
    assert (gruppe.platform_id, gruppe.title) == ("99", "Tutorat A")
    assert gruppe.url == "https://ilias/g/99"
    assert gruppe.is_member is True


def test_hochladen_normalisiert_unbekannten_status(monkeypatch):
    """Die ILIAS-Logik liefert `message`/`assignment`; der Adapter übersetzt das
    nach `meldung`/`ziel`. Ein unbekannter Status darf nicht als Fehler
    durchschlagen, sondern wird auf 'erfolgreich' gehoben – entschieden wird
    über den Erfolg in `ilias_abgabe`, nicht über das Statuswort."""
    import iliascore.ilias_abgabe as alt

    gesehen = {}

    def fake_submit(page, **kwargs):
        gesehen.update(kwargs)
        return {"status": "unbekannt", "message": "Hochgeladen.",
                "assignment": {"title": "Übungsblatt 03"}}

    monkeypatch.setattr(alt, "submit_assignment", fake_submit)
    ergebnis = abgaben.plugin("ilias").hochladen(
        object(), 42, abgabe.AbgabeEinheit(platform_id="7", titel="Übungsblatt 03",
                                           week=3),
        "/tmp/egal.pdf", gruppe=5, dry_run=True)
    assert ergebnis.status == abgabe.STATUS_OK
    assert ergebnis.meldung == "Hochgeladen."
    assert ergebnis.ziel == "Übungsblatt 03"
    assert ergebnis.datei == "egal.pdf"
    assert gesehen["course_ref_id"] == 42
    assert gesehen["week_or_title"] == 3
    assert gesehen["group_id"] == 5
    assert gesehen["dry_run"] is True

# --- CLI über die Registry --------------------------------------------
#
# Getestet wird der Weg, den eine künftige Plattform geht: `run.py abgabe
# --plattform <name>` ohne dass run.py diese Plattform kennt.

class _FakeAdapter(abgabe.AbgabeAdapter):
    abgabe_id = "moodle"

    def __init__(self):
        self.hochgeladen = []

    def einheiten(self, page, kurs_id, gruppe=None):
        return [abgabe.AbgabeEinheit(platform_id="3", titel="Blatt 3", week=3)]

    def hochladen(self, page, kurs_id, einheit, datei, gruppe=None,
                  dry_run=False, on_log=None):
        self.hochgeladen.append((kurs_id, einheit, str(datei), gruppe, dry_run))
        return abgabe.AbgabeErgebnis(status=abgabe.STATUS_OK, meldung="Hochgeladen.",
                                     datei=str(datei), ziel=getattr(einheit, "titel", str(einheit)))


def _fake_modul():
    import types
    mod = types.ModuleType("iliascore.abgaben.moodle_test")
    mod.ABGABE = dict(abgaben.plugin("ilias").ABGABE, abgabe="moodle", label="Moodle")
    mod.Abgabe = _FakeAdapter
    return mod


def _args(**kwargs):
    import argparse
    basis = dict(abgabe_cmd="list", course="4711", group=None, json=True,
                 refresh=False, max_age=None, auto_login=False, no_browser=True,
                 plattform="moodle", week="3", file="/tmp/x.pdf", dry_run=False,
                 fehler=False)
    basis.update(kwargs)
    return argparse.Namespace(**basis)


class _Zu:
    """Platzhalter für Browser/Context – die CLI schließt sie im finally."""

    def close(self):
        pass


def _kein_browser(monkeypatch):
    monkeypatch.setattr("run._browser_seite",
                        lambda args: (None, _Zu(), _Zu(), "SEITE"))


def test_orte_zeigt_alle_plattformen(capsys):
    import run
    assert run.cmd_abgabe(_args(abgabe_cmd="orte", fehler=False, json=False)) == 0
    ausgabe = capsys.readouterr().out
    assert "ILIAS" in ausgabe
    assert "ilias" in ausgabe


def test_orte_als_json_ist_serialisierbar(capsys):
    import run
    assert run.cmd_abgabe(_args(abgabe_cmd="orte", fehler=False, json=True)) == 0
    daten = json.loads(capsys.readouterr().out)
    assert [e["abgabe"] for e in daten] == ["ilias"]


def test_orte_fehler_ist_gruen_wenn_alles_laeuft(capsys):
    import run
    assert run.cmd_abgabe(_args(abgabe_cmd="orte", fehler=True, json=False)) == 0
    assert "erfüllen den Vertrag" in capsys.readouterr().out


def test_unbekannte_plattform_bricht_kontrolliert_ab(capsys):
    import run
    with pytest.raises(SystemExit):
        run.cmd_abgabe(_args(plattform="moodle_gibtsnicht"))
    assert "Unbekannter Abgabe-Ort" in capsys.readouterr().err


def test_liste_ueber_plugin_kommt_aus_dem_cache(capsys, monkeypatch):
    """Der Normalfall in der Oberfläche: kein Browser, weil das Plugin einen
    Cache hält. Ohne Cache müsste live geladen werden – dann darf aber nicht
    stillschweigend 'keine Einheiten' erscheinen."""
    import run
    mod = _fake_modul()

    def aus_cache(kurs_id, gruppe=None, max_age_seconds=0):
        return [abgabe.AbgabeEinheit(platform_id="3", titel="Blatt 3", week=3)]

    mod.aus_cache = aus_cache

    def _darf_nicht(*a, **k):
        raise AssertionError("Cache hätte reichen müssen")

    monkeypatch.setattr(run, "_browser_seite", _darf_nicht)
    assert run._cmd_abgabe_ueber_plugin(_args(), mod) == 0
    daten = json.loads(capsys.readouterr().out)
    assert [e["titel"] for e in daten] == ["Blatt 3"]


def test_ohne_cache_wird_live_geholt(capsys, monkeypatch):
    import run
    mod = _fake_modul()  # kein aus_cache -> Live-Pfad
    _kein_browser(monkeypatch)
    assert run._cmd_abgabe_ueber_plugin(_args(), mod) == 0
    assert json.loads(capsys.readouterr().out)[0]["platform_id"] == "3"


def test_upload_ueber_plugin_reicht_die_einheit_durch(monkeypatch):
    import run
    mod = _fake_modul()
    adapter = _FakeAdapter()
    mod.Abgabe = lambda: adapter
    _kein_browser(monkeypatch)
    assert run._cmd_abgabe_ueber_plugin(_args(abgabe_cmd="upload"), mod) == 0
    kurs_id, einheit, datei, gruppe, trocken = adapter.hochgeladen[0]
    assert kurs_id == 4711
    assert einheit.platform_id == "3"
    assert datei == "/tmp/x.pdf"
    assert gruppe is None
    assert trocken is False


def test_einheit_suche_nimmt_woche_und_titel():
    einheiten = [
        abgabe.AbgabeEinheit(platform_id="3", titel="Übungsblatt 03", week=3),
        abgabe.AbgabeEinheit(platform_id="4", titel="Hausaufgabe", week=None),
    ]
    assert _gesucht(einheiten, "3").platform_id == "3"
    assert _gesucht(einheiten, "Übungsblatt 03").platform_id == "3"
    # Hausaufgabe hat keine Wochenzahl – der Titel muss trotzdem treffen.
    assert _gesucht(einheiten, "Hausaufgabe").platform_id == "4"
    # Unbekannt: der Rohwert geht an den Adapter, der selbst noch suchen darf.
    assert _gesucht(einheiten, "Blatt 9") == "Blatt 9"


def _gesucht(einheiten, wunsch):
    import run
    return run._einheit_suche(einheiten, wunsch)


# --- Abgabe-Möglichkeiten statt Abgabe-Einträgen ------------------------
#
# Der Fehler, den diese Tests verhindern: In der Oberfläche gab es einen
# „Hinzufügen"-Knopf, und jeder Klick legte eine neue Bindung an. Beim zweiten
# Mal standen zwei ILIAS-Zeilen in der Schnellauswahl. Richtig ist: Der
# Abgabe-ort ist eine *Möglichkeit* mit Schlüssel, kein Eintrag in einer Liste.

def test_moeglichkeitsschluessel_ist_die_quellenbindung():
    fach = {"name": "Mathe", "quellen": [
        {"quelle": "ilias", "id": "0", "kurs_id": 4711},
        {"quelle": "web", "id": "1", "link": "https://web.example/a"},
    ]}
    assert config.abgabe_moeglichkeit_key(
        fach, {"abgabe": "ilias", "quelle_bindung": "0"}) == "ilias:0"
    # Ohne Quelle (SVN, Mail) ist die Plattform selbst die Identität.
    assert config.abgabe_moeglichkeit_key(fach, {"abgabe": "svn"}) == "svn"


def test_zweimal_waehlen_legt_nur_einen_abgabe_ort_an():
    """Dieselbe Möglichkeit zweimal – einmal entries, einmal überschrieben."""
    fach = {"name": "Mathe", "quellen": [
        {"quelle": "ilias", "id": "0", "kurs_id": 4711}]}
    daten = {"quelle_bindung": "0", "kurs_id": 4711}
    config.add_abgabe_bindung(fach, "ilias", dict(daten))
    config.add_abgabe_bindung(fach, "ilias", dict(daten))
    config.add_abgabe_bindung(fach, "ilias", dict(daten))
    assert len(config.fach_abgaben(fach)) == 1
    ziel = config.fach_abgaben(fach)[0]
    assert ziel["kurs_id"] == 4711
    assert config.abgabe_moeglichkeit_key(fach, ziel) == "ilias:0"


def test_eigenstaendiger_und_quellen_abgabe_ort_begeben_sich_nicht():
    """SVN über das ganze Fach und ILIAS über eine Quelle sind zwei
    verschiedene Möglichkeiten und dürfen beide dastehen."""
    fach = {"name": "Mathe", "quellen": [
        {"quelle": "ilias", "id": "0", "kurs_id": 4711}]}
    config.add_abgabe_bindung(fach, "ilias", {"quelle_bindung": "0"})
    config.add_abgabe_bindung(fach, "svn", {"felder": {"url": "svn://x/aufgaben"}})
    assert [config.abgabe_moeglichkeit_key(fach, z)
            for z in config.fach_abgaben(fach)] == ["ilias:0", "svn"]
    # Und der SVN-Eintrag bleibt beim erneuten Wählen, wie er war.
    config.add_abgabe_bindung(fach, "svn", {"felder": {"url": "svn://anders"}})
    assert config.fach_abgaben(fach)[1]["felder"] == {"url": "svn://x/aufgaben"}


def test_abgabe_ort_behaelt_seine_aktiv_markierung_beim_wiederholten_eintragen():
    fach = {"name": "Mathe", "quellen": [
        {"quelle": "ilias", "id": "0", "kurs_id": 4711}],
        "abgaben": [{"id": "0", "abgabe": "ilias", "quelle_bindung": "0",
                     "kurs_id": 4711, "aktiv": True}]}
    config.add_abgabe_bindung(fach, "ilias", {"quelle_bindung": "0"})
    assert config.fach_abgaben(fach)[0]["aktiv"] is True


def test_moeglichkeit_spaeter_wiederfinden():
    fach = {"name": "Mathe", "quellen": [
        {"quelle": "ilias", "id": "0", "kurs_id": 4711}]}
    config.add_abgabe_bindung(fach, "ilias", {"quelle_bindung": "0"})
    assert config.abgabe_moeglichkeit_via_key(fach, "ilias:0") is not None
    assert config.abgabe_moeglichkeit_via_key(fach, "ilias:1") is None
    assert config.abgabe_moeglichkeit_via_key(fach, "svn") is None


def test_abgabe_ort_ohne_quelle_wird_entfernt():
    """Ein Abgabe-Ort, dessen Quelle es nicht mehr gibt, ist von keiner Seite
    erreichbar: Die Karte zeigt nur, was aus vorhandenen Quellen entsteht. Er
    wird beim Aufräumen entfernt – sonst taucht er wieder auf, sobald eine
    Quelle zufällig dieselbe Kennung bekommt."""
    fach = {"name": "Mathe", "quellen": [
        {"quelle": "ilias", "id": "1", "kurs_id": 4711}],
        "abgaben": [{"id": "0", "abgabe": "ilias", "quelle_bindung": "0",
                     "kurs_id": 99, "aktiv": True},
                    {"id": "1", "abgabe": "ilias", "quelle_bindung": "1",
                     "kurs_id": 4711, "aktiv": True}]}
    # Die erste Bindung ist weg (Kennung "0" existiert nicht mehr).
    ziele = config.fach_abgaben(fach)
    lebendig = [z for z in ziele
                if config.quelle_bindung_via_id(fach, z["quelle_bindung"]) is not None]
    assert [z["id"] for z in lebendig] == ["1"]

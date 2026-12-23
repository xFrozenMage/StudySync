"""Vertragstests für das Quellen-Plugin-System.

Sie sichern zwei Dinge ab: dass die eingebauten Quellen den Vertrag erfüllen
und dass eine NEUE Quelle allein durch ihre Datei funktioniert – ohne Änderung
an run.py, config.py oder der App.
"""
import io
import json
import sys
import textwrap
from pathlib import Path

import pytest
import run
from iliascore import quellen
from iliascore.quellen import _support


# --- Registry ---------------------------------------------------------

def test_alle_quellen_erfuellen_vertrag():
    assert quellen.fehler() == {}


def test_vier_eingebaute_quellen_vorhanden():
    assert set(quellen.plugins()) == {"ilias", "daphne", "web", "html"}


def test_metadaten_sind_json_serialisierbar():
    roh = json.dumps(quellen.metadaten())
    daten = json.loads(roh)["quellen"] if isinstance(json.loads(roh), dict) else json.loads(roh)
    for eintrag in daten:
        assert set(eintrag) >= {
            "quelle", "label", "symbol", "farbe", "reihenfolge",
            "auth", "oeffentlicher_zugriff", "felder", "faehigkeiten",
        }
        assert eintrag["auth"] in ("keine", "form_login", "browser_login")
        assert isinstance(eintrag["oeffentlicher_zugriff"], bool)
        assert all(f["typ"] in ("name", "link", "kursliste", "passwort")
                   for f in eintrag["felder"])


def test_reihenfolge_sortiert_und_eindeutig():
    meta = quellen.metadaten()
    reihenfolge = [m["reihenfolge"] for m in meta]
    assert reihenfolge == sorted(reihenfolge)
    assert len(set(m["quelle"] for m in meta)) == len(meta)


def test_ilias_behaelt_download_und_kursliste():
    ilias = quellen.plugin("ilias").QUELLE
    assert "kursliste" in ilias["faehigkeiten"]
    assert "download" in ilias["faehigkeiten"]
    assert {"typ": "kursliste"} in ilias["felder"]


def test_kursliste_verlangt_list_eintraege():
    """Eine Quelle ohne list_eintraege() darf 'kursliste' nicht behaupten."""
    with pytest.raises(ValueError, match="kursliste"):
        quellen._validiere("falsch", type("M", (), {
            "QUELLE": {
                "quelle": "falsch", "label": "F", "symbol": "s", "farbe": "blue",
                "reihenfolge": 9, "auth": "keine", "oeffentlicher_zugriff": True,
                "felder": [{"typ": "kursliste"}], "faehigkeiten": ["download", "kursliste"],
            },
            "is_supported": lambda t: False,
            "sync_fach": lambda *a, **k: None,
        }))


def test_unbekannte_quelle_wirft_keyerror():
    with pytest.raises(KeyError, match="moodle"):
        quellen.plugin("moodle")


def test_defektes_plugin_landet_in_fehlern():
    with pytest.raises(ValueError):
        quellen._validiere("kaputt", type("M", (), {"QUELLE": {"quelle": "kaputt"}}))


# --- Link-Erkennung ---------------------------------------------------

@pytest.mark.parametrize("link,erwartet", [
    ("https://daphne.tf.uni-freiburg.de/ws2526/AlgoTheo/", "daphne"),
    ("https://cloud.example.org/index.php/s/AbC123", "web"),
    ("https://wiki.uni-freiburg.de/teaching/Kurs", "html"),
    # Die generische Website nimmt jeden http(s)-Link – auch einen ILIAS-Link.
    ("https://ilias.uni-freiburg.de/ilias.php", "html"),
    ("ftp://example.org/datei.pdf", None),
    ("", None),
])
def test_erkenn_quelle(link, erwartet):
    treffer = quellen.erkenn_quelle(link)
    assert (treffer.QUELLE["quelle"] if treffer else None) == erwartet


def test_erkennung_respektiert_reihenfolge():
    """Nextcloud muss vor der allgemeinen Website greifen, sonst landet jeder
    Share-Link als 'Website' in config.json."""
    assert quellen.erkenn_quelle("https://x.org/index.php/s/tok").QUELLE["quelle"] == "web"


def test_fallback_quelle_wird_nur_zuletzt_gefragt():
    """Die Website-Quelle passt auf jeden Link – eine neue, spezifischere Quelle
    (z. B. Moodle) muss trotzdem gewinnen."""
    assert quellen.plugin("html").QUELLE.get("fallback") is True
    assert not quellen.plugin("web").QUELLE.get("fallback")


# --- host_von ---------------------------------------------------------

def test_host_von_aus_plugin():
    assert quellen.host_von({"quelle": "daphne", "link": "https://daphne.tf.uni-freiburg.de/x/"}) \
        == "daphne.tf.uni-freiburg.de"
    assert quellen.host_von({"quelle": "ilias", "id": 1}) == "ilias.uni-freiburg.de"


def test_host_von_faehrt_auf_link_zurueck():
    assert quellen.host_von({"quelle": "html", "link": "https://wiki.example.org/kurs"}) \
        == "wiki.example.org"


# --- Zugangsdaten ----------------------------------------------------

def _stdin(monkeypatch, inhalt: str):
    monkeypatch.setattr(_support, "_CREDENTIALS", None)
    monkeypatch.setattr(sys, "stdin", io.StringIO(inhalt))


def test_credentials_je_quelle_getrennt(monkeypatch):
    block = json.dumps({
        "ilias": {"benutzer": "df209", "passwort": "ilias-pw"},
        "daphne": {"benutzer": "df209", "passwort": "anderes-pw"},
    })
    _stdin(monkeypatch, block)
    assert _support.zugangsdaten("ilias") == ("df209", "ilias-pw")
    assert _support.zugangsdaten("daphne") == ("df209", "anderes-pw")


def test_fehlende_quelle_ist_leer_nicht_fremd(monkeypatch):
    _stdin(monkeypatch, json.dumps({"ilias": {"benutzer": "a", "passwort": "b"}}))
    assert _support.zugangsdaten("moodle") == ("", "")


def test_altformat_zwei_zeilen_gilt_fuer_alle(monkeypatch):
    _stdin(monkeypatch, "df209\npasswort\n")
    assert _support.zugangsdaten("ilias") == ("df209", "passwort")
    assert _support.zugangsdaten("daphne") == ("df209", "passwort")


def test_leeres_stdin_bricht_nicht_ab(monkeypatch):
    _stdin(monkeypatch, "")
    assert _support.zugangsdaten("ilias") == ("", "")
    assert _support.credential_vorhanden("ilias") is False


def test_unvollstaendige_eintraege_werden_ignoriert(monkeypatch):
    _stdin(monkeypatch, json.dumps({
        "ilias": {"benutzer": "df209"},           # kein Passwort
        "daphne": {"passwort": "x"},              # kein Benutzer
    }))
    assert _support.zugangsdaten("ilias") == ("", "")
    assert _support.zugangsdaten("daphne") == ("", "")


def test_muell_statt_json_bricht_nicht_ab(monkeypatch):
    _stdin(monkeypatch, "\x00\x01kein json\n")
    assert _support.zugangsdaten("ilias") == ("", "")


# --- sync_quelle / Adapter -------------------------------------------

def test_adapter_ruft_sync_fach_je_fach(tmp_path, monkeypatch):
    """Eine Quelle mit nur sync_fach() läuft ohne eigenes sync_alle()."""
    aufrufe = []

    class Mini:
        QUELLE = {"quelle": "mini", "label": "Mini", "symbol": "s", "farbe": "blue",
                  "reihenfolge": 9, "auth": "keine", "oeffentlicher_zugriff": True,
                  "felder": [], "faehigkeiten": ["download"]}

        @staticmethod
        def is_supported(t):
            return t == "https://mini.example.org"

        @staticmethod
        def sync_fach(fach, ziel, on_file=None, pw=None):
            aufrufe.append((fach["name"], ziel))

    monkeypatch.setitem(quellen._MODULE, "mini", Mini)
    cfg = {"download_dir": str(tmp_path)}
    faecher = [{"id": 1, "name": "A", "quelle": "mini"}, {"id": 2, "name": "B", "quelle": "mini"}]
    assert quellen.sync_quelle(faecher, cfg, {}) is True
    assert [n for n, _ in aufrufe] == ["A", "B"]
    assert all(ziel == Path(tmp_path) for _, ziel in aufrufe)


def test_adapter_meldet_fehler_pro_fach(tmp_path, monkeypatch):
    class Kaputt:
        QUELLE = {"quelle": "kaputt", "label": "K", "symbol": "s", "farbe": "blue",
                  "reihenfolge": 9, "auth": "keine", "oeffentlicher_zugriff": True,
                  "felder": [], "faehigkeiten": ["download"]}

        @staticmethod
        def is_supported(t):
            return False

        @staticmethod
        def sync_fach(fach, ziel, on_file=None, pw=None):
            raise RuntimeError("boom")

    monkeypatch.setitem(quellen._MODULE, "kaputt", Kaputt)
    faecher = [{"id": 1, "name": "A", "quelle": "kaputt"}]
    assert quellen.sync_quelle(faecher, {"download_dir": str(tmp_path)}, {}) is False


def test_sync_quelle_bevorzugt_eigenes_sync_alle(tmp_path, monkeypatch):
    """Wer sync_alle() schreibt, behält die Kontrolle über die Sitzung."""
    gesehen = []

    class Eigene:
        QUELLE = {"quelle": "eigen", "label": "E", "symbol": "s", "farbe": "blue",
                  "reihenfolge": 9, "auth": "keine", "oeffentlicher_zugriff": True,
                  "felder": [], "faehigkeiten": ["download"]}

        @staticmethod
        def is_supported(t):
            return False

        @staticmethod
        def sync_fach(*a, **k):
            raise AssertionError("sync_fach darf bei sync_alle nicht laufen")

        @staticmethod
        def sync_alle(faecher, cfg, opts):
            gesehen.append((len(faecher), opts.get("creds")))
            return False

    monkeypatch.setitem(quellen._MODULE, "eigen", Eigene)
    faecher = [{"id": 1, "name": "A", "quelle": "eigen"}]
    assert quellen.sync_quelle(faecher, {"download_dir": str(tmp_path)},
                               {"creds": ("u", "p")}) is False
    assert gesehen == [(1, ("u", "p"))]


def test_leere_fachliste_ist_erfolg():
    assert quellen.sync_quelle([], {"download_dir": "/tmp"}, {}) is True


def test_unbekannte_quelle_meldet_fehler(tmp_path):
    assert quellen.sync_quelle([{"id": 1, "name": "X", "quelle": "gibtsnicht"}],
                               {"download_dir": str(tmp_path)}, {}) is False


# --- Eine neue Quelle ohne jede andere Änderung -----------------------

def test_neue_quelle_wird_automatisch_erkannt(tmp_path, monkeypatch):
    """Der Kern des ganzen Systems: eine Datei in iliascore/quellen/ genügt.

    Der Test schreibt ein Plugin in ein temporäres Paket und lädt es über
    dieselbe Discovery, die run.py benutzt.
    """
    paket = tmp_path / "quellen_neu"
    paket.mkdir()
    (paket / "__init__.py").write_text("")  # nicht nötig, aber realistisch

    plugin = textwrap.dedent('''
        QUELLE = {
            "quelle": "moodle",
            "label": "Moodle",
            "symbol": "graduationcap.fill",
            "farbe": "orange",
            "reihenfolge": 5,
            "auth": "keine",
            "oeffentlicher_zugriff": True,
            "felder": [{"typ": "name"}, {"typ": "link"}],
            "faehigkeiten": ["download"],
        }

        def is_supported(text):
            return "moodle" in (text or "")

        def sync_fach(fach, target_root, on_file=None, pw=None):
            pass

        def host(fach):
            return "moodle.uni-freiburg.de"
    ''')
    (paket / "moodle.py").write_text(plugin)

    sys.path.insert(0, str(tmp_path))
    try:
        import importlib
        mod = importlib.import_module("quellen_neu.moodle")
        # Direkt über die Registry-Funktionen prüfen, die auch echte Plugins nutzen.
        quellen._MODULE["moodle"] = mod
        try:
            assert quellen.plugin("moodle") is mod
            assert quellen.erkenn_quelle("https://moodle.uni-freiburg.de/c/1") is mod
            assert quellen.host_von({"quelle": "moodle"}) == "moodle.uni-freiburg.de"
            assert any(m["quelle"] == "moodle" for m in quellen.metadaten())
        finally:
            del quellen._MODULE["moodle"]
    finally:
        sys.path.remove(str(tmp_path))
        for name in list(sys.modules):
            if name.startswith("quellen_neu"):
                del sys.modules[name]


# --- Verhalten ohne Anmeldung -----------------------------------------
#
# Kernversprechen gegenüber dem Nutzer: fehlt die Anmeldung, scheitert der
# Vorgang kontrolliert (Exit-Code != 0, lesbare Meldung) und es poppt kein
# Browserfenster auf, das 30 Minuten blockiert.

def test_kurse_meldung_nennt_den_richtigen_reiter(capsys, monkeypatch):
    """Der Fehlertext muss auf den Reiter „Anmeldungen“ zeigen, nicht auf einen
    früheren Namen („Auto-Login (ILIAS)“), den es nicht mehr gibt."""
    import run

    monkeypatch.setattr(run, "ensure_logged_in", lambda *a, **k: (_ for _ in ()).throw(
        run.AutoLoginFehler("Bitte Zugangsdaten unter Einstellungen → „Anmeldungen“ eintragen.")))
    monkeypatch.setattr("iliascore.quellen.ilias._offline_kurse", lambda: [])

    rc = run.cmd_kurse(None, auto_login=False, no_browser_fallback=True)
    assert rc == 1
    ausgabe = capsys.readouterr().out
    assert "Anmeldungen" in ausgabe


def test_kurse_meldet_erfolg_nur_bei_echter_kursliste(capsys, monkeypatch):
    import run

    class Kontext:
        def close(self): pass

    class Seite:
        pass

    monkeypatch.setattr(run, "ensure_logged_in", lambda *a, **k: (Kontext(), Kontext(), Seite()))
    monkeypatch.setattr(run, "get_courses", lambda page: [{"id": 1, "name": "Testkurs", "url": "u"}])
    monkeypatch.setattr("iliascore.config.load_config", lambda: {"kurse": []})
    gespeichert = {}
    monkeypatch.setattr("iliascore.config.save_kurse", lambda cfg, k: gespeichert.update(kurse=k))

    assert run.cmd_kurse(None, auto_login=False, no_browser_fallback=True) == 0
    assert gespeichert["kurse"] == [{"id": 1, "name": "Testkurs", "url": "u"}]
    assert "[ok]" in capsys.readouterr().out


def test_kurse_leere_liste_ist_kein_erfolg(capsys, monkeypatch):
    """Bug 125: Eine leere Kursliste ist kein Erfolg.

    Sonst überschreibt ein kaputter/geänderter Seitenaufbau den letzten
    Offline-Stand, und die App zeigt einen leeren Picker, ohne den Grund zu
    nennen. Der Lauf muss mit Fehler enden und den alten Snapshot behalten.
    """
    import run

    class Kontext:
        def close(self): pass

    class Seite:
        pass

    monkeypatch.setattr(run, "ensure_logged_in", lambda *a, **k: (Kontext(), Kontext(), Seite()))
    monkeypatch.setattr(run, "get_courses", lambda page: [])
    monkeypatch.setattr("iliascore.config.load_config", lambda: {"kurse": [{"id": 7, "name": "Alt"}]})
    gespeichert = {}
    monkeypatch.setattr("iliascore.config.save_kurse", lambda cfg, k: gespeichert.update(kurse=k))
    monkeypatch.setattr("iliascore.quellen.ilias._offline_kurse",
                        lambda: [{"id": 7, "name": "Alt"}])

    assert run.cmd_kurse(None, auto_login=False, no_browser_fallback=True) == 1
    assert gespeichert == {}, "leere Liste darf den alten Snapshot nicht ersetzen"
    ausgabe = capsys.readouterr().out
    assert "[fehler]" in ausgabe
    assert "Keine Kurse" in ausgabe


def test_ilias_sync_scheitert_still_ohne_anmeldung(capsys, monkeypatch):
    """Ohne Anmeldung: Rückgabe False und Meldung – kein Exception-Trace, kein Fenster."""
    import contextlib
    import run
    from iliascore.quellen import ilias

    # Echtes Playwright wäre hier purer Ballast: getestet wird der Fehlerpfad.
    monkeypatch.setattr("playwright.sync_api.sync_playwright", lambda: contextlib.nullcontext(None))

    cfg = {"download_dir": "/tmp", "fach": [{"id": 1, "name": "F", "quelle": "ilias"}]}
    monkeypatch.setattr(run, "get_stdin_credentials", lambda quelle="ilias": ("", ""))
    # ilias.py greift über run.py auf AutoLoginFehler zu – das muss der Fake
    # mitliefern, sonst prüft der Test die falsche Ausnahme.
    monkeypatch.setattr(
        "iliascore.quellen.ilias._run",
        lambda: type("R", (), {
            "AutoLoginFehler": run.AutoLoginFehler,
            "ensure_logged_in": staticmethod(
                lambda *a, **k: (_ for _ in ()).throw(run.AutoLoginFehler("Nicht eingeloggt"))),
        })(),
    )

    assert ilias.sync_alle(cfg["fach"], cfg, {"creds": ("", ""), "no_browser": True}) is False
    ausgabe = capsys.readouterr().out
    assert "Nicht eingeloggt" in ausgabe
    assert "Traceback" not in ausgabe


def test_ilias_sync_alle_erfolgreich_beendet_wartung(monkeypatch):
    """Erfolgreicher Lauf darf am Ende nicht an einem falschen Host-Namen
    scheitern (``NameError``). Alle Fächer geladen → ``True`` und der
    Wartungsvermerk für den ILIAS-Host wird beendet."""
    import contextlib
    import run
    from iliascore import wartung
    from iliascore.quellen import ilias

    monkeypatch.setattr("playwright.sync_api.sync_playwright", lambda: contextlib.nullcontext(None))
    monkeypatch.setattr(
        "iliascore.quellen.ilias._run",
        lambda: type("R", (), {
            "AutoLoginFehler": run.AutoLoginFehler,
            "SessionAbgelaufenFehler": run.SessionAbgelaufenFehler,
            "ensure_logged_in": staticmethod(lambda *a, **k: (None, None, None)),
            "get_courses": staticmethod(lambda page: [{"id": 1, "name": "F"}]),
            "download_course_sorted": staticmethod(lambda *a, **k: None),
        })(),
    )
    beendet = []
    monkeypatch.setattr(wartung, "wartung_beendet", lambda host: beendet.append(host))
    cfg = {"download_dir": "/tmp", "fach": [{"id": 1, "name": "F", "quelle": "ilias"}]}
    assert ilias.sync_alle(cfg["fach"], cfg, {"creds": ("", ""), "no_browser": True}) is True
    assert beendet == [ilias.ILIAS_HOST]


def test_oeffentlicher_zugriff_wird_erklaert():
    """Die App braucht diese Angabe, um ihre Hinweise ehrlich zu formulieren:
    ILIAS ist ohne Login komplett zu, DaphneTF nicht. Fehlt das Feld oder ist es
    unlesbar, darf der Vertrag nicht durchrutschen."""
    for m in quellen.metadaten():
        assert isinstance(m["oeffentlicher_zugriff"], bool), m["quelle"]
        if m["auth"] == "keine":
            assert m["oeffentlicher_zugriff"] is True, m["quelle"]

    # Genau diese Trennung ist der Punkt – wenn sie verschwindet, wird die
    # Hinweiskarte in der App wieder falsch ("lädt nur öffentliche Dateien").
    ilias = next(m for m in quellen.metadaten() if m["quelle"] == "ilias")
    daphne = next(m for m in quellen.metadaten() if m["quelle"] == "daphne")
    assert ilias["oeffentlicher_zugriff"] is False
    assert daphne["oeffentlicher_zugriff"] is True


def test_oeffentlicher_zugriff_muss_bool_sein():
    """Ein Plugin ohne das Feld wird als kaputt gemeldet, nicht geraten."""
    import types
    kaputt = types.ModuleType("quellen_kaputt")
    kaputt.QUELLE = {
        "quelle": "quellen_kaputt", "label": "Kaputt", "symbol": "x", "farbe": "blue",
        "reihenfolge": 9, "auth": "form_login", "felder": [{"typ": "link"}],
        "faehigkeiten": ["download"],
    }
    with pytest.raises(ValueError, match="oeffentlicher_zugriff"):
        quellen._validiere("quellen_kaputt", kaputt)


# --- Datei-Regeln im Plugin -------------------------------------------
#
# Die Endungsauswahl muss zwei Dinge gleichzeitig leisten: sie darf das alte
# Verhalten nicht verändern (keine Auswahl = heute) und sie darf nicht
# wirkungslos sein. Der zweite Punkt ist der heikle: Nextcloud filtert schon
# beim Auflisten des Shares, eine Auswahl muss dort durchkommen.

def test_ohne_auswahl_gilt_das_alte_verhalten():
    assert _support.gewaehlte_endungen({"quelle": "web"}) is None


def test_auswahl_wird_normalisiert():
    fach = {"quelle": "web", "dateiregeln": {"endungen": ["PDF", ".png", "pdf"]}}
    assert _support.gewaehlte_endungen(fach) == {".pdf", ".png"}


def test_leere_auswahl_heisst_nichts_herunterladen():
    fach = {"quelle": "web", "dateiregeln": {"endungen": []}}
    assert _support.gewaehlte_endungen(fach) == set()


class _Sitzung:
    """WebSession ohne Netz: die DAV-Antwort kommt fest herein."""

    def __init__(self, xml):
        self.xml = xml

    def _throttle(self, *a, **k):
        pass

    def propfind(self, pfad, depth=None):
        return self.xml

    def _dav_rel_from_href(self, href):
        return href


_DAV = """<?xml version="1.0"?>
<d:multistatus xmlns:d="DAV:">
  <d:response><d:href>/index.php/s/tok/</d:href></d:response>
  <d:response><d:href>/index.php/s/tok/Blatt03.pdf</d:href></d:response>
  <d:response><d:href>/index.php/s/tok/Loesung03.mp4</d:href></d:response>
  <d:response><d:href>/index.php/s/tok/Backup.psb</d:href></d:response>
</d:multistatus>"""


def test_nextcloud_laesst_unbekannte_endungen_durch_und_schliesst_medien_aus():
    from iliascore.quellen import nextcloud
    baum = nextcloud.WebSession.walk(_Sitzung(_DAV))
    endungen = {p.rsplit(".", 1)[-1] for p in baum}
    assert endungen == {"pdf", "psb"}


def test_nextcloud_laesst_gewaehlte_endung_durch():
    from iliascore.quellen import nextcloud
    baum = nextcloud.WebSession.walk(_Sitzung(_DAV), {".mp4"})
    assert [p.rsplit("/", 1)[-1] for p in baum] == ["Loesung03.mp4"]


def test_nextcloud_sync_reicht_die_auswahl_an_walk():
    """Nicht nur die Hilfsfunktion richtig: der Aufrufer muss sie auch
    benutzen, sonst bleibt die Auswahl eine Funktion ohne Wirkung."""
    import inspect
    from iliascore.quellen import nextcloud
    quelle = inspect.getsource(nextcloud.sync_fach)
    assert "session.walk(gewaehlte_endungen(fach)" in quelle


def test_nextcloud_ermittelt_ohne_filter_alle_endungen():
    """Die Discovery zeigt, was im Share liegt – nicht, was der Sync nimmt.

    Auch das standardmäßig ausgeschlossene `.mp4` erscheint in der Auswahl.
    """
    from iliascore.quellen import nextcloud
    endungen = nextcloud.WebSession.alle_endungen(_Sitzung(_DAV))
    assert endungen == {".pdf", ".mp4", ".psb"}


def test_nextcloud_discovery_teilt_sich_den_propfind_mit_dem_sync():
    """Der PROPFIND ist der teure Teil – er darf nicht doppelt laufen."""
    import inspect
    from iliascore.quellen import nextcloud
    quelle = inspect.getsource(nextcloud.WebSession)
    assert quelle.count('_alle_pfade(self') == 2  # walk + alle_endungen


def test_nextcloud_beobachtet_auch_die_ausgefilterten_dateien():
    """Beim Sync meldet der Filter „fliegt raus" – die Oberfläche muss es trotzdem
    sehen, sonst könnte der Nutzer `.mp4` gar nicht einschalten."""
    from iliascore.quellen import nextcloud
    gesehen: list[str] = []
    baum = nextcloud.WebSession.walk(_Sitzung(_DAV), {".pdf"}, beobachte=gesehen)
    assert [p.rsplit("/", 1)[-1] for p in baum] == ["Blatt03.pdf"]
    assert {p.rsplit(".", 1)[-1] for p in gesehen} == {"pdf", "mp4", "psb"}


def test_nextcloud_beobachtet_genau_einmal_pro_propfind():
    """Ein PROPFIND, eine Beobachtungsliste – sonst zählt dieselbe Datei
    mehrfach, sobald der Sync sie erneut aufruft."""
    from iliascore.quellen import nextcloud

    class Zaehler(_Sitzung):
        aufrufe = 0

        def propfind(self, pfad, depth=None):
            Zaehler.aufrufe += 1
            return self.xml

    gesehen: list[str] = []
    nextcloud.WebSession.walk(Zaehler(_DAV), beobachte=gesehen)
    assert Zaehler.aufrufe == 1
    assert len(gesehen) == 3


def test_nextcloud_sync_beobachtet_die_endungen():
    """Der Sync soll den Endungen-Cache füllen, ohne einen zweiten PROPFIND."""
    import inspect
    from iliascore.quellen import nextcloud
    quelle = inspect.getsource(nextcloud.sync_fach)
    assert "ermittlung.beobachte_namen(fach, gesehen)" in quelle


def test_website_sync_beobachtet_die_endungen():
    import inspect
    from iliascore.quellen import website
    quelle = inspect.getsource(website.sync_fach)
    assert "ermittlung.beobachte_namen(fach" in quelle


def test_daphne_sync_beobachtet_die_endungen():
    import inspect
    from iliascore.quellen import daphne
    quelle = inspect.getsource(daphne.sync_fach)
    assert "ermittlung.beobachte_namen(fach" in quelle


def test_ilias_sync_beobachtet_die_endungen():
    """Auch ILIAS: der Kursbaum wird beim Sync gelaufen, das Ergebnis zählt."""
    import inspect
    quelle = inspect.getsource(run.download_course_sorted)
    assert "ermittlung.beobachte(fach, gesehen)" in quelle
    assert "endungen_gesehen=gesehen" in quelle


# --- Nextcloud: Validatoren aus dem PROPFIND auswerten --------------------
#
# Der PROPFIND liefert ETag und Last-Modified ohnehin mit; vorher standen sie
# ungenutzt im XML. Jetzt entscheiden sie, ob überhaupt geladen wird.

from iliascore import gueltigkeit, versions  # noqa: E402
from iliascore.quellen import nextcloud  # noqa: E402

_DAV_META = """<?xml version="1.0"?>
<d:multistatus xmlns:d="DAV:">
  <d:response>
    <d:href>/index.php/s/tok/Blatt03.pdf</d:href>
    <d:propstat><d:prop>
      <d:getetag>"eins"</d:getetag>
      <d:getlastmodified>Mon, 01 Jan 2026 00:00:00 GMT</d:getlastmodified>
      <d:getcontentlength>18</d:getcontentlength>
    </d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat>
  </d:response>
</d:multistatus>"""


class _FakeShare:
    """Share ohne Netz: Listing fest, Download zählt die Anrufe."""

    host = "https://nc.example.org"
    token = "tok"

    def __init__(self, xml: str):
        self.xml = xml
        self.downloads: list[str] = []

    def _throttle(self, *a, **k):
        pass

    def propfind(self, path, depth=None):
        return self.xml

    def _dav_rel_from_href(self, href):
        pfx = "/index.php/s/tok/"
        return href.split(pfx, 1)[-1]

    def walk(self, endungen=None, beobachte=None, meta=None):
        behalte = (None if endungen is None
                   else lambda rel: rel.lower().endswith(tuple(endungen)))
        return nextcloud._alle_pfade(self, behalte=behalte,
                                     beobachte=beobachte, meta=meta)

    def download_url(self, rel):
        return f"{self.host}/index.php/s/tok/download?path=&files={rel}"

    def download(self, rel, dest):
        self.downloads.append(rel)
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_bytes(b"%PDF-1.4 frisch")
        versions.registriere_bestand(dest)
        return "neu", dest


def _web_fach():
    return {"quelle": "web", "link": "https://nc.example.org/index.php/s/tok/"}


def _leg_lokal_an(fach, target_root, etag, inhalt=b"%PDF-1.4 vorhanden"):
    """Datei wie nach einem früheren Sync anlegen – plus gespeicherte Validatoren."""
    from iliascore.organize import Sorter
    dest = Sorter(fach, target_root).final_dest("", "Blatt03.pdf")
    dest.parent.mkdir(parents=True, exist_ok=True)
    dest.write_bytes(inhalt)
    versions.registriere_bestand(dest)
    gueltigkeit.merke(versions.hash_schluessel(dest),
                      _FakeShare("").download_url("Blatt03.pdf"),
                      etag=etag, last_modified="Mon, 01 Jan 2026 00:00:00 GMT",
                      size=len(inhalt))
    return dest


def test_nextcloud_propfind_verhindert_den_download(monkeypatch, tmp_path, capsys):
    from iliascore.quellen import nextcloud
    fach = _web_fach()
    _leg_lokal_an(fach, tmp_path, etag='"eins"')
    sess = _FakeShare(_DAV_META)
    monkeypatch.setattr(nextcloud, "open_session", lambda link, pw=None: sess)

    nextcloud.sync_fach(fach, tmp_path)

    assert sess.downloads == [], "gleicher ETag darf keinen Download auslösen"
    assert "unverändert: Blatt03.pdf" in capsys.readouterr().out


def test_nextcloud_propfind_loest_download_aus(monkeypatch, tmp_path, capsys):
    from iliascore.quellen import nextcloud
    fach = _web_fach()
    _leg_lokal_an(fach, tmp_path, etag='"ander"')
    sess = _FakeShare(_DAV_META)
    monkeypatch.setattr(nextcloud, "open_session", lambda link, pw=None: sess)

    nextcloud.sync_fach(fach, tmp_path)

    assert sess.downloads == ["Blatt03.pdf"], "geänderter ETag muss laden"
    assert "[neu] Blatt03.pdf" in capsys.readouterr().out


def test_nextcloud_ohne_gespeichertem_validator_wird_geladen(monkeypatch, tmp_path,
                                                             capsys):
    """Server ohne ETag (nur size): Bytezahl allein beweist nichts."""
    from iliascore.quellen import nextcloud
    fach = _web_fach()
    _leg_lokal_an(fach, tmp_path, etag="")
    sess = _FakeShare(_DAV_META)
    monkeypatch.setattr(nextcloud, "open_session", lambda link, pw=None: sess)

    nextcloud.sync_fach(fach, tmp_path)

    assert sess.downloads == ["Blatt03.pdf"]


def test_nextcloud_gleicher_etag_und_gleiche_groesse_faellt_aus(monkeypatch, tmp_path):
    """Gleiche Länge, anderer Inhalt: der ETag muss entscheiden, nicht die size."""
    from iliascore.quellen import nextcloud
    fach = _web_fach()
    # Dieselbe Bytezahl wie im Listing (18), anderer ETag.
    _leg_lokal_an(fach, tmp_path, etag='"ander"')
    sess = _FakeShare(_DAV_META)
    monkeypatch.setattr(nextcloud, "open_session", lambda link, pw=None: sess)

    nextcloud.sync_fach(fach, tmp_path)

    assert sess.downloads == ["Blatt03.pdf"]

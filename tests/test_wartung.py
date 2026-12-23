"""Tests für die Wartungserkennung (iliascore.wartung)."""
from __future__ import annotations

import json
from datetime import datetime, timedelta, timezone

import pytest

from iliascore import wartung

JETZT = datetime(2026, 12, 21, 14, 20, tzinfo=timezone(timedelta(hours=1)))
HOST = "ilias.uni-freiburg.de"


def _html(titel: str, text: str) -> str:
    return (f"<!doctype html><html><head><title>{titel}</title></head>"
            f"<body>{text}</body></html>")


def test_screenshot_seite_wird_erkannt_und_ende_gelesen():
    html = _html(
        "ILIAS Verfügbarkeit / ILIAS availability / ILIAS disponibilité",
        """<div>Liebe ILIAS-Nutzer*innen,</div>
           <p>Es findet ein ILIAS-Sicherheitsupdate von 14:00 bis ca. 15:00 Uhr statt.
              In dieser Zeit ist ILIAS nicht verfügbar</p>
           <p>Nous sommes actuellement en train de mettre à jour nos systèmes pour vous.</p>
           <p>If you have any questions, please do not hesitate to get in touch.</p>""",
    )
    befund = wartung.befund_aus_html(
        html, HOST, status=200, content_type="text/html; charset=utf-8",
        url="https://ilias.uni-freiburg.de/", jetzt=JETZT)
    assert befund is not None
    assert befund.host == HOST
    # Ende 15:00 + kleiner Puffer, damit der erste Versuch nicht sofort wieder
    # in die Wartung läuft.
    assert befund.bis == datetime(2026, 12, 21, 15, 2, tzinfo=JETZT.tzinfo)
    assert "Sicherheitsupdate" in befund.grund
    assert "15:00" in befund.grund


def test_status_503_allein_reicht():
    befund = wartung.befund_aus_html(
        "<html><body>Please wait</body></html>", HOST, status=503,
        content_type="text/html", jetzt=JETZT)
    assert befund is not None
    assert befund.bis == JETZT + wartung.STANDARD_DUER
    assert "503" in befund.grund


def test_franzoesische_und_englische_wartungsseite():
    fr = _html("Maintenance en cours",
               "<p>Une maintenance est en cours. Le service est temporairement indisponible. "
               "Merci de réessayer plus tard.</p>")
    en = _html("Scheduled maintenance",
               "<p>We are currently updating our systems. The service is temporarily "
               "unavailable. Please try again later.</p>")
    assert wartung.befund_aus_html(fr, HOST, status=200, jetzt=JETZT) is not None
    assert wartung.befund_aus_html(en, HOST, status=200, jetzt=JETZT) is not None


def test_deutsche_wartungsseite_ohne_titelmerkmale():
    text = ("Es findet ein Sicherheitsupdate von 14:00 bis 15:00 Uhr statt. "
            "In dieser Zeit ist ILIAS nicht verfügbar.")
    befund = wartung.befund_aus_daten(
        HOST, url="https://ilias.uni-freiburg.de/ilias.php",
        titel="ILIAS", text=text, status=200, min_punkte=2, jetzt=JETZT)
    assert befund is not None
    assert befund.bis == datetime(2026, 12, 21, 15, 2, tzinfo=JETZT.tzinfo)


def test_normale_seite_mit_einzelnen_schlagworten_ist_keine_wartung():
    # Kursseite, die zufällig „Wartung“ oder „Update“ erwähnt: nur eine Gruppe,
    # kein Status 503, keine URL-/Titelmerkmale.
    normal = _html(
        "Mathematik II",
        "<p>Diese Woche: Wartung von Geräten und ein Update der Übungsblätter.</p>",
    )
    assert wartung.befund_aus_html(normal, HOST, status=200, jetzt=JETZT) is None


def test_normale_ilias_login_seite_ist_keine_wartung():
    login = _html(
        "ILIAS",
        '<form name="formlogin" action="login.php"><input name="username">'
        '<input name="password"><button>Anmelden</button></form>',
    )
    assert wartung.befund_aus_html(login, HOST, status=200, jetzt=JETZT) is None


@pytest.mark.parametrize("text, erwartet", [
    ("von 14:00 bis ca. 15:00 Uhr", (14 * 60, 15 * 60)),
    ("von 14:00 Uhr bis 15:00 Uhr", (14 * 60, 15 * 60)),
    ("bis 15:00 Uhr", (None, 15 * 60)),
    ("bis ca. 15 Uhr", (None, 15 * 60)),
    ("de 14h00 à 15h00", (14 * 60, 15 * 60)),
    ("from 14:00 to approx. 15:00", (14 * 60, 15 * 60)),
    ("wieder verfügbar ab 15:30 Uhr", (None, 15 * 60 + 30)),
    ("um 15:00 Uhr wieder verfügbar", (None, 15 * 60)),
    ("keine Uhrzeit genannt", (None, None)),
])
def test_zeiten_werden_aus_verschiedenen_formulierungen_gelesen(text, erwartet):
    assert wartung.zeiten_aus_text(text) == erwartet


def test_ende_ueber_mitternacht():
    jetzt = datetime(2026, 12, 21, 23, 20, tzinfo=JETZT.tzinfo)
    bis = wartung.bis_aus_text("Wartung von 23:00 bis 01:00 Uhr", jetzt=jetzt)
    assert bis == datetime(2026, 12, 22, 1, 2, tzinfo=jetzt.tzinfo)


def test_ende_in_der_vergangenheit_ergibt_keine_angabe():
    # Alte Seite oder falsches Datum: nicht bis morgen blockieren, sondern den
    # Standard-Fallback nehmen.
    assert wartung.bis_aus_text("bis 12:00 Uhr", jetzt=JETZT) is None


def test_zu_weit_in_der_zukunft_wird_ignoriert():
    assert wartung.bis_aus_text("bis 14:00 Uhr am 23.12.2026", jetzt=JETZT) is None


def test_explizites_datum_wird_beachtet():
    jetzt = datetime(2026, 12, 20, 18, 0, tzinfo=JETZT.tzinfo)
    bis = wartung.bis_aus_text(
        "Am 21.12.2026 von 10:00 bis 11:00 Uhr", jetzt=jetzt)
    assert bis == datetime(2026, 12, 21, 11, 2, tzinfo=jetzt.tzinfo)


def test_seite_mit_playwright_attributen():
    class FakePage:
        url = "https://ilias.uni-freiburg.de/verfuegbarkeit"
        def title(self):
            return "ILIAS Verfügbarkeit"
        def evaluate(self, *_args):
            return ("ILIAS Verfügbarkeit\nEs findet ein ILIAS-Sicherheitsupdate "
                    "von 14:00 bis ca. 15:00 Uhr statt. In dieser Zeit ist ILIAS "
                    "nicht verfügbar")

    befund = wartung.befund_aus_seite(
        FakePage(), HOST, status=200, min_punkte=2, jetzt=JETZT)
    assert befund is not None
    assert befund.bis == datetime(2026, 12, 21, 15, 2, tzinfo=JETZT.tzinfo)


def test_rohe_bytes_und_binaerdateien():
    html = _html("ILIAS Verfügbarkeit",
                 "Sicherheitsupdate von 14:00 bis 15:00 Uhr. ILIAS ist nicht verfügbar.")
    assert wartung.befund_aus_html(html.encode(), HOST, status=200,
                                   content_type="text/html", jetzt=JETZT) is not None
    # PDF kann keine Wartungsseite sein.
    assert wartung.befund_aus_html(b"%PDF-1.4 ...", HOST, status=200,
                                   content_type="application/pdf", jetzt=JETZT) is None


def test_melde_wartung_schreibt_datei_und_meldet_einmal(capsys):
    befund = wartung.Wartungsbefund(
        host=HOST, grund="Sicherheitsupdate", bis=JETZT + timedelta(minutes=30),
        erkannt=JETZT)
    wartung.melde_wartung(befund)
    ausgabe = capsys.readouterr().out
    assert "[wartung] ILIAS" not in ausgabe  # Label setzt der Aufrufer
    assert "ilias.uni-freiburg.de ist gerade in Wartung" in ausgabe
    assert "[wartung-json]" in ausgabe
    daten = json.loads(wartung.DATEI.read_text())
    assert daten["hosts"][HOST]["bis"] == befund.bis.isoformat(timespec="seconds")

    # Zweite Meldung desselben Fensters erzeugt keine doppelte Zeile.
    wartung.melde_wartung(befund)
    assert "[wartung-json]" not in capsys.readouterr().out


def test_aktive_wartung_laueft_ab_und_laesst_sich_beenden():
    befund = wartung.Wartungsbefund(
        host=HOST, grund="Wartung", bis=JETZT + timedelta(minutes=10),
        erkannt=JETZT)
    wartung.melde_wartung(befund)

    aktiv = wartung.aktive_wartung(HOST, jetzt=JETZT + timedelta(minutes=5))
    assert aktiv is not None
    assert aktiv.bis == befund.bis
    assert wartung.aktive_wartung(HOST, jetzt=JETZT + timedelta(minutes=11)) is None
    assert wartung.aktive_wartung("anderer.host", jetzt=JETZT) is None

    wartung.wartung_beendet(HOST)
    assert wartung.aktive_wartung(HOST, jetzt=JETZT) is None


def test_kaputte_wartungsdatei_ist_leer():
    wartung.DATEI.write_text("{kaputt")
    assert wartung.aktive_wartung(HOST, jetzt=JETZT) is None
    wartung.DATEI.write_text(json.dumps({"hosts": {"x": {"bis": "nonsense"}}}))
    assert wartung.aktive_wartung("x", jetzt=JETZT) is None


def test_wartungfehler_text_nennt_grund_und_zeit():
    befund = wartung.Wartungsbefund(
        host=HOST, grund="Es findet ein Sicherheitsupdate statt",
        bis=JETZT + timedelta(minutes=45), erkannt=JETZT)
    fehler = wartung.WartungFehler(befund)
    text = fehler.befund.meldung(jetzt=JETZT)
    assert "Sicherheitsupdate" in text
    assert "15:05 Uhr" in text
    assert "sobald ein Sync fällig ist" in text
    assert "Sicherheitsupdate" in str(fehler)


def test_run_wartung_pruefen_hebt_fehler_und_schreibt_fenster():
    import run

    class FakePage:
        url = "https://ilias.uni-freiburg.de/"
        def title(self):
            return "ILIAS Verfügbarkeit / ILIAS availability"
        def evaluate(self, *_args):
            return ("Es findet ein ILIAS-Sicherheitsupdate von 14:00 bis ca. 15:00 Uhr statt. "
                    "In dieser Zeit ist ILIAS nicht verfügbar")

    with pytest.raises(run.WartungFehler) as info:
        run._wartung_pruefen(FakePage(), status=200)
    assert info.value.befund.host == run.ILIAS_HOST
    assert wartung.aktive_wartung(run.ILIAS_HOST) is not None


def test_run_wartung_pruefen_laesst_normale_seite_durch():
    import run

    class FakePage:
        url = "https://ilias.uni-freiburg.de/ilias.php"
        def title(self):
            return "Mein Bereich"
        def evaluate(self, *_args):
            return "Meine Kurse und Gruppen"

    assert run._wartung_pruefen(FakePage(), status=200) is None


def test_ilias_sync_alle_meldet_wartung_statt_fehler(capsys, monkeypatch):
    """Wartung im Login: ``sync_alle`` liefert False, gibt aber nur die
    Wartungsmeldung aus – keinen Traceback und kein „Anmeldung fehlgeschlagen“."""
    import contextlib

    import run
    from iliascore.quellen import ilias

    monkeypatch.setattr("playwright.sync_api.sync_playwright", lambda: contextlib.nullcontext(None))

    befund = wartung.Wartungsbefund(
        host=HOST, grund="Sicherheitsupdate von 14:00 bis 15:00 Uhr",
        bis=JETZT + timedelta(minutes=40), erkannt=JETZT)

    def login(*a, **k):
        wartung.melde_wartung(befund)
        raise wartung.WartungFehler(befund)

    monkeypatch.setattr("iliascore.quellen.ilias._run", lambda: type("R", (), {
        "AutoLoginFehler": run.AutoLoginFehler,
        "ensure_logged_in": staticmethod(login),
    })())

    cfg = {"download_dir": "/tmp", "fach": [{"id": 1, "name": "F", "quelle": "ilias"}]}
    assert ilias.sync_alle(cfg["fach"], cfg, {"creds": ("", ""), "no_browser": True}) is False
    ausgabe = capsys.readouterr().out
    assert "[wartung]" in ausgabe
    assert "Traceback" not in ausgabe
    assert "Auto-Login fehlgeschlagen" not in ausgabe
    assert wartung.aktive_wartung(HOST, jetzt=JETZT) is not None


def test_run_wartung_pruefen_status_503_mit_html_reicht():
    import run

    class FakePage:
        url = "https://ilias.uni-freiburg.de/ilias.php?ref_id=1"
        def title(self):
            return "ILIAS"
        def evaluate(self, *_args):
            return "Bitte versuchen Sie es später erneut."

    with pytest.raises(run.WartungFehler) as info:
        run._wartung_pruefen(FakePage(), status=503, min_punkte=3)
    assert info.value.befund.host == run.ILIAS_HOST
    assert info.value.befund.bis is not None
    assert "später" in info.value.befund.grund.lower()


def test_autosync_ueberspringt_fach_waehrend_wartung(tmp_path, monkeypatch, capsys):
    """autosync.py startet während der Wartung keinen sync-Prozess und lässt
    den Plan-Slot offen."""
    import autosync

    befund = wartung.Wartungsbefund(
        host=HOST, grund="Update", bis=JETZT + timedelta(minutes=30),
        erkannt=JETZT)
    wartung.melde_wartung(befund)
    capsys.readouterr()

    cfg = {"fach": [{"id": 1, "name": "Mathe", "quelle": "ilias",
                     "plan": {"montag": ["09:00"]}}]}
    monkeypatch.setattr(autosync, "CONFIG", tmp_path / "config.json")
    monkeypatch.setattr(autosync, "STATE", tmp_path / ".autosync.json")
    monkeypatch.setattr(autosync, "MARKER_DIR", tmp_path / "logs")
    monkeypatch.setattr(autosync, "LOG", tmp_path / "logs" / "autosync.log")
    (tmp_path / "config.json").write_text(json.dumps(cfg))
    # JETZT ist ein Montag (2026-12-21) um 14:20 – der 09:00-Slot ist offen.
    monkeypatch.setattr(autosync, "datetime", type("DT", (), {
        "now": staticmethod(lambda: JETZT),
    }))
    gestartet = []
    monkeypatch.setattr(autosync.subprocess, "run",
                        lambda *a, **k: gestartet.append(a) or None)

    autosync.main()
    assert gestartet == []
    assert not (tmp_path / ".autosync.json").exists() or json.loads(
        (tmp_path / ".autosync.json").read_text()) == {}

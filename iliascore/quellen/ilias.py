"""ILIAS-Plugin.

Die eigentliche ILIAS-Logik (Kursliste und Downloads) liegt in
run.py, weil sie seit Projektbeginn dort gewachsen ist. Dieses Modul ist die
dünne Plugin-Hülle: Registry-Metadaten, Kursliste als ``list_eintraege`` und
``sync_alle`` für den generischen Sync-Loop in run.py.

Wer ILIAS-Funktionen verschieben will, tut das hier – run.py importiert dieses
Modul, aber dieses Modul importiert run.py nur verzögert (wegen des
Zirkelschlusses).
"""
from __future__ import annotations

from .. import wartung

QUELLE = {
    "quelle": "ilias",
    "label": "ILIAS",
    "symbol": "books.vertical.fill",
    "farbe": "blue",
    "reihenfolge": 0,
    "auth": "browser_login",
    # Ohne Anmeldung ist ILIAS komplett dicht: kein Kurs, keine Datei.
    "oeffentlicher_zugriff": False,
    "felder": [{"typ": "name"}, {"typ": "kursliste"}],
    "faehigkeiten": ["download", "kursliste"],
}

ILIAS_HOST = "ilias.uni-freiburg.de"


def host(fach: dict) -> str:
    return ILIAS_HOST


def is_supported(text: str) -> bool:
    """ILIAS-Fächer erkennt man nicht am Link, sondern an der Kurs-ID."""
    return False


def _run():
    """run.py verzögert importieren (Zirkelschluss run.py <-> iliascore.quellen)."""
    import run as _r

    return _r


def list_eintraege(creds: tuple[str, str] | None = None) -> list[dict]:
    """Kursliste des eingeloggten Nutzers als [{id, name, url}].

    Ohne Credentials wird die vorhandene ILIAS-Session benutzt; schlägt die
    fehl, kommt die gespeicherte Offline-Liste aus config.json zurück – so
    bleibt der Kurs-Picker in der App auch offline benutzbar.
    """
    r = _run()
    if not creds:
        creds = r.get_stdin_credentials("ilias")
    auto_login = bool(creds[0] and creds[1])

    from playwright.sync_api import sync_playwright

    with sync_playwright() as pw:
        browser = context = None
        try:
            try:
                browser, context, page = r.ensure_logged_in(
                    pw, auto_login=auto_login, no_browser_fallback=True)
            except (r.AutoLoginFehler, wartung.WartungFehler) as e:
                print(f"[fehler] {e}")
                return _offline_kurse()
            try:
                return r.get_courses(page)
            except wartung.WartungFehler as e:
                print(f"[fehler] {e}")
                return _offline_kurse()
        finally:
            _schliesse(browser, context)


def _schliesse(browser, context) -> None:
    """Browser und Kontext schließen, egal was vorher passiert ist.

    Vorher hing das Schließen in einem `finally` NACH dem Anmelden: warf
    `ensure_logged_in` eine andere Ausnahme als `AutoLoginFehler`, blieben
    beide offen. Playwright räumt beim Verlassen von `sync_playwright()` zwar
    selbst auf – aber dann erst beim Ende des gesamten Blocks, also genau dann,
    wenn der nächste Schritt schon wartet. Fehler beim Schließen kosten nie
    den eigentlichen Vorgang: sie werden geschluckt, weil ohnehin alles
    zugemacht wird.
    """
    for obj in (context, browser):
        if obj is None:
            continue
        try:
            obj.close()
        except Exception:  # noqa: BLE001 - Aufräumen darf nicht fehlschlagen
            pass


def _offline_kurse() -> list[dict]:
    from .. import config as cfgmod

    offline = cfgmod.get_kurse(cfgmod.load_config())
    if offline:
        print(f"[i] Offline-Kursliste aus config.json ({len(offline)} Kurse).")
    return [dict(k) for k in offline]


def ermittle_endungen(fach: dict, opts: dict | None = None) -> list[str]:
    """Die Endungen, die dieser ILIAS-Kurs tatsächlich enthält.

    Nutzt die bestehende ILIAS-Sitzung und liest nur den Kursbaum aus – es wird
    keine Datei übertragen. Weil ILIAS ohne Anmeldung komplett dicht ist, wird
    hier **kein** sichtbares Browserfenster geöffnet: ohne gültige Session und
    ohne Auto-Login endet die Ermittlung mit einer Fehlermeldung, die die
    Oberfläche als „nicht ermittelt" zeigt. Der Nutzer entscheidet dann, ob er
    die Endungen per Klick selbst nachlädt.
    """
    opts = opts or {}
    r = _run()
    kurs_id = (fach or {}).get("id")
    if kurs_id is None:
        raise ValueError("ILIAS-Bindung hat keine Kurs-ID.")

    # Der Sync hat gerade eine Wartung gemeldet. Die Endungs-Ermittlung läuft
    # direkt danach als Rückfall – sie soll nicht ein zweites Mal in dieselbe
    # Wartungsseite laufen.
    aktiv = wartung.aktive_wartung(ILIAS_HOST)
    if aktiv is not None:
        raise ValueError(aktiv.meldung("ILIAS"))

    creds = tuple(opts.get("creds") or ())
    auto_login = len(creds) >= 2 and bool(creds[0] and creds[1])

    from playwright.sync_api import sync_playwright

    with sync_playwright() as pw:
        browser = context = None
        try:
            try:
                browser, context, page = r.ensure_logged_in(
                    pw, auto_login=auto_login, no_browser_fallback=True)
            except r.AutoLoginFehler as e:
                raise ValueError(str(e)) from e
            except wartung.WartungFehler as e:
                raise ValueError(str(e)) from e
            try:
                kurse = r.get_courses(page)
            except wartung.WartungFehler as e:
                raise ValueError(str(e)) from e
            url = None
            for k in kurse:
                if int(k.get("id", -1)) == int(kurs_id):
                    url = k.get("url")
                    break
            if not url:
                raise ValueError(
                    f"Kurs {kurs_id} steht nicht in deiner ILIAS-Kursliste – "
                    "die Endungen konnten nicht ermittelt werden.")
            try:
                return sorted(r.ermittle_kurs_endungen(page, url))
            except wartung.WartungFehler as e:
                raise ValueError(str(e)) from e
        finally:
            _schliesse(browser, context)


def sync_alle(faecher: list[dict], cfg: dict, opts: dict) -> bool:
    """Alle ILIAS-Fächer mit EINER Browser-Sitzung syncen.

    Reihenfolge wie bisher: Login -> Kursliste holen -> je Fach die ID in der
    Kursliste nachschlagen und sortiert herunterladen. Ein Fehler pro Fach
    stoppt nur dieses Fach; eine mitten im Download abgelaufene Session bricht
    den Rest ab, weil alle Fächer dieselbe Sitzung nutzen.
    """
    r = _run()
    creds = (opts or {}).get("creds") or ("", "")
    no_browser = bool((opts or {}).get("no_browser"))
    auto_login = bool(creds[0] and creds[1])

    from playwright.sync_api import sync_playwright

    gescheitert = False
    with sync_playwright() as pw:
        browser = context = None
        try:
            try:
                browser, context, page = r.ensure_logged_in(
                    pw, auto_login=auto_login, no_browser_fallback=no_browser)
            except wartung.WartungFehler:
                # Die Wartungsmeldung hat `melde_wartung` schon ausgegeben und
                # das Fenster in .wartung.json geschrieben. Kein Fehler-Stack,
                # die App überspringt ILIAS bis zum Ende des Fensters.
                return False
            except r.AutoLoginFehler as e:
                # Nur ILIAS ist betroffen – Link-Fächer brauchen keinen Login und
                # laufen weiter. Trotzdem als Fehler werten (returncode != 0), damit
                # die App es anzeigt und der Auto-Sync den Slot offen lässt.
                print(f"[fehler] ILIAS-Login fehlgeschlagen: {e}")
                return False
            try:
                by_id = {c["id"]: c for c in r.get_courses(page)}
            except wartung.WartungFehler:
                return False
            for fach in faecher:
                kurs = by_id.get(int(fach["id"]))
                if kurs is None:
                    print(f"[fehler] Kurs {fach.get('name')} [{fach.get('id')}] nicht "
                          f"in deinen Kursen gefunden – übersprungen.")
                    gescheitert = True
                    continue
                try:
                    r.download_course_sorted(page, kurs, fach, cfg)
                except wartung.WartungFehler:
                    # Mitten im Lauf hat die Wartung begonnen: alle restlichen
                    # Fächer würden genauso scheitern – also Schluss.
                    return False
                except r.SessionAbgelaufenFehler as e:
                    # Alle restlichen Fächer nutzen dieselbe Session – also
                    # abbrechen statt stillschweigend "unverändert" zu melden.
                    print(f"[fehler] Session abgelaufen bei '{kurs.get('name')}': {e}")
                    return False
                except Exception as e:  # noqa: BLE001
                    print(f"[fehler] Fach {kurs.get('name')}: {e}")
                    gescheitert = True
        finally:
            _schliesse(browser, context)
    if not gescheitert:
        wartung.wartung_beendet(ILIAS_HOST)
    return not gescheitert


def pruefe_login(creds: tuple[str, str]) -> tuple[bool, str]:
    user, passwort = creds
    if not user or not passwort:
        return False, "Kein Benutzername/Passwort angegeben."
    r = _run()
    from playwright.sync_api import sync_playwright

    with sync_playwright() as pw:
        browser = context = None
        try:
            try:
                browser, context, page = r.ensure_logged_in(
                    pw, auto_login=True, no_browser_fallback=True,
                    creds=creds)
            except r.AutoLoginFehler as e:
                return False, str(e)
            except wartung.WartungFehler as e:
                return False, str(e)
            except Exception as e:  # noqa: BLE001
                return False, f"ILIAS nicht erreichbar ({e})."
            try:
                kurse = r.get_courses(page)
            except wartung.WartungFehler as e:
                return False, str(e)
            except Exception as e:  # noqa: BLE001
                return False, f"Login erkannt, Kursliste nicht lesbar ({e})."
        finally:
            _schliesse(browser, context)
    return True, f"Angemeldet als {user}, {len(kurse)} Kurse gefunden."

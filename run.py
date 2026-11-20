#!/usr/bin/env python3
"""ILIAS Uni Freiburg Downloader (Playwright-basiert).

Einmal einloggen, Session wird gespeichert, danach automatisch alle
Kurse/Dateien synchronisieren ohne erneutes Einloggen.

Nutzung:
    python run.py login            # Einmalig einloggen (Browserfenster öffnet sich)
    python run.py list             # Kurse anzeigen
    python run.py select           # Kurse interaktiv auswählen (in config.json speichern)
    python run.py sync             # Ausgewählte Kurse herunterladen
    python run.py sync --all       # Alle Kurse herunterladen

Das Passwort wird NIEMALS gespeichert oder von diesem Skript verarbeitet -
du loggst dich im echten Browserfenster selbst ein.
"""

from __future__ import annotations

import argparse
import http.cookiejar
import json
import logging
import os
import queue
import re
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.request
from pathlib import Path

from iliascore import downloadlimit, filetypes, gueltigkeit, hostlimiter, manifest, navigationcache, tls, versions
from iliascore.config import atomic_write_text, ConfigUnlesbarFehler

from playwright.sync_api import TimeoutError as PlaywrightTimeoutError
from playwright.sync_api import sync_playwright

BASE_URL = "https://ilias.uni-freiburg.de"
LOGIN_URL = f"{BASE_URL}/login.php?client_id=unifreiburg&cmd=force_login"
MEIN_BEREICH_URL = (
    f"{BASE_URL}/ilias.php?baseClass=ilMembershipOverviewGUI"
)

HERE = Path(__file__).resolve().parent
SESSION_FILE = HERE / "session.json"
CONFIG_FILE = HERE / "config.json"


def _schreibe_session(context) -> None:
    """Session-Cookies speichern – mit 0600-Rechten.

    Playwright legt die Datei mit den umask-Standardrechten (0644) an; die
    Cookies sind damit für jeden lokalen Benutzer lesbar. Sie sind ein
    Anmelde-Ersatz und gehören nur dem Nutzer.
    """
    from iliascore.config import atomic_write_text
    atomic_write_text(SESSION_FILE, json.dumps(context.storage_state(), ensure_ascii=False))
    try:
        os.chmod(SESSION_FILE, 0o600)
    except OSError:
        pass


class _AsyncioRuemaus(logging.Filter):
    """Schluckt die Abbruch-Spuren von Playwright.

    Bricht ein Lauf ab, bevor Playwright seine Ereignisschleife sauber schließt,
    schreibt asyncio zwei Meldungen auf stderr: "Task was destroyed but it is
    pending!" und "Future exception was never retrieved", gefolgt vom
    TargetClosedError-Trace. Die sagen nichts über den Fehler aus – der eigent-
   liche Grund steht weiter oben – und in der App hängen sie als Textwüste unter
    der Meldung, die der Nutzer braucht. Es sind genau diese beiden Meldungen;
    ein echter Fehler aus der Schleife bleibt sichtbar.
    """

    _MUSTER = (
        "Task was destroyed but it is pending",
        "Future exception was never retrieved",
    )

    def filter(self, record: logging.LogRecord) -> bool:
        meldung = record.getMessage()
        return not any(m in meldung for m in self._MUSTER)


logging.getLogger("asyncio").addFilter(_AsyncioRuemaus())


# Wird auf "positiv eingeloggt" geprüft (Elemente, die NUR im eingeloggten Zustand existieren)
from iliascore import quellen
from iliascore.quellen import _support as support

LOGGED_IN_INDICATORS = [
    "a[href*='cmd=logout']",
    "a[href*='logout']",
    # ILIAS 10 bietet „Abmelden“ als Menüaktion mit Icon statt als Link.
    ".glyphicon-logout",
    "a[href*='cmd=jumpToSelectedItems']",
]


def load_config() -> dict:
    """Eine Quelle fürs Lesen der Konfiguration.

    Früher stand hier ein eigener, abweichender Leser. Zwei Leser für dieselbe
    Datei sind zwei Wahrheiten: der eine verschluckte Lesefehler und ließ die
    Migration eine leere Konfiguration zurückschreiben. Beides gehört in
    `iliascore.config`, inklusive Sperre und Migration.
    """
    from iliascore.config import load_config as _load

    return _load()


def save_config(cfg: dict) -> None:
    """Eine Quelle fürs Schreiben der Konfiguration.

    Früher stand hier ein eigener Schreiber direkt auf ``HERE/config.json``:
    ohne Dateisperre, ohne ``.json.bak``-Sicherung und ohne
    ``STUDYSYNC_CONFIG`` zu beachten – zwei Schreiber für dieselbe Datei sind
    zwei Wahrheiten. Jetzt gilt dasselbe wie beim Lesen: `iliascore.config`,
    inklusive Sperre, Backup und atomarem Schreiben.
    """
    from iliascore.config import save_config as _save

    _save(cfg)


def get_browser_context(pw, storage_state=None, headless=False):
    browser = pw.chromium.launch(
        headless=headless,
    )
    context = browser.new_context(
        storage_state=str(storage_state) if storage_state else None,
        viewport={"width": 1400, "height": 950},
        accept_downloads=True,
        locale="de-DE",
    )
    return browser, context


def _valid_session(path) -> bool:
    """True, wenn die Session-Datei gültiges, nicht-leeres JSON enthält.

    Eine geleerte/kaputte session.json (z.B. 0 Bytes) würde Playwright sonst
    mit JSONDecodeError crashen lassen; sie wird stattdessen als 'keine
    Session' behandelt.
    """
    try:
        with open(path, "r", encoding="utf-8") as fh:
            data = json.load(fh)
        return isinstance(data, dict) and bool(data)
    except Exception:
        return False


def is_logged_in(page) -> bool:
    # Auch Gäste sehen die Kursübersicht samt .ilHeader. Nur Merkmale einer
    # angemeldeten Sitzung zählen; Loginseiten können dieselbe Navigation haben.
    if still_on_login_screen(page):
        return False
    try:
        # Das Abmelden-Menü ist eingeklappt: vorhanden genügt, sichtbar ist es
        # erst nach Öffnen des Benutzermenüs.
        page.wait_for_selector(", ".join(LOGGED_IN_INDICATORS), state="attached", timeout=2500)
        return True
    except PlaywrightTimeoutError:
        pass
    # Optional: Logout-Link im HTML
    content = page.content()
    if "cmd=logout" in content or "logout.php" in content:
        return True
    return False


def still_on_login_screen(page) -> bool:
    """True, solange wir noch auf der Login-Seite sind."""
    try:
        url = page.url
        if "login.php" in url or "showLoginPage" in url or "cmd=force_login" in url:
            return True
        if page.locator("form[name=login_form], form[name=formlogin]").count() > 0:
            return True
    except Exception:
        pass
    return False


class AutoLoginFehler(Exception):
    """Auto-Login fehlgeschlagen und Browser-Fallback ist deaktiviert."""


class SessionAbgelaufenFehler(Exception):
    """Mitten im Download lieferte ILIAS eine Login- bzw. Fehlerseite statt der
    Datei (Session abgelaufen). Der Sync muss dann ABBRECHEN – er darf nicht
    stillschweigend alle restlichen Dateien überspringen und "Fertig" melden."""


def _sieht_aus_wie_login_seite(body: bytes | None) -> bool:
    """True, wenn die Antwort keine Datei, sondern eine ILIAS-Login-/Weiterleitungs-
    seite ist (typisch für eine abgelaufene Session). Nur (kleine) HTML-Seiten
    mit Login-Anzeichen zählen – niemals echte Datei-Inhalte."""
    if not body or len(body) >= 300_000:
        return False
    return any(h in body for h in (
        b"login.php",
        b"cmd=force_login",
        b"formlogin",
        b"gm_loginform",
    )) and b"<" in body


def get_stdin_credentials(quelle: str = "ilias") -> tuple[str, str]:
    """Zugangsdaten (Benutzername, Passwort) EINMALIG über stdin einlesen.

    Die App schickt einen JSON-Block mit den Zugangsdaten je Quelle
    (siehe iliascore/quellen/_support.py); ältere Aufrufer, die nur zwei Zeilen
    schicken, bekommen weiterhin ein Paar – dann für jede Quelle.

    Verhindert EOF, wenn mehrere Quellen im selben Lauf Zugangsdaten
    benötigen: der Block wird pro Prozess nur einmal gelesen.
    """
    return support.zugangsdaten(quelle)


def try_auto_login(pw, creds=None):
    """Headless-Login über den Uni-Logindienst (myLogin/Shibboleth).

    Fluss: ILIAS-Loginseite → Shibboleth-Submit → myLogin-IdP (2 Felder
    ``LoginForm[username]``/``LoginForm[password]``) → zurück zu ILIAS.

    Zugangsdaten kommen über stdin (Zeile 1: Benutzername, Zeile 2: Passwort),
    NICHT über Kommandozeilen-Argumente → nichts in Prozessliste/Shell-History.
    Ein übergebenes ``creds``-Paar hat Vorrang: die App („Verbindung testen“)
    hat die Zugangsdaten bereits, und die durften früher ignoriert werden,
    weil unbedingt stdin abgefragt wurde (Bug 59).
    Gibt (browser, context, page) bei Erfolg zurück, sonst None.
    """
    if creds and creds[0] and creds[1]:
        user, passwort = creds
    else:
        user, passwort = get_stdin_credentials("ilias")
    if not user or not passwort:
        print("[!] Auto-Login: Keine Zugangsdaten für ILIAS über stdin erhalten – manueller Login nötig.")
        return None

    browser, context = get_browser_context(pw, storage_state=None, headless=True)
    page = context.new_page()
    try:
        # Schritt 1: ILIAS-Loginseite öffnen und Shibboleth-Formular absenden.
        page.goto(LOGIN_URL, wait_until="domcontentloaded", timeout=45000)
        shib = page.locator("form[name=formlogin]").nth(0)
        if shib.count() == 0:
            print("[!] Auto-Login: Shibboleth-Formular nicht gefunden.")
            browser.close()
            return None
        shib.evaluate("f => f.submit()")
        try:
            page.wait_for_load_state("networkidle", timeout=45000)
        except PlaywrightTimeoutError:
            pass
        try:
            page.wait_for_url("**/authn/login**", timeout=30000)
        except PlaywrightTimeoutError:
            print("[!] Auto-Login: Weiterleitung zu myLogin nicht erkannt.")
            browser.close()
            return None

        # Schritt 2: Zugangsdaten im myLogin-Formular eintragen und absenden.
        form = page.locator("form[action*='/authn/login']")
        if form.count() == 0:
            print("[!] Auto-Login: myLogin-Formular nicht gefunden.")
            browser.close()
            return None
        form.locator("input[name='LoginForm[username]']").fill(user)
        form.locator("input[name='LoginForm[password]']").fill(passwort)
        form.locator("input[type=submit]").first.click()
        try:
            page.wait_for_load_state("networkidle", timeout=45000)
        except PlaywrightTimeoutError:
            pass

        # Erfolg = zurück auf ILIAS mit Login-Indikatoren.
        try:
            page.wait_for_selector(", ".join(LOGGED_IN_INDICATORS), state="attached", timeout=15000)
        except PlaywrightTimeoutError:
            pass
        if is_logged_in(page) and not still_on_login_screen(page):
            _schreibe_session(context)
            print("[ok] Auto-Login erfolgreich, Session gespeichert.")
            return browser, context, page
        print("[i] Auto-Login fehlgeschlagen (falsche Zugangsdaten / 2FA?) – manueller Login nötig.")
    except Exception as e:  # noqa: BLE001
        print(f"[fehler] Auto-Login: {e}")
    try:
        browser.close()
    except Exception:  # noqa: BLE001
        pass
    return None


def ensure_logged_in(pw, storage_state_path=SESSION_FILE, auto_login=False,
                     no_browser_fallback=False, creds=None):
    """Gibt eine (browser, context, page) zurück, die mit einer gültigen Session verbunden ist.

    ``creds`` sind optionale Zugangsdaten für den Auto-Login und haben Vorrang
    vor der stdin-Abfrage (Bug 59, „Verbindung testen“).
    """
    storage_state = None
    if storage_state_path.exists() and _valid_session(storage_state_path):
        storage_state = storage_state_path

    browser = None
    context = None
    if storage_state is not None:
        # Session-Prüfung headless (kein sichtbares Fenster).
        browser, context = get_browser_context(
            pw, storage_state=storage_state, headless=True
        )
        page = context.new_page()
        page.goto(MEIN_BEREICH_URL, wait_until="domcontentloaded", timeout=45000)
        if is_logged_in(page):
            print("[ok] Gültige Session gefunden.")
            return browser, context, page
        # Session abgelaufen.
        print("[i] Gespeicherte Session ist nicht mehr gültig.")
        context.close()
        context = None
        browser.close()
        browser = None

    # Auto-Login versuchen (erst abgelaufene Session, dann ohne Session-Datei).
    if auto_login:
        print("[i] Auto-Login wird versucht.")
        ergebnis = try_auto_login(pw, creds=creds)
        if ergebnis is not None:
            return ergebnis
        if no_browser_fallback:
            raise AutoLoginFehler(
                "Auto-Login fehlgeschlagen (falsche oder abgelaufene Zugangsdaten) – "
                "kein sichtbarer Browser geöffnet. Bitte Zugangsdaten in der App "
                "unter Einstellungen → „Anmeldungen“ (bei ILIAS) neu eintragen."
            )
        print("[i] Fallback: manueller Login im sichtbaren Fenster.")

    if no_browser_fallback:
        raise AutoLoginFehler(
            "Nicht eingeloggt (keine gültige Sitzung) – kein sichtbarer Browser "
            "geöffnet. StudySync lädt ILIAS nur mit Anmeldung. Bitte Benutzername "
            "und Passwort unter Einstellungen → „Anmeldungen“ → ILIAS eintragen; "
            "danach genügt „Kurse aktualisieren“."
        )

    # Manueller Login im Browserfenster (headless=False => sichtbar)
    print("[i] Bitte logge dich jetzt im geöffneten Browserfenster ein.")
    print("[i] Das Skript wartet, bis der Login erkannt wurde ...")
    browser, context = get_browser_context(pw, storage_state=None, headless=False)
    page = context.new_page()
    page.goto(LOGIN_URL, wait_until="domcontentloaded", timeout=45000)
    deadline = time.time() + 30 * 60  # 30 Minuten Timeout
    last_note = 0.0
    logged_in = False
    while time.time() < deadline:
        try:
            page.wait_for_selector(", ".join(LOGGED_IN_INDICATORS), state="attached", timeout=2500)
        except PlaywrightTimeoutError:
            pass
        except Exception as e:
            # Fängt u.a. das manuelle Schließen des Browserfensters
            # (TargetClosedError) sauber ab, statt mit Traceback zu crashen.
            print(f"[!] Browserfenster geschlossen oder Login-Abbruch: {e}")
            break
        if not still_on_login_screen(page) and is_logged_in(page):
            logged_in = True
            break
        if time.time() - last_note > 15:
            try:
                url_snippet = page.url[:80]
            except Exception:
                break
            print(f"[i] Warte weiter auf Login ... (aktuelle URL: {url_snippet})")
            last_note = time.time()
    if not logged_in:
        try:
            browser.close()
        except Exception:
            pass
        raise TimeoutError("Login nicht erkannt oder abgebrochen (keine gültige Session).")
    print("[ok] Login erkannt, speichere Session ...")
    _schreibe_session(context)
    print(f"[ok] Session gespeichert: {SESSION_FILE}")
    return browser, context, page


COURSE_LINK_RE = re.compile(
    r"(?:goto\.php/(?:crs|grp)/|goto_(?:crs|grp)_|[?&]target=_?(?:crs|grp)_|_(?:crs|grp)_)(\d+)"
)
REF_LINK_RE = re.compile(r"ref_id=(\d+)")
CONTAINER_INDICATORS = ["_crs_", "cmd=view"]


def resolve_course_link(page, href: str) -> str:
    """Kursseite = URL, die die Kurs-Inhalte zeigt."""
    if "ref_id=" in href:
        m = REF_LINK_RE.search(href)
        if m:
            return f"{BASE_URL}/ilias.php?ref_id={m.group(1)}&cmd=view&cmdClass=ilrepositorygui&baseClass=ilRepositoryGUI"
    return href


def absolutize_link(href: str) -> str:
    """Macht aus einem (möglicherweise relativen) ILIAS-Link eine absolute URL."""
    href = href.strip()
    if not href:
        return href
    # Protokoll-relativ: //ilias.uni-freiburg.de/goto.php/… 
    if href.startswith("//"):
        return "https:" + href
    if "://" in href:
        return href
    return f"{BASE_URL}/{href.lstrip('/')}"


def get_courses(page) -> list[dict]:
    """Liest Kurs-/Gruppen-Boxen ohne Wartezeiten pro fehlendem Titel.

    Die Titelvarianten werden gemeinsam im vorhandenen DOM geprüft. Einzelne
    Locator-Aufrufe mit Timeout kosteten auf der aktuellen Übersicht 3 s pro
    Kurs, weil erst die dritte Titelvariante (h4) vorhanden war.
    """
    on_overview = (
        "baseclass=ilmembershipoverviewgui" in page.url.lower()
        or page.locator(".il-item").count() > 0
    )
    if not on_overview:
        if not goto_with_retry(page, MEIN_BEREICH_URL):
            return []

    # Nur einmal auf den Listenaufbau warten, falls die Übersicht dynamisch
    # erscheint. Bereits vorhandene Listen brauchen überhaupt keine Pause.
    klassische_links = "a[href*='_crs_'], a[href*='_grp_'], a[href*='target=crs_'], a[href*='target=grp_']"
    listen_selector = f".il-item, {klassische_links}"
    if page.locator(listen_selector).count() == 0:
        try:
            page.wait_for_selector(listen_selector, timeout=1500)
        except PlaywrightTimeoutError:
            pass

    raw = page.eval_on_selector_all(
        ".il-item",
        """items => items.map(item => {
            const link = item.querySelector("a[href*='goto.'], a[href*='goto_'], a[href*='goto.php']");
            if (!link) return null;
            let name = '';
            for (const selector of ['.il-mobile-info-heading', 'h3', 'h4', '.il-item-title', '.il-item__title', 'strong', 'b']) {
                const el = item.querySelector(selector);
                if (el && el.innerText.trim()) {
                    name = el.innerText.trim();
                    break;
                }
            }
            return {href: link.getAttribute('href') || '', name: name || link.innerText.trim()};
        }).filter(Boolean)""",
    )

    def kurse_aus(eintraege: list[dict]) -> list[dict]:
        courses = []
        seen = set()
        for item in eintraege:
            href = item.get("href") or ""
            m = COURSE_LINK_RE.search(href)
            if not m:
                continue
            cid = int(m.group(1))
            if cid in seen:
                continue
            seen.add(cid)
            courses.append({"id": cid, "name": (item.get("name") or "").strip() or str(cid),
                            "url": absolutize_link(href)})
        return courses

    courses = kurse_aus(raw)
    if courses:
        return courses

    # Ältere ILIAS-Oberflächen bieten statt Boxen klassische Sprunglinks.
    raw = page.eval_on_selector_all(
        klassische_links,
        """links => links.map(link => ({
            href: link.getAttribute('href') || '', name: link.innerText.trim()
        }))""",
    )
    return kurse_aus(raw)


def select_courses_interactively(courses: list[dict]) -> list[dict]:
    print("\nVerfügbare Kurse:")
    for i, c in enumerate(courses, 1):
        print(f"  {i:>2}. {c['name']}")
    print("Geben Sie die Nummern der zu synchronisierenden Kurse ein (mit Leerzeichen getrennt).")
    print("Leer lassen = alle.")
    inp = input("Auswahl: ").strip()
    if not inp:
        return courses
    try:
        idx = [int(x) for x in re.split(r"[\s,]+", inp) if x]
    except ValueError:
        print("[!] Ungültige Eingabe, wähle alle.")
        return courses
    sel = []
    for i in idx:
        if 1 <= i <= len(courses):
            sel.append(courses[i - 1])
        else:
            print(f"[!] Ungültige Kursnummer: {i}")
    if not sel:
        # Auf "alle" zurückfallen würde eine bewusste Auswahl stillschweigend
        # ausweiten – der Nutzer hätte sonst gar nichts ausgewählt.
        print("[!] Keine gültigen Kurse ausgewählt.")
        return []
    return sel


def cleanup_part_files(root: Path):
    """Entfernt abgebrochene .part-Temp-Dateien aus einem früheren Lauf."""
    # Nur von diesem Downloader angelegte, lange verwaiste Arbeitsdateien.
    for part in root.rglob(".studysync-download-*.part"):
        if not re.fullmatch(r"\.studysync-download-[0-9a-f]{32}\.part", part.name):
            continue
        try:
            if time.time() - part.lstat().st_mtime > 86400:
                part.unlink()
        except OSError:
            continue


def download_course(page, course: dict, cfg: dict):
    """Lädt alle Dateien eines Kurses rekursiv in den Zielordner."""
    target_root = Path(os.path.expanduser(cfg["download_dir"]))
    safe_name = sanitize(course["name"])
    course_dir = target_root / safe_name
    course_dir.mkdir(parents=True, exist_ok=True)
    cleanup_part_files(course_dir)
    print(f"\n=== Kurs: {course['name']} ===")
    download_item_recursive(page, course["url"], course_dir, visited=set(), depth=0)


def sanitize(name: str) -> str:
    # Nur Sonderzeichen ersetzen reicht nicht: Aus ".." würde ein Pfad, der
    # den Zielordner verlässt (Directory-Traversal). Alles, was nach dem
    # Filtern nur noch Punkte ist, wird zum neutralen Ordnernamen.
    s = re.sub(r'[\\/:*?"<>|]', "_", name).strip()
    if not s or set(s) == {"."}:
        return "kurs"
    return s


TYPE_RE = re.compile(r"goto\.php/(\w+)/?(\d+)")


def classify_link(href: str) -> tuple[str, int | None]:
    """Klassifiziert einen ILIAS-Link in Datei/Ordner/Kurs/Sonstiges."""
    m = re.search(r"ref_id=(\d+)", href)
    ref = int(m.group(1)) if m else None
    t = TYPE_RE.search(href)
    typ = t.group(1) if t else ""
    if typ and t and ref is None:
        ref = int(t.group(2))
    if typ == "file" or "_file_" in href or "cmdClass=ilObjFileGUI" in href or "cmd=sendfile" in href or "cmd=download" in href:
        return "file", ref
    if typ in ("fold", "cat") or "_fold_" in href or "_cat_" in href or "cmdClass=ilObjFolderGUI" in href or "cmdClass=ilObjCategoryGUI" in href:
        return "folder", ref
    if typ == "crs" or "_crs_" in href or "cmdClass=ilObjCourseGUI" in href:
        return "course", ref
    if typ == "grp" or "_grp_" in href or "cmdClass=ilObjGroupGUI" in href:
        return "group", ref
    return "other", ref


def resolve_folder_url(href: str) -> str:
    """Normiert eine Ordner-/Objekthref auf eine navigierbare URL."""
    if href.startswith("http"):
        return href
    if "ref_id=" in href:
        return f"{BASE_URL}/{href.lstrip('/')}"
    m = REF_LINK_RE.search(href)
    if m:
        return f"{BASE_URL}/ilias.php?ref_id={m.group(1)}&baseClass=ilRepositoryGUI&cmd=view"
    return f"{BASE_URL}/{href.lstrip('/')}"


#: HTTP-Status, bei denen ein erneuter Versuch sinnvoll ist – der Server
#: signalisiert damit „gerade zu viel“ und nicht „diese Seite gibt es nicht“.
_WARTBARE_HTTP_STATUS = {408, 429, 500, 502, 503, 504}
_MAX_RETRY_AFTER_S = 120.0


def _retry_after_sekunden(response) -> float:
    """Vom Server gewünschte Wartezeit aus ``Retry-After`` (0 = keine Angabe).

    Playwright liefert den Header an der Response, nicht als Exception. Ein
    ``Retry-After`` darf den Sync nicht endlos blockieren, deshalb dieselbe
    Obergrenze wie in :mod:`iliascore.tls`.
    """
    try:
        if hasattr(response, "header_value"):
            roh = (response.header_value("Retry-After") or "").strip()
        else:
            roh = (response.headers.get("retry-after") or "").strip()
    except Exception:
        return 0.0
    if not roh:
        return 0.0
    try:
        return min(max(0.0, float(roh)), _MAX_RETRY_AFTER_S)
    except ValueError:
        pass
    try:
        import datetime as _dt
        from email.utils import parsedate_to_datetime

        datum = parsedate_to_datetime(roh)
        if datum is None:
            return 0.0
        if datum.tzinfo is None:
            datum = datum.replace(tzinfo=_dt.timezone.utc)
        return max(0.0, min(
            (datum - _dt.datetime.now(_dt.timezone.utc)).total_seconds(),
            _MAX_RETRY_AFTER_S))
    except Exception:
        return 0.0


def goto_with_retry(page, url: str, retries: int = 4, *, antworten: list | None = None) -> bool:
    """Navigiert mit zentraler Drosselung und respektiert 429/503.

    ``page.goto`` wirft bei einem HTTP-Fehlerstatus keine Exception – ohne
    die Statusprüfung würde ein 503 als „geladen“ gelten und der Crawler
    sofort zur nächsten Seite weiterziehen. Genau das war das Gegenteil von
    schonend: Der Server bat um Pause, wir antworteten mit dem nächsten
    Aufruf. Jetzt wird bei 408/429/5xx gewartet, ein ``Retry-After`` beachtet
    und jeder Versuch erneut durch den Host-Limiter geschickt.
    """
    for attempt in range(retries):
        hostlimiter.wartez(url)
        response = None
        try:
            response = page.goto(url, wait_until="domcontentloaded", timeout=45000)
        except Exception:
            if attempt == retries - 1:
                return False
            time.sleep(2 + attempt * 2)
            continue

        try:
            status = int(getattr(response, "status", 0) or 0)
        except Exception:
            status = 0
        if status in _WARTBARE_HTTP_STATUS:
            if attempt == retries - 1:
                return False
            warte = _retry_after_sekunden(response)
            time.sleep(warte if warte > 0 else 2 + attempt * 2)
            continue
        if antworten is not None and response is not None:
            antworten.append(response)
        return True
    return False


def http_opener():
    """Unabhängiger urllib-Opener mit den gespeicherten Session-Cookies."""
    cj = http.cookiejar.CookieJar()
    if SESSION_FILE.exists():
        try:
            data = json.loads(SESSION_FILE.read_text())
            for c in data.get("cookies", []):
                try:
                    cj.set_cookie(http.cookiejar.Cookie(
                        version=0, name=c.get("name"), value=c.get("value"),
                        port=None, port_specified=False,
                        domain=c.get("domain", ""),
                        # Domain-Cookies (".uni-freiburg.de") müssen auch für
                        # Subdomains (ilias.uni-freiburg.de) gelten – sonst wirft
                        # der CookieJar sie weg und der Download muss sich neu einloggen.
                        domain_specified=True,
                        domain_initial_dot=str(c.get("domain", "")).startswith("."),
                        path=c.get("path", "/"), path_specified=True,
                        secure=c.get("secure", True), expires=None,
                        discard=False, comment=None, comment_url=None,
                        rest={}, rfc2109=False,
                    ))
                except Exception:
                    continue
        except Exception:
            pass
    opener = urllib.request.build_opener(
        urllib.request.HTTPCookieProcessor(cj),
        urllib.request.HTTPRedirectHandler(),
        urllib.request.HTTPSHandler(context=tls.default_ssl_context()),
    )
    opener.addheaders = [
        ("User-Agent", "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0 Safari/537.36"),
        ("Accept", "*/*"),
    ]
    return opener, cj


# Trenner für die Validatoren im gepackten HEAD-String. Bewusst kein
# Semikolon: in einem Content-Disposition-Filename stehen selbst welche, und
# alle bisherigen Leser trennen an ";" und nehmen die ersten drei Teile.
_VALID_TRENN = "\x1f"


def head_pdf(opener, href: str) -> tuple[str, int, str]:
    """HEAD-Request: liefert (gepacktes meta, Status, content-type).

    ``meta`` ist weiterhin ``content-type;content-length;content-disposition``
    – und dahinter, abgetrennt durch ``\x1f``, die Validatoren ``Last-Modified``
    und ``ETag`` der Antwort. Die beiden Header waren bisher in der Antwort
    enthalten, aber nirgends abgelegt; deshalb musste jede unveränderte Datei
    beim nächsten Sync komplett per GET übertragen werden, obwohl der Server
    die Entscheidung auf einen zusätzlichen Header bereits hätte treffen
    können. Genau das ändert dieser kleine Anhängsel-Teil.

    Auf einen Fehler (403, 404, Timeout) folgt wie bisher ein leerer String;
    dort gibt es nichts, das sich lohnte zu speichern.

    Der Aufruf läuft durch den zentralen Host-Limiter. Bisher war nur die
    Ordnernavigation gedrosselt; die Datei-HEADs und -GETs gingen dagegen
    ungebremst hintereinander raus – bei einem Kurs mit 200 Dateien also
    hunderte Anfragen im Sekundentakt.
    """
    req = urllib.request.Request(href, method="HEAD")
    for versuch in range(1, 4):
        hostlimiter.wartez(href)
        try:
            with opener.open(req, timeout=20) as resp:
                ct = resp.headers.get("Content-Type", "")
                cl = resp.headers.get("Content-Length", "")
                disp = "".join(resp.headers.get_all("Content-Disposition", []) or [])
                lm = resp.headers.get("Last-Modified", "") or ""
                etag = resp.headers.get("ETag", "") or ""
                # Content-Type kann Parameter mitführen ("text/html; charset=…").
                # Für die HEAD-Metadaten-String-Form (typ;länge;disposition) zählt
                # nur der Typ selbst – sonst verrutscht beim Lesen die Spalte und
                # int() scheitert an " charset=UTF-8".
                ct_clean = ct.split(";")[0].strip()
                return (";".join([ct_clean, cl, disp])
                        + _VALID_TRENN + lm + _VALID_TRENN + etag,
                        resp.status, ct.lower())
        except urllib.error.HTTPError as e:
            if e.code in _WARTBARE_HTTP_STATUS and versuch < 3:
                time.sleep(tls._wartezeit(2.0, versuch, e))
                continue
            return "", e.code, (e.headers.get("Content-Type") or "").lower()
        except Exception:
            return "", -1, ""
    return "", -1, ""


def _validatoren(meta: str) -> tuple[str, str]:
    """(Last-Modified, ETag) aus dem gepackten HEAD-String.

    Wer die Validatoren nicht mitliefern kann (Mock, alte Zeile), bekommt zwei
    leere Strings zurück; dann wird wie bisher über die Größe und am Ende über
    den Inhaltshash entschieden. Es ändert sich also nichts an altem Verhalten,
    außer dass die beiden Header, die ohnehin schon da waren, endlich
    ausgewertet werden.
    """
    teile = (meta or "").split(_VALID_TRENN)
    if len(teile) < 3:
        return "", ""
    return teile[1].strip(), teile[2].strip()


class _StoppKontext(threading.local):
    """Der Abbruch-Event des laufenden Downloads, pro Thread getrennt.

    Bewusst kein dritter Parameter von `get_pdf`: Der Aufruf steht in einem
    Worker-Thread, dessen Signatur an zwei Stellen von Tests nachgebaut wird –
    und ein Abbruchsignal gehört ohnehin in den laufenden Vorgang, nicht in
    die Liste der Operanden.
    """

    stopp: "threading.Event | None" = None


_STOOP = _StoppKontext()


def get_pdf(opener, href: str) -> bytes | None:
    """GET-Request: liefert den Dateiinhalt (nur bei 200/206).

    Der Timeout gilt pro Socket-Operation; das globale Default-Timeout wird
    bewusst nicht angefasst (Thread-Sicherheit). Er liegt absichtlich HÖHER
    als die Wartezeit des Aufrufers: eine große Datei über langsamer Leitung
    darf länger als eine Minute brauchen, sonst würde der Sync jetzt Dateien
    abbrechen, die vorher noch angekommen sind.

    Ein gesetzter Abbruch-Event (:class:`_StoppKontext`, von `download_one`
    eingetragen) kürzt das trotzdem ab: Der Aufrufer verwirft nach Ablauf der
    Wartefrist den Thread und setzt das Event – der Thread verlässt die
    Leseschleife spätestens nach dem nächsten Chunk und hinterlässt höchstens
    eine .part-Datei, die ohnehin nie fertig wird.

    Über :data:`~iliascore.downloadlimit.MAX_DOWNLOAD_BYTES` große Dateien
    werden abgebrochen: Ist die Größe aus dem `Content-Length` bekannt, wird
    nicht einmal angefangen, sonst endet der Abbruch beim Lesen. Beides wirft
    :class:`~iliascore.downloadlimit.ZuGrossError` – kein Netzwerkfehler, aber
    auch keine Datei.

    Auch der GET läuft durch den Host-Limiter: HEAD und GET zählen beide als
    Anfrage an denselben Server.
    """
    req = urllib.request.Request(href)
    for versuch in range(1, 4):
        hostlimiter.wartez(href)
        try:
            with opener.open(req, timeout=120) as resp:
                return downloadlimit.lies_mit_grenze(resp, stopp=_STOOP.stopp)
        except downloadlimit.ZuGrossError:
            raise
        except downloadlimit.AbgebrochenError:
            # Kein Fehler: der Aufrufer hat selbst abgebrochen und liest das
            # Ergebnis ohnehin nicht mehr.
            return None
        except urllib.error.HTTPError as e:
            if e.code in _WARTBARE_HTTP_STATUS and versuch < 3:
                time.sleep(tls._wartezeit(2.0, versuch, e))
                continue
            return None
        except Exception:
            return None
    return None


def _content_length(meta: str) -> int:
    """Zieht die Content-Length aus dem gepackten HEAD-Metadaten-String.

    head_pdf() liefert "content-type;content-length;content-disposition",
    wobei jeder Teil leer sein kann – deshalb wird an den Semikolons
    getrennt statt an festen Positionen gelesen.
    """
    teile = (meta or "").split(";")
    if len(teile) < 2:
        return 0
    try:
        return max(0, int(teile[1].strip()))
    except (ValueError, IndexError):
        return 0


def _is_valid_file(path: Path) -> bool:
    """True, wenn die Datei wie eine vollständig geladene Datei aussieht (>0 Byte; bei PDF %PDF-Kopf)."""
    try:
        if not path.is_file() or path.stat().st_size == 0:
            return False
        if path.suffix.lower() == ".pdf":
            with open(path, "rb") as fh:
                head = fh.read(4)
            return head == b"%PDF"
        return True
    except Exception:
        return False


_is_valid_pdf = _is_valid_file


def _temp_download_path(dest: Path) -> Path:
    return versions.temp_download_pfad(dest)


def _ist_uebungs_ziel(folder_context: str, dest: Path) -> bool:
    """True, wenn der Zielpfad auf ein Übungsblatt zeigt (nur die werden auf
    Silent Updates geprüft – Folien/Kurs-Material bleiben beim schnellen Skip)."""
    text = f"{folder_context} {dest.as_posix()}".lower()
    return "uebung" in text or "übung" in text


def _finish_download(tmp: Path, dest: Path, message: str, pruefe_version: bool) -> Path:
    """Legt die heruntergeladene Datei atomar unter dest (oder daneben) ab.

    Rückgabe ist der tatsächlich beschriebene Pfad (bei „parallel“ also der
    Platzhalter-Name), damit der Aufrufer die Validatoren genau dort
    hinterlegen kann.

    Jede vom Sync geschriebene Datei wird als Sync-Eigentum registriert
    (Hash-Cache). Bei gleichem Namen + anderem Inhalt einer bereits vom Sync
    geladenen Datei gilt die neue Version als Silent Update: Die alte wird
    als .v<N>-Backup gesichert und eine "[version]"-Zeile für die App
    (Notification „Blatt wurde aktualisiert“) ausgegeben.

    Liegt unter dest eine Datei, die NIE vom Sync geladen wurde (kein
    Cache-Eintrag, also vom Nutzer selbst platziert), bleibt sie unangetastet:
    Der Sync legt seine Version stattdessen als „<Name> (N)“ daneben ab.
    """
    status, ziel = versions.ersetze_mit_version(tmp, dest)
    if status == "update":
        # Kein zusätzliches "[ok]"-Print: Die App zählt Downloads an den
        # eingerückten "[neu]"/"[ok]"-Zeilen und Updates an "[version]".
        versions.melde_version(ziel)
    elif status == "parallel":
        print(f"  [ok] {ziel.name} (eigene Datei {dest.name} belegt den Namen)", flush=True)
    elif status == "unveraendert":
        print(f"  [überspringen] unverändert: {dest.name}", flush=True)
    else:
        print(message, flush=True)
    return ziel


def _zuletzt_geprueft(dest: Path, href: str, pruefe_version: bool) -> bool:
    """True, wenn für diese Datei innerhalb des Prüfabstands alles passte.

    Netzwerk-freier Ausweg ganz am Anfang: Wurde die Datei vor Kurzem
    kontrolliert und ist sie lokal noch dieselbe, wird weder HEAD noch GET
    gesendet. Ohne diese Stelle kostet jeder Sync pro Datei mindestens einen
    HEAD – bei 400 Dateien also 400 Anfragen, nur um dieselbe Antwort wie vor
    drei Stunden zu bekommen.
    """
    if pruefe_version:
        return False
    if not gueltigkeit.schnell_unveraendert(versions.hash_schluessel(dest), dest, href):
        return False
    print(f"  [überspringen] kürzlich geprüft: {dest.name}", flush=True)
    return True


def _sync_ziel(dest: Path) -> Path:
    """Zeigt auf die vom Sync verwaltete Fassung einer belegten Datei.

    Liegt unter ``dest`` eine Datei, die nicht vom Sync stammt (vom Nutzer
    selbst abgelegt), lagert StudySync seine eigene Version als
    „<Name> (N)“ daneben – und trägt die Validatoren genau dort ein. Ohne
    diesen Griff würden alle Vorprüfungen auf der Fremddatei landen und jede
    Folgeladung den Kopf der echten Sync-Datei nie wieder lesen.
    """
    return versions.sync_ziel(dest)


def download_one(opener, href: str, name: str, dest: Path, pruefe_version: bool = False,
                 stopp: threading.Event | None = None, erlaubte_endung: str = ""):
    """Lädt genau eine Datei herunter (in eigenem Thread ausführbar).

    dest ist der Zielpfad INKLUSIVE Dateiname (ggf. mit Unterordner-Pfad).
    Geschrieben wird in eine Temp-Datei (.part) neben dem Ziel und am Ende
    atomar verschoben. Eine abgebrochene Übertragung hinterlässt damit nie
    eine "fertige" Datei; beim nächsten Sync wird sie erneut geladen.

    Mit pruefe_version wird eine bereits vorhandene Datei erneut geladen und
    per SHA-256 gegen den Cache abgeglichen (Silent Updates): Hat der Dozent
    ein Blatt mit gleichem Namen ersetzt, wird die alte Version als .v<N>-Backup
    gesichert und eine "[version]"-Zeile für die App ausgegeben.
    """
    if stopp is not None:
        # Jeder Worker-Thread bedient genau eine Datei; der Context lebt also
        # so lange wie der Vorgang, für den er gesetzt wird.
        _STOOP.stopp = stopp
    try:
        basis = dest
        cname = sanitize(name)
        sfx = filetypes.get_supported_extension(cname) or erlaubte_endung
        if sfx:
            dest = _sync_ziel(versions.dokument_ziel(basis.with_name(cname), href))
            if _is_valid_file(dest) and not pruefe_version and versions.ist_sync_eigentum(dest):
                print(f"  [überspringen] vorhanden: {dest.name}", flush=True)
                return True
            if _zuletzt_geprueft(dest, href, pruefe_version):
                return True

        meta, status, ctype = head_pdf(opener, href)
        # Der Server hat auch nach den Wiederholungen um Pause gebeten. Ein
        # GET jetzt würde genau das Gegenteil bewirken – also diesen einen
        # Lauf aussetzen und beim nächsten Sync erneut fragen.
        if status in _WARTBARE_HTTP_STATUS:
            print(f"  [fehler] Server gerade ausgelastet "
                  f"(HTTP {status}): {name}", flush=True)
            return False
        disp = ""
        if "filename=" in meta:
            disp = meta.split("filename=", 1)[1].split(";")[0].strip().strip('"')

        if not sfx:
            if disp:
                cname = sanitize(disp)
                sfx = filetypes.get_supported_extension(cname)
            if not sfx:
                sfx = filetypes.get_supported_extension(href.split("?")[0])

        raw_ctype = ctype.split(";")[0].strip().lower()
        if not sfx and raw_ctype in filetypes.MIME_TO_EXTENSION:
            sfx = filetypes.MIME_TO_EXTENSION[raw_ctype]

        if sfx and not cname.lower().endswith(sfx):
            cname = cname + sfx

        if sfx:
            dest = _sync_ziel(versions.dokument_ziel(basis.with_name(cname), href))
            if _is_valid_file(dest) and not pruefe_version and versions.ist_sync_eigentum(dest):
                print(f"  [überspringen] vorhanden: {dest.name}", flush=True)
                return True
            if _zuletzt_geprueft(dest, href, pruefe_version):
                return True

        # Der HEAD war ohnehin nötig (Erkennung von Name/Typ/Größe) – und er
        # hat uns die Validatoren mitgebracht. Stimmen sie mit dem lokal
        # gespeicherten Stand überein, ist die Datei unverändert: dann fällt
        # das GET komplett aus, also die eigentliche Übertragung. Vor dieser
        # Stelle wurde der Körper der Datei bei jedem Sync neu geladen und
        # erst danach per SHA-256 als identisch erkannt.
        lm, etag = _validatoren(meta)
        # Ausdrücklich AUCH bei `pruefe_version`: Genau dort wurde vorher jede
        # Übungsblatt-Ausgabe komplett heruntergeladen, nur um sie per SHA-256
        # als unverändert zu erkennen. Die Validatoren sagen dasselbe ohne den
        # Körper – und wenn der Server keine mitliefert, bleibt es bei der alten
        # Hash-Prüfung.
        if sfx and status == 200:
            schl = versions.hash_schluessel(dest)
            if gueltigkeit.gleicht(schl, dest, url=href, etag=etag, last_modified=lm):
                gueltigkeit.merke(schl, href, etag=etag, last_modified=lm,
                                  size=_content_length(meta))
                print(f"  [überspringen] unverändert (HEAD): {dest.name}", flush=True)
                return True

        # Frühausstieg für Medien: Ohne das wird das komplette Video erst
        # heruntergeladen und danach verworfen – und zwar bei JEDEM Sync
        # erneut, weil der "vorhanden"-Check an `if sfx` hängt und mp4 kein
        # sfx hat. Das war der Grund, warum das Überspringen länger dauerte
        # als der Download der PDFs daneben.
        if not sfx and filetypes.is_media_file(cname, raw_ctype):
            groesse = _content_length(meta)
            hinweis = f" ({groesse // (1024 * 1024)} MB)" if groesse > 0 else ""
            print(f"  [überspringen] Mediendatei{hinweis}: {cname}", flush=True)
            return True

        # Größengrenze, bevor überhaupt übertragen wird: Ein Semester-ZIP über
        # 15 MB wird nicht geladen und nicht entpackt. Steht die Größe nicht im
        # HEAD-Antwort, entscheidet derselbe Grenzwert weiter unten beim Lesen.
        gross = _content_length(meta)
        if downloadlimit.ist_zu_gross(gross):
            print(f"  [überspringen] zu groß "
                  f"({gross / (1024 * 1024):.0f} MB, Grenze "
                  f"{downloadlimit.grenze() / (1024 * 1024):.0f} MB): "
                  f"{cname}", flush=True)
            return True

        try:
            body = get_pdf(opener, href)
        except downloadlimit.ZuGrossError:
            print(f"  [überspringen] zu groß "
                  f"(Grenze {downloadlimit.grenze() / (1024 * 1024):.0f} MB, "
                  f"Größe unbekannt): {cname}", flush=True)
            return True
        if body is None:
            print(f"  [fehler] Download '{name}': Netzwerkfehler", flush=True)
            return False

        if _sieht_aus_wie_login_seite(body):
            raise SessionAbgelaufenFehler(
                "ILIAS lieferte eine Login-/Fehlerseite statt der Datei (Session abgelaufen)."
            )

        if not sfx:
            magic = filetypes.detect_magic_bytes(body[:16])
            if magic:
                sfx = magic
                if not cname.lower().endswith(sfx):
                    cname = cname + sfx
            elif raw_ctype.startswith("text/"):
                sfx = ".txt"
                if not cname.lower().endswith(sfx):
                    cname = cname + sfx
            else:
                print(f"  [überspringen] nicht unterstütztes Format: {cname or name} ({ctype or 'unbekannt'})", flush=True)
                return True

        dest = _sync_ziel(versions.dokument_ziel(basis.with_name(cname), href))
        if not body or (dest.suffix.lower() == ".pdf" and not body.startswith(b"%PDF")):
            print(f"  [fehler] Ungültiger Dateiinhalt ({len(body)} Bytes): {dest.name}", flush=True)
            return False

        dest.parent.mkdir(parents=True, exist_ok=True)
        tmp = _temp_download_path(dest)
        with open(tmp, "wb") as fh:
            fh.write(body)
            fh.flush()
            os.fsync(fh.fileno())
        ziel = _finish_download(tmp, dest, f"  [ok] {dest.name}", pruefe_version)
        # Die Validatoren des HEAD gehören zu genau diesem Inhalt; zusammen
        # mit dem Prüfzeitpunkt ist der nächste Lauf damit ohne Netz möglich.
        gueltigkeit.merke(versions.hash_schluessel(ziel), href,
                          etag=etag, last_modified=lm, size=len(body),
                          inhalt_sha256=versions.bytes_sha256(body))
    except SessionAbgelaufenFehler:
        raise
    except Exception as ex:
        print(f"  [fehler] Download '{name}': {ex}", flush=True)
        return False
    return True


def wait_for_container_items(page, timeout: float = 3.0) -> None:
    """Wartet, bis ILIAS-Objektzeilen gerendert sind – bricht ab, sobald sie da sind.

    Ersetzt den früheren Fix-Wait (2,5 s pro Seite): leere bzw. sofort gerenderte
    Seiten werden nicht mehr künstlich ausgebremst.
    """
    deadline = time.time() + timeout
    while time.time() < deadline:
        try:
            if page.locator(".il_ContainerItemTitle").count() > 0:
                return
        except Exception:
            return
        page.wait_for_timeout(750)


def _sammle_eintraege(page, url: str, visited: set, depth: int = 0) -> list[dict] | None:
    """Einen ILIAS-Ordner anfahren und alle Kopfzeilen in EINEM DOM-Pass lesen.

    Gibt die Datei- und Ordner-Einträge zurück, oder None, wenn die Seite
    nicht ladbar / bereits besucht war.

    Das Auslesen ist bewusst von der Übertragung getrennt: der Sync
    (`download_item_recursive`) und die Endungs-Ermittlung
    (`ermittle_kurs_endungen`) lesen damit denselben Kursbaum, ohne dass die
    Navigation doppelt implementiert – und ohne dass die Ermittlung auch nur
    eine Datei anfassen muss.
    """
    if url in visited:
        return None
    visited.add(url)
    if depth > 20:
        return None
    raw = navigationcache.sammle(page, url, goto_with_retry, wait_for_container_items,
                                 _retry_after_sekunden)
    if raw is None:
        print(f"  [fehler] Seite nicht ladbar: {url}")
        return None

    entries = []
    seen = set()
    for r in raw:
        try:
            href = r.get("href") or ""
            if not href:
                continue
            kind, ref = classify_link(href)
            if ref is None or ref in seen:
                continue
            seen.add(ref)
            txt = (r.get("text") or "").strip()
            # Der Dateiname aus dem aria-label ist der Name, den die Datei auf
            # der Platte hat. Der sichtbare Titel ist es nicht – er ist die
            # Endungslose Kurzfassung. Für einen Download ist der Unterschied
            # der Unterschied zwischen `Blatt.pdf` und `Blatt`.
            datei = _dateiname_aus_zeile(r)
            titel = sanitize(txt) if txt else str(ref)
            entries.append({"kind": kind, "ref": ref, "href": href,
                            "name": datei or titel,
                            "titel": titel,
                            "typ": (r.get("typ") or "").strip()})
        except Exception:
            continue
    return entries


def _dateiname_aus_zeile(r: dict) -> str:
    """Der echte Dateiname einer ILIAS-Zeile, oder "" wenn keiner dasteht.

    `aria-label="Aktionen für Blatt03.pdf"` ist die verlässlichste Quelle: Sie
    nennt genau den Namen, den die Datei im Repository trägt. Der Titel der
    Zeile ist dagegen die endungslose Anzeigename – und genau daran ist die
    Endungs-Ermittlung bisher gescheitert, weil weder Titel noch Link eine
    Endung tragen.
    """
    datei = str(r.get("datei") or "").strip()
    return sanitize(datei) if datei else ""


# Sprungdateien des ILIAS-Kursbaums. Ein Link auf `/goto.php?target=…` zeigt
# nicht auf eine Datei, sondern auf den nächsten Menüpunkt – die Endung `.php`
# sagt also nichts über den Inhalt aus.
_ILIAS_SPRUNG = ("goto.php", "ilias.php", "index.php", "login.php")


def _endung_von_ilias_eintrag(e: dict) -> str:
    """Die Endung eines ILIAS-Datei-Eintrags – ohne die Datei zu berühren.

    Zuerst der echte Dateiname aus dem ``aria-label`` der Zeile, dann der
    Dateityp aus den Zeileneigenschaften, zuletzt der Linktext und der
    ``href``. Diese Reihenfolge ist nicht willkürlich: In der ILIAS-Version
    der Uni Freiburg trägt der Titel die Endungslose Kurzfassung
    („Vorlesungsfolien-2026-04-20") und der href nur ein ``cmd=sendfile`` ohne
    Namen – beide führen auf ``ilias.php`` und damit auf nichts. Nur das
    ``aria-label`` nennt den Namen, den die Datei wirklich trägt.

    Der Dateityp („pdf" statt „.pdf") ist die schwächste Quelle und nur für
    Oberflächen gedacht, die kein ``aria-label`` mitbringen. Er wird nur
    akzeptiert, wenn er wie eine Endung aussieht – ein Eigenschaftstext wie
    „Anzahl Seiten: 27" darf keine Endung erfinden.

    Was übrig bleibt, ist lieber „unbekannt" als geraten: Eine Sprungdatei wie
    ``/goto.php?target=_file_1_1/download`` wird übersprungen, sonst hätte
    jede ILIAS-Bindung `.php` in der Liste stehen – eine Endung, die der Nutzer
    nie auswählen würde und die beim Speichern als Auswahl gelandet wäre.
    """
    for kandidat in (e.get("name") or "", e.get("href") or ""):
        text = str(kandidat)
        ohne_query = text.split("?", 1)[0].rsplit("/", 1)[-1].strip().lower()
        if ohne_query in _ILIAS_SPRUNG:
            continue
        ext = filetypes.endung_aus_name(text)
        if ext:
            return ext

    # Der Typ steht ohne Punkt: „pdf“, „docx“, „mp4“. Nur nehmen, was wirklich
    # wie eine Endung aussieht – sonst wird aus „Anzahl Seiten“ eine Endung.
    typ = str(e.get("typ") or "").strip().lower()
    if re.fullmatch(r"[a-z0-9][a-z0-9+._-]{0,9}", typ) and typ not in _ILIAS_SPRUNG:
        return f".{typ}"
    return ""


def ermittle_kurs_endungen(page, course_url: str, max_ordner: int = 400) -> set[str]:
    """Welche Dateiendungen hat dieser ILIAS-Kurs? Ohne einen Download.

    Läuft denselben Kursbaum ab wie der Sync, wertet aber nur die Namen der
    Datei-Einträge aus. Das ist der teuerste Fall der Ermittlung (navigieren,
    ja – aber nichts übertragen), deshalb begrenzt ``max_ordner`` den
    Durchlauf: ein Broken-Link-Baum soll den Aufrufer nicht ewig hängen lassen.

    Iterativ statt rekursiv, damit ein tiefer Baum nicht am Python-Recursion-
    Limit scheitert.
    """
    endungen: set[str] = set()
    besuchte: set[str] = set()
    stapel = [course_url]
    ordner = 0
    while stapel:
        if ordner >= max_ordner:
            print(f"  [i] Endungs-Ermittlung nach {ordner} Ordnern abgebrochen "
                  f"– Liste ist unvollständig.")
            break
        entries = _sammle_eintraege(page, stapel.pop(), besuchte)
        if entries is None:
            continue
        ordner += 1
        for e in entries:
            if e["kind"] == "file":
                ext = _endung_von_ilias_eintrag(e)
                if ext:
                    endungen.add(ext)
            elif e["kind"] in ("folder", "course", "group"):
                stapel.append(resolve_folder_url(e["href"]))
    print(f"  [i] {len(endungen)} Endung(en) in {ordner} ILIAS-Ordner(n) gefunden.")
    return endungen


def download_item_recursive(page, url: str, target_dir: Path, visited: set, depth: int,
                            sorter=None, folder_context: str = "",
                            fach_regeln: dict | None = None,
                            endungen_gesehen: set[str] | None = None,
                            opener=None, fehler: list[str] | None = None):
    """Lädt einen Ordner und seine Unterordner.

    ``endungen_gesehen`` sammelt nebenbei jede Endung, die dieser Lauf im
    Kursbaum angetroffen hat – auch die, die ``fach_regeln`` gerade aussortiert.
    Der Aufrufer schreibt das in den Endungen-Cache und hat damit die
    Datei-Regeln dieser Bindung ohne einen zweiten Durchlauf durch den Kurs
    aktuell. Kostet nur ein ``set.add`` je Eintrag.

    ``opener`` wird einmal pro Kurs aufgebaut und durch die Rekursion mit-
    geführt: pro Ordner neu zu bauen hieße, Cookie-Jar, Session-Lesung und
    SSL-Context für jede Ebene frisch von der Platte zu lesen.
    """
    ist_wurzel = fehler is None
    if fehler is None:
        fehler = []
    if url in visited:
        return
    entries = _sammle_eintraege(page, url, visited, depth)
    if entries is None:
        meldung = f"Ordner konnte nicht vollständig gelesen werden: {url}"
        if ist_wurzel:
            raise RuntimeError(meldung)
        fehler.append(meldung)
        return

    if endungen_gesehen is not None:
        for e in entries:
            if e["kind"] == "file":
                ext = _endung_von_ilias_eintrag(e)
                if ext:
                    endungen_gesehen.add(ext)

    # Phase 2: Dateien herunterladen (keine Navigation nötig, Seite bleibt stabil)
    # Pro Datei ein Thread mit hartem Timeout, damit hängende Server-Streams blockieren
    # Einmal pro Kurs – nicht pro Ordner (Cookie-Jar/Session/SSL neu aufbauen).
    if opener is None:
        opener, _ = http_opener()
    for e in entries:
        if e["kind"] != "file":
            continue
        name = e["name"]
        # Datei-Regeln der Quelle (Endungsauswahl, Stichwort-Ausschluss) – vor
        # dem Transfer, sonst spart der Filter nichts als Rechenzeit. Der
        # Ordner-Kontext zählt mit: "Loesungen/Blatt03.pdf" soll auch dann
        # rausfliegen, wenn nur der Ordnername das Stichwort trägt.
        grund = filetypes.datei_ueberspringen(
            f"{folder_context}/{name}", fach_regeln)
        if grund:
            print(f"  [überspringen] {name} ({grund})")
            continue
        if sorter is not None:
            dest = sorter.final_dest(folder_context, name)
        else:
            dest = target_dir / name
        pruefe_version = _ist_uebungs_ziel(folder_context, dest)
        if sorter is not None:
            uebung = (sorter.fach.get("ziel") or {}).get("uebung", "Uebungen")
            pruefe_version = dest.is_relative_to(sorter.cdir / uebung)
        endung = filetypes.endung_aus_name(name) if (fach_regeln or {}).get("endungen") is not None else ""
        q = queue.Queue()
        # Ein Event je Datei: Wird der Thread nach Ablauf der Wartefrist
        # verworfen, sagt niemand mehr Bescheid – ohne dieses Signal läuft er
        # bis zum letzten Byte weiter (bis zu 120 s Socket-Timeout) und
        # beschäftigt sich mit etwas, dessen Ergebnis niemand liest. Mit dem
        # Event endet er spätestens nach dem nächsten Chunk.
        stopp = threading.Event()

        def worker(e=e, name=name, dest=dest, pruefe_version=pruefe_version,
                   stopp=stopp, q=q, endung=endung):
            # e/name/dest/pruefe_version/stopp/q als Default-Argumente binden: Der
            # Thread läuft nach dem Timeout evtl. im Hintergrund weiter und darf
            # dann nicht die Werte der NÄCHSTEN Schleifeniteration sehen
            # (Closure-Capture-Race) – sonst landet sein Ergebnis in der Queue
            # der nächsten Datei.
            try:
                file_url = resolve_folder_url(e["href"])
                extra = {"erlaubte_endung": endung} if endung else {}
                r = download_one(opener, file_url, name, dest, pruefe_version, stopp, **extra)
                q.put(("ok", r))
            except SessionAbgelaufenFehler as ex:
                # Session weg => sofort den ganzen Sync abbrechen (kein Weiter-
                # rattern durch alle restlichen Dateien). Der Haupt-Thread führt
                # die Exception weiter nach oben.
                q.put(("abort", ex))
            except Exception as ex:
                q.put(("err", str(ex)))
        t = threading.Thread(target=worker, daemon=True)
        t.start()
        status = "timeout"
        try:
            status, wert = q.get(timeout=60)
        except queue.Empty:
            status = "timeout"
            print(f"  [überspringen] Download '{name}' dauerte zu lange (Timeout)", flush=True)
            # Abbruch signalisieren und kurz warten, bis der Thread reagiert
            # hat; er hinterlässt dann höchstens eine .part-Datei (nie eine
            # fertige) und ist mit der nächsten Datei nicht mehr beschäftigt.
            stopp.set()
            t.join(timeout=10)
            # Was zwischen Timeout und Abbruch noch angekommen ist, wird hier
            # ein letztes Mal gelesen. Sonst ginge genau das Signal verloren,
            # auf das der Sync wartet: eine abgelaufene Session, die als
            # ("abort", SessionAbgelaufenFehler) in der Queue steht und ohne
            # diese Abfrage stillschweigend überschielt würde.
            try:
                nachtrag, wert = q.get_nowait()
                status = nachtrag
            except queue.Empty:
                status = "timeout"
        if status == "abort":
            raise wert
        elif status == "timeout" or (status == "ok" and wert is False):
            fehler.append(f"Download nicht abgeschlossen: {name}")
        elif status == "err":
            # Ein Worker-Fehler darf nicht stillschweigend wie ein Timeout
            # behandelt werden – sonst sieht der Nutzer nur „übersprungen"
            # und nie, warum.
            fehler.append(f"{name}: {wert}")

    # Phase 3: Ordner rekursiv
    for e in entries:
        if e["kind"] not in ("folder", "course", "group"):
            continue
        if sorter is not None:
            # Mit Sorter: Ordner nur als Klassifizierungs-Kontext, nicht als Zielordner
            sub_dir = target_dir
            sub_ctx = f"{folder_context} {e['name']}".strip()
        else:
            # Ohne Sorter: ILIAS-Struktur spiegeln (altes Verhalten)
            sub_dir = target_dir / e["name"]
            sub_ctx = ""
        sub_dir.mkdir(parents=True, exist_ok=True)
        sub_url = resolve_folder_url(e["href"])
        download_item_recursive(page, sub_url, sub_dir, visited, depth + 1, sorter,
                                sub_ctx, fach_regeln, endungen_gesehen,
                                opener=opener, fehler=fehler)

    if ist_wurzel and fehler:
        raise RuntimeError(f"{len(fehler)} Fehler in ILIAS. " + " | ".join(fehler[:3]))


def cmd_login(pw):
    browser, context, page = ensure_logged_in(pw)
    page.goto(MEIN_BEREICH_URL, wait_until="domcontentloaded", timeout=45000)
    print("\nKurse (zur Kontrolle):")
    for c in get_courses(page):
        print(f"  - {c['name']}")
    context.close()
    browser.close()


def cmd_inspect(pw):
    """Diagnose-Modus: zeigt die echte Link-Struktur der eingeloggten Seite."""
    browser, context, page = ensure_logged_in(pw)
    page.goto(MEIN_BEREICH_URL, wait_until="domcontentloaded", timeout=45000)
    page.wait_for_timeout(1500)
    print("\n=== Persönlicher Bereich: relevante Links mit Strukturinformation ===")
    interesting = page.locator("a[href*='ref_id='], a[href*='_crs_'], a[href*='cmd=download'], a[href*='_file_']")
    cnt = interesting.count()
    for i in range(min(cnt, 40)):
        try:
            el = interesting.nth(i)
            href = el.get_attribute("href") or ""
            txt = el.inner_text().strip() or ""
            if txt.strip() and not href:
                continue
            print(f"- '{txt[:60]}' | {href[:110]}")
        except Exception:
            continue
    print("\n=== Vorhandene Formulare/Buttons auf der Seite ===")
    btns = page.locator("button, input[type=submit], a.btn")
    for i in range(min(btns.count(), 15)):
        try:
            el = btns.nth(i)
            print("-", (el.inner_text().strip() or el.get_attribute("value") or "")[:60])
        except Exception:
            continue
    context.close()
    browser.close()


def cmd_list(pw):
    browser, context, page = ensure_logged_in(pw)
    print("\nKurse:")
    for c in get_courses(page):
        print(f"  - {c['name']}  [{c['id']}]")
    context.close()
    browser.close()


def cmd_select(pw):
    browser, context, page = ensure_logged_in(pw)
    courses = get_courses(page)
    sel = select_courses_interactively(courses)
    if not sel:
        # Nichts Gültiges gewählt: Der bisherige Stand bleibt unangetastet.
        # Ein leerer Eintrag in config.json würde später als "alle Kurse"
        # gelesen – genau das sollte die ungültige Auswahl verhindern.
        print("[!] Keine Auswahl getroffen – config.json bleibt unverändert.")
        context.close()
        browser.close()
        return
    cfg = load_config()
    cfg["selected_courses"] = [
        {"id": c["id"], "name": c["name"]} for c in sel
    ]
    from iliascore.config import config_sperre
    with config_sperre():
        frisch = load_config()
        frisch["selected_courses"] = cfg["selected_courses"]
        save_config(frisch)
    print(f"[ok] {len(sel)} Kurs(e) gespeichert in config.json")
    context.close()
    browser.close()


def _abgabe_scan_ttl(abgabe_max_age: float | None) -> float:
    """Gültigkeit der Abgabe-Liste für einen Sync: 12 h, wenn nichts gesetzt.

    ``0`` bedeutet „bei jedem Sync neu scannen" und ist ein bewusster Wert –
    deshalb wird er hier NICHT auf 12 h aufgezogen.
    """
    from iliascore import ilias_abgabe
    if abgabe_max_age is None:
        return ilias_abgabe.ABGABE_SCAN_TTL_S
    return max(0.0, float(abgabe_max_age))


def download_course_sorted(page, course: dict, fach: dict, cfg: dict,
                           abgabe_max_age: float | None = None):
    """Lädt einen Kurs direkt sortiert (sorter-Modus) herunter."""
    import iliascore.organize as org
    from iliascore import ermittlung

    target_root = Path(os.path.expanduser(cfg["download_dir"]))
    sorter = org.Sorter(fach, target_root)
    sorter.cdir.mkdir(parents=True, exist_ok=True)
    cleanup_part_files(sorter.cdir)
    print(f"\n=== Fach: {course['name']} ===")
    gesehen: set[str] = set()
    cache_vorher = navigationcache.TREFFER
    download_item_recursive(
        page, course["url"], sorter.cdir, visited=set(), depth=0,
        sorter=sorter, folder_context="",
        fach_regeln=fach.get("dateiregeln") or None,
        endungen_gesehen=gesehen,
    )
    cache_treffer = navigationcache.TREFFER - cache_vorher
    if cache_treffer:
        print(f"[i] Navigation: {cache_treffer} unveränderte Ordner ohne Browser-Seitenaufbau geprüft.")
    # Der Kursbaum ist eben vollständig gelaufen. Was dabei an Endungen
    # aufgetaucht ist, kommt jetzt in den Endungen-Cache – ohne den Kurs ein
    # zweites Mal zu betreten. Genau das ist der Punkt: die Datei-Regeln der
    # App sollen den Bestand zeigen, ohne dass dafür irgendetwas erneut
    # abgefragt werden muss.
    eintrag = ermittlung.beobachte(fach, gesehen)
    if eintrag and eintrag.get("endungen"):
        print(f"[i] Datei-Regeln: {len(eintrag['endungen'])} Endung(en) in diesem "
              f"Kurs – {', '.join(eintrag['endungen'])}")

    # Opportunistischer Abgabe-Scan während des regulären Syncs:
    # Da Playwright bereits auf ILIAS angemeldet und auf der Kursseite ist, erfassen wir die Abgabeeinheiten
    # und Fristen direkt mit – ohne zusätzlichen Browserstart oder Login!
    try:
        from iliascore import ilias_abgabe
        if "ilias" in str(course.get("url", "")).lower():
            kurs_id = int(fach["id"])
            gruppe = fach.get("gruppe_id") or fach.get("tutorat")
            # Frischer Cache? Dann wird gar nicht erst gescannt.
            # Der Scan selbst öffnet das Abgabe-Panel, wartet auf Netzwerk und
            # DOM – zwei Requests plus Rendern, die bei jedem Sync pro Kurs
            # sonst oben drauf kämen, obwohl sich seit dem letzten Lauf nichts
            # getan hat. Die adaptive TTL (7 Tage bei leeren Kursen) greift
            # hier automatisch mit.
            frisch = ilias_abgabe.load_cached_abgabe_info(
                kurs_id, group_id=gruppe,
                max_age_seconds=_abgabe_scan_ttl(abgabe_max_age))
            if frisch is None:
                info = ilias_abgabe.inspect_course_abgaben(
                    page,
                    course_ref_id=kurs_id,
                    target_group_id_or_name=gruppe,
                )
                # Nur echte Funde speichern – ein leerer Scan darf den Cache
                # nicht 7 Tage lang sperren (Bug 55; inspect selbst macht das
                # schon, dieser zweite Aufruf hier ist bloß Bestandssicherung).
                if info.assignments:
                    ilias_abgabe.save_cached_abgabe_info(info)
                einheiten_txt = f"{len(info.assignments)} Einheit(en)" if info.assignments else "keine Einheiten"
                print(f"[i] Abgabe-Cache für {course['name']} im Hintergrund aktualisiert ({einheiten_txt}).")
            else:
                print(f"[i] Abgabe-Cache für {course['name']} noch aktuell – Scan übersprungen.")
    except Exception as e:
        # Ein Abgabe-Scan-Fehler darf den regulären Datei-Download niemals beeinträchtigen
        pass


def _schreibe_sync_marker(fach_id: int | None = None):
    """Meldet einen abgeschlossenen Sync über logs/letzter_sync.txt an die App.

    Die App (Menüleisten-Beobachter) nutzt die Datei, um nach einem extern
    gestarteten Sync (LaunchAgent/Daemon) automatisch die Übungsblätter zu
    scannen und neue Abgabetermine vorzuschlagen.
    """
    try:
        HERE.joinpath("logs").mkdir(exist_ok=True)
        marker = HERE.joinpath("logs/letzter_sync.txt")
        teil = f" fach={fach_id}" if fach_id else ""
        marker.write_text(f"{time.strftime('%Y-%m-%dT%H:%M:%S')}{teil}\n")
    except Exception:  # noqa: BLE001
        pass


def _ermittle_bindungen(faecher: list[dict], auto_login: bool = False,
                        nur_fehlende: bool = True, ttl: float | None = None,
                        refresh: bool = False, no_browser: bool = True) -> list[dict]:
    """Ermittle die Endungen der Bindungen – aufgerufen nach dem Sync.

    Nach dem Sync ist das nur noch der **Rückfall**: Die Quellen-Plugins legen
    das, was sie beim Auflisten gesehen haben, selbst im Cache ab
    (`ermittlung.beobachte`), und solange dieser Stand frisch ist, wird hier
    nichts angefasst. Übrig bleibt, was ein Plugin nicht melden konnte.

    Ein Fehler ist hier ausdrücklich **kein** Fehler: der Cache ist eine
    Information für die Oberfläche, kein Teil des Syncs. Deshalb wird hier
    nichts weitergegeben – der Aufrufer meldet höchstens eine Zeile.
    """
    from iliascore import ermittlung

    creds: dict[str, tuple[str, str]] = {}
    if auto_login:
        for q in sorted(quellen.plugins()):
            c = get_stdin_credentials(q)
            if c and c[0] and c[1]:
                creds[q] = c
    # `no_browser` gehört in `opts`, nicht in die kwargs von `ermittle_alle`.
    # Als kwargs übergeben, scheitert der Aufruf an einem TypeError – und den
    # fängt die except-Zeile unten stillschweigend ab. Beim Anlegen wurde
    # dadurch nie ermittelt, und die Oberfläche zeigte kommentarlos die
    # globale Liste.
    opts: dict = {"creds": creds, "no_browser": no_browser}
    kwargs: dict = {"nur_fehlende": nur_fehlende, "refresh": refresh}
    if ttl is not None:
        kwargs["ttl"] = ttl
    try:
        return ermittlung.ermittle_alle(faecher, opts=opts, **kwargs)
    except Exception as e:  # noqa: BLE001
        print(f"[i] Endungen konnten nicht ermittelt werden: {e}")
        return []


def _melde_ermittlung(bericht: dict) -> None:
    """Eine Zeile über den ermittelten Stand – oder über seinen Fehler."""
    if bericht.get("fehler"):
        print(f"[i] Endungen für '{bericht.get('fach')}' nicht ermittelt: "
              f"{bericht['fehler']}")
    elif bericht.get("anzahl"):
        print(f"[i] Datei-Regeln: {bericht.get('fach')} kennt "
              f"{bericht['anzahl']} Endung(en) – {', '.join(bericht['endungen'])}")


def _host_von_fach(fach: dict) -> str:
    """Host eines Fachs – kommt jetzt aus dem Quellen-Plugin."""
    return quellen.host_von(fach)


def _quellen_label(quelle: str) -> str:
    try:
        return quellen.plugin(quelle).QUELLE["label"]
    except Exception:  # noqa: BLE001
        return quelle


def _abgabe_orte_raeumen(cfgmod, cfg, nach_quelle) -> tuple[bool, list[str]]:
    """Bringt gespeicherte Abgabe-Orte auf die neue Form: Herkunft ergänzen,
    Duplikate zusammenfalten.

    Zwei Fälle, beide aus der Zeit vor den Abgabe-Möglichkeiten:

    * Ein Abgabe-Ort ohne `quelle_bindung`. Er lässt sich über seine Kurs-ID der
      Material-Quelle zuordnen – sonst findet die Oberfläche ihn nicht wieder,
      weil sie nach dem Schlüssel sucht.
    * Mehrfach derselbe Ort. Der Knopf „Hinzufügen" hat bei jedem Klick eine
      neue Bindung angelegt, also steht bis zu dreimal derselbe Kurs dort.

    Zusammengefaltet wird nur, was denselben Schlüssel hat, also wirklich
    dasselbe meint. `aktiv` wandert auf den, der es trägt – der Upload darf
    nicht still auf einen anderen zeigen.
    """
    geaendert = False
    hinweise: list[str] = []
    for f in cfg.get("fach", []):
        if not isinstance(f, dict):
            continue
        ziele = cfgmod.fach_abgaben(f)
        if not ziele:
            continue

        # 1. Herkunft aus der Kurs-ID erraten, wenn sie fehlt.
        for z in ziele:
            if z.get("quelle_bindung"):
                continue
            plattform = z.get("abgabe")
            quelle = next((q for q, p in nach_quelle.items() if p == plattform), None)
            quellen = [q for q in cfgmod.fach_quellen(f)
                       if quelle and q.get("quelle") == quelle]
            treffer = [q for q in quellen if q.get("kurs_id") == z.get("kurs_id")]
            if len(treffer) == 1:
                z["quelle_bindung"] = cfgmod.quelle_bindung_id(f, treffer[0])
                geaendert = True
            elif len(quellen) == 1 and not treffer:
                # Der Abgabe-Ort zeigt auf einen Kurs, aus dem dieses Fach gar
                # nichts lädt. Bei genau einer ILIAS-Quelle gibt es nur eine
                # sinnvolle Deutung: es war der alte, vor der Trennung
                #implicit gesetzte Ort. Ihn auf die Quelle zu ziehen ist
                # dasselbe, was heute jeder neue Abgabe-Ort bekommt.
                quelle_b = quellen[0]
                z["quelle_bindung"] = cfgmod.quelle_bindung_id(f, quelle_b)
                if z.get("kurs_id") != quelle_b.get("kurs_id"):
                    # Erst die alte ID merken, dann überschreiben – sonst
                    # nennt der Hinweis die neue statt der alten Kurs-ID.
                    alte_id = z.get("kurs_id")
                    z["kurs_id"] = quelle_b.get("kurs_id")
                    hinweise.append(
                        f"{f.get('name')}: Abgabe-Ort zeigte auf Kurs "
                        f"{alte_id} – jetzt auf den ILIAS-Kurs der "
                        f"Material-Quelle")
                geaendert = True

        # 2. Ziele, deren Quelle nicht (mehr) existiert, sind tot: Die Karte
        #    zeigt nur, was aus vorhandenen Quellen entsteht, also ist dieser
        #    Eintrag von keiner Seite mehr erreichbar. Er bleibt auch nicht
        #    liegen, wenn eine Quelle später mal zufällig dieselbe Kennung
        #    bekäme – sonst taucht ein Abgabe-Ort wieder auf, den der Nutzer
        #    längst entfernt hat.
        vorher = list(ziele)
        ziele = [z for z in ziele
                 if not z.get("quelle_bindung")
                 or cfgmod.quelle_bindung_via_id(f, z["quelle_bindung"]) is not None]
        if len(ziele) != len(vorher):
            for z in vorher:
                if z not in ziele:
                    hinweise.append(f"{f.get('name')}: Abgabe-Ort ohne Quelle "
                                    f"entfernt [{cfgmod.abgabe_moeglichkeit_key(f, z)}]")
            geaendert = True

        # 3. Doppelte Schlüssel zusammenfalten.
        behalten: list[dict] = []
        for z in ziele:
            schluessel = cfgmod.abgabe_moeglichkeit_key(f, z)
            vorhanden = next((b for b in behalten
                              if cfgmod.abgabe_moeglichkeit_key(f, b) == schluessel), None)
            if vorhanden is None:
                behalten.append(z)
                continue
            # Zusammenfalten: Der Duplikat-Eintrag geht in den bereits
            # behaltenen über – aber die aktiv-Markierung darf dabei nicht
            # verloren gehen (sonst wäre ein aktiver Abgabe-Ort danach tot).
            war_aktiv = vorhanden.get("aktiv") or z.get("aktiv")
            vorhanden.update({k: v for k, v in z.items() if k != "id"})
            if war_aktiv:
                vorhanden["aktiv"] = True
            else:
                vorhanden.pop("aktiv", None)
            hinweise.append(f"{f.get('name')}: doppelter Abgabe-Ort "
                            f"{z.get('abgabe')} [{schluessel}] entfernt")
            geaendert = True
        # Vergleich mit dem Stand von heute – nicht mit der Zwischenliste,
        # sonst merkt sich das Aufraeumen sein eigenes Wegsortieren nicht.
        if behalten != vorher:
            f["abgaben"] = behalten
        # Ein Abgabe-Ort, dessen Quelle fehlt, darf nicht als gewählt dastehen.
        if cfgmod.abgabe_aus_pflegen(f):
            hinweise.append(f"{f.get('name')}: gewählter Abgabe-Ort war verwaist "
                            f"– jetzt kein Abgabe-Ort")
            geaendert = True
    return geaendert, hinweise


def _abgabe_orte_vervollstaendigen(cfgmod, cfg) -> bool:
    """Ergänzt für Altbestände einen selbständigen Abgabe-Ort.

    Ein Fach aus der Zeit vor den mehreren Quellen hat nur eine – und die war
    implizit der Abgabe-Ort. Ohne diese Markierung hätte es nach der Umstellung
    zwar noch den Abgabe-Reiter, aber keinen Ort zum Hochladen: der Upload
    scheitert erst, wenn der Nutztzt ihn wirklich braucht.

    Migriert wird nur, was den Schlüssel noch gar nicht hat (Altbestand vor
    der Umstellung). Ein leerer `abgaben`-Schlüssel heißt „frisch angelegt,
    noch nichts gewählt" und bleibt leer – der Nutzer stellt den Abgabe-Ort
    selbst ein. Dasselbe gilt für eine bewusst auf „kein Abgabe-Ort" gestellte
    Auswahl: sie zu überschreiben hieße, die Entscheidung rückgängig zu machen.
    """
    try:
        from iliascore import abgaben
        nach_quelle = {m.ABGABE.get("quelle"): m.ABGABE["abgabe"]
                        for m in abgaben.plugins().values()}
    except Exception:  # noqa: BLE001 - Registry kaputt: nichts erfinden
        return False
    aufgeraeumt, hinweise = _abgabe_orte_raeumen(cfgmod, cfg, nach_quelle)
    for hinweis in hinweise:
        print(f"     {hinweis}")
    geaendert = aufgeraeumt
    for f in cfg.get("fach", []):
        if not isinstance(f, dict):
            continue
        if cfgmod.abgabe_aus(f):
            # Ausdrückliche Entscheidung – die bleibt.
            continue
        if f.get("abgaben") is not None:
            # Der Schlüssel ist da (auch leer): gewählt oder „noch nicht",
            # aber nicht Altbestand. Hier nachzuschieben würde jedem frisch
            # angelegten Fach ILIAS als Abgabe unterjubeln.
            continue
        for q in cfgmod.fach_quellen(f):
            plattform = nach_quelle.get(q.get("quelle"))
            if plattform:
                daten = {k: q[k] for k in ("kurs_id", "link", "felder") if k in q}
                # Die Herkunft mitnotieren: sie ist die Identität des
                # Abgabe-Ortes. Ohne sie wäre später nicht mehr
                # unterscheidbar, ob ein zweiter ILIAS-Eintrag dazugekommen
                # ist oder derselbe noch einmal eingetragen wurde.
                daten["quelle_bindung"] = cfgmod.quelle_bindung_id(f, q)
                cfgmod.add_abgabe_bindung(f, plattform, daten)
                # Lesbarer Rückwärts-Kompatibilitätsmarker für ältere App- und
                # CLI-Stände. Die aktive Wahrheit ist trotzdem `abgaben`.
                q["abgabe"] = True
                geaendert = True
                break
    return geaendert


def _registriere_quellendatei(name: str, status: str, pfad: Path) -> None:
    """Nur wirklich geschriebene Quelldateien als Sync-Bestand erfassen."""
    if status in {"neu", "version"}:
        versions.registriere_bestand(Path(pfad))


def cmd_sync(pw, all_courses: bool, faechtner: bool = False, fach_id: int | None = None,
             auto_login: bool = False, no_browser_fallback: bool = False,
             abgabe_max_age: float | None = None) -> int:
    """`abgabe_max_age` steuert den Opportunitäts-Scan der Abgabe-Liste je Kurs:
    Sekunden bis zum Neuladen, **0 = bei jedem Sync**, None = 12 h (Standard)."""
    cfg = load_config()
    gescheitert = False

    if faechtner:
        faecher = cfg.get("fach", [])
        if not faecher:
            print("[!] Keine Fächer konfiguriert (run.py fach add --id ... --name ...).")
            return 1
        if fach_id is not None:
            faecher = [f for f in faecher if int(f.get("id", 0)) == int(fach_id)]
            if not faecher:
                ids = ", ".join(str(f.get("id")) for f in cfg.get("fach", []))
                print(f"[fehler] Kein Fach mit ID {fach_id} gefunden. Konfiguriert: {ids}")
                return 1

        print(f"[i] {len(faecher)} Fach/Fächer werden heruntergeladen nach: {cfg['download_dir']}")

        # Quellenweise gruppieren – jede Quelle baut ihre Sitzung einmal auf und
        # meldet selbst, ob etwas schiefging. Reihenfolge = Registry-Reihenfolge.
        #
        # Die Gruppierung macht iliascore.config, nicht dieser Ort: sie ist
        # die einzige Stelle, die ein Fach in seine Quellen-Bindungen zerlegt,
        # und sie gilt genauso für cmd_fach, cmd_abgabe und den Scheduler.
        import iliascore.config as cfgmod
        nach_quelle = cfgmod.gruppiere_nach_quelle(faecher)

        # Fächer, deren Quelle kein Plugin mehr ist, dürfen nicht stillschweigend
        # verschwinden – config.json wird nie mutiert (§4.4).
        bekannte = quellen.plugins()
        for quelle in list(nach_quelle):
            if quelle in bekannte:
                continue
            print(f"[fehler] Unbekannte Quelle {quelle!r} im Fach "
                  f"'{nach_quelle[quelle][0].get('name')}' – übersprungen. "
                  "Lösche das Fach oder lege die Quelle als Plugin in "
                  "iliascore/quellen/ ab.")
            gescheitert = True
            del nach_quelle[quelle]

        def _reihenfolge(q: str) -> tuple[int, str]:
            try:
                return (quellen.plugin(q).QUELLE["reihenfolge"], q)
            except Exception:  # noqa: BLE001
                return (999, q)

        for quelle in sorted(nach_quelle, key=_reihenfolge):
            quelle_faecher = nach_quelle[quelle]
            opts = {
                # Zugangsdaten nur, wenn für DIESE Quelle hinterlegt; sonst
                # läuft sie mit ihrer vorhandenen Sitzung bzw. anonym. Jede
                # Quelle bekommt ihr eigenes Passwort – nicht das der Nachbarn.
                "creds": get_stdin_credentials(quelle) if auto_login else ("", ""),
                "pw": None,
                # Übersprungene Nutzerdateien bleiben außerhalb des Besitzstands.
                "on_file": _registriere_quellendatei,
                "no_browser": no_browser_fallback,
                # Wie oft der Abgabe-Scan je Kurs laufen darf (Sekunden, 0 =
                # immer). Die App spielt hier ihre Einstellung ein; ohne
                # Argument gilt der alte 12-h-Wert.
                "abgabe_max_age": _abgabe_scan_ttl(abgabe_max_age),
            }
            if not quellen.sync_quelle(quelle_faecher, cfg, opts):
                gescheitert = True
            # Rückfall: Was beim Sync **nicht** beobachtet wurde – also eine
            # Quelle, die nicht mitzählt, oder ein Lauf, der abgebrochen wurde
            # – wird hier nachermittelt. Alles, was die Plugins gemeldet haben,
            # ist frisch und wird übersprungen. `faecher` (nicht
            # `quelle_faecher`) ist bewusst richtig: der Cache-Schlüssel wird
            # aus Fach + Bindung gebaut, und aus einer Plugin-Sicht allein käme
            # ein anderer heraus.
            for bericht in _ermittle_bindungen(
                    cfgmod.faecher_mit_quelle(faecher, quelle), auto_login):
                _melde_ermittlung(bericht)

        # Erfolgs-Marker nur bei einem fehlerfreien Lauf: Der App-/Daemon-Dedup
        # (".autosync_ausgefuehrt.json") verlässt sich auf den Exit-Code 0, und
        # "Letzter Sync" darf bei einem abgebrochenen Lauf nicht als Erfolg gelten.
        if not gescheitert:
            _schreibe_sync_marker(fach_id)
        # Hash-Cache von verwaisten Zielpfaden befreien (gelöschte Fächer/Dateien).
        _ = versions.aufraeumen()
        print("\nFertig.")
        return 1 if gescheitert else 0

    # Ohne --faechtner (ausgewählte Kurse) wird ein Browser gebraucht;
    # öffne eine eigene Playwright-Instanz, falls nicht übergeben.
    if pw is None:
        with sync_playwright() as pw_inner:
            return cmd_sync(pw_inner, all_courses, faechtner, fach_id, auto_login,
                           no_browser_fallback, abgabe_max_age=abgabe_max_age)

    if all_courses:
        cfg["selected_courses"] = []
    browser, context, page = ensure_logged_in(pw, auto_login=auto_login,
                                              no_browser_fallback=no_browser_fallback)

    if cfg["selected_courses"]:
        courses = cfg["selected_courses"]
        # URLs nachladen
        all_courses_list = get_courses(page)
        by_id = {c["id"]: c for c in all_courses_list}
        for c in courses:
            if c["id"] in by_id:
                c["url"] = by_id[c["id"]]["url"]
    else:
        print("[i] Keine Kurse ausgewählt => lade ALLE")
        courses = get_courses(page)

    if not courses:
        print("[!] Keine Kurse gefunden.")
        context.close()
        browser.close()
        sys.exit(1)

    print(f"[i] {len(courses)} Kurs(e) werden heruntergeladen nach: {cfg['download_dir']}")
    for c in courses:
        if "url" not in c or not c.get("url"):
            # Gespeicherter Kurs ohne (nachladbare) URL – z.B. nicht mehr in
            # der aktuellen Kursliste (Semesterwechsel/Archivierung).
            print(f"[überspringen] Kurs {c.get('name', c.get('id'))}: keine URL gefunden.")
            continue
        try:
            download_course(page, c, cfg)
        except SessionAbgelaufenFehler as e:
            # Abgelaufene Session: Der Rest des Laufs wäre ins Leere gelaufen –
            # sauber schließen und mit Fehlercode beenden (Exit-Code 0 wäre eine
            # Lüge gegenüber App/Daemon-Dedup).
            print(f"[fehler] Session abgelaufen bei '{c.get('name')}': {e}")
            context.close()
            browser.close()
            return 1
        except Exception as e:
            print(f"[fehler] Kurs {c.get('name')}: {e}")
            gescheitert = True
    context.close()
    browser.close()
    # Hash-Cache von verwaisten Zielpfaden befreien (gelöschte Kurse/Dateien).
    _ = versions.aufraeumen()
    print("\nFertig.")
    # Exit-Code für den Aufrufer (App/Daemon): None würde sys.exit(None) zu 0
    # machen und einen fehlgeschlagenen Lauf als Erfolg melden.
    return 1 if gescheitert else 0


def cmd_kurse(pw, auto_login=False, no_browser_fallback=False) -> int:
    """Holt die Kursliste von der Website und speichert sie in config.json.

    Rückgabe 0 = Kursliste aktualisiert, 1 = nicht möglich (kein Login oder
    keine Kurse gefunden). Eine leere Antwort ist ausdrücklich kein Erfolg:
    Sonst überschriebe ein kaputter Seitenaufbau den letzten brauchbaren
    Offline-Stand, und die App zeigte einen leeren Kurs-Picker, ohne zu sagen,
    warum (Bug 125).
    """
    import iliascore.config as cfgmod

    try:
        browser, context, page = ensure_logged_in(pw, auto_login=auto_login,
                                                  no_browser_fallback=no_browser_fallback)
    except AutoLoginFehler as e:
        print(f"[fehler] {e}")
        # Ohne Login die gespeicherte Offline-Liste nennen – die App zeigt sie
        # im Kurs-Picker weiterhin an, damit der Dialog nicht leer ist.
        from iliascore.quellen.ilias import _offline_kurse
        _offline_kurse()
        return 1
    try:
        kurse = get_courses(page)
    finally:
        context.close()
        browser.close()
    if not kurse:
        # Die Anmeldung hat geklappt, aber die Mitgliederübersicht lieferte
        # nichts. Häufigste Gründe: noch keine Kurse belegt, die Seite hat
        # (noch) einen anderen Aufbau, oder der Kursbaum steht nicht unter
        # „Mein Bereich“. Der alte Snapshot bleibt stehen – er ist besser als
        # eine leere Liste.
        print("[fehler] Keine Kurse in deiner ILIAS-Kursliste gefunden. "
              "Prüfe unter „Mein Bereich → Meine Kurse und Gruppen“, ob dort "
              "Kurse stehen. Die zuletzt gespeicherte Liste bleibt erhalten.")
        from iliascore.quellen.ilias import _offline_kurse
        _offline_kurse()
        return 1
    cfg = cfgmod.load_config()
    cfgmod.save_kurse(cfg, kurse)
    print(f"[ok] {len(kurse)} Kurse gespeichert in config.json (Offline-Snapshot).")
    for c in kurse:
        print(f"  - {c['name']}  [{c['id']}]")
    return 0


def cmd_endungen(args) -> int:
    """Ermittelte Dateiendungen je Quellen-Bindung.

    Schnittstelle für die Datei-Regeln der App. Ohne Fach-Angabe wird nur der
    Cache gelesen – das ist der Normalfall beim Programmstart und kostet
    keinen einzigen Netzaufruf. Mit ``--id``/``--name`` wird ermittelt, wenn
    der Stand fehlt oder älter als ``--max-age`` ist.

    Exit-Code bleibt bewusst 0: eine nicht ermittelbare Bindung ist kein
    Programmfehler, sondern ein Zustand, den die Oberfläche als Hinweis
    darstellt. Nur ``--refresh`` ist ein echter Arbeitsauftrag, und auch dort
    entscheidet der Erfolg der Quelle, nicht der Aufruf.
    """
    import iliascore.config as cfgmod
    from iliascore import ermittlung

    cfg = cfgmod.load_config()
    faecher = cfg.get("fach") or []

    # Nur lesen, wenn niemand eine Neuermittlung verlangt hat. Beim
    # Programmstart der App ist genau das der Fall – ein Netzaufruf für eine
    # Liste, die der Sync vorhin schon erzeugt hat, wäre Verschwendung.
    ermitteln = bool(args.refresh or args.max_age is not None
                     or args.id is not None or args.name)

    ziele: list[tuple[dict, dict]] = []
    for fach in faecher:
        if args.id is not None and str(fach.get("id")) != str(args.id):
            continue
        if args.name and str(fach.get("name", "")).strip().lower() != str(args.name).strip().lower():
            continue
        for bindung in cfgmod.fach_quellen(fach):
            quelle = str(bindung.get("quelle") or "")
            if args.quelle and quelle != args.quelle:
                continue
            kennung = cfgmod.quelle_bindung_id(fach, bindung)
            if args.bindung and kennung != str(args.bindung):
                continue
            if not quellen.kann_endungen_ermitteln(quelle):
                continue
            ziele.append((fach, bindung))

    if (args.id is not None or args.name) and not ziele:
        print(f"[fehler] Fach {args.id or args.name!r} nicht gefunden oder ohne "
              f"Bindung, die Endungen ermitteln kann.", file=sys.stderr)
        return 1

    opts = {
        # Zugangsdaten je Quelle – ILIAS-Daten dürfen nicht bei Nextcloud
        # landen. `ermittlung` löst sie pro Bindung auf. Nur wenn überhaupt
        # ermittelt wird (sonst wird stdin nie angerührt – ein lesbarer
        # Terminal-stdin würde sonst blockieren, bis EOF kommt).
        "creds": ({q: get_stdin_credentials(q) for q in sorted(quellen.plugins())}
                  if ermitteln else {}),
        "pw": None,
        "no_browser": bool(args.no_browser),
    }
    ttl = args.max_age if args.max_age is not None else ermittlung.TTL_STD

    bericht: list[dict] = []
    for fach, bindung in ziele:
        eintrag = (ermittlung.ermittle(fach, bindung, opts, ttl=ttl,
                                       refresh=bool(args.refresh))
                   if ermitteln else ermittlung.stand(fach, bindung))
        bericht.append({
            "fach": str(fach.get("name") or ""),
            "fach_id": fach.get("id"),
            "quelle": str(bindung.get("quelle") or ""),
            "bindung": cfgmod.quelle_bindung_id(fach, bindung),
            "endungen": eintrag.get("endungen"),
            "typen": eintrag.get("typen") or [],
            "geprueft": eintrag.get("geprueft") or 0.0,
            "fehler": eintrag.get("fehler"),
            "veraltet": bool(eintrag.get("veraltet")),
            "unterstuetzt": bool(eintrag.get("unterstuetzt")),
        })

    if args.json:
        print(json.dumps({"bindungen": bericht}, ensure_ascii=False, indent=2))
        return 0

    if not bericht:
        print("[i] Keine Bindung mit Endungs-Ermittlung gefunden.")
        return 0
    for b in bericht:
        # Drei Zustände, nicht zwei: `null` heißt "noch nicht ermittelt",
        # `[]` heißt "ermittelt, aber die Quelle hat nichts gefunden". Beides
        # zusammenzuwerfen würde ein leeres Share wie einen Fehler melden.
        endungen = b["endungen"]
        if b["fehler"]:
            zustand = f"nicht ermittelt ({b['fehler']})"
        elif endungen is None:
            zustand = "noch nicht ermittelt (Cache leer – 'endungen --refresh')"
        elif not endungen:
            zustand = "ermittelt, aber nichts gefunden"
        else:
            zustand = f"{len(endungen)}: {', '.join(endungen)}"
        if b["veraltet"]:
            zustand += "  (veraltet)"
        print(f"{b['fach']} [{b['quelle']}#{b['bindung'] or '0'}]: {zustand}")
    return 0

    if not bericht:
        print("[i] Keine Bindung mit Endungs-Ermittlung gefunden.")
        return 0
    for b in bericht:
        stand_ = ", ".join(b["endungen"] or [])
        zustand = (f"nicht ermittelt ({b['fehler']})" if b["fehler"]
                   else (f"{len(b['endungen'])}: {stand_}" if b["endungen"]
                         else "leer (keine Dateien gefunden)"))
        print(f"{b['fach']} [{b['quelle']}#{b['bindung'] or '0'}]: {zustand}")
    return 0


def cmd_quellen(args) -> int:
    """Quellen-Plugins anzeigen und einzelne Logins testen.

    ``list --json`` ist die Schnittstelle zur App: sie liefert Label, Symbol,
    Farbe, Formularfelder und Fähigkeiten jeder Quelle. Neue Quellen tauchen
    hier automatisch auf, ohne dass die App neu gebaut werden muss.
    """
    unterbefehl = getattr(args, "quellen_cmd", None) or "list"

    if unterbefehl == "fehler":
        fehler = quellen.fehler()
        if not fehler:
            print("[ok] Alle Quellen-Plugins erfüllen den Vertrag.")
            return 0
        for modul, meldung in sorted(fehler.items()):
            print(f"[fehler] {modul}: {meldung}")
        return 1

    if unterbefehl == "test-login":
        quelle = args.quelle
        try:
            mod = quellen.plugin(quelle)
        except KeyError as e:
            print(f"[fehler] {e}")
            return 1
        pruefer = getattr(mod, "pruefe_login", None)
        if not callable(pruefer):
            print(f"[i] {_quellen_label(quelle)} braucht keine Anmeldung.")
            return 0
        user, passwort = args.benutzer, args.passwort
        if not (user and passwort):
            user, passwort = get_stdin_credentials(quelle)
        if not (user and passwort):
            print("[fehler] Keine Zugangsdaten (--benutzer/--passwort oder stdin).")
            return 1
        try:
            ok, meldung = pruefer((user, passwort))
        except Exception as e:  # noqa: BLE001
            print(f"[fehler] {_quellen_label(quelle)}: {e}")
            return 1
        print(f"[{'ok' if ok else 'fehler'}] {meldung}")
        return 0 if ok else 1

    # list
    if getattr(args, "json", False):
        print(json.dumps({"quellen": quellen.metadaten()}, ensure_ascii=False, indent=2))
        return 0
    plugins = quellen.plugins()
    if not plugins:
        print("[!] Keine Quellen gefunden.")
        return 1
    print(f"[i] {len(plugins)} Quelle(n):")
    for q, mod in plugins.items():
        info = mod.QUELLE
        felder = ", ".join(f["typ"] for f in info["felder"])
        print(f"  {info['label']:<12} [{q}]  Anmeldung: {info['auth']}")
        print(f"               Felder: {felder}")
        print(f"               Fähigkeiten: {', '.join(info['faehigkeiten'])}")
    return 0


def _felder_aus_args(args) -> dict:
    """--feld key=wert (mehrfach) als Dict; leer, wenn keiner angegeben wurde."""
    felder: dict = {}
    for eintrag in getattr(args, "feld", None) or []:
        key, _, wert = str(eintrag).partition("=")
        key = key.strip()
        if key:
            felder[key] = wert.strip()
    return felder or None


def _dateiregeln_aus_args(args) -> dict | None:
    """--endungen / --ausschluss als Datei-Regeln; None, wenn keines benutzt wurde.

    Nur was tatsächlich genannt wurde, kommt ins Dict. `--endungen ""` heißt
    dagegen ausdrücklich "keine Dateien" und ist ein leeres Dict mit
    gesetztem Schlüssel – das darf nicht als "unverändert" durchrutschen.
    """
    from iliascore.filetypes import normalisiere_endungen, normalisiere_stichworte

    regeln: dict = {}
    endungen = getattr(args, "endungen", None)
    if endungen is not None:
        regeln["endungen"] = normalisiere_endungen(
            [e for e in str(endungen).split(",") if e.strip()])
    ausschluss = getattr(args, "ausschluss_stichworte", None)
    if ausschluss is not None:
        regeln["ausschluss_stichworte"] = normalisiere_stichworte(
            [w for w in str(ausschluss).split(",") if w.strip()])
    if getattr(args, "include_stichworte", None) is not None:
        regeln["include_stichworte"] = bool(getattr(args, "include_stichworte"))
    elif getattr(args, "ausschluss_stichworte_invert", None) is not None:
        regeln["include_stichworte"] = bool(
            getattr(args, "ausschluss_stichworte_invert")
        )
    return regeln or None


def _loese_kurs_id(mod, angabe: str) -> int | None:
    """--kurs <ID|Name> -> Fach-ID über die Kursliste der Quelle."""
    text = str(angabe).strip()
    if text.isdigit():
        return int(text)
    if not hasattr(mod, "list_eintraege"):
        print(f"[!] {_quellen_label(mod.QUELLE['quelle'])} hat keine Kursliste – "
              "bitte die numerische ID angeben.")
        return None
    treffer = [
        k for k in mod.list_eintraege()
        if text.lower() in str(k.get("name", "")).lower()
    ]
    if not treffer:
        print(f"[!] Kein Kurs '{text}' gefunden.")
        return None
    if len(treffer) > 1:
        print(f"[!] Mehrere Kurse passen zu '{text}':")
        for k in treffer[:15]:
            print(f"     [{k['id']}] {k.get('name')}")
        return None
    return int(treffer[0]["id"])


def _quelle_und_kurs(cfgmod, cfg, args):
    """Quelle, Kurs-ID und Zusatzfelder aus den Aufruf-Argumenten bestimmen.

    Gemeinsam für `fach add` (legt das Fach an) und `fach quelle-hinzu` (hängt
    eine weitere Bindung an ein bestehendes Fach) – beide nehmen dieselben
    Argumente, und eine Abweichung zwischen beiden umginge genau die Prüfung,
    die einen Nextcloud-Link als "Website" verhindert.

    None zurückgeben heißt: die Meldung ist schon gedruckt.
    """
    felder = _felder_aus_args(args)
    quelle = args.quelle

    # --ohne-erkennung: die Link-Erkennung bleibt AUS – das Flag soll die
    # explizite --quelle erzwingen, nicht die Erkennung erst recht starten
    # (früher führte `quelle = None` direkt in den Erkennungs-Ast).
    if args.ohne_erkennung:
        if quelle is None or quelle == "auto":
            # Ohne erkennen und ohne explizite Quelle gilt der Standard.
            quelle = "ilias"
        elif not args.link and not args.id and args.kurs is None:
            print(f"[!] {_quellen_label(quelle)} braucht einen Link (--link) "
                  "oder eine Kurs-ID (--id/--kurs).")
            return None

    # --link: Quelle aus dem Link ableiten, wenn nicht explizit genannt.
    # Eine explizit genannte Quelle muss den Link aber akzeptieren –
    # sonst speichert man z. B. einen Nextcloud-Link als "Website".
    elif args.link:
        erkannt = quellen.erkenn_quelle(args.link)
        if quelle is None or args.quelle == "auto":
            if erkannt is None:
                print("[!] Dieser Link wird von keiner Quelle unterstützt. "
                      "Bekannte Quellen: "
                      + ", ".join(m.QUELLE["label"] for m in quellen.plugins().values()))
                return None
            quelle = erkannt.QUELLE["quelle"]
        elif erkannt is not None and erkannt.QUELLE["quelle"] != quelle:
            print(f"[!] Der Link gehört zu {erkannt.QUELLE['label']}, "
                  f"nicht zu {_quellen_label(quelle)}.")
            return None
    elif quelle is None:
        # Kein Link: dann braucht die Quelle eine Kurs-ID (--id oder --kurs).
        quelle = "ilias"
    elif not args.id and args.kurs is None:
        print(f"[!] {_quellen_label(quelle)} braucht einen Link (--link) "
              "oder eine Kurs-ID (--id/--kurs).")
        return None

    try:
        mod = quellen.plugin(quelle)
    except KeyError as e:
        print(f"[fehler] {e}")
        return None

    # Kurse-ID aus --kurs (Name oder ID) auflösen, wenn die Quelle eine
    # Kursliste hat; sonst die numerische ID direkt übernehmen.
    fach_id = args.id
    if args.kurs is not None:
        fach_id = _loese_kurs_id(mod, args.kurs)
        if fach_id is None:
            return None
    elif fach_id is None and args.link:
        fach_id = cfgmod.link_id(args.link, name=args.name)

    if fach_id is None:
        print("[!] Für diese Quelle wird eine Kurs-ID benötigt (--id oder --kurs).")
        return None
    return {"quelle": quelle, "fach_id": fach_id, "felder": felder, "mod": mod}


def _bindungen_uebersicht(cfgmod, f) -> list[dict]:
    """Die Quellen-Bindungen eines Fachs als JSON-Serialisierbares.

    Der Anker ist `kennung`, nicht der Quellenname: dieselbe Quelle kann
    mehrfach am Fach hängen, und die Oberfläche muss die Chips trotzdem
    einzeln ansprechen können.
    """
    ausgabe = []
    for q in cfgmod.fach_quellen(f):
        eintrag = dict(q)
        eintrag["kennung"] = cfgmod.quelle_bindung_id(f, q)
        eintrag["regeln"] = cfgmod.bindungs_regeln(q)
        eintrag.pop("id", None)
        ausgabe.append(eintrag)
    return ausgabe


def cmd_fach(args):
    """Fächer verwalten (neues Schema v2 in iliascore.config)."""
    import iliascore.config as cfgmod
    import iliascore.organize as org

    cfg = cfgmod.load_config()
    # Beim ersten Zugriff nach der Umstellung: ein Fach, das vorher nur eine
    # Quelle hatte, bekommt sie als Abgabe-Ort – sonst wäre sein Abgabe-Reiter
    # vorhanden, aber ohne Funktion.
    if _abgabe_orte_vervollstaendigen(cfgmod, cfg):
        cfgmod.save_config(cfg)

    if args.fach_cmd == "add":
        if not args.name:
            print("[!] Bitte --name angeben.")
            return 1

        teile = _quelle_und_kurs(cfgmod, cfg, args)
        if teile is None:
            return 1
        quelle, felder, mod = teile["quelle"], teile["felder"], teile["mod"]

        vorhanden = cfgmod.find_fach(cfg, fach_id=teile["fach_id"])
        root = Path(cfg["download_dir"]).expanduser()
        kandidat = dict(vorhanden or {}, name=args.name)
        if getattr(args, "pfad", None) is not None:
            kandidat["pfad"] = os.path.expanduser(args.pfad)
        ziel = org.course_dir(root, kandidat)
        if vorhanden and not org.gleicher_zielpfad(ziel, org.course_dir(root, vorhanden)):
            print("[!] Für ein bestehendes Fach bitte Umbenennen oder Zielordner ändern verwenden.")
            return 1
        if any(g is not vorhanden and org.gleicher_zielpfad(ziel, org.course_dir(root, g))
               for g in cfg.get("fach", [])):
            print("[!] Dieser Zielordner gehört bereits zu einem anderen Fach.")
            return 1
        fach, created = cfgmod.add_fach(
            cfg, teile["fach_id"], args.name, quelle=quelle,
            link=args.link, felder=felder,
            pfad=getattr(args, "pfad", None))
        cfgmod.save_config(cfg)
        verb = "hinzugefügt" if created else "aktualisiert"
        print(f"[ok] Fach {verb}: {fach['name']}  [{fach['id']}] ({mod.QUELLE['label']})")
        if fach.get("link"):
            print(f"     Link: {fach['link']}")
        if fach.get("pfad"):
            print(f"     Ziel: {fach['pfad']}")
        print("     Regeln:", cfgmod.regeln_text(fach))
        # Die neue Bindung einmal vermessen, damit die Datei-Regeln sofort
        # etwas zu zeigen haben. Best-Effort: das Anlegen darf nie daran
        # hängen. Mit `--auto-login` werden die hinterlegten Zugangsdaten
        # benutzt, damit eine Quelle, die eine Anmeldung braucht, nicht
        # grundlos als „nicht ermittelt" dasteht – ein sichtbares Fenster
        # entsteht dabei trotzdem nicht (`no_browser`).
        if created and not getattr(args, "keine_endungen", False):
            for bericht in _ermittle_bindungen(
                    [fach], nur_fehlende=False,
                    auto_login=bool(getattr(args, "auto_login", False)),
                    no_browser=bool(getattr(args, "no_browser", False))):
                _melde_ermittlung(bericht)

    elif args.fach_cmd == "quellen":
        f = _find_fach_arg(cfgmod, cfg, args)
        if f is None:
            return 1
        bindungen = _bindungen_uebersicht(cfgmod, f)
        if getattr(args, "json", False):
            print(json.dumps({"id": f["id"], "name": f["name"],
                              "quellen": bindungen}, ensure_ascii=False, indent=2))
            return
        print(f"Quellen von {f['name']} [{f['id']}]:")
        if not bindungen:
            print("  (keine)")
        for b in bindungen:
            kennung = b["kennung"]
            label = _quellen_label(b["quelle"])
            ziel = b.get("kurs_id") or b.get("link") or ""
            marke = "  <- Abgabe" if b.get("abgabe") else ""
            print(f"  [{kennung}] {label}{marke}  {ziel}")
            if b.get("regeln"):
                print(f"        Regeln: {json.dumps(b['regeln'], ensure_ascii=False)}")

    elif args.fach_cmd == "quelle-hinzu":
        """Hängt eine weitere Quelle an ein bestehendes Fach.

        Bewusst getrennt von `fach add`: dort ist die Kurs-ID die Identität des
        Fachs, hier die des Quellen-Bindings.

        **Einzige Ausnahme: ILIAS.** Ein Fach hat genau einen ILIAS-Kurs, weil
        dorthin auch abgegeben wird. Deshalb wird ein erneut genannter ILIAS-Kurs
        nicht angehängt, sondern in die vorhandene Bindung geschrieben – ein
        neuer Kurs ersetzt damit den alten, statt daneben zu stehen.
        """
        f = _find_fach_arg(cfgmod, cfg, args)
        if f is None:
            return 1
        args.name = f["name"]
        # `_quelle_und_kurs` liest die Kurs-ID aus --id; hier gehört die ID der
        # *neuen Quelle*, das Fach ist über args.name bereits bestimmt.
        args.id = getattr(args, "kurs_id", None)
        teile = _quelle_und_kurs(cfgmod, cfg, args)
        if teile is None:
            return 1
        daten = {"kurs_id": teile["fach_id"]}
        if args.link:
            daten["link"] = args.link
        if teile["felder"]:
            daten["felder"] = teile["felder"]
        regeln = _dateiregeln_aus_args(args)
        if regeln:
            daten["regeln"] = regeln
        if getattr(args, "abgabe", False):
            daten["abgabe"] = True
        ilias_ersetzt = (teile["quelle"] == "ilias"
                         and cfgmod.quelle_bindung(f, "ilias") is not None)
        if ilias_ersetzt:
            bindung = cfgmod.set_quelle_bindung(f, "ilias", daten)
        else:
            try:
                bindung = cfgmod.add_quelle_bindung(f, teile["quelle"], daten)
            except ValueError as exc:
                print(f"[!] {exc}")
                return 1
        # Wechselt der ILIAS-Quellkurs, muss der Abgabe-Ort mitwechseln –
        # sonst zeigt er auf einen Kurs, aus dem nichts mehr geladen wird.
        nachgezogen = cfgmod.gleiche_ilias_abgabe_aus_quelle(f)
        if getattr(args, "abgabe", False):
            # Bewusst gewählt – eine frühere "kein Abgabe-Ort"-Entscheidung
            # gilt damit als überholt.
            cfgmod.set_abgabe_aus(f, False)
        cfgmod.save_config(cfg)
        kennung = cfgmod.quelle_bindung_id(f, bindung)
        if ilias_ersetzt:
            print(f"[ok] ILIAS-Kurs aktualisiert: {teile['mod'].QUELLE['label']} "
                  f"[{kennung}] an {f['name']}")
        else:
            print(f"[ok] Quelle hinzugefügt: {teile['mod'].QUELLE['label']} "
                  f"[{kennung}] an {f['name']}")
        if nachgezogen:
            print("     Abgabe-Ort folgt dem neuen ILIAS-Kurs.")
        if daten["kurs_id"] == f.get("id"):
            print("[i] Diese Kurs-ID ist schon als eigene Quelle am Fach – "
                  "beide Bindungen liefern dieselben Dateien.")
        # Gleiches wie beim Anlegen: einmal vermessen, mit Zugangsdaten, wenn
        # welche da sind – und ohne Fenster, das der Nutzer suchen müsste.
        if not getattr(args, "keine_endungen", False):
            for bericht in _ermittle_bindungen(
                    [f], nur_fehlende=False,
                    auto_login=bool(getattr(args, "auto_login", False)),
                    no_browser=bool(getattr(args, "no_browser", False))):
                _melde_ermittlung(bericht)

    elif args.fach_cmd == "quelle-weg":
        f = _find_fach_arg(cfgmod, cfg, args)
        if f is None:
            return 1
        if not args.bindung:
            print("[!] Bitte --bindung <kennung> angeben.")
            return 1
        ziel = cfgmod.quelle_bindung_via_id(f, args.bindung)
        if ziel is None:
            print(f"[!] Keine Quelle mit Kennung {args.bindung!r} an diesem Fach.")
            return 1
        rest = [q for q in cfgmod.fach_quellen(f) if q is not ziel]
        if not rest:
            print("[!] Das ist die letzte Quelle des Fachs – ein Fach ohne "
                  "Quelle kann nicht syncen. Lösche stattdessen das Fach.")
            return 1
        f["quellen"] = rest
        # Ging der Abgabe-Ort an dieser Quelle weg, muss das Fach auf
        # „kein Abgabe-Ort" springen – sonst zeigt der Abgabe-Reiter weiter auf
        # ein Ziel, zu dem es keine Quelle mehr gibt.
        if cfgmod.abgabe_aus_pflegen(f):
            print("[i] Abgabe-Ort entfernt – das Fach hat jetzt keinen "
                  "Abgabe-Ort mehr.")
        cfgmod.save_config(cfg)
        print(f"[ok] Quelle entfernt: {_quellen_label(ziel.get('quelle'))} "
              f"[{args.bindung}] aus {f['name']}")

    elif args.fach_cmd == "quellen-ordnen":
        """Ändert die Reihenfolge der Bindungen, ohne sie anzufassen.

        Die Kennungen werden gegen die vorhandenen geprüft und müssen vollständig
        sein: eine Teilmenge würde Quellen verschwinden lassen, ein stiller
        Datenverlust durch einen Tippfehler in der Oberfläche.
        """
        f = _find_fach_arg(cfgmod, cfg, args)
        if f is None:
            return 1
        vorhanden = cfgmod.fach_quellen(f)
        gewuenscht = [x.strip() for x in args.reihenfolge.split(",") if x.strip()]
        bekannt = []
        for k in gewuenscht:
            if cfgmod.quelle_bindung_via_id(f, k) is None:
                print(f"[!] Unbekannte Kennung {k!r}. Vorhanden: "
                      f"{', '.join(cfgmod.quelle_bindung_id(f, q) for q in vorhanden)}")
                return 1
            bekannt.append(k)
        # Doppelte Kennungen würden eine Quelle verdoppeln.
        if len(set(bekannt)) != len(bekannt):
            print("[!] Jede Kennung darf nur einmal vorkommen.")
            return 1
        if sorted(bekannt) != sorted(cfgmod.quelle_bindung_id(f, q) for q in vorhanden):
            print("[!] Die Liste muss jede Kennung des Fachs genau einmal "
                  "enthalten – es wurde nichts geändert.")
            return 1
        # Nach Objekt suchen statt in die gefilterte Liste indexieren: bei
        # altem config.json liefert fach_quellen eine Liste, die nicht dieselben
        # Objekte enthält, die in f["quellen"] stehen.
        nach_id = {cfgmod.quelle_bindung_id(f, q): q for q in vorhanden}
        f["quellen"] = [nach_id[k] for k in bekannt]
        cfgmod.save_config(cfg)
        beschriftung = ", ".join(_quellen_label(q.get("quelle")) + f" [{k}]"
                                 for k, q in zip(bekannt, f["quellen"]))
        print(f"[ok] Reihenfolge von {f['name']}: {beschriftung}")

    elif args.fach_cmd == "abgaben":
        f = _find_fach_arg(cfgmod, cfg, args)
        if f is None:
            return 1
        ziele = []
        for z in cfgmod.fach_abgaben(f):
            eintrag = dict(z)
            eintrag["kennung"] = cfgmod.abgabe_bindung_id(f, z)
            eintrag["aktiv"] = z is cfgmod.abgabe_bindung(f)
            ziele.append(eintrag)
        if getattr(args, "json", False):
            print(json.dumps({"id": f["id"], "name": f["name"], "abgaben": ziele},
                             ensure_ascii=False, indent=2))
            return
        print(f"Abgabe-Orte von {f['name']} [{f['id']}]:")
        for z in ziele:
            marke = "  <- aktiv" if z["aktiv"] else ""
            print(f"  [{z['kennung']}] {z['abgabe']}{marke}  "
                  f"{z.get('kurs_id') or z.get('link') or ''}")

    elif args.fach_cmd == "abgabe-hinzu":
        f = _find_fach_arg(cfgmod, cfg, args)
        if f is None:
            return 1
        from iliascore import abgaben
        try:
            mod = abgaben.plugin(args.plattform)
        except KeyError as exc:
            print(f"[!] {exc}")
            return 1
        quelle_bindung = getattr(args, "quelle_bindung", None)
        if quelle_bindung is not None:
            # Nur eine Quelle desselben Fachs darf den Abgabe-Ort tragen –
            # sonst hinge die Zuordnung in der Luft.
            if cfgmod.quelle_bindung_via_id(f, quelle_bindung) is None:
                print(f"[!] Keine Quelle mit Kennung {quelle_bindung!r} an diesem Fach.")
                return 1
        if args.plattform == "ilias":
            # Bei ILIAS wird nicht nach einem Kurs gefragt: es ist immer der
            # aus der Material-Quelle. Ein Aufruf ohne solche Quelle wird
            # abgelehnt, statt still einen zweiten Kurs zu erfinden.
            if cfgmod.kurs_id_aus_ilias_quelle(f) is None:
                print("[!] Für einen ILIAS-Abgabe-Ort braucht das Fach eine "
                      "ILIAS-Material-Quelle: In ILIAS wird immer in den Kurs "
                      "abgegeben, aus dem die Dateien kommen "
                      "(\"run.py fach quelle-hinzu --quelle ilias --kurs-id …\").")
                return 1
            if quelle_bindung is None:
                # Ohne ausdrückliche Kennung ist die ILIAS-Quelle gemeint –
                # es gibt genau eine. Wird hier nichts abgeleitet, legt derselbe
                # Aufruf zweimal zwei Zeilen an: einmal an die Quelle gebunden,
                # einmal frei. Genau das war die Schnellauswahl mit den
                # doppelten Kursen.
                ilias = [q for q in cfgmod.fach_quellen(f)
                         if q.get("quelle") == "ilias"]
                if len(ilias) == 1:
                    quelle_bindung = cfgmod.quelle_bindung_id(f, ilias[0])
        elif not any([getattr(args, "kurs_id", None), getattr(args, "link", None),
                      getattr(args, "feld", None), quelle_bindung]):
            # Ein Abgabe-Ort braucht eine Adresse. Die kann aus einer Quelle
            # kommen, aus --feld kommen oder direkt – ohne eine davon wäre es
            # ein Ziel, das niemand erreicht.
            print("[!] Bitte --kurs-id, --link, --feld oder --quelle-binding "
                  "für den Abgabe-Ort angeben.")
            return 1
        daten = {}
        if args.kurs_id is not None:
            daten["kurs_id"] = args.kurs_id
        if args.link:
            daten["link"] = args.link
        # Zusatzfelder einer Plattform (SVN-URL, Jupyter-Pfad …). Sie kommen
        # als "typ=wert"; die Oberfläche baut das aus den `felder` im
        # ABGABE-Dict des Plugins, hier wird nichts erfunden.
        extra = {}
        for paar in (getattr(args, "feld", None) or []):
            typ, _, wert = paar.partition("=")
            if typ.strip():
                extra[typ.strip()] = wert
        if extra:
            daten["felder"] = extra
        if quelle_bindung is not None:
            daten["quelle_bindung"] = quelle_bindung
        ziel = cfgmod.add_abgabe_bindung(f, args.plattform, daten)
        # Neu angelegte Orte werden nicht still aktiv, sobald bereits ein
        # anderer gewählt ist. So bleibt ein Upload-Ziel stabil. `--aktiv`
        # erzwingt die Wahl – das braucht die Oberfläche, wenn sie eine
        # Möglichkeit auswählt, und genau diese Möglichkeit will aktiv sein.
        if getattr(args, "aktiv", False) or len(cfgmod.fach_abgaben(f)) == 1:
            for z in cfgmod.fach_abgaben(f):
                z.pop("aktiv", None)
            ziel["aktiv"] = True
        cfgmod.set_abgabe_aus(f, False)
        cfgmod.save_config(cfg)
        print(f"[ok] Abgabe-Ort: {mod.ABGABE['label']} "
              f"[{cfgmod.abgabe_bindung_id(f, ziel)}]")

    elif args.fach_cmd == "abgabe-weg":
        f = _find_fach_arg(cfgmod, cfg, args)
        if f is None:
            return 1
        ziel = cfgmod.abgabe_bindung_via_id(f, args.bindung)
        if ziel is None:
            print(f"[!] Kein Abgabe-Ort mit Kennung {args.bindung!r}.")
            return 1
        ziele = [z for z in cfgmod.fach_abgaben(f) if z is not ziel]
        if ziele and ziel.get("aktiv"):
            ziele[0]["aktiv"] = True
        f["abgaben"] = ziele
        if cfgmod.abgabe_aus_pflegen(f) or not cfgmod.abgabe_bindung(f):
            # War es der aktive Ort, gibt es jetzt eben keinen mehr. Das ist
            # eine bewusste Entscheidung und wird als solche gemerkt – sonst
            # griffe die nächste hinzugefügte Möglichkeit still wieder.
            cfgmod.set_abgabe_aus(f, True)
            print("[i] Das war der gewählte Abgabe-Ort – das Fach hat jetzt "
                  "keinen.")
        cfgmod.save_config(cfg)
        print(f"[ok] Abgabe-Ort entfernt: [{args.bindung}]")

    elif args.fach_cmd == "set-abgabe":
        """Legt einen eigenständigen Abgabe-Ort als aktiv fest."""
        f = _find_fach_arg(cfgmod, cfg, args)
        if f is None:
            return 1
        if getattr(args, "keine", False):
            for z in cfgmod.fach_abgaben(f):
                z.pop("aktiv", None)
            for q in cfgmod.fach_quellen(f):
                q.pop("abgabe", None)
            # Die Merkung unterscheidet „der Nutzer will hier nicht abgeben"
            # von „noch nie eingestellt". Ohne sie würde die Vervollständigung
            # beim nächsten Fach-Befehl wieder eine Markierung setzen.
            cfgmod.set_abgabe_aus(f, True)
            cfgmod.save_config(cfg)
            print("[ok] Kein Abgabe-Ort gesetzt.")
            return
        if not args.bindung:
            print("[!] Bitte --bindung <kennung> oder --keine angeben.")
            return
        ziel = cfgmod.abgabe_bindung_via_id(f, args.bindung)
        # Übergang für die frühere CLI: ihre Kennungen meinten
        # Quellen-Bindungen. Daraus wird einmalig ein eigener Abgabe-Ort.
        if ziel is None:
            alt = cfgmod.quelle_bindung_via_id(f, args.bindung)
            if alt is not None:
                from iliascore import abgaben as _abgaben
                plugin = next((m.ABGABE["abgabe"] for m in _abgaben.plugins().values()
                               if m.ABGABE.get("quelle") == alt.get("quelle")), None)
                if plugin:
                    daten = {k: alt[k] for k in ("kurs_id", "link", "felder") if k in alt}
                    daten["quelle_bindung"] = cfgmod.quelle_bindung_id(f, alt)
                    ziel = cfgmod.add_abgabe_bindung(f, plugin, daten)
                else:
                    print(f"[!] {_quellen_label(alt.get('quelle'))} kann nicht abgeben – "
                          "es gibt dafür kein Abgabe-Plugin. (\"run.py abgabe orte\")")
                    return 1
        if ziel is None:
            print(f"[!] Kein Abgabe-Ort mit Kennung {args.bindung!r} an diesem Fach.")
            return 1
        from iliascore import abgaben
        probe = {**f, "abgaben": [dict(ziel, aktiv=True)]}
        if abgaben.kann_abgeben(probe) is None:
            print(f"[!] {ziel.get('abgabe')} kann nicht abgeben – "
                  "es gibt dafür kein Abgabe-Plugin. (\"run.py abgabe orte\")")
            return 1
        for z in cfgmod.fach_abgaben(f):
            if z is ziel:
                z["aktiv"] = True
            else:
                z.pop("aktiv", None)
        # Bestehende Konfigurationen behalten die alte Markierung als Spiegel
        # für ältere Clients. Sie entscheidet nicht mehr über Uploads.
        for q in cfgmod.fach_quellen(f):
            if q.get("quelle") == (abgaben.kann_abgeben({"abgaben": [ziel]}).ABGABE.get("quelle")) \
                    and q.get("kurs_id") == ziel.get("kurs_id"):
                q["abgabe"] = True
            else:
                q.pop("abgabe", None)
        cfgmod.set_abgabe_aus(f, False)
        cfgmod.save_config(cfg)
        print(f"[ok] Abgabe-Ort gesetzt: {ziel.get('abgabe')} "
              f"[{args.bindung}]")

    elif args.fach_cmd == "set-dateiregeln":
        """Datei-Regeln einer Quellen-Bindung: Endungen und Stichwort-Ausschluss."""
        f = _find_fach_arg(cfgmod, cfg, args)
        if f is None:
            return 1
        if not args.bindung:
            print("[!] Bitte --bindung <kennung> angeben.")
            return 1
        ziel = cfgmod.quelle_bindung_via_id(f, args.bindung)
        if ziel is None:
            print(f"[!] Keine Quelle mit Kennung {args.bindung!r} an diesem Fach.")
            return 1
        regeln = _dateiregeln_aus_args(args)
        if getattr(args, "standard", False):
            ziel.pop("regeln", None)
        elif regeln:
            alt = cfgmod.bindungs_regeln(ziel)
            alt.update(regeln)
            ziel["regeln"] = alt
        cfgmod.save_config(cfg)
        print(f"[ok] Datei-Regeln gesetzt: {json.dumps(cfgmod.bindungs_regeln(ziel), ensure_ascii=False)}")

    elif args.fach_cmd == "list":
        faecher = cfg.get("fach", [])
        if not faecher:
            print("[i] Noch keine Fächer angelegt (run.py fach add --id <id> --name <name>).")
            return
        print("Fächer:")
        for f in faecher:
            print(f"  [{f['id']}] {f['name']}")
            if f.get("pfad"):
                print(f"       Ziel: {f['pfad']}")
            print(f"       Plan: {cfgmod.plan_text(f)}")
            print(f"       {cfgmod.regeln_text(f)}")
            print(f"       Abgabe-Stichworte: {cfgmod.extraktion_text(f)}")

    elif args.fach_cmd == "remove":
        if not (args.id or args.name):
            print("[!] Bitte --id oder --name angeben.")
            return 1
        f = cfgmod.remove_fach(cfg, fach_id=args.id, name=args.name)
        if f is None:
            print("[!] Fach nicht gefunden.")
            return 1
        # Der Besitzstand gehört zum Fach: Dateien, die er noch führt, sind
        # entweder weg oder behalten worden. In beiden Fällen ist die
        # Eintragung falsch und würde beim nächsten Sync eine verwaiste Datei
        # für StudySync-Eigentum halten.
        manifest.verwerfe(org.course_dir(Path(cfg.get("download_dir", "downloads")), f))
        cfgmod.save_config(cfg)
        print(f"[ok] Fach entfernt: {f['name']}")

    elif args.fach_cmd == "dateien":
        # Löschkandidaten für die App: StudySync hat sie nachweislich geschrieben,
        # der Hash passt noch. Die App verschiebt sie in den Papierkorb – das
        # Löschen selbst bleibt hier, damit es rückholbar ist.
        f = _find_fach_arg(cfgmod, cfg, args)
        if f is None:
            return 1
        cdir = org.course_dir(Path(cfg.get("download_dir", "downloads")), f)
        eigene, unbekannt = manifest.eigene_dateien(f, cdir)
        print("MANIFEST=" + json.dumps({
            "fach": f["name"],
            "ordner": str(cdir),
            "studysync_ordner": manifest.studysync_ordner(f),
            "dateien": eigene,
            "unbekannt": unbekannt,
        }, ensure_ascii=False))

    elif args.fach_cmd == "set-regeln":
        f = _find_fach_arg(cfgmod, cfg, args)
        if f is None:
            return 1
        eigene, ok = _parse_eigene_json(getattr(args, "eigene_json", None))
        if not ok:
            return 1
        cfgmod.set_regeln(
            cfg, f,
            folie=args.folie, uebung=args.uebung, ausschluss=args.ausschluss,
            eigene=eigene,
        )
        cfgmod.save_config(cfg)
        print(f"[ok] Regeln für '{f['name']}':")
        print("     ", cfgmod.regeln_text(f))

    elif args.fach_cmd == "set-plan":
        f = _find_fach_arg(cfgmod, cfg, args)
        if f is None:
            return 1
        days = {d: getattr(args, d) for d in cfgmod.WOCHENTAGE}
        cfgmod.set_plan(cfg, f, days)
        cfgmod.save_config(cfg)
        print(f"[ok] Plan für '{f['name']}':")
        print("     ", cfgmod.plan_text(f) or "kein Plan")

    elif args.fach_cmd == "set-extraktion":
        f = _find_fach_arg(cfgmod, cfg, args)
        if f is None:
            return 1
        e = cfgmod.set_extraktion(cfg, f, args.woerter)
        cfgmod.save_config(cfg)
        if e is None:
            print(f"[ok] Abgabe-Stichworte für '{f['name']}' entfernt – Extraktion nutzt wieder nur Regex + KI.")
        else:
            print(f"[ok] Abgabe-Stichworte für '{f['name']}':")
            print("     ", cfgmod.extraktion_text(f))

    elif args.fach_cmd == "set-pfad":
        import iliascore.organize as org

        f = _find_fach_arg(cfgmod, cfg, args)
        if f is None:
            return 1
        # Der alte Ordner ist der, den `course_dir` **vor** der Änderung liefert,
        # und der neue der, den es **danach** liefern würde. Beide über dieselbe
        # Funktion zu bestimmen ist der einzige Weg, der sicherstellt, dass hier
        # und beim Download derselbe Ordner gemeint ist.
        ziel_root = Path(os.path.expanduser(cfg.get("download_dir", str(HERE / "downloads"))))
        alt_dir = org.course_dir(ziel_root, f)
        neuer_pfad = (getattr(args, "pfad", "") or "").strip()
        ziel_ohne_pfad = {k: v for k, v in f.items() if k != "pfad"}
        if neuer_pfad:
            # Wichtig: das Ziel über `course_dir` bestimmen, nicht über den
            # rohen `--pfad`. Der gewählte Ordner ist der *übergeordnete*; der
            # Fachordner ist `<pfad>/<Fachname>`. Mit dem rohen Pfad zu
            # verschieben hieße: Dateien landen in `Desktop/Folien`, während
            # der Sync sie nach `Desktop/Mathe II/Folien` schreibt.
            neu_dir = org.course_dir(ziel_root, {**f, "pfad": neuer_pfad})
        else:
            neu_dir = org.course_dir(ziel_root, ziel_ohne_pfad)

        if not getattr(args, "ohne_ordner", False):
            status, meldung, umzug = org.verschiebe_fach_ordner(alt_dir, neu_dir)
            if status == "belegt":
                # Bewusst **vor** dem Schreiben der Konfiguration abbrechen: ein
                # gesetzter Pfad ohne Dateien hieße, dass der nächste Sync alles
                # noch einmal lädt und der alte Ordner als Kopie zurückbleibt.
                print(f"[!] {meldung}")
                print(f"[!] '{f['name']}' behält seinen bisherigen Zielordner: {alt_dir}")
                return 1
            if status == "verschoben":
                # Besitzstand und Links sind Teil des Verschiebens – siehe
                # `verschiebe_fach_ordner`. Hier kommt nur noch die Ausgabe hin.
                print(f"[ok] Ordner verschoben: {meldung}")
                if umzug.links_umgehaengt:
                    print(f"[i] {umzug.links_umgehaengt} Verweis(e) im "
                          f"Übersichtsordner der Altklausuren nachgezogen.")
                if umzug.besitz_verschoben:
                    print(f"[i] Besitzstand umgezogen: {umzug.besitz_verschoben} Datei(en)")
            elif status == "nichts":
                print(f"[i] {meldung}")
            elif status == "fehler":
                print(f"[!] {meldung}")
                print(f"[!] '{f['name']}' behält seinen bisherigen Zielordner: {alt_dir}")
                return 1

        pfad = cfgmod.set_pfad(cfg, f, args.pfad)
        cfgmod.save_config(cfg)
        if pfad:
            print(f"[ok] Zielordner für '{f['name']}': {pfad}")
        else:
            print(f"[ok] Zielordner für '{f['name']}' zurückgesetzt (Standard: downloads/<Fachname>).")

    elif args.fach_cmd == "umbenennen":
        return _umbenenne_fach(cfgmod, cfg, args)

    elif args.fach_cmd == "set-vorlage":
        f = _find_fach_arg(cfgmod, cfg, args)
        if f is None:
            return 1
        cfgmod.set_vorlage(cfg, f)
        cfgmod.save_config(cfg)
        print(f"[ok] Vorlage gespeichert (aus '{f['name']}'):")
        print("     ", cfgmod.vorlage_text(cfg))

    elif args.fach_cmd == "vorlage-anwenden":
        f = _find_fach_arg(cfgmod, cfg, args)
        if f is None:
            return 1
        v = cfgmod.vorlage_anwenden(cfg, f)
        cfgmod.save_config(cfg)
        if v is None:
            print("[!] Keine Vorlage gespeichert (run.py fach set-vorlage --id <id>).")
            return 1
        print(f"[ok] Vorlage auf '{f['name']}' angewendet:")
        print(f"       Plan: {cfgmod.plan_text(f)}")
        print(f"       {cfgmod.regeln_text(f)}")
        print(f"       Abgabe-Stichworte: {cfgmod.extraktion_text(f)}")

    elif args.fach_cmd == "set-all":
        # Ein kombinierter Schreibvorgang (Regeln + Extraktion + Plan) statt drei
        # getrennten Python-Prozessen – die Fachansicht ruft genau diesen auf.
        f = _find_fach_arg(cfgmod, cfg, args)
        if f is None:
            return 1
        eigene, ok = _parse_eigene_json(getattr(args, "eigene_json", None))
        if not ok:
            return 1
        cfgmod.set_regeln(
            cfg, f,
            folie=args.folie, uebung=args.uebung, ausschluss=args.ausschluss,
            eigene=eigene,
        )
        cfgmod.set_extraktion(cfg, f, args.woerter)
        days = {d: getattr(args, d) for d in cfgmod.WOCHENTAGE}
        cfgmod.set_plan(cfg, f, days)
        cfgmod.save_config(cfg)
        print(f"[ok] Fach '{f['name']}' gespeichert:")
        print("     ", cfgmod.regeln_text(f))
        print(f"       Abgabe-Stichworte: {cfgmod.extraktion_text(f)}")
        print(f"       Plan: {cfgmod.plan_text(f) or 'kein Plan'}")


def _umbenenne_fach(cfgmod, cfg, args):
    """Benennt ein Fach um und nimmt den Download-Ordner mit.

    Der Name ist zugleich Ordnername (Standard: downloads/<Fachname>), also
    wandert der Ordner mit - sonst läge der neue Sync in einem leeren Ordner
    und die bisherigen Dateien blieben zurück. Fach-ID, Regeln und Abgaben
    bleiben unangetastet, es ist nur die Beschriftung.
    """
    f = _find_fach_arg(cfgmod, cfg, args)
    if f is None:
        return 1
    neuer_name = (args.neuer_name or "").strip()
    if not neuer_name:
        print("[!] Der neue Name darf nicht leer sein.")
        return 1
    alter_name = f.get("name", "")

    # Ungültige Ordnernamen (Schrägstriche) würden einen neuen Ordner an
    # unerwarteter Stelle anlegen - sanitize() macht daraus "_", wie beim Sync.
    from iliascore import organize as org
    from iliascore.organize import sanitize
    if sanitize(neuer_name) != neuer_name:
        print(f"[!] Unzulässige Zeichen im Namen - StudySync würde daraus "
              f"„{sanitize(neuer_name)}“ machen. Bitte z. B. statt „/“ einen "
              f"Strich verwenden.")
        return 1

    if neuer_name == alter_name:
        print(f"[ok] '{alter_name}' ist bereits so benannt.")
        return

    # Der Name ist zugleich Ordnername – das gilt auch bei gesetztem
    # `fach['pfad']`. Der ist der **übergeordnete** Ordner, der Fachordner
    # heißt weiterhin `<pfad>/<Name>` (siehe `course_dir`). Wurde er beim
    # Umbenennen nicht mitgezogen, rechnete die App danach mit
    # `<pfad>/<neuer Name>` und zeigte im Dateien-Tab einen leeren Ordner,
    # obwohl die Dateien unter `<pfad>/<alter Name>` lagen.
    #
    # Einzige Ausnahme bleibt der Altbestand, in dem `pfad` selbst schon ein
    # Fachordner ist: den erkennt `course_dir` an Folien/+Uebungen/, und dann
    # gehören Ordnername und -ort dem Nutzer.
    ziel_root = Path(os.path.expanduser(cfg.get("download_dir", str(HERE / "downloads"))))
    alt_dir = org.course_dir(ziel_root, f)
    neu_dir = org.course_dir(ziel_root, {**f, "name": neuer_name})
    if any(g is not f and org.gleicher_zielpfad(org.course_dir(ziel_root, g), neu_dir)
           for g in cfg.get("fach", [])):
        print("[!] Dieser Zielordner gehört bereits zu einem anderen Fach.")
        return 1

    ordner_verschoben = None
    mitgezogen = 0
    links_umgehaengt = 0
    if alt_dir != neu_dir:
        # `verschiebe_fach_ordner` nimmt Besitzstand und die absoluten
        # Altklausur-Symlinks mit. Ohne das gälten die Dateien am neuen Ort
        # als Nutzerdateien (kein Ersetzen beim Sync, kein Löschen beim
        # Entfernen des Faches) und die Übersichts-Links wären tot.
        status, meldung, umzug = org.verschiebe_fach_ordner(alt_dir, neu_dir)
        if status == "verschoben":
            ordner_verschoben = (alt_dir.name, neu_dir.name)
            mitgezogen = umzug.besitz_verschoben
            links_umgehaengt = umzug.links_umgehaengt
        elif status == "belegt":
            print(f"[!] Der Ordner „{neu_dir.name}“ existiert schon - "
                  f"der alte Ordner „{alt_dir.name}“ bleibt deshalb, wo er "
                  f"ist, und wird nicht verschoben.")
            print(f"[!] {meldung}")
            return 1
        elif status == "fehler":
            # Nicht umbenennen, wenn der Ordner nicht mitkam: sonst zeigte
            # die App wieder auf einen anderen (leeren) Pfad als der, in dem
            # die Dateien liegen.
            print(f"[!] Ordner konnte nicht verschoben werden ({meldung})")
            print(f"[!] '{alter_name}' behält seinen Namen, damit die Dateien "
                  f"unter „{alt_dir.name}“ erreichbar bleiben.")
            return 1

    f["name"] = neuer_name
    # 'ziel'-Pfade enthalten den alten Namen; ohne sie landeten Unterordner
    # später doppelt (Folien/<neuer Name>/...).
    ziel = f.get("ziel")
    if isinstance(ziel, dict):
        for key in ("folie", "uebung"):
            wert = ziel.get(key)
            if isinstance(wert, str) and alter_name and alter_name in wert:
                ziel[key] = wert.replace(alter_name, neuer_name)
    cfgmod.save_config(cfg)

    print(f"[ok] '{alter_name}' umbenannt in '{neuer_name}'.")
    if ordner_verschoben:
        print(f"     Ordner mitverschoben: {ordner_verschoben[0]} → {ordner_verschoben[1]}")
        if links_umgehaengt:
            print(f"     {links_umgehaengt} Verweis(ung/en) im Übersichtsordner "
                  f"der Altklausuren nachgezogen.")
        if mitgezogen:
            print(f"     Besitzstand umgezogen: {mitgezogen} Datei(en)")
    elif not f.get("pfad"):
        print(f"     Zielordner: downloads/{neuer_name}")
    if f.get("pfad"):
        print(f"     Eigener Zielordner bleibt: {f['pfad']}")


def _find_fach_arg(cfgmod, cfg, args):
    if not (args.id or args.name):
        print("[!] Bitte --id oder --name angeben.")
        return None
    f = cfgmod.find_fach(cfg, fach_id=args.id, name=args.name)
    if f is None:
        print("[!] Fach nicht gefunden. ('run.py fach list' zeigt vorhandene Fächer.)")
    return f


def _parse_eigene_json(roh):
    """Liest --eigene-json ein. Rückgabe: (liste, ok).

    None bedeutet: Argument wurde nicht übergeben -> bestehende Regeln
    unverändert lassen. Kommt ein leeres Array, werden die eigenen Ordner
    bewusst geleert (der Nutzer hat sie im UI entfernt).
    """
    if roh is None:
        return None, True
    if not str(roh).strip():
        return [], True
    try:
        daten = json.loads(roh)
    except json.JSONDecodeError as e:
        print(f"[!] --eigene-json ist kein gültiges JSON: {e}")
        return None, False
    if not isinstance(daten, list):
        print("[!] --eigene-json muss eine Liste sein, z.B. "
              '\'[{"ordner": "Muster", "stichworte": ["muster"]}]\'')
        return None, False
    return daten, True


def cmd_autosync(args):
    """Automatischen Sync verwalten (run) – One-Shot-CLI-Variante.

    Der dauerhaft laufende Sync steuert heute ausschließlich die App
    (Login-Item + 30s-Timer). Das alte LaunchAgent-Setup (autosync_daemon.py)
    wurde entfernt; `run.py autosync install/uninstall` existiert nur noch,
    um einen Rest-Agenten aus früheren Versionen aufzuräumen.
    """
    if args.autosync_cmd == "run":
        import autosync

        sys.exit(autosync.main())
        return

    label = "de.studysync.autosync"
    agent_dir = Path(os.path.expanduser("~/Library/LaunchAgents"))
    plist = agent_dir / f"{label}.plist"
    log_dir = HERE / "logs"
    log_dir.mkdir(exist_ok=True)

    def launchctl(*args, check=False) -> bool:
        try:
            r = subprocess.run(["launchctl", *args], capture_output=True, text=True, timeout=30)
            return r.returncode == 0
        except Exception:
            return False

    launchctl("bootout", f"gui/{os.getuid()}", str(plist))
    entfernt = not plist.exists()
    plist.unlink(missing_ok=True)
    if entfernt:
        print("[ok] Kein installierter LaunchAgent (Auto-Sync läuft in der App).")
    else:
        print("[ok] Restlicher Auto-Sync-Daemon entfernt.")


def _fach_mit_id(faecher: list, fach_id: int | None) -> dict | None:
    if fach_id is None:
        return None
    for f in faecher:
        if f.get("id") == fach_id:
            return f
    return None


def _drop_ziel(fach: dict, cfg: dict, src: Path, ziel: str | None = None) -> dict:
    """Klassifiziert eine einzelne Datei (Drag&Drop) und liefert das Ziel.

    `ziel` überschreibt die Automatik (Kategorie folien/uebung/sonstiges).
    Wird nichts verschoben – nur zur Berechnung/Anzeige des Zielpfads.
    """
    import iliascore.classify as classify
    import iliascore.organize as org

    cdir = org.course_dir(Path(os.path.expanduser(cfg["download_dir"])), fach)
    folder_context = ""
    try:
        rel = src.relative_to(cdir)
        if len(rel.parts) > 1:
            folder_context = rel.parent.as_posix()
    except ValueError:
        pass
    if ziel is not None:
        # Von Hand gesetztes Ziel: keine Regelauswertung, nur abbilden. Der
        # übergebene Wert ist ein Kategorie-Key ("folie"/"uebung"/
        # "sonstiges") - aufgelöst wird er über die Zielnamen des Faches, damit
        # ein umbenannter Zielordner auch hier stimmt.
        kind = org.build_kind(fach)
        ordner = kind.get(ziel, kind["sonstiges"])
        return {"kategorie": ziel, "ordner": ordner, "woche": None,
                "pfad": str(cdir / ordner / src.name), "datei": src.name}

    # Bewusst derselbe Aufruf wie beim echten Sortiervorgang. Vorher stand hier
    # eine zweite, eigene Klassifizierung - die eigene Ordner ignoriierte und
    # die Wochenerkennung ohne die fach-spezifischen Stichworte aufrief, also
    # konnte die Vorschau vom tatsächlichen Ergebnis abweichen.
    regelen = fach.get("regeln") or {}
    art, ordner = classify.entscheide(f"{folder_context} {src.name}".strip(), regelen)
    p = org.target_path(fach, cdir, folder_context, src.name)
    # Die Wochennummer aus dem berechneten Pfad lesen ("Woche 05" -> 5), damit
    # Anzeige und echtes Sortierergebnis zwangsläufig zusammenpassen.
    woche = None
    for teil in p.parts:
        if teil.startswith("Woche ") and teil[6:].isdigit():
            woche = int(teil[6:])
            break
    return {"kategorie": art, "ordner": ordner, "woche": woche,
            "pfad": str(p), "datei": src.name}


def _freier_pfad(dst: Path) -> Path:
    """Findet einen freien Zielnamen 'Name (1).pdf', wenn `dst` belegt ist."""
    stem, suffix = dst.stem, dst.suffix
    n = 1
    while True:
        cand = dst.with_name(f"{stem} ({n}){suffix}")
        if not cand.exists():
            return cand
        n += 1


def cmd_sortieren(args):
    """Bereitstehende Download-Dateien nach Stichworten sortieren (dry-run oder echt).

    Der Einzeldatei-Pfad (`--datei`) registriert seine Datei bewusst NICHT als
    StudySync-Eigentum: da kommt eine Datei rein, die der Nutzer aus Finder
    gezogen hat. Sie zuordenbar zu machen hieße, beim Entfernen des Faches
    seine eigene Datei mitzulöschen.
    """
    import iliascore.config as cfgmod
    import iliascore.organize as org

    cfg = cfgmod.load_config()
    target_root = Path(os.path.expanduser(cfg["download_dir"]))

    # Einzeldatei (Drag&Drop aus der App): --datei + --fach-id (+ --dry-run/--ziel).
    if args.datei:
        src = Path(args.datei).expanduser()
        if not src.is_file():
            print("[fehler] Datei nicht gefunden: " + str(src))
            sys.exit(2)
        fach = _fach_mit_id(cfg.get("fach", []), args.fach_id)
        if fach is None:
            print("[fehler] Fach mit --fach-id {} nicht gefunden.".format(args.fach_id))
            sys.exit(2)
        ziel = "folie" if args.ziel == "folien" else args.ziel
        if args.dry_run:
            # Der Trockenlauf zeigt exakt dasselbe wie der echte Lauf –
            # inklusive --ziel. Früher fehlte das Argument hier und die
            # Vorschau ignorierte die gesetzte Zielkategorie.
            print(json.dumps(_drop_ziel(fach, cfg, src, ziel=ziel), ensure_ascii=False))
            return
        vorg = _drop_ziel(fach, cfg, src, ziel=ziel)
        dst = Path(vorg["pfad"])
        if dst.exists():
            # Nicht die Größe entscheidet über "Duplikat", sondern der Inhalt:
            # gleiche Größe mit anderem Inhalt ist eine andere Datei – dort
            # muss "(N)" daneben, nicht "duplikat" gemeldet werden.
            identisch = (dst.stat().st_size == src.stat().st_size
                         and versions.datei_sha256(dst) == versions.datei_sha256(src))
            if not identisch:
                dst = _freier_pfad(dst)
        # Der Rückgabewert von move_file ist die Wahrheit: "skip" = echtes
        # Duplikat (Quelle aufgeräumt), "ok" = verschoben, sonst Fehler.
        if dst.exists() and src.samefile(dst):
            print("[ok] Datei liegt bereits am Ziel.")
            print("ERGEBNIS=am-ziel")
            return
        status, dst = org.verschiebe_datei(src, dst)
        umbenannt = dst.name != src.name
        try:
            rel = dst.relative_to(target_root).as_posix()
        except ValueError:
            rel = str(dst)
        if status == "ok":
            print("[ok] {} -> {}".format(src.name, rel))
            print("ERGEBNIS=" + ("umbenannt" if umbenannt else "ok"))
        elif status == "skip":
            print("[ok] Ziel existierte bereits mit gleichem Inhalt (Duplikat aufgeräumt): {} -> {}".format(src.name, rel))
            print("ERGEBNIS=duplikat")
        else:
            print("[fehler] Verschieben fehlgeschlagen: " + src.name)
            print("ERGEBNIS=fehler")
        return

    faecher = cfg.get("fach", [])
    if args.fach:
        faecher = [
            f for f in faecher
            if f.get("name") == args.fach or org.sanitize(f.get("name", "")) == args.fach
        ]

    if not faecher:
        print("[i] Keine Fächer konfiguriert. ('run.py fach list')")
        return

    moved_total = 0
    for fach in faecher:
        cdir = org.course_dir(target_root, fach)
        if not cdir.exists():
            print(f"[!] Kein Download-Ordner für '{fach.get('name')}': {cdir}")
            continue
        plan = org.collect(fach, target_root)
        print(f"\n=== {fach.get('name')} ===")
        if not plan:
            print("  (alles schon sortiert)")
            continue
        for src, dst in plan:
            print(f"  {src.relative_to(cdir).as_posix()}  ->  {dst.relative_to(cdir).as_posix()}")
        if not args.ausfuehren:
            print("  (nur Plan - zum Verschieben: run.py sortieren [--fach NAME] --ausfuehren)")
            continue
        # Besitzstand-Änderungen sammeln und am Ende in EINEM Schreibvorgang
        # festhalten: jede Einzel-Operation würde die komplette JSON-Datei
        # inklusive fsync neu serialisieren (vgl. versions.batch_update).
        zu_setzen: dict[str, str] = {}
        zu_loeschen: list[str] = []
        for src, dst in plan:
            besitz = versions.holen().hole(versions.hash_schluessel(src))
            verwaltet = besitz is not None and versions.bestand_hash(src) == besitz
            status, dst = org.verschiebe_datei(src, dst)
            if status == "ok":
                # Die Datei lag vorher lose im Fachordner und kam vom Sync –
                # jetzt gehört sie zum Sorter-Ordner und wird als StudySync-
                # Eigentum festgehalten (sonst bliebe sie beim Entfernen des
                # Faches als vermeintliche Nutzerdatei liegen).
                wert = versions.bestand_hash(dst)
                if verwaltet and wert is not None:
                    zu_setzen[versions.hash_schluessel(dst)] = wert
                print(f"  [ok] {src.name} -> {dst.relative_to(cdir).as_posix()}")
                moved_total += 1
            elif status == "skip":
                print(f"  [überspringen] bereits vorhanden: {dst.name}")
            else:
                print(f"  [fehler] {src.name}")
            # `move_file` hat die Quelle in "ok"/"skip" weggeräumt (verschoben
            # oder als Duplikat gelöscht). Ohne das bliebe ihr Eintrag als
            # Waise stehen und der Cache wüchse über die Jahre. Bei "fehler"
            # existiert die Quelle aber noch – dort darf der Besitzstand NICHT
            # gelöscht werden, sonst stünde die noch vorhandene Datei plötz-
            # lich als reine Nutzerdatei da.
            if status in ("ok", "skip"):
                zu_loeschen.append(versions.hash_schluessel(src))
        if zu_setzen or zu_loeschen:
            versions.holen().batch_update(zu_setzen, zu_loeschen)

    print(f"\nFertig. {moved_total} Datei(en) verschoben.")


def cmd_daphne(args):
    """DaphneTF CLI-Befehle (Kurse auflisten, Login)."""
    from iliascore.quellen import daphne

    if args.daphne_cmd == "list":
        courses = daphne.list_courses(period_url_or_slug=args.period)
        if not courses:
            print("[i] Keine DaphneTF-Kurse gefunden.")
            return
        print(f"[i] {len(courses)} Kurse auf DaphneTF gefunden:")
        for c in courses:
            print(f"  - {c['name']:<40} [{c['slug']}] ({c['period']}) -> {c['url']}")
    elif args.daphne_cmd == "login":
        import getpass
        # Die Quelle ist Daphne – ohne "daphne" würde die Zugangsdatei nach
        # ILIAS-Credentials durchsucht und der Aufruf ins Leere laufen.
        # Nur bei Pipe-/Redirect-stdin einen Credential-Block erwarten; im
        # Terminal läuft get_stdin_credentials sonst in einen EOF-Wartezustand.
        if not sys.stdin.isatty():
            creds = get_stdin_credentials("daphne")
            user, passwort = creds
        else:
            user, passwort = "", ""
        if not user or not passwort:
            try:
                user = input("Uni-Account (Benutzername): ").strip()
                passwort = getpass.getpass("Passwort: ").strip()
            except EOFError:
                # Kein Terminal-Prompt möglich (z. B. leere Pipe): einen
                # geordneten Fehler statt eines Tracebacks melden.
                print("[fehler] Keine Zugangsdaten für DaphneTF (weder stdin "
                      "noch Prompt möglich).", file=sys.stderr)
                sys.exit(1)
        sess = daphne.DaphneSession()
        ok = sess.login(user, passwort)
        if ok:
            print("[ok] Erfolgreich bei DaphneTF eingeloggt.")
        else:
            print("[fehler] DaphneTF-Login fehlgeschlagen.")
            sys.exit(1)


def cmd_altklausuren(args):
    """KlaDaBa (db.fachschaft.tf) CLI-Befehle: Suchen, Auflisten, Downloaden."""
    import iliascore.organize as org
    from iliascore import fachschaft_db

    if args.alt_cmd == "search":
        q = args.query or ""
        courses, lecturers = fachschaft_db.fetch_courses_and_lecturers()
        matched_c = []
        for c in courses:
            if not q or q.lower() in c["name"].lower():
                matched_c.append(c)
        matched_l = []
        for l in lecturers:
            if not q or q.lower() in l["name"].lower():
                matched_l.append(l)

        if args.json:
            print(json.dumps({"courses": matched_c, "lecturers": matched_l}, ensure_ascii=False, indent=2))
            return

        print(f"[i] Gefundene Kurse für '{q}' ({len(matched_c)}):")
        for c in matched_c[:25]:
            print(f"  ID {c['id']:>4}: {c['name']}")
        if len(matched_c) > 25:
            print(f"  ... und {len(matched_c) - 25} weitere")

        if matched_l:
            print(f"\n[i] Gefundene Dozenten für '{q}' ({len(matched_l)}):")
            for l in matched_l[:15]:
                print(f"  ID {l['id']:>4}: {l['name']}")

    elif args.alt_cmd == "list":
        # Kurs auflösen
        courses = fachschaft_db.get_courses()
        course_id = None
        course_name = ""
        course_arg = str(args.course).strip()
        if course_arg.isdigit():
            course_id = int(course_arg)
            found = next((c for c in courses if c["id"] == course_id), None)
            course_name = found["name"] if found else f"Kurs_{course_id}"
        else:
            match = fachschaft_db.match_course(course_arg, courses)
            if not match:
                print(f"[!] Kein Kurs für '{course_arg}' gefunden.", file=sys.stderr)
                sys.exit(1)
            course_id = match["id"]
            course_name = match["name"]

        dozenten = {}
        if args.prof:
            lecturers = fachschaft_db.get_lecturers()
            for raw in args.prof if isinstance(args.prof, list) else [args.prof]:
                query = str(raw).strip()
                if query.isdigit():
                    ident = int(query)
                    found = next((l for l in lecturers if l["id"] == ident), None)
                    dozenten[ident] = found["name"] if found else f"Dozent_{ident}"
                else:
                    found = fachschaft_db.match_lecturer(query, lecturers)
                    if not found:
                        print(f"[!] Kein Dozent für '{query}' gefunden.", file=sys.stderr)
                        sys.exit(1)
                    dozenten[found["id"]] = found["name"]
        lecturer_id = next(iter(dozenten)) if len(dozenten) == 1 else None
        lecturer_name = ", ".join(dozenten.values())

        # Eine gemeinsame Sitzung für Katalog und Detailseiten: die
        # Geschwindigkeitsbegrenzung des Servers sitzt darin, und die Cookies
        # werden nur einmal gelesen.
        sess = fachschaft_db.FachschaftDBSession()
        mit_dateien = getattr(args, "details", False)
        mit_cache = getattr(args, "cache", False) and not mit_dateien

        def _payload(subs_liste):
            return {
                "course_id": course_id,
                "course_name": course_name,
                "lecturer_id": lecturer_id,
                "lecturer_name": lecturer_name,
                "count": len(subs_liste),
                "submissions": [s.to_dict() for s in subs_liste],
            }

        # Gesendeter Zwischenstand, damit dasselbe Ergebnis nicht zweimal
        # rausgeht. Ohne Cache (oder mit --details) ist das nie gesetzt.
        gesendet: list[int] | None = None

        def _stand(subs_liste, quelle):
            """Jeder Stand, den es zu zeigen gibt, geht als eigene JSON-Zeile raus.

            Reihenfolge ist die Reihenfolge im Betrieb: erst der Cache, damit
            die Liste sofort steht, dann der geprüfte. Die Oberfläche ersetzt
            beim zweiten Aufruf einfach das erste Ergebnis.
            """
            nonlocal gesendet
            gesendet = [s.id for s in subs_liste]
            print(json.dumps(_payload(subs_liste), ensure_ascii=False), flush=True)

        if len(dozenten) > 1:
            auswahl = {}
            for ident in dozenten:
                for eintrag in fachschaft_db.hole_katalog(
                    course_id, lecturer_id=ident, session=sess, cache_verwenden=mit_cache,
                ):
                    auswahl.setdefault(eintrag.id, eintrag)
            subs = list(auswahl.values())
        elif mit_cache:
            subs = fachschaft_db.hole_katalog(
                course_id=course_id,
                lecturer_id=lecturer_id,
                session=sess,
                cache_verwenden=True,
                on_stand=_stand,
            )
        else:
            subs = fachschaft_db.get_submissions(course_id=course_id, lecturer_id=lecturer_id, session=sess)

        if mit_dateien:
            # Dateilisten brauchen je Eintrag einen Detail-Request. Bei --json
            # gibt es keinen Platz für Fortschrittszeilen (die Ausgabe muss
            # parsebares JSON bleiben), also nur sonst.
            details: list = []
            for i, s in enumerate(subs):
                try:
                    details.append(fachschaft_db.get_submission_detail(s.id, session=sess))
                except Exception:
                    details.append(s)
                if not args.json:
                    print(f"[i] Dateiliste {i + 1}/{len(subs)}", flush=True)
            subs = details

        if args.json:
            if mit_cache:
                # `on_stand` hat alles geschrieben, was es zu zeigen gab. Nur
                # wenn es den Rückgabewert nie gesehen hat, fehlt noch eine Zeile.
                if gesendet is None:
                    print(json.dumps(_payload(subs), ensure_ascii=False), flush=True)
            else:
                print(json.dumps(_payload(subs), ensure_ascii=False, indent=2))
            return

        print(f"[i] {len(subs)} Einträge für {course_name} gefunden:")
        for s in subs:
            cat, sem = fachschaft_db.categorize_submission(s.type_name, s.semester)
            files_str = f" ({len(s.files)} Datei(en))" if s.files else ""
            print(f"  - [{cat:<25}] {sem:<12} | {s.type_name:<25} | {s.lecturer_name}{files_str}")

    elif args.alt_cmd == "download":
        # Kurs auflösen
        courses = fachschaft_db.get_courses()
        course_id = None
        course_name = ""
        course_arg = str(args.course).strip()
        if course_arg.isdigit():
            course_id = int(course_arg)
            found = next((c for c in courses if c["id"] == course_id), None)
            course_name = found["name"] if found else f"Kurs_{course_id}"
        else:
            match = fachschaft_db.match_course(course_arg, courses)
            if not match:
                print(f"[!] Kein Kurs für '{course_arg}' gefunden.", file=sys.stderr)
                sys.exit(1)
            course_id = match["id"]
            course_name = match["name"]

        prof_names = []
        if args.prof:
            raw_profs = args.prof if isinstance(args.prof, list) else [args.prof]
            for item in raw_profs:
                for part in str(item).split(","):
                    p = part.strip()
                    if p:
                        prof_names.append(p)

        kategorien = list(args.kategorie) if getattr(args, "kategorie", None) else None
        # Die Auswahl der Oberfläche: konkrete Einträge, nicht Dozenten. Über
        # IDs kann die App exakt das laden, was angehakt ist.
        sub_ids = list(getattr(args, "submission", None) or []) or None

        # Zielordner bestimmen
        if args.dest:
            target_dir = Path(args.dest)
        else:
            cfg = load_config()
            root_dl = Path(cfg.get("download_dir", str(HERE / "downloads")))
            matching_fach = None
            # Der Schlüssel heißt `fach` (v2-Schema). Mit `faecher` fand die
            # Schleife nie etwas und die Altklausuren landeten in
            # `downloads/<Klausurname>` außerhalb jedes Fachordners – wo sie
            # beim Entfernen des Faches nicht wieder auftauchen.
            for f in cfg.get("fach", []):
                fn = f.get("name", "").lower()
                if fn == course_name.lower() or course_arg.lower() in fn or fn in course_name.lower():
                    matching_fach = f
                    break
            if matching_fach:
                # `course_dir` statt `pfad`: `pfad` ist der übergeordnete
                # Ordner, nicht der Fachordner. Ohne den Aufruf landete der
                # Bestand direkt im Download-Wurzelverzeichnis.
                target_dir = org.course_dir(root_dl, matching_fach)
            else:
                target_dir = root_dl / course_name

        # Altklausuren liegen hinter Janus, das mit demselben RZ-Account läuft
        # wie ILIAS – deshalb die ILIAS-Zugangsdaten, nicht die der Quelle
        # "altklausuren" (die es als eigenes Fach nicht gibt).
        as_json = bool(getattr(args, "progress_json", False))

        def emit(daten: dict) -> None:
            """Eine NDJSON-Zeile auf stdout. Bei --progress-json ist stdout
            ausschließlich dafür reserviert, damit die App nichts zu parsen
            hat außer echten Ereignissen."""
            if as_json:
                print(json.dumps(daten, ensure_ascii=False), flush=True)

        # Alles, was keine Verlaufsmeldung ist, gehört bei --progress-json nach
        # stderr: die App liest beides im selben Pipe, eine Textzeile mitten
        # im Ereignisstrom wäre nicht mehr zuordenbar.
        def out(text: str) -> None:
            print(text, file=sys.stderr if as_json else sys.stdout, flush=True)

        auto_creds = None
        if args.auto_login:
            creds = get_stdin_credentials("ilias")
            if creds and creds[0] and creds[1]:
                auto_creds = creds
            else:
                out("[i] Keine RZ-Zugangsdaten hinterlegt – geschützte Altklausuren "
                    "werden übersprungen (in der App unter Einstellungen → Anmeldungen "
                    "bei ILIAS hinterlegbar).")

        # Vor dem Download an den Client: welcher Kurs, wie viele Einträge.
        emit({"event": "kurs", "kurs_id": course_id, "kurs_name": course_name,
              "ziel": str(target_dir),
              "auswahl": len(sub_ids) if sub_ids else None})

        sess = fachschaft_db.FachschaftDBSession()
        try:
            downloaded = fachschaft_db.download_all_for_course(
                course_id=course_id,
                target_base_dir=target_dir,
                lecturer_names=prof_names if prof_names else None,
                categories=kategorien,
                submission_ids=sub_ids,
                session=sess,
                auto_login_creds=auto_creds,
                on_log=out,
                on_event=emit,
            )
            out(f"[ok] {len(downloaded)} Altklausur(en)/Dateien synchronisiert in: {target_dir}")
        except fachschaft_db.AuthenticationRequiredError as e:
            emit({"event": "abbruch", "grund": "Anmeldung erforderlich (Janus).", "text": str(e)})
            print("[fehler] Authentifizierung bei Janus erforderlich. Bitte Zugangsdaten angeben.", file=sys.stderr)
            sys.exit(1)
        except Exception as e:
            emit({"event": "abbruch", "grund": str(e)})
            print(f"[fehler] {e}", file=sys.stderr)
            sys.exit(1)


def cmd_abgabe_orte(args) -> int:
    """Verfügbare Abgabe-Plattformen auflisten – der Blick für die Auswahl im
    Abgabe-Reiter. Fehlerhafte Plugins werden nicht versteckt: `--fehler` zeigt
    genau die, die beim Laden gescheitert sind."""
    from iliascore import abgaben

    if args.fehler:
        kaputt = abgaben.fehler()
        if args.json:
            print(json.dumps(kaputt, ensure_ascii=False, indent=2))
            return 1 if kaputt else 0
        if not kaputt:
            print("[ok] Alle Abgabe-Plugins erfüllen den Vertrag.")
            return 0
        for name, grund in kaputt.items():
            print(f"[fehler] {name}: {grund}")
        return 1

    meta = abgaben.metadaten()
    if args.json:
        print(json.dumps(meta, ensure_ascii=False, indent=2))
        return 0
    if not meta:
        print("[i] Keine Abgabe-Plattform gefunden.")
        return 0
    for eintrag in meta:
        endungen = ", ".join(eintrag.get("dateitypen") or []) or "(alle)"
        print(f"- [{eintrag['abgabe']}] {eintrag['label']}  Sitzung von '{eintrag['quelle']}'"
              f"  Endungen: {endungen}")
        if eintrag.get("fehler"):
            print(f"    [fehler] {eintrag['fehler']}")
    return 0


def _abgabe_plugin(kennung: str | None):
    """Registry-Modul für eine Abgabe-Plattform; None = ILIAS-Direktpfad."""
    if not kennung:
        return None
    from iliascore import abgaben
    try:
        return abgaben.plugin(kennung)
    except KeyError as e:
        print(f"[fehler] {e}", file=sys.stderr)
        raise SystemExit(1) from e


def _browser_seite(args):
    """Kontext/Seite mit Anmeldung – startet Playwright ordnungsgemäß."""
    # sync_playwright() liefert einen Context-Manager; ohne .start() hat das
    # Objekt kein .chromium-Attribut und ensure_logged_in scheitert garantiert.
    pw = sync_playwright().start()
    try:
        browser, context, page = ensure_logged_in(
            pw, auto_login=args.auto_login,
            no_browser_fallback=getattr(args, "no_browser", False),
        )
    except Exception:
        pw.stop()
        raise
    return pw, browser, context, page


def _einheiten_aus_cache(mod, kurs_id: int, gruppe, max_age: float):
    """Zwischenspeicher des Plugins, falls es einen hat – sonst None.

    Bewusst optional: ein Plattform-Plugin ist nicht verpflichtet, einen Cache
    zu führen. Fehlt er, wird live geladen, statt still `[]` zu melden.
    """
    leser = getattr(mod, "aus_cache", None)
    if not callable(leser):
        return None
    try:
        return leser(kurs_id, gruppe=gruppe, max_age_seconds=max_age)
    except TypeError:
        return leser(kurs_id)


def _cmd_abgabe_ueber_plugin(args, mod) -> int:
    """`abgabe list` / `abgabe upload` über die Registry statt über ILIAS."""
    from iliascore import abgabe

    adapter = mod.Abgabe()
    kurs_id = int(args.course)

    try:
        if args.abgabe_cmd == "list":
            max_age = getattr(args, "max_age", None)
            if max_age is None:
                # Nur None meint den Standard – 0 ist ein bewusster Wert
                # ("immer neu laden") und darf nicht auf 12 h aufgezogen werden.
                max_age = 12 * 3600
            einheiten = None
            if not getattr(args, "refresh", False):
                einheiten = _einheiten_aus_cache(mod, kurs_id, args.group, max_age)
            if not einheiten:
                pw, browser, context, page = _browser_seite(args)
                try:
                    einheiten = adapter.einheiten(page, kurs_id, args.group)
                finally:
                    context.close()
                    browser.close()
                    if pw is not None:
                        pw.stop()
            daten = [e.to_dict() for e in (einheiten or [])]
            if args.json:
                print(json.dumps(daten, ensure_ascii=False, indent=2))
                return 0
            if not daten:
                print("[i] Keine Übungseinheiten gefunden.")
                return 0
            for e in daten:
                woche = f"Woche {e['week']:02d}" if e.get("week") else "        "
                frist = e.get("deadline_str") or "keine Frist"
                offen = "[Offen]" if e.get("is_open") else "[Frist abgelaufen]"
                print(f"  - {woche} | {e['titel']:<25} | {frist:<25} | {offen}")
            return 0

        # upload: die Einheit erst suchen, dann die Datei schicken. Die Wahl
        # über Wochenzahl ODER Titel ist bewusst die des Adapters – die
        # Plattform kennt ihre Eigenheiten besser als die Kommandozeile.
        max_age = 12 * 3600
        einheiten = _einheiten_aus_cache(mod, kurs_id, args.group, max_age) or []
        pw, browser, context, page = _browser_seite(args)
        try:
            if not einheiten:
                einheiten = adapter.einheiten(page, kurs_id, args.group)
            ziel = _einheit_suche(einheiten, args.week)
            ergebnis = adapter.hochladen(
                page, kurs_id, ziel, args.file, gruppe=args.group,
                dry_run=args.dry_run, on_log=print,
            )
        finally:
            context.close()
            browser.close()
            if pw is not None:
                pw.stop()
        if args.json:
            print(json.dumps(ergebnis.to_dict(), ensure_ascii=False, indent=2))
            return 0
        print(f"[{'dry-run' if ergebnis.dry_run() else 'ok'}] {ergebnis.meldung}")
        if ergebnis.ziel:
            print(f"       -> {ergebnis.ziel}")
        if ergebnis.screenshot:
            print(f"       Screenshot: {ergebnis.screenshot}")
        return 0
    except abgabe.AbgabeFehler as e:
        print(f"[!] {e}", file=sys.stderr)
        return 1
    except SystemExit:
        raise
    except Exception as e:  # noqa: BLE001
        print(f"[fehler] {e}", file=sys.stderr)
        return 1


def _einheit_suche(einheiten, wunsch):
    """Die Einheit zu einer Wochenzahl ODER einem Titel – wie ILIAS es nennt."""
    for e in einheiten:
        if str(e.week) == str(wunsch):
            return e
    for e in einheiten:
        if str(e.titel).strip().lower() == str(wunsch).strip().lower():
            return e
    # Kein Treffer: der Adapter darf selbst noch einmal mit dem Rohwert
    # suchen – er kennt die Titel, die ILIAS im Web anzeigt.
    return wunsch


def cmd_abgabe(args):
    """Übungsblatt-Abgabe (Upload, Listen, Trockenlauf & Deep-Links).

    Ohne `--plattform` läuft der alte ILIAS-Direktpfad: die App liest seit
    Jahren genau dessen JSON-Format. Mit `--plattform` geht derselbe Befehl
    über die Registry und liefert die neutralen Objekte aus `iliascore/abgabe.py`
    – das ist der Weg, auf dem eine zweite Plattform ohne weitere Änderung
    hier auftaucht.
    """
    from iliascore import ilias_abgabe

    if args.abgabe_cmd == "orte":
        return cmd_abgabe_orte(args)

    plattform = _abgabe_plugin(getattr(args, "plattform", None))
    if plattform is not None:
        return _cmd_abgabe_ueber_plugin(args, plattform)

    # 1. Schneller Cache-Check: Falls bereits gecached und kein --refresh angefordert
    if args.abgabe_cmd == "list" and not getattr(args, "refresh", False):
        max_age = getattr(args, "max_age", None)
        cached = ilias_abgabe.load_cached_abgabe_info(int(args.course), group_id=args.group, max_age_seconds=max_age)
        if cached:
            if args.json:
                print(json.dumps(cached.to_dict(), ensure_ascii=False, indent=2))
                return
            print(f"[i] Kurs (aus Cache): {cached.course_name} [{cached.course_id}]")
            if cached.groups:
                print(f"[i] Gefundene Tutoratsgruppen ({len(cached.groups)}):")
                for g in cached.groups:
                    is_sel = " (ausgewählt)" if cached.selected_group and g.ref_id == cached.selected_group.ref_id else ""
                    print(f"  - [{g.ref_id}] {g.title}{is_sel}")
            if cached.assignments:
                print(f"\n[i] Übungseinheiten ({len(cached.assignments)}):")
                for a in cached.assignments:
                    week_s = f"Woche {a.week:02d}" if a.week else "        "
                    dl_s = f"Frist: {a.deadline_str}" if a.deadline_str else "keine Frist"
                    open_s = "[Offen]" if a.is_open else "[Frist abgelaufen]"
                    print(f"  - {week_s} | {a.title:<25} | {dl_s:<25} | {open_s} | Status: {a.status_str}")
            return

    with sync_playwright() as pw:
        browser, context, page = ensure_logged_in(
            pw, auto_login=args.auto_login, no_browser_fallback=getattr(args, "no_browser", False)
        )
        try:
            if args.abgabe_cmd == "list":
                info = ilias_abgabe.inspect_course_abgaben(
                    page,
                    course_ref_id=int(args.course),
                    target_group_id_or_name=args.group,
                )
                if args.json:
                    print(json.dumps(info.to_dict(), ensure_ascii=False, indent=2))
                    return

                print(f"[i] Kurs: {info.course_name} [{info.course_id}]")
                if info.groups:
                    print(f"[i] Gefundene Tutoratsgruppen ({len(info.groups)}):")
                    for g in info.groups:
                        is_sel = " (ausgewählt)" if info.selected_group and g.ref_id == info.selected_group.ref_id else ""
                        print(f"  - [{g.ref_id}] {g.title}{is_sel}")

                if info.assignments:
                    print(f"\n[i] Übungseinheiten ({len(info.assignments)}):")
                    for a in info.assignments:
                        week_s = f"Woche {a.week:02d}" if a.week else "        "
                        dl_s = f"Frist: {a.deadline_str}" if a.deadline_str else "keine Frist"
                        open_s = "[Offen]" if a.is_open else "[Frist abgelaufen]"
                        print(f"  - {week_s} | {a.title:<25} | {dl_s:<25} | {open_s} | Status: {a.status_str}")
                else:
                    print("[i] Keine Übungseinheiten gefunden.")

            elif args.abgabe_cmd == "upload":
                result = ilias_abgabe.submit_assignment(
                    page,
                    course_ref_id=int(args.course),
                    week_or_title=args.week,
                    file_path=args.file,
                    group_id=args.group,
                    dry_run=args.dry_run,
                    on_log=print,
                )
                if getattr(args, "json", False):
                    print(json.dumps(result, ensure_ascii=False, indent=2))
                else:
                    status_prefix = "[ok]" if result["status"] == "ok" else "[dry-run]"
                    print(f"{status_prefix} {result['message']}")
                    if result.get("screenshot"):
                        print(f"       Screenshot: {result['screenshot']}")
        except ilias_abgabe.AbgabeGeschlossenFehler as e:
            print(f"[!] {e}", file=sys.stderr)
            sys.exit(1)
        except Exception as e:
            print(f"[fehler] {e}", file=sys.stderr)
            sys.exit(1)
        finally:
            context.close()
            browser.close()


def main():
    # Die App liest unsere Ausgabe über eine Pipe. Python puffert stdout
    # blockweise, sobald es kein Terminal ist – ohne das hier kämen alle
    # Fortschrittszeilen erst am Prozessende an, und die UI würde den Sync
    # als Stillstand zeigen und die Liste auf einmal zeigen. Zeilenweise
    # gepuffert kostet bei diesen Volumina nichts und macht den Verlauf live.
    try:
        sys.stdout.reconfigure(line_buffering=True)
        sys.stderr.reconfigure(line_buffering=True)
    except (AttributeError, ValueError):
        pass  # umgeleitetes stdout ohne reconfigure – dann eben nicht

    ap = argparse.ArgumentParser(description="ILIAS Uni Freiburg Downloader")
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("login", help="Einmalig im Browser einloggen (Session speichern)")
    sub.add_parser("list", help="Kurse anzeigen")
    sp_kurse = sub.add_parser("kurse", help="Kursliste von der Website holen und offline speichern")
    sp_kurse.add_argument("--auto-login", action="store_true",
                          help="Bei abgelaufener Session automatisch einloggen (Zugangsdaten über stdin: Benutzer\\nPasswort)")
    sp_kurse.add_argument("--no-browser", action="store_true",
                          help="Bei fehlgeschlagenem Auto-Login KEIN sichtbares Browserfenster öffnen")
    sub.add_parser("inspect", help="Struktur der Eingeloggt-Seite anzeigen (Diagnose)")

    sp_q = sub.add_parser("quellen", help="Verfügbare Quellen-Plugins anzeigen")
    qsub = sp_q.add_subparsers(dest="quellen_cmd")
    p_qlist = qsub.add_parser("list", help="Quellen auflisten (Standard)")
    p_qlist.add_argument("--json", action="store_true", help="Als JSON für die App ausgeben")
    qsub.add_parser("fehler", help="Quellen-Plugins anzeigen, die den Vertrag verletzen")
    p_qtest = qsub.add_parser("test-login", help="Zugangsdaten einer Quelle testen")
    p_qtest.add_argument("--quelle", required=True, help="Quellen-Kennung (z. B. ilias)")
    p_qtest.add_argument("--benutzer", help="Benutzername; sonst von stdin")
    p_qtest.add_argument("--passwort", help="Passwort; sonst von stdin")
    sub.add_parser("select", help="Kurse interaktiv auswählen")
    sp_sync = sub.add_parser("sync", help="Ausgewählte Kurse herunterladen")
    sp_sync.add_argument("--all", action="store_true", help="Alle Kurse laden")
    sp_sync.add_argument("--faechtner", action="store_true",
                         help="Fächer aus config.json laden und direkt sortiert speichern")
    sp_sync.add_argument("--fach-id", type=int, help="Nur das Fach mit dieser ID synchen (mit --faechtner)")
    sp_sync.add_argument("--auto-login", action="store_true",
                         help="Bei abgelaufener Session automatisch einloggen (Zugangsdaten über stdin: Benutzer\\nPasswort)")
    sp_sync.add_argument("--no-browser", action="store_true",
                         help="Bei fehlgeschlagenem Auto-Login KEIN sichtbares Browserfenster öffnen (für Daemon/Hintergrund)")
    sp_sync.add_argument("--abgabe-max-age", type=float, default=None, metavar="SEK",
                         help="Wie oft die Abgabe-Liste je Kurs neu gescannt wird "
                              "(Sekunden; 0 = bei jedem Sync; Standard: 12 h = 43200)")

    sp_daphne = sub.add_parser("daphne", help="DaphneTF (Technische Fakultät) Kurse und Login")
    dsub = sp_daphne.add_subparsers(dest="daphne_cmd", required=True)
    p_dlist = dsub.add_parser("list", help="Verfügbare DaphneTF-Kurse anzeigen")
    p_dlist.add_argument("--period", help="Semester-Slug (z. B. ws2526, ss2025). Standard: aktuellstes")
    p_dlogin = dsub.add_parser("login", help="Einloggen bei DaphneTF (Zugangsdaten via stdin oder Prompt)")

    sp_alt = sub.add_parser("altklausuren", help="Altklausuren & Prüfungsmaterialien (db.fachschaft.tf KlaDaBa)")
    altsub = sp_alt.add_subparsers(dest="alt_cmd", required=True)
    p_asearch = altsub.add_parser("search", help="Nach Fächern oder Dozenten suchen")
    p_asearch.add_argument("--query", "-q", default="", help="Suchbegriff (z. B. 'Algorithmen' oder 'Kuhn')")
    p_asearch.add_argument("--json", action="store_true", help="JSON-Ausgabe")

    p_alist = altsub.add_parser("list", help="Verfügbare Altklausuren eines Faches auflisten")
    p_alist.add_argument("--course", "-c", required=True, help="Kurs-ID oder Kursname (z. B. 89 oder 'Algorithmentheorie')")
    p_alist.add_argument("--prof", "-p", action="append", help="Optional: Dozent-ID oder Name (kann mehrfach angegeben werden)")
    p_alist.add_argument("--details", action="store_true", help="Dateiliste je Eintrag mit abrufen (langsam: 1 Request pro Eintrag)")
    p_alist.add_argument("--json", action="store_true", help="JSON-Ausgabe")
    p_alist.add_argument("--cache", action="store_true",
                         help="Zwischengespeicherten Katalog sofort ausgeben und im Hintergrund prüfen "
                              "(Ausgabe: bis zu zwei einzeilige JSON-Objekte, erst der Cache, dann frisch)")

    p_adl = altsub.add_parser("download", help="Altklausuren und Prüfungsmaterialien herunterladen")
    p_adl.add_argument("--course", "-c", required=True, help="Kurs-ID oder Kursname")
    p_adl.add_argument("--prof", "-p", action="append", help="Optional: Dozent-ID oder Name (kann mehrfach angegeben werden)")
    p_adl.add_argument("--kategorie", action="append",
                       help="Optional: nur 'Altklausuren', 'Gedaechtnisprotokolle' oder "
                            "'Zusammenfassungen & Material' (kann mehrfach angegeben werden)")
    p_adl.add_argument("--submission", action="append", type=int, metavar="ID",
                       help="Nur diesen Eintrag herunterladen (kann mehrfach angegeben werden). "
                            "Ohne diese Angabe wird der ganze Kurs geladen.")
    p_adl.add_argument("--dest", "-d", help="Zielordner (Standard: downloads/<Fach>)")
    p_adl.add_argument("--auto-login", action="store_true", help="Janus-Auto-Login via stdin Zugangsdaten")
    p_adl.add_argument("--progress-json", action="store_true",
                       help="Fortschritt als NDJSON-Zeilen auf stdout (je Zeile ein Objekt mit 'event'). "
                            "Statt der Textausgabe – gedacht für die App-Oberfläche.")

    sp_abg = sub.add_parser("abgabe", help="Übungsblatt-Abgabe (Listen, Upload, Trockenlauf)")
    abgsub = sp_abg.add_subparsers(dest="abgabe_cmd", required=True)

    # Registry: welche Plattformen es überhaupt gibt. Das ist der Blick, den die
    # App braucht, um im Abgabe-Reiter überhaupt eine Auswahl anzubieten.
    p_orte = abgsub.add_parser("orte", help="Verfügbare Abgabe-Plattformen (Plugins) auflisten")
    p_orte.add_argument("--json", action="store_true", help="JSON-Ausgabe")
    p_orte.add_argument("--fehler", action="store_true",
                        help="Nur die Plugins, die den Vertrag verletzen")

    # Die Endungsauswahl braucht die App für die Regeln-Oberfläche. Sie kommt
    # aus Python, damit beide Seiten dieselbe Liste führen – eine zweite Liste
    # in Swift würde beim nächsten Update still abweichen.
    p_dty = sub.add_parser("dateitypen",
                           help="Dateiendungen nach Typ für die Auswahl in den Regeln")
    p_dty.add_argument("--json", action="store_true", help="JSON-Ausgabe")

    # Die Datei-Regeln zeigen je Bindung nur die Endungen, die dort wirklich
    # vorkommen. Dieses Kommando liefert sie; ohne Fach-Angabe liest es nur den
    # Cache, mit Fach-Angabe ermittelt es bei Bedarf neu.
    p_end = sub.add_parser(
        "endungen",
        help="Ermittelte Dateiendungen je Quellen-Bindung (für die Datei-Regeln)")
    p_end.add_argument("--id", type=int, help="Fach per ID")
    p_end.add_argument("--name", help="Fach per Name")
    p_end.add_argument("--quelle", help="Nur diese Quellen-Kennung (z.B. ilias)")
    p_end.add_argument("--bindung", help="Nur diese Bindung des Fachs (Kennung aus 'fach quellen')")
    p_end.add_argument("--refresh", action="store_true",
                       help="Cache ignorieren und frisch ermitteln")
    p_end.add_argument("--max-age", type=float, default=None,
                       help="Cache in Sekunden für abgelaufen erklären (z.B. 0 = immer neu)")
    p_end.add_argument("--no-browser", action="store_true",
                       help="Kein sichtbares Fenster (Vorgabe – die Ermittlung "
                            "öffnet grundsätzlich keinen)")
    p_end.add_argument("--json", action="store_true", help="JSON-Ausgabe")

    p_abg_list = abgsub.add_parser("list", help="Abgaben und Gruppen eines Kurses auflisten")
    p_abg_list.add_argument("--course", "-c", required=True, help="Kurs-ID (z. B. 4165011)")
    p_abg_list.add_argument("--group", "-g", help="Optionale Tutoratsgruppen-ID oder Name")
    p_abg_list.add_argument("--refresh", action="store_true", help="Cache ignorieren und frisch von ILIAS laden")
    p_abg_list.add_argument("--max-age", type=float, default=None, help="Maximales Cache-Alter in Sekunden (z. B. 43200)")
    p_abg_list.add_argument("--auto-login", action="store_true", help="Auto-Login via stdin")
    p_abg_list.add_argument("--no-browser", action="store_true", help="Kein sichtbares Fenster")
    p_abg_list.add_argument("--json", action="store_true", help="JSON-Ausgabe")
    p_abg_list.add_argument("--plattform", default=None,
                            help="Abgabe-Plugin (z. B. ilias). Ohne Angabe: ILIAS-Direktpfad")

    p_abg_up = abgsub.add_parser("upload", help="Übungsblatt-PDF auf ILIAS hochladen oder Trockenlauf ausführen")
    p_abg_up.add_argument("--course", "-c", required=True, help="Kurs-ID (z. B. 4165011)")
    p_abg_up.add_argument("--week", "-w", required=True, help="Wochen-/Blattnummer (z. B. 4 oder 'Blatt 4')")
    p_abg_up.add_argument("--file", "-f", required=True, help="Pfad zur Abgabe-PDF")
    p_abg_up.add_argument("--group", "-g", help="Optionale Tutoratsgruppen-ID oder Name")
    p_abg_up.add_argument("--dry-run", action="store_true", help="Trockenlauf: Navigation & Formular testen ohne echten Upload")
    p_abg_up.add_argument("--auto-login", action="store_true", help="Auto-Login via stdin")
    p_abg_up.add_argument("--no-browser", action="store_true", help="Kein sichtbares Fenster")
    p_abg_up.add_argument("--json", action="store_true", help="JSON-Ausgabe")
    p_abg_up.add_argument("--plattform", default=None,
                          help="Abgabe-Plugin (z. B. ilias). Ohne Angabe: ILIAS-Direktpfad")

    sp_fach = sub.add_parser("fach", help="Fächer verwalten (neues Schema)")
    fsub = sp_fach.add_subparsers(dest="fach_cmd", required=True)
    p_add = fsub.add_parser("add", help="Fach anlegen/aktualisieren")
    p_add.add_argument("--id", type=int, help="Kurs-ID der Quelle (z. B. aus 'run.py list')")
    p_add.add_argument("--kurs", help="Kurs per Name oder ID auflösen (Quellen mit Kursliste)")
    p_add.add_argument("--name", required=True, help="Fachname")
    p_add.add_argument("--quelle", default="auto",
                       help="Quelle; 'auto' (Standard) erkennt sie am Link, "
                            "sonst die Kennung aus 'run.py quellen' (ilias, daphne, web, html, ...)")
    p_add.add_argument("--ohne-erkennung", action="store_true",
                       help="Nicht am Link raten, sondern --quelle erzwingen")
    p_add.add_argument("--link", help="Link zur Website mit PDFs (DaphneTF, Nextcloud-Share oder allgemeine Seite)")
    p_add.add_argument("--feld", action="append", metavar="KEY=WERT",
                       help="Zusatzfeld der Quelle (mehrfach), z. B. --feld semester=ws2526")
    p_add.add_argument("--pfad",
                       help="Eigener Zielordner; leer = Standard (downloads/<Fachname>). "
                            "Beim Anlegen wird nichts verschoben – der Ordner entsteht erst beim Sync.")
    p_add.add_argument("--keine-endungen", dest="keine_endungen", action="store_true",
                       help="Beim Anlegen keine Endungen ermitteln (spart einen Netzzugriff)")
    p_add.add_argument("--auto-login", action="store_true",
                       help="Zugangsdaten via stdin für die Endungs-Ermittlung "
                            "(nur nötig, wenn die Quelle eine Anmeldung braucht)")
    p_add.add_argument("--no-browser", action="store_true",
                       help="Bei der Ermittlung kein sichtbares Browserfenster öffnen")
    fsub.add_parser("list", help="Fächer anzeigen")

    # --- Quellen- und Abgabe-Bindungen eines Faches ---
    p_fq = fsub.add_parser("quellen", help="Quellen-Bindungen eines Fachs anzeigen")
    p_fq.add_argument("--id", type=int, help="Fach per ID")
    p_fq.add_argument("--name", help="Fach per Name")
    p_fq.add_argument("--json", action="store_true", help="JSON-Ausgabe")

    p_fqh = fsub.add_parser("quelle-hinzu",
                            help="Weitere Quelle an ein Fach hängen (auch dieselbe zweimal)")
    p_fqh.add_argument("--id", type=int, help="Fach per ID")
    p_fqh.add_argument("--name", help="Fach per Name")
    p_fqh.add_argument("--quelle", default="auto",
                       help="Quelle; 'auto' erkennt sie am Link, sonst die Kennung aus 'run.py quellen'")
    p_fqh.add_argument("--ohne-erkennung", action="store_true",
                       help="Nicht am Link raten, sondern --quelle erzwingen")
    p_fqh.add_argument("--kurs-id", dest="kurs_id", type=int,
                       help="Kurs-ID der neuen Quelle (bei Quellen ohne Kursliste)")
    p_fqh.add_argument("--kurs", help="Kurs der neuen Quelle über die Kursliste auflösen")
    p_fqh.add_argument("--link", help="Link der neuen Quelle")
    p_fqh.add_argument("--feld", action="append", metavar="KEY=WERT",
                       help="Zusatzfeld der Quelle (mehrfach)")
    p_fqh.add_argument("--endungen", help="Dateiendungen dieser Quelle (kommagetrennt, z. B. .pdf,.png)")
    p_fqh.add_argument("--ausschluss-stichworte",
                       help="Nie herunterladen, wenn der Pfad diese Wörter enthält (kommagetrennt)")
    p_fqh.add_argument("--keine-endungen", dest="keine_endungen", action="store_true",
                       help="Beim Hängen keine Endungen ermitteln (spart einen Netzzugriff)")
    p_fqh.add_argument("--auto-login", action="store_true",
                       help="Zugangsdaten via stdin für die Endungs-Ermittlung")
    p_fqh.add_argument("--no-browser", action="store_true",
                       help="Bei der Ermittlung kein sichtbares Browserfenster öffnen")
    p_fqh.add_argument("--abgabe", action="store_true",
                       help="Diese Quelle als Abgabe-Ort festlegen")

    p_fqw = fsub.add_parser("quelle-weg", help="Quelle von einem Fach entfernen")
    p_fqw.add_argument("--id", type=int, help="Fach per ID")
    p_fqw.add_argument("--name", help="Fach per Name")
    p_fqw.add_argument("--bindung", required=True, help="Kennung der Bindung (siehe 'fach quellen')")

    # Die Reihenfolge der Bindungen ist die Abfrage-Reihenfolge des Syncs und
    # entscheidet bei gleichen Dateinamen. Sie zu ändern darf die Bindungen nicht
    # neu anlegen – deshalb eigener Befehl statt "entfernen und neu hinzufügen",
    # das Endungen und Stichworte verschlüsselt.
    p_fqo = fsub.add_parser("quellen-ordnen",
                            help="Reihenfolge der Quellen eines Fachs ändern")
    p_fqo.add_argument("--id", type=int, help="Fach per ID")
    p_fqo.add_argument("--name", help="Fach per Name")
    p_fqo.add_argument("--reihenfolge", required=True,
                       help="Kennungen in der gewünschten Reihenfolge, "
                            "kommagetrennt (z. B. 2,0,1)")

    p_fa = fsub.add_parser("abgaben", help="Eigenständige Abgabe-Orte anzeigen")
    p_fa.add_argument("--id", type=int, help="Fach per ID")
    p_fa.add_argument("--name", help="Fach per Name")
    p_fa.add_argument("--json", action="store_true", help="JSON-Ausgabe")
    p_fah = fsub.add_parser("abgabe-hinzu", help="Unabhängigen Abgabe-Ort hinzufügen")
    p_fah.add_argument("--id", type=int, help="Fach per ID")
    p_fah.add_argument("--name", help="Fach per Name")
    p_fah.add_argument("--plattform", required=True, help="Abgabe-Plugin, z. B. ilias")
    p_fah.add_argument("--kurs-id", type=int,
                       help="Kurs-ID auf der Abgabe-Plattform. Bei ILIAS "
                            "nicht nötig: es ist der ILIAS-Kurs der Material-Quelle.")
    p_fah.add_argument("--link", help="Abgabe-Link für Plattformen ohne Kurs-ID")
    p_fah.add_argument("--quelle-binding", dest="quelle_bindung",
                       help="Kennung der Quellen-Bindung, über die abgegeben wird "
                            "(siehe 'fach quellen'). Macht den Abgabe-Ort eindeutig.")
    p_fah.add_argument("--feld", action="append", metavar="TYP=WERT",
                       help="Zusatzfeld der Plattform, mehrfach möglich "
                            "(z. B. --feld url=…)")
    p_fah.add_argument("--aktiv", action="store_true",
                       help="Diesen Abgabe-Ort als aktiven wählen (sonst nur eintragen)")
    p_faw = fsub.add_parser("abgabe-weg", help="Abgabe-Ort entfernen")
    p_faw.add_argument("--id", type=int, help="Fach per ID")
    p_faw.add_argument("--name", help="Fach per Name")
    p_faw.add_argument("--bindung", required=True, help="Kennung aus 'fach abgaben'")

    p_fabg = fsub.add_parser("set-abgabe", help="Abgabe-Ort des Fachs setzen")
    p_fabg.add_argument("--id", type=int, help="Fach per ID")
    p_fabg.add_argument("--name", help="Fach per Name")
    p_fabg.add_argument("--bindung", help="Kennung der Abgabe-Bindung (siehe 'fach abgaben')")
    p_fabg.add_argument("--keine", action="store_true", help="Abgabe-Ort entfernen")

    p_fdr = fsub.add_parser("set-dateiregeln",
                            help="Datei-Regeln einer Quelle: Endungen und Stichwort-Ausschluss")
    p_fdr.add_argument("--id", type=int, help="Fach per ID")
    p_fdr.add_argument("--name", help="Fach per Name")
    p_fdr.add_argument("--bindung", required=True, help="Kennung der Bindung (siehe 'fach quellen')")
    p_fdr.add_argument("--endungen", help="Dateiendungen (kommagetrennt); leer = keine")
    p_fdr.add_argument("--ausschluss-stichworte", help="Nie herunterladen (kommagetrennt)")
    p_fdr.add_argument("--include-stichworte", action="store_true", default=None,
                       help="Nur Dateien mit Stichworten herunterladen (invertiert Ausschluss)")
    p_fdr.add_argument("--ausschluss-stichworte-invert", action="store_true", default=None,
                       help="Alias für --include-stichworte")
    p_fdr.add_argument("--standard", action="store_true",
                       help="Regeln entfernen: wieder exakt das Verhalten ohne Auswahl")
    p_rm = fsub.add_parser("remove", help="Fach entfernen")
    p_rm.add_argument("--id", type=int, help="Fach per ID entfernen")
    p_rm.add_argument("--name", help="Fach per Name entfernen")
    p_dt = fsub.add_parser(
        "dateien",
        help="Liste der Dateien, die StudySync nachweislich in den Fachordner geschrieben hat")
    p_dt.add_argument("--id", type=int, help="Fach per ID")
    p_dt.add_argument("--name", help="Fach per Name")
    p_regeln = fsub.add_parser("set-regeln", help="Stichwortregeln setzen")
    p_regeln.add_argument("--id", type=int, help="Fach per ID")
    p_regeln.add_argument("--name", help="Fach per Name")
    p_regeln.add_argument("--folie", help="Stichworte für Folien (kommagetrennt)")
    p_regeln.add_argument("--uebung", help="Stichworte für Übungen (kommagetrennt)")
    p_regeln.add_argument("--ausschluss", help="Stichworte zum Ausschließen (kommagetrennt)")
    p_regeln.add_argument("--eigene-json", help='Selbst benannte Zielordner als JSON-Array, z.B. \'[{"ordner":"Muster","stichworte":["muster"]}]\'')
    p_plan = fsub.add_parser("set-plan", help="Sync-Zeitplan pro Fach setzen")
    p_plan.add_argument("--id", type=int, help="Fach per ID")
    p_plan.add_argument("--name", help="Fach per Name")
    for day in ["montag", "dienstag", "mittwoch", "donnerstag", "freitag", "samstag", "sonntag"]:
        p_plan.add_argument(f"--{day}", help="Uhrzeit HH:MM (mehrere mit Komma, z.B. 08:00,18:00); leer = Tag entfernen")
    p_extraktion = fsub.add_parser("set-extraktion", help="Suchworte für die Abgabedatum-Extraktion setzen")
    p_extraktion.add_argument("--id", type=int, help="Fach per ID")
    p_extraktion.add_argument("--name", help="Fach per Name")
    p_extraktion.add_argument("--woerter", help="Worte, nach denen das Abgabedatum steht (kommagetrennt); leer = entfernen")
    p_pfad = fsub.add_parser("set-pfad", help="Eigenen Zielordner pro Fach setzen")
    p_pfad.add_argument("--id", type=int, help="Fach per ID")
    p_pfad.add_argument("--name", help="Fach per Name")
    p_pfad.add_argument("--pfad", help="Absoluter Ordnerpfad; leer = Standard (downloads/<Fachname>)")
    p_pfad.add_argument("--ohne-ordner", action="store_true",
                        help="Nur den Pfad eintragen, den vorhandenen Ordner nicht mitschleppen")
    p_umbenennen = fsub.add_parser("umbenennen", help="Fach umbenennen (Download-Ordner wandert mit)")
    p_umbenennen.add_argument("--id", type=int, help="Fach per ID")
    p_umbenennen.add_argument("--name", help="Fach per aktuellem Name")
    p_umbenennen.add_argument("--neuer-name", required=True, dest="neuer_name",
                              help="Neuer Anzeigename des Fachs")
    p_vorlage = fsub.add_parser("set-vorlage", help="Regeln + Abgabe-Stichworte + Plan des Faches als Vorlage speichern")
    p_vorlage.add_argument("--id", type=int, help="Fach per ID")
    p_vorlage.add_argument("--name", help="Fach per Name")
    p_anwenden = fsub.add_parser("vorlage-anwenden", help="Gespeicherte Vorlage auf ein Fach anwenden")
    p_anwenden.add_argument("--id", type=int, help="Fach per ID")
    p_anwenden.add_argument("--name", help="Fach per Name")
    p_all = fsub.add_parser("set-all", help="Regeln + Abgabe-Stichworte + Plan in einem Schreibvorgang setzen")
    p_all.add_argument("--id", type=int, help="Fach per ID")
    p_all.add_argument("--name", help="Fach per Name")
    p_all.add_argument("--folie", help="Stichworte für Folien (kommagetrennt)")
    p_all.add_argument("--uebung", help="Stichworte für Übungen (kommagetrennt)")
    p_all.add_argument("--ausschluss", help="Stichworte zum Ausschließen (kommagetrennt)")
    p_all.add_argument("--woerter", help="Worte, nach denen das Abgabedatum steht (kommagetrennt)")
    p_all.add_argument("--eigene-json", help='Selbst benannte Zielordner als JSON-Array, z.B. \'[{"ordner":"Muster","stichworte":["muster"]}]\'')
    for day in ["montag", "dienstag", "mittwoch", "donnerstag", "freitag", "samstag", "sonntag"]:
        p_all.add_argument(f"--{day}", help="Uhrzeit HH:MM (mehrere mit Komma, z.B. 08:00,18:00); leer = Tag entfernen, fehlend = unverändert")

    sp_sort = sub.add_parser("sortieren", help="Downloads nach Stichworten sortieren")
    sp_sort.add_argument("--fach", help="Nur dieses Fach sortieren (Name)")
    sp_sort.add_argument("--ausfuehren", action="store_true", help="Wirklich verschieben (sonst nur Plan)")
    sp_sort.add_argument("--datei", help="Einzelne Datei (absoluter Pfad) per Drag&Drop einordnen")
    sp_sort.add_argument("--fach-id", type=int, help="Fach-ID (zusammen mit --datei)")
    sp_sort.add_argument("--dry-run", action="store_true", help="Mit --datei: nur JSON-Vorschlag ausgeben, nichts verschieben")
    sp_sort.add_argument("--ziel", choices=["folie", "folien", "uebung", "sonstiges"], help="Mit --datei: Ziel-Kategorie (überschreibt die Automatik)")
    sp_auto = sub.add_parser("autosync", help="Auto-Sync einmal ausführen oder alten LaunchAgent entfernen")
    asub = sp_auto.add_subparsers(dest="autosync_cmd", required=True)
    asub.add_parser("run", help="Fällige Fächer einmalig synchronisieren")
    asub.add_parser("install", help="Alten LaunchAgent entfernen (Migration zum App-Anmeldeobjekt)")
    asub.add_parser("uninstall", help="LaunchAgent entfernen")
    args = ap.parse_args()

    # Ein unlesbares config.json ist ein Fehler des Nutzerdatens, kein
    # Programmfehler: eine Spur "ConfigUnlesbarFehler" mitten in der Ausgabe
    # bröte jedes Skript, das auf stdout wartet. Der Aufrufer bekommt eine
    # Meldung auf stderr und Exit-Code 2 – und vor allem wird nichts
    # überschrieben.
    try:
        load_config()
    except ConfigUnlesbarFehler as exc:
        print(f"[!] {CONFIG_FILE.name} ist kein gültiges JSON ({exc}).", file=sys.stderr)
        print(f"    Nichts wurde verändert. Sicherung: {CONFIG_FILE.with_suffix('.json.bak')}",
              file=sys.stderr)
        sys.exit(2)

    if args.cmd == "dateitypen":
        from iliascore import filetypes

        if not getattr(args, "json", False):
            for gruppe in filetypes.endungen_nach_typ():
                print(f"{gruppe['typ']}: {', '.join(gruppe['endungen'])}")
            return 0
        print(json.dumps({
            "typen": filetypes.endungen_nach_typ(),
            # Was heute ohne Auswahl geladen würde. Die Oberfläche braucht das
            # für den Ausgangszustand der Kontrollkästchen – und für den
            # Hinweis, dass eine Auswahl nur gegenüber diesem Stand etwas ändert.
            "standard": sorted(filetypes.SUPPORTED_EXTENSIONS),
        }, ensure_ascii=False, indent=2))
        return 0

    if args.cmd == "endungen":
        sys.exit(cmd_endungen(args))
        return

    if args.cmd == "quellen":
        sys.exit(cmd_quellen(args))
        return

    if args.cmd == "fach":
        from iliascore.config import config_sperre
        with config_sperre():
            return cmd_fach(args)

    if args.cmd == "daphne":
        cmd_daphne(args)
        return

    if args.cmd == "altklausuren":
        cmd_altklausuren(args)
        return

    if args.cmd == "abgabe":
        # Rückgabewert durchreichen: sonst erreicht der Exit-Code des
        # Auftrags den Aufrufer nie (sys.exit(None) wäre immer 0).
        return cmd_abgabe(args)

    if args.cmd == "autosync":
        cmd_autosync(args)
        return

    if args.cmd == "sortieren":
        cmd_sortieren(args)
        return

    if args.cmd == "sync":
        # Browser wird nur gestartet, wenn tatsächlich ILIAS-/Kurs-Sync nötig ist.
        # Exit-Code ≠ 0 bei fehlerhaftem Lauf (Session-Ablauf o. ä.), damit
        # Daemon/autosync den Sync NICHT als erledigt markieren.
        sys.exit(cmd_sync(None, args.all, args.faechtner, args.fach_id, args.auto_login,
                         args.no_browser, abgabe_max_age=args.abgabe_max_age))
        return

    with sync_playwright() as pw:
        if args.cmd == "login":
            cmd_login(pw)
        elif args.cmd == "list":
            cmd_list(pw)
        elif args.cmd == "kurse":
            # Rückgabewert durchreichen: sonst meldet die App einen fehlgeschla-
            # genen Login als Erfolg (Exit-Code 0).
            sys.exit(cmd_kurse(pw, args.auto_login, args.no_browser) or 0)
        elif args.cmd == "inspect":
            cmd_inspect(pw)
        elif args.cmd == "select":
            cmd_select(pw)


if __name__ == "__main__":
    sys.exit(main() or 0)

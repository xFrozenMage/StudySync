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
import os
import queue
import re
import socket
import sys
import threading
import time
import urllib.error
import urllib.request
from pathlib import Path

from iliascore import filetypes, manifest, versions
from iliascore.config import atomic_write_text

from playwright.sync_api import TimeoutError as PlaywrightTimeoutError
from playwright.sync_api import sync_playwright

BASE_URL = "https://ilias.uni-freiburg.de"
LOGIN_URL = f"{BASE_URL}/login.php?client_id=unifreiburg&cmd=force_login"
MEIN_BEREICH_URL = (
    f"{BASE_URL}/ilias.php?baseClass=ilPersonalDesktopGUI&cmd=jumpToSelectedItems"
)

HERE = Path(__file__).resolve().parent
SESSION_FILE = HERE / "session.json"
CONFIG_FILE = HERE / "config.json"

# Wird auf "positiv eingeloggt" geprüft (Elemente, die NUR im eingeloggten Zustand existieren)
from iliascore import quellen
from iliascore.quellen import _support as support

LOGGED_IN_INDICATORS = [
    "a[href*='cmd=logout']",
    "a[href*='logout']",
    ".ilMainMenu",
    ".ilTopBar",
    "#il_top_nav",
    "a[href*='cmd=jumpToSelectedItems']",
    ".ilMainHeader",
    ".ilHeader",
]


def load_config() -> dict:
    if CONFIG_FILE.exists():
        return json.loads(CONFIG_FILE.read_text())
    return {"selected_courses": [], "download_dir": str(HERE / "downloads")}


def save_config(cfg: dict) -> None:
    atomic_write_text(CONFIG_FILE, json.dumps(cfg, indent=2, ensure_ascii=False))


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
    try:
        page.wait_for_selector(", ".join(LOGGED_IN_INDICATORS), timeout=2500)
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


def try_auto_login(pw):
    """Headless-Login über den Uni-Logindienst (myLogin/Shibboleth).

    Fluss: ILIAS-Loginseite → Shibboleth-Submit → myLogin-IdP (2 Felder
    ``LoginForm[username]``/``LoginForm[password]``) → zurück zu ILIAS.

    Zugangsdaten kommen über stdin (Zeile 1: Benutzername, Zeile 2: Passwort),
    NICHT über Kommandozeilen-Argumente → nichts in Prozessliste/Shell-History.
    Gibt (browser, context, page) bei Erfolg zurück, sonst None.
    """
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
            return None

        # Schritt 2: Zugangsdaten im myLogin-Formular eintragen und absenden.
        form = page.locator("form[action*='/authn/login']")
        if form.count() == 0:
            print("[!] Auto-Login: myLogin-Formular nicht gefunden.")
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
            page.wait_for_selector(", ".join(LOGGED_IN_INDICATORS), timeout=15000)
        except PlaywrightTimeoutError:
            pass
        if is_logged_in(page) and not still_on_login_screen(page):
            context.storage_state(path=str(SESSION_FILE))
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
                     no_browser_fallback=False):
    """Gibt eine (browser, context, page) zurück, die mit einer gültigen Session verbunden ist."""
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
        ergebnis = try_auto_login(pw)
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
            page.wait_for_selector(", ".join(LOGGED_IN_INDICATORS), timeout=2500)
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
    context.storage_state(path=str(SESSION_FILE))
    print(f"[ok] Session gespeichert: {SESSION_FILE}")
    return browser, context, page


COURSE_LINK_RE = re.compile(r"(?:goto\.php|goto_)/?(?:crs|grp)/?(\d+)")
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
    """Findet Kurse über die 'Mein Bereich'-Seite (ILIAS 7+/9).

    Bevorzugt die Mitgliedschafts-Übersicht (ilMembershipOverviewGUI), die Kurse
    und Gruppen als `.il-item`-Boxen mit `goto.php/crs/<id>`/`goto.php/grp/<id>`
    Links darstellt.
    """
    # Nur navigieren, wenn wir nicht schon auf der Mitgliederübersicht sind
    # (ein erneutes goto auf dieselbe URL kann in einer Redirect-Schleife hängen).
    # Messen gegen den SCRIPT-Namen (ilias.php) geht nicht – der taucht auf nahezu
    # jeder ILIAS-Unterseite auf. Stattdessen auf den Navigations-Parameter prüfen.
    on_overview = (
        "jumpToSelectedItems" in page.url
        or "ilMembershipOverviewGUI" in page.url
        or page.locator(".il-item").count() > 0
    )
    if not on_overview:
        try:
            page.goto(MEIN_BEREICH_URL, wait_until="domcontentloaded", timeout=30000)
            page.wait_for_timeout(1500)
        except PlaywrightTimeoutError:
            pass
    courses = []
    seen = set()

    # a) ILIAS-Mitgliederübersicht: .il-item Boxen
    items = page.locator(".il-item")
    icnt = items.count()
    for i in range(icnt):
        try:
            item = items.nth(i)
            # Kurs-/Gruppen-Link innerhalb der Box
            link = item.locator("a[href*='goto.'], a[href*='goto_'], a[href*='goto.php']").first
            href = link.get_attribute("href") or ""
            m = COURSE_LINK_RE.search(href)
            if not m:
                continue
            cid = int(m.group(1))
            if cid in seen:
                continue
            seen.add(cid)
            # Titel aus Überschrift nehmen
            name = ""
            for sel in [".il-mobile-info-heading", "h3", "h4", ".il-item-title", ".il-item__title", "strong", "b"]:
                el = item.locator(sel).first
                try:
                    t = el.inner_text(timeout=1500).strip()
                    if t:
                        name = t
                        break
                except Exception:
                    continue
            if not name:
                name = link.inner_text().strip() or str(cid)
            courses.append({"id": cid, "name": name, "url": absolutize_link(href)})
        except Exception:
            continue

    if courses:
        return courses

    # b) Fallback: klassische goto-..._crs_-Links
    links = page.locator("a[href*='_crs_']")
    cnt = links.count()
    for i in range(cnt):
        try:
            link = links.nth(i)
            href = link.get_attribute("href") or ""
            m = COURSE_LINK_RE.search(href)
            if not m:
                continue
            cid = int(m.group(1))
            if cid in seen:
                continue
            seen.add(cid)
            name = link.inner_text().strip() or str(cid)
            courses.append({"id": cid, "name": name, "url": absolutize_link(href)})
        except Exception:
            continue

    return courses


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
    return sel or courses


def cleanup_part_files(root: Path):
    """Entfernt abgebrochene .part-Temp-Dateien aus einem früheren Lauf."""
    for part in root.rglob("*.part"):
        try:
            part.unlink()
        except Exception:
            pass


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
    return re.sub(r'[\\/:*?"<>|]', "_", name).strip() or "kurs"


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


def goto_with_retry(page, url: str, retries: int = 4) -> bool:
    for attempt in range(retries):
        try:
            page.goto(url, wait_until="domcontentloaded", timeout=45000)
            return True
        except Exception:
            if attempt == retries - 1:
                return False
            time.sleep(2 + attempt * 2)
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
    from iliascore import tls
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


def head_pdf(opener, href: str) -> tuple[tuple[str, str], int, str]:
    """HEAD-Request: liefert (content-type, content-length) und Status."""
    req = urllib.request.Request(href, method="HEAD")
    try:
        with opener.open(req, timeout=20) as resp:
            ct = resp.headers.get("Content-Type", "")
            cl = resp.headers.get("Content-Length", "")
            disp = "".join(resp.headers.get_all("Content-Disposition", []) or [])
            return (";".join([ct, cl, disp])), resp.status, ct.lower()
    except urllib.error.HTTPError as e:
        return "", e.code, (e.headers.get("Content-Type") or "").lower()
    except Exception:
        return "", -1, ""


def get_pdf(opener, href: str) -> bytes | None:
    """GET-Request: liefert den Dateiinhalt (nur bei 200/206).

    Der Timeout gilt pro Socket-Operation; das globale Default-Timeout wird
    bewusst nicht angefasst (Thread-Sicherheit)."""
    req = urllib.request.Request(href)
    try:
        with opener.open(req, timeout=120) as resp:
            total = int(resp.headers.get("Content-Length") or -1)
            chunks = []
            got = 0
            while True:
                chunk = resp.read(65536)
                if not chunk:
                    break
                chunks.append(chunk)
                got += len(chunk)
                if total >= 0 and got >= total:
                    break
            return b"".join(chunks)
    except Exception:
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
    """Eindeutiger .part-Pfad neben dem Ziel.

    Zwei Threads desselben Syncs können identische Dateinamen bekommen
    (gleiche Folge/Unterordner). Ohne eindeutigen Temp-Namen würden beide in
    dieselbe .part-Datei schreiben (Lost Update bzw. korrupte PDF). Der
    Namensrest ".part" bleibt erhalten, damit ein Cleanup (rglob("*.part"))
    Übertragungsreste weiterhin findet.
    """
    import uuid

    return dest.with_name(f"{dest.name}~{uuid.uuid4().hex[:8]}.part")


def _ist_uebungs_ziel(folder_context: str, dest: Path) -> bool:
    """True, wenn der Zielpfad auf ein Übungsblatt zeigt (nur die werden auf
    Silent Updates geprüft – Folien/Kurs-Material bleiben beim schnellen Skip)."""
    text = f"{folder_context} {dest.as_posix()}".lower()
    return "uebung" in text or "übung" in text


def _finish_download(tmp: Path, dest: Path, message: str, pruefe_version: bool) -> None:
    """Legt die heruntergeladene Datei atomar unter dest (oder daneben) ab.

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
        print(f"  [version] datei={ziel.name} pfad={ziel}", flush=True)
    elif status == "parallel":
        print(f"  [ok] {ziel.name} (eigene Datei {dest.name} belegt den Namen)", flush=True)
    elif status == "unveraendert":
        print(f"  [überspringen] unverändert: {dest.name}", flush=True)
    else:
        print(message, flush=True)


def download_one(opener, href: str, name: str, dest: Path, pruefe_version: bool = False):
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
    try:
        cname = sanitize(name)
        sfx = filetypes.get_supported_extension(cname)
        if sfx:
            dest = dest.with_name(cname)
            if _is_valid_file(dest) and not pruefe_version and versions.ist_sync_eigentum(dest):
                print(f"  [überspringen] vorhanden: {dest.name}", flush=True)
                return True

        meta, status, ctype = head_pdf(opener, href)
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
            dest = dest.with_name(cname)
            if _is_valid_file(dest) and not pruefe_version and versions.ist_sync_eigentum(dest):
                print(f"  [überspringen] vorhanden: {dest.name}", flush=True)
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

        body = get_pdf(opener, href)
        if body is None:
            print(f"  [fehler] Download '{name}': Netzwerkfehler", flush=True)
            return True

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

        dest = dest.with_name(cname)
        if dest.suffix.lower() == ".pdf" and not body.startswith(b"%PDF"):
            print(f"  [überspringen] keine gültige PDF (Inhalt, {len(body)} Bytes): {dest.name}", flush=True)
            return True

        dest.parent.mkdir(parents=True, exist_ok=True)
        tmp = _temp_download_path(dest)
        with open(tmp, "wb") as fh:
            fh.write(body)
            fh.flush()
            os.fsync(fh.fileno())
        _finish_download(tmp, dest, f"  [ok] {dest.name}", pruefe_version)
    except SessionAbgelaufenFehler:
        raise
    except Exception as ex:
        print(f"  [fehler] Download '{name}': {ex}", flush=True)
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


def download_item_recursive(page, url: str, target_dir: Path, visited: set, depth: int,
                            sorter=None, folder_context: str = ""):
    if url in visited:
        return
    visited.add(url)
    if depth > 20:
        return
    if not goto_with_retry(page, url):
        print(f"  [fehler] Seite nicht ladbar: {url}")
        return
    wait_for_container_items(page)

    # Alle Kopfzeilen in EINEM DOM-Pass einsammeln (viel schneller als viele Locator-Aufrufe)
    raw = page.eval_on_selector_all(
        ".il_ContainerItemTitle",
        """nodes => nodes.map(n => {
            const a = n.querySelector('a[href*="ilias.php"], a[href*="goto.php"], a[href*="_file_"], a[href*="_fold_"]');
            return { href: a ? a.getAttribute('href') : '', text: (n.textContent || '').trim().replace(/\\s+/g, ' ').slice(0, 120) };
        })""",
    )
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
            entries.append({"kind": kind, "ref": ref, "href": href,
                            "name": sanitize(txt) if txt else str(ref)})
        except Exception:
            continue

    # Phase 2: Dateien herunterladen (keine Navigation nötig, Seite bleibt stabil)
    # Pro Datei ein Thread mit hartem Timeout, damit hängende Server-Streams blockieren
    opener, _ = http_opener()
    for e in entries:
        if e["kind"] != "file":
            continue
        name = e["name"]
        if sorter is not None:
            dest = sorter.final_dest(folder_context, name)
        else:
            dest = target_dir / name
        pruefe_version = _ist_uebungs_ziel(folder_context, dest)
        q = queue.Queue()
        def worker(e=e, name=name, dest=dest, pruefe_version=pruefe_version):
            # e/name/dest/pruefe_version als Default-Argumente binden: Der Thread
            # läuft nach dem Timeout evtl. im Hintergrund weiter und darf dann
            # nicht die Werte der NÄCHSTEN Schleifeniteration sehen (Closure-
            # Capture-Race).
            try:
                file_url = resolve_folder_url(e["href"])
                r = download_one(opener, file_url, name, dest, pruefe_version)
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
            # Kurz auf den Rest warten; falls der Thread danach weiterläuft,
            # kann er nur noch eine .part-Datei hinterlassen (niemals eine fertige).
            t.join(timeout=10)
        if status == "abort":
            raise wert
        time.sleep(0.2)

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
        download_item_recursive(page, sub_url, sub_dir, visited, depth + 1, sorter, sub_ctx)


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
    cfg = load_config()
    cfg["selected_courses"] = [
        {"id": c["id"], "name": c["name"]} for c in sel
    ]
    save_config(cfg)
    print(f"[ok] {len(sel)} Kurs(e) gespeichert in config.json")
    context.close()
    browser.close()


def download_course_sorted(page, course: dict, fach: dict, cfg: dict):
    """Lädt einen Kurs direkt sortiert (sorter-Modus) herunter."""
    import iliascore.organize as org

    target_root = Path(os.path.expanduser(cfg["download_dir"]))
    sorter = org.Sorter(fach, target_root)
    sorter.cdir.mkdir(parents=True, exist_ok=True)
    cleanup_part_files(sorter.cdir)
    print(f"\n=== Fach: {course['name']} ===")
    download_item_recursive(
        page, course["url"], sorter.cdir, visited=set(), depth=0,
        sorter=sorter, folder_context="",
    )

    # Opportunistischer Abgabe-Scan während des regulären Syncs:
    # Da Playwright bereits auf ILIAS angemeldet und auf der Kursseite ist, erfassen wir die Abgabeeinheiten
    # und Fristen direkt mit – ohne zusätzlichen Browserstart oder Login!
    try:
        from iliascore import ilias_abgabe
        if "ilias" in str(course.get("url", "")).lower():
            info = ilias_abgabe.inspect_course_abgaben(
                page,
                course_ref_id=int(fach["id"]),
                target_group_id_or_name=fach.get("gruppe_id") or fach.get("tutorat"),
            )
            ilias_abgabe.save_cached_abgabe_info(info)
            einheiten_txt = f"{len(info.assignments)} Einheit(en)" if info.assignments else "keine Einheiten"
            print(f"[i] Abgabe-Cache für {course['name']} im Hintergrund aktualisiert ({einheiten_txt}).")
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


def _host_von_fach(fach: dict) -> str:
    """Host eines Faches – kommt jetzt aus dem Quellen-Plugin."""
    return quellen.host_von(fach)


def _quellen_label(quelle: str) -> str:
    try:
        return quellen.plugin(quelle).QUELLE["label"]
    except Exception:  # noqa: BLE001
        return quelle


def _host_erreichbar(host: str, port: int = 443, timeout: float = 5.0) -> bool:
    """Kurzer TCP-Check, bevor der teure Playwright-Start probiert wird –
    spart Zeit/Akku bei fehlendem Internet (z.B. Aufwachen ohne WLAN)."""
    try:
        with socket.create_connection((host, port), timeout=timeout):
            return True
    except OSError:
        return False


def cmd_sync(pw, all_courses: bool, faechtner: bool = False, fach_id: int | None = None,
             auto_login: bool = False, no_browser_fallback: bool = False) -> int:
    cfg = load_config()
    gescheitert = False

    if faechtner:
        faecher = cfg.get("fach", [])
        if not faecher:
            print("[!] Keine Fächer konfiguriert (run.py fach add --id ... --name ...).")
            return
        if fach_id is not None:
            faecher = [f for f in faecher if int(f.get("id", 0)) == int(fach_id)]
            if not faecher:
                ids = ", ".join(str(f.get("id")) for f in cfg.get("fach", []))
                print(f"[fehler] Kein Fach mit ID {fach_id} gefunden. Konfiguriert: {ids}")
                return 1

        print(f"[i] {len(faecher)} Fach/Fächer werden heruntergeladen nach: {cfg['download_dir']}")

        # Quellenweise gruppieren – jede Quelle baut ihre Sitzung einmal auf und
        # meldet selbst, ob etwas schiefging. Reihenfolge = Registry-Reihenfolge.
        nach_quelle: dict[str, list[dict]] = {}
        for fach in faecher:
            nach_quelle.setdefault(fach.get("quelle") or "ilias", []).append(fach)
        for quelle in sorted(nach_quelle):
            if quelle in quellen.plugins():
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
            try:
                host = quellen.host_von(quelle_faecher[0])
            except Exception:  # noqa: BLE001
                host = ""
            if host and not _host_erreichbar(host):
                label = _quellen_label(quelle)
                print(f"[fehler] {label} nicht erreichbar ({host}) – "
                      f"{len(quelle_faecher)} Fach/Fächer übersprungen.")
                gescheitert = True
                continue
            opts = {
                # Zugangsdaten nur, wenn für DIESE Quelle hinterlegt; sonst
                # läuft sie mit ihrer vorhandenen Sitzung bzw. anonym. Jede
                # Quelle bekommt ihr eigenes Passwort – nicht das der Nachbarn.
                "creds": get_stdin_credentials(quelle) if auto_login else ("", ""),
                "pw": None,
                # Jede Datei, die eine Quelle in einen Fachordner legt, wird hier
                # in den Besitzstand geschrieben – sonst wüsste das Manifest
                # nichts von Nextcloud/Daphne/Website und deren Dateien blieben
                # beim Entfernen des Faches liegen.
                "on_file": lambda name, status, pfad: versions.registriere_bestand(Path(pfad)),
                "no_browser": no_browser_fallback,
            }
            if not quellen.sync_quelle(quelle_faecher, cfg, opts):
                gescheitert = True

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
            return cmd_sync(pw_inner, all_courses, faechtner, fach_id, auto_login, no_browser_fallback)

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
        except Exception as e:
            print(f"[fehler] Kurs {c.get('name')}: {e}")
    context.close()
    browser.close()
    # Hash-Cache von verwaisten Zielpfaden befreien (gelöschte Kurse/Dateien).
    _ = versions.aufraeumen()
    print("\nFertig.")


def cmd_kurse(pw, auto_login=False, no_browser_fallback=False) -> int:
    """Holt die Kursliste von der Website und speichert sie in config.json.

    Rückgabe 0 = Kursliste aktualisiert, 1 = nicht möglich (kein Login).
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
    cfg = cfgmod.load_config()
    cfgmod.save_kurse(cfg, kurse)
    print(f"[ok] {len(kurse)} Kurse gespeichert in config.json (Offline-Snapshot).")
    for c in kurse:
        print(f"  - {c['name']}  [{c['id']}]")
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


def cmd_fach(args):
    """Fächer verwalten (neues Schema v2 in iliascore.config)."""
    import iliascore.config as cfgmod
    import iliascore.organize as org

    cfg = cfgmod.load_config()

    if args.fach_cmd == "add":
        felder = _felder_aus_args(args)

        if not args.name:
            print("[!] Bitte --name angeben.")
            return

        quelle = args.quelle
        if args.ohne_erkennung:
            quelle = None

        # --link: Quelle aus dem Link ableiten, wenn nicht explizit genannt.
        # Eine explizit genannte Quelle muss den Link aber akzeptieren –
        # sonst speichert man z. B. einen Nextcloud-Link als "Website".
        if args.link:
            erkannt = quellen.erkenn_quelle(args.link)
            if quelle is None or args.quelle == "auto":
                if erkannt is None:
                    print("[!] Dieser Link wird von keiner Quelle unterstützt. "
                          "Bekannte Quellen: "
                          + ", ".join(m.QUELLE["label"] for m in quellen.plugins().values()))
                    return
                quelle = erkannt.QUELLE["quelle"]
            elif erkannt is not None and erkannt.QUELLE["quelle"] != quelle:
                print(f"[!] Der Link gehört zu {erkannt.QUELLE['label']}, "
                      f"nicht zu {_quellen_label(quelle)}.")
                return
        elif quelle is None:
            # Kein Link: dann braucht die Quelle eine Kurs-ID (--id oder --kurs).
            quelle = "ilias"
        elif not args.id and args.kurs is None:
            print(f"[!] {_quellen_label(quelle)} braucht einen Link (--link) "
                  "oder eine Kurs-ID (--id/--kurs).")
            return

        try:
            mod = quellen.plugin(quelle)
        except KeyError as e:
            print(f"[fehler] {e}")
            return

        # Kurse-ID aus --kurs (Name oder ID) auflösen, wenn die Quelle eine
        # Kursliste hat; sonst die numerische ID direkt übernehmen.
        fach_id = args.id
        if args.kurs is not None:
            fach_id = _loese_kurs_id(mod, args.kurs)
            if fach_id is None:
                return
        elif fach_id is None and args.link:
            fach_id = cfgmod.link_id(args.link, name=args.name)

        if fach_id is None:
            print("[!] Für diese Quelle wird eine Kurs-ID benötigt (--id oder --kurs).")
            return

        fach, created = cfgmod.add_fach(
            cfg, fach_id, args.name, quelle=quelle,
            link=args.link, felder=felder)
        cfgmod.save_config(cfg)
        verb = "hinzugefügt" if created else "aktualisiert"
        print(f"[ok] Fach {verb}: {fach['name']}  [{fach['id']}] ({mod.QUELLE['label']})")
        if fach.get("link"):
            print(f"     Link: {fach['link']}")
        print("     Regeln:", cfgmod.regeln_text(fach))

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
            return
        f = cfgmod.remove_fach(cfg, fach_id=args.id, name=args.name)
        if f is None:
            print("[!] Fach nicht gefunden.")
            return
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
            return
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
            return
        eigene, ok = _parse_eigene_json(getattr(args, "eigene_json", None))
        if not ok:
            return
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
            return
        days = {d: getattr(args, d) for d in cfgmod.WOCHENTAGE}
        cfgmod.set_plan(cfg, f, days)
        cfgmod.save_config(cfg)
        print(f"[ok] Plan für '{f['name']}':")
        print("     ", cfgmod.plan_text(f) or "kein Plan")

    elif args.fach_cmd == "set-extraktion":
        f = _find_fach_arg(cfgmod, cfg, args)
        if f is None:
            return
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
            return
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
                return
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
                return

        pfad = cfgmod.set_pfad(cfg, f, args.pfad)
        cfgmod.save_config(cfg)
        if pfad:
            print(f"[ok] Zielordner für '{f['name']}': {pfad}")
        else:
            print(f"[ok] Zielordner für '{f['name']}' zurückgesetzt (Standard: downloads/<Fachname>).")

    elif args.fach_cmd == "umbenennen":
        _umbenenne_fach(cfgmod, cfg, args)

    elif args.fach_cmd == "set-vorlage":
        f = _find_fach_arg(cfgmod, cfg, args)
        if f is None:
            return
        cfgmod.set_vorlage(cfg, f)
        cfgmod.save_config(cfg)
        print(f"[ok] Vorlage gespeichert (aus '{f['name']}'):")
        print("     ", cfgmod.vorlage_text(cfg))

    elif args.fach_cmd == "vorlage-anwenden":
        f = _find_fach_arg(cfgmod, cfg, args)
        if f is None:
            return
        v = cfgmod.vorlage_anwenden(cfg, f)
        cfgmod.save_config(cfg)
        if v is None:
            print("[!] Keine Vorlage gespeichert (run.py fach set-vorlage --id <id>).")
            return
        print(f"[ok] Vorlage auf '{f['name']}' angewendet:")
        print(f"       Plan: {cfgmod.plan_text(f)}")
        print(f"       {cfgmod.regeln_text(f)}")
        print(f"       Abgabe-Stichworte: {cfgmod.extraktion_text(f)}")

    elif args.fach_cmd == "set-all":
        # Ein kombinierter Schreibvorgang (Regeln + Extraktion + Plan) statt drei
        # getrennten Python-Prozessen – die Fachansicht ruft genau diesen auf.
        f = _find_fach_arg(cfgmod, cfg, args)
        if f is None:
            return
        eigene, ok = _parse_eigene_json(getattr(args, "eigene_json", None))
        if not ok:
            return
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
        return
    neuer_name = (args.neuer_name or "").strip()
    if not neuer_name:
        print("[!] Der neue Name darf nicht leer sein.")
        return
    alter_name = f.get("name", "")

    # Ungültige Ordnernamen (Schrägstriche) würden einen neuen Ordner an
    # unerwarteter Stelle anlegen - sanitize() macht daraus "_", wie beim Sync.
    from iliascore import organize as org
    from iliascore.organize import sanitize
    if sanitize(neuer_name) != neuer_name:
        print(f"[!] Unzulässige Zeichen im Namen - StudySync würde daraus "
              f"„{sanitize(neuer_name)}“ machen. Bitte z. B. statt „/“ einen "
              f"Strich verwenden.")
        return

    if neuer_name == alter_name:
        print(f"[ok] '{alter_name}' ist bereits so benannt.")
        return

    # Nur mitnehmen, was wirklich im Standardordner lag. Ein selbst gewählter
    # Zielordner (fach['pfad']) gehört dem Nutzer und bleibt, wo er ist.
    ordner_verschoben = None
    mitgezogen = 0
    links_umgehaengt = 0
    if not f.get("pfad"):
        ziel_root = Path(os.path.expanduser(cfg.get("download_dir", str(HERE / "downloads"))))
        alt_dir = ziel_root / sanitize(alter_name)
        neu_dir = ziel_root / neuer_name
        if alt_dir.is_dir() and alt_dir != neu_dir:
            if neu_dir.exists():
                print(f"[!] Der Ordner „{neu_dir.name}“ existiert schon - "
                      f"der alte Ordner „{alt_dir.name}“ bleibt deshalb, wo er "
                      f"ist, und wird nicht verschoben.")
            else:
                try:
                    alt_dir.rename(neu_dir)
                    ordner_verschoben = (alt_dir.name, neu_dir.name)
                except OSError as e:
                    print(f"[!] Ordner konnte nicht verschoben werden ({e}) - "
                          f"der Name wird geändert, der Ordner bleibt unter "
                          f"„{alt_dir.name}“.")
                else:
                    # Beides Erst-Nach-dem-Rename: der Ordner ist jetzt am neuen
                    # Ort, aber zwei Dinge zeigen noch auf den alten.
                    #
                    # Der Übersichtsordner der Altklausuren besteht aus
                    # Symlinks mit absolutem Ziel – die wären jetzt tote Links.
                    links_umgehaengt = org.haenge_symlinks_um(neu_dir, alt_dir)
                    # Der Besitzstand hängt an absoluten Pfaden. Ohne dieses
                    # Umschreiben fielen die Dateien am neuen Ort auf Nutzerdatei
                    # zurück: kein Ersetzen mehr, und beim Entfernen des Faches
                    # blieben sie als „nicht zuordenbar" stehen, statt mit wegzu-
                    # gehen. `fach pfad` macht es seit dem Manifest genauso.
                    mitgezogen = versions.besitz_verschieben(alt_dir, neu_dir)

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
        if args.dry_run:
            print(json.dumps(_drop_ziel(fach, cfg, src), ensure_ascii=False))
            return
        ziel = "folie" if args.ziel == "folien" else args.ziel
        vorg = _drop_ziel(fach, cfg, src, ziel=ziel)
        dst = Path(vorg["pfad"])
        if dst.exists():
            if dst.stat().st_size == src.stat().st_size:
                # Ziel ist identisch – nur das Duplikat entfernen, nichts benennen.
                org.move_file(src, dst)
                try:
                    rel = dst.relative_to(target_root).as_posix()
                except ValueError:
                    rel = str(dst)
                print("[ok] Ziel existierte bereits mit gleichem Inhalt (Duplikat aufgeräumt): {} -> {}".format(src.name, rel))
                print("ERGEBNIS=duplikat")
                return
            dst = _freier_pfad(dst)
            umbenannt = True
        else:
            umbenannt = False
        status = org.move_file(src, dst)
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
        for src, dst in plan:
            status = org.move_file(src, dst)
            if status == "ok":
                # Die Datei lag vorher lose im Fachordner und kam vom Sync –
                # jetzt gehört sie zum Sorter-Ordner und wird als StudySync-
                # Eigentum festgehalten (sonst bliebe sie beim Entfernen des
                # Faches als vermeintliche Nutzerdatei liegen).
                versions.registriere_bestand(dst)
                print(f"  [ok] {src.name} -> {dst.relative_to(cdir).as_posix()}")
                moved_total += 1
            elif status == "skip":
                print(f"  [überspringen] bereits vorhanden: {dst.name}")
            else:
                print(f"  [fehler] {src.name}")
            # `move_file` hat die Quelle in jedem dieser Fälle weggeräumt
            # (verschoben oder als Duplikat gelöscht). Ohne das bliebe ihr
            # Eintrag als Waise stehen und der Cache wüchse über die Jahre:
            # `aufraeumen` räumt ihn zwar beim nächsten Sync ab, aber bis
            # dahin behauptet der Besitzstand, StudySync hätte dort etwas
            # geschrieben, was es nicht (mehr) gibt.
            versions.holen().loesche(versions.hash_schluessel(src))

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
        creds = get_stdin_credentials("daphne")
        user, passwort = creds
        if not user or not passwort:
            user = input("Uni-Account (Benutzername): ").strip()
            passwort = getpass.getpass("Passwort: ").strip()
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

        # Dozent auflösen
        lecturer_id = None
        lecturer_name = ""
        if args.prof:
            lecturers = fachschaft_db.get_lecturers()
            prof_arg = str(args.prof).strip()
            if prof_arg.isdigit():
                lecturer_id = int(prof_arg)
                found_l = next((l for l in lecturers if l["id"] == lecturer_id), None)
                lecturer_name = found_l["name"] if found_l else f"Dozent_{lecturer_id}"
            else:
                match_l = fachschaft_db.match_lecturer(prof_arg, lecturers)
                if match_l:
                    lecturer_id = match_l["id"]
                    lecturer_name = match_l["name"]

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

        if mit_cache:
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


def cmd_abgabe(args):
    """ILIAS Übungsblatt-Abgabe (Upload, Listen, Trockenlauf & Deep-Links)."""
    from iliascore import ilias_abgabe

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

    sp_abg = sub.add_parser("abgabe", help="Übungsblatt-Abgabe auf ILIAS (Listen, Upload, Trockenlauf)")
    abgsub = sp_abg.add_subparsers(dest="abgabe_cmd", required=True)
    p_abg_list = abgsub.add_parser("list", help="Abgaben und Gruppen eines Kurses auflisten")
    p_abg_list.add_argument("--course", "-c", required=True, help="Kurs-ID (z. B. 4165011)")
    p_abg_list.add_argument("--group", "-g", help="Optionale Tutoratsgruppen-ID oder Name")
    p_abg_list.add_argument("--refresh", action="store_true", help="Cache ignorieren und frisch von ILIAS laden")
    p_abg_list.add_argument("--max-age", type=float, default=None, help="Maximales Cache-Alter in Sekunden (z. B. 43200)")
    p_abg_list.add_argument("--auto-login", action="store_true", help="Auto-Login via stdin")
    p_abg_list.add_argument("--no-browser", action="store_true", help="Kein sichtbares Fenster")
    p_abg_list.add_argument("--json", action="store_true", help="JSON-Ausgabe")

    p_abg_up = abgsub.add_parser("upload", help="Übungsblatt-PDF auf ILIAS hochladen oder Trockenlauf ausführen")
    p_abg_up.add_argument("--course", "-c", required=True, help="Kurs-ID (z. B. 4165011)")
    p_abg_up.add_argument("--week", "-w", required=True, help="Wochen-/Blattnummer (z. B. 4 oder 'Blatt 4')")
    p_abg_up.add_argument("--file", "-f", required=True, help="Pfad zur Abgabe-PDF")
    p_abg_up.add_argument("--group", "-g", help="Optionale Tutoratsgruppen-ID oder Name")
    p_abg_up.add_argument("--dry-run", action="store_true", help="Trockenlauf: Navigation & Formular testen ohne echten Upload")
    p_abg_up.add_argument("--auto-login", action="store_true", help="Auto-Login via stdin")
    p_abg_up.add_argument("--no-browser", action="store_true", help="Kein sichtbares Fenster")
    p_abg_up.add_argument("--json", action="store_true", help="JSON-Ausgabe")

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
    fsub.add_parser("list", help="Fächer anzeigen")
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
    sp_auto = sub.add_parser("autosync", help="Automatischer Sync verwalten (LaunchAgent)")
    asub = sp_auto.add_subparsers(dest="autosync_cmd", required=True)
    asub.add_parser("run", help="Einmal fällige Fächer prüfen und unmittelbar synct (Tests)")
    asub.add_parser("install", help="LaunchAgent einrichten (prüft jede Minute)")
    asub.add_parser("uninstall", help="LaunchAgent entfernen")
    args = ap.parse_args()

    if args.cmd == "quellen":
        sys.exit(cmd_quellen(args))
        return

    if args.cmd == "fach":
        cmd_fach(args)
        return

    if args.cmd == "daphne":
        cmd_daphne(args)
        return

    if args.cmd == "altklausuren":
        cmd_altklausuren(args)
        return

    if args.cmd == "abgabe":
        cmd_abgabe(args)
        return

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
        sys.exit(cmd_sync(None, args.all, args.faechtner, args.fach_id, args.auto_login, args.no_browser))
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
    main()
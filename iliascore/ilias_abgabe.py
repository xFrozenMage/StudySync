"""ILIAS Übungsblatt-Abgabe (Upload & Deep-Link Assistent).

Ermöglicht das automatische Auffinden von Tutoratsgruppen (auch in Akkordeons /
Klappmenüs), das Auslesen von Abgabefristen und Übungseinheiten (ilObjExerciseGUI)
sowie den 1-Klick-Upload mit Quittungs-Screenshot und Trockenlauf (Dry-Run).
"""
from __future__ import annotations

import json
import html.parser
import os
import re
import time
from dataclasses import asdict, dataclass, field
from pathlib import Path
from typing import Any, Callable

from . import hostlimiter
from .abgabe import AbgabeFehler as BasisAbgabeFehler

BASE_URL = "https://ilias.uni-freiburg.de"


def _goto(page, url: str, timeout: int) -> None:
    """Navigation mit zentralem Host-Abstand.

    Der Abgabe-Scan läuft im selben Browser wie der Datei-Sync. Vorher gingen
    seine `page.goto`-Aufrufe (Kurs, Tutoratsgruppe, Übungsobjekt, ggf.
    Unterordner) ohne jede Pause raus – zusätzlich zu den ohnehin gedrosselten
    Ordneraufrufen. Hier zählt jeder Seitenaufruf als Anfrage an ILIAS.
    """
    hostlimiter.wartez(url or BASE_URL)
    page.goto(url, wait_until="domcontentloaded", timeout=timeout)


def _klicke_nach_warten(element) -> None:
    """Klick, der eine Navigation auslöst – erst nach dem Host-Abstand.

    Der Tab-Wechsel („Übungseinheiten“) ist ein eigener Seitenaufruf, taucht
    aber nicht als `page.goto` im Code auf. Ohne diese Stelle würde direkt
    nach dem Laden der Unterseite geklickt, also im Takt des Servers statt
    im Takt der Drosselung.
    """
    hostlimiter.wartez(BASE_URL)
    element.click()


class AbgabeFehler(BasisAbgabeFehler):
    """Basis-Fehlerklasse für ILIAS-Abgaben.

    Erbt bewusst von ``abgabe.AbgabeFehler``: run.py fängt die plattform-
    neutrale Basisklasse, und nur so greifen vorhandene ``except``-Klappen
    auch für ILIAS-spezifische Fehler (Bug 60).
    """


class AbgabeGeschlossenFehler(AbgabeFehler):
    """Signalisiert, dass die Abgabefrist für die gewählte Übung abgelaufen ist."""


class GruppeNichtGefundenFehler(AbgabeFehler):
    """Signalisiert, dass die gesuchte Tutoratsgruppe nicht im Kurs gefunden wurde."""


class UebungNichtGefundenFehler(AbgabeFehler):
    """Signalisiert, dass kein passendes Übungsobjekt für die Woche gefunden wurde."""


@dataclass
class IliasGroup:
    ref_id: int
    title: str
    url: str
    is_member: bool = False

    def to_dict(self) -> dict[str, Any]:
        return asdict(self)


@dataclass
class IliasAssignment:
    ass_id: int | None
    title: str
    week: int | None
    deadline_str: str = ""
    status_str: str = "Unbekannt"
    is_open: bool = False
    submitted_files: list[str] = field(default_factory=list)
    submission_url: str = ""

    def to_dict(self) -> dict[str, Any]:
        return asdict(self)


@dataclass
class IliasCourseAbgabeInfo:
    course_id: int
    course_name: str
    groups: list[IliasGroup] = field(default_factory=list)
    selected_group: IliasGroup | None = None
    exercise_ref_id: int | None = None
    exercise_title: str = ""
    assignments: list[IliasAssignment] = field(default_factory=list)
    cached_at: float = field(default_factory=time.time)

    def to_dict(self) -> dict[str, Any]:
        d = asdict(self)
        d["groups"] = [g.to_dict() for g in self.groups]
        d["selected_group"] = self.selected_group.to_dict() if self.selected_group else None
        d["assignments"] = [a.to_dict() for a in self.assignments]
        d["cached_at"] = self.cached_at
        d["age_seconds"] = max(0.0, time.time() - self.cached_at)
        return d


HERE = Path(__file__).resolve().parent.parent
ABGABE_CACHE_FILE = HERE / "ilias_abgaben_cache.json"


#: Wie lange eine Abgabe-Liste als aktuell gilt, bevor sie neu vom Server
#: geholt wird. Gilt sowohl für den Opportunitäts-Scan beim Sync (läuft nur,
#: wenn der Cache abgelaufen ist) als auch für die Oberfläche, die ohnehin
#: nur noch liest. Ein Kurs ohne Übungseinheiten streckt die Laufzeit über
#: die adaptive TTL in :func:`load_cached_abgabe_info` auf bis zu 7 Tage.
ABGABE_SCAN_TTL_S: float = 12 * 3600.0


def load_cached_abgabe_info(course_id: int, group_id: int | str | None = None, max_age_seconds: float | None = None) -> IliasCourseAbgabeInfo | None:
    """Lädt zwischengespeicherte Abgabe-Informationen (Gruppen & Einheiten) aus ilias_abgaben_cache.json."""
    if not ABGABE_CACHE_FILE.exists():
        return None
    try:
        data = json.loads(ABGABE_CACHE_FILE.read_text(encoding="utf-8"))
        basis_key = str(course_id)
        # Bei Gruppenangabe zuerst den gruppen-spezifischen Eintrag lesen
        # (Bug 54), sonst den Kurs-Eintrag des letzten Scans (auch für
        # Altbestände aus der Zeit, bevor die Gruppen im Schlüssel standen).
        schluessel = basis_key
        if group_id:
            gruppen_key = f"{basis_key}_{str(group_id).strip().lower()}"
            if gruppen_key in data:
                schluessel = gruppen_key
        if schluessel not in data:
            return None
        cdata = data[schluessel]
        cached_at = float(cdata.get("cached_at", 0.0))
        assignments_raw = cdata.get("assignments", [])

        # Adaptive TTL: Hat der Kurs aktuell 0 Übungseinheiten (z. B. Semesterpause oder
        # reine Vorlesung ohne Übungsblatt-Upload), wird der Server nicht alle 12h
        # unnötig belastet, sondern die Gültigkeit auf bis zu 7 Tage gestreckt.
        # Das gilt auch dann, wenn ausdrücklich "bei jedem Sync" gewünscht ist
        # (max_age_seconds == 0) – ein leerer Kurs bleibt ein leerer Kurs.
        effective_max_age = max_age_seconds
        if not assignments_raw and max_age_seconds is not None:
            effective_max_age = max(max_age_seconds, 7 * 86400.0)

        # 0 heißt "sofort veraltet" und wird hier bewusst NICHT als "nie
        # veraltet" gelesen (das ist None); nur so kann der Sync-Scan eine
        # bewusst gewählte Erneuerung je Lauf durchsetzen.
        if effective_max_age is not None:
            if effective_max_age <= 0 or time.time() - cached_at > effective_max_age:
                return None
        groups = [IliasGroup(**g) for g in cdata.get("groups", [])]
        sel_g = IliasGroup(**cdata["selected_group"]) if cdata.get("selected_group") else None
        if group_id and groups:
            gid_str = str(group_id).strip().lower()
            for g in groups:
                if (gid_str.isdigit() and g.ref_id == int(gid_str)) or gid_str in g.title.lower():
                    sel_g = g
                    break
        assignments = [IliasAssignment(**a) for a in cdata.get("assignments", [])]
        return IliasCourseAbgabeInfo(
            course_id=cdata.get("course_id", course_id),
            course_name=cdata.get("course_name", ""),
            groups=groups,
            selected_group=sel_g,
            exercise_ref_id=cdata.get("exercise_ref_id"),
            exercise_title=cdata.get("exercise_title", ""),
            assignments=assignments,
            cached_at=cdata.get("cached_at", 0.0),
        )
    except Exception:
        return None


def save_cached_abgabe_info(info: IliasCourseAbgabeInfo) -> None:
    """Speichert die Abgabe-Informationen eines Kurses atomar in ilias_abgaben_cache.json."""
    try:
        from .config import atomic_write_text
        all_data: dict[str, Any] = {}
        if ABGABE_CACHE_FILE.exists():
            try:
                all_data = json.loads(ABGABE_CACHE_FILE.read_text(encoding="utf-8"))
            except Exception:
                all_data = {}
        # Bug 54: Der Scan der Gruppe B überschrieb früher den Eintrag der
        # Gruppe A, weil der Cache nur nach Kurs-ID indiziert war. Der Schlüssel
        # besteht deshalb aus Kurs- UND Gruppen-ID. Zusätzlich bleibt der
        # Kurs-Schlüssel (Stand des letzten Scans) erhalten, damit Aufrufe
        # ohne Gruppenangabe weiterhin einen Treffer bekommen.
        kurs_schluessel = str(info.course_id)
        gruppen_ref = info.selected_group.ref_id if info.selected_group else 0
        all_data[kurs_schluessel] = info.to_dict()
        all_data[f"{kurs_schluessel}_{gruppen_ref}"] = info.to_dict()
        atomic_write_text(ABGABE_CACHE_FILE, json.dumps(all_data, indent=2, ensure_ascii=False))
    except Exception:
        pass


def extract_week_number(text: str) -> int | None:
    """Extrahiert die Wochen- oder Blattnummer aus einem String wie 'Übungsblatt 04', 'Blatt 4', 'Woche 4'."""
    m = re.search(r"(?:blatt|woche|übung|uebung|sheet|exercise|serie|zettel|aufgabe|abgabe)\s*0*(\d{1,2})\b", text, re.IGNORECASE)
    if m:
        return int(m.group(1))
    m2 = re.search(r"\b(?:nr\.?|no\.?)\s*0*(\d{1,2})\b", text, re.IGNORECASE)
    if m2:
        return int(m2.group(1))
    return None


def expand_all_collapsibles(page, timeout_ms: int = 1500) -> None:
    """Entfaltet alle geschlossenen Akkordeons, Klapp-Container und Bootstrap-Collapse-Elemente auf der Seite.

    Sorgt dafür, dass in Klapp-Menüs versteckte Tutoratsgruppen und Unterordner
    für den Crawler und DOM-Selector sichtbar werden.
    """
    try:
        # 1. ILIAS native Akkordeon-Header (.il_VAccordionHead)
        accordion_heads = page.query_selector_all(".il_VAccordionHead:not(.active), .il_VAccordionHead[aria-expanded='false']")
        for h in accordion_heads:
            try:
                h.click()
            except Exception:
                pass

        # 2. Bootstrap Collapse Toggles ([data-toggle='collapse'], [data-bs-toggle='collapse'])
        toggles = page.query_selector_all(
            "[data-toggle='collapse'][aria-expanded='false'], "
            "[data-bs-toggle='collapse'][aria-expanded='false'], "
            "button.collapsed, a.collapsed, "
            ".panel-heading button[aria-expanded='false'], "
            ".il-item-group-head.collapsed"
        )
        for t in toggles:
            try:
                t.click()
            except Exception:
                pass

        # 3. CSS/JavaScript-Transition kurz abwarten
        if accordion_heads or toggles:
            page.wait_for_timeout(min(timeout_ms, 800))
    except Exception:
        pass


def find_groups_in_page(page) -> list[IliasGroup]:
    """Findet alle Übungs- und Tutoratsgruppen (ilObjGroupGUI) auf der aktuellen Seite."""
    expand_all_collapsibles(page)

    groups: list[IliasGroup] = []
    seen_ids: set[int] = set()

    # Nach Gruppen-Links suchen: cmdClass=ilobjgroupgui oder goto.php/grp/
    links = page.query_selector_all("a[href*='ilobjgroupgui'], a[href*='_grp_'], a[href*='goto.php/grp/']")
    for l in links:
        href = l.get_attribute("href") or ""
        ref_m = re.search(r"ref_id=(\d+)", href) or re.search(r"/grp/(\d+)", href)
        if not ref_m:
            continue
        ref_id = int(ref_m.group(1))
        if ref_id in seen_ids:
            continue
        seen_ids.add(ref_id)

        title = (l.inner_text() or "").strip()
        # Falls leer, Elternelement nach Titel durchsuchen
        if not title:
            parent = l.evaluate_handle("el => el.closest('.il_ContainerItemTitle, .il-item-title, h4')")
            if parent:
                title = (parent.as_element().inner_text() or "").strip() if parent.as_element() else ""

        full_url = href if href.startswith("http") else f"{BASE_URL}/{href.lstrip('/')}"
        groups.append(IliasGroup(
            ref_id=ref_id,
            title=title or f"Gruppe {ref_id}",
            url=full_url,
        ))

    return groups


def find_exercises_in_page(page) -> list[dict[str, Any]]:
    """Findet alle Übungsobjekte (ilObjExerciseGUI) auf der aktuellen Seite."""
    expand_all_collapsibles(page)

    exercises = []
    seen_ids = set()

    links = page.query_selector_all("a[href*='ilobjexercisegui'], a[href*='_exc_'], a[href*='goto.php/exc/']")
    for l in links:
        href = l.get_attribute("href") or ""
        ref_m = re.search(r"ref_id=(\d+)", href) or re.search(r"/exc/(\d+)", href)
        if not ref_m:
            continue
        ref_id = int(ref_m.group(1))
        if ref_id in seen_ids:
            continue
        seen_ids.add(ref_id)

        title = (l.inner_text() or "").strip()
        if not title:
            parent = l.evaluate_handle("el => el.closest('.il_ContainerItemTitle, .il-item-title, h4')")
            if parent:
                title = (parent.as_element().inner_text() or "").strip() if parent.as_element() else ""

        full_url = href if href.startswith("http") else f"{BASE_URL}/{href.lstrip('/')}"
        exercises.append({
            "ref_id": ref_id,
            "title": title or f"Übung {ref_id}",
            "url": full_url,
        })

    return exercises


class _TabellenzeilenParser(html.parser.HTMLParser):
    """Sammelt die Tabellenzeilen, ohne innere Tabellen abzuschneiden.

    Die Regex-Lösung endete am ersten schließenden ``</tr>`` – steckte in
    einer Zelle selbst eine Tabelle (ILIAS verschachtelt z. B. Action-Buttons),
    wurde die äußere Zeile mitten im HTML abgeschnitten und der Rest
    (Status, Aktionen) ging verloren (Bug 62). Ein echter HTML-Parser sieht
    die Verschachtelung dagegen korrekt: Zeilen liefern den Inhalt zwischen
    dem äußeren ``<tr>``/``</tr>`` – genau wie früher die Regex-Gruppe.
    """

    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.zeilen: list[str] = []
        self._aktiv = False   # gerade innerhalb einer äußeren Zeile
        self._tiefe = 0       # verschachtelte <tr> innerhalb der äußeren Zeile
        self._teile: list[str] = []

    def handle_starttag(self, tag, attrs):
        t = tag.lower()
        attrs_s = "".join(f' {k}="{v}"' for k, v in attrs)
        if t == "tr":
            if not self._aktiv:
                self._aktiv = True
                self._tiefe = 0
                self._teile = []
                return  # das äußere <tr> selbst kommt nicht in die Zeile
            self._tiefe += 1
        if self._aktiv:
            self._teile.append(f"<{t}{attrs_s}>")

    def handle_startendtag(self, tag, attrs):
        if self._aktiv:
            attrs_s = "".join(f' {k}="{v}"' for k, v in attrs)
            self._teile.append(f"<{tag.lower()}{attrs_s}/>")

    def handle_endtag(self, tag):
        t = tag.lower()
        if t == "tr" and self._aktiv and self._tiefe == 0:
            # äußeres </tr> – Zeile abschließen (ohne den Wrapper)
            self.zeilen.append("".join(self._teile))
            self._aktiv = False
            return
        if self._aktiv:
            if t == "tr":
                self._tiefe -= 1
            self._teile.append(f"</{t}>")

    def handle_data(self, data):
        if self._aktiv:
            self._teile.append(data)


def parse_exercise_assignments_page(html_or_page) -> list[IliasAssignment]:
    """Parst die Einheiten-Tabelle eines ILIAS-Übungsobjekts (ilObjExerciseGUI).

    Unterstützt sowohl ein Playwright Page-Objekt als auch rohen HTML-String für Unit-Tests.
    """
    assignments: list[IliasAssignment] = []

    # Prüfen, ob ein Playwright Page-Objekt übergeben wurde
    is_page = hasattr(html_or_page, "content")
    html = html_or_page.content() if is_page else str(html_or_page)

    # Zeilen der Übungstabelle parsen (Standard ILIAS Table-Rows).
    # Kein Regex über das ganze HTML: bei verschachtelten Tabellen würde der
    # erste schließende </tr> die Zeile abschneiden (Bug 62).
    parser = _TabellenzeilenParser()
    parser.feed(html)
    rows = parser.zeilen

    for row in rows:
        # Header überspringen
        if "<th" in row and "<td" not in row:
            continue

        clean_row = re.sub(r"<[^>]+>", " ", row)
        clean_row = re.sub(r"\s+", " ", clean_row).strip()
        if not clean_row:
            continue

        # ass_id ermitteln
        ass_id = None
        ass_m = re.search(r"ass_id=(\d+)", row)
        if ass_m:
            ass_id = int(ass_m.group(1))

        # Titel aus Link oder erstem Tabellenfeld
        title_m = re.search(r'<a[^>]+href=["\']([^"\']*cmdClass=ilExAssignmentGUI[^"\']*|[^"\']*cmd=showOverview[^"\']*|[^"\']*ass_id=\d+[^"\']*)["\'][^>]*>(.*?)</a>', row, re.IGNORECASE | re.DOTALL)
        if title_m:
            title = re.sub(r"<[^>]+>", "", title_m.group(2)).strip()
            sub_link = title_m.group(1)
        else:
            cells = re.findall(r"<td[^>]*>(.*?)</td>", row, re.IGNORECASE | re.DOTALL)
            title = re.sub(r"<[^>]+>", "", cells[0]).strip() if cells else f"Einheit {ass_id or '?'}"
            sub_link = ""

        if not title or title.lower() in ("aktionen", "actions", "status", "titel", "title", "bearbeiten", "auswählen"):
            continue

        # Wochen- / Blattmuster NUR im Titel suchen. Die ganze Zeile enthielt
        # Datumsangaben wie „Abgabe 15.05.“ – das lieferte fälschlich Woche 15,
        # weil der Titel nicht von der übrigen Zeile getrennt war (Bug 61).
        week = extract_week_number(title)
        if week is None:
            w_fallback = re.search(r"\b(\d{1,2})\b", title)
            if w_fallback:
                week = int(w_fallback.group(1))

        # Zeile nur überspringen, wenn weder ass_id noch week noch relevante Schlüsselwörter vorhanden sind
        if week is None and ass_id is None and not any(k in clean_row.lower() for k in ("blatt", "woche", "übung", "uebung", "aufgabe", "assignment", "serie", "zettel", "abgabe")):
            continue

        # Frist / Datum ermitteln (z. B. "15. Mai 2026, 14:00" oder "15.05.2026 14:00")
        deadline_str = ""
        dl_m = re.search(r"(\d{1,2}\.\s*(?:Jan|Feb|Mär|Apr|Mai|Jun|Jul|Aug|Sep|Okt|Nov|Dez|[a-zA-ZäöüÄÖÜ]+|\d{1,2}\.)\s*\d{4}(?:,\s*\d{1,2}:\d{2}(?:\s*Uhr)?)?)", clean_row, re.IGNORECASE)
        if dl_m:
            deadline_str = dl_m.group(1).strip()

        # Status ermitteln (Abgegeben, Nicht abgegeben, Frist abgelaufen) – gezielt
        # über die Tabellenzellen, ausgenommen die Titel-Zelle: ein Wort wie
        # "beendet" oder "Abgabe" im Titel durfte früher den Status fälschen,
        # weil über den Gesamttext der Zeile gesucht wurde (Bug 58).
        zellen = [
            re.sub(r"<[^>]+>", " ", c).replace("\xa0", " ").strip().lower()
            for c in re.findall(r"<td[^>]*>(.*?)</td>", row, re.IGNORECASE | re.DOTALL)
        ]
        status_roh = " ".join(z for z in zellen if z != title.strip().lower())
        if "abgegeben" in status_roh and "nicht abgegeben" not in status_roh:
            status_str = "Abgegeben"
        elif ("frist abgelaufen" in status_roh or "abgabefrist abgelaufen" in status_roh
              or "beendet" in status_roh):
            status_str = "Frist abgelaufen"
        elif "nicht abgegeben" in status_roh:
            status_str = "Nicht abgegeben"
        else:
            status_str = "Offen"

        is_open = "abgelaufen" not in status_str.lower() and "beendet" not in status_str.lower()

        # Eingereichte Dateien finden
        submitted_files = []
        for file_m in re.finditer(r'<a[^>]+href=["\'][^"\']*(?:download|sendfile)[^"\']*["\'][^>]*>(.*?)</a>', row, re.IGNORECASE):
            fname = re.sub(r"<[^>]+>", "", file_m.group(1)).strip()
            if fname and fname.endswith((".pdf", ".zip", ".tar.gz", ".py", ".java", ".c", ".cpp")):
                submitted_files.append(fname)

        submission_url = sub_link if sub_link.startswith("http") else (f"{BASE_URL}/{sub_link.lstrip('/')}" if sub_link else "")

        assignments.append(IliasAssignment(
            ass_id=ass_id,
            title=title,
            week=week,
            deadline_str=deadline_str,
            status_str=status_str,
            is_open=is_open,
            submitted_files=submitted_files,
            submission_url=submission_url,
        ))

    return assignments


def _crawl_exercise(page, exercise_url: str) -> list[IliasAssignment]:
    """Navigiert in ein Übungsobjekt, öffnet ggf. den 'Übungseinheiten'-Tab und parst alle Einheiten."""
    _goto(page, exercise_url, 30000)
    expand_all_collapsibles(page)

    # ILIAS Tab-Check: Falls wir auf dem Info-Screen gelandet sind, auf 'Übungseinheiten' / 'showOverview' wechseln
    overview_tab = page.query_selector("a[href*='showOverview'], a[href*='cmdClass=ilexercisegui'], a:has-text('Übungseinheiten'), a:has-text('Assignments')")
    if overview_tab:
        try:
            _klicke_nach_warten(overview_tab)
            page.wait_for_load_state("domcontentloaded", timeout=15000)
            expand_all_collapsibles(page)
        except Exception:
            pass

    try:
        page.wait_for_selector("table, .ilTable, .il-item", timeout=3000)
    except Exception:
        pass

    return parse_exercise_assignments_page(page)


def inspect_course_abgaben(page, course_ref_id: int, target_group_id_or_name: int | str | None = None) -> IliasCourseAbgabeInfo:
    """Durchsucht einen ILIAS-Kurs vollständig nach Gruppen, Übungsobjekten und Abgabeeinheiten.

    Entfaltet Akkordeons/Klapp-Teile automatisch und löst die passende Tutoratsgruppe auf.
    """
    course_url = f"{BASE_URL}/ilias.php?baseClass=ilRepositoryGUI&cmd=view&ref_id={course_ref_id}"
    _goto(page, course_url, 40000)

    course_title = (page.title() or f"Kurs {course_ref_id}").strip()
    expand_all_collapsibles(page)

    # 1. Gruppen sammeln
    all_groups = find_groups_in_page(page)

    # Falls Gruppen in einem Unterordner 'Tutorate' / 'Übungsgruppen' liegen:
    if not all_groups:
        subfolders = page.query_selector_all("a[href*='ilobjfoldergui'], a[href*='_fold_']")
        for sf in subfolders:
            sf_txt = (sf.inner_text() or "").lower()
            if any(k in sf_txt for k in ("tutor", "gruppe", "übung", "uebung")):
                sf_href = sf.get_attribute("href") or ""
                if sf_href:
                    _goto(page,
                          sf_href if sf_href.startswith("http") else f"{BASE_URL}/{sf_href.lstrip('/')}",
                          25000)
                    all_groups = find_groups_in_page(page)
                    if all_groups:
                        break
        # Zurück zur Kursseite, falls wir in einem Ordner waren
        _goto(page, course_url, 25000)
        expand_all_collapsibles(page)

    # 2. Zielgruppe auswählen
    selected_group: IliasGroup | None = None
    if target_group_id_or_name and all_groups:
        target_str = str(target_group_id_or_name).strip().lower()
        # Erst exakter Treffer (ID oder voller Titel), dann als Ausweichung
        # die Teilstring-Suche. Ein Teilstreng wie "3" darf nicht eine Gruppe
        # "Übungsgruppe 13" erwischen, nur weil "3" darin vorkommt (Bug 56).
        exact = next(
            (g for g in all_groups
             if (target_str.isdigit() and g.ref_id == int(target_str))
             or g.title.lower() == target_str),
            None)
        selected_group = exact or next(
            (g for g in all_groups if target_str in g.title.lower()), None)
        if not selected_group:
            raise GruppeNichtGefundenFehler(
                f"Gruppe '{target_group_id_or_name}' wurde nicht gefunden.")
    elif all_groups:
        selected_group = all_groups[0]

    # 3. Übungsobjekte finden (entweder in der Zielgruppe oder direkt im Kurs)
    exercise_ref_id: int | None = None
    exercise_title: str = ""
    assignments: list[IliasAssignment] = []

    if selected_group:
        # In die Gruppe navigieren
        _goto(page, selected_group.url, 30000)
        expand_all_collapsibles(page)
        group_exercises = find_exercises_in_page(page)
        for g_ex in group_exercises:
            exercise_ref_id = g_ex["ref_id"]
            exercise_title = g_ex["title"]
            assignments = _crawl_exercise(page, g_ex["url"])
            if assignments:
                break

    # Falls in der Gruppe kein Übungsobjekt war, im Hauptkurs suchen
    if not assignments:
        _goto(page, course_url, 30000)
        expand_all_collapsibles(page)
        course_exercises = find_exercises_in_page(page)
        for c_ex in course_exercises:
            exercise_ref_id = c_ex["ref_id"]
            exercise_title = c_ex["title"]
            assignments = _crawl_exercise(page, c_ex["url"])
            if assignments:
                break

    info = IliasCourseAbgabeInfo(
        course_id=course_ref_id,
        course_name=course_title,
        groups=all_groups,
        selected_group=selected_group,
        exercise_ref_id=exercise_ref_id,
        exercise_title=exercise_title,
        assignments=assignments,
    )
    # Nur echte Funde kommen in den Cache: Ein fehlgeschlagener Scan (0
    # Einheiten, weil etwas schiefging) würde sonst via adaptiver TTL bis zu
    # 7 Tage als „gültig leer" gelesen und der nächste Sync schenkte sich die
    # Wiederholung (Bug 55).
    if assignments:
        save_cached_abgabe_info(info)
    return info


def _sichere_quittung(page, screenshot_path: Path, meldung: str) -> None:
    """Screenshot der Abgabe-Bestätigung sichern und in den Besitzstand eintragen.

    Die Quittung landet in `file_path.parent` – das ist bei einer lokalen Abgabe
    genau der Fachordner (`Uebungen/Woche NN/`). StudySync hat sie geschrieben,
    also gehört sie in den Besitzstand: sonst stünde sie beim Entfernen des
    Faches als „nicht zuzuordenbar" zurück, obwohl sie niemand sonst angelegt
    hat. Fehlschlägt der Screenshot, ist das kein Grund für einen Abbruch.
    """
    from . import versions

    try:
        page.screenshot(path=str(screenshot_path))
    except Exception:
        return
    log(f"[✓] {meldung}: {screenshot_path.name}")
    versions.registriere_bestand(screenshot_path)


def submit_assignment(
    page,
    course_ref_id: int,
    week_or_title: int | str,
    file_path: Path | str,
    group_id: int | str | None = None,
    dry_run: bool = False,
    on_log: Callable[[str], None] | None = None,
) -> dict[str, Any]:
    """Führt den Upload einer Übungsblatt-PDF in die passende ILIAS-Übungseinheit durch.

    Im Dry-Run-Modus (z. B. in der Semesterpause bei abgelaufener Frist)
    wird die Navigation validiert und eine Status-Quittung erstellt,
    ohne einen ungültigen HTTP-Post auszuführen.
    """
    def log(msg: str) -> None:
        if on_log:
            on_log(msg)
        else:
            print(msg)

    file_path = Path(file_path).resolve()
    if not file_path.exists() or not file_path.is_file():
        raise FileNotFoundError(f"Abgabe-Datei nicht gefunden: {file_path}")

    log(f"[*] Starte Abgabe-Vorgang für {file_path.name}...")
    log(f"[*] Analysiere Kurs ID {course_ref_id}...")

    info = inspect_course_abgaben(page, course_ref_id, target_group_id_or_name=group_id)

    if info.selected_group:
        log(f"[+] Tutoratsgruppe ausgewählt: {info.selected_group.title} (ID {info.selected_group.ref_id})")

    if not info.assignments:
        if dry_run and (info.exercise_ref_id or info.selected_group):
            target_ref = info.exercise_ref_id or (info.selected_group.ref_id if info.selected_group else course_ref_id)
            target_url = f"{BASE_URL}/ilias.php?baseClass=ilRepositoryGUI&cmd=view&ref_id={target_ref}"
            log(f"[*] Navigiere zum Abgabe-Ziel ({target_url})...")
            _goto(page, target_url, 25000)
            expand_all_collapsibles(page)

            # In ILIAS standardmäßig auf den Tab 'Übungseinheiten' wechseln
            overview_tab = page.query_selector("a[href*='showOverview'], a[href*='cmdClass=ilexercisegui'], a:has-text('Übungseinheiten'), a:has-text('Assignments')")
            if overview_tab:
                try:
                    _klicke_nach_warten(overview_tab)
                    page.wait_for_load_state("domcontentloaded", timeout=15000)
                    expand_all_collapsibles(page)
                except Exception:
                    pass

            receipt_dir = file_path.parent
            timestamp_str = time.strftime("%Y%m%d_%H%M%S")
            screenshot_path = receipt_dir / f"quittung_trockenlauf_semesterpause_{timestamp_str}.png"
            _sichere_quittung(page, screenshot_path, "Status-Screenshot gesichert")
            return {
                "status": "dry_run_closed",
                "message": f"Trockenlauf erfolgreich: Navigation zum Abgabeobjekt '{info.exercise_title or 'Gruppe'}' verifiziert! ILIAS meldet 'Keine Übungseinheiten vorhanden' (Semesterpause). Screenshot gesichert.",
                "assignment": {"title": info.exercise_title or "Abgabe", "week": None, "status_str": "Semesterpause"},
                "screenshot": str(screenshot_path) if screenshot_path.exists() else None,
            }
        raise UebungNichtGefundenFehler("Keine Übungseinheiten im Kurs oder der Gruppe gefunden.")

    # Passendes Assignment nach Woche oder Titel finden
    target_ass: IliasAssignment | None = None
    target_str = str(week_or_title).strip().lower()
    target_week = int(target_str) if target_str.isdigit() else extract_week_number(target_str)

    for a in info.assignments:
        if target_week is not None and a.week == target_week:
            target_ass = a
            break
    # Titel-Teilstring erst als Fallback – und nie für reine Nummern: bei
    # week_or_title = "3" hätte "3" in "Blatt 13" sonst die falsche Einheit
    # gewinnen lassen (Bug 57).
    if not target_ass and not target_str.isdigit():
        for a in info.assignments:
            if target_str in a.title.lower():
                target_ass = a
                break

    if not target_ass:
        raise UebungNichtGefundenFehler(f"Keine Übungseinheit für '{week_or_title}' gefunden.")

    log(f"[+] Übungseinheit gefunden: {target_ass.title} (Frist: {target_ass.deadline_str or 'keine Angabe'})")
    log(f"[*] Aktueller Status: {target_ass.status_str}")

    # Wenn die Einheit einen direkten Submission-Link hat, dorthin navigieren
    if target_ass.submission_url:
        _goto(page, target_ass.submission_url, 25000)

    # Upload-Formular und Datei-Input suchen
    file_input = page.query_selector("input[type='file'][name*='deliver'], input[type='file']")
    upload_btn = page.query_selector("input[type='submit'][value*='Hochladen'], input[type='submit'][name*='upload'], button:has-text('Hochladen')")

    receipt_dir = file_path.parent
    timestamp_str = time.strftime("%Y%m%d_%H%M%S")
    screenshot_path = receipt_dir / f"quittung_abgabe_{target_ass.week or 'blatt'}_{timestamp_str}.png"

    # Fall 1: Abgabefrist ist abgelaufen
    if not target_ass.is_open:
        log("[i] Abgabefrist ist abgelaufen oder aktuell geschlossen (Semesterpause).")
        _sichere_quittung(page, screenshot_path, "Status-Screenshot gesichert")

        if dry_run:
            return {
                "status": "dry_run_closed",
                "message": f"Trockenlauf erfolgreich: Navigation zu '{target_ass.title}' in Gruppe '{info.selected_group.title if info.selected_group else 'Kurs'}' verifiziert. Frist ist aktuell abgelaufen.",
                "assignment": target_ass.to_dict(),
                "screenshot": str(screenshot_path) if screenshot_path.exists() else None,
            }
        else:
            raise AbgabeGeschlossenFehler(f"Abgabe für {target_ass.title} nicht möglich: Frist ist abgelaufen.")

    # Fall 2: Kein Datei-Input vorhanden – das ist KEIN „Frist abgelaufen",
    # sondern eine strukturelle Unstimmigkeit der Seite. Früher wurde beides
    # in einer Bedingung geprüft und ein fehlendes Upload-Feld fälschlich als
    # abgelaufene Frist gemeldet (Bug 53).
    if not file_input:
        _sichere_quittung(page, screenshot_path, "Status-Screenshot gesichert")
        raise AbgabeFehler(
            f"Kein Upload-Feld für '{target_ass.title}' auf der ILIAS-Seite gefunden.")

    # Fall 3: File-Input vorhanden (aktives Semester)
    log(f"[*] Datei bereitstellen: {file_path.name}...")
    file_input.set_input_files(str(file_path))

    if dry_run:
        log("[*] DRY-RUN aktiv: Datei ausgewählt, Formular bereit – finaler Klick wird übersprungen.")
        _sichere_quittung(page, screenshot_path, "Trockenlauf-Screenshot gesichert")
        return {
            "status": "dry_run_ready",
            "message": f"Trockenlauf erfolgreich: Datei {file_path.name} für '{target_ass.title}' ausgewählt. Formular bereit für echten Upload.",
            "assignment": target_ass.to_dict(),
            "screenshot": str(screenshot_path) if screenshot_path.exists() else None,
        }

    # Echter Upload
    log("[*] Sende Datei an ILIAS...")
    if upload_btn:
        upload_btn.click()
    else:
        file_input.evaluate("el => el.form.submit()")

    try:
        page.wait_for_load_state("networkidle", timeout=30000)
    except Exception:
        pass

    # Bug 52: ILIAS kann die Datei ablehnen (zu groß, falscher Typ, doppelte
    # Abgabe). Ohne die Prüfung würde jedes Ergebnis pauschal "ok" melden,
    # sobald kein Python-Fehler auftrat – der Nutzer glaubte abgegeben zu
    # haben, obwohl die Datei verworfen wurde.
    err_box = page.query_selector(".alert-danger, .ilFailureMessage")
    if err_box:
        err_msg = err_box.inner_text().strip()
        raise AbgabeFehler(f"ILIAS hat die Abgabe abgewiesen: {err_msg}")

    _sichere_quittung(page, screenshot_path, "Abgabe-Quittung gesichert")

    log("[+] Abgabe erfolgreich übermittelt!")
    return {
        "status": "ok",
        "message": f"Erfolgreich abgegeben: {file_path.name} für {target_ass.title}.",
        "assignment": target_ass.to_dict(),
        "screenshot": str(screenshot_path) if screenshot_path.exists() else None,
    }

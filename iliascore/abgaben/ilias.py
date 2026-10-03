"""ILIAS als Abgabe-Plattform.

Das ist der erste und (vorerst) einzige Abgabe-Ort. Die eigentliche ILIAS-
Logik – Tutoratsgruppen finden, Übungseinheiten crawlen, Fristen lesen, den
Upload auslösen und die Quittung sichern – liegt unverändert in
`iliascore/ilias_abgabe.py`. Diese Datei ist die Plugin-Hülle: sie bildet die
`Ilias*`-Klassen auf die neutralen Dataclasses aus `iliascore/abgabe.py` ab
und übersetzt das Ergebnis in den Status-Vertrag.

Warum die Aufteilung: `ilias_abgabe.py` ist über 500 Zeilen gewachsene,
getestete Logik. Sie zu zerlegen wäre ein Refactoring ohne Nutzen; sie als
`AbgabeAdapter`-Implementierung *zu registrieren* ist der Teil, der eine
weitere Plattform braucht. Ab jetzt gilt §12.2 der Architektur als erledigt:
eine weitere Plattform ist eine Datei in diesem Paket.

Was hier bewusst **nicht** steht: die Cache-Logik, die Sitzung und die
Frist-Erkennung. Sitzung und Anmeldung kommen vom Quellen-Plugin `ilias`
(daher `"quelle": "ilias"` im ABGABE-Dict), der Cache bleibt in
`ilias_abgabe.py`.
"""
from __future__ import annotations

from pathlib import Path
from typing import Any

from .. import abgabe
from .. import ilias_abgabe

ABGABE = {
    "abgabe": "ilias",
    "label": "ILIAS",
    "symbol": "tray.and.arrow.up.fill",
    "farbe": "blue",
    # Anmeldung und Sitzung kommen aus dem ILIAS-Quellen-Plugin – deshalb
    # braucht dieser Abgabe-Ort selbst kein Login-Verfahren.
    "quelle": "ilias",
    "reihenfolge": 0,
    # Welche Dateitypen der Upload-Annahme nach überhaupt annimmt. Kein
    # Verbot, sondern eine Vorauswahl: die Oberfläche bietet die Endungen an,
    # die die Plattform trägt.
    "dateitypen": [".pdf"],
    # Dasselbe deklarative Formularprinzip wie bei Download-Quellen: eine
    # neue Plattform beschreibt, wie ihr Ziel adressiert wird. Die Oberfläche
    # kann den Standardtyp `kurs_id` ohne Plattform-Sonderfall darstellen.
    "felder": [{"typ": "kurs_id", "platzhalter": "ILIAS-Kurs-ID"}],
}


def _zu_einheit(a) -> abgabe.AbgabeEinheit:
    """IliasAssignment -> neutrales Objekt."""
    return abgabe.AbgabeEinheit(
        platform_id=str(a.ass_id) if a.ass_id is not None else "",
        titel=a.title,
        week=a.week,
        deadline_str=a.deadline_str,
        status_str=a.status_str,
        is_open=a.is_open,
        submitted_files=list(a.submitted_files or []),
        submission_url=a.submission_url,
    )


def _zu_gruppe(g) -> abgabe.AbgabeGruppe:
    """IliasGroup -> neutrales Objekt."""
    return abgabe.AbgabeGruppe(
        platform_id=str(g.ref_id),
        title=g.title,
        url=g.url,
        is_member=g.is_member,
    )


def gruppen(page, kurs_id: int) -> list[abgabe.AbgabeGruppe]:
    """Die Tutorats-/Einschreibungsgruppen des ILIAS-Kurses."""
    info = ilias_abgabe.inspect_course_abgaben(page, course_ref_id=kurs_id)
    return [_zu_gruppe(g) for g in (info.groups or [])]


def einheiten(page, kurs_id: int, gruppe: str | int | None = None) -> list[abgabe.AbgabeEinheit]:
    """Alle Übungseinheiten eines ILIAS-Kurses.

    Der Scan ist derselbe, den der Sync nebenbei schon macht: er liest
    Gruppen und Einheiten in einem Durchgang und legt das Ergebnis in
    `ilias_abgaben_cache.json`. Der Abgabe-Reiter ruft dieselbe Funktion –
    deshalb kann er ohne Browserstart aus dem Cache antworten, solange der
    Cache jünger als `max_age` ist.
    """
    info = ilias_abgabe.inspect_course_abgaben(
        page, course_ref_id=kurs_id, target_group_id_or_name=gruppe)
    ilias_abgabe.save_cached_abgabe_info(info)
    return [_zu_einheit(a) for a in (info.assignments or [])]


def aus_cache(kurs_id: int, gruppe: str | int | None = None,
              max_age_seconds: float = 12 * 3600) -> list[abgabe.AbgabeEinheit]:
    """Einheiten aus dem Cache – der Normalfall in der Oberfläche.

    Kein Browser, kein Netz: die Abgabe-Liste ist dadurch augenblicklich
    da. Der Aufrufer entscheidet, ob ein veralteter Cache genügt oder erst
    neu geholt werden muss.
    """
    info = ilias_abgabe.load_cached_abgabe_info(
        kurs_id, group_id=gruppe, max_age_seconds=max_age_seconds)
    if info is None:
        return []
    return [_zu_einheit(a) for a in (info.assignments or [])]


def hochladen(page, kurs_id: int, einheit, datei: Path | str,
              gruppe: str | int | None = None, dry_run: bool = False,
              on_log=None) -> abgabe.AbgabeErgebnis:
    """Datei an eine Übungseinheit senden.

    `einheit` ist eine `AbgabeEinheit` oder eine Wochenzahl/Title – beides
    wird an `ilias_abgabe.submit_assignment` durchgereicht, das selbst noch
    einmal nach der passenden Einheit sucht. Das ist Absicht: die Zuordnung
    „Blatt 03 -> Einheit 3" ist die einzige Stelle, an der ILIAS-Eigenheiten
    (Hausaufgaben ohne Wochenzahl, geteilte Übungsblätter) eine Rolle
    spielen, und die bleibt so bei der Plattform statt in der Oberfläche.
    """
    ziel = einheit
    if isinstance(einheit, abgabe.AbgabeEinheit):
        ziel = einheit.week if einheit.week is not None else einheit.titel

    roh: dict[str, Any] = ilias_abgabe.submit_assignment(
        page,
        course_ref_id=kurs_id,
        week_or_title=ziel,
        file_path=Path(datei),
        group_id=gruppe,
        dry_run=dry_run,
        on_log=on_log,
    )
    status = str(roh.get("status") or abgabe.STATUS_OK)
    if status not in (abgabe.STATUS_OK, abgabe.STATUS_DRY_RUN_BEREIT,
                      abgabe.STATUS_DRY_RUN_ZU):
        status = abgabe.STATUS_OK
    return abgabe.AbgabeErgebnis(
        status=status,
        meldung=str(roh.get("message") or ""),
        datei=str(Path(datei).name),
        ziel=str((roh.get("assignment") or {}).get("title") or ""),
        screenshot=str(roh.get("screenshot") or ""),
    )


class Abgabe(abgabe.AbgabeAdapter):
    """Der Adapter, den `run.py abgabe` über die Registry findet."""

    abgabe_id = "ilias"

    def einheiten(self, page, kurs_id: int, gruppe=None) -> list[abgabe.AbgabeEinheit]:
        return einheiten(page, kurs_id, gruppe)

    def gruppen(self, page, kurs_id: int) -> list[abgabe.AbgabeGruppe]:
        return gruppen(page, kurs_id)

    def hochladen(self, page, kurs_id: int, einheit, datei, gruppe=None,
                  dry_run: bool = False, on_log=None) -> abgabe.AbgabeErgebnis:
        return hochladen(page, kurs_id, einheit, datei, gruppe, dry_run, on_log)

"""Organisation: berechnet Zielpfade und verschiebt Dateien.

Zielstruktur (innerhalb des Kurs-Ordners im download_dir):
    Folien/<Datei>.pdf
    Uebungen/Woche 01/<Datei>.pdf     (wenn Woche erkennbar)
    Uebungen/<Datei>.pdf              (sonst)
    Sonstiges/<Datei>.pdf
"""
from __future__ import annotations

import os
import re
import shutil
from pathlib import Path

from . import classify
from . import weekdetect

SONSTIGES = "Sonstiges"
SORTIER_ORDNER = {"Folien", "Uebungen", SONSTIGES, "Altklausuren & Pruefungsmaterial"}


def sanitize(name: str) -> str:
    """Konsistent mit run.py - damit Fachname und Download-Ordner matchen."""
    return re.sub(r'[\\/:*?"<>|]', "_", name).strip() or "kurs"


def course_dir(target_root: Path, fach: dict) -> Path:
    """Wurzel eines Faches: eigener Zielordner (fach['pfad']) oder Standard.

    Bei gesetztem 'pfad' werden Folien/, Uebungen/ und Sonstiges/ direkt in
    EXAT in <pfad> angelegt; anderenfalls unter target_root/<Fachname>.
    """
    pfad = fach.get("pfad")
    if pfad:
        return Path(pfad)
    return target_root / sanitize(fach.get("name", ""))


def already_sorted(rel: Path, fach: dict | None = None) -> bool:
    if not (rel.parts and rel.parts[0] in SORTIER_ORDNER):
        # Fach-eigene Zielordner (fach['ziel']-Folie/-Uebung) ebenfalls als
        # "sortiert" werten – sonst werden bereits verschobene Dateien erneut
        # als Kandidat zum Verschieben vorgeschlagen.
        ziel = (fach or {}).get("ziel") or {}
        if rel.parts and rel.parts[0] in {ziel.get("folie", "Folien"), ziel.get("uebung", "Uebungen")}:
            return True
        return False
    return True


def build_kind(fach: dict) -> dict:
    ziel = fach.get("ziel") or {}
    return {
        "folie": ziel.get("folie", "Folien"),
        "uebung": ziel.get("uebung", "Uebungen"),
        "sonstiges": SONSTIGES,
    }


def eigener_ordner(ordner: str) -> str:
    """Sichert einen selbst getippten Ordnernamen als einzelnes Pfadsegment.

    Der Name kommt aus dem Freitextfeld des Nutzers. Ohne diese Bereinigung
    wuerde "Muster/Archiv" stillschweigend zwei Ordner anlegen und ".." aus
    dem Fachordner herausfallen. Deshalb: Trennzeichen und Traversal-Punkte
    neutralisieren, Punktnamen ablehnen.
    """
    name = sanitize(ordner)
    if name in (".", "..") or set(name) <= {"."}:
        return "Eigener Ordner"
    # fuehrende/trailing Sterne und Punkte sind auf dem Dateisystem harmlos,
    # aber unsichtbar - deshalb abschneiden, damit der Ordner im Finder so
    # heisst wie in der Regel.
    return name.strip(". ") or "Eigener Ordner"


def target_path(fach: dict, cdir: Path, folder_context: str, filename: str) -> Path:
    """Finales Ziel einer Datei innerhalb des Kurs-Ordners (ohne Datei anzufassen)."""
    text = f"{folder_context} {filename}".strip()
    regelen = fach.get("regeln") or {}
    art, ordner = classify.entscheide(text, regelen)
    if art == classify.ART_EIGEN and ordner:
        # Eigene Ordner: flach ablegen, keine Wochen-Unterordner - "Woche 03"
        # ist ein Konzept der Uebungen und passt hier nicht.
        return cdir / eigener_ordner(ordner) / filename
    kind = build_kind(fach)
    if art == "uebung":
        custom_kw = regelen.get("uebung") or []
        week = weekdetect.detect_week(text, custom_keywords=custom_kw)
        base = cdir / kind["uebung"]
        if week:
            return base / f"Woche {week:02d}" / filename
        return base / filename
    return cdir / kind.get(art, kind["sonstiges"]) / filename


class Sorter:
    """Berechnet das finale Ziel während des Downloads (für sync --faechtner)."""

    def __init__(self, fach: dict, target_root: Path):
        self.fach = fach
        self.cdir = course_dir(target_root, fach)

    def final_dest(self, folder_context: str, filename: str) -> Path:
        return target_path(self.fach, self.cdir, folder_context, filename)


def plan_file(fach: dict, src: Path, target_root: Path) -> Path | None:
    """Berechnet den Zielpfad für eine Quelle innerhalb des Kurs-Ordners."""
    cdir = course_dir(target_root, fach)
    try:
        rel = src.relative_to(cdir)
    except ValueError:
        return None
    folder = "" if rel.parent == Path(".") else rel.parent.as_posix()
    return target_path(fach, cdir, folder, rel.name)


def collect(fach: dict, target_root: Path) -> list[tuple[Path, Path]]:
    """Sammelt alle noch nicht sortierten Dateien mit ihren Zielpfaden.

    Es werden nur LOSE Dateien direkt im Fachordner berücksichtigt. Dateien in
    Unterordnern (außerhalb von Folien/Uebungen/Sonstiges) bleiben unangetastet:
    Bei einem eigenen `pfad`-Zielordner sind darin enthaltene Unterordner (z. B.
    Notizen/, Zusammenfassungen/, Altklausuren/) private Daten des Nutzers und
    dürfen nicht automatisch verschoben werden.
    """
    cdir = course_dir(target_root, fach)
    if not cdir.exists():
        return []
    plan = []
    for p in sorted(cdir.rglob("*")):
        if not p.is_file() or p.name == ".DS_Store":
            continue
        try:
            rel = p.relative_to(cdir)
        except ValueError:
            continue
        if len(rel.parts) > 1:
            # Nur lose Dateien auf der obersten Ebene einsammeln – Unterordner
            # (private Ordner, aber auch Woche-XX-Unterordner) nicht anfassen.
            continue
        if already_sorted(rel, fach):
            continue
        dst = plan_file(fach, p, target_root)
        if dst and dst != p:
            plan.append((p, dst))
    return plan


def move_file(src: Path, dst: Path) -> str:
    """Kopiert sicher, prüft die Größe und löscht erst dann die Quelle."""
    try:
        # src und dst sind DIESELBE Datei (gleicher Pfad, oder nur andere
        # Groß-/Kleinschreibung auf dem case-insensitiven macOS-Dateisystem) –
        # dann gibt es nichts zu tun und vor allem nichts zu löschen: os.unlink
        # würde die einzige Kopie physisch entfernen.
        if src.samefile(dst):
            return "skip"
    except OSError:
        pass  # gleiche Datei nicht ermittelbar (z. B. dst existiert nicht)
    if dst.exists():
        if dst.stat().st_size == src.stat().st_size:
            from . import versions
            if versions.datei_sha256(dst) == versions.datei_sha256(src):
                # Ziel ist identisch (gleicher Hash) – die Quelldatei ist ein
                # Duplikat und darf nicht liegen bleiben (sonst landet sie beim
                # nächsten Lauf erneut im Papierkorb-Ordner des Downloads).
                try:
                    os.unlink(src)
                except OSError:
                    return "fehler"
                return "skip"
        stem, suffix = dst.stem, dst.suffix
        n = 1
        while True:
            cand = dst.with_name(f"{stem} ({n}){suffix}")
            if not cand.exists():
                dst = cand
                break
            n += 1
    dst.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(src, dst)
    if dst.exists() and dst.stat().st_size == src.stat().st_size:
        os.unlink(src)
        return "ok"
    return "fehler"
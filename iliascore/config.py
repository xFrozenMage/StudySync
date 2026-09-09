"""Konfiguration für Fächer (neues Schema v2).

Liest und migriert die bestehende config.json.
Die alten Keys (download_dir, selected_courses) werden unangetastet
übernommen - die alte Download-Pipeline (run.py select/sync) bleibt
dadurch komplett kompatibel.

Fächer können drei Quellen haben:
  quelle="ilias"  -> Kurs von der ILIAS-Website (id = ILIAS-Kurs-ID)
  quelle="web"    -> Nextcloud-Public-Share per Link (id = aus Link+Name abgeleitet)
  quelle="html"   -> allgemeine Website mit PDFs per Link (id = aus Link+Name abgeleitet)
"""
from __future__ import annotations

import hashlib
import json
import os
import re
import tempfile
from copy import deepcopy
from pathlib import Path

HERE = Path(__file__).resolve().parent.parent
CONFIG_FILE = HERE / "config.json"

WOCHENTAGE = [
    "montag",
    "dienstag",
    "mittwoch",
    "donnerstag",
    "freitag",
    "samstag",
    "sonntag",
]

DEFAULT_ZIEL = {"uebung": "Uebungen", "folie": "Folien"}
DEFAULT_REGELN = {
    "folie": ["folie", "slide", "skript", "vorlesung", "kapitel"],
    "uebung": ["uebung", "übung", "blatt", "aufgabe", "exercise"],
    "ausschluss": [],
}
DEFAULT_EXTRAKTION = {"suchbegriffe": ["Abgabe"]}


def load_config() -> dict:
    if CONFIG_FILE.exists():
        try:
            cfg = json.loads(CONFIG_FILE.read_text())
        except Exception:
            cfg = {}
    else:
        cfg = {}
    return migrate(cfg)


def atomic_write_text(path, data: str) -> None:
    """Schreibt Datei atomar (Temp-Datei + os.replace), damit nie halb geschriebene
    Dateien entstehen, auch wenn der Prozess mittendrin getötet wird."""
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=str(path.parent), prefix=path.name + ".", suffix=".tmp")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(data)
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def save_config(cfg: dict) -> None:
    atomic_write_text(CONFIG_FILE, json.dumps(cfg, indent=2, ensure_ascii=False))


def migrate(cfg: dict) -> dict:
    changed = False
    if "download_dir" not in cfg:
        cfg["download_dir"] = str(HERE / "downloads")
        changed = True
    if "selected_courses" not in cfg:
        cfg["selected_courses"] = []
        changed = True
    if "fach" not in cfg or not isinstance(cfg["fach"], list):
        cfg["fach"] = []
        changed = True
    if "kurse" not in cfg or not isinstance(cfg["kurse"], list):
        cfg["kurse"] = []
    if changed:
        save_config(cfg)
    return cfg


def save_kurse(cfg: dict, kurse: list) -> None:
    """Speichert die geholte Kursliste als Offline-Snapshot in config.json."""
    cfg["kurse"] = [{"id": int(c["id"]), "name": c["name"]} for c in kurse]
    save_config(cfg)


def get_kurse(cfg: dict) -> list[dict]:
    return cfg.get("kurse", [])


def find_fach(cfg: dict, fach_id=None, name=None) -> dict | None:
    for f in cfg.get("fach", []):
        if fach_id is not None and str(f.get("id")) == str(fach_id):
            return f
        if name is not None and f.get("name") == name:
            return f
    return None


def link_id(link: str, name: str | None = None) -> int:
    """Stabile positive ID für Link-Fächer.

    Ohne Name nur aus dem Link abgeleitet; wird ein Name angegeben, fließt
    auch der ein - derselbe Link mit anderem Namen erzeugt damit ein eigenes
    Fach, statt das vorhandene still zu überschreiben.
    """
    base = (link or "") if not name else f"{link}::{name.strip().lower()}"
    digest = hashlib.sha256(base.encode("utf-8")).hexdigest()[:12]
    return int(digest, 16) % (10**10)


def add_fach(cfg: dict, fach_id, name: str, quelle: str = "ilias", link: str | None = None) -> tuple[dict, bool]:
    existing = find_fach(cfg, fach_id=fach_id)
    if existing:
        existing["name"] = name
        if link is not None:
            existing["link"] = link
        existing["quelle"] = quelle
        return existing, False
    fach = {
        "id": int(fach_id),
        "name": name,
        "quelle": quelle,
        "plan": {},
        "regeln": deepcopy(DEFAULT_REGELN),
        "ziel": deepcopy(DEFAULT_ZIEL),
        "extraktion": deepcopy(DEFAULT_EXTRAKTION),
    }
    if link:
        fach["link"] = link
    cfg.setdefault("fach", []).append(fach)
    return fach, True


def remove_fach(cfg: dict, fach_id=None, name=None) -> dict | None:
    f = find_fach(cfg, fach_id=fach_id, name=name)
    if f is None:
        return None
    cfg["fach"].remove(f)
    return f


def _split_words(s: str) -> list[str]:
    return [w.strip() for w in re.split(r"[;,]", s) if w.strip()]


def set_pfad(cfg: dict, fach: dict, pfad: str | None) -> str | None:
    """Setzt einen eigenen Zielordner für ein Fach.

    ''/None = Standard (downloads/<Fachname>); sonst absoluter Pfad, in den
    Folien/, Uebungen/ und Sonstiges/ direkt hineingelegt werden.
    """
    pfad = (pfad or "").strip()
    if pfad:
        fach["pfad"] = os.path.expanduser(pfad)
    else:
        fach.pop("pfad", None)
    return fach.get("pfad")


def set_regeln(cfg: dict, fach: dict, folie=None, uebung=None, ausschluss=None) -> dict:
    r = fach.get("regeln")
    if not r or not isinstance(r, dict):
        r = deepcopy(DEFAULT_REGELN)
        fach["regeln"] = r
    base = {k: list(v) for k, v in DEFAULT_REGELN.items()}
    for k in ("folie", "uebung", "ausschluss"):
        if k not in r:
            r[k] = base[k]
    if folie is not None:
        r["folie"] = _split_words(folie)
    if uebung is not None:
        r["uebung"] = _split_words(uebung)
    if ausschluss is not None:
        r["ausschluss"] = _split_words(ausschluss)
    return r


def set_plan(cfg: dict, fach: dict, days: dict) -> dict:
    plan = fach.get("plan")
    if not plan or not isinstance(plan, dict):
        plan = {}
        fach["plan"] = plan
    for day, value in days.items():
        if day not in WOCHENTAGE:
            continue
        if value is None:
            # Nicht angegebener Tag (CLI) → bestehenden Eintrag unangetastet lassen.
            # Nur ein explizit leerer Wert ("--montag ''") entfernt den Tag.
            continue
        value = (value or "").strip()
        if value:
            plan[day] = value
        else:
            plan.pop(day, None)
    return plan


def set_extraktion(cfg: dict, fach: dict, woerter: str | None) -> dict | None:
    """Setzt die Suchworte für die Abgabedatum-Extraktion eines Faches.

    Leere Woerter entfernen den Eintrag (der Extraktor nutzt dann wieder
    ausschließlich die globale Regex + KI). Rückgabe: geändertes Objekt
    oder None, wenn der Eintrag entfernt wurde.
    """
    worte = _split_words(woerter or "")
    if not worte:
        fach.pop("extraktion", None)
        return None
    e = fach.get("extraktion")
    if not e or not isinstance(e, dict):
        e = deepcopy(DEFAULT_EXTRAKTION)
        fach["extraktion"] = e
    e["suchbegriffe"] = worte
    return e


def regeln_text(fach: dict) -> str:
    r = fach.get("regeln") or {}
    folie = ", ".join(r.get("folie", [])) or "-"
    uebung = ", ".join(r.get("uebung", [])) or "-"
    aus = ", ".join(r.get("ausschluss", [])) or "-"
    return f"Folie: {folie} | Übung: {uebung} | Ausschluss: {aus}"


def plan_text(fach: dict) -> str:
    plan = fach.get("plan") or {}
    if not plan:
        return "kein Plan"
    return ", ".join(f"{day} {time}" for day, time in plan.items())


def extraktion_text(fach: dict) -> str:
    e = fach.get("extraktion") or {}
    worte = e.get("suchbegriffe") or []
    return ", ".join(worte) or "-"
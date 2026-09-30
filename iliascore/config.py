"""Konfiguration für Fächer (neues Schema v2).

Liest und migriert die bestehende config.json.
Die alten Keys (download_dir, selected_courses) werden unangetastet
übernommen - die alte Download-Pipeline (run.py select/sync) bleibt
dadurch komplett kompatibel.

Welche Quellen es gibt, entscheidet nicht mehr diese Datei, sondern das
Quellen-Plugin-System in iliascore/quellen/ – eine neue Quelle braucht hier
keine Änderung. Ein Fach speichert:
  id       -> von der Quelle vergeben (Kurs-ID bzw. aus Link+Name abgeleitet)
  quelle   -> Kennung des Quellen-Plugins (ilias, daphne, web, html, ...)
  link     -> bei Link-Quellen die Adresse
  felder   -> quellenspezifische Zusatzfelder (optional)
"""
from __future__ import annotations

import hashlib
import json
import os
import re
import tempfile
from copy import deepcopy
from pathlib import Path

from .organize import sanitize as org_sanitize

HERE = Path(__file__).resolve().parent.parent
# Über die Umgebungsvariable lässt sich eine andere Konfiguration erzwingen –
# für Tests und fürs Ausprobieren, ohne die echte config.json zu riskieren.
CONFIG_FILE = Path(os.environ.get("STUDYSYNC_CONFIG") or (HERE / "config.json"))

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
    # Selbst benannte Zielordner: Liste von {"ordner": ..., "stichworte": [...]}.
    "eigene": [],
}

# Namen, die bereits von den festen Zielordnern belegt sind. Ein eigener
# Ordner darf das nicht doppeln, sonst ist nicht mehr erkennbar, welche
# Regel gegriffen hat.
RESERVIERTE_ORDNER = {"Folien", "Uebungen", "Sonstiges", "Altklausuren & Pruefungsmaterial"}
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


def add_fach(cfg: dict, fach_id, name: str, quelle: str = "ilias",
             link: str | None = None, felder: dict | None = None) -> tuple[dict, bool]:
    """Legt ein Fach an oder aktualisiert es.

    ``felder`` sind quellenspezifische Zusatzfelder (siehe QUELLE["felder"]
    in iliascore/quellen/). Sie werden unter "felder" am Fach gespeichert –
    Quellen, die keine kennen, bekommen schlicht keinen Eintrag.
    """
    existing = find_fach(cfg, fach_id=fach_id)
    if existing:
        existing["name"] = name
        if link is not None:
            existing["link"] = link
        if felder is not None:
            existing["felder"] = dict(felder)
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
    if felder:
        fach["felder"] = dict(felder)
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


def belegte_zielordner(fach: dict) -> set[str]:
    """Die Zielordnernamen, die dieses Fach schon selbst belegt.

    `build_kind()` in organize.py loest die Namen aus `ziel` auf, deshalb kann
    ein Fach seinen Folienordner z. B. in "Slides" umbenennen. Eine eigene
    Regel mit demselben Namen wuerde dann stillschweigend mit dem echten
    Zielordner kollidieren. Deshalb wird gegen die tatsaechlich belegten
    Namen geprueft, nicht nur gegen die Standardnamen.
    """
    ziel = fach.get("ziel") or {}
    namen = {str(ziel.get("folie", "Folien")), str(ziel.get("uebung", "Uebungen"))}
    return {n.strip() for n in namen if str(n).strip()}


def normiere_eigene_ordner(eigene, reservierte=None) -> list[dict]:
    """Validiert die selbst benannten Zielordner einer Regel.

    Der Ordnername kommt aus einem Freitextfeld. Deshalb wird er hier
    einmalig bereinigt (Pfadtrennzeichen, Traversal) und geprueft:
    - leerer Name, Punktnamen und belegte Zielordner entfallen
    - Namen doppeln nicht (Gross-/Kleinschreibung egal)
    - Regeln ohne Stichworte oder ohne Ordner entfallen
    Die Listenreihenfolge bleibt erhalten, weil der erste Treffer gewinnt.
    """
    if not isinstance(eigene, list):
        return []
    gesperrt = set(RESERVIERTE_ORDNER if reservierte is None else reservierte)
    gut: list[dict] = []
    gesehen: set[str] = set()
    for eintrag in eigene:
        if isinstance(eintrag, dict):
            roh_name = eintrag.get("ordner")
            roh_woerter = eintrag.get("stichworte")
        else:
            continue
        name = str(roh_name or "").strip()
        if not name:
            continue
        name = org_sanitize(name)
        # Punkt-Namen sind nach dem Sanitizing nicht mehr sinnvoll: "..",
        # versteckte Ordner oder eine erkennbar misslingende Eingabe.
        if not name or name.startswith(".") or name in gesperrt:
            continue
        schluessel = name.casefold()
        if schluessel in gesehen:
            continue
        woerter = [str(w).strip() for w in (roh_woerter or []) if str(w or "").strip()]
        if not woerter:
            continue
        gesehen.add(schluessel)
        gut.append({"ordner": name, "stichworte": woerter})
    return gut


def set_regeln(cfg: dict, fach: dict, folie=None, uebung=None, ausschluss=None,
               eigene=None) -> dict:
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
    # "eigene" erst ergänzen, wenn wirklich übergeben wurde - sonst würde ein
    # Aufruf von set-regeln (nur Folie/Übung) die eigenen Ordner leeren.
    if "eigene" not in r:
        r["eigene"] = []
    if eigene is not None:
        r["eigene"] = normiere_eigene_ordner(eigene, belegte_zielordner(fach))
    return r


def _plan_zeiten(value) -> list[str]:
    """Normalisiert einen Plan-Wert (String mit Komma-getrennten Zeiten ODER
    Liste) zu einer validierten Liste von 'HH:MM'-Zeiten.

    Leer ergibt eine leere Liste (= Tag deaktiviert/entfernt). Alte config.json-
    Dateien mit Einzel-Zeit-Strings bleiben dadurch vollständig kompatibel.
    """
    roh = [str(v).strip() for v in value] if isinstance(value, list) else [
        t.strip() for t in str(value or "").split(",")
    ]
    zeiten: list[str] = []
    for zeit in roh:
        try:
            h, m = (int(x) for x in zeit.split(":")[:2])
            if 0 <= h <= 23 and 0 <= m <= 59:
                zeiten.append(f"{h:02d}:{m:02d}")
        except (ValueError, TypeError):
            continue
    return zeiten


def plan_zeiten(fach: dict, tag: str) -> list[str]:
    """Alle Plan-Zeiten eines Tages, liest sowohl das Listen- als auch das
    (alte) String-Format. Rückgabe leere Liste bei deaktiviertem Tag."""
    plan = fach.get("plan") or {}
    value = plan.get(tag)
    if isinstance(value, list):
        return [str(v) for v in value]
    if value:
        return [str(value)]
    return []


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
        zeiten = _plan_zeiten(value)
        if zeiten:
            plan[day] = zeiten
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


def get_vorlage(cfg: dict) -> dict:
    v = cfg.get("vorlage")
    return v if isinstance(v, dict) else {}


def set_vorlage(cfg: dict, fach: dict) -> dict:
    """Übernimmt Regeln + Abgabe-Stichworte + Plan des Faches als Vorlage."""
    v = {
        "regeln": deepcopy(fach.get("regeln") or DEFAULT_REGELN),
        "extraktion": deepcopy(fach.get("extraktion")),
        "plan": deepcopy(fach.get("plan") or {}),
    }
    cfg["vorlage"] = v
    return v


def vorlage_anwenden(cfg: dict, fach: dict) -> dict | None:
    """Wendet die gespeicherte Vorlage auf ein Fach an. Rückgabe: Vorlage
    oder None, wenn keine gespeichert ist."""
    v = cfg.get("vorlage")
    if not isinstance(v, dict):
        return None
    if isinstance(v.get("regeln"), dict):
        fach["regeln"] = deepcopy(v["regeln"])
    if isinstance(v.get("extraktion"), dict):
        fach["extraktion"] = deepcopy(v["extraktion"])
    if isinstance(v.get("plan"), dict):
        fach["plan"] = deepcopy(v["plan"])
    return v


def vorlage_text(cfg: dict) -> str:
    v = get_vorlage(cfg)
    plan = plan_text(v) if "plan" in v else "kein Plan"
    regeln = regeln_text(v) if "regeln" in v else "-"
    return f"Regeln: {regeln} | Plan: {plan}"


def regeln_text(fach: dict) -> str:
    r = fach.get("regeln") or {}
    folie = ", ".join(r.get("folie", [])) or "-"
    uebung = ", ".join(r.get("uebung", [])) or "-"
    aus = ", ".join(r.get("ausschluss", [])) or "-"
    teile = [f"Folie: {folie} | Übung: {uebung} | Ausschluss: {aus}"]
    eigene = r.get("eigene") or []
    for e in eigene:
        if isinstance(e, dict):
            ordner = str(e.get("ordner") or "-")
            w = ", ".join(e.get("stichworte") or []) or "-"
            teile.append(f"Eigener Ordner: {ordner} → {w}")
    return " | ".join(teile)


def plan_text(fach: dict) -> str:
    plan = fach.get("plan") or {}
    if not plan:
        return "kein Plan"
    teile: list[str] = []
    for day, value in plan.items():
        zeiten = value if isinstance(value, list) else [value]
        if len(zeiten) == 1:
            teile.append(f"{day} {zeiten[0]}")
        else:
            teile.append(f"{day} " + ", ".join(str(t) for t in zeiten))
    return ", ".join(teile)


def extraktion_text(fach: dict) -> str:
    e = fach.get("extraktion") or {}
    worte = e.get("suchbegriffe") or []
    return ", ".join(worte) or "-"
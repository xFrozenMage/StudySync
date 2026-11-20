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

import contextlib
import fcntl
import hashlib
import json
import os
import re
import shutil
import tempfile
import threading
from copy import deepcopy
from pathlib import Path

from .organize import sanitize as org_sanitize
from .filetypes import normalisiere_endungen, normalisiere_stichworte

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


class ConfigUnlesbarFehler(RuntimeError):
    """config.json gibt es, ist aber kein gültiges JSON.

    Eigene Klasse statt `ValueError`, damit Aufrufer den Fall „die Datei ist
    kaputt" von einem Programmierfehler trennen können – und vor allem, damit
    niemand im Aufruf codex-fehler als „keine Konfiguration" behandelt und
    dabei die Fächer überschreibt.
    """


def load_config() -> dict:
    """Liest die Konfiguration – und sagt, wenn sie unlesbar ist.

    Ein Fehler wird hier bewusst **nicht** als „keine Konfiguration"
    missverstanden: `migrate` speichert, wenn Schlüssel fehlen, und ein
    verschluckter Lesefehler hätte deshalb eine leere Liste zurück über die
    echte config.json geschrieben – alle Fächer weg, weil einmal parallel
    gelesen wurde. Lieber ein Fehler, der gar nichts anfasst.

    Lesen, Migrieren und – falls nötig – Speichern passieren unter EINER
    Sperre: Migrations-Writes dürfen nicht aus dem kritischen Bereich
    herausfallen (Bug 41), sonst schriebe ein zweiter Prozess dazwischen.
    `config_sperre` ist dafür reentrant (gleicher Thread, tiefer-geschachtelt).
    """
    with config_sperre():
        roh = CONFIG_FILE.read_text() if CONFIG_FILE.exists() else None
        if roh is None:
            return migrate({})
        try:
            cfg = json.loads(roh)
        except json.JSONDecodeError as exc:
            raise ConfigUnlesbarFehler(str(exc)) from exc
        if not isinstance(cfg, dict):
            raise ConfigUnlesbarFehler("Ein JSON-Objekt wird erwartet.")
        if "fach" in cfg and (not isinstance(cfg["fach"], list) or
                              any(not isinstance(fach, dict) for fach in cfg["fach"])):
            raise ConfigUnlesbarFehler("fach muss eine Liste von Fachobjekten sein.")
        return migrate(cfg)


#: Reentranz-Tiefe je Thread + gehaltener fd: `load_config` ruft `migrate`
#: auf, das intern `save_config` – also `config_sperre` – nachzieht. Ein
#: neuer flock auf derselben Lock-Datei würde im selben Prozess blockieren
#: (flock ist pro open-file-description), deshalb darf die Verschachtelung
#: im selben Thread nur die Tiefe erhöhen statt neu zu sperren.
_config_sperren_tiefe = threading.local()


@contextlib.contextmanager
def config_sperre():
    """Exklusiver Dateisperr auf config.json für Lesen *und* Schreiben –
    reentrant pro Thread.

    App, Automatik und Handeingabe im Terminal greifen gleichzeitig zu. Ohne
    Sperre kann zwischen „gelesen" und „gespeichert" ein zweiter Prozess
    dazwischenfunken, und der erste überschreibt seine Änderung – Fächer
    verschwinden lautlos. Die Sperre sitzt auf einer eigenen `.lock`-Datei,
    weil `os.replace` das Inode tauscht und ein Lock auf der Datei selbst
    dann ins Leere halten würde (siehe `versions._datei_sperre`).
    """
    if getattr(_config_sperren_tiefe, "fd", None) is not None:
        # Derselbe Thread ist bereits in config_sperre (z. B. load_config →
        # migrate → save_config): nur die Tiefe erhöhen, kein neuer flock.
        _config_sperren_tiefe.tiefe += 1
        try:
            yield
        finally:
            _config_sperren_tiefe.tiefe -= 1
        return

    lock = CONFIG_FILE.with_name(CONFIG_FILE.name + ".lock")
    lock.parent.mkdir(parents=True, exist_ok=True)
    fh = open(lock, "a+", encoding="utf-8")
    try:
        fcntl.flock(fh.fileno(), fcntl.LOCK_EX)
    except Exception:
        fh.close()
        raise
    _config_sperren_tiefe.fd = fh.fileno()
    _config_sperren_tiefe.tiefe = 1
    try:
        yield
    finally:
        _config_sperren_tiefe.tiefe -= 1
        del _config_sperren_tiefe.fd
        try:
            fcntl.flock(fh.fileno(), fcntl.LOCK_UN)
        finally:
            fh.close()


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
    """Schreibt die Konfiguration – unter derselben Sperre wie das Lesen."""
    with config_sperre():
        # Vorherige Fassung als Sicherung: die Datei enthält die Fächer, also
        # das Einzige, was nicht aus dem Download rekonstruierbar ist.
        if CONFIG_FILE.exists():
            try:
                atomic_write_text(CONFIG_FILE.with_suffix(".json.bak"), CONFIG_FILE.read_text())
            except OSError:
                pass  # Eine fehlende Sicherung darf das Speichern nicht verhindern.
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
    # Migration: altes Schema (eine Quelle als String) -> neues Schema
    # (Liste von Bindungen). Die alten Schlüssel bleiben stehen, damit ein
    # Rollback auf einen älteren Stand die Fächer nicht verliert; die neue
    # Logik liest ausschließlich "quellen".
    for f in cfg.get("fach", []):
        if not isinstance(f, dict):
            continue
        if "quellen" not in f:
            bindung = {"quelle": str(f.get("quelle") or "ilias"), "id": "0"}
            if f.get("link"):
                bindung["link"] = f["link"]
            if isinstance(f.get("felder"), dict) and f["felder"]:
                bindung["felder"] = dict(f["felder"])
            if f.get("id") is not None and str(f.get("id")).lstrip("-").isdigit():
                # Die alte Fach-ID war die Kurs-ID der Quelle. Sie bleibt genau
                # deshalb als "kurs_id" erhalten – ohne sie könnte die Quelle das
                # Fach nicht mehr in seiner Kursliste wiederfinden.
                bindung["kurs_id"] = int(f["id"])
            f["quellen"] = [bindung]
            changed = True
        # Bis v2 war der Abgabe-Ort ein Flag an einer Download-Quelle. Die
        # Abgabe ist aber ein eigener Integrationspunkt: ein Daphne-Download
        # kann z. B. auf ILIAS abgegeben werden. Alte Markierungen werden
        # einmalig als selbständige Abgabe-Bindung übernommen.
        if "abgaben" not in f:
            alt = next((q for q in fach_quellen(f) if q.get("abgabe")), None)
            if alt:
                ziel = {"id": "0", "abgabe": str(alt.get("quelle") or "ilias")}
                if alt.get("kurs_id") is not None:
                    ziel["kurs_id"] = alt["kurs_id"]
                if alt.get("link"):
                    ziel["link"] = alt["link"]
                if isinstance(alt.get("felder"), dict) and alt["felder"]:
                    ziel["felder"] = dict(alt["felder"])
                f["abgaben"] = [ziel]
                alt.pop("abgabe", None)
                changed = True
    if changed:
        save_config(cfg)
    return cfg


def save_kurse(cfg: dict, kurse: list) -> None:
    """Speichert die geholte Kursliste als Offline-Snapshot in config.json."""
    with config_sperre():
        aktuell = load_config()
        cfg["kurse"] = [{"id": int(c["id"]), "name": c["name"]} for c in kurse]
        aktuell["kurse"] = cfg["kurse"]
        save_config(aktuell)


# --- Quellen-Bindungen an einem Fach ---------------------------------
#
# Ein Fach kann heute aus mehreren Quellen Dateien beziehen. Bindungen stehen
# in fach["quellen"] als Liste von Dicts:
#
#   {"quelle": "ilias", "kurs_id": 4011801, "abgabe": true,
#    "regeln": {"endungen": [...], "ausschluss_stichworte": [...]}}
#
# Die Quelle ist die einzige Stelle, die weiß, wie aus dieser Bindung ein
# Kurs wird – deshalb liegen Kurs-ID und Link hier und nicht am Fach.

def fach_quellen(fach: dict) -> list[dict]:
    """Alle Quellen-Bindungen eines Fachs, garantiert als Liste.

    Fällt auf den alten Einzel-Quellen-Stand zurück, damit Aufrufer nicht
    selbst prüfen müssen, ob das Fach schon migriert wurde.
    """
    qs = fach.get("quellen")
    if isinstance(qs, list) and qs:
        return [q for q in qs if isinstance(q, dict) and q.get("quelle")]
    quelle = fach.get("quelle") or "ilias"
    bindung = {"quelle": str(quelle)}
    if fach.get("link"):
        bindung["link"] = fach["link"]
    if isinstance(fach.get("felder"), dict) and fach["felder"]:
        bindung["felder"] = dict(fach["felder"])
    if str(fach.get("id", "")).lstrip("-").isdigit():
        bindung["kurs_id"] = int(fach["id"])
    return [bindung]


def quelle_bindung(fach: dict, quelle: str) -> dict | None:
    """Die Bindung eines Fachs an genau eine Quelle, sonst None."""
    for q in fach_quellen(fach):
        if q.get("quelle") == quelle:
            return q
    return None


def fuer_quelle(fach: dict, quelle) -> dict | None:
    """Die Sicht, die ein Quellen-Plugin von einem Fach bekommt.

    ``quelle`` ist entweder eine Quellen-Kennung (dann die erste Bindung an
    diese Quelle) oder direkt eine Bindung. Der zweite Fall ist der wichtige:
    dieselbe Quelle kann zweimal an einem Fach hängen – zwei ILIAS-Kurse, ein
    ILIAS-Kurs und ein Nextcloud-Share – und dann ist erst die Bindung das
    Eindeutige, nicht der Name.

    Plugins arbeiten seit jeher mit ``fach["id"]`` (die Kurs-ID),
    ``fach["link"]`` und ``fach["regeln"]`` (die Sortierregeln). Statt jedem
    Plugin beizubringen, dass es im neuen Schema in einer Liste suchen muss,
    wird hier eine flache Kopie gebaut, die exakt so aussieht wie früher.

    Neu kommt ``dateiregeln`` dazu – Endungsauswahl und Stichwort-Ausschluss
    dieser Quelle. Sie stehen bewusst **nicht** in ``regeln``: dort wohnen die
    Sortierregeln, die `organize.Sorter` liest. Beides zu vermischen hieße,
    dass ein Stichwort-Ausschluss plötzlich als Zielordnerregel auftaucht.
    """
    bindung = quelle if isinstance(quelle, dict) else quelle_bindung(fach, quelle)
    if bindung is None:
        return None
    quelle = bindung.get("quelle")
    sicht = {k: v for k, v in fach.items() if k != "quellen"}
    sicht["quelle"] = quelle
    sicht["bindung"] = quelle_bindung_id(fach, bindung)
    # Die Fach-ID bleibt als `fach_id` erhalten, damit eine Kurslisten-Quelle
    # sie als Kurs-ID setzen kann (siehe _mit_kurs_id in quellen/__init__.py).
    if "id" in sicht:
        sicht["fach_id"] = sicht["id"]
        del sicht["id"]
    kurs_id = bindung.get("kurs_id")
    if kurs_id is not None:
        sicht["id"] = int(kurs_id)
        # Und zusätzlich unter dem eindeutigen Namen: `id` allein sagt nicht,
        # ob es die Fach- oder die Kurs-ID ist, und genau diese Verwechslung
        # hat schon einmal zwei Fächer denselben Cache-Schlüssel geben lassen.
        sicht["kurs_id"] = int(kurs_id)
    if bindung.get("link"):
        sicht["link"] = bindung["link"]
    else:
        sicht.pop("link", None)
    if isinstance(bindung.get("felder"), dict) and bindung["felder"]:
        sicht["felder"] = dict(bindung["felder"])
    else:
        sicht.pop("felder", None)
    sicht["dateiregeln"] = bindungs_regeln(bindung)
    return sicht


def bindungs_regeln(bindung: dict) -> dict:
    """Die Datei-Regeln einer Quellen-Bindung, mit gesicherten Defaults.

    Der Default ist wichtig: `endungen` ist **absent**, wenn nichts gewählt
    wurde. Dann gilt das heutige Verhalten (SUPPORTED_EXTENSIONS), nicht
    "nichts". Nur eine ausdrücklich leere Liste bedeutet "keine Dateien".
    """
    regeln = bindung.get("regeln")
    if not isinstance(regeln, dict):
        return {}
    r: dict = {}
    endungen = regeln.get("endungen")
    if isinstance(endungen, list):
        r["endungen"] = normalisiere_endungen(endungen)
    stichworte = regeln.get("ausschluss_stichworte")
    if isinstance(stichworte, list):
        r["ausschluss_stichworte"] = normalisiere_stichworte(stichworte)
    include_stichworte = regeln.get("include_stichworte")
    if isinstance(include_stichworte, bool):
        r["include_stichworte"] = include_stichworte
    return r


def gruppiere_nach_quelle(faecher: list[dict]) -> dict[str, list[dict]]:
    """Fächer je Quelle gruppieren – die eine Stelle, die es dafür gibt.

    Schlüssel ist die Quellen-Kennung, Werte sind die Plugin-Sichten aus
    `fuer_quelle`. Wer keine Bindung zu einer Quelle hat, taucht dort nicht
    auf (und wird vom Aufrufer als Fehler gemeldet, nicht still ignoriert).
    """
    gruppen: dict[str, list[dict]] = {}
    for fach in faecher or []:
        for bindung in fach_quellen(fach):
            quelle = str(bindung.get("quelle"))
            sicht = fuer_quelle(fach, bindung)
            if sicht is not None:
                gruppen.setdefault(quelle, []).append(sicht)
    return gruppen


def faecher_mit_quelle(faecher: list[dict], quelle: str) -> list[dict]:
    """Die Fächer, die an **diese** Quelle gebunden sind – als Fach-Dicts.

    Das Gegenstück zu `gruppiere_nach_quelle`, das Sichten liefert. Nötig, wo
    nicht das Plugin arbeiten soll, sondern das Endungen-Caching: dessen
    Schlüssel wird aus Fach **und** Bindung gebaut, und aus einer Sicht allein
    käme ein anderer heraus – die App fände ihren eigenen Eintrag nicht wieder.
    """
    gesucht = str(quelle or "")
    return [f for f in faecher or []
            if any(str(b.get("quelle") or "") == gesucht
                   for b in fach_quellen(f))]


def fach_abgaben(fach: dict) -> list[dict]:
    """Eigenständige Abgabe-Bindungen eines Fachs.

    Eine Abgabe ist absichtlich keine Download-Quelle. Beide können zufällig
    ILIAS sein, müssen es aber nicht: die Bindung speichert daher das
    Abgabe-Plugin und dessen Kurs/Link/Felder separat in ``fach["abgaben"]``.
    Altbestände mit dem früheren ``abgabe: true`` an einer Quelle bleiben bis
    zur nächsten Migration lesbar.
    """
    ziele = fach.get("abgaben")
    if isinstance(ziele, list):
        return [z for z in ziele if isinstance(z, dict) and z.get("abgabe")]
    alt = next((q for q in fach_quellen(fach) if q.get("abgabe")), None)
    if not alt:
        return []
    ziel = {"abgabe": str(alt.get("quelle") or "ilias"), "id": "0"}
    for key in ("kurs_id", "link", "felder"):
        if alt.get(key) is not None:
            ziel[key] = deepcopy(alt[key])
    return [ziel]


def abgabe_bindung_id(fach: dict, bindung: dict) -> str:
    for i, ziel in enumerate(fach_abgaben(fach)):
        if ziel is bindung:
            roh = ziel.get("id")
            return str(roh) if roh is not None and str(roh) else str(i)
    return "0"


def abgabe_bindung_via_id(fach: dict, kennung) -> dict | None:
    if kennung is None or kennung == "":
        return None
    return next((z for z in fach_abgaben(fach)
                 if abgabe_bindung_id(fach, z) == str(kennung)), None)


def _naechste_abgabe_id(fach: dict) -> str:
    werte = []
    for i, ziel in enumerate(fach_abgaben(fach)):
        try:
            werte.append(int(str(ziel.get("id", i))))
        except (TypeError, ValueError):
            continue
    return str(max(werte, default=-1) + 1)


def abgabe_moeglichkeit_key(fach: dict, daten: dict) -> str:
    """Der Schlüssel einer Abgabe-Möglichlichkeit – ihre *Identität*.

    Zwei Fälle, und beide brauchen einen, der nicht die laufende Nummer ist:

    * Über eine Material-Quelle: ``ilias:0`` = ILIAS über die Quellen-Bindung
      mit Kennung 0. Der Schlüssel überlebt ein Umsortieren der Quellen und
      ein Umnummerieren der Abgabe-Orte.
    * Eigenständig (SVN, Jupyter, Mail): einfach der Name der Plattform.

    Nur mit diesem Schlüssel lässt sich verhindern, dass zweimaliges Auswählen
    derselben Möglichkeit zwei Einträge anlegt – das war die Ursache dafür, dass
    die Schnellauswahl beim zweiten Klick ein zweites ILIAS bekam.
    """
    abgabe = str(daten.get("abgabe") or "")
    quelle_bindung = daten.get("quelle_bindung")
    if quelle_bindung is not None:
        return f"{abgabe}:{quelle_bindung}"
    return abgabe


def abgabe_moeglichkeit_via_key(fach: dict, key: str) -> dict | None:
    """Der Abgabe-Ort mit diesem Schlüssel – oder None."""
    for ziel in fach_abgaben(fach):
        if abgabe_moeglichkeit_key(fach, ziel) == key:
            return ziel
    return None


def add_abgabe_bindung(fach: dict, abgabe: str, daten: dict | None = None) -> dict:
    """Trägt einen Abgabe-Ort ein – **idempotent**.

    Ein Abgabe-Ort ist eine *Möglichkeit*, die das Fach benutzt, und nicht
    ein Eintrag in einer Liste: dieselbe Möglichkeit ein zweites Mal zu wählen
    darf nichts ändern und vor allem nichts hinzufügen. Deshalb wird zuerst
    nach dem Schlüssel gesucht und nur ohne Treffer neu angelegt.

    Bei ILIAS ist der Kurs **nicht frei wählbar**: es ist immer der Kurs, von
    dem das Fach seine Materialien lädt. Deshalb überschreibt eine vorhandene
    ILIAS-Quellenbindung hier die übergebene Kurs-ID. Zwei ILIAS-Kurse an einem
    Fach wären ein Widerspruch, den man nur durch Verwechslung bekommt.

    Nur bei *genau einer* ILIAS-Quelle wird erzwungen: Altbestände können
    noch zwei haben, und da bleibt die ausdrücklich gewählte Kennung die
    Wahrheit.
    """
    daten = dict(daten or {})
    daten["abgabe"] = str(abgabe)
    if str(abgabe) == "ilias":
        ilias = [q for q in fach_quellen(fach) if q.get("quelle") == "ilias"]
        if len(ilias) == 1:
            kurs = _kurs_id(ilias[0])
            if kurs is not None:
                daten["kurs_id"] = kurs
    vorhanden = abgabe_moeglichkeit_via_key(fach, abgabe_moeglichkeit_key(fach, daten))
    if vorhanden is None and daten.get("quelle_bindung"):
        # Altbestand ohne Herkunft: derselbe Abgabe-Ort, nur noch nicht als
        # Möglichkeit erkannt. Er wird übernommen statt daneben anzulegen –
        # zwei Zeilen für ein und dasselbe Ziel sind der Fehler, den es hier
        # gerade zu verhindern gilt.
        for ziel in fach_abgaben(fach):
            if ziel.get("abgabe") == str(abgabe) and not ziel.get("quelle_bindung"):
                vorhanden = ziel
                break
        if vorhanden is not None:
            vorhanden.update({k: v for k, v in daten.items() if k != "abgabe"})
            return vorhanden
    if vorhanden is not None:
        # Nur ausfüllen, was fehlt: ein bestehender Eintrag behält seine Werte
        # und seine `aktiv`-Markierung.
        for schluessel, wert in daten.items():
            vorhanden.setdefault(schluessel, wert)
        return vorhanden
    ziele = fach_abgaben(fach)
    ziel = {"id": _naechste_abgabe_id(fach)}
    ziel.update(daten)
    ziele.append(ziel)
    fach["abgaben"] = ziele
    return ziel


def kurs_id_aus_ilias_quelle(fach: dict) -> int | None:
    """Die Kurs-ID der ILIAS-Material-Quelle – oder None."""
    bindung = quelle_bindung(fach, "ilias")
    return _kurs_id(bindung) if bindung else None


def _kurs_id(bindung: dict | None) -> int | None:
    """Die brauchbare Kurs-ID einer Bindung, sonst None.

    Nicht `int()` auf Verdacht: `kurs_id` kann in alten Konfigurationen ein
    String sein, und eine Zahl aus Buchstaben zu erzwingen würde genau die
    Kurse erfinden, die wir vermeiden wollen.
    """
    if not bindung:
        return None
    kurs = bindung.get("kurs_id")
    if kurs is None or not str(kurs).lstrip("-").isdigit():
        return None
    return int(kurs)


def gleiche_ilias_abgabe_aus_quelle(fach: dict) -> bool:
    """Hängt ILIAS-Abgabe-Orte an einen gewechselten Quellkurs an.

    Wird die ILIAS-Quelle entfernt und mit einem anderen Kurs neu angelegt,
    würde der Abgabe-Ort sonst auf einen Kurs zeigen, aus dem gar nichts mehr
    geladen wird. Also: nach jedem Wechsel der Quell-Kurs-ID nachziehen.
    """
    kurs = kurs_id_aus_ilias_quelle(fach)
    if kurs is None:
        return False
    geaendert = False
    for ziel in fach_abgaben(fach):
        if str(ziel.get("abgabe")) == "ilias" and ziel.get("kurs_id") != kurs:
            ziel["kurs_id"] = kurs
            geaendert = True
    return geaendert


def abgabe_quelle(fach: dict) -> str | None:
    """Kompatibilitätsname: Kennung der ausgewählten Abgabe-Bindung."""
    # Lesen alter, noch nicht migrierter Konfigurationen weiterhin korrekt:
    # dort war die Kennung die der Quellen-Bindung.
    if not isinstance(fach.get("abgaben"), list):
        for q in fach_quellen(fach):
            if q.get("abgabe"):
                return quelle_bindung_id(fach, q)
    ziel = abgabe_bindung(fach)
    return abgabe_bindung_id(fach, ziel) if ziel else None


def abgabe_bindung(fach: dict) -> dict | None:
    """Der aktive, von Download-Quellen unabhängige Abgabe-Ort."""
    if not isinstance(fach.get("abgaben"), list):
        return next((q for q in fach_quellen(fach) if q.get("abgabe")), None)
    ziele = fach_abgaben(fach)
    return next((z for z in ziele if z.get("aktiv")), ziele[0] if ziele else None)


def abgabe_aus(fach: dict) -> bool:
    """Hat der Nutzer für dieses Fach ausdrücklich „kein Abgabe-Ort" gewählt?

    Ohne diese Merkung ist „keine Bindung markiert" zweideutig: einmal, weil
    noch nichts eingestellt wurde, und einmal, weil der Nutzer es so wollte.
    Nur im zweiten Fall darf die Vervollständigung (siehe
    `run._abgabe_orte_vervollstaendigen`) die Wahl nicht rückgängig machen.
    """
    return bool(fach.get("abgabe_aus"))


def set_abgabe_aus(fach: dict, wert: bool) -> None:
    """Merkt (oder verwirft) die ausdrückliche Entscheidung „kein Abgabe-Ort"."""
    if wert:
        fach["abgabe_aus"] = True
    else:
        fach.pop("abgabe_aus", None)


def abgabe_ziel_verwaist(fach: dict) -> dict | None:
    """Der aktive Abgabe-Ort, an dem keine Quelle mehr hängt.

    Ein quellengebundener Abgabe-Ort ist nur so lange gültig, wie die Quelle
    existiert, über die er läuft. Fällt sie weg (Quelle entfernt, umgehängt),
    zeigt der Abgabe-Reiter noch auf ein Ziel, zu dem es keine Anmeldung und
    keine Datei mehr gibt – der Upload scheitert dann erst, wenn ihn jemand
    wirklich braucht.
    """
    aktiv = abgabe_bindung(fach)
    if aktiv is None:
        return None
    kennung = aktiv.get("quelle_bindung")
    if not kennung or quelle_bindung_via_id(fach, kennung) is not None:
        return None
    return aktiv


def abgabe_aus_pflegen(fach: dict) -> bool:
    """Schaltet auf „kein Abgabe-Ort", wenn das Ziel nicht mehr existiert.

    Bewusst *kein* Rückfall auf einen anderen Ort: der Nutzer hat den gewählten
    Ort entfernt, und ein stiller Wechsel auf einen anderen würde Dateien
    hochladen, von denen er es nicht weiß. Lieber sichtbar „kein Abgabe-Ort" –
    der Abgabe-Reiter erklärt das von selbst.
    """
    # Steht es schon auf „kein Abgabe-Ort", hat sich hier nichts geändert –
    # sonst würde jeder Aufruf eine Änderung melden, die keine ist.
    if fach.get("abgabe_aus"):
        return False
    if abgabe_ziel_verwaist(fach) is None:
        return False
    set_abgabe_aus(fach, True)
    return True


def quelle_bindung_id(fach: dict, bindung: dict) -> str:
    """Stabile Kennung einer Bindung innerhalb des Fachs.

    Die Kennung ist das, was config.json speichert und was die App im
    Abgabe-Reiter auswählt – sie darf sich deshalb beim Umsortieren **nicht**
    ändern. Deshalb bekommen Bindungen beim Anlegen ein eigenes ``id``;
    nur Altbestände ohne ``id`` fallen auf ihre Position zurück.

    Ohne dieses ``id`` hieße eine Bindung nach dem Umsortieren plötzlich etwas
    anderes: die Oberfläche würde beim nächsten Klick auf einen Abgabe-Chip den
    Nachbarn markieren.
    """
    for i, q in enumerate(fach_quellen(fach)):
        if q is bindung:
            stored = q.get("id")
            if stored is not None and str(stored) != "":
                return str(stored)
            return str(i)
    return "0"


def _naechste_bindung_id(fach: dict) -> str:
    """Freie Kennung für eine neue Bindung: die höchste vergebene + 1.

    Nicht die Anzahl der Bindungen – sonst würde ein Löschen und wieder
    Anlegen dieselbe Kennung doppelt vergeben. Bindungen ohne eigenes ``id``
    zählen über ihre Position mit, sonst bekäme eine neue Bindung in einem
    Altbestand eine Kennung, die schon vergeben ist.
    """
    hoechste = -1
    for i, q in enumerate(fach_quellen(fach)):
        roh = q.get("id")
        wert = i if roh is None or str(roh) == "" else roh
        try:
            hoechste = max(hoechste, int(str(wert)))
        except ValueError:
            continue
    return str(hoechste + 1)


def quelle_bindung_via_id(fach: dict, kennung) -> dict | None:
    """Die Bindung mit dieser Kennung – oder None.

    Die Gegenrichtung zu `quelle_bindung_id`: was die App speichert und
    zurückschickt, ist die Kennung, nicht der Quellenname.
    """
    if kennung is None or kennung == "":
        return None
    for q in fach_quellen(fach):
        if quelle_bindung_id(fach, q) == str(kennung):
            return q
    return None


def add_quelle_bindung(fach: dict, quelle: str, daten: dict | None = None) -> dict:
    """Hängt eine **weitere** Bindung derselben Quelle an (nicht: ersetzt).

    `set_quelle_bindung` aktualisiert die bestehende – das ist richtig für
    Kurs-ID oder Regeln. Wer aber zwei Webseiten oder zwei SVN-Repositories am
    selben Fach will, braucht dafür eine zweite Bindung, und genau dafür ist
    diese Funktion da.

    **Ausnahme ILIAS:** davon darf es nur eine geben. Der Abgabe-Ort ist immer
    der Kurs, aus dem geladen wird; zwei ILIAS-Kurse an einem Fach erzeugten
    genau die Frage, die wir vermeiden wollen – welcher von beiden ist jetzt
    der Abgabe-Kurs? Kurs-ID und Regeln der vorhandenen ILIAS-Bindung werden
    über `set_quelle_bindung` geändert, nicht über einen zweiten Eintrag.
    """
    bindungen = fach_quellen(fach)
    if str(quelle) == "ilias" and quelle_bindung(fach, "ilias") is not None:
        raise ValueError(
            "An ein Fach kann nur eine ILIAS-Quelle gehängt werden. "
            "Kurs-ID und Datei-Regeln der vorhandenen ILIAS-Quelle bitte dort "
            "ändern, wo sie steht – oder sie erst entfernen.")
    neue = {"quelle": str(quelle), "id": _naechste_bindung_id(fach)}
    neue.update(daten or {})
    bindungen.append(neue)
    fach["quellen"] = bindungen
    if neue.get("abgabe"):
        for q in bindungen:
            if q is not neue:
                q.pop("abgabe", None)
    return neue


def set_quelle_bindung(fach: dict, quelle: str, daten: dict | None = None) -> dict:
    """Legt eine Quellen-Bindung an oder aktualisiert sie (Merge).

    Bestehende Felder bleiben erhalten, solange ``daten`` sie nicht ausdrücklich
    überschreibt – so verliert ein Aufruf, der nur ``abgabe`` setzt, nicht
    zufällig die Dateiendungen.
    """
    bindungen = fach_quellen(fach)
    vorhanden = quelle_bindung(fach, quelle)
    if vorhanden is None:
        vorhanden = {"quelle": str(quelle), "id": _naechste_bindung_id(fach)}
        bindungen.append(vorhanden)
        fach["quellen"] = bindungen
    for schluessel, wert in (daten or {}).items():
        vorhanden[schluessel] = wert
    # "abgabe" gehört an genau eine Bindung: eine andere hat sie gesetzt,
    # wird sie hier eingeschaltet.
    if daten and daten.get("abgabe"):
        for q in bindungen:
            if q is not vorhanden:
                q.pop("abgabe", None)
    return vorhanden


def entferne_quelle_bindung(fach: dict, quelle: str) -> bool:
    """Nimmt eine Quelle vom Fach. Die letzte Bindung bleibt bestehen –
    ein Fach ohne Quelle könnte nicht mehr syncen."""
    bindungen = fach_quellen(fach)
    if len(bindungen) <= 1:
        return False
    rest = [q for q in bindungen if q.get("quelle") != quelle]
    if len(rest) == len(bindungen):
        return False
    fach["quellen"] = rest
    return True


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
             link: str | None = None, felder: dict | None = None,
             pfad: str | None = None) -> tuple[dict, bool]:
    """Legt ein Fach an oder aktualisiert es.

    ``felder`` sind quellenspezifische Zusatzfelder (siehe QUELLE["felder"]
    in iliascore/quellen/). Sie werden unter "felder" am Fach gespeichert –
    Quellen, die keine kennen, bekommen schlicht keinen Eintrag.

    ``pfad`` ist der eigene Zielordner beim Anlegen. Er wird hier nur
    eingetragen, nie umgezogen: ein frisches Fach hat noch keinen Ordner, und
    das Verschieben bleibt ``run.py fach set-pfad`` vorbehalten. ``None``
    lässt einen bestehenden Pfad unangetastet, ein leerer String entfernt ihn.
    """
    existing = find_fach(cfg, fach_id=fach_id)
    if existing:
        existing["name"] = name
        if link is not None:
            existing["link"] = link
        if felder is not None:
            existing["felder"] = dict(felder)
        existing["quelle"] = quelle
        # Bestehende Zusatzquellen bleiben erhalten – ein erneutes `fach add`
        # auf denselben Kurs darf sie nicht stillschweigend löschen.
        set_quelle_bindung(existing, quelle, {
            **({"link": link} if link else {}),
            **({"kurs_id": int(fach_id)} if str(fach_id).lstrip("-").isdigit() else {}),
            **({"felder": dict(felder)} if felder is not None else {}),
        })
        if pfad is not None:
            set_pfad(cfg, existing, pfad)
        return existing, False
    fach = {
        "id": int(fach_id),
        "name": name,
        "quelle": quelle,
        "plan": {},
        "regeln": deepcopy(DEFAULT_REGELN),
        "ziel": deepcopy(DEFAULT_ZIEL),
        "extraktion": deepcopy(DEFAULT_EXTRAKTION),
        # Beim Anlegen wird keine Abgabe gewählt: die Liste ist leer, aber
        # da. Der Schlüssel unterscheidet damit auch Altbestand (ohne Schlüssel,
        # wird migriert) von „frisch angelegt, noch nichts gewählt" – sonst
        # füllt die Vervollständigung beim nächsten Fach-Befehl ILIAS nach,
        # obwohl niemand es gewählt hat.
        "abgaben": [],
    }
    bindung = {"quelle": str(quelle), "id": "0"}
    if link:
        bindung["link"] = link
        fach["link"] = link
    if felder:
        bindung["felder"] = dict(felder)
        fach["felder"] = dict(felder)
    if str(fach_id).lstrip("-").isdigit():
        bindung["kurs_id"] = int(fach_id)
    fach["quellen"] = [bindung]
    if pfad:
        fach["pfad"] = os.path.expanduser(pfad.strip())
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
    # RESERVIERTE_ORDNER werden NIE ersetzt, nur erweitert: set_regeln meldet
    # ggf. zusätzliche Sperren, aber "Folien/Uebungen/Sonstiges/…" müssen
    # immer davor geschützt sein – sonst wandert eine Regel mitten in den
    # Sortierbaum des Syncs (Bug 39).
    gesperrt = {r.casefold() for r in RESERVIERTE_ORDNER}
    if reservierte:
        gesperrt.update(r.casefold() for r in reservierte)
    gut: list[dict] = []
    gesehen: set[str] = set()
    for eintrag in eigene:
        if isinstance(eintrag, dict):
            roh_name = eintrag.get("ordner")
            roh_woerter = eintrag.get("stichworte")
        else:
            continue
        name = str(roh_name or "").strip()
        if not name or name.startswith(".") or not isinstance(roh_woerter, list):
            continue
        name = org_sanitize(name).rstrip(". ")
        # Punkt-Namen sind nach dem Sanitizing nicht mehr sinnvoll: "..",
        # versteckte Ordner oder eine erkennbar misslingende Eingabe.
        if not name or name.startswith(".") or name.casefold() in gesperrt:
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

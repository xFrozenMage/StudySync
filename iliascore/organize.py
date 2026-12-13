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
from typing import NamedTuple

from . import classify
from . import versions
from . import weekdetect

SONSTIGES = "Sonstiges"
SORTIER_ORDNER = {"Folien", "Uebungen", SONSTIGES, "Altklausuren & Pruefungsmaterial"}


def sanitize(name: str) -> str:
    """Konsistent mit run.py - damit Fachname und Download-Ordner matchen."""
    s = re.sub(r'[\\/:*?"<>|]', "_", name).strip()
    # Punkt-Namen (".", "..", "…") dürfen nicht durch: über sie verlässt
    # der Fachordner den Download-Root (course_dir baut daraus echte Pfade).
    if not s or set(s) == {"."}:
        return "kurs"
    return s


def ist_fachordner(ordner: Path, fach: dict) -> bool:
    """Liegt in `ordner` schon das Ordnergerüst eines Faches?

    Verlangt werden *beide* Sortierordner des Faches. Ein einzelner Ordner
    namens „Uebungen“ ist kein Beweis – auf einem Desktop oder in „Dokumente“
    kann so einer zufällig liegen, und dann würde der ganze Desktop für den
    Fachordner gehalten und `Folien/` landete direkt daneben. Umgekehrt hat ein
    echter Fachordner immer beide, weil der Sorter sie anlegt.

    Nur als Rückwärtskompatibilität wichtig: In älteren Ständen war der selbst
    gewählte Pfad **selbst** der Fachordner. Wer einen solchen Pfad noch
    eingetragen hat, darf nicht plötzlich eine Ebene tiefer landen.
    """
    if not ordner.is_dir():
        return False
    art = build_kind(fach)
    try:
        vorhanden = {e.name for e in ordner.iterdir() if e.is_dir()}
    except OSError:
        return False
    return art["folie"] in vorhanden and art["uebung"] in vorhanden


def gleicher_zielpfad(erst: Path, zweit: Path) -> bool:
    return str(erst.resolve()).casefold() == str(zweit.resolve()).casefold()


def course_dir(target_root: Path, fach: dict) -> Path:
    """Wurzel eines Faches: der Ordner, in den `Folien/`, `Uebungen/` und
    `Sonstiges/` hineingehen.

    * Ohne `fach['pfad']`: `target_root/<Fachname>`.
    * Mit `fach['pfad']`: `<pfad>/<Fachname>` – der gewählte Ordner ist der
      übergeordnete. Wer „Desktop“ wählt, bekommt `Desktop/Mathe II/`, und der
      Desktop bleibt benutzbar. Vorher wäre `Folien/` direkt auf dem Desktop
      gelandet, was nichts anderes ist als eine Zumutung.
    * Ausnahme: enthält `fach['pfad']` bereits ein Fachordner-Gerüst, gilt er
      selbst als Fachordner (Bestand aus älteren Ständen, siehe
      `ist_fachordner`).
    """
    name = sanitize(fach.get("name", ""))
    pfad = fach.get("pfad")
    if not pfad:
        return target_root / name
    ordner = Path(pfad)
    if ist_fachordner(ordner, fach):
        return ordner
    return ordner / name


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
        if week is not None:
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
    for p in sorted(cdir.iterdir()):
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
    return verschiebe_datei(src, dst)[0]


def verschiebe_datei(src: Path, dst: Path) -> tuple[str, Path]:
    """Liefert das tatsächliche Ziel auch bei einem Namenskonflikt."""
    try:
        # src und dst sind DIESELBE Datei (gleicher Pfad, oder nur andere
        # Groß-/Kleinschreibung auf dem case-insensitiven macOS-Dateisystem) –
        # dann gibt es nichts zu tun und vor allem nichts zu löschen: os.unlink
        # würde die einzige Kopie physisch entfernen.
        if src.samefile(dst):
            return "skip", dst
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
                    return "fehler", dst
                return "skip", dst
        stem, suffix = dst.stem, dst.suffix
        n = 1
        while True:
            cand = dst.with_name(f"{stem} ({n}){suffix}")
            if not cand.exists():
                dst = cand
                break
            n += 1
    # Der Schreibbereich darf nicht mit einem Traceback enden: shutil.copy2
    # und os.unlink werfen bei (vollen) Platten, Berechtigungen oder
    # zwischenzeitlich verschwundenen Dateien OSError. Dann bekommt der
    # Aufrufer einen geordneten "fehler"-Status statt einer Absturzspur.
    try:
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(src, dst)
        if dst.exists() and dst.stat().st_size == src.stat().st_size:
            os.unlink(src)
            return "ok", dst
    except OSError as e:
        return f"fehler: {e}", dst
    return "fehler", dst

# --- Zielordner eines Faches verschieben ------------------------------------
#
# Wer den Speicherort eines Faches ändert, will die Dateien mitnehmen – sonst
# lädt die App als Nächstes alles noch einmal in den neuen Ordner und der alte
# steht als Kopie herum. Die Reihenfolge ist bewusst umgekehrt wie beim
# Umbenennen: hier wird der Ordner **nicht** gerenommt, wenn ein eigener Pfad
# gesetzt ist, weil es genau das ist, was der Aufrufer auslöst.


def haenge_symlinks_um(neu_wurzel: Path, alt_wurzel: Path) -> int:
    """Hängt absolute Symlinks, die in den alten Ordner zeigen, auf den neuen um.

    Der Übersichtsordner der Altklausuren besteht aus Symlinks, die mit
    `resolve()` auf absolute Pfade zeigen. Nach einem Verschiebevorgang zeigten
    die alle ins Leere – der Ordner sähe aus wie gefüllt, wäre aber tot.
    Relative Links wären von einem Verschieben nicht betroffen, wären aber
    bei einem von Hand verschobenen Fach genauso tot. Deshalb werden hier
    nur die absoluten Links auf den neuen Stand gebracht.

    Öffentlich, weil zwei Aufrufer dasselbe brauchen: `verschiebe_fach_ordner`
    (Speicherort gewechselt) und das Umbenennen eines Faches, wo der Ordner
    über `Path.rename` wandert.

    Gibt zurück, wie viele Links umgehängt wurden.
    """
    if not alt_wurzel.is_absolute() or not neu_wurzel.is_absolute():
        return 0
    # Alle drei Seiten vor dem Vergleich auflösen: die Wurzeln UND das Ziel des
    # Links. Nur die Wurzeln aufzulösen genügt nicht – auf macOS ist `/var` ein
    # Link auf `/private/var`, und jeder Temporary-Ordner liegt darunter. Ein
    # Link, der mit dem nicht aufgelösten Pfad angelegt wurde (`symlink_to("/var/…")`),
    # fiele dann durch den Vergleich und zeigte nachher ins Leere, ohne dass
    # jemand es merkte: der Übersichtsordner sähe weiterhin gefüllt aus.
    alt_text = str(alt_wurzel.resolve())
    neu_text = str(neu_wurzel.resolve())
    if neu_text.startswith(alt_text + os.sep):
        # Der neue Ort liegt im alten – das kann beim Verschieben nicht
        # passieren, aber ein unsinniges Ergebnis ist hier billig auszuschließen.
        return 0

    geaendert = 0
    for wurzel, ordner, dateien in os.walk(neu_wurzel, followlinks=False):
        for name in list(ordner) + list(dateien):
            pfad = Path(wurzel) / name
            if not pfad.is_symlink():
                continue
            try:
                ziel = os.readlink(pfad)
            except OSError:
                continue
            if not os.path.isabs(ziel):
                # Ein relativer Link bezieht sich auf seinen Nachbarn und wandert
                # mit dem Link selbst mit – ihn umzuhängen hieße, ihn zu zerstören.
                continue
            try:
                aufgeloest = str(Path(ziel).resolve())
            except OSError:
                continue
            if not aufgeloest.startswith(alt_text + os.sep):
                continue
            try:
                pfad.unlink()
                pfad.symlink_to(neu_text + aufgeloest[len(alt_text):])
                geaendert += 1
            except OSError:
                # Ein Link, der sich nicht ersetzen lässt, ist kein Grund,
                # den ganzen Vorgang abzubrechen – der Ordner steht ja.
                continue
    return geaendert


class Verschiebung(NamedTuple):
    """Was beim Verschieben mitgekommen ist.

    Beide Zahlen braucht der Aufrufer für die Ausgabe, und beide sind das
    Einzige, was nach dem Verschieben noch nicht von selbst stimmt: der
    Ordner ist zwar unten angekommen, aber der Besitzstand und die Links
    zeigen noch auf den alten Pfad.
    """

    besitz_verschoben: int = 0  # Dateien, deren Cache-Eintrag mitgewandert ist
    links_umgehaengt: int = 0  # Symlinks, die auf den neuen Ort zeigen


def verschiebe_fach_ordner(alt_dir: Path, neu_dir: Path) -> tuple[str, str, Verschiebung]:
    """Verschiebt den kompletten Ordner eines Faches an einen neuen Ort.

    Rückgabe ist `(status, meldung, umzug)`. Die Status:

    * `verschoben`  – der Ordner liegt jetzt am neuen Ort.
    * `nichts`      – am alten Ort gab es nichts zu verschieben.
    * `gleich`      – alter und neuer Ort sind derselbe.
    * `belegt`      – am Ziel liegt schon etwas. Nichts angefast.
    * `fehler`      – der Vorgang ist gescheitert; der alte Ordner steht
                      soweit möglich noch.

    Der Besitzstand wandert hier mit, nicht beim Aufrufer: er hängt an
    absoluten Pfaden, und vergisst ihn jemand, gelten die Dateien am neuen
    Ort als Nutzerdateien – kein Ersetzen beim Sync, und beim Entfernen des
    Faches bleiben sie als „nicht zuordenbar" liegen, statt mit wegzu gehen.
    Genau so ist es beim Umbenennen eines Faches lange gelaufen.

    Wichtig ist die Reihenfolge im Aufrufer: erst verschieben, dann die
    Konfiguration schreiben. Schlägt das Verschieben fehl, bleibt `fach.pfad`
    auf dem alten Wert, sonst lädt die App demnächst in einen leeren Ordner und
    der Nutzer wundert sich, wo die Dateien geblieben sind.
    """
    alt_dir = Path(alt_dir)
    neu_dir = Path(neu_dir)

    if alt_dir == neu_dir:
        return "gleich", f"Ziel ist bereits {neu_dir}.", Verschiebung()
    if not alt_dir.is_dir():
        return "nichts", (f"Unter {alt_dir} liegt noch kein Ordner – "
                         f"es gab nichts zu verschieben."), Verschiebung()

    if neu_dir.exists():
        if not neu_dir.is_dir():
            return "belegt", (
                f"Am Ziel {neu_dir} liegt bereits eine Datei. "
                f"Der Ordner {alt_dir.name} wurde nicht verschoben."
            ), Verschiebung()
        # Ein vorhandenes, leeres Verzeichnis ist kein Konflikt: der neue
        # Ordner soll ja genau dorthin. Damit `shutil.move` nicht an einem
        # bereits vorhandenen Ziel scheitert, wird es vorher entfernt – leer,
        # also geht nichts verloren.
        try:
            if any(neu_dir.iterdir()):
                return "belegt", (
                    f"Der Zielordner {neu_dir} ist nicht leer. "
                    f"Der Ordner {alt_dir.name} wurde nicht verschoben."
                ), Verschiebung()
            neu_dir.rmdir()
        except OSError as e:
            return "fehler", (f"Der leere Zielordner {neu_dir} ließ sich "
                              f"nicht entfernen ({e})."), Verschiebung()

    try:
        neu_dir.parent.mkdir(parents=True, exist_ok=True)
        # `shutil.move` statt `Path.rename`: der neue Ort kann auf einer
        # anderen Platte liegen, und `rename` scheitert dann mit
        # "Invalid cross-device link". `move` kopiert in dem Fall und
        # behält Symlinks bei.
        shutil.move(str(alt_dir), str(neu_dir))
    except OSError as e:
        return "fehler", (f"Der Ordner {alt_dir.name} konnte nicht verschoben "
                          f"werden ({e})."), Verschiebung()

    links = haenge_symlinks_um(neu_dir, alt_dir)
    besitz = versions.besitz_verschieben(alt_dir, neu_dir)
    return "verschoben", f"{alt_dir} → {neu_dir}", Verschiebung(besitz, links)

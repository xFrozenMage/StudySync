"""Welche Dateien in einem Fachordner stammen wirklich vom StudySync?

Wichtig ist der Hash-Cache `.datei_hashes.json`: Dort steht für jeden Zielpfad
der SHA-256 des Inhalts, den der Sync geladen hat. Er wird genau an den Stellen
gefüllt, an denen StudySync wirklich schreibt (`versions.registriere_bestand`)
– nicht dort, wo jemand anders etwas ablegt. Deshalb beantwortet nur er die
Frage „ist das meine Datei?“ zuverlässig; der Ordnername allein kann es nicht,
denn `Folien/` ist ein StudySync-Ordner und kann trotzdem eine Datei des
Nutzers enthalten.

Dieses Modul liest diesen Besitzstand und macht daraus eine Löschliste:

* `eigene_dateien()` liefert die Dateien im Fachordner, die StudySync
  nachweislich geschrieben hat – und nur die. Passt ein Hash nicht mehr (der
  Nutzer hat die Datei ersetzt), gilt sie als fremd und bleibt stehen.
* Drag&Drop-Dateien aus der App werden bewusst nicht registriert: die hat der
  Nutzer selbst geliefert, auch wenn der Sorter sie später in `Folien/`
  einsortiert.

Symlinks (der Übersichtsordner der Altklausuren) stehen im Cache mit dem
Präfix `symlink:` statt eines Hashes. Sie werden nie aufgelöst – ein `stat`
oder `open` auf einem Symlink sähe die Zieldatei an, und die würde dann
doppelt gelöscht.
"""

from __future__ import annotations

import os
from pathlib import Path

from . import organize
from . import versions

SYMLINK_MARKE = versions.SYMLINK_MARKE

# Bestandsordner der Altklausuren. Steht hier fest, weil er der einzige
# StudySync-Ordner ohne Gegenstück in `ziel` ist – umbenennen kann der Nutzer
# nur die beiden Sortierordner.
_ALTKLAUSUREN_ORDNER = "Altklausuren & Pruefungsmaterial"


def studysync_ordner(fach: dict) -> list[str]:
    """Die festen StudySync-Ordner dieses Faches, ohne den Fachordner selbst.

    Spiegelbild von `Fach.sortierOrdner` in der App. Beide Seiten müssen
    dasselbe meinen, sonst bleibt beim Entfernen ein StudySync-Ordner stehen.
    """
    art = organize.build_kind(fach)
    namen = [organize.SONSTIGES, _ALTKLAUSUREN_ORDNER, art["folie"], art["uebung"]]
    eigene = (fach.get("regeln") or {}).get("eigene") or []
    if isinstance(eigene, list):
        for eintrag in eigene:
            if isinstance(eintrag, dict):
                roh = str(eintrag.get("ordner") or "").strip()
                if not roh:
                    continue
                # Derselbe Bereinigungspfad wie bei der Zielordnerbildung
                # (organize.eigener_ordner): ".strip('. ')", Traversal- und
                # Trennzeichen-Neutralisierung. Vorher stand hier nur .strip(),
                # und ein Name wie "Tutorium." wurde vom Manifest anders
                # gelesen als vom Sortierer – die Datei blieb beim Entfernen
                # des Faches als vermeintliche Nutzerdatei stehen (Bug 42).
                namen.append(organize.eigener_ordner(roh))

    gesehen: set[str] = set()
    raus: list[str] = []
    for name in namen:
        if not name or name in gesehen:
            continue
        gesehen.add(name)
        raus.append(name)
    return raus


def eigene_dateien(fach: dict, cdir: Path, cache=None) -> tuple[list[dict], int]:
    """Was StudySync im Fachordner `cdir` nachweislich geschrieben hat.

    Rückgabe `(liste, unbekannt)`:

    * `liste` – Einträge mit `rel` (relativ zum Fachordner), absolutem `pfad`,
      `sha256` und `groesse`, bzw. `symlink: true` ohne Hash.
    * `unbekannt` – Anzahl Dateien in den StudySync-Ordnern, die NICHT
      nachweislich von StudySync stammen. Die sind entweder vom Nutzer (dann
      bleiben sie zu Recht stehen) oder Altbestand von vor diesem Manifest
      (dann ist die Löschung unvollständig, und das gehört gesagt, bevor sich
      jemand wundert). Diese Zahl wird deshalb bewusst mitgeliefert und nicht
      stillschweigend geschluckt.
    """
    cache = cache if cache is not None else versions.holen()
    cdir = Path(cdir)
    if not cdir.is_dir():
        return [], 0

    kandidaten: list[Path] = []
    for name in studysync_ordner(fach):
        ordner = cdir / name
        if not ordner.is_dir():
            continue
        for eintrag in sorted(ordner.rglob("*")):
            # Punktdateien gehören dem System (.DS_Store) und nie dem Sync.
            if eintrag.name.startswith("."):
                continue
            if eintrag.is_symlink() or eintrag.is_file():
                kandidaten.append(eintrag)

    # Der Cache kennt nur absolute Pfade; alte Einträge können relativ sein.
    besitz: dict[Path, str] = {}
    for schluessel in cache.schluessel():
        p = Path(schluessel)
        if not p.is_absolute() and not p.exists():
            p = Path.cwd() / p
        besitz[p] = cache.hole(schluessel) or ""

    liste: list[dict] = []
    unbekannt = 0
    for pfad in kandidaten:
        eintrag = besitz.get(pfad)
        if eintrag is None:
            unbekannt += 1
            continue
        if eintrag.startswith(SYMLINK_MARKE):
            # Kein Hash prüfen: es gibt keinen, und die Zieldatei steht
            # ohnehin an anderer Stelle in der Liste.
            if not pfad.is_symlink() or versions.bestand_hash(pfad) != eintrag:
                unbekannt += 1
                continue
            liste.append({
                "linkziel": os.readlink(pfad),
                "rel": pfad.relative_to(cdir).as_posix(),
                "pfad": str(pfad),
                "symlink": True,
                "groesse": 0,
            })
            continue
        try:
            passt = bool(eintrag) and versions.datei_sha256(pfad) == eintrag
            groesse = pfad.stat().st_size if passt else 0
        except OSError:
            passt = False
            groesse = 0
        if not passt:
            # Datei ist nicht mehr die, die StudySync geladen hat – vom Nutzer
            # ersetzt. Sie zu löschen wäre genau der Fehler, den der Hash
            # verhindern soll.
            unbekannt += 1
            continue
        liste.append({
            "rel": pfad.relative_to(cdir).as_posix(),
            "pfad": str(pfad),
            "sha256": eintrag,
            "groesse": groesse,
        })
    return liste, unbekannt


def verwerfe(cdir: Path, cache=None) -> int:
    """Entfernt die Cache-Einträge, die zu diesem Fachordner gehören.

    Läuft beim Entfernen eines Faches. Ohne das bliebe der Besitzstand zu
    Dateien stehen, die es nicht mehr gibt – und beim nächsten Sync hielte der
    Cache sie für eigenes Eigentum, das ersetzt werden darf.
    """
    cache = cache if cache is not None else versions.holen()
    praefix = str(Path(cdir)) + os.sep
    return cache.loesche_unter(praefix)

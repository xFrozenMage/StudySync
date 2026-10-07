"""Klassifizierung von Dateien anhand von Stichwortregeln.

Eingabe: Dateiname + aktueller ILIAS-Ordnerpfad und die Regeln eines Faches.
Ausgabe: Kategorie "folie", "uebung" oder "sonstiges" - bzw. ueber
entscheide() zusaetzlich ein selbst benannter Zielordner ("eigen").
"""
from __future__ import annotations

import re


def normalize(text: str) -> str:
    t = (text or "").lower()
    t = t.replace("ä", "ae").replace("ö", "oe").replace("ü", "ue").replace("ß", "ss")
    return re.sub(r"[^a-z0-9\s]", " ", t)


def matches_any(text: str, words: list[str]) -> bool:
    norm = normalize(text)
    for w in words or []:
        suche = normalize(w).strip()
        # Leere Suche (z. B. "---" normalisiert zu "") darf nicht alles
        # treffen – "" in norm ist in Python immer True (Bug 38).
        if suche and suche in norm:
            return True
    return False


def classify(text: str, regeln: dict) -> str:
    """Gibt "folie", "uebung" oder "sonstiges" zurück.

    Ausschluss gewinnt immer (-> sonstiges). Danach wird Übung vor Folie
    geprüft, damit z.B. "ueblatt" nicht als Folie landet.
    """
    if matches_any(text, regeln.get("ausschluss") or []):
        return "sonstiges"
    if matches_any(text, regeln.get("uebung") or []):
        return "uebung"
    if matches_any(text, regeln.get("folie") or []):
        return "folie"
    return "sonstiges"


ART_UEBUNG = "uebung"
ART_FOLIE = "folie"
ART_SONSTIGES = "sonstiges"
ART_EIGEN = "eigen"


def eigene_regeln(regeln: dict) -> list[dict]:
    """Die eigenen Ordnerregeln in nutzbarer Form.

    Robust gegen Handarbeit in config.json: falscher Typ, fehlende Schluessel
    und leere Eintraege werden uebersprungen statt die Klassifizierung
    abzubrechen.
    """
    roh = regeln.get("eigene")
    if not isinstance(roh, list):
        return []
    gut: list[dict] = []
    for eintrag in roh:
        if not isinstance(eintrag, dict):
            continue
        ordner = str(eintrag.get("ordner") or "").strip()
        woerter = eintrag.get("stichworte")
        if not ordner or not isinstance(woerter, list):
            continue
        sauber = [str(w).strip() for w in woerter if str(w or "").strip()]
        if not sauber:
            continue
        gut.append({"ordner": ordner, "stichworte": sauber})
    return gut


def entscheide(text: str, regeln: dict) -> tuple[str, str | None]:
    """Ziel einer Datei bestimmen: (art, ordnername).

    Reihenfolge - bewusst gewaehlt, weil eine eigene Ordnerregel den
    Sonderfall der Quelle beschreibt und deshalb nicht an den allgemeinen
    Stichworten haengenbleiben darf:

    1. Ausschluss  -> immer "sonstiges" (der Nutzer hat es ausgeschlossen)
    2. eigene Ordner, in Listenreihenfolge (der erste Treffer gewinnt)
    3. Uebung, dann Folie, dann Sonstiges (die klassische Kette)

    Bei art == "eigen" ist der zweite Wert der selbst gewaehlte Ordnername,
    sonst None. Der Name wird hier bewusst nicht entschaerft: die Bereinigung
    passiert einmalig beim Speichern (config.set_regeln) und noch einmal bei
    der Pfadbildung (organize.sanitize).
    """
    if matches_any(text, regeln.get("ausschluss") or []):
        return ART_SONSTIGES, None
    for regel in eigene_regeln(regeln):
        if matches_any(text, regel["stichworte"]):
            return ART_EIGEN, regel["ordner"]
    return classify(text, regeln), None
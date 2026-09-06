"""Klassifizierung von Dateien anhand von Stichwortregeln.

Eingabe: Dateiname + aktueller ILIAS-Ordnerpfad und die Regeln eines Faches.
Ausgabe: Kategorie "folie", "uebung" oder "sonstiges".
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
        if normalize(w).strip() in norm:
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
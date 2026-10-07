"""Wochennummer aus Dateiname bzw. ILIAS-Ordnerpfad ermitteln.

Signale (in dieser Reihenfolge):
  1.  "woche 3" / "Woche 03"
  2.  "KW 5" / "kw 07"
  3.  "ueblatt03" / "uebungsblatt_10"
  4.  "Blatt 4" / "Blatt 11-Aufgabe" / "Blatt04"
Falls der Text z.B. "Blatt 04 (Abgabe ...)" enthält, liefert der Ordnerpfad
die Woche - der Pfad wird daher mit in den Text gegeben.
"""
from __future__ import annotations

import re

PATTERNS = [
    re.compile(r"\b(?:woche|week)\s*0?(\d{1,2})(?![0-9])", re.IGNORECASE),
    re.compile(r"\bkw\s*0?(\d{1,2})(?![0-9])", re.IGNORECASE),
    re.compile(r"\buebungsblatt[_-]?0?(\d{1,2})(?![0-9])", re.IGNORECASE),
    re.compile(r"ueblatt[_-]?0?(\d{1,2})(?![0-9])", re.IGNORECASE),
    re.compile(r"blatt[\s_-]*0?(\d{1,2})(?![0-9])", re.IGNORECASE),
    re.compile(r"\b(?:exercise|sheet|assignment|aufgabe|solution|loesung|homework|hw|serie|lab|problem|praxis)[\s_-]*0?(\d{1,2})(?![0-9])", re.IGNORECASE),
]


def detect_week(text: str, custom_keywords: list[str] | None = None) -> int | None:
    """Ermittelt die Wochen-/Blattnummer aus dem Text.

    Prüft zuerst die Standard-Muster (deutsch & englisch) und anschließend
    dynamisch alle benutzerdefinierten Übungs-Stichworte aus den Fachregeln.
    """
    for pat in PATTERNS:
        m = pat.search(text or "")
        if m:
            week = int(m.group(1))
            # "0" ist kein Wochensignal – nur weiter zum nächsten Muster
            # statt die ganze Suche abzubrechen (Bug 45).
            if week > 0:
                return week

    # Dynamische Stichworte aus den Fachregeln (in der App konfigurierbar)
    if custom_keywords:
        for kw in custom_keywords:
            kw = (kw or "").strip()
            if not kw or len(kw) < 2:
                continue
            pat = re.compile(rf"\b{re.escape(kw)}[\s_-]*0?(\d{{1,2}})(?![0-9])", re.IGNORECASE)
            m = pat.search(text or "")
            if m:
                week = int(m.group(1))
                if week > 0:
                    return week

    return None
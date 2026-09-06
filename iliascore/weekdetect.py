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
    re.compile(r"\bwoche\s*0?(\d{1,2})(?![0-9])", re.IGNORECASE),
    re.compile(r"\bkw\s*0?(\d{1,2})(?![0-9])", re.IGNORECASE),
    re.compile(r"\buebungsblatt[_-]?0?(\d{1,2})(?![0-9])", re.IGNORECASE),
    re.compile(r"ueblatt[_-]?0?(\d{1,2})(?![0-9])", re.IGNORECASE),
    re.compile(r"blatt[\s_-]*0?(\d{1,2})(?![0-9])", re.IGNORECASE),
]


def detect_week(text: str) -> int | None:
    for pat in PATTERNS:
        m = pat.search(text or "")
        if m:
            week = int(m.group(1))
            return week if week > 0 else None
    return None
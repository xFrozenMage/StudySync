"""Wochennummer aus Dateiname bzw. ILIAS-Ordnerpfad ermitteln.

Signale (in dieser Reihenfolge):
  1.  "Woche 0" / "woche 3" / "Woche 03"
  2.  "KW 5" / "kw 07"
  3.  "ueblatt03" / "uebungsblatt_10"
  4.  "Blatt 4" / "Blatt 11-Aufgabe" / "Blatt04"
Falls der Text z.B. "Blatt 04 (Abgabe ...)" enthält, liefert der Ordnerpfad
die Woche - der Pfad wird daher mit in den Text gegeben.
"""
from __future__ import annotations

import re

WEEK_PATTERN = re.compile(r"\b(?:woche|week)\s*0?(\d{1,2})(?![0-9])", re.IGNORECASE)
CALENDAR_WEEK_PATTERN = re.compile(r"\bkw\s*0?(\d{1,2})(?![0-9])", re.IGNORECASE)
PATTERNS = [
    re.compile(r"\buebungsblatt[\s_-]*0?(\d{1,2})(?![0-9])", re.IGNORECASE),
    re.compile(r"\bueblatt[\s_-]*0?(\d{1,2})(?![0-9])", re.IGNORECASE),
    re.compile(r"\bblatt[\s_-]*0?(\d{1,2})(?![0-9])", re.IGNORECASE),
    re.compile(r"\b(?:exercise|sheet|assignment|aufgabe|solution|loesung|homework|hw|serie|lab|problem|praxis)[\s_-]*0?(\d{1,2})(?![0-9])", re.IGNORECASE),
]


def _normalisiere(text: str) -> str:
    """Umlaute auf ae/oe/ue abbilden, damit „Übungsblatt 03“ wie „uebungsblatt 03“ zählt."""
    return (text or "").lower().replace("ä", "ae").replace("ö", "oe").replace("ü", "ue").replace("ß", "ss")


def _number_from_pattern(pattern: re.Pattern[str], text: str) -> int | None:
    # „Blatt 0 / Blatt 03“ bezeichnet weiterhin Blatt 03. Ohne weiteren
    # Treffer desselben Musters ist Blatt 0 eine eigene Übungseinheit.
    fallback = None
    for match in pattern.finditer(text):
        number = int(match.group(1))
        if number > 0:
            return number
        fallback = 0
    return fallback


def detect_week(text: str, custom_keywords: list[str] | None = None) -> int | None:
    """Ermittelt die Wochen-/Blattnummer aus dem Text.

    Prüft zuerst die Standard-Muster (deutsch & englisch) und anschließend
    dynamisch alle benutzerdefinierten Übungs-Stichworte aus den Fachregeln.
    """
    text = _normalisiere(text)
    explicit_week = _number_from_pattern(WEEK_PATTERN, text)
    if explicit_week is not None:
        return explicit_week

    calendar_week = _number_from_pattern(CALENDAR_WEEK_PATTERN, text)
    if calendar_week:
        return calendar_week

    for pattern in PATTERNS:
        number = _number_from_pattern(pattern, text)
        if number is not None:
            return number

    # Dynamische Stichworte aus den Fachregeln (in der App konfigurierbar)
    if custom_keywords:
        for kw in custom_keywords:
            kw = (kw or "").strip()
            if not kw or len(kw) < 2:
                continue
            pattern = re.compile(rf"\b{re.escape(kw)}[\s_-]*0?(\d{{1,2}})(?![0-9])", re.IGNORECASE)
            number = _number_from_pattern(pattern, text)
            if number is not None:
                return number

    return None

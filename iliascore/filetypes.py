"""Dateityp-Erkennung und unterstützte Formate.

Erweitert StudySync über reine PDFs hinaus auf alle üblichen universitären
Dateitypen (Folien, Übungen, Quellcode, Archive, Notizen).
"""
from __future__ import annotations

from pathlib import Path

# Unterstützte Endungen (inklusive führendem Punkt, kleingeschrieben)
SUPPORTED_EXTENSIONS = {
    # Dokumente & Präsentationen
    ".pdf", ".pptx", ".ppt", ".docx", ".doc", ".xlsx", ".xls",
    ".odt", ".odp", ".ods", ".key", ".pages", ".numbers",
    # Archive & Bundles (Starter Code, Datensätze)
    ".zip", ".tar.gz", ".tgz", ".gz", ".7z", ".rar", ".bz2",
    # Code & Notebooks
    ".py", ".ipynb", ".cpp", ".c", ".cc", ".cxx", ".h", ".hpp",
    ".java", ".rs", ".go", ".sh", ".r", ".m", ".sql", ".tex", ".bib",
    # Daten & Text
    ".txt", ".csv", ".tsv", ".json", ".xml", ".yaml", ".yml", ".md",
    # Abbildungen / Diagramme
    ".png", ".jpg", ".jpeg", ".svg", ".gif",
}

# Medienformate: nie herunterladen. Video/Audio ist genau der Fall, in dem
# ein nachträglicher Skip den Download nicht mehr einspart, sondern nur
# die Ausgabe verzögert – der volle Transfer ist da schon gelaufen.
MEDIA_EXTENSIONS = {
    ".mp4", ".m4v", ".mov", ".avi", ".mkv", ".webm", ".flv", ".wmv",
    ".mpg", ".mpeg", ".3gp", ".ogv", ".mts", ".m2ts",
    ".mp3", ".m4a", ".wav", ".aac", ".flac", ".ogg", ".opus", ".wma",
}

MEDIA_MIME_PREFIXES = ("video/", "audio/")


def is_media_file(name_or_path: str | Path, content_type: str = "") -> bool:
    """True, wenn die Datei mit hoher Wahrscheinlichkeit Audio/Video ist.

    Wird VOR dem Download geprüft, damit ein nicht unterstütztes Format
    übersprungen wird, ohne es vorher vollständig zu übertragen. Genau
    andersherum lief es früher: der Skip kam erst nach dem GET.
    """
    s = str(name_or_path).strip().lower()
    if Path(s).suffix in MEDIA_EXTENSIONS:
        return True
    ct = (content_type or "").split(";")[0].strip().lower()
    return ct.startswith(MEDIA_MIME_PREFIXES)


# Zuordnung bekannter MIME-Types zu Dateiendungen
MIME_TO_EXTENSION = {
    "application/pdf": ".pdf",
    "application/zip": ".zip",
    "application/x-zip-compressed": ".zip",
    "application/x-tar": ".tar.gz",
    "application/gzip": ".gz",
    "application/x-gzip": ".gz",
    "application/vnd.openxmlformats-officedocument.presentationml.presentation": ".pptx",
    "application/vnd.ms-powerpoint": ".ppt",
    "application/vnd.openxmlformats-officedocument.wordprocessingml.document": ".docx",
    "application/msword": ".doc",
    "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet": ".xlsx",
    "application/vnd.ms-excel": ".xls",
    "text/plain": ".txt",
    "text/csv": ".csv",
    "application/json": ".json",
    "application/x-ipynb+json": ".ipynb",
}


def get_supported_extension(name_or_path: str | Path) -> str:
    """Ermittelt die unterstützte Dateiendung (z.B. '.tar.gz' oder '.pdf').

    Gibt einen leeren String zurück, falls keine unterstützte Endung vorliegt.
    """
    s = str(name_or_path).strip().lower()
    if s.endswith(".tar.gz"):
        return ".tar.gz"
    suffix = Path(s).suffix
    if suffix in SUPPORTED_EXTENSIONS:
        return suffix
    return ""


def is_supported_file(name_or_path: str | Path) -> bool:
    """True, wenn der Dateiname oder Pfad eine unterstützte Endung hat."""
    return bool(get_supported_extension(name_or_path))


def detect_magic_bytes(header: bytes) -> str | None:
    """Erkennt Dateitypen anhand der ersten Bytes (Magic Bytes)."""
    if not header:
        return None
    if header.startswith(b"%PDF"):
        return ".pdf"
    if header.startswith(b"PK\x03\x04"):
        return ".zip"
    if header.startswith(b"\x1f\x8b"):
        return ".gz"
    if header.startswith(b"7z\xbc\xaf\x27\x1c"):
        return ".7z"
    if header.startswith(b"Rar!\x1a\x07"):
        return ".rar"
    return None

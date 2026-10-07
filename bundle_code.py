#!/usr/bin/env python3
"""Fasst alle Code-Dateien des Projekts in einer einzigen Datei zusammen."""

from pathlib import Path
import subprocess

PROJEKT = Path(__file__).resolve().parent
DESKTOP = Path.home() / "Desktop"
AUSGABE = DESKTOP / "StudySync_Gesamtcode.txt"

CODE_ENDUNGEN = {
    ".py", ".swift", ".sh", ".js", ".mjs", ".ts", ".tsx", ".jsx",
    ".css", ".html", ".sql", ".ini", ".cfg", ".toml", ".yaml", ".yml",
    ".plist", ".pbxproj", ".entitlements",
}
OHNE_ENDUNG = {"Makefile", "Dockerfile", ".gitignore", ".bashrc"}

AUSGESCHLOSSEN_TEILE = {
    ".git", "venv", "__pycache__", ".pytest_cache", ".build", ".limiter",
    "node_modules", ".vscode", "downloads", ".mypy_cache", "dist", "build",
}
AUSGESCHLOSSEN_DATEIEN = {
    "bundle_code.py",
}


def kommentar_stil(pfad: Path) -> str:
    if pfad.suffix in {".py", ".sh", ".yaml", ".yml", ".ini", ".cfg", ".toml"}:
        return "#"
    if pfad.name in {"Makefile", "Dockerfile", ".gitignore"}:
        return "#"
    return "//"


def dateien_sammeln() -> list[Path]:
    try:
        roh = subprocess.run(
            ["git", "ls-files"],
            cwd=PROJEKT, capture_output=True, text=True, check=True,
        ).stdout.splitlines()
        kandidaten = [PROJEKT / r for r in roh]
    except (subprocess.CalledProcessError, FileNotFoundError):
        kandidaten = [p for p in PROJEKT.rglob("*") if p.is_file()]

    ergebnis = []
    for p in kandidaten:
        rel = p.relative_to(PROJEKT)
        if any(t in AUSGESCHLOSSEN_TEILE for t in rel.parts):
            continue
        if p.name in AUSGESCHLOSSEN_DATEIEN:
            continue
        if p.suffix.lower() in CODE_ENDUNGEN or p.name in OHNE_ENDUNG:
            ergebnis.append(p)
    return sorted(ergebnis, key=lambda p: str(p).lower())


def main() -> None:
    dateien = dateien_sammeln()
    teile = [
        "STUDYSYNC - ALLES CODE IN EINER DATEI",
        f"{len(dateien)} Dateien, zusammengestellt von bundle_code.py",
        "=" * 70,
        "",
    ]
    for p in dateien:
        rel = p.relative_to(PROJEKT)
        stil = kommentar_stil(p)
        try:
            inhalt = p.read_text(encoding="utf-8")
        except UnicodeDecodeError:
            inhalt = p.read_text(encoding="utf-8", errors="replace")
        inhalt = inhalt.rstrip("\n")
        teile.append(f"{stil} {'=' * 66}")
        teile.append(f"{stil} DATEI: {rel}")
        teile.append(f"{stil} {'=' * 66}")
        teile.append("")
        teile.append(inhalt)
        teile.append("")
    AUSGABE.write_text("\n".join(teile) + "\n", encoding="utf-8")
    groesse = AUSGABE.stat().st_size
    print(f"{len(dateien)} Dateien -> {AUSGABE} ({groesse / 1024:.0f} KiB)")


if __name__ == "__main__":
    main()

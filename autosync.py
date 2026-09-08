#!/usr/bin/env python3
"""Automatischer Sync (LaunchAgent-Variante).

Läuft einmal pro Minute (StartInterval=60) und synct alle Fächer, deren
eingestellter Wochentag + Uhrzeit erreicht ist. Die Ausführungen werden in
.autosync_ausgefuehrt.json markiert, damit jede Termin-Zeit nur einmal pro Tag
läuft - geteilt mit der App (dieselbe State-Datei), sodass kein Doppel-Sync
entsteht, wenn beides gleichzeitig läuft.
"""
from __future__ import annotations

import json
import os
import subprocess
import sys
from datetime import datetime
from pathlib import Path

HERE = Path(__file__).resolve().parent
CONFIG = HERE / "config.json"
STATE = HERE / ".autosync_ausgefuehrt.json"
MARKER_DIR = HERE / "logs"
LOG = MARKER_DIR / "autosync.log"

WOCHENTAGE = ["montag", "dienstag", "mittwoch", "donnerstag", "freitag", "samstag", "sonntag"]


def _log(msg: str) -> None:
    MARKER_DIR.mkdir(exist_ok=True)
    with LOG.open("a") as f:
        f.write(f"[{datetime.now().isoformat(timespec='seconds')}] {msg}\n")


def _write_state(state: dict) -> None:
    STATE.write_text(json.dumps(state, indent=2))


def _marker(fach_id) -> Path:
    return MARKER_DIR / f"running-{fach_id}"


def faellig(fach: dict, weekday: str, now: datetime) -> bool:
    """True, wenn das Fach für weekday eine feste Zeit hat und diese erreicht ist."""
    zeit = (fach.get("plan") or {}).get(weekday)
    if not zeit:
        return False
    try:
        h, m = (int(x) for x in zeit.split(":")[:2])
        ziel = now.replace(hour=h, minute=m, second=0, microsecond=0)
    except (ValueError, TypeError):
        # Fehlerhafte Zeit ("25:00", "12:99", "abc") → nicht fällig statt Crash.
        return False
    return now >= ziel


def main() -> int:
    now = datetime.now()
    weekday = WOCHENTAGE[now.weekday()]
    MARKER_DIR.mkdir(exist_ok=True)
    if not CONFIG.exists():
        return 0
    cfg = json.loads(CONFIG.read_text())
    state = json.loads(STATE.read_text()) if STATE.exists() else {}
    heute = now.date().isoformat()

    anzahl = 0
    for fach in cfg.get("fach", []):
        if not faellig(fach, weekday, now):
            continue
        key = str(fach["id"])
        if state.get(key) == heute:
            continue
        marker = _marker(fach["id"])
        if marker.exists() and now.timestamp() - marker.stat().st_mtime < 3600:
            continue  # wurde gerade erst gestartet bzw. läuft noch
        marker.write_text(now.isoformat())
        _log(f"Start Sync: {fach['name']} [{key}]")
        ok = False
        try:
            result = subprocess.run(
                [sys.executable, str(HERE / "run.py"), "sync", "--faechtner", "--fach-id", str(fach["id"]), "--no-browser"],
                cwd=str(HERE),
                capture_output=True,
                text=True,
                timeout=3000,
            )
            ausgabe = result.stdout or result.stderr
            _log(ausgabe[-2000:])
            ok = result.returncode == 0
        except Exception as e:  # noqa: BLE001
            _log(f"Fehler bei {fach['name']}: {e}")
        finally:
            marker.unlink(missing_ok=True)
            if ok:
                # Nur bei Erfolg für heute als erledigt markieren – sonst wird der
                # Sync beim nächsten Lauf erneut versucht (stabil bei Netz/503).
                state[key] = heute
                _write_state(state)
        anzahl += 1

    return 0


if __name__ == "__main__":
    sys.exit(main())
#!/usr/bin/env python3
"""Schlafender Daemon für den automatischen Sync (LaunchAgent-Variante).

Wacht nur zum jeweils nächsten Termin eines Faches auf (plus alle 5 Minuten,
um Plan-Änderungen in der config.json zu bemerken). Zwischen den Terminen
liegt er still - kein minütlicher Prozess-Spawn.

Nach dem Aufwachen läuft sofort die Fälligkeits-Prüfung (offener_slot()), sodass
auch ein verschlafener Zeitpunkt beim nächsten Aufwachen nachgeholt wird.
Die Dedup-State-Datei wird mit der App geteilt (kein Doppel-Sync).
"""
from __future__ import annotations

import json
import signal
import subprocess
import sys
import time
from datetime import datetime, timedelta
from pathlib import Path

from autosync import (
    CONFIG,
    MARKER_DIR,
    STATE,
    WOCHENTAGE,
    _freigeben,
    _holeAutoLoginDaten,
    _log,
    _marker,
    _sperre,
    _warte_takt,
    _write_state,
    offener_slot,
    setze_erledigt,
)

HERE = Path(__file__).resolve().parent

TERMINATE = False

MAX_SCHLAF = 300  # Sekunden: maximal schlafen, um Plan-Änderungen zu bemerken
MIN_SCHLAF = 30


def _sigterm(_signum, _frame):
    global TERMINATE
    TERMINATE = True


def _nachzuholen(now: datetime | None = None) -> bool:
    """True, wenn irgendein Fach einen erreichten, aber noch nicht erledigten
    Plan-Slot hat (verpasster Termin vom Vortag o. ä.). Dann schläft der Daemon
    nur minimal und holt ihn umgehend nach."""
    now = now or datetime.now()
    if not CONFIG.exists():
        return False
    cfg = json.loads(CONFIG.read_text())
    state = json.loads(STATE.read_text()) if STATE.exists() else {}
    return any(offener_slot(fach, state, now) is not None for fach in cfg.get("fach", []))


def _run_einmal(now: datetime | None = None) -> None:
    """Führt alle Fächer aus, deren Plan-Slot erreicht und noch nicht erledigt ist."""
    now = now or datetime.now()
    if not CONFIG.exists():
        return
    cfg = json.loads(CONFIG.read_text())
    state = json.loads(STATE.read_text()) if STATE.exists() else {}

    for fach in cfg.get("fach", []):
        occ = offener_slot(fach, state, now)
        if occ is None:
            continue
        key = str(fach["id"])
        marker = _marker(fach["id"])
        if marker.exists() and now.timestamp() - marker.stat().st_mtime < 3600:
            continue  # läuft gerade noch bzw. wurde gerade eben gestartet
        if not _sperre(key):
            # Global belegt (App oder Daemon sync gerade dieses/andere Fächer):
            # nicht parallel anfassen, im nächsten Loop (30s) erneut versuchen.
            continue
        try:
            _warte_takt()
            marker.write_text(now.isoformat())
            _log(f"Start Sync: {fach['name']} [{key}] (Slot {occ.isoformat(timespec='minutes')})")
            ok = False
            try:
                args = [sys.executable, str(HERE / "run.py"),
                        "sync", "--faechtner", "--fach-id", str(fach["id"])]
                stdin_text = None
                auto = _holeAutoLoginDaten()
                if auto:
                    user, passwort = auto
                    args += ["--auto-login", "--no-browser"]
                    stdin_text = f"{user}\n{passwort}\n"
                    _log(f"Auto-Login aktiviert (Benutzer {user}) – strikt (kein sichtbarer Browser).")
                else:
                    # Ohne Auto-Login nie ein sichtbares Browserfenster öffnen (Hintergrund).
                    args += ["--no-browser"]
                result = subprocess.run(
                    args,
                    cwd=str(HERE),
                    input=stdin_text,
                    capture_output=True,
                    text=True,
                    timeout=3000,
                )
                _log((result.stdout or result.stderr)[-2000:])
                ok = result.returncode == 0
            except Exception as e:  # noqa: BLE001
                _log(f"Fehler bei {fach['name']}: {e}")
            finally:
                marker.unlink(missing_ok=True)
                if ok:
                    # Nur bei Erfolg den Slot als erledigt markieren – sonst wird der
                    # Sync beim nächsten Lauf erneut versucht (stabil bei Netz/503).
                    setze_erledigt(state, fach["id"], occ)
                    _write_state(state)
        finally:
            _freigeben()


def naechster_termin(now: datetime | None = None) -> datetime | None:
    """Frühester zukünftiger Termin über alle Fächer, sonst None."""
    now = now or datetime.now()
    if not CONFIG.exists():
        return None
    cfg = json.loads(CONFIG.read_text())
    best: datetime | None = None
    for fach in cfg.get("fach", []):
        for tag, zeit in (fach.get("plan") or {}).items():
            if not zeit or tag not in WOCHENTAGE:
                continue
            try:
                h, m = (int(x) for x in zeit.split(":")[:2])
                if not (0 <= h <= 23 and 0 <= m <= 59):
                    continue
            except (ValueError, TypeError):
                continue
            idx = WOCHENTAGE.index(tag)
            for days in range(0, 8):
                d = (now + timedelta(days=days)).replace(hour=h, minute=m, second=0, microsecond=0)
                if d.weekday() == idx and d > now:
                    if best is None or d < best:
                        best = d
                    break
    return best


def main() -> int:
    global TERMINATE
    signal.signal(signal.SIGTERM, _sigterm)
    signal.signal(signal.SIGINT, _sigterm)
    MARKER_DIR.mkdir(exist_ok=True)
    _log("Daemon gestartet")
    while not TERMINATE:
        try:
            _run_einmal()
            nxt = naechster_termin()
            delay = float(MAX_SCHLAF)
            if _nachzuholen():
                # Offener (verpasster) Termin → nur minimal schlafen, damit er
                # umgehend bzw. nach einem Sync-Fehler zügig nachgeholt wird.
                delay = float(MIN_SCHLAF)
            elif nxt is not None:
                delay = min(
                    MAX_SCHLAF,
                    max(MIN_SCHLAF, (nxt - datetime.now()).total_seconds() + 5),
                )
            rest = delay
            while rest > 0 and not TERMINATE:
                time.sleep(min(1.0, rest))
                rest -= 1.0
        except Exception as e:  # noqa: BLE001
            _log(f"Daemon-Fehler: {e}")
            time.sleep(60)
    _log("Daemon beendet")
    return 0


if __name__ == "__main__":
    sys.exit(main())
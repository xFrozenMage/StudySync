#!/usr/bin/env python3
"""Schlafender Daemon für den automatischen Sync (LaunchAgent-Variante).

Wacht nur zum jeweils nächsten Termin eines Faches auf (plus alle 5 Minuten,
um Plan-Änderungen in der config.json zu bemerken). Zwischen den Terminen
liegt er still - kein minütlicher Prozess-Spawn.

Nach dem Aufwachen läuft sofort die Fälligkeits-Prüfung (faellig()), sodass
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
    _log,
    _marker,
    _write_state,
    faellig,
)

HERE = Path(__file__).resolve().parent

TERMINATE = False

MAX_SCHLAF = 300  # Sekunden: maximal schlafen, um Plan-Änderungen zu bemerken
MIN_SCHLAF = 30


def _sigterm(_signum, _frame):
    global TERMINATE
    TERMINATE = True


def _holeAutoLoginDaten():
    """Liest Auto-Login-Daten (falls konfiguriert): Benutzer aus UserDefaults,
    Passwort aus dem Apple Schlüsselbund via `security` (nicht über Argumente)."""
    import subprocess as sp

    # Auto-Login muss in den Einstellungen aktiv sein – sonst bleibt zwar oft der
    # Benutzer gespeichert, aber wir würden sonst alle 5 Minuten einen nutzlosen
    # Schlüsselbund-Zugriff machen und Fehler ins Log schreiben (Log-Spam).
    try:
        aktiv = sp.run(
            ["defaults", "read", "de.iliasdownloader", "autoLoginAktiv"],
            capture_output=True, text=True, check=True,
        ).stdout.strip()
    except Exception:
        return None
    if aktiv != "1":
        return None

    defaults = ["defaults", "read", "de.iliasdownloader", "autoLoginBenutzer"]
    try:
        user = sp.run(defaults, capture_output=True, text=True, check=True).stdout.strip()
    except Exception:
        return None
    if not user:
        return None
    cmd = ["security", "find-generic-password", "-s",
           "de.iliasdownloader", "-a", user, "-w"]
    try:
        passwort = sp.run(cmd, capture_output=True, text=True, check=True).stdout.splitlines()[0]
    except Exception:
        _log("Auto-Login konfiguriert, aber Passwort nicht aus dem Schlüsselbund lesbar.")
        return None
    if not passwort:
        return None
    return user, passwort


def _run_einmal(now: datetime | None = None) -> None:
    """Führt alle Fächer aus, deren Zeitpunkt erreicht und noch nicht erledigt ist."""
    now = now or datetime.now()
    if not CONFIG.exists():
        return
    weekday = WOCHENTAGE[now.weekday()]
    cfg = json.loads(CONFIG.read_text())
    state = json.loads(STATE.read_text()) if STATE.exists() else {}
    heute = now.date().isoformat()

    for fach in cfg.get("fach", []):
        if not faellig(fach, weekday, now):
            continue
        key = str(fach["id"])
        if state.get(key) == heute:
            continue
        marker = _marker(fach["id"])
        if marker.exists() and now.timestamp() - marker.stat().st_mtime < 3600:
            continue  # läuft gerade noch bzw. wurde gerade eben gestartet
        marker.write_text(now.isoformat())
        _log(f"Start Sync: {fach['name']} [{key}]")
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
                # Nur bei Erfolg für heute als erledigt markieren – sonst wird der
                # Sync beim nächsten Lauf erneut versucht (stabil bei Netz/503).
                state[key] = heute
                _write_state(state)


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
            if nxt is not None:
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
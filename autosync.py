#!/usr/bin/env python3
"""Automatischer Sync (One-Shot-Variante).

Aktuelle Architektur: Der Sync wird ausschließlich von der App (Login-Item,
30s-Timer) gesteuert. Diese Datei bleibt als CLI-One-Shot verfügbar
(run.py autosync run) und stützt sich exakt auf dieselbe Slot-Logik wie die
App: Verpasste Termine gelten weiterhin als offen und werden nachgeholt,
Ausführungen werden in .autosync_ausgefuehrt.json am Erledigungs-Slot
markiert (identisches Format wie in der App).
"""
from __future__ import annotations

import json
import subprocess
import sys
from datetime import datetime, timedelta
from pathlib import Path

from iliascore.config import atomic_write_text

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
    atomic_write_text(STATE, json.dumps(state, indent=2))


def _read_state() -> dict:
    """Liest den State; kaputte/leere Datei wird als leer behandelt statt zu crashen."""
    if not STATE.exists():
        return {}
    try:
        data = json.loads(STATE.read_text())
        return data if isinstance(data, dict) else {}
    except Exception:
        _log("State-Datei beschädigt – wird zurückgesetzt.")
        return {}


def _holeAutoLoginDaten():
    """Liest Auto-Login-Daten (falls konfiguriert): Benutzer aus UserDefaults,
    Passwort aus dem Apple Schlüsselbund via `security` (nicht über Argumente).
    Hat exakt dieselbe Semantik wie der App-Sync (syncArgumente/stdinZugangsdaten).
    """
    try:
        aktiv = subprocess.run(
            ["defaults", "read", "de.iliasdownloader", "autoLoginAktiv"],
            capture_output=True, text=True, check=True,
        ).stdout.strip()
    except Exception:
        return None
    if aktiv != "1":
        return None

    defaults = ["defaults", "read", "de.iliasdownloader", "autoLoginBenutzer"]
    try:
        user = subprocess.run(defaults, capture_output=True, text=True, check=True).stdout.strip()
    except Exception:
        return None
    if not user:
        return None
    cmd = ["security", "find-generic-password", "-s",
           "de.iliasdownloader", "-a", user, "-w"]
    try:
        passwort = subprocess.run(cmd, capture_output=True, text=True, check=True).stdout.splitlines()[0]
    except Exception:
        _log("Auto-Login konfiguriert, aber Passwort nicht aus dem Schlüsselbund lesbar.")
        return None
    if not passwort:
        return None
    return user, passwort


def _alle_slots(fach: dict, now: datetime) -> list[datetime]:
    """Für jeden Plan-Tag des Faches der jüngste erreichte Slot (bis jetzt).

    Tag. Ist der heutige Plan-Zeitpunkt noch nicht erreicht, ist es der Slot
    der Vorwoche (der jüngste, der bereits verstrichen ist).
    """
    plan = fach.get("plan") or {}
    treffer: list[datetime] = []
    for tag, zeit in plan.items():
        if not zeit or tag not in WOCHENTAGE:
            continue
        try:
            h, m = (int(x) for x in zeit.split(":")[:2])
            if not (0 <= h <= 23 and 0 <= m <= 59):
                continue
        except (ValueError, TypeError):
            continue
        idx = WOCHENTAGE.index(tag)
        rueck = (now.weekday() - idx) % 7
        occ = (now - timedelta(days=rueck)).replace(hour=h, minute=m, second=0, microsecond=0)
        if occ > now:  # heutiger Termin liegt noch vor uns → vorherigen Slot
            occ -= timedelta(days=7)
        treffer.append(occ)
    return treffer


def _erledigt_key(occ: datetime) -> str:
    return occ.replace(second=0, microsecond=0).isoformat(timespec="minutes")


def offener_slot(fach: dict, state: dict, now: datetime) -> datetime | None:
    """Erster Plan-Slot des Faches, der erreicht und noch nicht erledigt ist.

    Der Vergleich läuft auf den Slot-Zeitpunkt (nicht auf "heute"), sodass ein
    am Termintag verschlafener Sync beim nächsten Lauf nachgeholt wird.
    """
    for occ in _alle_slots(fach, now):
        if state.get(str(fach["id"])) != _erledigt_key(occ):
            return occ
    return None


def setze_erledigt(state: dict, fach_id: int, occ: datetime) -> None:
    state[str(fach_id)] = _erledigt_key(occ)


def main() -> int:
    now = datetime.now()
    MARKER_DIR.mkdir(exist_ok=True)
    if not CONFIG.exists():
        return 0
    try:
        cfg = json.loads(CONFIG.read_text())
        if not isinstance(cfg, dict):
            cfg = {}
    except Exception:
        _log("config.json beschädigt – Sync übersprungen.")
        return 0
    state = _read_state()

    anzahl = 0
    for fach in cfg.get("fach", []):
        occ = offener_slot(fach, state, now)
        if occ is None:
            continue
        key = str(fach["id"])
        _log(f"Start Sync: {fach['name']} [{key}] (Slot {occ.isoformat(timespec='minutes')})")
        ok = False
        try:
            args = [sys.executable, str(HERE / "run.py"), "sync", "--faechtner",
                    "--fach-id", str(fach["id"])]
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
            ausgabe = result.stdout or result.stderr
            _log(ausgabe[-2000:])
            ok = result.returncode == 0
        except Exception as e:  # noqa: BLE001
            _log(f"Fehler bei {fach['name']}: {e}")
        if ok:
            # Nur bei Erfolg den Slot als erledigt markieren – sonst wird der
            # Sync beim nächsten Lauf erneut versucht (stabil bei Netz/503).
            setze_erledigt(state, fach["id"], occ)
            _write_state(state)
        anzahl += 1

    return 0


if __name__ == "__main__":
    sys.exit(main())
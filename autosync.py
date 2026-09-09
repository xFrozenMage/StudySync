#!/usr/bin/env python3
"""Automatischer Sync (LaunchAgent-Variante).

Synct alle Fächer, deren eingestellter Wochentag + Uhrzeit erreicht ist.
Verpasste Termine verfallen NICHT: War der Laptop am Termintag zu, gilt der
Termin weiterhin als offen und wird beim nächsten Lauf nachgeholt (nur einmal
pro Plan-Slot). Die Ausführungen werden in .autosync_ausgefuehrt.json am
Erledigungs-Slot markiert (gemeinsame State-Datei mit der App), damit kein
Doppel-Sync entsteht, wenn beides gleichzeitig läuft.
"""
from __future__ import annotations

import json
import os
import subprocess
import sys
import time
from datetime import datetime, timedelta
from pathlib import Path

HERE = Path(__file__).resolve().parent
CONFIG = HERE / "config.json"
STATE = HERE / ".autosync_ausgefuehrt.json"
MARKER_DIR = HERE / "logs"
LOG = MARKER_DIR / "autosync.log"

# Globaler Sync-Mutex zwischen App und Daemon: Es darf NIE zwei Syncs
# gleichzeitig geben (egal wer sie anstößt) und zwischen zwei Sync-Starts
# liegen mindestens PACING_SEKUNDEN. Der Lock wird per atomarem O_EXCL
# erzeugt, damit zwei Prozesse ihn nicht gleichzeitig bekommen können.
SYNC_LOCK = MARKER_DIR / ".sync_lock"
SYNC_PACE = MARKER_DIR / ".autosync_pace.json"
LOCK_VERALTET_SEKUNDEN = 900  # abgestürzter Sync gilt nach 15 min als beendet
PACING_SEKUNDEN = 30

WOCHENTAGE = ["montag", "dienstag", "mittwoch", "donnerstag", "freitag", "samstag", "sonntag"]


def _log(msg: str) -> None:
    MARKER_DIR.mkdir(exist_ok=True)
    with LOG.open("a") as f:
        f.write(f"[{datetime.now().isoformat(timespec='seconds')}] {msg}\n")


def _write_state(state: dict) -> None:
    STATE.write_text(json.dumps(state, indent=2))


def _marker(fach_id) -> Path:
    return MARKER_DIR / f"running-{fach_id}"


def _lock_veraltet() -> bool:
    try:
        return time.time() - SYNC_LOCK.stat().st_mtime > LOCK_VERALTET_SEKUNDEN
    except OSError:
        return False


def _sperre(fach_id) -> bool:
    """Globalen Sync-Mutex exklusiv nehmen (atomar via O_EXCL).

    True = Lock gehalten (muss mit `_freigeben` abgeschlossen werden).
    False = ein anderer Prozess (App/Daemon) sync gerade – nicht anfassen.
    Ein veralteter Lock (Absturz, Laptop zu >15 min) wird übernommen.
    """
    for _ in range(2):
        try:
            fd = os.open(SYNC_LOCK, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
        except FileExistsError:
            if SYNC_LOCK.exists() and not _lock_veraltet():
                return False
            try:
                SYNC_LOCK.unlink()
            except OSError:
                return False
            continue
        except OSError:
            return False
        with os.fdopen(fd, "w") as f:
            json.dump({
                "pid": os.getpid(),
                "fach": fach_id,
                "start": datetime.now().isoformat(timespec="seconds"),
            }, f)
        return True
    return False


def _freigeben() -> None:
    try:
        SYNC_LOCK.unlink()
    except OSError:
        pass


def _warte_takt() -> None:
    """(unter gehaltenem Lock) mindestens PACING_SEKUNDEN seit dem letzten
    Sync-Start warten, dann den eigenen Start registrieren. Da nur der
    Lock-Halter hierher kommt, ist die Registrierung konkurrenzfrei."""
    while True:
        try:
            letzter = json.loads(SYNC_PACE.read_text()).get("letzter_start")
        except Exception:
            letzter = None
        rest = 0.0
        if letzter:
            try:
                rest = PACING_SEKUNDEN - (time.time() - datetime.fromisoformat(letzter).timestamp())
            except Exception:
                rest = 0.0
        if rest <= 0:
            break
        time.sleep(rest)
    SYNC_PACE.write_text(
        json.dumps({"letzter_start": datetime.now().isoformat(timespec="seconds")})
    )


def _holeAutoLoginDaten():
    """Liest Auto-Login-Daten (falls konfiguriert): Benutzer aus UserDefaults,
    Passwort aus dem Apple Schlüsselbund via `security` (nicht über Argumente).

    Geteilt mit autosync_daemon.py, damit die CLI-Variante (run.py autosync run)
    genauso strikt einloggen kann wie der LaunchAgent.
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
    """Für jeden Plan-Tag des Faches der jüngste erreichte Slot (≤ now).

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
    cfg = json.loads(CONFIG.read_text())
    state = json.loads(STATE.read_text()) if STATE.exists() else {}

    anzahl = 0
    for fach in cfg.get("fach", []):
        occ = offener_slot(fach, state, now)
        if occ is None:
            continue
        key = str(fach["id"])
        if not _sperre(key):
            # Global belegt (App oder Daemon sync gerade) – nicht anfassen;
            # der nächste Lauf (30s) versucht es erneut.
            return anzahl
        try:
            _warte_takt()
            marker = _marker(fach["id"])
            if marker.exists() and now.timestamp() - marker.stat().st_mtime < 3600:
                continue  # wurde gerade erst gestartet bzw. läuft noch
            marker.write_text(now.isoformat())
            _log(f"Start Sync: {fach['name']} [{key}] (Slot {occ.isoformat(timespec='minutes')})")
            ok = False
            try:
                args = [sys.executable, str(HERE / "run.py"), "sync", "--faechtner", "--fach-id", str(fach["id"])]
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
            finally:
                marker.unlink(missing_ok=True)
                if ok:
                    # Nur bei Erfolg den Slot als erledigt markieren – sonst wird der
                    # Sync beim nächsten Lauf erneut versucht (stabil bei Netz/503).
                    setze_erledigt(state, fach["id"], occ)
                    _write_state(state)
        finally:
            _freigeben()
        anzahl += 1

    return 0


if __name__ == "__main__":
    sys.exit(main())
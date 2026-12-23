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

import contextlib
import json
import subprocess
import sys
from datetime import datetime, timedelta
from pathlib import Path

try:  # Windows hat kein fcntl; dort fällt die Dateisperre auf einen No-Op zurück.
    import fcntl
except ImportError:  # pragma: no cover - nur auf Plattformen ohne fcntl
    fcntl = None

from iliascore import wartung
from iliascore.config import atomic_write_text, fach_quellen
from iliascore.quellen import host_von, plugins

HERE = Path(__file__).resolve().parent
CONFIG = HERE / "config.json"
STATE = HERE / ".autosync_ausgefuehrt.json"
MARKER_DIR = HERE / "logs"
LOG = MARKER_DIR / "autosync.log"

WOCHENTAGE = ["montag", "dienstag", "mittwoch", "donnerstag", "freitag", "samstag", "sonntag"]

# Exponentieller Backoff in Sekunden nach fehlgeschlagenem Sync pro Fach:
# 1 min, 5 min, 15 min, 30 min, 1 h (Deckel). Der Plan-Slot selbst bleibt
# offen (wird nur bei Erfolg markiert) – der Backoff ist nur eine zusätzliche
# Bremse, damit ein anhaltender ILIAS-Ausfall nicht im Minutentakt endet.
BACKOFF_STUFEN = [60, 300, 900, 1800, 3600]
BACKOFF_ALTER_MAX = 24 * 3600  # nach 24 h ohne neuen Fehlschlag Zähler zurücksetzen


def _backoff_schluessel(fach_id) -> tuple[str, str, str]:
    f = str(fach_id)
    return f"{f}_backoff_bis", f"{f}_backoff_versuche", f"{f}_backoff_letzte"


def _lese_backoff(state: dict, fach_id: int, now: datetime) -> tuple[datetime | None, int]:
    """Liefert (bis-Zeitpunkt, Versuche). Versuche werden verworfen, wenn der
    letzte Fehlschlag mehr als 24 h zurückliegt (Zähler läuft nicht ewig hoch)."""
    kb, kv, _ = _backoff_schluessel(fach_id)
    bis_raw = state.get(kb)
    letzte_raw = state.get(_backoff_schluessel(fach_id)[2])

    versuche = 0
    if letzte_raw:
        try:
            letzte = datetime.fromisoformat(letzte_raw)
            if now - letzte <= timedelta(seconds=BACKOFF_ALTER_MAX):
                roh = state.get(kv)
                versuche = int(roh) if roh and str(roh).isdigit() else 0
        except Exception:  # noqa: BLE001
            versuche = 0

    bis = None
    if bis_raw:
        try:
            bis = datetime.fromisoformat(bis_raw)
        except Exception:  # noqa: BLE001
            bis = None
    return bis, versuche


def _setze_backoff(state: dict, fach_id: int, now: datetime, erfolg: bool) -> None:
    kb, kv, kl = _backoff_schluessel(fach_id)
    if erfolg:
        state.pop(kb, None)
        state.pop(kv, None)
        state.pop(kl, None)
        return
    _, versuche = _lese_backoff(state, fach_id, now)
    stufe = min(versuche, len(BACKOFF_STUFEN) - 1)
    state[kb] = (now + timedelta(seconds=BACKOFF_STUFEN[stufe])).isoformat(timespec="seconds")
    state[kv] = str(versuche + 1)
    state[kl] = now.isoformat(timespec="seconds")


def _log(msg: str) -> None:
    MARKER_DIR.mkdir(exist_ok=True)
    with LOG.open("a") as f:
        f.write(f"[{datetime.now().isoformat(timespec='seconds')}] {msg}\n")


_FEHLT = object()


@contextlib.contextmanager
def _state_sperre():
    """Exklusive Dateisperre für .autosync_ausgefuehrt.json (Bug 107).

    Die Datei wird gleichzeitig von der App (AppModel.swift) und hier
    geschrieben; ohne gemeinsame Sperre überschreibt der eine Schreibvorgang
    die Zwischenstände des anderen (Lost Update). Die Sperre sitzt auf einer
    eigenen `.lock`-Datei, weil `os.replace` das Inode tauscht (siehe
    `config.config_sperre`).
    """
    if fcntl is None:
        yield
        return
    lock = STATE.with_name(STATE.name + ".lock")
    fh = open(lock, "a+")
    try:
        fcntl.flock(fh.fileno(), fcntl.LOCK_EX)
        yield
    finally:
        try:
            fcntl.flock(fh.fileno(), fcntl.LOCK_UN)
        finally:
            fh.close()


def _read_state_unlocked() -> dict:
    """Liest den State – RUFT NUR UNTER _state_sperre AUF."""
    if not STATE.exists():
        return {}
    try:
        data = json.loads(STATE.read_text())
        return data if isinstance(data, dict) else {}
    except Exception:
        return {}


def _write_state(state: dict, vorher: dict | None = None) -> dict:
    """Schreibt den State unter der Dateisperre und liefert den Stand danach.

    Bug 107: Die App schreibt dieselbe Datei. Wer den ganzen Stand
    ungefiltert überschreibt, löscht die zwischenzeitlichen Änderungen des
    anderen Schreibers. Deshalb werden unter der Sperre nur die Schlüssel
    übernommen, die sich gegenüber `vorher` (Stand beim letzten Lesen)
    tatsächlich geändert haben. `vorher=None` bedeutet: alles übernehmen.
    """
    with _state_sperre():
        frisch = _read_state_unlocked()
        if vorher is None:
            frisch.update(state)
        else:
            for k in set(state) | set(vorher):
                alt = vorher.get(k, _FEHLT)
                neu = state.get(k, _FEHLT)
                if neu == alt:
                    continue
                if neu is _FEHLT:
                    frisch.pop(k, None)
                else:
                    frisch[k] = neu
        atomic_write_text(STATE, json.dumps(frisch, indent=2))
        return frisch


def _read_state() -> dict:
    """Liest den State; kaputte/leere Datei wird als leer behandelt statt zu crashen."""
    with _state_sperre():
        if not STATE.exists():
            return {}
        try:
            data = json.loads(STATE.read_text())
            return data if isinstance(data, dict) else {}
        except Exception:
            _log("State-Datei beschädigt – wird zurückgesetzt.")
            return {}

def _hosts_von_fach(fach: dict) -> list[str]:
    """Alle Hosts, die dieses Fach beim Sync anspricht."""
    hosts: list[str] = []
    for bindung in fach_quellen(fach):
        try:
            host = str(host_von(bindung) or "").lower()
        except Exception:  # noqa: BLE001
            host = ""
        if host and host not in hosts:
            hosts.append(host)
    return hosts


def _holeAutoLoginDaten(fach: dict, state: dict) -> dict:
    """Liest die quellenbezogenen Anmeldungen des Fachs aus dem Schlüsselbund."""
    registry = plugins()
    ergebnis = {}
    fehler = False
    for quelle in dict.fromkeys(b["quelle"] for b in fach_quellen(fach)):
        mod = registry.get(quelle)
        if mod is None or mod.QUELLE.get("auth", "keine") == "keine":
            continue
        try:
            user = subprocess.run(["defaults", "read", "de.studysync", f"quellenBenutzer.{quelle}"],
                                  capture_output=True, text=True, check=True, timeout=15).stdout.strip()
        except (OSError, subprocess.SubprocessError):
            continue
        if not user:
            continue
        try:
            passwort = subprocess.run(
                ["security", "find-generic-password", "-s", "de.studysync",
                 "-a", f"quellen.{quelle}.{user}", "-w"],
                capture_output=True, text=True, check=True, timeout=15).stdout.removesuffix("\n")
        except (OSError, subprocess.SubprocessError):
            passwort = ""
        if passwort:
            ergebnis[quelle] = {"benutzer": user, "passwort": passwort}
        else:
            fehler = True
    if fehler:
        _zahle_auto_login_fehler(state)
    elif ergebnis:
        state.pop("auto_login_fehlschlaege", None)
    return ergebnis


def _zahle_auto_login_fehler(state: dict) -> None:
    """Zählt Auto-Login-Fehlschläge im State (persistiert über Läufe hinweg)
    und meldet ab der Schwelle 3 per Desktop-Notification."""
    anzahl = int(state.get("auto_login_fehlschlaege", 0) or 0) + 1
    state["auto_login_fehlschlaege"] = str(anzahl)
    if anzahl >= 3:
        state["auto_login_fehlschlaege"] = "0"
        _log("Auto-Login mehrfach fehlgeschlagen – Desktop-Notification gesendet.")
        try:
            subprocess.run(
                ["osascript", "-e",
                 "display notification \"Das Passwort konnte mehrfach nicht aus dem "
                 "Schlüsselbund gelesen werden. Bitte in den Einstellungen erneut "
                 "speichern.\" with title \"Auto-Login fehlgeschlagen\""],
                capture_output=True, text=True, timeout=10,
            )
        except Exception:  # noqa: BLE001
            pass


def _alle_slots(fach: dict, now: datetime) -> list[datetime]:
    """Für jeden Plan-Tag des Faches die jüngsten erreichten Slots (bis jetzt).

    Ein Tag kann MEHRERE Zeiten haben (Liste oder alter String-Wert). Ist der
    heutige Plan-Zeitpunkt noch nicht erreicht, ist es der Slot der Vorwoche
    (der jüngste, der bereits verstrichen ist).
    """
    plan = fach.get("plan") or {}
    treffer: list[datetime] = []
    for tag, wert in plan.items():
        if tag not in WOCHENTAGE:
            continue
        zeiten = wert if isinstance(wert, list) else [wert]
        for zeit in zeiten:
            if not zeit:
                continue
            try:
                h, m = (int(x) for x in str(zeit).split(":")[:2])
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
    """Jüngster Plan-Slot des Faches, wenn er noch nicht erledigt ist.

    Der Vergleich läuft auf den Slot-Zeitpunkt (nicht auf "heute"), sodass ein
    am Termintag verschlafener Sync beim nächsten Lauf nachgeholt wird.

    Der State merkt sich nur den zuletzt erledigten Slot. Alles davor gilt als
    abgedeckt, weil ein späterer Sync den früheren Inhalt mitgeladen hat. Ohne
    diese Regel würden sich bei mehreren Terminen pro Woche/Tag die Slots nach
    jedem Erfolg gegenseitig wieder als offen markieren – in der App würde der
    30-s-Timer dann endlos abwechselnd synchronisieren.
    """
    fid = fach.get("id")
    if fid is None:
        # Ohne id ist nichts markierbar – der Fächer-Eintrag kann nicht
        # verfolgt werden. Kein KeyError, sondern still übersprungen.
        return None
    slots = _alle_slots(fach, now)
    if not slots:
        return None
    neuester = max(slots)
    erledigt = state.get(str(fid))
    if not erledigt:
        return neuester
    try:
        erledigt_datum = datetime.fromisoformat(erledigt)
    except (TypeError, ValueError):
        return neuester
    return neuester if neuester > erledigt_datum else None


def setze_erledigt(state: dict, fach_id: int, occ: datetime) -> None:
    state[str(fach_id)] = _erledigt_key(occ)


def main() -> int:
    now = datetime.now()
    MARKER_DIR.mkdir(exist_ok=True)
    if not CONFIG.exists():
        return 0
    try:
        cfg = json.loads(CONFIG.read_text())
        if not isinstance(cfg, dict) or not isinstance(cfg.get("fach", []), list):
            raise ValueError("Ungültiges Format für Fächer")
    except (OSError, ValueError):
        _log("config.json konnte nicht gelesen werden.")
        return 1
    state = _read_state()
    # Snapshot vom letzten Lesen: beim Schreiben werden nur die Schlüssel
    # übernommen, die sich hier tatsächlich geändert haben (Bug 107).
    vorher = dict(state)

    fehler = False
    for fach in cfg.get("fach", []):
        # Bug 110: Ein Fächer-Eintrag ohne id brachte vorher mit einem
        # KeyError den kompletten Auto-Sync-Lauf zu Fall.
        fid = fach.get("id") if isinstance(fach, dict) else None
        if fid is None:
            _log("Ungültiger Fächer-Eintrag ohne ID.")
            fehler = True
            continue
        if fach.get("archiviert"):
            continue
        occ = offener_slot(fach, state, now)
        if occ is None:
            continue
        key = str(fid)

        # Backoff: Nach einem Fehlschlag nicht im Minutentakt erneut versuchen.
        bis, _ = _lese_backoff(state, fid, now)
        if bis and now < bis:
            _log(f"Überspringe {fach['name']}: Backoff bis {bis.isoformat(timespec='minutes')}")
            continue

        # Wartungsfenster einer Quelle (z. B. ILIAS-Sicherheitsupdate): Bis zum
        # Ende des Fensters gar nicht erst starten. Der Plan-Slot bleibt offen
        # und wird danach nachgeholt.
        wartungs_hosts = [h for h in _hosts_von_fach(fach)
                          if wartung.aktive_wartung(h, datetime.now())]
        if wartungs_hosts:
            aktiv = wartung.aktive_wartung(wartungs_hosts[0], datetime.now())
            wann = aktiv.bis.strftime("%H:%M") if aktiv else "?"
            _log(f"Überspringe {fach['name']}: Wartung bis {wann}")
            continue

        _log(f"Start Sync: {fach['name']} [{key}] (Slot {occ.isoformat(timespec='minutes')})")
        ok = False
        try:
            args = [sys.executable, str(HERE / "run.py"), "sync", "--faechtner",
                    "--fach-id", str(fid)]
            auto = _holeAutoLoginDaten(fach, state)
            args += ["--no-browser"]
            if auto:
                args += ["--auto-login"]
            stdin_text = json.dumps(auto) + "\n" if auto else None
            result = subprocess.run(
                args,
                cwd=str(HERE),
                input=stdin_text,
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                text=True,
                timeout=3000,
            )
            ausgabe = result.stdout or ""
            ok = result.returncode == 0
            _log(ausgabe[-2000:] if ok else ausgabe)
            if not ok and ("[wartung]" in ausgabe
                           or any(wartung.aktive_wartung(h, datetime.now())
                                  for h in _hosts_von_fach(fach))):
                # Wartung ist kein Fehlschlag: kein Backoff hochzählen, den
                # Slot offen lassen. Bis zum Ende des Fensters überspringt ihn
                # schon die Prüfung oben; danach wird er nachgeholt.
                state = _write_state(state, vorher)
                vorher = dict(state)
                continue
        except Exception as e:  # noqa: BLE001
            _log(f"Fehler bei {fach['name']}: {e}")
        # Backoff IMMER fortschreiben (Erfolg = zurücksetzen, Fehlschlag =
        # nächste Stufe) und den State auch bei Fehlschlag speichern, damit die
        # Bremse den nächsten Lauf wirklich erreicht.
        _setze_backoff(state, fid, datetime.now(), erfolg=ok)
        fehler |= not ok
        state = _write_state(state, vorher)
        vorher = dict(state)
        if ok:
            # Nur bei Erfolg den Slot als erledigt markieren – sonst wird der
            # Sync beim nächsten Lauf erneut versucht (stabil bei Netz/503).
            setze_erledigt(state, fid, occ)
            state = _write_state(state, vorher)
            vorher = dict(state)

    return int(fehler)


if __name__ == "__main__":
    sys.exit(main())
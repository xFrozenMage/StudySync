#!/bin/bash
# Deinstalliert den StudySync wieder.
#
# Entfernt:
#   - LaunchAgent (Auto-Sync-Daemon)
#   - installierte App (/Applications/StudySync.app)
#   - venv (Python-Umgebung)
#   - gebaute App im app/build
#   - App-Ordner ~/Applications/StudySync.app
#
# Option:  MIT --alles  wird zusätzlich config.json, session.json und downloads/
#          gelöscht (eigene Daten). OHNE --alles bleiben deine Fächer/Downloads erhalten.

set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
UID_="$(id -u)"

echo "Deinstalliere StudySync aus: $HERE"

# 1) LaunchAgent stoppen + entfernen
LABEL="de.studysync.autosync"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
if [ -f "$PLIST" ]; then
    echo "[1/6] Stoppe Auto-Sync-Daemon ..."
    launchctl bootout "gui/$UID_/$LABEL" 2>/dev/null || launchctl unload "$PLIST" 2>/dev/null || true
    rm -f "$PLIST"
else
    echo "[1/6] LaunchAgent nicht vorhanden – übersprungen."
fi

# 2) App aus /Applications entfernen
for APPTARGET in "/Applications/StudySync.app" "$HOME/Applications/StudySync.app"; do
    if [ -d "$APPTARGET" ]; then
        echo "[2/6] Entferne $APPTARGET ..."
        # Vor dem Löschen das SMAppService-Login-Item deregistrieren – sonst
        # bliebe ein verwaister Eintrag in den Anmeldeobjekten zurück, der beim
        # nächsten Start eine nicht mehr vorhandene App öffnen will.
        if [ -f "$APPTARGET/Contents/MacOS/StudySync" ]; then
            "$APPTARGET/Contents/MacOS/StudySync" --login-item-unregister >/dev/null 2>&1 || true
        fi
        rm -rf "$APPTARGET"
    fi
done

# 3) Gebaute App im Projektordner entfernen
if [ -d "$HERE/app/build" ]; then
    echo "[3/6] Entferne app/build ..."
    rm -rf "$HERE/app/build"
fi

# 4) Python-Umgebung entfernen
if [ -d "$HERE/venv" ]; then
    echo "[4/6] Entferne venv ..."
    rm -rf "$HERE/venv"
fi

# 5) Logs entfernen
if [ -d "$HERE/logs" ]; then
    echo "[5/6] Entferne logs/ ..."
    rm -rf "$HERE/logs"
fi

# 6) Eigene Daten (nur mit --alles)
if [ "${1:-}" = "--alles" ]; then
    echo "[6/6] --alles: entferne config.json, session.json und downloads/ ..."
    rm -f "$HERE/config.json" "$HERE/session.json" "$HERE"/session_*.json "$HERE/config.json.bak" "$HERE"/config.json.bak-*
    rm -f "$HERE"/.datei_hashes.json{,.lock} "$HERE"/.http_meta.json{,.lock} "$HERE"/.endungen_cache.json{,.lock}
    rm -f "$HERE/.timeline_erstellt.json" "$HERE"/.dokumentziele.sqlite3* "$HERE/kladaba_katalog_cache.json" "$HERE/kladaba_katalog_cache.json.lock"
    rm -f "$HERE"/courses_*.json "$HERE"/lecturers_*.json "$HERE/config.json.lock" "$HERE/.autosync_ausgefuehrt.json.lock"
    rm -rf "$HERE/.navigation_cache" "$HERE/.limiter"
    rm -f "$HERE/.abgaben_bestaetigt.json" "$HERE/.abgaben_log.txt"
    rm -f "$HERE/.autosync_ausgefuehrt.json" "$HERE/autosync_log" 2>/dev/null || true
    rm -rf "$HERE/downloads"
else
    echo "[6/6] Ohne --alles: config.json, session.json und downloads/ bleiben erhalten."
    echo "      (Mit '--alles' würden auch deine Fächer/Downloads gelöscht.)"
fi

echo "Fertig. Der StudySync ist deinstalliert."
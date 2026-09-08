#!/bin/bash
# Deinstalliert den ILIAS-Downloader wieder.
#
# Entfernt:
#   - LaunchAgent (Auto-Sync-Daemon)
#   - installierte App (/Applications/IliasDownloader.app)
#   - venv (Python-Umgebung)
#   - gebaute App im app/build
#   - App-Ordner ~/Applications/IliasDownloader.app
#
# Option:  MIT --alles  wird zusätzlich config.json, session.json und downloads/
#          gelöscht (eigene Daten). OHNE --alles bleiben deine Fächer/Downloads erhalten.

set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
UID_="$(id -u)"

echo "Deinstalliere ILIAS-Downloader aus: $HERE"

# 1) LaunchAgent stoppen + entfernen
LABEL="de.iliasdownloader.autosync"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
if [ -f "$PLIST" ]; then
    echo "[1/6] Stoppe Auto-Sync-Daemon ..."
    launchctl bootout "gui/$UID_/$LABEL" 2>/dev/null || launchctl unload "$PLIST" 2>/dev/null || true
    rm -f "$PLIST"
else
    echo "[1/6] LaunchAgent nicht vorhanden – übersprungen."
fi

# 2) App aus /Applications entfernen
for APPTARGET in "/Applications/IliasDownloader.app" "$HOME/Applications/IliasDownloader.app"; do
    if [ -d "$APPTARGET" ]; then
        echo "[2/6] Entferne $APPTARGET ..."
        # Vor dem Löschen das SMAppService-Login-Item deregistrieren – sonst
        # bliebe ein verwaister Eintrag in den Anmeldeobjekten zurück, der beim
        # nächsten Start eine nicht mehr vorhandene App öffnen will.
        if [ -f "$APPTARGET/Contents/MacOS/IliasDownloader" ]; then
            "$APPTARGET/Contents/MacOS/IliasDownloader" --login-item-unregister >/dev/null 2>&1 || true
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
    rm -f "$HERE/config.json" "$HERE/session.json"
    rm -f "$HERE/.abgaben_bestaetigt.json" "$HERE/.abgaben_log.txt"
    rm -f "$HERE/.autosync_ausgefuehrt.json" "$HERE/autosync_log" 2>/dev/null || true
    rm -rf "$HERE/downloads"
else
    echo "[6/6] Ohne --alles: config.json, session.json und downloads/ bleiben erhalten."
    echo "      (Mit '--alles' würden auch deine Fächer/Downloads gelöscht.)"
fi

echo "Fertig. Der ILIAS-Downloader ist deinstalliert."
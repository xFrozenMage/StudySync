#!/bin/bash
# 1) Entpacke dieses ZIP nach ~/Desktop/Ilias\ Original (oder wo du es hinlegst).
# 2) Stelle sicher, dass du eine ILIAS-Session hast (Uni Freiburg) – führe das Skript
#    im Terminal aus:
#
#     cd ~/Desktop/"Ilias Original"
#     chmod +x install.sh && ./install.sh
#
# Das Skript baut venv + Playwright + App (Auto-Sync läuft in der App).

set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
echo "Installiere in: $HERE"

# 1) Python-Umgebung
if [ ! -d "$HERE/venv" ]; then
    echo "[1/4] Erstelle Python-Umgebung (venv) ..."
    python3 -m venv "$HERE/venv"
    "$HERE/venv/bin/pip" install --upgrade pip >/dev/null
    "$HERE/venv/bin/pip" install -r "$HERE/requirements.txt"
    echo "[1/4] Playwright-Chromium wird heruntergeladen ..."
    "$HERE/venv/bin/playwright" install chromium
else
    echo "[1/4] venv existiert bereits – überspringe Install."
fi

# 2) App bauen (Info.plist wird mit THIS projectDir gesetzt)
echo "[2/4] Baue App ..."
"$HERE/app/build_app.sh"

# 3) Kein Auto-Sync-Daemon mehr: Der Sync läuft ausschließlich in der App
#    (Login-Item + 30s-Timer). Ein evtl. vorhandener Rest-LaunchAgent aus
#    früheren Versionen wird entfernt.
LABEL="de.studysync.autosync"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
if [ -f "$PLIST" ]; then
    echo "[3/4] Entferne alten Auto-Sync-Daemon (Rest aus früherer Version) ..."
    launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || launchctl unload "$PLIST" 2>/dev/null || true
    rm -f "$PLIST"
else
    echo "[3/4] Kein Auto-Sync-Daemon vorhanden – übersprungen."
fi

echo "[4/4] Fertig!"
# Bug 119: Der genannte Pfad muss dem des Build-Skripts entsprechen –
# ohne Schreibrecht in /Applications landet die App in ~/Applications.
if [ -w "/Applications" ]; then
    ZIEL="/Applications/StudySync.app"
else
    ZIEL="$HOME/Applications/StudySync.app"
fi
echo "     Öffne die App jetzt mit:  open '$ZIEL'"
echo "     (Beim ersten Start: Rechtsklick > Öffnen, da nicht notarisiert.)"
echo "     Danach in den Einstellungen Auto-Login + Fächer/Zeiten einrichten."
echo "     Automatischer Sync läuft über die App (Login-Item), kein separater Daemon."
#!/bin/bash
# 1) Entpacke dieses ZIP nach ~/Desktop/Ilias\ Original (oder wo du es hinlegst).
# 2) Stelle sicher, dass du eine ILIAS-Session hast (Uni Freiburg) – führe das Skript
#    im Terminal aus:
#
#     cd ~/Desktop/"Ilias Original"
#     chmod +x install.sh && ./install.sh
#
# Das Skript baut venv + Playwright + App + LaunchAgent (Auto-Sync).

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

# 3) LaunchAgent (Auto-Sync-Daemon) einrichten
LABEL="de.iliasdownloader.autosync"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
if [ ! -f "$PLIST" ]; then
    echo "[3/4] Richte Auto-Sync-Daemon ein ..."
    cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>$LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>$HERE/venv/bin/python</string>
        <string>$HERE/autosync_daemon.py</string>
    </array>
    <key>KeepAlive</key><true/>
    <key>RunAtLoad</key><true/>
    <key>ThrottleInterval</key><integer>30</integer>
    <key>StandardOutPath</key><string>$HERE/logs/launchagent.log</string>
    <key>StandardErrorPath</key><string>$HERE/logs/launchagent.log</string>
    <key>WorkingDirectory</key><string>$HERE</string>
</dict>
</plist>
EOF
    mkdir -p "$HERE/logs"
    # Moderne, nicht-deprecatete launchctl-Syntax (gui-Domain).
    launchctl bootout "gui/$(id -u)/de.iliasdownloader.autosync" 2>/dev/null || true
    launchctl bootstrap "gui/$(id -u)" "$PLIST" 2>/dev/null || launchctl load "$PLIST"
else
    echo "[3/4] LaunchAgent existiert bereits – nicht überschrieben."
fi

echo "[4/4] Fertig!"
echo "     Öffne die App jetzt mit:  open '/Applications/IliasDownloader.app'"
echo "     (Beim ersten Start: Rechtsklick > Öffnen, da nicht notarisiert.)"
echo "     Danach in den Einstellungen Auto-Login + Fächer/Zeiten einrichten."
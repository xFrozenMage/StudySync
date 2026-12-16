#!/bin/bash
# Installiert StudySync aus diesem Ordner: Python-Umgebung, App-Bundle und die
# App in /Applications (oder ~/Applications).
#
# Aufruf:  ./install.sh
#
# Voraussetzungen: macOS 14+, Xcode Command Line Tools, Python 3.10+.
# Das Skript prüft sie vorab und sagt, was fehlt.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
echo "Installiere in: $HERE"

pruefe_voraussetzungen() {
    local fehler=0 major

    major="$(sw_vers -productVersion 2>/dev/null | cut -d. -f1 || echo 0)"
    case "$major" in
        ''|*[!0-9]*) major=0 ;;
    esac
    if [ "$major" -lt 14 ]; then
        echo "StudySync braucht macOS 14 oder neuer (gefunden: $(sw_vers -productVersion 2>/dev/null || echo unbekannt))." >&2
        fehler=1
    fi

    if ! xcode-select -p >/dev/null 2>&1 || ! command -v swift >/dev/null 2>&1; then
        echo "Die Xcode Command Line Tools fehlen oder sind nicht ausgewählt." >&2
        echo "   Installieren mit:  xcode-select --install" >&2
        echo "   Danach dieses Skript erneut starten." >&2
        fehler=1
    fi

    # Ohne Netz scheitert pip ohnehin – die Warnung erspart die Suche nach dem
    # Grund, wenn die Fehlermeldung später nur „Could not find a version“ sagt.
    if ! curl -sSf -m 10 -o /dev/null https://pypi.org/simple/ 2>/dev/null; then
        echo "Warnung: pypi.org ist nicht erreichbar. Die Python-Pakete lassen sich" >&2
        echo "         dann nicht laden – bitte Internetverbindung prüfen." >&2
    fi

    return "$fehler"
}

echo "[1/4] Prüfe Voraussetzungen ..."
pruefe_voraussetzungen

# Alten Auto-Sync-Daemon aus früheren Versionen entfernen: Der Sync läuft
# inzwischen ausschließlich in der App (Login-Item + Timer).
LABEL="de.studysync.autosync"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
if [ -f "$PLIST" ]; then
    echo "      Entferne alten Auto-Sync-Daemon ..."
    launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || launchctl unload "$PLIST" 2>/dev/null || true
    rm -f "$PLIST"
fi

echo "[2/4] Python-Umgebung einrichten ..."
bash "$HERE/app/install_engine.sh" "$HERE"

echo "[3/4] App bauen und installieren ..."
"$HERE/app/build_app.sh"

echo "[4/4] Fertig."
if [ "${STUDYSYNC_BUILD_ONLY:-0}" = 1 ]; then
    # Nur bauen (Selbstupdate, Tests): Die App liegt dann im Projektordner.
    echo "      Gebaut (nicht installiert): $HERE/app/build/StudySync.app"
    exit 0
fi
# Bug 119: Der genannte Pfad muss dem des Build-Skripts entsprechen –
# ohne Schreibrecht in /Applications landet die App in ~/Applications.
if [ -w "/Applications" ]; then
    ZIEL="/Applications/StudySync.app"
else
    ZIEL="$HOME/Applications/StudySync.app"
fi
echo "      Starten mit:  open '$ZIEL'"
echo "      Beim ersten Start führt die App durch die Einrichtung (RZ-Login, Fächer)."
echo "      Wichtig: Diesen Projektordner nicht verschieben oder umbenennen –"
echo "      die App startet die Engine über $HERE/venv/bin/python."
echo "      Nach einem Umzug: ./install.sh erneut ausführen."

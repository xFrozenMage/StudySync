#!/bin/bash
# Installiert StudySync aus diesem Ordner: Python-Umgebung, App-Bundle und die
# App in /Applications (oder ~/Applications).
#
# Aufruf:  ./install.sh        (oder Doppelklick auf Installieren.command)
#
# Voraussetzungen: macOS 14+, Xcode Command Line Tools, Python 3.10+.
# Fehlendes wird erklärt und – im Terminal – auf Wunsch direkt installiert.
# Jeder Lauf schreibt sein Protokoll nach logs/install.log und kann nach einem
# Abbruch einfach neu gestartet werden (erledigte Schritte werden übersprungen).
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
cd "$HERE"
echo "Installiere in: $HERE"

mkdir -p "$HERE/logs"
# Alles mitschreiben, damit man nach einem Fehler nachsehen kann. Schlägt das
# Mitschreiben fehl (z. B. voller Datenträger), läuft die Installation trotzdem.
if [ -w "$HERE/logs" ]; then
    exec > >(tee "$HERE/logs/install.log") 2>&1
fi

# Bei dennoch auftretenden Fehlern (Build, pip, Playwright …) soll nicht nur ein
# nackter Exit-Code stehen bleiben.
schritt="Vorbereitung"
schritt_fehler() {
    local code=$?
    echo >&2
    echo "✗ Abgebrochen in Schritt „$schritt“ (Code $code, Zeile $1)." >&2
    echo "  Häufigste Ursache: Netzwerk oder ein abgebrochener Download. Einfach" >&2
    echo "  beheben und dieses Skript erneut starten – bereits Erledigtes wird" >&2
    echo "  übersprungen. Vollständiges Protokoll: $HERE/logs/install.log" >&2
}
trap 'schritt_fehler $LINENO' ERR

# Fragt im Terminal nach Ja/Nein (Enter = Ja). Ohne Terminal gibt es kein
# Nachfragen.
frage_ja() {
    local antwort
    printf '%s [J/n] ' "$1"
    read -r antwort || return 1
    case "$antwort" in
        ""|j|J|ja|Ja|JA) return 0 ;;
        *) return 1 ;;
    esac
}

warte_auf_clt() {
    echo "   Warte auf die Installation der Command Line Tools (kann 10–30 Minuten dauern)."
    echo "   Abbrechen mit Strg+C."
    local versuche=0
    while ! { xcode-select -p >/dev/null 2>&1 && swift --version >/dev/null 2>&1; }; do
        versuche=$((versuche + 1))
        if [ "$versuche" -gt 540 ]; then
            echo "   Nach 45 Minuten immer noch nicht fertig – bitte später erneut starten." >&2
            exit 1
        fi
        sleep 5
        printf '.'
    done
    echo
    echo "   Command Line Tools sind installiert."
}

pruefe_voraussetzungen() {
    local major

    major="$(sw_vers -productVersion 2>/dev/null | cut -d. -f1 || echo 0)"
    case "$major" in
        ''|*[!0-9]*) major=0 ;;
    esac
    if [ "$major" -lt 14 ]; then
        echo "StudySync braucht macOS 14 oder neuer (gefunden: $(sw_vers -productVersion 2>/dev/null || echo unbekannt))." >&2
        exit 1
    fi

    if ! xcode-select -p >/dev/null 2>&1 || ! command -v swift >/dev/null 2>&1; then
        echo "Die Xcode Command Line Tools fehlen oder sind nicht ausgewählt."
        if [ -t 0 ] && frage_ja "   Jetzt installieren?"; then
            xcode-select --install >/dev/null 2>&1 || true
            warte_auf_clt
        else
            echo "   Installieren mit:  xcode-select --install" >&2
            echo "   Danach dieses Skript erneut starten." >&2
            exit 1
        fi
    fi

    # Ohne Netz scheitert pip ohnehin – die Warnung erspart die Suche nach dem
    # Grund, wenn die Fehlermeldung später nur „Could not find a version“ sagt.
    if ! curl -sSf -m 10 -o /dev/null https://pypi.org/simple/ 2>/dev/null; then
        echo "Warnung: pypi.org ist nicht erreichbar. Die Python-Pakete lassen sich"
        echo "         dann nicht laden – bitte Internetverbindung prüfen."
    fi
}

echo "[1/4] Prüfe Voraussetzungen ..."
schritt="Voraussetzungen prüfen"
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
schritt="Python-Umgebung einrichten"
bash "$HERE/app/install_engine.sh" "$HERE"

echo "[3/4] App bauen und installieren ..."
schritt="App bauen und installieren"
"$HERE/app/build_app.sh"

schritt="Abschluss"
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

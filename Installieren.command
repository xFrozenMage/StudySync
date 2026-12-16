#!/bin/bash
# Doppelklick-Installer für StudySync.
#
# Im Finder doppelklicken (oder ./Installieren.command im Terminal): öffnet ein
# Terminal, installiert StudySync über install.sh und hält das Fenster am Ende
# offen, damit man Erfolg oder Fehlermeldung lesen kann.
#
# Alles Weitere (Voraussetzungen prüfen, Python wählen, Pakete laden, bauen,
# installieren) macht install.sh – hier steht nur die "Hülle" für Doppelklick
# und Fehleranzeige.
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
cd "$HERE" || exit 1

if [ ! -f "$HERE/install.sh" ] || [ ! -f "$HERE/run.py" ] || [ ! -d "$HERE/app" ]; then
    echo "Dieser Ordner ist kein vollständiges StudySync-Projekt."
    echo "Bitte das ganze Repository klonen:"
    echo "  git clone https://github.com/xFrozenMage/StudySync.git"
    echo "  cd StudySync"
    echo "  ./Installieren.command"
    status=1
else
    bash "$HERE/install.sh"
    status=$?

    echo
    if [ "$status" -eq 0 ]; then
        echo "StudySync ist installiert."
        if [ "${STUDYSYNC_BUILD_ONLY:-0}" != 1 ] && [ -t 0 ]; then
            if [ -w "/Applications" ]; then
                ZIEL="/Applications/StudySync.app"
            else
                ZIEL="$HOME/Applications/StudySync.app"
            fi
            printf "StudySync jetzt öffnen? [J/n] "
            if read -r antwort; then
                case "$antwort" in
                    n|N|nein|Nein) ;;
                    *) open "$ZIEL" ;;
                esac
            fi
        fi
    else
        echo "Die Installation ist fehlgeschlagen (Code $status)."
        echo "Oben steht bei „✗ Abgebrochen in Schritt …“, wo es gehakt hat."
        echo "Ursache beheben und diesen Launcher einfach erneut starten –"
        echo "bereits erledigte Schritte werden übersprungen."
        echo "Vollständiges Protokoll: $HERE/logs/install.log"
    fi
fi

# Terminal-Fenster offen halten, damit die Meldung nicht sofort verschwindet.
if [ -t 0 ]; then
    echo
    printf "Zum Schließen eine Taste drücken … "
    read -r -n 1 -s || true
    echo
fi
exit "$status"

#!/bin/bash
# StudySync – Gesamtcode-Sammler
#
# Fasst den kompletten Quellcode des Projekts (Python, Swift, Shell) in
# EINE Datei zusammen. Vor jeder Datei steht ein Kommentar mit dem Namen
# und Pfad der jeweiligen Quelldatei.
#
#   Aufruf:            ./gather_code.sh
#   Anderes Ziel:      ./gather_code.sh /pfad/zur/ausgabe.txt
#   Standard-Ziel:     ~/Desktop/Studysync_Gesamtcode.txt  (wird überschrieben)
#
# Grundlage ist `git ls-files` – venv/, build/, __pycache__ und Co. landen
# so gar nicht erst in der Ausgabe. Tests sind enthalten; falls nicht
# gewünscht, in der Schleife „tests/" ergänzen:
#     git ls-files -z '*.py' '*.swift' '*.sh' | grep -z -v '^tests/'

set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ZIEL="${1:-$HOME/Desktop/Studysync_Gesamtcode.txt}"

# Komplett überschreiben statt anhängen.
rm -f "$ZIEL"

anzahl=0
{
    echo "# ===================================================================="
    echo "# StudySync – Gesamtcode (alle .py-, .swift- und .sh-Dateien)"
    echo "# Erzeugt von gather_code.sh am $(date '+%Y-%m-%d %H:%M:%S')"
    echo "# ===================================================================="
    echo

    while IFS= read -r datei; do
        [ -f "$HERE/$datei" ] || continue
        case "$datei" in
            *.swift) c="//" ;;
            *)       c="#"  ;;   # .py, .sh
        esac
        echo "$c ===================================================================="
        echo "$c Datei: $datei"
        echo "$c ===================================================================="
        echo
        cat "$HERE/$datei"
        echo
        echo
        anzahl=$((anzahl + 1))
    done < <(git -C "$HERE" ls-files '*.py' '*.swift' '*.sh' | LC_ALL=C sort)
} > "$ZIEL"

zeilen=$(wc -l < "$ZIEL" | tr -d ' ')
echo "$anzahl Dateien ($zeilen Zeilen) → $ZIEL"

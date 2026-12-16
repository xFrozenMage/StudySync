#!/bin/bash
# Richtet die Python-Umgebung ein: venv + Playwright-Chromium.
#
# Aufruf: install_engine.sh <projektordner> [venv-pfad]
#
# Der venv-Pfad ist normalerweise <projekt>/venv, weil die App die Engine fest
# über <projekt>/venv/bin/python startet (EngineClient.swift). Der zweite
# Parameter existiert nur für Tests.
set -euo pipefail

projekt="${1:?Projektordner fehlt}"
umgebung="${2:-$projekt/venv}"
if [ -z "$umgebung" ] || [ "$umgebung" = "/" ]; then
    echo "Ungültiger venv-Pfad: '$umgebung'" >&2
    exit 1
fi

# Playwright 1.62 aus requirements.txt gibt es erst ab Python 3.10. Auf einem
# frischen Mac ist `python3` aber /usr/bin/python3 = 3.9.6 – pip bricht dort mit
# einer langen Liste nicht passender Versionen ab. Deshalb wird der Interpreter
# hier bewusst gewählt, statt sich auf PATH zu verlassen.
python_ist_geeignet() {
    "$1" - >/dev/null 2>&1 <<'PY'
import sys
raise SystemExit(0 if sys.version_info >= (3, 10) else 1)
PY
}

finde_python() {
    local kandidat
    for kandidat in "${STUDYSYNC_PYTHON:-}" python3.13 python3.12 python3.11 python3.10 python3; do
        [ -n "$kandidat" ] || continue
        command -v "$kandidat" >/dev/null 2>&1 || continue
        if python_ist_geeignet "$kandidat"; then
            printf '%s' "$kandidat"
            return 0
        fi
    done
    return 1
}

# Bis zu drei Versuche – ein abgebrochener Paket- oder Browser-Download ist der
# häufigste Grund, warum eine Installation mittendrin scheitert.
mit_wiederholung() {
    local beschreibung="$1"
    shift
    local versuch
    for versuch in 1 2 3; do
        if "$@"; then return 0; fi
        if [ "$versuch" -lt 3 ]; then
            echo "   $beschreibung fehlgeschlagen (Versuch $versuch/3) – neuer Versuch in 3 s …"
            sleep 3
        fi
    done
    echo "   $beschreibung endgültig fehlgeschlagen." >&2
    return 1
}

frage_ja() {
    local antwort
    printf '%s [J/n] ' "$1"
    read -r antwort || return 1
    case "$antwort" in
        ""|j|J|ja|Ja|JA) return 0 ;;
        *) return 1 ;;
    esac
}

python="$(finde_python || true)"

if [ -z "$python" ] && [ -t 0 ]; then
    echo "   StudySync braucht Python 3.10 oder neuer."
    if command -v python3 >/dev/null 2>&1; then
        echo "   Gefunden: $(command -v python3) ($(python3 --version 2>&1))"
    else
        echo "   Gefunden: kein python3"
    fi
    if [ -t 0 ] && command -v brew >/dev/null 2>&1 \
        && frage_ja "   Jetzt mit Homebrew installieren (brew install python)?"; then
        brew install python
        python="$(finde_python || true)"
    fi
    if [ -z "$python" ] && [ -t 0 ] \
        && frage_ja "   Python-Downloadseite im Browser öffnen?"; then
        open "https://www.python.org/downloads/macos/"
        echo "   Installiere Python und starte die Installation danach erneut."
        exit 1
    fi
fi

if [ -z "$python" ]; then
    echo "StudySync braucht Python 3.10 oder neuer." >&2
    if command -v python3 >/dev/null 2>&1; then
        echo "   Gefunden: $(command -v python3) ($(python3 --version 2>&1))" >&2
    else
        echo "   Gefunden: kein python3" >&2
    fi
    echo "   Installiere Python zum Beispiel mit:" >&2
    echo "     brew install python" >&2
    echo "   oder von https://www.python.org/downloads/macos/" >&2
    echo "   Danach dieses Skript erneut starten." >&2
    exit 1
fi

# Eine vorhandene Umgebung kann von einem früheren Lauf mit zu altem Python
# stammen (etwa 3.9 aus den Command Line Tools). Sie wird ersetzt, damit nicht
# beim Paket-Installieren wieder dieselbe Fehlermeldung auftaucht.
if [ -x "$umgebung/bin/python" ] && ! python_ist_geeignet "$umgebung/bin/python"; then
    echo "   Vorhandene Umgebung ist zu alt ($("$umgebung/bin/python" --version 2>&1)) – wird neu angelegt."
    rm -rf "$umgebung"
fi

if [ ! -x "$umgebung/bin/python" ]; then
    echo "   Python-Umgebung anlegen mit $python ($("$python" --version 2>&1)) ..."
    "$python" -m venv "$umgebung"
fi

echo "   Python-Pakete installieren ..."
# Ein zu alter pip ist kein Beinbruch (die Paketinstallation unten reicht) –
# deshalb hier keine harte Fehlerbremse.
"$umgebung/bin/python" -m pip install --quiet --upgrade pip || \
    echo "   (pip-Aktualisierung übersprungen)"
mit_wiederholung "Python-Pakete installieren" \
    "$umgebung/bin/python" -m pip install --quiet -r "$projekt/requirements.txt"

echo "   Chromium für Playwright laden (beim ersten Mal ca. 150 MB) ..."
mit_wiederholung "Chromium laden" \
    "$umgebung/bin/python" -m playwright install chromium

# Letzte Probe: importiert die Engine wirklich? Fängt fehlende Pakete hier ab,
# statt später in der App.
"$umgebung/bin/python" "$projekt/run.py" --help >/dev/null
echo "   Python-Umgebung fertig: $umgebung"

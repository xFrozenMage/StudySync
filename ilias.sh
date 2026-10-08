#!/bin/bash
# StudySync Start – funktioniert aus jedem Arbeitsverzeichnis.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
cd "$HERE"
exec "$HERE/venv/bin/python" "$HERE/run.py" "$@"

#!/bin/bash
set -euo pipefail
projekt="$1"
umgebung="${2:-$projekt/venv}"
if [ ! -x "$umgebung/bin/python" ]; then
    python3 -m venv "$umgebung"
fi
"$umgebung/bin/python" -m pip install -r "$projekt/requirements.txt"
"$umgebung/bin/python" -m playwright install chromium
"$umgebung/bin/python" "$projekt/run.py" --help >/dev/null

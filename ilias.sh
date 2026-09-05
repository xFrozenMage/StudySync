#!/bin/bash
# ILIAS-Downloader Start
cd "$(dirname "$0")"
exec ./venv/bin/python run.py "$@"
#!/bin/bash
# StudySync Start
cd "$(dirname "$0")"
exec ./venv/bin/python run.py "$@"
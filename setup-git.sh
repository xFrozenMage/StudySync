#!/usr/bin/env bash
# setup-git.sh – macht einen bestehenden StudySync-Ordner (ZIP-Download)
# zu einem Git-Checkout von origin/main, damit das Auto-Update funktioniert.
# Lokale Dateien wie config.json, Zugangsdaten und Downloads bleiben erhalten.
set -euo pipefail

REPO_URL="https://github.com/xFrozenMage/StudySync.git"
DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$DIR"

if [ -d .git ]; then
  echo "Schon ein Git-Repo – nichts zu tun."
  git remote -v
  exit 0
fi

echo "Sichere lokale Dateien …"
BAK="$DIR/.vor-git-backup-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$BAK"
for f in config.json config.json.bak session.json; do
  [ -f "$f" ] && cp "$f" "$BAK/" || true
done
for f in session_*.json courses_*.json lecturers_*.json; do
  [ -f "$f" ] && cp "$f" "$BAK/" || true
done
echo "Backup in: $BAK"

echo "Lade Repo-Stand von origin/main …"
TMP="$(mktemp -d)"
git clone --quiet "$REPO_URL" "$TMP/repo"

# .git in den bestehenden Ordner übernehmen, ohne Dateien zu überschreiben
mv "$TMP/repo/.git" "$DIR/.git"
rm -rf "$TMP"

# Arbeitskopie auf origin/main setzen. Lokale Änderungen an getrackten Dateien
# werden verworfen, ungetrackte Dateien (config, Downloads, venv) bleiben.
git fetch --quiet origin
git reset --quiet --mixed origin/main
git checkout --quiet -- . 2>/dev/null || true
git branch -f main origin/main >/dev/null 2>&1 || true
git checkout --quiet main 2>/dev/null || true
git branch --set-upstream-to=origin/main main >/dev/null 2>&1 || true

echo "Fertig. Repo: $(git rev-parse --short HEAD) auf main."
echo "Bitte die StudySync-App einmal neu starten. Danach zeigt das Menü Updates an."

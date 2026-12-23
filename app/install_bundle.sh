#!/bin/bash
set -euo pipefail
BUNDLE="$1"
APP_DIR="$(cd "$(dirname "$0")" && pwd)"
echo "[3/3] App installieren ..."
INSTALL="/Applications/StudySync.app"
ALT_INSTALL="$HOME/Applications/StudySync.app"
TARGET=""
if [ -n "${STUDYSYNC_INSTALL_TARGET:-}" ]; then
    TARGET="$STUDYSYNC_INSTALL_TARGET"
elif [ -w "/Applications" ]; then
    TARGET="$INSTALL"
elif [ -d "$HOME/Applications" ]; then
    TARGET="$ALT_INSTALL"
else
    mkdir -p "$HOME/Applications" && TARGET="$ALT_INSTALL"
fi
# Erst vollständig vorbereiten und signieren. Bei einem Build-/Signaturfehler
# bleiben die installierte App und ihr laufender Prozess verfügbar.
STAGING="$(mktemp -d "$TARGET.new.XXXXXXXX")"
trap 'rm -rf "$STAGING"' EXIT
ditto "$BUNDLE" "$STAGING"
# Die Build-Kopie trägt eine eigene Bundle-ID (de.studysync.dev), damit sie
# nicht mit der installierten App um Anmeldeobjekt und TCC-Berechtigungen
# konkurriert. Für die Installation gilt wieder die feste Identität.
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier de.studysync" "$STAGING/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleURLTypes:0:CFBundleURLSchemes:0 studysync" "$STAGING/Contents/Info.plist"
PREVIOUS="${STUDYSYNC_INSTALL_PREVIOUS:-$TARGET.old}"
# Cleanup vor dem Signieren: xattr/resource-forks und .DS_Store verhindern sonst
# die Codesignierung ("resource fork ... not allowed").
xattr -cr "$STAGING" >/dev/null 2>&1 || true
find "$STAGING" -name ".DS_Store" -delete 2>/dev/null || true
# Ohne gültige Signatur verweigert das Benachrichtigungs- und Berechtigungs-
# system die Zustellung (UN- und EventKit/TCC-Anfragen). Gemeinsame
# Signierlogik mit build_app.sh, damit Build- und Installationskopie dieselbe
# stabile Identität haben.
bash "$APP_DIR/sign_bundle.sh" "$STAGING"
# Eine laufende Instanz darf ihr Bundle nicht unter den Füßen verlieren:
# macOS kann ihr danach trotz bestehender Freigabe Dateizugriffe verweigern.
WAR_AKTIV=0
if pgrep -x -u "$(id -u)" StudySync >/dev/null; then
    WAR_AKTIV=1
    pkill -TERM -x -u "$(id -u)" StudySync || true
    for _ in {1..20}; do
        pgrep -x -u "$(id -u)" StudySync >/dev/null || break
        sleep 0.5
    done
    if pgrep -x -u "$(id -u)" StudySync >/dev/null; then
        echo "StudySync konnte nicht beendet werden. Installation abgebrochen."
        exit 1
    fi
fi
rm -rf "$PREVIOUS"
if [ -e "$TARGET" ]; then
    mv "$TARGET" "$PREVIOUS"
fi
if ! mv "$STAGING" "$TARGET"; then
    if [ -e "$PREVIOUS" ]; then
        mv "$PREVIOUS" "$TARGET"
    fi
    exit 1
fi
if [ "${STUDYSYNC_KEEP_PREVIOUS:-0}" != 1 ]; then rm -rf "$PREVIOUS"; fi
lsregister="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
"$lsregister" -u "$TARGET" >/dev/null 2>&1 || true
"$lsregister" -f "$TARGET" >/dev/null 2>&1 || true

# Teilen-Erweiterung bei pluginkit anmelden und aktivieren, damit sie sofort im
# macOS-Teilen-Menü auftaucht (ohne Umweg über die Systemeinstellungen).
if [ -d "$TARGET/Contents/PlugIns/AblageShare.appex" ] && [ -x /usr/bin/pluginkit ]; then
    /usr/bin/pluginkit -a "$TARGET/Contents/PlugIns/AblageShare.appex" >/dev/null 2>&1 || true
    /usr/bin/pluginkit -e use -i "de.studysync.ablage-share" >/dev/null 2>&1 || true
fi

# Das Selbstupdate übernimmt Neustart und Health-Check selbst.
if [ "$WAR_AKTIV" = 1 ] && [ "${STUDYSYNC_INSTALL_RESTART:-1}" = 1 ]; then
    open "$TARGET"
fi

echo "[3/3] Fertig: $BUNDLE"
echo "Installed: $TARGET"
echo "Starten mit: open \"$TARGET\""

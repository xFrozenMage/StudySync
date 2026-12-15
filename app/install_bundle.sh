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
PREVIOUS="${STUDYSYNC_INSTALL_PREVIOUS:-$TARGET.old}"
# Cleanup vor dem Signieren: xattr/resource-forks und .DS_Store verhindern sonst
# die Codesignierung ("resource fork ... not allowed").
xattr -cr "$STAGING" >/dev/null 2>&1 || true
find "$STAGING" -name ".DS_Store" -delete 2>/dev/null || true
# Ohne gültige Signatur verweigert das Benachrichtigungs- und Berechtigungs-
# system die Zustellung (UN- und EventKit/TCC-Anfragen). Bevorzugt ein
# vorhandenes Apple-Development-Zertifikat, sonst ad-hoc.
DEV_ZERT="$(security find-identity -v -p codesigning 2>/dev/null | grep -o '"[^"]*Apple Development[^"]*"' | head -1 | tr -d '"' || true)"
APPEX="$STAGING/Contents/PlugIns/AblageShare.appex"
# Erst die Teilen-Erweiterung mit ihren Sandbox-Entitlements signieren, dann das
# äußere Bundle. Das äußere Bundle wird bewusst ohne --deep signiert: --deep
# würde die Erweiterung neu signieren und dabei ihre Entitlements verlieren.
signiere() {
    local ident="$1"
    if [ -d "$APPEX" ]; then
        codesign --force --sign "$ident" \
            --entitlements "$APP_DIR/AblageShare/AblageShare.entitlements" \
            "$APPEX" >/dev/null 2>&1 || return 1
    fi
    codesign --force --sign "$ident" "$STAGING" >/dev/null 2>&1 || return 1
    codesign --verify --deep --strict "$STAGING" >/dev/null 2>&1 || return 1
}
if [ -n "$DEV_ZERT" ]; then
    if signiere "$DEV_ZERT"; then
        echo "   signiert mit Developer-Zertifikat"
    else
        # Bug 106: Fehler nicht mit || true verschlucken – die Signatur wird
        # danach verifiziert und ein Scheitern bricht den Build ab.
        echo "   Signatur mit Zertifikat fehlgeschlagen => ad-hoc"
        signiere - || { echo "   Signatur fehlgeschlagen"; exit 1; }
        echo "   ad-hoc signiert und verifiziert"
    fi
else
    signiere - || { echo "   Signatur fehlgeschlagen"; exit 1; }
    echo "   kein Zertifikat => ad-hoc signiert und verifiziert"
fi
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

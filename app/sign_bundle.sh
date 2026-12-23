#!/bin/bash
# Signiert ein StudySync.app-Bundle (Teilen-Erweiterung zuerst, dann das
# äußere Bundle). Bevorzugt ein vorhandenes Apple-Development-Zertifikat,
# sonst ad-hoc.
#
# Warum auch die Build-Kopie (app/build/StudySync.app) signiert wird: Ohne
# Signatur bekommt die App auf Apple Silicon nur die Linker-Ad-hoc-Signatur
# mit wechselnder cdhash. Jeder Lauf einer solchen Kopie gilt für macOS/TCC
# als eine neue App und fragt alle Ordner-, Erinnerungs- und
# Benachrichtigungs-Berechtigungen erneut ab. Mit demselben Zertifikat wie
# die installierte App teilen beide Kopien dieselbe stabile Identität.
set -euo pipefail

BUNDLE="${1:?Bundle-Pfad fehlt}"
APP_DIR="$(cd "$(dirname "$0")" && pwd)"
APPEX="$BUNDLE/Contents/PlugIns/AblageShare.appex"

# xattr/resource-forks und .DS_Store verhindern sonst die Codesignierung
# ("resource fork, Finder information, or similar detritus not allowed") –
# besonders, wenn der Projektordner in ~/Documents liegt.
xattr -cr "$BUNDLE" >/dev/null 2>&1 || true
find "$BUNDLE" -name ".DS_Store" -delete 2>/dev/null || true

DEV_ZERT="${STUDYSYNC_SIGN_IDENTITY:-}"
if [ -z "$DEV_ZERT" ]; then
    DEV_ZERT="$(security find-identity -v -p codesigning 2>/dev/null | grep -o '"[^"]*Apple Development[^"]*"' | head -1 | tr -d '"' || true)"
fi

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
    codesign --force --sign "$ident" "$BUNDLE" >/dev/null 2>&1 || return 1
    codesign --verify --deep --strict "$BUNDLE" >/dev/null 2>&1 || return 1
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

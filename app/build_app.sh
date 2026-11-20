#!/bin/bash
# Baut die StudySync-App (dünner SwiftUI-Wrapper um run.py).
# Verwendung: ./build_app.sh
set -euo pipefail

PROJEKT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_DIR="$(cd "$(dirname "$0")" && pwd)"
BUILD_DIR="$APP_DIR/build"
BUNDLE="$BUILD_DIR/StudySync.app"
CONTENT="$BUNDLE/Contents"

echo "[1/3] Swift-Build (Release) ..."
cd "$APP_DIR"
swift build -c release

BIN="$(swift build -c release --show-bin-path)/StudySync"

echo "[2/3] App-Bundle anlegen ..."
rm -rf "$BUNDLE"
mkdir -p "$CONTENT/MacOS" "$CONTENT/Resources"
cp "$BIN" "$CONTENT/MacOS/StudySync"

# App-Icon generieren (aus make_icon.swift), falls noch nicht vorhanden
if [ ! -f "$APP_DIR/icon/AppIcon.icns" ]; then
    # Nur erzeugen, wenn es keine 1024er-Vorlage gibt: make_icon schreibt in
    # dieselbe Datei und würde ein mitgebrachtes Logo wieder überschreiben.
    if [ ! -f "$APP_DIR/icon/AppIcon-1024.png" ]; then
        echo "   Icon erzeugen ..."
        BIN_DIR="$(swift build -c release --show-bin-path)"
        swiftc "$APP_DIR/make_icon.swift" -o "$BIN_DIR/make_icon" 2>/dev/null || true
        if [ -x "$BIN_DIR/make_icon" ]; then
            "$BIN_DIR/make_icon" "$APP_DIR/icon/AppIcon-1024.png"
        fi
    fi
    (cd "$APP_DIR/icon" && rm -rf AppIcon.iconset && mkdir AppIcon.iconset && \
     for s in 16 32 128 256 512; do sips -z $s $s AppIcon-1024.png --out AppIcon.iconset/icon_${s}x${s}.png >/dev/null; \
         d=$((s*2)); if [ $s -le 512 ]; then sips -z $d $d AppIcon-1024.png --out AppIcon.iconset/icon_${s}x${s}@2x.png >/dev/null; fi; done && \
     iconutil -c icns AppIcon.iconset -o AppIcon.icns)
fi
cp "$APP_DIR/icon/AppIcon.icns" "$CONTENT/Resources/"

# Info.plist mit dem Projektpfad (ohne Leerzeichen-Probleme als XML escaped)
ESCAPED="$(printf '%s' "${STUDYSYNC_PROJECT_DIR:-$PROJEKT_DIR}" | sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g; s/"/\&quot;/g')"

cat > "$CONTENT/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>StudySync</string>
    <key>CFBundleDisplayName</key><string>StudySync</string>
    <key>CFBundleIdentifier</key><string>de.studysync</string>
    <key>CFBundleVersion</key><string>0.2</string>
    <key>CFBundleShortVersionString</key><string>0.2</string>
    <key>CFBundleExecutable</key><string>StudySync</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIconName</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSDocumentsFolderUsageDescription</key><string>StudySync benötigt Zugriff auf den Projektordner in Dokumente, um die Synchronisierung zu starten und deine Einstellungen zu speichern.</string>
    <key>NSRemindersFullAccessUsageDescription</key><string>StudySync legt deine bestätigten Abgabetermine als Erinnerung an.</string>
    <key>NSCalendarsFullAccessUsageDescription</key><string>Für die Anlage von Abgabeterminen als Erinnerung.</string>
    <key>NSAppleEventsUsageDescription</key><string>Zum Öffnen der Erinnerungen-App.</string>
    <key>ILIASProjectDir</key><string>$ESCAPED</string>
</dict>
</plist>
EOF

if [ "${STUDYSYNC_BUILD_ONLY:-0}" != 1 ]; then
    bash "$APP_DIR/install_bundle.sh" "$BUNDLE"
fi

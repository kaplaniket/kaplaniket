#!/bin/zsh
# Baut „TK Display Bridge“ auf dem iMac und legt die App nach ~/Applications.
# © 2026 Tekin Kaplan · TK Display Bridge · Seriennummer TKDB-2026-0001
set -e
cd "$(dirname "$0")"
FASSUNG=$(sed -n 's/^let FASSUNG = "\(.*\)"/\1/p' displaybridge.swift)
APP="bau/TK Display Bridge.app"
rm -rf bau
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

swiftc -O displaybridge.swift -o "$APP/Contents/MacOS/displaybridge"

# Programmsymbol
"$APP/Contents/MacOS/displaybridge" --symbol bau/symbol.png
mkdir -p bau/symbol.iconset
for g in 16 32 128 256 512; do
  sips -z $g $g bau/symbol.png --out bau/symbol.iconset/icon_${g}x${g}.png >/dev/null
  sips -z $((g*2)) $((g*2)) bau/symbol.png --out bau/symbol.iconset/icon_${g}x${g}@2x.png >/dev/null
done
iconutil -c icns bau/symbol.iconset -o "$APP/Contents/Resources/symbol.icns"

cat > "$APP/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>de.tekin.displaybridge</string>
<key>CFBundleName</key><string>TK Display Bridge</string>
<key>CFBundleDisplayName</key><string>TK Display Bridge</string>
<key>CFBundleExecutable</key><string>displaybridge</string>
<key>CFBundleIconFile</key><string>symbol</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$FASSUNG</string>
<key>CFBundleVersion</key><string>$FASSUNG</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSHumanReadableCopyright</key><string>© 2026 Tekin Kaplan · TK Display Bridge · Seriennummer TKDB-2026-0001. Alle Rechte vorbehalten.</string>
<key>NSCameraUsageDescription</key><string>TK Display Bridge zeigt das Bild des angesteckten HDMI-/USB-Aufnahmegeräts auf dem iMac.</string>
<key>NSMicrophoneUsageDescription</key><string>TK Display Bridge gibt den Ton des angesteckten HDMI-/USB-Aufnahmegeräts über den iMac wieder.</string>
</dict></plist>
PL
cp LIZENZ.txt "$APP/Contents/Resources/"
codesign --force --deep -s - --identifier de.tekin.displaybridge "$APP"

ZIEL="$HOME/Applications/TK Display Bridge.app"
if [[ "$1" == "--einspielen" ]]; then
  osascript -e 'quit app id "de.tekin.displaybridge"' 2>/dev/null || true
  mkdir -p "$HOME/Applications"
  rm -rf "$ZIEL"
  cp -R "$APP" "$ZIEL"
  echo "eingespielt: $ZIEL ($FASSUNG)"
else
  echo "gebaut: $APP ($FASSUNG)"
fi

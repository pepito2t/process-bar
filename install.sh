#!/bin/sh
# Compile, assemble ProcessBar.app (barre de menus seulement) dans ~/Applications et la lance.
set -eu
cd "$(dirname "$0")"
swift build -c release
APP="$HOME/Applications/ProcessBar.app"
pkill -x ProcessBar 2>/dev/null || true
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/ProcessBar "$APP/Contents/MacOS/ProcessBar"
COMMIT=$(git rev-parse HEAD 2>/dev/null || true)
cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>ch.tmbk.process-bar</string>
    <key>CFBundleName</key><string>ProcessBar</string>
    <key>CFBundleExecutable</key><string>ProcessBar</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>ProcessBarSource</key><string>$PWD</string>
    <key>ProcessBarCommit</key><string>$COMMIT</string>
    <key>NSAppleEventsUsageDescription</key><string>Brings the Terminal or iTerm2 tab running a process to the front.</string>
</dict>
</plist>
EOF
codesign --force --sign - "$APP"
open "$APP"
echo "installée : $APP"

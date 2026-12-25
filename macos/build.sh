#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_DIR="$SCRIPT_DIR/LogiSwitch.app"
CONTENTS="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS/MacOS"
BUNDLE_ID="com.logiswitch.app"

rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR"

cat > "$CONTENTS/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>LogiSwitch</string>
    <key>CFBundleIdentifier</key>
    <string>com.logiswitch.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>LogiSwitch</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>2.0.0</string>
    <key>CFBundleVersion</key>
    <string>2</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSInputMonitoringUsageDescription</key>
    <string>LogiSwitch requires Input Monitoring permission to send Logitech HID++ ChangeHost commands to your mouse and keyboard.</string>
</dict>
</plist>
EOF

echo "[BUILD] Compiling native Swift app LogiSwitch.app..."
swiftc -O \
    -framework AppKit \
    -framework IOKit \
    -framework Carbon \
    -o "$MACOS_DIR/LogiSwitch" \
    "$SCRIPT_DIR/Sources/HIDPP.swift" \
    "$SCRIPT_DIR/Sources/ConfigAndHotkeys.swift" \
    "$SCRIPT_DIR/Sources/main.swift"

echo "[SIGN] Applying ad-hoc code signature ($BUNDLE_ID)..."
codesign --force --deep --sign - --identifier "$BUNDLE_ID" "$APP_DIR"

echo "[OK] Built: $APP_DIR"
ls -lh "$MACOS_DIR/LogiSwitch"

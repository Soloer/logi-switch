#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_DIR="$SCRIPT_DIR/LogiSwitch.app"
CONTENTS="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RESOURCES_DIR="$CONTENTS/Resources"
BUNDLE_ID="com.logiswitch.app"
UNIVERSAL=0

if [ "${1:-}" = "--universal" ]; then
    UNIVERSAL=1
fi

rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

# Generate native AppIcon.icns from assets/icon.png using macOS built-in sips & iconutil
ICON_SRC=""
if [ -f "$SCRIPT_DIR/../assets/icon.png" ]; then
    ICON_SRC="$SCRIPT_DIR/../assets/icon.png"
elif [ -f "$SCRIPT_DIR/icon.png" ]; then
    ICON_SRC="$SCRIPT_DIR/icon.png"
fi

ICON_PLIST_ENTRY=""
if [ -n "$ICON_SRC" ] && command -v sips >/dev/null 2>&1 && command -v iconutil >/dev/null 2>&1; then
    echo "[ICON] Generating AppIcon.icns from $ICON_SRC..."
    ICONSET_TMP="$(mktemp -d)/AppIcon.iconset"
    mkdir -p "$ICONSET_TMP"
    for sz in 16 32 128 256 512; do
        sips -z "$sz" "$sz" "$ICON_SRC" --out "$ICONSET_TMP/icon_${sz}x${sz}.png" >/dev/null
        sz2=$((sz * 2))
        sips -z "$sz2" "$sz2" "$ICON_SRC" --out "$ICONSET_TMP/icon_${sz}x${sz}@2x.png" >/dev/null
    done
    iconutil -c icns "$ICONSET_TMP" -o "$RESOURCES_DIR/AppIcon.icns"
    rm -rf "$(dirname "$ICONSET_TMP")"
    ICON_PLIST_ENTRY="    <key>CFBundleIconFile</key>
    <string>AppIcon</string>"
fi

cat > "$CONTENTS/Info.plist" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>LogiSwitch</string>
${ICON_PLIST_ENTRY}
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

SWIFT_SOURCES=(
    "$SCRIPT_DIR/Sources/HIDPP.swift"
    "$SCRIPT_DIR/Sources/ConfigAndHotkeys.swift"
    "$SCRIPT_DIR/Sources/main.swift"
)

if [ "$UNIVERSAL" -eq 1 ]; then
    echo "[BUILD] Compiling Universal Binary (arm64 + x86_64)..."
    TMP_BIN="$(mktemp -d)"
    swiftc -O -target arm64-apple-macosx13.0 \
        -framework AppKit -framework IOKit -framework Carbon \
        -o "$TMP_BIN/LogiSwitch-arm64" "${SWIFT_SOURCES[@]}"
    swiftc -O -target x86_64-apple-macosx13.0 \
        -framework AppKit -framework IOKit -framework Carbon \
        -o "$TMP_BIN/LogiSwitch-x86_64" "${SWIFT_SOURCES[@]}"
    lipo -create -output "$MACOS_DIR/LogiSwitch" \
        "$TMP_BIN/LogiSwitch-arm64" "$TMP_BIN/LogiSwitch-x86_64"
    rm -rf "$TMP_BIN"
    lipo -info "$MACOS_DIR/LogiSwitch"
else
    echo "[BUILD] Compiling native Swift app LogiSwitch.app..."
    swiftc -O \
        -framework AppKit -framework IOKit -framework Carbon \
        -o "$MACOS_DIR/LogiSwitch" "${SWIFT_SOURCES[@]}"
fi

echo "[SIGN] Applying ad-hoc code signature ($BUNDLE_ID)..."
codesign --force --deep --sign - --identifier "$BUNDLE_ID" "$APP_DIR"

echo "[OK] Built: $APP_DIR"
ls -lh "$MACOS_DIR/LogiSwitch"

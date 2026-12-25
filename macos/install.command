#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SRC_APP="$SCRIPT_DIR/LogiSwitch.app"
DST_APP="/Applications/LogiSwitch.app"
BUNDLE_ID="com.logiswitch.app"
AGENT_DIR="$HOME/Library/LaunchAgents"
AGENT_PLIST="$AGENT_DIR/$BUNDLE_ID.plist"
CFG_DIR="$HOME/Library/Application Support/LogiSwitch"
CFG_FILE="$CFG_DIR/config.json"

if [ -d "$SCRIPT_DIR/Sources" ]; then
  echo "[INFO] Building LogiSwitch.app from Swift sources..."
  bash "$SCRIPT_DIR/build.sh"
elif [ ! -d "$SRC_APP" ]; then
  echo "[ERROR] Neither Sources/ nor LogiSwitch.app found."
  exit 1
fi

echo "[1/4] Stopping existing LogiSwitch process (if running)..."
pkill -x LogiSwitch 2>/dev/null || true

echo "[2/4] Installing to $DST_APP..."
rm -rf "$DST_APP"
cp -R "$SRC_APP" "$DST_APP"
xattr -dr com.apple.quarantine "$DST_APP" 2>/dev/null || true

echo "[3/4] Preparing config and LaunchAgent..."
mkdir -p "$CFG_DIR" "$AGENT_DIR"
if [ ! -f "$CFG_FILE" ] && [ -f "$SCRIPT_DIR/config.example.json" ]; then
  cp "$SCRIPT_DIR/config.example.json" "$CFG_FILE"
fi

cat > "$AGENT_PLIST" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.logiswitch.app</string>
    <key>ProgramArguments</key>
    <array>
        <string>/Applications/LogiSwitch.app/Contents/MacOS/LogiSwitch</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <false/>
    <key>ProcessType</key>
    <string>Interactive</string>
</dict>
</plist>
EOF

echo "[4/4] Launching LogiSwitch..."
open "$DST_APP"

echo ""
echo "================================================================"
echo "  LogiSwitch installed and running in the menu bar (⇄)."
echo "  Config : $CFG_FILE"
echo "  First run: grant Input Monitoring to LogiSwitch in"
echo "    System Settings -> Privacy & Security -> Input Monitoring,"
echo "    then quit LogiSwitch from the menu bar and reopen it."
echo "  If upgrading after a rebuild, run:"
echo "    tccutil reset ListenEvent com.logiswitch.app"
echo "================================================================"

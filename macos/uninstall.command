#!/bin/bash
set -euo pipefail

BUNDLE_ID="com.logiswitch.app"
DST_APP="/Applications/LogiSwitch.app"
AGENT_PLIST="$HOME/Library/LaunchAgents/$BUNDLE_ID.plist"

echo "Stopping LogiSwitch..."
pkill -x LogiSwitch 2>/dev/null || true

echo "Removing LaunchAgent and application bundle..."
rm -f "$AGENT_PLIST"
rm -rf "$DST_APP"

echo ""
echo "LogiSwitch has been uninstalled."
echo "Optional: remove config and logs manually if desired:"
echo "  rm -rf \"$HOME/Library/Application Support/LogiSwitch\" \"$HOME/Library/Logs/LogiSwitch.log\""

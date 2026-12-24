#!/bin/zsh
set -euo pipefail

UID_NUM="$(id -u)"
PLIST="$HOME/Library/LaunchAgents/com.beacon.ble-keepalive.plist"
APP_DIR="$HOME/Applications/Beacon.app"
LOG_FILE="$HOME/Library/Logs/beacon.log"
PREV_LOG="$HOME/Library/Logs/beacon.prev.log"

launchctl bootout "gui/$UID_NUM/com.beacon.ble-keepalive" 2>/dev/null || true
pkill -f "Beacon.app/Contents/MacOS/Beacon" 2>/dev/null || true
rm -rf "$PLIST" "$APP_DIR" "$LOG_FILE" "$PREV_LOG"

echo "Beacon uninstalled cleanly."

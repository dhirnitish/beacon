#!/bin/zsh
set -euo pipefail

SCRIPT_DIR="${0:A:h}"
INTERVAL="8.0"
PULSE="0.5"
HEADLESS_FLAG=""

POSITIONAL=()
for arg in "$@"; do
  if [[ "$arg" == "--headless" ]]; then
    HEADLESS_FLAG="--headless"
  else
    POSITIONAL+=("$arg")
  fi
done

if (( ${#POSITIONAL[@]} >= 1 )); then INTERVAL="${POSITIONAL[1]}"; fi
if (( ${#POSITIONAL[@]} >= 2 )); then PULSE="${POSITIONAL[2]}"; fi

APP_DIR="$HOME/Applications/Beacon.app"
PLIST="$HOME/Library/LaunchAgents/com.beacon.ble-keepalive.plist"
LOG_FILE="$HOME/Library/Logs/beacon.log"
UID_NUM="$(id -u)"

if ! command -v swiftc >/dev/null 2>&1; then
  echo "Error: swiftc not found. Install Xcode Command Line Tools first:"
  echo "  xcode-select --install"
  exit 1
fi

echo "Building Beacon.app v2.0.0 (interval=${INTERVAL}s, pulse=${PULSE}s${HEADLESS_FLAG:+, headless})..."
launchctl bootout "gui/$UID_NUM/com.beacon.ble-keepalive" 2>/dev/null || true
pkill -f "Beacon.app/Contents/MacOS/Beacon" 2>/dev/null || true

mkdir -p "$APP_DIR/Contents/MacOS" "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"

cat > "$APP_DIR/Contents/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDisplayName</key>
    <string>Beacon</string>
    <key>CFBundleExecutable</key>
    <string>Beacon</string>
    <key>CFBundleIdentifier</key>
    <string>com.beacon.ble-keepalive</string>
    <key>CFBundleName</key>
    <string>Beacon</string>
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
    <key>NSBluetoothAlwaysUsageDescription</key>
    <string>Pulses a 0.5-second BLE advertisement every few seconds to keep macOS NearbyInfo advertising active and prevent Universal Control disconnects.</string>
</dict>
</plist>
EOF

swiftc -O -framework AppKit -framework CoreBluetooth -framework Foundation -framework ServiceManagement \
  "$SCRIPT_DIR/Beacon.swift" \
  -o "$APP_DIR/Contents/MacOS/Beacon"

codesign --force --deep --sign - "$APP_DIR"

EXTRA_ARGS=""
if [[ -n "$HEADLESS_FLAG" ]]; then
  EXTRA_ARGS="        <string>--headless</string>"
fi

cat > "$PLIST" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.beacon.ble-keepalive</string>
    <key>LimitLoadToSessionType</key>
    <string>Aqua</string>
    <key>ProcessType</key>
    <string>Background</string>
    <key>ProgramArguments</key>
    <array>
        <string>$APP_DIR/Contents/MacOS/Beacon</string>
        <string>$INTERVAL</string>
        <string>$PULSE</string>
$EXTRA_ARGS
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>StandardOutPath</key>
    <string>/dev/null</string>
    <key>StandardErrorPath</key>
    <string>/dev/null</string>
</dict>
</plist>
EOF

rm -f "$LOG_FILE"
launchctl bootstrap "gui/$UID_NUM" "$PLIST"
sleep 3

echo ""
echo "=== Beacon v2.0.0 installed and started ==="
echo "App:          $APP_DIR"
echo "LaunchAgent:  $PLIST"
echo "Log:          $LOG_FILE"
echo ""
if [[ -f "$LOG_FILE" ]]; then
  cat "$LOG_FILE"
  if grep -q "auth=0" "$LOG_FILE" && ! grep -q "Pulse #1 OK" "$LOG_FILE"; then
    echo ""
    echo "ACTION REQUIRED: Click 'Allow' on the macOS prompt:"
    echo "  \"Beacon\" would like to use Bluetooth"
    echo "Or enable Beacon in: System Settings -> Privacy & Security -> Bluetooth"
  fi
fi

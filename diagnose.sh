#!/bin/zsh
set -euo pipefail

WINDOW="${1:-60m}"

echo "Checking the last $WINDOW of macOS Universal Control & Continuity BLE logs on this Mac..."
echo "(Run this on the SECONDARY Mac — the one where the shared mouse/keyboard freeze.)"
echo ""

RAW="$(/usr/bin/log show --last "$WINDOW" --style compact --predicate \
  '(process == "UniversalControl" AND (eventMessage CONTAINS "Device Lost" OR eventMessage CONTAINS "Device Unavailable" OR eventMessage CONTAINS "Disconnected (" OR eventMessage CONTAINS "no virtual service")) OR (process == "rapportd" AND eventMessage CONTAINS "BLE device lost")' \
  2>/dev/null || true)"

LOST_COUNT="$(printf '%s\n' "$RAW" | grep -c "Device Lost" || true)"
UNAVAIL_COUNT="$(printf '%s\n' "$RAW" | grep -c "Device Unavailable" || true)"
VHID_DROP_COUNT="$(printf '%s\n' "$RAW" | grep -c "no virtual service" || true)"

echo "=== Summary (last $WINDOW) ==="
echo "  UniversalControl 'Device Lost' events:        $LOST_COUNT"
echo "  UniversalControl 'Device Unavailable' drops:  $UNAVAIL_COUNT"
echo "  Dropped input events ('no virtual service'):  $VHID_DROP_COUNT"
echo ""

if (( UNAVAIL_COUNT > 0 )); then
  echo "Recent Universal Control disconnects:"
  printf '%s\n' "$RAW" | grep -E "Device Lost|Device Unavailable|Disconnected \(" | tail -n 20
  echo ""
  echo "MATCH: This Mac is losing its peer's BLE NearbyInfo beacon and hitting the"
  echo "       45-second Universal Control 'Device Unavailable' disconnect timeout."
  echo "FIX:   Install Beacon on the OTHER Mac (the host Mac whose keyboard/mouse you share)."
elif (( LOST_COUNT > 0 )); then
  echo "This Mac saw $LOST_COUNT brief 'Device Lost' blips, though none lasted 45s in the last $WINDOW."
  echo "Try re-running right after a freeze, or with a longer window: ./diagnose.sh 3h"
else
  echo "No Universal Control BLE disconnects found in the last $WINDOW."
  echo "Make sure you ran this on the Mac where input freezes (or run right after a freeze)."
fi

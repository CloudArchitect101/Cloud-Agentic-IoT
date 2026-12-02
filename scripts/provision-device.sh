#!/bin/bash
# Sends a provisioning bundle to an ESP32 over USB. (macOS / Linux)
#
# Usage: ./scripts/provision-device.sh <bundle.json> [serial-port]
#
# Close any serial monitor first: only one program can hold the port.
#
# 1. Checks the bundle, so a bad one never costs the board anything.
# 2. Erases the board's NVS partition (scripts/lib/nvs.sh): whatever identity,
#    certificate, private key, Wi-Fi networks and settings it held before. The
#    firmware keeps the first identity it gets, so without this a reused
#    board, or one moving to a new AWS account, would refuse the new bundle.
#    Only NVS is erased, never the whole flash: the firmware stays.
# 3. Restarts the board, waits for it to ask for the bundle, sends the bundle
#    in pieces the board can keep up with, then shows what the board says
#    until it is online. scripts/lib/board_serial.py does the talking, and
#    says why that takes more than writing the bundle to the port.
#
# The board's old private key is gone after step 2, and AWS never issues a key
# twice. The new bundle replaces it. Should the board's old Thing ever need a
# board again, its Asset's Re-provision button in Salesforce gives it a new
# certificate and keeps its history.
set -euo pipefail
# shellcheck source=lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
# shellcheck source=lib/nvs.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/nvs.sh"

BUNDLE="${1:-}"
PORT="${2:-}"

[ -f "$BUNDLE" ] || die "Usage: $0 <bundle.json> [serial-port]"
need python3 "It comes with the Xcode command line tools: xcode-select --install"
if [ -z "$PORT" ]; then
  PORT=$(detect_port) || die "No ESP32 found on USB. Plug it in, or name the port: $0 $BUNDLE /dev/cu.usbserial-0001"
fi

# 1. The bundle first: nothing is erased for a bundle the board cannot use.
python3 "$REPO_ROOT/scripts/lib/board_serial.py" check "$BUNDLE" \
  || die "Nothing was erased or sent. Keep the bundle file and fix the problem above."

# 2. Clear whatever the board held before.
erase_nvs "$PORT"

# 3. Send the bundle.
status=0
python3 "$REPO_ROOT/scripts/lib/board_serial.py" provision "$PORT" "$BUNDLE" || status=$?

echo
case "$status" in
  0) echo "Delete the bundle now: it holds the device's private key, and the board no longer needs it."
     printf '  rm %q\n' "$BUNDLE" ;;
  3) echo "Keep the bundle until the board says \"aws: connected\" (scripts/firmware.sh monitor), then delete it." ;;
  2) echo "Nothing was sent, so the bundle is unused. Keep it until the board it is for has it." ;;
  4) echo "Nothing was sent. Keep the bundle: the board may hold this same identity, and until it" \
          "says \"aws: connected\" the bundle is the copy to fall back on." ;;
  *) echo "Nothing was stored. Keep the bundle and run this again once the problem above is fixed." ;;
esac
exit "$status"

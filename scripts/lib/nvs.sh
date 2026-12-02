# shellcheck shell=bash
# nvs.sh - erases a board's NVS partition, and nothing else. Sourced after
# common.sh by scripts/provision-device.sh.
#
# NVS holds the board's identity (Thing name, endpoint, certificate, private
# key), its Wi-Fi networks and its settings (reading interval, alert
# temperature). provision-device.sh erases it before it sends a bundle, so a
# board that already has an identity (a reused board, or one moving to a new
# AWS account) takes the new one instead of keeping the first it got.
#
# Only the NVS region is erased, never the whole flash (esptool erase_flash):
# the bootloader, partition table, OTA data and firmware stay, so the board
# starts straight away and asks for its bundle. The region comes from the
# partition table read back from the board itself, checked by
# scripts/lib/partition_table.py, not from a number written in here.
#
# esptool is the one arduino-cli installed with the ESP32 core, the same one
# scripts/firmware.sh flash runs. ESPTOOL=/path/to/esptool overrides it.

# find_esptool - prints the path of esptool, or fails.
find_esptool() {
  if [ -n "${ESPTOOL:-}" ]; then
    [ -x "$ESPTOOL" ] || return 1
    printf '%s' "$ESPTOOL"
    return 0
  fi
  local data="" dir version_dir best="" tool
  if command -v arduino-cli > /dev/null 2>&1; then
    data=$(arduino-cli config get directories.data 2> /dev/null || true)
  fi
  for dir in "$data" "$HOME/Library/Arduino15" "$HOME/.arduino15"; do
    [ -n "$dir" ] && [ -d "$dir/packages/esp32/tools/esptool_py" ] || continue
    # The newest version folder. A glob loop rather than ls: with pipefail,
    # ls failing on a glob that matches nothing would stop the script.
    best=$(for version_dir in "$dir"/packages/esp32/tools/esptool_py/*/; do
             [ -d "$version_dir" ] && printf '%s\n' "$version_dir"
           done | sort -V | tail -1)
    for tool in "${best}esptool" "${best}esptool.py"; do
      if [ -n "$best" ] && [ -x "$tool" ]; then printf '%s' "$tool"; return 0; fi
    done
  done
  for tool in esptool esptool.py; do
    if command -v "$tool" > /dev/null 2>&1; then command -v "$tool"; return 0; fi
  done
  return 1
}

# esptool_command <esptool> <name> - esptool 5 spells its commands with
# dashes (read-flash); esptool 4 with underscores (read_flash).
esptool_command() {
  local major
  major=$("$1" version 2> /dev/null | sed -n 's/^esptool[^0-9]*v\{0,1\}\([0-9][0-9]*\)\..*/\1/p' | head -1)
  if [ "${major:-0}" -ge 5 ] 2> /dev/null; then printf '%s' "$2"; else printf '%s' "${2//-/_}"; fi
}

# erase_nvs <port> - reads the board's partition table, finds its nvs
# partition and erases exactly that region. Fails, erasing nothing, if any
# step does not go as expected. esptool restarts the board when it is done.
erase_nvs() {
  local port="$1" esptool work region offset size
  esptool=$(find_esptool) \
    || die "esptool not found. It comes with the ESP32 core: run scripts/firmware.sh setup (or set ESPTOOL=/path/to/esptool). Nothing was erased or sent."
  work=$(mktemp -d)
  # shellcheck disable=SC2064  # expand $work now: the trap runs after this returns
  trap "rm -rf '$work'" EXIT

  echo "Reading the partition table from the board, to find its NVS..."
  # 0x8000 is where the ESP32 keeps its partition table; 0xC00 is its most.
  "$esptool" --port "$port" "$(esptool_command "$esptool" read-flash)" 0x8000 0xC00 "$work/partitions.bin" > "$work/read.log" 2>&1 \
    || { cat "$work/read.log"; die "Could not read the board's partition table (above). Close any serial monitor and check the cable. Nothing was erased or sent."; }
  region=$(python3 "$REPO_ROOT/scripts/lib/partition_table.py" nvs "$work/partitions.bin") \
    || die "$region"
  offset=${region% *}
  size=${region#* }

  echo "Erasing NVS ($size bytes at $offset): the board's old identity, certificate, private key,"
  echo "Wi-Fi networks and settings. The firmware stays. The new bundle brings the Wi-Fi back."
  "$esptool" --port "$port" "$(esptool_command "$esptool" erase-region)" "$offset" "$size" > "$work/erase.log" 2>&1 \
    || { cat "$work/erase.log"; die "Erasing NVS failed (above). Nothing was sent; run this again."; }
  echo "Erased. The board restarts with no identity and asks for its bundle."
}

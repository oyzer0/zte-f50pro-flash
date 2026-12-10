#!/bin/bash
# Flash helper for ZTE F50 Pro (MU3356 / B28) over Spreadtrum BootROM.
#
# Getting into BROM: DO NOT rely on replugging the cable. A cold-plug usually
# boots straight into Android and the window is gone. The reliable trick is a
# SOFT reboot: start spd_dump waiting in the background, then trigger
# REBOOT_DEVICE through the device's own web API. spd_dump catches the
# boot_diag window on the way down.
#
# Usage:
#   ./flash.sh <spd_dump> <partition>=<image> [<partition>=<image> ...]
#   ./flash.sh <spd_dump> --read <partition> <outdir>
#
# Examples:
#   ./flash.sh ./spd_dump_macos_arm64 trustos_a=tos-noavb-a.img init_boot_a=init_boot_rootfix.img
#   ./flash.sh ./spd_dump_macos_arm64 --read misc .
set -euo pipefail

SPD="${1:?usage: $0 <spd_dump> <part>=<img> [...]}"
shift

if [ "${1:-}" = "--read" ]; then
  PART="$2"; OUTDIR="${3:-.}"
  mkdir -p "$OUTDIR"
  echo ">>> reading $PART -> $OUTDIR"
  echo ">>> start this, then trigger a soft reboot of the device"
  "$SPD" --wait 300 --kick --verbose 1 path "$(cd "$OUTDIR" && pwd)" r "$PART" reset
  exit 0
fi

[ "$#" -gt 0 ] || { echo "nothing to flash" >&2; exit 1; }

ARGS=()
for spec in "$@"; do
  part="${spec%%=*}"
  img="${spec#*=}"
  [ -s "$img" ] || { echo "image not found: $img" >&2; exit 1; }
  ARGS+=(w_force "$part" "$(cd "$(dirname "$img")" && pwd)/$(basename "$img")")
done

echo ">>> will write:"
for spec in "$@"; do echo "      ${spec%%=*}  <-  ${spec#*=}"; done
echo
echo ">>> Now trigger a soft reboot so spd_dump can catch BootROM:"
echo "      1) log in at http://192.168.0.1 (see scripts/zte-login.py)"
echo "      2) POST goformId=REBOOT_DEVICE"
echo "    Or, if the device is already stuck in diagnostic mode (1782:4D00),"
echo "    it will be caught immediately."
echo

"$SPD" --wait 300 --kick --verbose 1 "${ARGS[@]}" reset

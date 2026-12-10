#!/bin/bash
# Derive an AVB-disabled TrustOS from the device's OWN dump.
#
# This is the step that makes everything else possible. On B28 the vbmeta inside
# init_boot is chained to a fixed public key held in the top-level vbmeta, so any
# modified ramdisk fails signature verification no matter how carefully you
# rebuild the hash descriptor. Rather than fight the signature, we disable AVB
# itself using spd_dump's offline `dis_avb_ex` tool.
#
# Never flash a TrustOS from someone else's package: the community tos.bin is a
# June build and differs from B28 by ~11.77% of its bytes.
#
# Usage: ./make-noavb-trustos.sh <slot-{a|b}> <backup-dir> [spd_dump-binary]
set -euo pipefail

SLOT="${1:?usage: $0 <a|b> <backup-dir> [spd_dump]}"
BACKUP="${2:?usage: $0 <a|b> <backup-dir> [spd_dump]}"
SPD="${3:-./spd_dump_macos_arm64}"

TRUSTOS="$BACKUP/trustos_$SLOT"
SML="$BACKUP/sml_$SLOT"

[ -x "$SPD" ] || { echo "spd_dump not found/executable: $SPD" >&2; exit 1; }
[ -s "$TRUSTOS" ] || { echo "missing $TRUSTOS (run a full backup first)" >&2; exit 1; }
[ -s "$SML" ] || { echo "missing $SML (run a full backup first)" >&2; exit 1; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
cp "$TRUSTOS" "$WORK/trustos"
cp "$SML" "$WORK/sml"
cd "$WORK"

echo ">>> deriving AVB-disabled TrustOS for slot $SLOT"
printf 'dis_avb_ex sml trustos\nexit\n' | "$SPD" -t --verbose 1 2>&1 | tail -6

OUT="$WORK/tos-noavb-bsp-bypassed"
[ -s "$OUT" ] || { echo "dis_avb_ex produced no output" >&2; exit 1; }

DEST="tos-noavb-${SLOT}.img"
cp "$OUT" "$OLDPWD/$DEST"
cd "$OLDPWD"
echo
echo ">>> wrote $DEST ($(wc -c < "$DEST") bytes)"
echo ">>> flash it to trustos_$SLOT (see scripts/flash.sh)"

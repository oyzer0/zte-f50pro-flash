#!/bin/bash
# Build spd_dump from source. The binary shipped in community packages is built
# for macOS 27 and dies on macOS 26 with "Symbol not found: _pipe2", so build
# your own.
#
# Needs: brew install libusb libxml2
set -euo pipefail

BREW="${BREW:-$(brew --prefix)}"
SRC="${SRC:-vendor/spreadtrum_flash}"
OUT="${OUT:-./spd_dump_macos_arm64}"

if [ ! -d "$SRC/.git" ]; then
  git clone --depth 1 https://github.com/TomKing062/spreadtrum_flash "$SRC"
fi

printf '#define GIT_VER "local"\n#define GIT_SHA1 "local"\n' > "$SRC/GITVER.h"

cc -O2 -std=c99 -DUSE_LIBUSB=1 \
   -I"$BREW/include" -I"$BREW/include/libxml2" \
   -o "$OUT" "$SRC/spd_dump.c" "$SRC/common.c" \
   -L"$BREW/lib" -lusb-1.0 -lxml2 -lm -lpthread

echo "built $OUT"
"$OUT" --help 2>&1 | grep -q -- '--kick' && echo "ok: --kick supported"

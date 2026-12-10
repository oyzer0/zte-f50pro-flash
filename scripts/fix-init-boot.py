#!/usr/bin/env python3
"""Fix the magisk path inside a ZTE F50 Pro init_boot ramdisk.

WHY THIS EXISTS
---------------
The community Magisk init_boot for F50 Pro ships a start_adbip.sh that seeds root
authorisation with `/product/bin/magisk`. That path does not exist on B28 firmware,
so the seeding never runs and every `su` call from uid 2000 is rejected:

    su: request rejected (2000)

Rewriting the path to `/debug_ramdisk/magisk` fixes it.

WHY IT PATCHES IN PLACE INSTEAD OF REPACKING
--------------------------------------------
Repacking a cpio (even byte-for-byte identical entries) shifted field padding and
the device stopped booting (fell into 8172:4D00 diagnostic mode). So: keep the
script's byte length identical, write the new bytes straight into the existing
cpio, and only recompress. If lengths differ we refuse rather than risk a brick.

Usage:
    ./fix-init-boot.py INPUT.img OUTPUT.img
"""
import os
import struct
import subprocess
import sys
import tempfile

PAGE = 4096
OLD = b"/product/bin/magisk"
NEW = b"/debug_ramdisk/magisk"
TARGET = "overlay.d/sbin/start_adbip.sh"


def decompress(blob):
    with tempfile.NamedTemporaryFile(suffix=".lz4", delete=False) as f:
        f.write(blob)
        path = f.name
    try:
        return subprocess.run(["lz4", "-d", "-c", path],
                              capture_output=True, check=True).stdout
    finally:
        os.unlink(path)


def compress(cpio):
    return subprocess.run(["lz4", "-l", "-9", "-c"], input=cpio,
                          capture_output=True, check=True).stdout


def find_entry(cpio, wanted):
    """Return (data_offset, size) of a cpio entry, or None."""
    i = 0
    while cpio[i:i + 6] == b"070701":
        def g(o):
            return int(cpio[i + o:i + o + 8], 16)
        namesize, size = g(94), g(54)
        name = cpio[i + 110:i + 110 + namesize - 1].decode("latin1")
        if name == wanted:
            return i + 110 + namesize, size
        if name == "TRAILER!!!":
            return None
        i = (i + 110 + namesize + 3) & ~3
        i = (i + size + 3) & ~3
    return None


def patch_script(old_script):
    """Swap the path, then trim exactly the same number of bytes elsewhere."""
    new_script = old_script.replace(OLD, NEW)
    counts = old_script.count(OLD)
    if counts == 0:
        raise SystemExit(f"no {OLD.decode()} found - wrong firmware or already patched?")
    delta = len(new_script) - len(old_script)
    if delta:
        # Shrink a comment by exactly |delta| bytes so the entry length is unchanged.
        anchor = b"# Enable Android USB Debug, Network ADB and Disable ADB Secure"
        if anchor in new_script and len(anchor) > delta:
            new_script = new_script.replace(anchor, anchor[:len(anchor) - delta], 1)
        else:
            # Fall back: trim trailing newlines/spaces.
            new_script = new_script.rstrip()[:len(old_script)]
            new_script += b"\n" * (len(old_script) - len(new_script))
    assert len(new_script) == len(old_script), "length drift - refusing to write"
    return new_script, counts


def main():
    if len(sys.argv) != 3:
        raise SystemExit(__doc__)
    src, out = sys.argv[1], sys.argv[2]

    img = bytearray(open(src, "rb").read())
    if img[:8] != b"ANDROID!":
        raise SystemExit("not an Android boot image")

    rd_size = struct.unpack("<I", img[12:16])[0]
    cpio = bytearray(decompress(bytes(img[PAGE:PAGE + rd_size])))

    hit = find_entry(bytes(cpio), TARGET)
    if not hit:
        raise SystemExit(f"{TARGET} not found - is this the community magisk image?")
    off, size = hit

    old_script = bytes(cpio[off:off + size])
    new_script, counts = patch_script(old_script)
    cpio[off:off + size] = new_script
    print(f"patched {counts} occurrence(s) of {OLD.decode()} -> {NEW.decode()}")

    rd_new = compress(bytes(cpio))
    print(f"ramdisk {rd_size} -> {len(rd_new)} bytes")

    # Rebuild image, keeping the embedded vbmeta where it was (page aligned).
    vb_off = img.find(b"AVB0")
    if vb_off < 0:
        raise SystemExit("no AVB0 marker - unexpected image layout")
    vb = img[vb_off:vb_off + 2304]

    page_end = PAGE + ((len(rd_new) + PAGE - 1) // PAGE) * PAGE
    total = len(img)
    if page_end + len(vb) > total - 64:
        raise SystemExit("does not fit in partition")

    final = bytearray(b"\0") * total
    hdr = bytearray(img[:PAGE])
    struct.pack_into("<I", hdr, 12, len(rd_new))
    final[:PAGE] = hdr
    final[PAGE:PAGE + len(rd_new)] = rd_new
    final[page_end:page_end + len(vb)] = vb

    footer = bytearray(img[-64:])
    if footer[:4] != b"AVBf":
        raise SystemExit("no AVBf footer")
    struct.pack_into(">QQQ", footer, 12, page_end, page_end, len(vb))
    final[-64:] = footer

    open(out, "wb").write(bytes(final))
    print(f"wrote {out}")
    print(f"  AVB0 @ {hex(page_end)}  AVBf @ {hex(total - 64)}")
    print("  NOTE: AVB signature is now stale. This only boots if TrustOS AVB is")
    print("        disabled (see scripts/make-noavb-trustos.sh).")


if __name__ == "__main__":
    main()

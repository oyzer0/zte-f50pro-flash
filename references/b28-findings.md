# B28 measured findings

All numbers below come from one ZTE F50 Pro (MU3356, Unisoc T760 / UMS9620,
Android 15 / SDK 35, firmware `F50ProV1.0.0B28`, build
`AP3A.240905.015.A2/20260818.180242`), unless noted as "reference build".

## Device shape

| Item | Value |
|---|---|
| Partitions | 83 |
| Partition size for `init_boot` | 8 MB (`0x800000`) |
| Active slot on this unit | **a** |
| `boot_b`, `init_boot_b`, `vendor_boot_b`, `dtb_b` | all zero bytes |
| Screen | none |
| USB | device mode only, no host |
| Wi-Fi | AP only (AIC8800, no STA in firmware) |

The "slot b is empty" finding is the one that invalidates most of the community
guide. `proof`:

```python
d = open('backup/misc','rb').read()
d[2048:2052]   # b'_a\0\0'
d[2048+4:2048+8]  # b'BCAB'  magic
```

## Stock `init_boot_a` structure

```
offset        size        content
0x000000      4096        boot header, magic "ANDROID!"
0x001000      0           kernel (kernel_size = 0 on this device)
0x001000      2,630,294   ramdisk, LZ4 **legacy** (magic 02 21 4C 18)
0x284000      2,304       vbmeta blob, "AVB0", page aligned
0x7FFFC0      64          AVB footer "AVBf"
0x800000      —           end of partition
```

- `ramdisk_size` lives at header offset 12, little endian.
- The AVB footer is **big endian**; reading it little endian gives absurd values.
  `struct.unpack(">IIQQQ", footer[4:36])` → `(1, 0, orig_size, vbmeta_offset, vbmeta_size)`.
- Stock SHA1 of `init_boot_a` on the reference build:
  `cda1711e475897ea6617c7b6b62a634058390704`.

## Stock ramdisk cpio

LZ4 legacy, then newc cpio (`070701`), 22 entries. Note `dev` appears twice
(indices 0 and 5) — Magisk's tooling chokes on the duplicate, so any rebuild has
to de-duplicate.

```
dev, dev/null, dev/console, dev/urandom, debug_ramdisk, dev (dup), init,
metadata, mnt, proc, second_stage_resources, sys, system, system/bin,
system/bin/snapuserd, system/bin/snapuserd_ramdisk, system/etc,
system/etc/init, system/etc/init/snapuserd.rc, system/etc/ramdisk,
system/etc/ramdisk/build.prop, TRAILER!!!
```

`init` is a 3,507,424-byte binary; a Magisk patch replaces it with `magiskinit`
(197,256 bytes).

## vbmeta inside init_boot

```
Algorithm              SHA256_RSA4096
Authentication block   576 bytes
Auxiliary block        1472 bytes
Rollback index         4
Flags                  0
Release string         'avbtool 1.3.0'
Hash descriptor:
  partition_name       init_boot
  image_size           2637824 (0x284000)
  hash_algorithm       sha256
  salt                 ad66feef35cb5f354d36d7f72c1b91be0d6e2146e520d1c534047f1adaad3f46
  digest               7e9f752297c98c290c331c6f6974a4b95fca767c0e3777396465c0d0cd61e3b6
Props:
  com.android.build.init_boot.os_version    15
  com.android.build.init_boot.fingerprint   ZTE/MU3356/MU3356:15/AP3A...:user/release-keys
```

### The hash is blockwise, not a flat SHA256

Reproducing the stored digest exactly (this is the check that proves your
understanding is right):

```python
import hashlib
d    = open('backup/init_boot_a','rb').read()
salt = bytes.fromhex('ad66feef35cb5f354d36d7f72c1b91be0d6e2146e520d1c534047f1adaad3f46')
h = hashlib.sha256(); h.update(salt)
for o in range(0, 0x284000, 4096):
    blk = d[o:o+4096]
    if blk != b'\0'*4096:      # zero blocks are skipped
        h.update(blk)
assert h.hexdigest() == '7e9f752297c98c290c331c6f6974a4b95fca767c0e3777396465c0d0cd61e3b6'
```

Two traps: the 32-byte value people assume is the digest is actually the **salt**,
and all-zero 4 K blocks are excluded from the digest.

### The chain descriptor is what blocks re-signing

The top-level `vbmeta_a` (aux 18624 bytes) contains Chain Partition descriptors
for `boot`, `dtbo`, **`init_boot`**, `vbmeta_odm`, `vbmeta_product`,
`vbmeta_system`, `vbmeta_system_ext`, `vbmeta_vendor`, `vendor_boot`, `nr_modem`.

`init_boot`'s entry pins a public key (avbtool reports sha1
`5c1c88e1d6159f72cd29d220407bb6c26cec3d5a`; the descriptor itself carries a 4096-byte
modulus starting `ffdda25bbe58432a...`, rollback index location 8).

Consequence: the device trusts one specific key for `init_boot`. Re-signing with
anything else — including AOSP `testkey_rsa4096.pem` — cannot pass. Hence
`dis_avb_ex`.

## Four distinct failure modes (measured)

Each produced a different USB id, which is how you tell them apart:

| Image flashed | USB id | Symptom |
|---|---|---|
| Patched ramdisk, **vbmeta digest not updated** | `1782:4D00` | diagnostic mode, never boots |
| Patched ramdisk, digest updated, **stock signature kept** | `1782:FF40` | hangs before userspace |
| Patched ramdisk, **re-signed with AOSP testkey** | `1782:FF40` | hangs before userspace |
| Patched ramdisk, **`flags |= 1`** (hashtree disabled) | `1782:4D00` | diagnostic mode |
| Community image **plus AVB-disabled TrustOS** | `19d2:1354` | boots, ADB on 5555 |

`flags` does not help because it sits inside the signed region, and it governs
hashtree verification, not the `init_boot` hash descriptor.

Only the last row works, and it works because AVB is off — not because the image
is somehow better signed.

## Why repacking the cpio bricks it

Repacking the community ramdisk into a fresh cpio — same entries, same order,
same content — produced a non-booting image twice. The rebuilt cpio came out
1,487,1... bytes different in structure (rounding/padding of the name field),
and the bootloader rejected it.

The fix that worked: keep the script's byte length **identical**, overwrite the
bytes in place, and only recompress. `scripts/fix-init-boot.py` enforces this with
an assertion. If you do have to repack, compare against
`python3 scripts/avbtool.py info_image` output and expect
`AVB0 @ 0x22a000, AVBf @ 0x7fffc0, footer (2269184, 2269184, 2304)`.

## The root-authorisation bug in the community ramdisk

`overlay.d/sbin/start_adbip.sh` (3199 bytes) seeds Magisk policy with:

```sh
if [ -x /product/bin/magisk ]; then
  /product/bin/magisk --sqlite "... root_access ..."
  ...
fi
```

`/product/bin/magisk` does not exist on B28, so the whole block is skipped, and
`/cache/magisk.log` shows:

```
W : su: request rejected (2000)
```

The magisk binary actually lives at `/debug_ramdisk/magisk`
(`/debug_ramdisk/su` is a symlink to it). Rewriting the path fixes root.

## Magisk environment completeness

Even with `su` working, `/data/adb/magisk` is empty and magiskd aborts:

```
** post-fs-data mode running
* Initializing Magisk environment
* Magisk environment incomplete, abort
```

A screen-less device can never tap "Install" in the Magisk app, so the self-init
never runs. Push the 11 files listed in `SKILL.md` (Gate 5). Success criterion is
one log line:

```
* Running post-fs-data.d scripts
```

## Web UI login algorithm

`WEB_ATTR_IF_SUPPORT_SHA256 = 2`, and the device's own JS uses a SHA256 whose hex
output is **uppercase** (`p = 1`). So:

```
password_field = SHA256( SHA256(password) + LD )      both uppercase hex
```

`LD` is a cmdid read (`cmd=LD`, a UUID). `RD` equals the JSESSIONID.

Required headers, all of which matter:

```
User-Agent: <a real browser UA>
X-Requested-With: XMLHttpRequest
Referer: http://192.168.0.1/
```

Omit either and you get `{"result":3}` — "bad password" — no matter what you send.
That cost a long detour; don't repeat it.

## USB re-enumeration (AOA) interference

WeChat for macOS probes every new Android-looking USB device with
`GETPROTOCOL → SENDSTRING → START`. The gadget obeys, flips to accessory mode
(`18d1:2d00`), nobody claims it, it falls back to `ncm,mtp`, re-enumerates, and
WeChat probes again — every ~3 seconds. Mid-write this surfaces as
`LIBUSB_ERROR_IO` around 45 %.

Quit WeChat (or any AOA host) before flashing. With root, you can also bind-mount
an empty permission XML over
`/vendor/etc/permissions/android.hardware.usb.accessory.xml` to make
`startAccessoryMode()` return early.

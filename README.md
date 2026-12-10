# ZTE F50 Pro (MU3356 / B28) — root, UFI-TOOLS, OpenWrt VM

Everything needed to root a ZTE F50 Pro pocket 5G router running
`F50ProV1.0.0B28`, install the UFI-TOOLS advanced admin backend over Spreadtrum
BootROM from macOS, and optionally run **OpenWrt 25.12.5 as a virtual machine**
under Android's Virtualization Framework.

> 中文版：[README.zh-CN.md](README.zh-CN.md)

Also packaged as a Claude/agent skill — see `SKILL.md`.

## Scope

**In scope:** partition backup, BootROM flashing, disabling AVB, Magisk root,
completing the Magisk environment, installing UFI-TOOLS, unbricking, and deploying
OpenWrt as a VM.

**Out of scope:** proxy, transparent-gateway, and traffic-routing configuration.
Deploying OpenWrt as a *guest* is covered; turning it into a gateway for other
devices is network design on top of that deployment and needs its own plan, so it
is deliberately not included.

## Why another guide

The widely-shared `zte-f50pro-b28-root` write-up was validated on **one** B28
unit and does not match a lot of others. Three things break if you follow it
blindly:

1. **It assumes slot `b`.** Many units run slot **a**, with `init_boot_b`,
   `boot_b`, `vendor_boot_b`, `dtb_b` present but **all zero bytes**. Flashing the
   guide's `init_boot_b` writes into a decoy, the bootloader tries it, fails, and
   rolls back — which reads like "the flash did nothing".
2. **It says no AVB work is needed.** In fact `init_boot`'s vbmeta is chained to a
   fixed public key in the top-level vbmeta, so *any* ramdisk edit breaks the
   signature. Recomputing the hash descriptor doesn't help (the signature covers
   it), and re-signing needs the vendor's private key.
3. **It ships no fix for the root-authorisation script.** The community
   `start_adbip.sh` seeds Magisk policy using `/product/bin/magisk`, a path that
   does not exist on B28 — so `su` stays rejected forever.

The way through is `spd_dump`'s offline `dis_avb_ex`: derive an AVB-disabled
TrustOS **from the device's own dump**, flash it, and only then touch
`init_boot`.

## What's in here

```
SKILL.md                        agent-facing procedure (also fine to read yourself)
scripts/
  build-spd_dump.sh             build spd_dump for macOS 26 (packaged one needs 27)
  spd_dump_macos_arm64          prebuilt, macOS 26 / Apple silicon
  make-noavb-trustos.sh         derive AVB-disabled TrustOS via dis_avb_ex
  deploy-openwrt.sh             deploy OpenWrt VM (AVF/crosvm), preflight-gated
  fix-init-boot.py              fix /product/bin/magisk -> /debug_ramdisk/magisk
  flash.sh                      flashing helper + soft-reboot-to-BootROM recipe
  zte-login.py                  web UI login (correct hashing + headers), --reboot
  avbtool.py                    upstream avbtool, ported to Python 3
  sha256_extract.js             the device's exact SHA256 (uppercase hex) for debugging
references/
  b28-findings.md               all measured values: structures, offsets, hashes
  openwrt-vm.md                 OpenWrt VM deployment, vm.conf, password recovery
  troubleshooting.md            symptom -> cause -> action tables
```

## Requirements

- macOS on Apple silicon (the tooling is darwin/arm64; Linux works if you build
  `spd_dump` upstream and swap `ifconfig` usage)
- `brew install libusb libxml2 lz4 xz`
- `python3` (for the helper scripts) and `node` (only for the SHA256 debug helper)
- `adb` — either `brew install android-platform-tools` or a bundled binary
- Optional: a Magisk APK matching your target (for the 11 environment files) and
  a UFI-TOOLS APK. Neither is redistributed here.

## Quick start

```bash
# 0. build the flashing tool
./scripts/build-spd_dump.sh

# 1. FULL BACKUP — do not skip, this is the only way back
./spd_dump_macos_arm64 --wait 300 --kick --verbose 1 \
  path "$PWD/backup" partition_list "$PWD/backup/partition_list.xml" r all reset

# 2. find the real active slot
python3 -c "d=open('backup/misc','rb').read(); print(d[2048:2052])"   # b'_a' or b'_b'

# 3. disable AVB using this device's own dump
./scripts/make-noavb-trustos.sh a backup ./spd_dump_macos_arm64
./spd_dump_macos_arm64 --wait 300 --kick --verbose 1 \
  w_force trustos_a tos-noavb-a.img reset

# 4. flash a Magisk init_boot to the ACTIVE slot
./spd_dump_macos_arm64 --wait 300 --kick --verbose 1 \
  w_force init_boot_a magisk_community.img reset

# 5. fix the magisk path so su works
python3 scripts/fix-init-boot.py magisk_community.img init_boot_fixed.img
# flash init_boot_fixed.img the same way, then complete the Magisk env (SKILL.md Gate 5)

# 6. install the advanced backend
adb install -r UFI-TOOLS.apk

# 7. optional: OpenWrt as a VM (needs /dev/kvm, /dev/net/tun, root)
./scripts/deploy-openwrt.sh --guest-ip 192.168.0.254 --disk 1G
```

Steps 3-4 need the device in BootROM. Start the `spd_dump` command first, then
soft-reboot the device through its web UI — `zte-login.py <host> <password> --reboot`.
Replugging the cable usually boots straight to Android and misses the window.

Read `SKILL.md` for the verification gates. Four checks must pass; the one people
skip is whether `Running post-fs-data.d scripts` appears in `/cache/magisk.log`,
which is what decides if modules and boot scripts actually work.

## Restore

BROM is always reachable, so nothing here is permanent.

```bash
./spd_dump_macos_arm64 --wait 300 --kick --verbose 1 \
  w_force init_boot_a backup/init_boot_a \
  w_force trustos_a  backup/trustos_a \
  w_force misc       backup/misc reset
```

Restoring `misc` matters: if the bootloader has been trial-booting a slot and the
retry counter hit zero, fixing only `init_boot` leaves the device looping.

## Risk

This touches boot-chain partitions on a device that is often the only uplink.
It will void the warranty and it can leave the device unbootable between flashes.
The backup is not a formality — it is the recovery path. Verified working here by
restoring from it more than half a dozen times.

No firmware images, Magisk, or UFI-TOOLS binaries are redistributed. Only the
scripts, the measured findings, and one prebuilt `spd_dump`.

## Credits

Standing on: [TomKing062/spreadtrum_flash](https://github.com/TomKing062/spreadtrum_flash)
(`spd_dump`), [kanoqwq/UFI-TOOLS](https://github.com/kanoqwq/UFI-TOOLS),
[topjohnwu/Magisk](https://github.com/topjohnwu/Magisk), and
[againrivers/zte-f50pro-b28-root](https://github.com/againrivers/zte-f50pro-b28-root)
whose B28 notes started this — the corrections above are where our hardware
diverged from theirs.

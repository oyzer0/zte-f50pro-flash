---
name: zte-f50pro-flash
description: Flash root and the UFI-TOOLS advanced admin backend onto a ZTE F50 Pro (MU3356, Unisoc T760 / UMS9620) 5G pocket router running B28 firmware, over Spreadtrum BootROM from macOS. Use this whenever the user mentions an F50 Pro that needs rooting, ADB enabled, "高级后台"/UFI-TOOLS installed, a device stuck in 1782:4D00 diagnostic mode, a bootlooping MiFi after a failed flash, or asks how to back up / restore the partitions of a ZTE F50 / MU300 / MU3356 family device. Also load it when someone is following the community B27 guide on newer B28 hardware and it is not booting — this skill documents exactly why that guide fails there. Covers flashing, restoring, and deploying OpenWrt 25.12 as a VM through Android AVF (crosvm + /dev/kvm), including the "reboot inside the guest kills the VM" and apk-vs-opkg traps. Does NOT cover proxy / transparent-gateway / traffic-routing configuration.
---

# ZTE F50 Pro (B28): root, UFI-TOOLS, and an OpenWrt VM

You are flashing a screen-less 5G router. Mistakes brick the only uplink, and all
feedback comes through USB enumeration plus ADB. Work from evidence: every claim
below was measured on real B28 hardware.

## Read this first: why the community guide fails on B28

The popular `zte-f50pro-b28-root` guide assumes things that are **not true on a
lot of B28 units**. If you copy it blindly you get a bootloop and no clue why.

| Guide says | Reality on B28 |
|---|---|
| Active slot is `b`, flash `init_boot_b` | Often **slot a**; `init_boot_b`/`boot_b`/`vendor_boot_b` are all-zero placeholders |
| Just patch `init_boot`, keep AVB intact | `init_boot`'s vbmeta is **chained to a fixed pubkey** in the top-level vbmeta — any ramdisk change breaks the signature |
| Rebuilding the hash descriptor is enough | No: the signature covers the descriptor. Re-signing needs ZTE's private key |
| Flash a community `tos.bin` | The community TrustOS is an older build, ~11.77% different from B28 |

The escape hatch that actually works: **disable AVB from the device's own dump**
with `spd_dump`'s offline `dis_avb_ex` tool. Once AVB is off, ramdisk edits stop
being fatal. Do this **before** touching `init_boot`.

## Decide the active slot before anything else

```bash
python3 - <<'PY'
d = open('backup/misc','rb').read()          # misc holds the A/B slot metadata
print('suffix  :', d[2048:2052])             # b'_a' or b'_b'
print('priority:', d[2048+8], d[2048+9])
print('tries   :', d[2048+10], d[2048+11])
PY
```

Also check which boot partitions actually contain data — an all-zero partition is
a decoy:

```bash
for p in init_boot_a init_boot_b boot_a boot_b; do
  printf '%-14s ' "$p"; python3 -c "
d=open('backup/$p','rb').read(); print('ALLZERO' if not any(d) else 'has-data')"
done
```

Whatever `misc` says wins. If it says `_a`, you flash `*_a` partitions. Flashing
the empty slot makes the bootloader try it, fail, and roll back (`tries_b: 0`) —
which looks like "my flash did nothing".

## The procedure

### Gate 0 — full backup, no exceptions

```bash
./scripts/flash.sh ./spd_dump_macos_arm64 --read all .
```

Actually the helper reads one partition at a time; for a full dump use
`spd_dump` directly:

```bash
./spd_dump_macos_arm64 --wait 300 --kick --verbose 1 \
  path "$PWD/backup" partition_list "$PWD/backup/partition_list.xml" r all reset
```

Produces ~83 partitions / ~6.6 GB. **Do not proceed without it.** This is the
only way back, and this skill was validated by using it.

Sanity-check the important ones exist and the stock `init_boot` hash is stable:

```bash
cd backup && ls -l init_boot_a prodnv calinv trustos_a super misc
shasum init_boot_a          # a B28 reference build gives cda1711e475897ea6617c7b6b62a634058390704
```

### Gate 1 — get into BootROM reliably (soft reboot, not replug)

Start the flash waiting in the background, then **soft-reboot the device through
its web API**:

```bash
./spd_dump_macos_arm64 --wait 300 --kick --verbose 1 \
  w_force trustos_a tos-noavb-a.img reset &
# then, within the wait window:
python3 scripts/zte-login.py 192.168.0.1 <admin-password> --reboot
```

Why: a physical replug usually boots straight into Android and the `boot_diag`
window is gone before you plug in. A reboot walks through `boot_diag` on the way
down and `spd_dump --kick` grabs it. This is the single biggest time-saver.

If the device is already stuck at USB id `1782:4D00`, it is sitting in that mode
and gets caught immediately — no reboot needed.

### Gate 2 — derive and flash AVB-disabled TrustOS

```bash
./scripts/make-noavb-trustos.sh a backup ./spd_dump_macos_arm64
# -> tos-noavb-a.img

./spd_dump_macos_arm64 --wait 300 --kick --verbose 1 \
  w_force trustos_a tos-noavb-a.img reset
```

Expected: `Force Write trustos_a Done`, then the device **boots normally on the
stock init_boot**. Verify stock still boots before changing init_boot — that
isolates the AVB change as safe.

Never flash a TrustOS that came from somebody else's package.

### Gate 3 — flash a Magisk init_boot

```bash
./spd_dump_macos_arm64 --wait 300 --kick --verbose 1 \
  w_force init_boot_a magisk_community.img reset
```

Success looks like USB id back to `19d2:1354`, web UI up, and **`192.168.0.1:5555`
open**:

```bash
adb connect 192.168.0.1:5555
adb shell getprop ro.boot.slot_suffix
```

If instead you see `1782:4D00` or `1782:FF40` and no network → restore stock
`init_boot` immediately (Gate 6) and re-check the TrustOS step happened first.

### Gate 4 — fix the magisk path, or `su` stays denied

The community `start_adbip.sh` seeds root policy using `/product/bin/magisk`,
which **does not exist on B28**. So `su` is rejected forever:

```
W : su: request rejected (2000)
```

Confirm, then patch:

```bash
adb shell 'ls /product/bin/magisk'          # No such file -> that's the bug
python3 scripts/fix-init-boot.py magisk_community.img init_boot_fixed.img
# flash init_boot_fixed.img as in Gate 3
```

The script rewrites the path to `/debug_ramdisk/magisk` and — importantly —
patches the cpio **in place with identical byte length**. Repacking the cpio even
with identical entries shifted padding and produced a non-booting image. If you
ever rebuild a ramdisk by hand, verify with
`python3 scripts/avbtool.py info_image`.

### Gate 5 — complete the Magisk environment

After the fix, `su` works but Magisk's script engine is dead
(`/data/adb/magisk` empty → `Magisk environment incomplete, abort`). Extract these
11 files from the Magisk APK and push them:

```
lib/arm64-v8a/libmagisk.so        -> magisk, magisk32, magisk64
lib/arm64-v8a/libbusybox.so       -> busybox
lib/arm64-v8a/libmagiskboot.so    -> magiskboot
lib/arm64-v8a/libmagiskinit.so    -> magiskinit
lib/arm64-v8a/libmagiskpolicy.so  -> magiskpolicy
lib/arm64-v8a/libinit-ld.so       -> init-ld
assets/stub.apk                   -> stub.apk
assets/util_functions.sh          -> util_functions.sh
assets/boot_patch.sh              -> boot_patch.sh
```

```bash
tar -cf menv.tar -C env .
adb push menv.tar /data/local/tmp/
adb shell '/debug_ramdisk/su -c "mkdir -p /data/adb/magisk && tar -xf /data/local/tmp/menv.tar -C /data/adb/magisk && chmod 755 /data/adb/magisk/* && chown -R 0:0 /data/adb/magisk"'
adb shell '/debug_ramdisk/su -c reboot'
```

### Gate 6 — install the advanced backend

```bash
adb install -r UFI-TOOLS.apk
adb shell am start -n com.minikano.f50_sms/.MainActivity   # package name changed; check with pm list packages
adb shell 'pm list packages | grep -i minikano'
curl -s -o /dev/null -w '%{http_code}\n' http://192.168.0.1:2333/   # expect 200
```

Then change the default password — it ships as `admin` and listens on `0.0.0.0`,
so anyone on the LAN gets root. The `/api/update_admin_pwd` endpoint may return
`success` without actually changing anything; the reliable way is to rewrite
`login_token` in
`/data/data/com.minikano.f50_sms/shared_prefs/kano_ZTE_store.xml` to
`sha256(new_password)` and restart the app.

## Optional next step — run OpenWrt as a VM

Once root works you can run OpenWrt 25.12.5 as a **virtual machine** under
Android's AVF. This is much safer than flashing OpenWrt natively: Android keeps
booting, the VM is a guest, and deleting `/data/local/openwrt` undoes it.

```sh
# on the device, as root
./scripts/deploy-openwrt.sh --guest-ip 192.168.0.254 --disk 1G
```

Hard prerequisites — check before downloading 18 MB:

```sh
getprop ro.product.cpu.abi    # arm64-v8a
ls -l /dev/kvm /dev/net/tun   # both must exist; no KVM = no VM, period
```

The bundle provides a kernel, an ext4 rootfs, crosvm, and `openwrt.sh`
(start/stop/status/preflight). Its own `preflight` is the gate — it reports which
crosvm it will use, CPU layout, and the cellular interface. Only start after
`preflight ok`.

Reach it at `http://192.168.0.254/` (LuCI) or `ssh root@192.168.0.254`. Set a root
password immediately; there is none by default.

**This skill stops at deployment.** Proxy, transparent gateway, and traffic
routing are deliberately out of scope — do not bolt them on as part of a flash.
If the user wants OpenWrt as a gateway for other devices, tell them that is
network design on top of the deployment and needs its own plan.

Two things that will bite:

- `reboot` **inside** the guest stops the entire VM (crosvm exits). Use
  `./openwrt.sh restart`.
- OpenWrt 24.10+ uses `apk`, not `opkg`.

Details, vm.conf reference, password-recovery via loop mount, and boot-time
autostart: `references/openwrt-vm.md`.

## Verification — all four must pass

```bash
A="adb -s 192.168.0.1:5555"
$A shell '/debug_ramdisk/su -c id'                       # uid=0(root) ... u:r:magisk:s0
$A shell '/debug_ramdisk/su -c "/debug_ramdisk/magisk -v"'   # 1e3edb88:MAGISK:R
$A shell '/debug_ramdisk/su -c "ls /data/adb/magisk | wc -l"'  # 11
$A shell '/debug_ramdisk/su -c "grep -c \"Running post-fs-data.d\" /cache/magisk.log"'  # >=1
```

The last one is the one people skip. Without it, modules and boot scripts
silently never run. Note `su` lives at `/debug_ramdisk/su` — Magisk 28+ no longer
ships `/system/bin/su`.

## Restore / unbrick

BROM is always reachable, so nothing here is final.

```bash
# init_boot only
./spd_dump_macos_arm64 --wait 300 --kick --verbose 1 \
  w_force init_boot_a backup/init_boot_a reset

# full chain
./spd_dump_macos_arm64 --wait 300 --kick --verbose 1 \
  w_force init_boot_a backup/init_boot_a \
  w_force trustos_a backup/trustos_a \
  w_force misc backup/misc reset
```

**Restoring `misc` is not optional when the device bootloops.** A failed trial of
the inactive slot leaves `tries_*` at 0 and `priority` skewed; fixing only
`init_boot` leaves it looping. This bit us for several rounds.

## USB ids cheat sheet

| id | meaning |
|---|---|
| `19d2:1354` | normal Android — you want this |
| `1782:4D00` | diagnostic mode → AVB structure/data problem |
| `1782:FF40` | stuck before userspace → usually stale AVB signature |
| `1782:4D01` | BootROM, ready for `spd_dump` |

## Environment notes

- Build your own `spd_dump`; the packaged binary targets macOS 27 and fails on 26
  with `Symbol not found: _pipe2`. See `scripts/build-spd_dump.sh`.
- `avbtool.py` here is patched for Python 3 (upstream is still Py2: `rab+` file
  modes, `str.decode('hex')`, `key.size()` on pycryptodome).
- The device is bus-powered; "power off" means unplugged.
- Quit WeChat on the host while flashing. It sends AOA probes that make the
  gadget re-enumerate every ~3 s, causing `LIBUSB_ERROR_IO` mid-write.

For the full measured evidence, four distinct failure modes, and the login
algorithm, read `references/b28-findings.md`. For symptom → cause → action, read
`references/troubleshooting.md`.

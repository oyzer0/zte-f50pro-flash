# Symptom → cause → action

Check the USB id first; it narrows things down faster than anything else.

```bash
ioreg -p IOUSB -l -w 0 | grep -oE '"idProduct" = [0-9]+|"USB Product Name" = "[^"]*"'
# 4948  = 0x1354 normal Android
# 19712 = 0x4D00 diagnostic mode
# 65344 = 0xFF40 stuck before userspace
```

## Flashing / BROM

| Symptom | Cause | Action |
|---|---|---|
| `Waiting for boot_diag...` never connects, device stays `19d2:1354` | Physical replug boots Android directly; the window closed | Start `spd_dump --kick --wait` first, then soft-reboot via `goformId=REBOOT_DEVICE` |
| `LIBUSB_ERROR_NO_DEVICE` right after claim | BootROM window too short | Same as above — soft reboot, don't replug |
| `LIBUSB_ERROR_IO` around 45 % of a write | AOA probing by WeChat re-enumerates the gadget | Quit WeChat, retry **once** |
| `spd_dump_mac` dies with `Symbol not found: _pipe2` | Packaged binary targets macOS 27 | Build from source: `scripts/build-spd_dump.sh` |
| Write says `target: w_force` | Known display bug (misreports the partition name) | Ignore; success is the final `Force Write <part> Done` |
| `dis_avb_ex` prints nothing useful | Wrong slot's `sml`/`trustos` pair | Pass the pair matching the slot you are actually on |

## Boot failures after flashing

| Symptom | Cause | Action |
|---|---|---|
| `1782:4D00`, no network | AVB structure broken, or `init_boot` hash descriptor not updated | Restore stock `init_boot`; do Gate 2 (TrustOS) before Gate 3 |
| `1782:FF40`, no network | Signature stale — you changed the ramdisk but kept/replaced the signature | Same: AVB must be disabled first via `dis_avb_ex` |
| Boots, ADB up, but rooted commands denied | `/product/bin/magisk` path bug in the community script | Run `scripts/fix-init-boot.py`, re-flash |
| Bootloops and keeps rolling back to the other slot | `misc` slot metadata has `tries_*` at 0 | Flash `misc` back from backup **together with** `init_boot` |
| Flashes fine but "nothing changed" | You wrote the inactive/empty slot | Read `misc` to find the real active slot |
| Boots to system but no web UI | System services not up yet | Wait 90 s; if still dead, restore `boot_a` too |

## ADB / root / Magisk

| Symptom | Cause | Action |
|---|---|---|
| `5555` closed | init_boot not the patched one, or adbd not started | Verify `ro.boot.slot_suffix`, re-check which image is live |
| `su: inaccessible or not found` | Using the old path | Magisk 28+ only has `/debug_ramdisk/su` |
| `su` hangs, then `Permission denied` | Magisk prompting on a screen-less device | Seed the policy (the patched `start_adbip.sh` does this), confirm `adbip.log` says `Root Access Granted` |
| `ls /data/adb/magisk \| wc -l` → 0 | Environment never initialised | Push the 11 files (Gate 5) |
| Modules / boot scripts never run | `Magisk environment incomplete, abort` | Same as above; confirm `Running post-fs-data.d scripts` appears |
| `/data/adb` unreadable from `adb shell` | It is `drwx------ root:root` by design | Go through `su` |

## UFI-TOOLS

| Symptom | Cause | Action |
|---|---|---|
| Port 2333 dead | App not running | `am start -n com.minikano.f50_sms/.MainActivity` (confirm package with `pm list packages`) |
| API returns 401 | Wrong password | `authorization` header = `sha256(password)` lower-case hex |
| `没有找到 socat 创建的 sock` | "Advanced features" not enabled — that toggle is UI-only | Root shell still works via ttyd on 1146, or enable it in the web UI |
| `/api/update_admin_pwd` returns `success` but password unchanged | Endpoint doesn't persist reliably | Rewrite `login_token` = `sha256(new)` in the app's `shared_prefs`, then force-stop and relaunch |
| Default `admin` still active | Never changed | Do the step above — it listens on `0.0.0.0`, so any LAN peer gets root |

## Host-side networking

| Symptom | Cause | Action |
|---|---|---|
| `curl http://192.168.0.1` times out while ping works | A VPN/TUN client owns the default route and swallows LAN traffic | Bind to the USB NIC: `curl --interface en5 ...` |
| USB NIC has no IP | macOS network service removed or DHCP never ran | `sudo ifconfig en5 192.168.0.105 netmask 255.255.255.0` |
| Device appears then vanishes every ~3 s | AOA probing (see above) | Quit WeChat |
| Login returns `{"result":3}` with the right password | Missing `User-Agent` / `X-Requested-With` | Use `scripts/zte-login.py`, or add both headers |
| Login returns `{"result":3}` and counters look wrong | Uppercase/lowercase SHA256 mismatch | The device's SHA256 emits **uppercase** hex |

## When to stop and ask a human

- No backup exists yet — this is a hard stop.
- The plan requires writing `prodnv`, `calinv`, or `super`.
- Two consecutive flash attempts have failed; state is likely worse than assumed.
- USB shows nothing at all after a power cycle (possible hardware/deep-brick —
  beyond this skill's scope).

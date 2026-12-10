# OpenWrt as a VM on the F50 Pro

OpenWrt 25.12.5 runs as a virtual machine under Android's Virtualization
Framework (AVF), not as the device's own OS. It gets its own arm64 kernel, its own
1 GB disk, and hardware acceleration through KVM.

This is the low-risk path: Android keeps booting normally, the VM is a guest, and
wiping `/data/local/openwrt` undoes everything. (Flashing OpenWrt natively to
`super` is a different, much riskier project that is not covered here.)

**This document covers deployment only.** No proxy, transparent-gateway, or
traffic-routing configuration — those are separate concerns.

## Prerequisites

Check these before downloading anything. If `/dev/kvm` is missing, the VM cannot
run on this build and no amount of configuration will fix it.

```sh
getprop ro.product.cpu.abi          # must be arm64-v8a
ls -l /dev/kvm                      # must exist
ls -l /dev/net/tun                  # must exist
df -h /data                         # bundle is ~60 MB unpacked, disk grows to 1G
```

Also note the device must be rooted — deployment writes to `/data/local/openwrt`
and needs a privileged start.

## What the bundle is

`openwrt-vm-arm64.tar.gz` (~18 MB, ~60 MB unpacked), nine files:

| File | Role |
|---|---|
| `Image` | arm64 Linux kernel the VM boots (19 MB) |
| `openwrt.img` | ext4 rootfs, 29 MB initially |
| `crosvm` | bundled VMM (the system also ships one at `/apex/com.android.virt/bin/crosvm`) |
| `openwrt.sh` | lifecycle script: start/stop/status/logs/preflight |
| `kvm-probe`, `ra6`, `garp`, `sparse-writer` | helpers the script calls |
| `SHA256SUMS` | verify before use — `sha256sum -c SHA256SUMS` |

The script prefers the **system** crosvm when present (`preflight` reports
`crosvm=/apex/com.android.virt/bin/crosvm`), which is what happened on Android 15.

## Deploy

```sh
# on the device, as root
./scripts/deploy-openwrt.sh --guest-ip 192.168.0.254 --disk 1G
```

Or step by step:

```sh
mkdir -p /data/local/openwrt && cd /data/local/openwrt
# fetch + verify the bundle, then:
truncate -s 1G openwrt.img
e2fsck -fy openwrt.img          # exit 0 or 1 both fine
./openwrt.sh preflight           # must print "preflight ok: ..."
./openwrt.sh start
```

`preflight` is the gate. It reports crosvm path, CPU count and affinity,
per-core capacity, network style, the cellular interface it will use
(`cellular=sipa_eth8` here), and the tether mode. If it fails, read the message —
it names the missing piece.

First boot takes 30–45 s. Then:

```sh
./openwrt.sh status
# running PID=... wan=192.168.66.2 lan=192.168.0.254 tether_mode=directbr0 ...
```

`192.168.66.2` is the guest's WAN side (a tap into the host). `192.168.0.254` is
its LAN side, bridged onto the host's `br0` so it is reachable from your machines.

## vm.conf

`openwrt.sh` refuses to run without `/data/local/openwrt/vm.conf`. It is parsed as
shell, so quote values. Minimum viable set:

```sh
ROOT_DEVICE='/dev/vda'
VM_CPUS='4'
VM_MEMORY_MIB='384'
DISK_SIZE='1G'
CROSVM_PATH='auto'
CELLULAR_IFACE='auto'
CELLULAR_ROUTE_TABLE='auto'
TETHER_IFACE_PATTERNS='auto'
TETHER_MODE='directbr0'
LAN_HOST_IP='192.168.0.1'      # must be an address br0 actually holds
LAN_GUEST_IP='192.168.0.254'   # must be free on that subnet
LAN_NETMASK='255.255.255.0'
```

The installer that ships with the plugin generates this file from two addresses it
picks at install time and writes it base64-encoded inside its installer payload.
If you deploy by hand, write it yourself as above. `LAN_HOST_IP` must match a real
`br0` address or the bridge setup fails.

Memory: 384 MiB is enough for plain OpenWrt + LuCI. The host has plenty of RAM;
raise it if you plan to run package-heavy workloads.

## Access

```sh
# LuCI (no password initially — set one immediately)
open  http://192.168.0.254/

# SSH — set a root password first
ssh root@192.168.0.254
```

Setting a password is worth doing before anything else, because until you do,
anyone on the LAN can log in.

```sh
passwd root
```

If SSH refuses a password you just set, check for two classic self-inflicted
wounds — both lock you out and both look identical from the client:

- `openssl passwd -6` on macOS silently produces nothing (LibreSSL is old), so
  `root::` gets written — an empty password, which SSH rejects.
- `sed 's|^root:[^:]*:|root:HASH:|'` keeps the original line's trailing fields and
  produces `...:7:::20797:0:99999:7:::`. dropbear rejects it.

Rebuild the line instead:

```sh
H='$1$wZ9xK$cAy0ULnWpae2IWFRlTgWZ/'     # openssl passwd -1 -salt wZ9xK <pw>
LINE="root:${H}:20797:0:99999:7:::"
grep -v '^root:' /etc/shadow > /tmp/rest
{ echo "$LINE"; cat /tmp/rest; } > /etc/shadow
chmod 600 /etc/shadow
```

To reach the filesystem at all, `openwrt.sh stop`, then
`mount -o loop -t ext4 openwrt.img /mnt`, edit, `umount`, `openwrt.sh start`.

A key is easier than a password: drop it into both
`/root/.ssh/authorized_keys` and `/etc/dropbear/authorized_keys` (the dropbear on
this build reads the latter), `chmod 600`, owner root.

## Surviving a reboot

`openwrt.sh boot` (not `start`) is the boot-time variant. Android's own boot does
not launch the VM, so add a Magisk service script:

```sh
# /data/adb/service.d/60-openwrt.sh
#!/system/bin/sh
(
  sleep 90
  [ -x /data/local/openwrt/openwrt.sh ] || exit 0
  /data/local/openwrt/openwrt.sh status 2>/dev/null | grep -q running && exit 0
  /data/local/openwrt/openwrt.sh boot >/dev/null 2>&1 &
) &
```

Needs `chmod 755`. The delay matters: `/data` and the network must be up first.

## Traps

| Trap | Detail |
|---|---|
| **`reboot` inside the guest stops the whole VM** | crosvm exits; there is no guest reboot. Use `./openwrt.sh restart`. `status` then says `stopped`. |
| Package manager is `apk`, not `opkg` | OpenWrt 24.10+ uses apk-tools. `opkg` does not exist. `apk update` then `apk add`. |
| The 29 MB image looks full | It is not. The kernel resizes ext4 on boot: `EXT4-fs (vda): resizing filesystem from 7399 to 262144 blocks`. Do the `truncate` before first boot. |
| `e2fsck` exit 1 | Normal (it fixed something). Only 2+ is a real failure. |
| Guest is unreachable | Check `ip -4 addr show` on the host for the LAN bridge, and confirm `LAN_GUEST_IP` is in the same subnet as `br0`. |
| Two hosts answering on the same IP | `deploy-openwrt.sh` refuses if `--guest-ip` is already assigned. Do not skip that check. |

## What this does *not* give you

The guest reaches the internet through the host's cellular uplink, but devices on
the hotspot still have the **host** (`192.168.0.1`) as their gateway — they do not
route through the VM. Making the VM a real gateway for other clients means
changing their gateway/DNS or taking over DHCP. That is network design on top of
the deployment, and is intentionally left out of this document.

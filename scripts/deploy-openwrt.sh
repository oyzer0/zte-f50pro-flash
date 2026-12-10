#!/bin/bash
# Deploy an OpenWrt VM onto a rooted ZTE F50 Pro (Android Virtualization Framework).
#
# Scope: making OpenWrt boot, reachable on the LAN, and restart-safe.
# It deliberately does NOT install or configure any proxy / transparent-gateway
# software. That is a separate concern with its own failure modes.
#
# What this does:
#   1. verifies the device actually supports AVF (arm64 + /dev/kvm + /dev/net/tun)
#   2. fetches and SHA256-verifies the crosvm bundle
#   3. generates vm.conf (CPU/RAM/disk/LAN address)
#   4. grows the rootfs to the target disk size and fsck's it
#   5. runs the bundle's own `preflight`, then `start`
#
# Usage:
#   ./deploy-openwrt.sh [options]
#     --guest-ip <ip>     OpenWrt LAN address, default 192.168.0.254
#     --host-ip <ip>      host side of the LAN bridge, default: the device's br0
#     --disk <size>       default 1G
#     --cpus <n>          default 4
#     --mem <mib>         default 384
#     --pkg <path>        use a local bundle instead of downloading
#     --no-start          deploy only
#
# Run this ON the device (adb shell, as root), not on the host.
set -euo pipefail

VM_DIR=/data/local/openwrt
STAGE=/data/local/tmp/owrt-stage
PKG_URL="https://pan.kanokano.cn/d/UFI-TOOLS-UPDATE/plugins/openwrt-vm-arm64.tar.gz"
PKG_LOCAL=""

GUEST_IP=192.168.0.254
HOST_IP=""
DISK=1G
CPUS=4
MEM=384
DO_START=1

while [ $# -gt 0 ]; do
  case "$1" in
    --guest-ip) GUEST_IP="$2"; shift 2 ;;
    --host-ip)  HOST_IP="$2";  shift 2 ;;
    --disk)     DISK="$2";     shift 2 ;;
    --cpus)     CPUS="$2";     shift 2 ;;
    --mem)      MEM="$2";      shift 2 ;;
    --pkg)      PKG_LOCAL="$2"; shift 2 ;;
    --no-start) DO_START=0;    shift ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

say() { echo "[deploy] $*"; }
die() { echo "[deploy] FAIL: $*" >&2; exit 1; }

# ---- 1. hardware prerequisites -------------------------------------------
[ "$(getprop ro.product.cpu.abi 2>/dev/null)" = "arm64-v8a" ] || die "not arm64-v8a"
[ -c /dev/kvm ]      || die "/dev/kvm missing - this Android build has no AVF support"
[ -c /dev/net/tun ]  || die "/dev/net/tun missing"
say "kvm + tun present, arch ok"

if [ -z "$HOST_IP" ]; then
  HOST_IP="$(ip -4 -o addr show dev br0 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -1)"
  [ -n "$HOST_IP" ] || die "could not read br0 address; pass --host-ip"
fi
say "LAN host=$HOST_IP guest=$GUEST_IP"

# The guest address must not already be in use, or two hosts will fight over it.
if ip -4 -o addr show 2>/dev/null | awk '{split($4,a,"/");print a[1]}' | grep -Fxq "$GUEST_IP"; then
  die "$GUEST_IP is already assigned to a local interface"
fi

# ---- 2. fetch + verify ---------------------------------------------------
rm -rf "$STAGE"; mkdir -p "$STAGE"
if [ -n "$PKG_LOCAL" ]; then
  cp "$PKG_LOCAL" "$STAGE/pkg.tar.gz"
else
  say "downloading bundle (~18 MB)"
  CURL=/data/data/com.minikano.f50_sms/files/curl
  [ -x "$CURL" ] || CURL=curl
  "$CURL" -sL --connect-timeout 15 --max-time 300 -o "$STAGE/pkg.tar.gz" "$PKG_URL" \
    || die "download failed"
fi

tar -xzf "$STAGE/pkg.tar.gz" -C "$STAGE" || die "extract failed"
for f in Image SHA256SUMS crosvm garp kvm-probe openwrt.img openwrt.sh ra6 sparse-writer; do
  [ -s "$STAGE/$f" ] || die "bundle missing $f"
done
( cd "$STAGE" && sha256sum -c SHA256SUMS >/dev/null 2>&1 ) || die "checksum mismatch - refusing to continue"
say "checksums verified"

# ---- 3. vm.conf ----------------------------------------------------------
# NOTE: writable by root only; it is parsed as shell.
mkdir -p "$VM_DIR"
cat > "$VM_DIR/vm.conf" <<EOF
ROOT_DEVICE='/dev/vda'
VM_CPUS='$CPUS'
VM_CPU_AFFINITY='auto'
VM_NET_QUEUES='auto'
VM_MEMORY_MIB='$MEM'
DISK_SIZE='$DISK'
CROSVM_EXTRA_ARGS=''
AUTO_TAKEOVER='0'
NETWORK_MONITOR='1'
IPV6_PASSTHROUGH='0'
CROSVM_PATH='auto'
CELLULAR_IFACE='auto'
CELLULAR_ROUTE_TABLE='auto'
TETHER_IFACE_PATTERNS='auto'
TETHER_MODE='directbr0'
BOOT_DELAY='0'
LAN_HOST_IP='$HOST_IP'
LAN_GUEST_IP='$GUEST_IP'
LAN_NETMASK='255.255.255.0'
EOF
chmod 600 "$VM_DIR/vm.conf"
say "wrote $VM_DIR/vm.conf"

# ---- 4. install + grow rootfs -------------------------------------------
for f in Image SHA256SUMS crosvm garp kvm-probe openwrt.img openwrt.sh ra6 sparse-writer; do
  cp -f "$STAGE/$f" "$VM_DIR/"
done
chmod 755 "$VM_DIR/openwrt.sh" "$VM_DIR/crosvm" "$VM_DIR/kvm-probe" \
          "$VM_DIR/ra6" "$VM_DIR/garp" "$VM_DIR/sparse-writer"
chmod 600 "$VM_DIR/openwrt.img" "$VM_DIR/Image"

truncate -s "$DISK" "$VM_DIR/openwrt.img"
e2fsck -fy "$VM_DIR/openwrt.img" >/dev/null 2>&1 || true
say "disk grown to $DISK (the guest resizes ext4 itself on boot)"

# ---- 5. preflight + start -----------------------------------------------
cd "$VM_DIR"
./openwrt.sh preflight || die "preflight failed - see message above"
say "preflight ok"

if [ "$DO_START" = "1" ]; then
  ./openwrt.sh start
  say "waiting ~45s for the guest to boot"
  sleep 45
  ./openwrt.sh status
fi

cat <<EOF

Next:
  LuCI   http://$GUEST_IP/            (root, no password until you set one)
  SSH    ssh root@$GUEST_IP           (set a password first, or drop in a key)
  Manage ./openwrt.sh {start|stop|restart|status|logs|preflight}

Two things that surprise people:
  * `reboot` inside the guest stops the whole VM. Use ./openwrt.sh restart.
  * The guest only reaches the internet through the host's cellular uplink;
    devices on the hotspot still use the host as gateway unless you change them.
EOF

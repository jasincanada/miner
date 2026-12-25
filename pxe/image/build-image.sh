#!/usr/bin/env bash
# build-image.sh -- build the diskless PXE mining image on the pxe-host.
#
# Produces in /srv/pxe/www:  vmlinuz, initramfs.img, rootfs.squashfs
# and refreshes /srv/pxe/tftp/boot.ipxe.
#
# The rootfs is a minimal Ubuntu (same release as the pxe-host) with the
# kernel, both miners, and the autodetect units baked in. Miner binaries
# are downloaded from the official GitHub releases and verified against
# the publishers' checksum files. Nothing in the image is written to any
# disk at boot time; it runs entirely from RAM.
set -euo pipefail

IMG_DIR=$(cd "$(dirname "$0")" && pwd)
WORK=${WORK:-/srv/build}
ROOTFS=$WORK/rootfs
INITRD=$WORK/initramfs
WWW=/srv/pxe/www
TFTP=/srv/pxe/tftp
CODENAME=$(lsb_release -cs)
MIRROR=${MIRROR:-http://archive.ubuntu.com/ubuntu}
XMRIG_VER=6.27.0
SRB_VER=3.8.3
SRB_DIR=3-8-3

[ "$(id -u)" = 0 ] || { echo "run as root"; exit 1; }
mkdir -p "$WORK" "$WWW" "$TFTP"

cleanup_mounts() {
  for d in dev/pts dev proc sys; do
    mountpoint -q "$ROOTFS/$d" && umount -l "$ROOTFS/$d" || true
  done
}
trap cleanup_mounts EXIT

# ---------------------------------------------------------------- rootfs ---
if [ ! -d "$ROOTFS/etc" ]; then
  echo "== debootstrap $CODENAME =="
  debootstrap --variant=minbase "$CODENAME" "$ROOTFS" "$MIRROR"
fi

# Full component set (nvidia packages live outside main).
rm -f "$ROOTFS/etc/apt/sources.list.d/ubuntu.sources"
cat > "$ROOTFS/etc/apt/sources.list" <<EOF
deb $MIRROR $CODENAME main restricted universe multiverse
deb $MIRROR $CODENAME-updates main restricted universe multiverse
deb $MIRROR $CODENAME-security main restricted universe multiverse
EOF
cp /etc/resolv.conf "$ROOTFS/etc/resolv.conf" 2>/dev/null || true
printf '#!/bin/sh\nexit 101\n' > "$ROOTFS/usr/sbin/policy-rc.d"
chmod +x "$ROOTFS/usr/sbin/policy-rc.d"

mount --bind /dev "$ROOTFS/dev"
mount --bind /dev/pts "$ROOTFS/dev/pts" || true
mount -t proc proc "$ROOTFS/proc"
mount -t sysfs sys "$ROOTFS/sys"

echo "== packages =="
chroot "$ROOTFS" /usr/bin/env DEBIAN_FRONTEND=noninteractive apt-get update
chroot "$ROOTFS" /usr/bin/env DEBIAN_FRONTEND=noninteractive apt-get install -y \
  --no-install-recommends \
  linux-image-generic systemd systemd-sysv udev kmod iproute2 \
  openssh-server pciutils usbutils curl ca-certificates iputils-ping \
  busybox-static

# NVIDIA driver: best effort. The GPU path stays inert without it; the
# CPU path (the EPYC's path) does not depend on it.
echo "== nvidia (best effort) =="
NVBRANCH=""
for b in 590 580 575 570 565; do
  if chroot "$ROOTFS" apt-cache show "linux-modules-nvidia-$b-generic" >/dev/null 2>&1; then
    NVBRANCH=$b
    break
  fi
done
if [ -n "$NVBRANCH" ]; then
  echo "nvidia branch: $NVBRANCH"
  chroot "$ROOTFS" /usr/bin/env DEBIAN_FRONTEND=noninteractive apt-get install -y \
    --no-install-recommends \
    "linux-modules-nvidia-$NVBRANCH-generic" "nvidia-utils-$NVBRANCH" \
    "libnvidia-compute-$NVBRANCH" \
    || echo "WARN: nvidia install failed -- GPU path will be inert"
else
  echo "WARN: no packaged nvidia modules for this release -- GPU path inert"
fi
cleanup_mounts
trap - EXIT
rm -f "$ROOTFS/usr/sbin/policy-rc.d"

KVER=$(basename "$(ls -d "$ROOTFS"/lib/modules/* | head -1)")
echo "kernel: $KVER"

# ---------------------------------------------------------------- miners ---
DL=$WORK/downloads
mkdir -p "$DL"
cd "$DL"

if [ ! -f xmrig-$XMRIG_VER-linux-static-x64.tar.gz ]; then
  curl -fsSL -O "https://github.com/xmrig/xmrig/releases/download/v$XMRIG_VER/xmrig-$XMRIG_VER-linux-static-x64.tar.gz"
  curl -fsSL -O "https://github.com/xmrig/xmrig/releases/download/v$XMRIG_VER/SHA256SUMS"
fi
grep "xmrig-$XMRIG_VER-linux-static-x64.tar.gz" SHA256SUMS > xmrig.sum
sha256sum -c xmrig.sum
mkdir -p "$ROOTFS/opt/miners/xmrig"
tar -xzf "xmrig-$XMRIG_VER-linux-static-x64.tar.gz" -C "$ROOTFS/opt/miners/xmrig" --strip-components=1

if [ ! -f "SRBMiner-Multi-$SRB_DIR-Linux.tar.gz" ]; then
  curl -fsSL -O "https://github.com/doktor83/SRBMiner-Multi/releases/download/$SRB_VER/SRBMiner-Multi-$SRB_DIR-Linux.tar.gz"
  curl -fsSL -O "https://github.com/doktor83/SRBMiner-Multi/releases/download/$SRB_VER/SRBMiner-Multi-$SRB_DIR-Linux.tar.md5"
fi
md5sum -c "SRBMiner-Multi-$SRB_DIR-Linux.tar.md5"
mkdir -p "$ROOTFS/opt/miners/srbminer"
tar -xzf "SRBMiner-Multi-$SRB_DIR-Linux.tar.gz" -C "$ROOTFS/opt/miners/srbminer" --strip-components=1

[ -x "$ROOTFS/opt/miners/xmrig/xmrig" ] || { echo "xmrig binary missing"; exit 1; }
[ -x "$ROOTFS/opt/miners/srbminer/SRBMiner-MULTI" ] || { echo "SRBMiner binary missing"; exit 1; }
echo "miners installed: xmrig $XMRIG_VER, SRBMiner-MULTI $SRB_VER (checksums verified)"

# ------------------------------------------------------------- rootfs cfg --
install -m 0755 "$IMG_DIR/miner-autodetect.sh" "$ROOTFS/usr/local/bin/miner-autodetect"
install -m 0755 "$IMG_DIR/xmrig-run.sh"        "$ROOTFS/usr/local/bin/xmrig-run"
install -m 0755 "$IMG_DIR/srbminer-run.sh"     "$ROOTFS/usr/local/bin/srbminer-run"
install -m 0644 "$IMG_DIR/miner-autodetect.service" "$ROOTFS/etc/systemd/system/"
install -m 0644 "$IMG_DIR/xmrig.service"            "$ROOTFS/etc/systemd/system/"
install -m 0644 "$IMG_DIR/srbminer-gpu.service"     "$ROOTFS/etc/systemd/system/"
mkdir -p "$ROOTFS/etc/xmrig"
install -m 0644 "$IMG_DIR/config.json.template" "$ROOTFS/etc/xmrig/config.json.template"

# DHCP on whatever the first NIC is called.
mkdir -p "$ROOTFS/etc/systemd/network"
cat > "$ROOTFS/etc/systemd/network/10-dhcp.network" <<'EOF'
[Match]
Name=en* eth*

[Network]
DHCP=yes
EOF

# Logs stay in RAM.
mkdir -p "$ROOTFS/etc/systemd/journald.conf.d"
cat > "$ROOTFS/etc/systemd/journald.conf.d/volatile.conf" <<'EOF'
[Journal]
Storage=volatile
EOF

# SSH: key-only, for verification and debugging on the LAN.
mkdir -p "$ROOTFS/etc/ssh/sshd_config.d"
cat > "$ROOTFS/etc/ssh/sshd_config.d/60-miner.conf" <<'EOF'
PasswordAuthentication no
PermitRootLogin prohibit-password
EOF
KEYF=""
for f in /home/pxeops/.ssh/authorized_keys /root/.ssh/authorized_keys; do
  [ -s "$f" ] && KEYF=$f && break
done
if [ -n "$KEYF" ]; then
  mkdir -p "$ROOTFS/root/.ssh"
  cp "$KEYF" "$ROOTFS/root/.ssh/authorized_keys"
  chmod 700 "$ROOTFS/root/.ssh"
  chmod 600 "$ROOTFS/root/.ssh/authorized_keys"
  echo "baked builder SSH key from $KEYF"
else
  echo "WARN: no authorized_keys found -- image will have no SSH access"
fi

# Fresh machine identity per boot; hostname comes from DHCP / cmdline.
: > "$ROOTFS/etc/machine-id"
rm -f "$ROOTFS/etc/hostname"
printf '# root is a RAM overlay assembled by the initramfs\n' > "$ROOTFS/etc/fstab"

chroot "$ROOTFS" systemctl enable \
  systemd-networkd.service ssh.service \
  miner-autodetect.service xmrig.service srbminer-gpu.service

# -------------------------------------------------------------- initramfs --
echo "== initramfs =="
rm -rf "$INITRD"
mkdir -p "$INITRD"/{bin,etc,proc,sys,dev,newroot,mnt}
cp "$ROOTFS/bin/busybox" "$INITRD/bin/busybox"
for app in sh mount umount switch_root modprobe insmod ip udhcpc wget \
           mkdir mknod cat echo sleep ln ls basename hostname seq cp mv; do
  ln -sf busybox "$INITRD/bin/$app"
done
install -m 0755 "$IMG_DIR/init" "$INITRD/init"
install -m 0755 "$IMG_DIR/udhcpc.script" "$INITRD/etc/udhcpc.script"

MODSRC=$ROOTFS/lib/modules/$KVER
mkdir -p "$INITRD/lib/modules/$KVER/kernel"
for sub in drivers/net drivers/block drivers/virtio fs/squashfs fs/overlayfs \
           lib crypto net/packet drivers/hv net/core; do
  if [ -d "$MODSRC/kernel/$sub" ]; then
    mkdir -p "$INITRD/lib/modules/$KVER/kernel/$(dirname "$sub")"
    cp -r "$MODSRC/kernel/$sub" "$INITRD/lib/modules/$KVER/kernel/$sub"
  fi
done
depmod -b "$INITRD" "$KVER" 2>/dev/null \
  || busybox depmod -b "$INITRD" "$KVER" 2>/dev/null \
  || cp "$MODSRC"/modules.dep* "$MODSRC"/modules.alias* "$INITRD/lib/modules/$KVER/" 2>/dev/null \
  || true

cp "$ROOTFS/boot/vmlinuz-$KVER" "$WWW/vmlinuz"
(cd "$INITRD" && find . -print0 | cpio --null -o --format=newc 2>/dev/null | gzip -9) > "$WWW/initramfs.img"

# --------------------------------------------------------------- squashfs --
echo "== squashfs =="
mksquashfs "$ROOTFS" "$WWW/rootfs.squashfs" -comp gzip -noappend \
  -e boot proc sys dev run tmp

cp "$IMG_DIR/../tftp/boot.ipxe" "$TFTP/boot.ipxe"
# autoexec.ipxe is iPXE's fallback name for the boot script; keep it in
# step, and keep both world-readable for the TFTP daemon (see setup-host.sh).
cp "$IMG_DIR/../tftp/boot.ipxe" "$TFTP/autoexec.ipxe"
chmod 644 "$TFTP/boot.ipxe" "$TFTP/autoexec.ipxe"
cp "$IMG_DIR/../tftp/boot.ipxe" "$WWW/boot.ipxe" 2>/dev/null || true

echo "== artifacts =="
ls -lh "$WWW"
sha256sum "$WWW"/vmlinuz "$WWW"/initramfs.img "$WWW"/rootfs.squashfs
echo "BUILD OK"

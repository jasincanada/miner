#!/usr/bin/env bash
# Run as root ON the pxe-host VM, from a checkout of this repo.
# Installs the proxyDHCP config, the iPXE binaries and the HTTP service.
# Idempotent: safe to re-run after editing the repo copies.
set -euo pipefail

REPO_DIR=$(cd "$(dirname "$0")/.." && pwd)
[ "$(id -u)" = 0 ] || { echo "run as root"; exit 1; }

IFACE=$(ip route show default | awk '{print $5; exit}')
[ -n "$IFACE" ] || { echo "no default-route interface found"; exit 1; }
echo "LAN interface: $IFACE"

mkdir -p /srv/pxe/tftp /srv/pxe/www

# dnsmasq proxy config (interface substituted in)
sed "s/__IFACE__/$IFACE/" "$REPO_DIR/host/dnsmasq-pxe.conf" > /etc/dnsmasq.d/pxe.conf

# iPXE binaries from the distro package. Search only directories that
# exist: Ubuntu 26.04 ships the binaries under /usr/lib/ipxe and has no
# /usr/share/ipxe at all, and find over a missing path exits non-zero --
# with pipefail + set -e that killed this script mid-run in the first
# deployment, before the steps below had run. (They were finished by hand
# in the VM that time; the script now completes cleanly end to end.)
IPXE_DIRS=()
for d in /usr/lib/ipxe /usr/share/ipxe; do
  if [ -d "$d" ]; then IPXE_DIRS+=("$d"); fi
done
for f in ipxe.efi undionly.kpxe; do
  src=""
  if [ "${#IPXE_DIRS[@]}" -gt 0 ]; then
    src=$(find "${IPXE_DIRS[@]}" -name "$f" 2>/dev/null | head -1 || true)
  fi
  [ -n "$src" ] || { echo "missing ipxe binary $f (is the ipxe package installed?)"; exit 1; }
  cp "$src" /srv/pxe/tftp/
done

# Boot script. Ship it under both names: boot.ipxe is the filename handed
# out by dhcp-boot; autoexec.ipxe is the name iPXE itself falls back to,
# and the firmware path in the first deployment ended up asking for it.
cp "$REPO_DIR/tftp/boot.ipxe" /srv/pxe/tftp/boot.ipxe
cp "$REPO_DIR/tftp/boot.ipxe" /srv/pxe/tftp/autoexec.ipxe

# Everything in the TFTP root must be world-readable: the TFTP daemon
# serves these files to unauthenticated LAN clients, and a 640 root-owned
# copy (what the first deployment produced) is not readable on the
# daemon's serving path.
for f in /srv/pxe/tftp/boot.ipxe /srv/pxe/tftp/autoexec.ipxe \
         /srv/pxe/tftp/ipxe.efi /srv/pxe/tftp/undionly.kpxe; do
  if [ -f "$f" ]; then chmod 644 "$f"; fi
done

# HTTP service for the big artifacts
cp "$REPO_DIR/host/http-pxe.service" /etc/systemd/system/http-pxe.service
systemctl daemon-reload
systemctl enable dnsmasq http-pxe
systemctl restart dnsmasq http-pxe

echo "--- status ---"
systemctl --no-pager -l status dnsmasq http-pxe | head -30
ss -lunp | grep -E ':(67|69|4011)\b' || true
ss -ltnp | grep ':80\b' || true
echo "pxe-host setup complete"

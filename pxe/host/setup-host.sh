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

# iPXE binaries from the distro package
for f in ipxe.efi undionly.kpxe; do
  src=$(find /usr/lib/ipxe /usr/share/ipxe -name "$f" 2>/dev/null | head -1)
  [ -n "$src" ] || { echo "missing ipxe binary $f (is the ipxe package installed?)"; exit 1; }
  cp "$src" /srv/pxe/tftp/
done

# Boot script
cp "$REPO_DIR/tftp/boot.ipxe" /srv/pxe/tftp/boot.ipxe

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

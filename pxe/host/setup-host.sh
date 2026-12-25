#!/usr/bin/env bash
# Run as root ON the pxe-host VM, from a checkout of this repo.
# Installs the proxyDHCP config, the iPXE binaries and the HTTP service.
# Idempotent: safe to re-run after editing the repo copies.
set -euo pipefail

REPO_DIR=$(cd "$(dirname "$0")/.." && pwd)
[ "$(id -u)" = 0 ] || { echo "run as root"; exit 1; }

# Guard: the pxe-host seed must never boot with the committed placeholder
# still standing in for pxeops's SSH key (see host/user-data.yaml). If the
# placeholder reached a live authorized_keys, the seed was copied by hand
# without the injection step in New-PxeSeedVolume (host/New-PxeHostVm.ps1)
# -- fail loudly here rather than run a host whose operator key is a
# literal placeholder string.
if grep -qs '__PXEOPS_SSH_PUBLIC_KEY__' /home/pxeops/.ssh/authorized_keys; then
  echo "ERROR: pxeops authorized_keys still contains __PXEOPS_SSH_PUBLIC_KEY__" >&2
  echo "The CIDATA seed was built without key injection. Rebuild it with" >&2
  echo "New-PxeSeedVolume (host/New-PxeHostVm.ps1) and a real public key." >&2
  exit 1
fi

IFACE=$(ip route show default | awk '{print $5; exit}')
[ -n "$IFACE" ] || { echo "no default-route interface found"; exit 1; }
echo "LAN interface: $IFACE"

# Derive the proxy subnet + netmask from that interface's own IPv4
# address/prefix, so the dnsmasq config carries no hardcoded LAN values.
CIDR=$(ip -o -f inet addr show "$IFACE" | awk '{print $4; exit}')
[ -n "$CIDR" ] || { echo "no IPv4 address on $IFACE"; exit 1; }
IPADDR="${CIDR%/*}"
PREFIX="${CIDR#*/}"
SUBNET=""
NETMASK=""
OLD_IFS="$IFS"; IFS=. read -r -a OCTETS <<< "$IPADDR"; IFS="$OLD_IFS"
[ "${#OCTETS[@]}" = 4 ] || { echo "cannot parse IPv4 address '$IPADDR'"; exit 1; }
for i in 0 1 2 3; do
  bits=$(( PREFIX - i * 8 ))
  if [ "$bits" -ge 8 ]; then mask_octet=255
  elif [ "$bits" -le 0 ]; then mask_octet=0
  else mask_octet=$(( 256 - (1 << (8 - bits)) ))
  fi
  NETMASK="${NETMASK:+$NETMASK.}$mask_octet"
  SUBNET="${SUBNET:+$SUBNET.}$(( OCTETS[i] & mask_octet ))"
done
echo "Proxy subnet: $SUBNET / $NETMASK (from $IFACE $CIDR)"

mkdir -p /srv/pxe/tftp /srv/pxe/www

# dnsmasq proxy config (interface, subnet and netmask substituted in)
sed -e "s/__IFACE__/$IFACE/" \
    -e "s/__SUBNET__/$SUBNET/" \
    -e "s/__NETMASK__/$NETMASK/" \
  "$REPO_DIR/host/dnsmasq-pxe.conf" > /etc/dnsmasq.d/pxe.conf
# Fail loudly if any placeholder survived substitution.
if grep -q '__IFACE__\|__SUBNET__\|__NETMASK__' /etc/dnsmasq.d/pxe.conf; then
  echo "ERROR: unsubstituted placeholder left in /etc/dnsmasq.d/pxe.conf" >&2
  exit 1
fi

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

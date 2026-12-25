#!/bin/bash
# miner-autodetect: runs once at boot, before the miner units.
# CPU mining always runs. GPU mining is enabled only when an NVIDIA GPU
# is really there and its driver loads -- the flag file gates the
# srbminer-gpu.service unit (ConditionPathExists).
set -u
mkdir -p /run/miner

# Optional per-machine hostname pinned from the boot file
# (e.g. boot-<mac>.ipxe adds miner.hostname=epyc to the kernel cmdline).
#
# The hostname is set by writing /etc/hostname and calling `hostname`
# directly. Do NOT use hostnamectl here: this unit runs with
# DefaultDependencies=no, ordered only after local-fs.target, so dbus /
# systemd-hostnamed cannot be expected to be up yet -- hostnamectl failed
# in that window, and because this script used to ignore the failure the
# pin silently never applied. A failed pin now fails this unit visibly
# (message on stderr, non-zero exit) instead of falling back in silence.
PINNED_HOSTNAME=""
for p in $(cat /proc/cmdline); do
  case "$p" in
    miner.hostname=*) PINNED_HOSTNAME="${p#miner.hostname=}" ;;
  esac
done

if [ -n "$PINNED_HOSTNAME" ]; then
  case "$PINNED_HOSTNAME" in
    *[!A-Za-z0-9-]*)
      echo "autodetect: ERROR: miner.hostname '$PINNED_HOSTNAME' is not a valid hostname" >&2
      exit 1
      ;;
  esac
  if ! printf '%s\n' "$PINNED_HOSTNAME" > /etc/hostname; then
    echo "autodetect: ERROR: could not write /etc/hostname for pinned hostname '$PINNED_HOSTNAME'" >&2
    exit 1
  fi
  if ! hostname "$PINNED_HOSTNAME"; then
    echo "autodetect: ERROR: 'hostname $PINNED_HOSTNAME' failed -- pin NOT applied" >&2
    exit 1
  fi
  echo "autodetect: hostname pinned to $PINNED_HOSTNAME"
fi

GPU_OK=0
if lspci -d 10de: -n 2>/dev/null | grep -qE '030[02]:'; then
  echo "autodetect: NVIDIA GPU found on PCI, probing driver"
  if modprobe nvidia 2>/dev/null && command -v nvidia-smi >/dev/null 2>&1 \
     && nvidia-smi -L >/dev/null 2>&1; then
    GPU_OK=1
  else
    echo "autodetect: NVIDIA GPU present but driver not usable -- GPU path off"
  fi
fi

if [ "$GPU_OK" = 1 ]; then
  touch /run/miner/gpu-ok
  echo "autodetect: GPU mining ENABLED (SRBMiner / Pearl)"
else
  echo "autodetect: no usable NVIDIA GPU -- CPU mining only (XMRig / RandomX)"
fi
exit 0

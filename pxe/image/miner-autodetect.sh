#!/bin/bash
# miner-autodetect: runs once at boot, before the miner units.
# CPU mining always runs. GPU mining is enabled only when an NVIDIA GPU
# is really there and its driver loads -- the flag file gates the
# srbminer-gpu.service unit (ConditionPathExists).
set -u
mkdir -p /run/miner

# Optional per-machine hostname pinned from the boot file
# (e.g. boot-<mac>.ipxe adds miner.hostname=epyc to the kernel cmdline).
for p in $(cat /proc/cmdline); do
  case "$p" in
    miner.hostname=*) hostnamectl set-hostname "${p#miner.hostname=}" ;;
  esac
done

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

#!/bin/bash
# srbminer-run: GPU mining on Pearl, same shape as the proven 5900X
# container GPU instance (SRBMiner-MULTI, pearlhash, unmineable :4444,
# CPU mining inside SRBMiner disabled -- XMRig owns the CPU).
set -e

HOST=$(hostname -s 2>/dev/null || echo pxe)
case "$HOST" in
  ""|localhost)
    MAC=$(cat /sys/class/net/*/address 2>/dev/null | head -1 | tr -d ':')
    HOST="pxe-${MAC: -6}"
    ;;
esac

echo "srbminer-run: wallet Pearl-salad.${HOST}-gpu"
exec /opt/miners/srbminer/SRBMiner-MULTI \
  --algorithm pearlhash \
  --pool pearlpow.unmineable.com:4444 \
  --wallet "Pearl-salad.${HOST}-gpu" \
  --disable-cpu

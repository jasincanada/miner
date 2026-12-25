#!/bin/bash
# xmrig-run: generate the effective config (worker name from hostname)
# and exec XMRig. Runs as the xmrig.service main process.
set -e

HOST=$(hostname -s 2>/dev/null || echo pxe)
case "$HOST" in
  ""|localhost)
    MAC=$(cat /sys/class/net/*/address 2>/dev/null | head -1 | tr -d ':')
    HOST="pxe-${MAC: -6}"
    ;;
esac

# Proof trail: huge-page state goes to the journal on every start.
echo "xmrig-run: worker Pearl-salad.${HOST}-cpu"
grep -E 'HugePages_(Total|Free)|Hugepagesize' /proc/meminfo || true

sed -e "s/__WORKER__/Pearl-salad.${HOST}-cpu/" \
  /etc/xmrig/config.json.template > /etc/xmrig/config.json

exec /opt/miners/xmrig/xmrig -c /etc/xmrig/config.json

#!/bin/sh
# Pearl miner start script for the desktop container.
# Configuration comes from environment variables. The default payout
# wallet is set in the Dockerfile (public address only, no secrets).
#
# Two miners run under this supervisor:
#   GPU (always): SRBMiner-MULTI, PearlHash, on the unMineable PearlPow
#     pool. Mines PRL, pays out in SOL. Login is the unMineable account
#     alias (address mode only if a SOL address is given).
#   CPU (one at a time, CPU_MINER): XMRig (default) or SRBMiner-MULTI,
#     RandomX on unMineable, same account login with the CPU worker.
#     The unselected CPU miner stays installed in the image, idle.
#
# Required:
#   PAYOUT_WALLET  Account mining alias (e.g. Pearl-salad) or legacy SOL address.
# Optional (GPU):
#   WORKER   default: worker1 (used as <alias>.<worker> in account mode)
#   POOL     default: pearlpow.unmineable.com:4444 (TLS). For TCP set
#            POOL=pearlpow.unmineable.com:3333 and USE_TLS=false.
#   GPU_FAN, GPU_POWER_LIMIT  optional; add --gpu-fan0 / --gpu-plimit0. Off by default.
#   USE_TLS  default: true; set to "false" to omit --tls true
# Optional (CPU):
#   CPU_MINER   xmrig (default) | srbminer | none
#   CPU_WORKER  default: 5900x-cpu (login <alias>.5900x-cpu)
#   CPU_POOL    default: rx.unmineable.com:3333
#   CPU_THREADS default: 12 (the standing 6-core / 12-thread budget;
#               no huge pages, nice 19 idle priority)
set -eu

if [ -z "${PAYOUT_WALLET:-}" ]; then
    echo "ERROR: PAYOUT_WALLET is not set. Refusing to start." >&2
    echo "Set it to your Solana wallet address with -e PAYOUT_WALLET=..." >&2
    exit 1
fi

WORKER="${WORKER:-worker1}"

# Build an unMineable login for a worker from PAYOUT_WALLET.
# Account mode (default): PAYOUT_WALLET holds the unMineable account alias,
# login is <alias>.<worker>. Legacy address mode: if PAYOUT_WALLET looks
# like a Solana address, login is SOL:<address>.<worker>. A value already
# carrying the SOL: prefix is used as-is.
make_login() {
    case "$1" in
        SOL:*) printf %s "$1" ;;
        *) if printf %s "$1" | grep -Eq "^[1-9A-HJ-NP-Za-km-z]{32,44}$"; then
               printf "SOL:%s.%s" "$1" "$2"
           else
               printf "%s.%s" "$1" "$2"
           fi ;;
    esac
}

WALLET_LOGIN="$(make_login "$PAYOUT_WALLET" "$WORKER")"
POOL="${POOL:-pearlpow.unmineable.com:4444}"
USE_TLS="${USE_TLS:-true}"

CPU_MINER="${CPU_MINER:-xmrig}"
CPU_WORKER="${CPU_WORKER:-5900x-cpu}"
CPU_POOL="${CPU_POOL:-rx.unmineable.com:3333}"
CPU_THREADS="${CPU_THREADS:-12}"
CPU_LOGIN="$(make_login "$PAYOUT_WALLET" "$CPU_WORKER")"

# Fail-fast GPU sanity check: log what the container sees. A missing
# nvidia-smi binary alone is only a warning (PATH quirks happen); the
# miner itself will fail clearly if no GPU is present, and with
# --disable-cpu it exits instead of mining on CPU.
if command -v nvidia-smi >/dev/null 2>&1; then
    echo "--- GPU seen by container ---"
    nvidia-smi || echo "WARNING: nvidia-smi ran but reported an error."
else
    echo "WARNING: nvidia-smi not found in container; continuing and letting the miner report GPU status."
fi

# TLS note: unMineable's SSL endpoint is a different port (4444), not
# a flag on the TCP port. If TLS is requested and POOL is still the
# standard TCP endpoint, switch to the SSL endpoint automatically.
if [ "$USE_TLS" = "true" ] && [ "$POOL" = "pearlpow.unmineable.com:3333" ]; then
    POOL="pearlpow.unmineable.com:4444"
fi

# Build the GPU miner command. --tls true is appended only when USE_TLS=true.
set -- /opt/srbminer/SRBMiner-MULTI \
    --disable-cpu \
    --algorithm pearlhash \
    --pool "$POOL" \
    --wallet "$WALLET_LOGIN"

if [ "$USE_TLS" = "true" ]; then
    set -- "$@" --tls true
fi

# Fan/power requests are opt-in: on Docker Desktop/WSL2 the NVML write calls
# fail with "Insufficient Permissions", so they are off by default.
if [ -n "${GPU_FAN:-}" ]; then
    set -- "$@" --gpu-fan0 "$GPU_FAN"
fi
if [ -n "${GPU_POWER_LIMIT:-}" ]; then
    set -- "$@" --gpu-plimit0 "$GPU_POWER_LIMIT"
fi

echo "--- Starting SRBMiner-MULTI (GPU) ---"
echo "Pool:   $POOL"
echo "Wallet: $WALLET_LOGIN"
echo "TLS:    $USE_TLS"
echo "GPU:    automatic intensity; fan=${GPU_FAN:-not requested} power_limit=${GPU_POWER_LIMIT:-not requested}"
echo "Command template: SRBMiner-MULTI --disable-cpu --algorithm pearlhash --pool <pool> --wallet <alias>.<worker>[ --tls true ][ --gpu-fan0 \$GPU_FAN ][ --gpu-plimit0 \$GPU_POWER_LIMIT ]"

# Keep the shell alive to supervise the miners in detached Docker runs.
"$@" &
gpu_pid=$!

# Start the selected CPU miner, if any. It runs at nice 19 (idle
# priority) inside the standing thread budget; the unselected CPU
# miner is present in the image but is never started.
cpu_pid=""
case "$CPU_MINER" in
    xmrig)
        echo "--- Starting XMRig (CPU, RandomX) ---"
        echo "Pool:   $CPU_POOL"
        echo "Wallet: $CPU_LOGIN"
        echo "Threads: $CPU_THREADS; huge pages: off; priority: nice 19 / idle"
        nice -n 19 /opt/xmrig/xmrig \
            -o "$CPU_POOL" \
            -u "$CPU_LOGIN" \
            -p x \
            -t "$CPU_THREADS" \
            --no-huge-pages \
            --cpu-priority=0 \
            --print-time=60 &
        cpu_pid=$!
        ;;
    srbminer)
        echo "--- Starting SRBMiner-MULTI (CPU, RandomX) ---"
        echo "Pool:   $CPU_POOL"
        echo "Wallet: $CPU_LOGIN"
        echo "Threads: $CPU_THREADS; priority: nice 19 / idle"
        nice -n 19 /opt/srbminer/SRBMiner-MULTI \
            --algorithm randomx \
            --pool "$CPU_POOL" \
            --wallet "$CPU_LOGIN" \
            --cpu-threads "$CPU_THREADS" \
            --disable-gpu &
        cpu_pid=$!
        ;;
    none)
        echo "--- CPU miner disabled (CPU_MINER=none) ---"
        ;;
    *)
        echo "ERROR: CPU_MINER must be xmrig, srbminer or none (got: $CPU_MINER)" >&2
        kill -TERM "$gpu_pid" 2>/dev/null || true
        wait "$gpu_pid" 2>/dev/null || true
        exit 1
        ;;
esac

stop_miners() {
    trap '' TERM INT
    sig="$1"
    if [ -n "$cpu_pid" ]; then
        kill "-$sig" "$cpu_pid" 2>/dev/null || true
    fi
    kill "-$sig" "$gpu_pid" 2>/dev/null || true
    wait "$gpu_pid"
    status=$?
    if [ -n "$cpu_pid" ]; then
        wait "$cpu_pid" 2>/dev/null || true
    fi
    exit "$status"
}

# INT maps to TERM: a backgrounded child starts with SIGINT ignored in non-interactive sh,
# so forwarding INT would never stop the miners.
trap 'stop_miners TERM' TERM INT

if [ -z "$cpu_pid" ]; then
    wait "$gpu_pid"
    exit $?
fi

# Supervise both miners: the first one to exit takes the container
# down with its exit status (Docker's restart policy then brings the
# whole container back), the same contract the single-miner script had.
# kill -0 alone cannot see a zombie child, so check the /proc state.
proc_alive() {
    [ -d "/proc/$1" ] || return 1
    state="$(sed 's/^.*) //' "/proc/$1/stat" 2>/dev/null | cut -d' ' -f1)"
    [ -n "$state" ] && [ "$state" != "Z" ]
}

while :; do
    if ! proc_alive "$gpu_pid"; then
        wait "$gpu_pid"
        status=$?
        echo "GPU miner exited (status $status); stopping CPU miner."
        kill -TERM "$cpu_pid" 2>/dev/null || true
        wait "$cpu_pid" 2>/dev/null || true
        exit "$status"
    fi
    if ! proc_alive "$cpu_pid"; then
        wait "$cpu_pid"
        status=$?
        echo "CPU miner exited (status $status); stopping GPU miner."
        kill -TERM "$gpu_pid" 2>/dev/null || true
        wait "$gpu_pid" 2>/dev/null || true
        exit "$status"
    fi
    sleep 2
done

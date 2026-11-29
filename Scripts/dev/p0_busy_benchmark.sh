#!/bin/zsh
# P0/P5 device-link busy benchmark: write pressure + main-thread busy injection, with stage-boundary markers printed to stdout.
#
# See docs/modules/EmbeddedSystemIntegration/runtime/device-runtime-isolation-plan.md#performance-acceptance for the collection method, SLOs, and measured table
# Preconditions (the caller is responsible):
#   - The app is running and the device is ready (display log phase=ready)
#   - log stream is already collecting screenTransport + display (--level debug,
#     percentile lines are Info level); suggested: Scripts/dev/dev_log.sh display screenTransport
#   - lldb can attach to the dev-signed app process of the same user
# Stages (write pressure throughout: CLI health every 250ms, each round-trip time recorded to CSV):
#   idle-A 20s → busy-B (lldb main-thread busy loop) N s → idle-C 15s
# Usage: p0_busy_benchmark.sh <label> [busy_seconds] [cli_roundtrip_csv]
set -euo pipefail

LABEL=${1:?usage: p0_busy_benchmark.sh <label> [busy_seconds] [cli_roundtrip_csv]}
BUSY_SECONDS=${2:-10}
RT_CSV=${3:-/tmp/sv-p0-cli-rt-${LABEL}.csv}

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
BR="$ROOT_DIR/dist/SlashVibe.app/Contents/Resources/Helpers/slashvibe-device-bridge"

APP_PID=$(pgrep -x SlashVibeApp | head -1)
[[ -n "$APP_PID" ]] || { echo "FATAL: SlashVibeApp not running" >&2; exit 1 }
# P4+ goes through a helper subprocess; P3 and earlier baselines are in-process direct connections (no helper), so only a notice is shown and nothing is blocked.
if pgrep -f "Helpers/slashvibe-device-runtime" > /dev/null; then
    echo "mode: IPC (helper process present)"
else
    echo "mode: in-process (no helper process)"
fi
[[ -x "$BR" ]] || { echo "FATAL: bridge CLI missing at $BR" >&2; exit 1 }

zmodload zsh/datetime
now() { echo "${EPOCHREALTIME}" }

PRESSURE_PID=""
cleanup() { [[ -n "$PRESSURE_PID" ]] && kill "$PRESSURE_PID" 2>/dev/null || true }
trap cleanup EXIT INT TERM

echo "PRESSURE_ON  $(now) label=$LABEL"
(
    echo "timestamp,roundtrip_ms"
    while true; do
        START=$EPOCHREALTIME
        if "$BR" debug screen health > /dev/null 2>&1; then
            RT=$(( (EPOCHREALTIME - START) * 1000 ))
            printf '%s,%d\n' "$(now)" "${RT:.0}"
        else
            printf '%s,-1\n' "$(now)"
        fi
        sleep 0.25
    done
) > "$RT_CSV" &
PRESSURE_PID=$!

echo "PHASE idle-A start $(now) label=$LABEL"
sleep 20

echo "PHASE busy-B start $(now) label=$LABEL busy=${BUSY_SECONDS}s"
# Process-level saturation injection (the ADR 0009 motivating scenario: the main process's own load saturates the cooperative pool and global queues,
# rather than the whole machine lacking cores — iterations 20 burns ~8.5 cores on a 10-core machine, leaving the machine headroom).
lldb -p "$APP_PID" --batch \
    -o "expr -l Swift -- import Foundation" \
    -o "thread select 1" \
    -o "expr -l Swift -- DispatchQueue.concurrentPerform(iterations: 20) { _ in var s = Date(); while Date().timeIntervalSince(s) < ${BUSY_SECONDS} { } }" \
    > /dev/null 2>&1
echo "PHASE busy-B end $(now) label=$LABEL"

sleep 15
echo "PHASE idle-C end $(now) label=$LABEL"

kill "$PRESSURE_PID" 2>/dev/null || true
PRESSURE_PID=""
echo "PRESSURE_OFF $(now) label=$LABEL cli_csv=$RT_CSV"

#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Reproducible s2idle suspend/resume cycles with automatic RTC wake.
# Captures everything needed to tell a healthy resume from a broken one.
#
#   sudo tools/suspend-test.sh <label> [sleep-seconds] [cycles]
#   e.g. sudo tools/suspend-test.sh stock
#        sudo tools/suspend-test.sh patched-B 20 1
#        sudo tools/suspend-test.sh soak-B 60 5
#
# Results: logs/<label>-<timestamp>/
# Per-cycle verdicts are appended to cycle-results.txt as each cycle finishes,
# so a later failure/reboot does not lose the earlier evidence.
set -uo pipefail

LABEL="${1:-run}"
SLEEP_S="${2:-20}"
CYCLES="${3:-1}"
REPO="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$REPO/logs/${LABEL}-$(date +%Y%m%d-%H%M%S)"
DEV=0000:01:00.0
RESULTS="$OUT/cycle-results.txt"

[[ $EUID -eq 0 ]] || { echo "Run as root."; exit 1; }
mkdir -p "$OUT"
: > "$RESULTS"

IFACE="$(iw dev 2>/dev/null | awk '$1=="Interface"{print $2; exit}')"
GW="$(ip route show default 2>/dev/null | awk '{print $3; exit}')"
echo "iface=$IFACE gateway=$GW sleep=${SLEEP_S}s cycles=$CYCLES out=$OUT"

snapshot() {  # $1 = tag
    local tag="$1"
    {
        echo "== $(date -Is) =="
        echo "-- driver --";           readlink -f "/sys/bus/pci/devices/$DEV/driver" 2>&1
        echo "-- power_state --";      cat "/sys/bus/pci/devices/$DEV/power_state" 2>&1
        echo "-- d3cold_allowed --";   cat "/sys/bus/pci/devices/$DEV/d3cold_allowed" 2>&1
        echo "-- lspci --";            lspci -vv -s "$DEV" 2>&1 | grep -E 'Control:|Status:|LnkSta:|Kernel driver'
        echo "-- iw link --";          iw dev "$IFACE" link 2>&1
        echo "-- nmcli --";            nmcli -t -f DEVICE,STATE,CONNECTION dev status 2>&1 | grep -E "^($IFACE|p2p)" || true
        echo "-- ping gw --";          ping -c 3 -W 2 "$GW" 2>&1 | tail -3
        echo "-- s0ix --";             cat /sys/kernel/debug/pmc_core/slp_s0_residency_usec 2>&1
    } > "$OUT/$tag-state.txt" 2>&1

    # Scanning is the operation that historically breaks after resume.
    iw dev "$IFACE" scan > "$OUT/$tag-scan.txt" 2>&1
    echo "scan exit=$? lines=$(wc -l < "$OUT/$tag-scan.txt")" >> "$OUT/$tag-state.txt"
}

for i in $(seq 1 "$CYCLES"); do
    echo ">> cycle $i/$CYCLES: pre-suspend snapshot"
    CURSOR="$(journalctl -k -n0 --show-cursor 2>/dev/null | sed -n 's/.*cursor: //p')"

    snapshot "pre-$i"

    echo ">> cycle $i/$CYCLES: suspending for ${SLEEP_S}s"
    rtcwake -m mem -s "$SLEEP_S" > "$OUT/rtcwake-$i.txt" 2>&1
    echo "rtcwake exit=$?" >> "$OUT/rtcwake-$i.txt"

    # Let NetworkManager settle / reconnect
    sleep 12

    snapshot "post-$i"

    if [[ -n "${CURSOR:-}" ]]; then
        journalctl -k --after-cursor="$CURSOR" --no-pager > "$OUT/kernel-window-$i.txt" 2>&1
    else
        dmesg > "$OUT/kernel-window-$i.txt" 2>&1
    fi

    APS=$(grep -c '^BSS' "$OUT/post-$i-scan.txt" 2>/dev/null || true)
    PING=$(grep -q ' 0% packet loss' "$OUT/post-$i-state.txt" && echo ok || echo FAIL)
    PSTATE=$(sed -n '/-- power_state --/{n;p;}' "$OUT/post-$i-state.txt" 2>/dev/null || true)
    ERRS=$(grep -c -E 'device inaccessible|Firmware didn.t wake up|Firmware wakeup failed' "$OUT/kernel-window-$i.txt" 2>/dev/null || true)

    LINE=$(printf 'cycle %-2s pstate=%-7s scan_aps=%-3s ping=%-4s hw_errors=%s' \
           "$i" "${PSTATE:-?}" "${APS:-0}" "$PING" "${ERRS:-0}")
    echo "$LINE" | tee -a "$RESULTS"
done

{
    echo "=== suspend/resume cycles: $OUT ==="
    cat "$RESULTS"
    echo
    echo "=== failures in last window ==="
    LAST="kernel-window-$CYCLES.txt"
    grep -E 'device inaccessible|Firmware didn.t wake up|Firmware wakeup failed|cmd_wait_q terminated' "$OUT/$LAST" 2>/dev/null | tail -15 || echo "(none)"
} > "$OUT/SUMMARY.txt" 2>&1

echo
cat "$OUT/SUMMARY.txt"
echo
echo ">> Full evidence in: $OUT"

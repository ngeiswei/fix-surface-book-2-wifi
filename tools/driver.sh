#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Swap the running mwifiex_pcie driver for a locally built .ko, or restore stock.
#
#   sudo tools/driver.sh patched [path/to/mwifiex_pcie.ko]
#   sudo tools/driver.sh stock
#   tools/driver.sh status
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
DEFAULT_KO="$REPO/build/mwifiex_pcie.ko"
if [[ ! -f "$DEFAULT_KO" ]]; then
    DEFAULT_KO="${WORKDIR:-/tmp/kbuild-surface2}/src/drivers/net/wireless/marvell/mwifiex/mwifiex_pcie.ko"
fi
DEFAULT_KO="${MWIFIEX_KO:-$DEFAULT_KO}"
DKMS_PKG=mwifiex-surface
DKMS_VER=0.1
DEV=0000:01:00.0

need_root() { [[ $EUID -eq 0 ]] || { echo "Run as root."; exit 1; }; }

case "${1:-}" in
  patched)
    need_root
    KO="${2:-$DEFAULT_KO}"
    [[ -f "$KO" ]] || { echo "No module at $KO (run tools/build-module.sh)"; exit 1; }
    modprobe -r mwifiex_pcie 2>/dev/null || true
    modprobe mwifiex
    insmod "$KO"
    sleep 2
    echo ">> Loaded $(modinfo -F filename "$KO")"
    dmesg | grep -E 'mwifiex|quirk' | tail -15
    ;;
  stock)
    need_root
    if command -v dkms >/dev/null && \
       dkms status -m "$DKMS_PKG" -v "$DKMS_VER" 2>/dev/null | grep -q .; then
        echo "The DKMS package $DKMS_PKG/$DKMS_VER is registered; 'modprobe' would"
        echo "still resolve to it. Use: sudo tools/uninstall-dkms.sh"
        exit 1
    fi
    modprobe -r mwifiex_pcie 2>/dev/null || true
    modprobe mwifiex_pcie
    sleep 2
    echo ">> Loaded stock $(modinfo -F filename mwifiex_pcie)"
    dmesg | grep -E 'mwifiex|quirk' | tail -15
    ;;
  status)
    echo "driver: $(readlink -f "/sys/bus/pci/devices/$DEV/driver")"
    echo "power_state: $(cat "/sys/bus/pci/devices/$DEV/power_state" 2>/dev/null)"
    echo "module srcversion: $(cat /sys/module/mwifiex_pcie/srcversion 2>/dev/null)"
    echo "modprobe would load: $(modinfo -F filename mwifiex_pcie 2>/dev/null)"
    iw dev 2>/dev/null | awk '$1=="Interface"{print "iface:", $2}'
    if command -v dkms >/dev/null; then
        if dkms status -m "$DKMS_PKG" -v "$DKMS_VER" 2>/dev/null | grep -q .; then
            echo "dkms: $DKMS_PKG/$DKMS_VER registered"
        else
            echo "dkms: not registered (manual/insmod mode)"
        fi
    fi
    ;;
  *)
    echo "Usage: $0 {patched [ko] | stock | status}"; exit 1;;
esac

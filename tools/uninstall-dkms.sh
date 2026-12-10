#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Remove the DKMS-packaged fix and go back to the stock in-tree driver.
#
#   sudo tools/uninstall-dkms.sh
set -euo pipefail

PKG=mwifiex-surface
VER=0.1
KREL="$(uname -r)"
DST="/usr/src/$PKG-$VER"

die() { echo "error: $*" >&2; exit 1; }

[[ $EUID -eq 0 ]] || die "run as root: sudo $0"

if command -v dkms >/dev/null; then
    if dkms status -m "$PKG" -v "$VER" 2>/dev/null | grep -q .; then
        echo ">> dkms remove $PKG/$VER"
        dkms remove -m "$PKG" -v "$VER" --all
    else
        echo ">> $PKG/$VER is not registered with DKMS"
    fi
fi

rm -rf "$DST"
depmod -a "$KREL"

echo ">> Reloading the stock driver"
modprobe -r mwifiex_pcie 2>/dev/null || true
modprobe mwifiex_pcie
sleep 2

LOADED="$(cat /sys/module/mwifiex_pcie/srcversion 2>/dev/null || echo '?')"
MPATH="$(modinfo -F filename mwifiex_pcie 2>/dev/null || echo '?')"

echo
echo "   loaded srcversion : $LOADED"
echo "   module path       : $MPATH"
echo
if [[ "$MPATH" == *"/updates/"* ]]; then
    echo ">> WARNING: still resolving to an updates/ module; reboot to be sure."
else
    echo ">> OK: back on the stock in-tree module."
fi

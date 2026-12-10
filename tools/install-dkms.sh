#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Install the tested mwifiex_pcie fix (candidate B: QUIRK_NO_BRIDGE_D3) as a
# DKMS module, so it is rebuilt automatically on every Ubuntu kernel update.
#
#   sudo tools/install-dkms.sh
#
# Only mwifiex_pcie.ko is replaced; the in-tree mwifiex.ko is kept.
# Undo with: sudo tools/uninstall-dkms.sh
set -euo pipefail

PKG=mwifiex-surface
VER=0.1
REPO="$(cd "$(dirname "$0")/.." && pwd)"
KREL="$(uname -r)"
KDIR="/lib/modules/$KREL/build"
DST="/usr/src/$PKG-$VER"
WORKDIR="${WORKDIR:-/tmp/kbuild-surface2}"
WORK="$WORKDIR/src/drivers/net/wireless/marvell/mwifiex"

die() { echo "error: $*" >&2; exit 1; }

[[ $EUID -eq 0 ]] || die "run as root: sudo $0"
command -v dkms >/dev/null || die "dkms is not installed (sudo apt install dkms)"
[[ -f "$KDIR/Makefile" ]] || die "no kernel build tree at $KDIR (install linux-headers-$KREL)"

echo ">> Preparing patched driver source (candidate B: NO_BRIDGE_D3) for $KREL"
SKIP_REPO_COPY=1 PATCHES='0002-*' "$REPO/tools/build-module.sh"

[[ -f "$WORK/pcie.c" ]] || die "patched source not found at $WORK"

# Remove any previous registration before we delete/recreate its source dir.
if dkms status -m "$PKG" -v "$VER" 2>/dev/null | grep -q .; then
    echo ">> Removing previous DKMS registration"
    dkms remove -m "$PKG" -v "$VER" --all >/dev/null 2>&1 || true
fi

echo ">> Installing DKMS source tree into $DST"
rm -rf "$DST"
mkdir -p "$DST"
cp "$WORK"/*.c "$WORK"/*.h "$DST"/
cp "$REPO/dkms/Makefile" "$DST/Makefile"
sed -e "s/@PKG@/$PKG/" -e "s/@VER@/$VER/" "$REPO/dkms/dkms.conf.in" > "$DST/dkms.conf"

echo ">> dkms add / build / install"
dkms add     -m "$PKG" -v "$VER"
dkms build   -m "$PKG" -v "$VER"
dkms install -m "$PKG" -v "$VER" --force

depmod -a "$KREL"

echo ">> Switching the running system to the installed module"
modprobe -r mwifiex_pcie 2>/dev/null || true
modprobe mwifiex_pcie
sleep 2

LOADED="$(cat /sys/module/mwifiex_pcie/srcversion 2>/dev/null || echo '?')"
BUILT_FILE="$(ls "$DST"/mwifiex_pcie.ko* 2>/dev/null | head -1 || true)"
BUILT="$(modinfo -F srcversion "$BUILT_FILE" 2>/dev/null || echo '?')"
MPATH="$(modinfo -F filename mwifiex_pcie 2>/dev/null || echo '?')"

echo
echo "   loaded srcversion : $LOADED"
echo "   built  srcversion : $BUILT"
echo "   module path       : $MPATH"
echo

if [[ "$LOADED" == "$BUILT" && "$MPATH" == *"/updates/"* ]]; then
    echo ">> OK: the patched module is active and DKMS will rebuild it on kernel updates."
else
    echo ">> NOTE: module installed, but not active yet."
    echo "   Reboot, then check with: tools/driver.sh status"
fi
echo
echo "   Verify with: sudo tools/suspend-test.sh dkms-check 20 2"
echo "   Remove with: sudo tools/uninstall-dkms.sh"

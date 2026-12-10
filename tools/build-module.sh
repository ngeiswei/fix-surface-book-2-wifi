#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Build a patched mwifiex_pcie.ko against the exact running Ubuntu kernel.
#
# No root needed: the Ubuntu kernel source is downloaded and extracted
# into a work directory, patches are applied, and only the mwifiex driver
# directory is built as an external module.
#
# Usage: tools/build-module.sh
# Output: $WORKDIR/src/drivers/net/wireless/marvell/mwifiex/mwifiex_pcie.ko
set -euo pipefail

KREL="$(uname -r)"
KVER="${KREL%%-*}"                 # e.g. 7.3.0
KDIR="/lib/modules/${KREL}/build"
REPO="$(cd "$(dirname "$0")/.." && pwd)"
WORKDIR="${WORKDIR:-/tmp/kbuild-surface2}"
JOBS="${JOBS:-$(nproc)}"

[[ -f "$KDIR/Makefile" ]] || { echo "No kernel build tree at $KDIR"; exit 1; }

mkdir -p "$WORKDIR"
cd "$WORKDIR"

# --- 1. Fetch matching Ubuntu kernel source (no root: apt-get download) ---
if [[ ! -d "$WORKDIR/src" || ! -d "$WORKDIR/deb" ]]; then
    PKG="linux-source-${KVER}"
    echo ">> Downloading $PKG ..."
    apt-get download "$PKG"
    DEB=$(ls -1t "${PKG}"_*.deb | head -1)
    echo ">> Extracting $DEB ..."
    rm -rf deb && mkdir deb && dpkg-deb -x "$DEB" deb
    TARBALL="$(find deb -name "linux-source-${KVER}.tar.*" | head -1)"
    [[ -n "$TARBALL" ]] || { echo "source tarball not found in $DEB"; exit 1; }
    echo ">> Extracting mwifiex driver sources ..."
    mkdir -p src
    # bz2/xz handled by tar -xa
    tar -xa -f "$TARBALL" -C src \
        --strip-components=1 \
        "linux-source-${KVER}/drivers/net/wireless/marvell/mwifiex"
fi

SRC="$WORKDIR/src/drivers/net/wireless/marvell/mwifiex"
[[ -f "$SRC/pcie.c" ]] || { echo "Missing $SRC/pcie.c"; exit 1; }

# --- 2. Apply patches (reset the driver dir first so re-runs are clean) ---
echo ">> Restoring pristine driver sources ..."
# Re-extract just the driver dir so patch application is idempotent
TARBALL="$(find "$WORKDIR/deb" -name "linux-source-${KVER}.tar.*" | head -1)"
rm -rf "$SRC"
tar -xa -f "$TARBALL" -C "$WORKDIR/src" --strip-components=1 \
    "linux-source-${KVER}/drivers/net/wireless/marvell/mwifiex"

# PATCHES selects a subset, e.g. PATCHES='0002-*' tools/build-module.sh
# PATCHES='' means "apply nothing".
SEL="${PATCHES-*.patch}"
echo ">> Patch selection: ${SEL:-<none>}"
shopt -s nullglob
if [[ -n "$SEL" ]]; then
    for p in "$REPO"/patches/$SEL; do
        echo ">> Applying $(basename "$p")"
        patch -d "$WORKDIR/src" -p1 < "$p"
    done
fi
shopt -u nullglob

# --- 3. Build only the mwifiex module(s) ---
echo ">> Building against $KREL ..."
make -C "$KDIR" M="$SRC" \
     CONFIG_DEBUG_INFO_BTF_MODULES= CONFIG_MODULE_SIG= \
     -j"$JOBS" modules

echo
echo ">> Done: $SRC/mwifiex_pcie.ko"
modinfo "$SRC/mwifiex_pcie.ko" | grep -E '^(name|vermagic):'

# Drop a copy in the repo so tools/driver.sh can find it
if [[ -z "${SKIP_REPO_COPY:-}" ]]; then
    mkdir -p "$REPO/build"
    cp "$SRC/mwifiex_pcie.ko" "$REPO/build/mwifiex_pcie.ko"
    echo ">> Installed copy: $REPO/build/mwifiex_pcie.ko"
fi

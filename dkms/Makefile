# SPDX-License-Identifier: GPL-2.0-only
# DKMS build for the PCIe front-end only.
#
# The core mwifiex.ko stays the in-tree module; this package only replaces
# mwifiex_pcie.ko (which is where the Surface bridge_d3 quirk lives).
# Symbol CRCs are taken from the target kernel's Module.symvers, so the
# result always matches the stock mwifiex.ko it links against.
obj-m := mwifiex_pcie.o
mwifiex_pcie-y := pcie.o pcie_quirks.o
ccflags-y += -D__CHECK_ENDIAN

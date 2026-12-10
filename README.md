# Fix: WiFi dead after suspend on Surface Book 2 (`mwifiex_pcie`)

On Microsoft Surface gen4+ devices the Marvell 88W8897 (PCIe) WiFi stops
working after s2idle resume: the WiFi root port is put into D3, the endpoint
becomes inaccessible, and the firmware never wakes up.

The driver already has a DMI quirk framework for these machines. This patch
adds one condition to `mwifiex_pcie_probe()` — keep the WiFi root port out of
D3:

```c
if (card->quirks & QUIRK_NO_BRIDGE_D3)
        parent_pdev->bridge_d3 = false;
```

Patch: [`patches/0002-mwifiex-pcie-disable-bridge_d3-for-Surface-gen4plus.patch`](patches/0002-mwifiex-pcie-disable-bridge_d3-for-Surface-gen4plus.patch)
— ~15 lines, Surface-only, no effect on other hardware. Host Sleep and S0ix
keep working.

## Tested

Surface Book 2 (`Surface_Book_1832`), Ubuntu 26.10, `7.3.0-10-generic`, s2idle.

| | stock | patched |
|---|---|---|
| resume | `D3hot -> D0, device inaccessible`; firmware never wakes | clean |
| APs found after resume | 0 | 32–36 |
| ping gateway after resume | unreachable | OK |
| 10 suspend cycles (incl. 3×5 min + real lid close) | fails on first | 10/10 pass |

## Install (DKMS — rebuilds on kernel updates)

Requires `dkms` and the headers for the running kernel (standard on Ubuntu).
The first run also downloads the matching Ubuntu kernel source (~200 MB).

```bash
sudo tools/install-dkms.sh
tools/driver.sh status     # expect .../updates/dkms/mwifiex_pcie.ko
```

Only `mwifiex_pcie.ko` is replaced; the in-tree `mwifiex.ko` is kept.

Uninstall (back to stock):

```bash
sudo tools/uninstall-dkms.sh
```

## Try it without installing

```bash
tools/build-module.sh                  # build against the running kernel
sudo tools/driver.sh patched           # insmod, current boot only
sudo tools/suspend-test.sh test 20 2   # optional: two suspend cycles
sudo tools/driver.sh stock             # or just reboot
```

## Notes

- On a kernel update DKMS rebuilds automatically. If the snapshot ever stops
  compiling, the build fails safely (stock WiFi keeps working); re-run
  `sudo tools/install-dkms.sh` or uninstall.
- The module is unsigned; fine with Secure Boot off, refused if you enable it.
- Not upstream. This is the `QUIRK_NO_BRIDGE_D3` half of linux-surface's
  `patches/<ver>/0003-mwifiex.patch`, rebased onto stock Ubuntu. The
  `DO_FLR_ON_BRIDGE` half is not included (not needed for this failure).
- Investigation, logs, history and caveats: [`docs/NOTES.md`](docs/NOTES.md).
- Kernel code is GPL-2.0.

## License

GPL-2.0-only — see [LICENSE](LICENSE). The driver code and `patches/` derive
from the Linux kernel; `patches/0002-…` is adapted from linux-surface
(Tsuchiya Yuto) and keeps its original authorship in the patch header.

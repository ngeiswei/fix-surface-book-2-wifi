# Notes: investigation, evidence, upstream status

Working notes and test harness for fixing `mwifiex_pcie` suspend/resume in the
mainline Linux kernel.

## 1. Confirmed environment

| Item | Value |
|---|---|
| Machine | Microsoft Surface Book 2, SKU `Surface_Book_1832`, BIOS 394.779.768 |
| WiFi | Marvell 88W8897 [AVASTAR] `11ab:2b38`, subsystem `045e:0009` |
| Driver | `mwifiex_pcie` (module), FW `15.68.19.p21` |
| Kernel | Ubuntu 26.10, `7.3.0-10-generic` |
| Sleep | `s2idle` (Modern Standby), Secure Boot **off** |
| PCI | card `0000:01:00.0` behind root port `0000:00:1c.0`, both `d3cold_allowed=1` |

The DMI quirk table in `pcie_quirks.c` matches this machine
(`QUIRK_FW_RST_D3COLD`), so the *reset* path already power-cycles the card.
The *suspend/resume* path does not use it.

## 2. Where the driver goes wrong

Upstream `mwifiex_pcie_suspend()` (drivers/net/wireless/marvell/mwifiex/pcie.c)
uses the **Host Sleep** firmware feature:

```c
mwifiex_enable_wake(adapter);
mwifiex_enable_hs(adapter);      /* ask FW to keep the link alive */
flush_workqueue(adapter->workqueue);
set_bit(MWIFIEX_IS_SUSPENDED, ...);
```

and `resume()` just cancels host sleep. The card is left running in a special
low-power state instead of being torn down.

On PCIe-88W8897 Surface devices this is known to be fragile:

* it prevents the platform from reaching S0ix during suspend, and
* after resume AP scanning sometimes stops working, which leaves WiFi dead.

That is exactly the symptom class reported here. The alternative is to use the
already-exported `mwifiex_shutdown_sw()` / `mwifiex_reinit_sw()` helpers — i.e.
tear the adapter down before sleep and rebuild it (including firmware
download) after wake, in-driver instead of via a userspace `modprobe` hook.

## 3. Where this stands in linux-surface and upstream

Repos, because they are easy to confuse:

* **`linux-surface/kernel`** — the actual kernel fork (branches like
  `v7.3-surface-devel`).
* **`linux-surface/linux-surface`** — the meta/packaging repo (`configs/`,
  `patches/`, `pkg/`, `scripts/`). Its `patches/7.3/0003-mwifiex.patch` is
  generated from the kernel fork.

History of the exact patch in this repo:

* `a9984935e718` "mwifiex: fix mwifiex_shutdown_sw() causing sw reset failure"
  and its comment-update sibling were **merged upstream** as
  `fa74cb1dc0f4` / `566b4cb9587e` (Kalle Valo, Nov 2020).
* `dd5dac57fef3` "mwifiex: pcie: use shutdown_sw()/reinit_sw() on
  suspend()/resume()" was sent as an **RFC**, merged into linux-surface
  `v5.8-surface-devel` (PR #56), and **never sent as a proper patch**.
* It did **not survive** into later linux-surface branches: `v5.15`, `v6.12`
  and the current `v7.3-surface-devel` are back to Host Sleep.

So the fix I built is *historical* linux-surface, not current linux-surface.
No branch carries it today.

### Why it never landed (verified, not guessed)

The RFC was sent 2020-10-28 to linux-wireless/netdev/LKML. The public archive
thread contains **three messages, all from the author**:

1. 2020-10-28 — the RFC itself
2. 2020-10-30 — "this depends on the `mwifiex_shutdown_sw()` fix I sent separately"
3. 2020-11-02 — a quote-only/resend message

There is **no maintainer reply, no NAK, no review** on-list. Meanwhile the
dependency was sent as a normal `[PATCH 1/2]` series and **was applied**
(`fa74cb1dc0f4`, `566b4cb9587e`, 2020-11-10). So the author split the work:
safe fixes as PATCH (merged), risky behaviour change as RFC (never reposted).

`MAINTAINERS` lists MWIFIEX as **`S: Odd Fixes`** (Brian Norris), i.e. not
actively developed, so nothing pushed it forward either.

Likely technical objections a reviewer would have raised (analysis, not an
actual rejection):

* Applies to **all** `mwifiex_pcie` users, not DMI-gated like the existing
  Surface quirks. A Surface workaround should not change 8997 behaviour.
* **Disables WoWLAN** wakeups — an explicit user-visible regression, which the
  commit message admits.
* Unregisters the wiphy/netdev on every suspend, bypassing the cfg80211
  wiphy suspend/resume model and causing userspace churn.
* Drops `flush_workqueue()` because re-adding it **hangs the machine**, with no
  root cause. The author asked "is it OK to just drop it?" and got no answer.
* Tested only on Surface 88W8897, while the driver also serves 8766/8997.
* Self-described as a workaround: "the best is to rather fix Host Sleep".

Implication: to upstream this, it should become a DMI-gated quirk, keep WoWLAN
for unaffected hardware, and resolve the workqueue question — not be sent as a
blanket behaviour change.

## 4. Candidate fixes (all currently absent from mainline)

| # | Change | In current linux-surface? | Upstream? | Targets |
|---|---|---|---|---|
| A | `shutdown_sw()`/`reinit_sw()` in suspend/resume | no (was in v5.8 only) | no | AP scan dead after resume |
| B | `QUIRK_NO_BRIDGE_D3`: `parent_pdev->bridge_d3 = false` | yes | no | "fw crashing after suspend" |
| C | `QUIRK_DO_FLR_ON_BRIDGE`: `pci_reset_function(parent_pdev)` after FW init | yes | no | fixed LTR blocking PC10/S0ix |

A is what `patches/0001-...` implements and what `build/mwifiex_pcie.ko` contains.
B and C are the maintained linux-surface approach (see
`linux-surface/linux-surface/patches/7.3/0003-mwifiex.patch`); they can be added
as `patches/0002-*` / `patches/0003-*` and tested the same way once we know what
the baseline failure actually looks like.

## 5. What is in this repo

```
patches/
  0001-mwifiex-pcie-use-shutdown_sw-reinit_sw-on-suspend-resume.patch   (A)
  0002-mwifiex-pcie-disable-bridge_d3-for-Surface-gen4plus.patch      (B, tested)
tools/
  build-module.sh     # fetch exact Ubuntu source, apply patches, build .ko
  driver.sh           # swap patched <-> stock driver, show status
  suspend-test.sh     # s2idle cycles + evidence collection
  install-dkms.sh     # install candidate B via DKMS (survives kernel updates)
  uninstall-dkms.sh   # remove DKMS package, back to stock
dkms/
  Makefile            # builds only mwifiex_pcie.ko
  dkms.conf.in        # template rendered by install-dkms.sh
build/
  mwifiex_pcie.ko     # last built module (candidate B)
  mwifiex_pcie-A.ko   # saved candidate A
logs/                 # output of suspend-test.sh (created on demand)
```

Both patches build cleanly against the running kernel and produce modules with
an exact vermagic match:

```
vermagic: 7.3.0-10-generic SMP preempt mod_unload modversions
```

## 6. Test protocol

The point is to establish a **baseline first**. Do not trust a fix without a
reproduced failure.

### Baseline result (2026-11-10, stock driver)

Reproduced on the first try — `logs/stock-20261110-195348/`:

```
19:53:56  PM: suspend entry (s2idle)
19:54:17  mwifiex_pcie: Unable to change power state from D3hot to D0, device inaccessible
19:54:17  PM: suspend exit
19:54:17  mwifiex_pcie: Firmware didn't wake up
19:54:20  mwifiex_pcie: Firmware wakeup failed / FW in reset state
19:54:20  mwifiex_pcie: Using reset_d3cold quirk to perform FW reset
19:54:20  mwifiex_pcie: Unable to change power state from D3cold to D0 (x3)
19:54:20  pcieport 0000:00:1c.0: unlocked secondary bus reset
19:54:20  mwifiex_pcie: WLAN FW already running! Skip FW dnld
19:54:25  associated ...
19:54:41+ cmd_wait_q terminated: -110  (repeating)
```

Measured state after resume: `power_state = D3cold`, scan `aborted`, **0 APs**,
`ping: Network is unreachable`. S0ix residency went 0 -> 17160832 us, i.e. the
platform *did* enter S0ix (so candidate C is not needed for power reasons).

**Interpretation:** the primary failure is a PCIe power-state problem, not the
driver's suspend method. The endpoint is left in D3hot and is already
inaccessible when `mwifiex_pcie_resume()` runs. A driver-level teardown (A) can't
fix a device the PCI core cannot address, so the correct first candidate is
**B (keep the root port out of D3)**.

### Result: candidate B fixes it (2026-11-10)

`logs/patched-B-20261110-202210/`, same kernel, same machine, loaded module
srcversion `5421C3BF...` (verified equal to `build/mwifiex_pcie.ko`, and
different from stock `B80EA11B...` and candidate A `B5BC23B0...`):

| Signal | stock | B |
|---|---|---|
| `...D3hot to D0, device inaccessible` | yes | no |
| `Firmware didn't wake up` / reset cascade | yes | no |
| `cmd_wait_q terminated: -110` | endless | none |
| APs after resume | 0 (scan aborted) | 33 |
| ping gateway | unreachable | 0% loss, 2.7-5.5 ms |
| `power_state` | D3cold | D0 |
| S0ix residency | 17.16 s | 19.81 s (still reached) |
| reboot needed | yes | no |

Single cycle only so far — a soak is still required before calling it done.

Soak, `logs/soak-B-20261110-203157/` (5 x 60 s, no reboot, module still
srcversion `5421C3BF...`):

```
cycle 1  pstate=D0  scan_aps=34  ping=ok  hw_errors=0
cycle 2  pstate=D0  scan_aps=34  ping=ok  hw_errors=0
cycle 3  pstate=D0  scan_aps=34  ping=ok  hw_errors=0
cycle 4  pstate=D0  scan_aps=34  ping=ok  hw_errors=0
cycle 5  pstate=D0  scan_aps=32  ping=ok  hw_errors=0
```

Long soak, `logs/soak-B-long-20261110-204327/` (3 x 300 s):

```
cycle 1  pstate=D0  scan_aps=34  ping=ok  hw_errors=0
cycle 2  pstate=D0  scan_aps=36  ping=ok  hw_errors=0
cycle 3  pstate=D0  scan_aps=33  ping=ok  hw_errors=0
```

Plus a real lid-close/resume cycle (21:00:11 -> 21:00:39): clean associate and
EAPOL, no mwifiex errors. Total for the boot: **10/10 suspend/resume cycles
clean**, versus the stock driver failing on the very first one.

Zero mwifiex error/failure lines in any of the five kernel windows. The only
`error` lines are unrelated `surface_acpi_notify MSHW0091` notifications that
also appear on the stock baseline. S0ix residency advanced 56.7-60.3 s per
~61 s sleep, i.e. the platform still spends essentially the whole sleep in
S0ix — no power regression from disabling bridge D3.

### Running the test

```bash
cd ~/Sources/fix-surface-book-2-wifi

# Build (no root needed)
tools/build-module.sh

# --- Baseline: stock driver ---
sudo tools/suspend-test.sh stock      # machine sleeps ~20s, wakes itself

# --- Candidates (each needs its own build) ---
# A: shutdown_sw()/reinit_sw() on suspend/resume
PATCHES='0001-*' tools/build-module.sh
sudo tools/driver.sh patched
sudo tools/suspend-test.sh patched-A

# B: keep the wifi root port out of D3 (current linux-surface approach)
PATCHES='0002-*' tools/build-module.sh
sudo tools/driver.sh patched
sudo tools/suspend-test.sh patched-B

# Soak: 5 cycles of 60 s, results appended per cycle
sudo tools/suspend-test.sh soak-B 60 5

# --- Restore stock (also happens automatically on reboot) ---
sudo tools/driver.sh stock
```

`build/mwifiex_pcie-A.ko` is a saved copy of the candidate-A module.
The two modules are verifiably different: A's `resume()` calls
`mwifiex_reinit_sw`, B's still calls `mwifiex_cancel_hs` (host sleep) and its
`probe()` disables `bridge_d3`.

Compare `logs/*/SUMMARY.txt`:

| Signal | Broken | Fixed |
|---|---|---|
| `ping` gateway after resume | fails | works |
| `iw ... scan` after resume | `-EBUSY` / no `BSS` lines | APs listed |
| `mwifiex` log after wake | `cmd: failed to suspend`, scan timeouts, `FW is in bad state` | `FW download over`, `WLAN FW is active`, `reinit_sw, successful` |
| `power_state` | stuck in `D3` | back in `D0` |
| S0ix residency (`pmc_core`) | may not advance | should still advance |

If the baseline already survives a single 20 s s2idle cycle, lengthen the sleep
and/or repeat (`sudo tools/suspend-test.sh stock 300`). Longer suspends and
multiple cycles are what break the Host Sleep path most reliably.

## 7. Decision tree

1. **Candidate B works (single cycle)** → soak it: `sudo tools/suspend-test.sh soak-B 60 5`,
   then longer sleeps (e.g. `300 3`). If it survives, move to persistence (§9) and
   upstream (§8).
2. **B fails on a longer/earlier cycle** → the root port is still being power-gated
   below the kernel's control; try B+A, then look at firmware/ACPI `_S0W` behaviour.
3. **Logs still show the endpoint stuck in D3hot** → investigate `pci_bridge_d3_possible()`
   and the root port's ACPI `_PRW`/`_S0W` rather than the wifi driver.
4. **Baseline works** → not our case; the failure is reproduced.

## 8. Upstream plan (only after it is proven on this machine)

* Rebase onto `wireless-next`, keep the change minimal and in `pcie.c`.
* Split into: (a) the suspend/resume rework, (b) any D3cold-reset follow-up.
* Explain the trade-off in the commit message: this disables WoWLAN wakeups,
  which is acceptable because the driver is shut down instead of entering
  Host Sleep.
* Address the known open question from the RFC: why `flush_workqueue()` after
  shutdown hangs/crashes. Current patch simply drops it (as the original RFC
  did); a reviewer will ask, so have an answer or a comment.
* Send with `scripts/get_maintainer.pl`, To: mwifiex maintainers + linux-wireless,
  Cc: netdev, LKML, and the original author (Tsuchiya Yuto) plus the
  linux-surface people who tested this before.
* Keep original authorship if the patch body is theirs; add your own
  `Tested-by`/`Signed-off-by` as appropriate.

## 9. Persistence: DKMS

```bash
sudo tools/install-dkms.sh      # add + build + install + switch to it
tools/driver.sh status          # module path should be .../updates/dkms/...
sudo tools/uninstall-dkms.sh    # back to stock
```

What the package does:

* Builds **only `mwifiex_pcie.ko`**; the in-tree `mwifiex.ko` is kept. Symbol
  CRCs come from the target kernel's `Module.symvers`, so they always match.
* Installs to `/lib/modules/<ver>/updates/dkms/`, which depmod searches before
  `kernel/` (`/etc/depmod.d/ubuntu.conf`: `search updates ubuntu built-in`).
* `AUTOINSTALL="yes"`, so Ubuntu's `/etc/kernel/postinst.d/dkms` rebuilds it on
  every kernel update.
* Disables BTF generation (`pahole` is not installed) and module signing (the
  kernel's private key is not shipped; `MODULE_SIG_FORCE` is off, so unsigned
  modules load).

Caveats, stated plainly:

* The DKMS source tree is a **snapshot** of the 7.3.0-10 driver plus patch B.
  If a future kernel changes mwifiex internals, the auto-rebuild can fail. It
  fails safely (nothing is installed, stock keeps working), but the failing
  kernel postinst may make `apt`/`dpkg` report an error. Recovery:
  `sudo tools/install-dkms.sh` re-snapshots against the running kernel, or
  `sudo tools/uninstall-dkms.sh` removes the package entirely.
* Re-running `install-dkms.sh` after a kernel update refreshes the snapshot
  from that kernel's source (it re-downloads `linux-source-<ver>` if needed).
* If Secure Boot is ever enabled, an unsigned module will not load.

## 10. Reverting / safety

The patched module is only loaded for the current boot:

```bash
sudo tools/driver.sh stock          # or: sudo modprobe -r mwifiex_pcie && sudo modprobe mwifiex_pcie
```

A reboot always restores the stock module from `/lib/modules/...`. Nothing in
this repo modifies files under `/lib/modules` or `/etc` unless you explicitly
run `tools/install-dkms.sh`.

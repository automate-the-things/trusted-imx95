# system-manager-config — architecture

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

This page is the detail of the `system-manager-config` row of [SPEC.md](../SPEC.md): what the System Manager
configuration must hold, how each patch changes NXP's file, and how `make system-manager` checks it. SPEC.md wins over this page.
Vendor facts cite a document and section listed in [references/README.md](../references/README.md). A fact those
documents do not give is under [Missing](#missing); a choice still to be made is under
[Open questions](#open-questions). The commands are in [cli.md](cli.md).

## Problem

NXP's System Manager runs on the Cortex-M33 and stays NXP's code; this repository holds only its configuration
([SPEC.md](../SPEC.md), Boundaries). The configuration must give the Cortex-M7 firmware of trusted-firmware's
`imx95` row its clocks, power and resources through SCMI, and the power domains and PHYs that the
`hsm-self-defence` row acts on ([SPEC.md](../SPEC.md), `system-manager-config` row). That firmware, its board
profile and its use of these resources are trusted-firmware's `imx95` row and are not restated here.

## Status

- Whether the Cortex-M7 firmware needs its `PERF_M7` line to set its own clock or performance level is not shown yet
  (#167; [the M7 grants](#m7-grant-delta-patch-0002)).
- The configuration is NXP's board file at the pinned imx-sm commit with patches 0001 to 0004 applied:
  [patch 0001](#m7-fault-delta-patch-0001), [patch 0002](#m7-grant-delta-patch-0002),
  [patch 0003](#secure-window-delta-patch-0003) and [patch 0004](#noc-fault-delta-patch-0004) below. The four deltas
  are the accepted configuration.
- Both [build routes](#build-routes-and-gates) apply the same four patches, and every `make system-manager`
  build runs the gates listed there. The image recipe only applies the patches.
- Nothing was run on a board: board steps B1 to B6 of [docs/plans/379.md](../plans/379.md) are not done.
- `make integration-test-system-manager-config` checks this row end to end, offline: `make system-manager` on a fake
  imx-sm whose patched M7 block is the committed allowlist, the grants that allowlist gives the Cortex-M7, and the
  statements of this page and of SPEC.md that the row rests on (`test/integration/system_manager_config_test.sh`).

## The cores and the System Manager

- The i.MX 95 on the FRDM-IMX95-PRO has six Cortex-A55, one Cortex-M33, one Cortex-M7, the EdgeLock secure
  enclave (IMX95RM §2.3.3) and the NPU. The cores and the NPU are in UM12527 §1.2 and §2.1.
- The board boots on the Cortex-M33 (UM12527 §2.3), the core the System Manager runs on
  ([SPEC.md](../SPEC.md), Boundaries).
- The per-core debug UARTs are described in UM12527 §2.19.
- The processor data sheet gives electrical, pin and package facts and refers to IMX95RM for the functional
  characteristics and the programming model (IMX95CEC Rev. 8; [references/README.md](../references/README.md),
  "NXP documents"). It names power modes and the 16 resource domains as features, without detail for each domain or
  clock. That detail is in IMX95RM, which is held (IMX95RM Ch. 17 to IMX95RM Ch. 20). The power-domain facts the design uses are in [power-domain-map.md](power-domain-map.md);
  the rest is not recorded (see [Missing](#missing)).

## What the Cortex-M7 needs from it

- Clocks, power and resources, requested through SCMI ([SPEC.md](../SPEC.md), `system-manager-config` row). The
  protocol, name, number and permission of everything the M7 may request are in
  [`system-manager/m7-scmi.txt`](../../system-manager/m7-scmi.txt), and the resources behind them in
  [m7-resource-ids.md](m7-resource-ids.md). NXP's own description of its SCMI protocols, agents and channels is not
  held (see [Missing](#missing)). The power facts taken from IMX95RM are in
  [power-domain-map.md](power-domain-map.md). The configured values are those of the pinned board file as patches 0001
  to 0004 leave it ([build.md](build.md) sections 5 to 7d), and the four deltas below give each patch's requirement.
- The precise set of resources the Cortex-M7 firmware requests is trusted-firmware's `imx95` row
  ([SPEC.md](../SPEC.md), Boundaries); this page links to it and does not restate it.
- [`system-manager/m7-scmi.txt`](../../system-manager/m7-scmi.txt) is the contract with trusted-firmware's
  `frdm-imx95-m7` profile: every SCMI permission the M7 agent holds, with its number, as the generated
  `config_scmi.h` gives it. Every `make system-manager` build checks the generated table against it
  ([build.md](build.md), section 7c).
  The profile may request only what it lists; checking the profile against it is trusted-firmware's row.

## Power domains and PHYs

- The board's network interfaces are its two 1 GbE ports and a 10 GbE expansion card on the Slim-SAS connector
  (UM12527 §1.2, §2.18). The Ethernet PHYs are two YT8521SH-CA, U54 and U56 (UM12527 §2.18). How the System Manager
  sees them is not given there (see [Missing](#missing)). The 10 GbE card is not in the board kit and its
  documentation is missing ([SPEC.md](../SPEC.md), `hsm-device-protocol` row).
- The `hsm-self-defence` response acts through the System Manager on power domains and PHYs, and through the
  enclave on key zeroisation and shutdown ([SPEC.md](../SPEC.md), `hsm-self-defence` row). Which power domain
  feeds which PHY or block, who holds it and what switching it off cuts are in
  [power-domain-map.md](power-domain-map.md).
- The `hsm-self-defence` shutdown path is settled: the M7 shuts the AP LM down through LMM (`LMM_2 ALL`), with a
  system shutdown (`SYS ALL`) as the fallback, and holds no grant on the network's power domain (`PD_NETC` stays
  with `AP-NS`) or on a PHY. The M7 holds `LMM_2 ALL` and `SYS ALL` for this, so it needs no configuration change.
- The M7's hardware permissions are not widened until the owner approves a specific PHY control: the M7 gets no
  control over a PHY reset or enable pin until the board's design files name the pin and the owner approves that
  specific control. Finding the pin is evidence for that approval, not the approval.

## Security constraints

These are this project's design constraints on the System Manager configuration, not vendor statements and not
configuration values taken from a reference. A configuration, build or board step that breaks one stops; none of them
is waived for a test. A line marked *proposed* is not approved by the owner yet, and its question is still open. Where
`make system-manager` does not check a constraint, the line says so, and that gap is open. The
A55-side rules on the secure world (what the secure and non-secure A55 agents may hold, the secure window, debug) are
in [secure-world/architecture.md](../secure-world/architecture.md#security-constraints) and are not restated here.

### Boot and supervision

- The A55 never runs unsupervised: not while the Cortex-M7 logical machine (LM1) is stopped, suspended or not yet
  started (*proposed*). LM1 must not carry `skip=1`, and a missing or rejected M7 image is a boot error, never a
  reason to start the A55 alone. The pinned file carries `skip=1` on LM1 and no patch changes it
  ([build.md](build.md) §5): an open finding.
- The release boot container carries the M7 image; a container without it fails acceptance
  ([signing-pipeline.md](../boot-container/signing-pipeline.md)).
- No logical machine other than the M7's is a safety execution environment (S-EENV).
- A watchdog the configuration assigns supervises nothing until the software on that core starts it. The M7's
  watchdog (`WDOG5`) counts as supervision only once the M7 firmware (trusted-firmware's `imx95` row) is shown to
  start and feed it.
- After any power-down of the M7 its image is reloaded and authenticated again before it runs; TCM contents are not
  assumed to survive.
- The tamper response cuts the network through `LMM_SHUTDOWN` of the A55 machine (LM2), with a system power-state
  request as the fallback ([build.md](build.md) §5). The M7's own pins are not assumed to control any PHY.

### Fault reactions

- The M7 faults `FAULT_M7_LOCKUP`, `FAULT_M7_RESET`, `FAULT_SW1` and `FAULT_WDOG5` react with `sys_reset`, never with
  a reset of the M7 machine alone ([build.md](build.md) §6, [patch 0001](#m7-fault-delta-patch-0001)). `FAULT_SW0`
  keeps NXP's functional-safety reaction, `fusa`.
- The A55 watchdog faults `FAULT_WDOG3` and `FAULT_WDOG4` react with `lm_reset` of the A55 machine.
- The NoC faults (`FAULT_MAIN_NOC`, `FAULT_MEGA_NOC`, `FAULT_CENTRAL_NOC`) and `FAULT_DRAM` react with a system reset,
  written out in the configuration; a reaction is never inferred from a missing entry. The pinned file has no NoC
  entries; [patch 0004](#noc-fault-delta-patch-0004) lists all three on `sys_reset` after `FAULT_DRAM`
  ([build.md](build.md) §7d).
- The fault collection unit's delayed system reset stays enabled.
- A System Manager that is alive but stops serving requests has no independent backstop yet. Until one exists, the
  tamper response is incomplete, and no release claims otherwise.
- Reset and fault records are private: only the agent that needs a record may read it, and the battery-backed
  general-purpose registers that hold the shutdown record are granted to no agent.

### Agent rights

- Rights are deny by default: an agent holds only the grants on the reviewed list. Every `make system-manager`
  build checks this for the M7 block ([M7 grant delta](#m7-grant-delta-patch-0002), criterion 1), for the secure A55 agent, `AP-S`
  ([`system-manager/ap-s-grants.txt`](../../system-manager/ap-s-grants.txt)), and for the non-secure one, `AP-NS`
  ([`system-manager/ap-ns-grants.txt`](../../system-manager/ap-ns-grants.txt)).
- The M7 is closed to the A55, and `scripts/sm-grants-check.sh` is the proof: it refuses a grant of either A55 agent on
  the M7's memory, core, power domain, watchdog or messaging units, and a grant on the M7 machine above notify, also
  when a list holds it ([build.md](build.md), section 7a). It reads the configuration file; no board run has tested it.
  A development configuration that allows remoteproc, Linux loading and starting the M7, does not exist here.
- The non-secure A55 agent (AP-NS) holds the system power protocol and the M7 machine (`LMM_1`) at notify or less:
  Linux never resets or powers off the system, and never boots, stops, suspends or re-vectors the M7.
- Only the owner of an M7 or System Manager resource holds power, clock, CPU, pin, reset or performance rights on it
  (the M7's power domain, clocks, CPU and watchdog clock; the PMIC I2C pins; the M7's pins).
- In a production configuration AP-NS does not own the debug-port pins (`PIN_DAP_*`), since it could remux them;
  they go to the System Manager or stay unowned. A development configuration may leave them with Linux. Row
  `debug-port-pin-ownership` of [SPEC.md](../SPEC.md) holds this rule and its build check.
- AP-NS holds no voltage-protocol grant, and cannot move the trip points of, or switch off, a sensor the M7 watches
  ([plan 379](../plans/379.md#slices), slice 17, takes the wider rights away).
- No agent holds a base-protocol grant over another agent.
- No object is held at exclusive or full rights by two agents unless the reviewed list names the hand-over; neither
  the configuration tool nor the System Manager refuses it.
- The secure and non-secure A55 agents share one logical machine and so one domain ID; the TRDC tells them apart by
  the secure attribute only. Two workloads that need a hardware boundary between them go in separate logical
  machines, and any new domain ID or memory split is checked against IMX95RM §11.2 first.
- The M7 never executes from DDR that the A55 non-secure side can write. The pinned file's 32 MiB window shared by
  the M7 and AP-NS is an open finding until it is cut to what the messaging needs ([plan 379](../plans/379.md#slices),
  slice 18).
- Only the side that `secure-key-handling` chooses holds enclave key-store sessions. That is the Cortex-A55 Linux side,
  which keeps the units that carry the HSM API. No enclave messaging unit that an A55 boot stage may use is removed
  until it is confirmed which units SPL and U-Boot use ([plan 379](../plans/379.md#slices), slice 14); every other one
  leaves AP-NS (slice 16). The secure A55 agent's enclave units stay.
- Removing a peripheral from AP-NS keeps every resource a boot stage needs: the boot device controller, the boot
  console and the enclave units above. AP-NS keeps, beside those, only what the product enables
  ([plan 379](../plans/379.md#slices), slice 16).

### Low power and wake

- Only the A55 machine suspends itself; no agent but the M7 suspends the M7 machine. Resume order is the M7, then the
  A55. A low-power mode that breaks either rule is blocked (*proposed*).
- No power-down of a mix whose enclave behaviour across it is unconfirmed (*proposed*).
- The design treats a TRDC's rules as lost when its power domain turns off (IMX95RM §11.2). A low-power mode that
  powers one down is enabled only once the rules are shown to be applied again before any agent runs on resume.
- Wake sources are only those the product needs; no debug or removable-media wake. The product needs one, the on/off
  button, to start a board that is off ([plan 379](../plans/379.md#slices), slice 15).
- No logical machine boots automatically on an event an attacker can cause, such as a button press: the `auto=` key
  stays unset on every LM line.
- Secrets the A55 leaves in DDR across a suspend are guarded only by the TRDC carve-outs while it sleeps, with no
  protection against cold-boot reads; whether they are cleared before suspend is open, and A55 suspend is not enabled
  for a release until it is decided.
- A low-power mode is enabled only with board evidence that a request to suspend the M7 while the A55 runs is refused.

### Production build

- The debug monitor mode of production images is `M=0`. The Makefile and BSP defaults both enable the monitor, so the
  lock and the distro conf set 0. `T` stays unset, `GCOV=0`,
  `DEBUG` unset, and TRDC programming stays on (`R=1`).
  An `M=2` build is a development image and never ships or holds production keys.
- Every `make system-manager` build fails unless the map, ELF, image and build log of each tree carry the lock's
  `sm_monitor_mode` ([monitor-check.md](monitor-check.md)). The check does not tie these files to the signed image,
  and a release keeps the check's report with its build records ([plan 379](../plans/379.md#slices), slice 20).
- No `DEBUG` domain line in a production configuration: the debug domain would reach every resource not marked `nodbg`
  ([plan 379](../plans/379.md#slices), slice 19, checks it).
- No `test` keys or test-only APIs for any agent in a production configuration. Every `make system-manager` build checks the
  M7 block ([M7 grant delta](#m7-grant-delta-patch-0002), criterion 2). For `AP-S`, a `test` key that is not in
  [`system-manager/ap-s-grants.txt`](../../system-manager/ap-s-grants.txt) stops the `make system-manager` build as an
  unlisted line; the list holds one, `test=0` on its mailbox line. For `AP-NS`, a `test` key that is not in
  [`system-manager/ap-ns-grants.txt`](../../system-manager/ap-ns-grants.txt) stops the build too. The keys that list
  holds, and its `BRD_SM_CTRL_TEST_A` grant, are an open finding.
- The System Manager's debug UART reveals M33 program counters and enclave reset causes; the product carrier does not
  expose it, and System Manager logs go over SCMI to the M7 only ([plan 379](../plans/379.md#slices), slice 19, and
  [plan 204](../plans/204.md#slices), slice 30).
- The OEI is built without `DEBUG=1` for release once a non-debug OEI is shown to train the DDR; until then this is open
  and waits for the board (question 297 of [owner-questions.md](../owner-questions.md)): if the DDR trains without it,
  releases take that OEI; if not, no release is made with the debug build.

### Changes

- The configuration is one `.cfg` at a pinned imx-sm commit, changed only by reviewed patches under
  `system-manager/patches/`, each pinned in `sm.lock` ([build.md](build.md) §6).
- Every change rebuilds the image and the boot container, which is re-signed with the OEM key ([build.md](build.md)
  §4); there is no separate configuration blob to update.

## Boundaries

- The System Manager is never replaced; only its configuration lives here ([SPEC.md](../SPEC.md), Boundaries).
- The Cortex-M7 firmware and its `frdm-imx95-m7` board profile are trusted-firmware's `imx95` row
  ([SPEC.md](../SPEC.md), Boundaries); the owner has settled the firmware split ([SPEC.md](../SPEC.md), Release
  criteria).
- The `hsm-self-defence` row is blocked on go-xkms and go-quicbaas and is only named here
  ([SPEC.md](../SPEC.md), Features).
- The CompuLab UCM-iMX95 material is background only and is not cited for this device
  ([references/README.md](../references/README.md), "The device").

## Build routes and gates

The configuration reaches firmware by two routes. Both apply the same four patches to the same imx-sm commit, board
file and monitor mode, so the firmware in the image is the configuration reviewed here:

- `make system-manager` (`scripts/sm-build.sh`, [build.md](build.md)) builds `m33_image.bin` twice, each in a fresh
  tree, from the pins of [`system-manager/sm.lock`](../../system-manager/sm.lock), and fails unless the two images are
  byte-identical.
- The platform image builds meta-imx's `imx-system-manager` recipe. This repository's bbappend adds byte-identical
  copies of patches 0001 to 0004 after its build-date patch. It changes only `FILESEXTRAPATHS` and `SRC_URI`, and no
  pin. The image's distro conf sets `SYSTEM_MANAGER_MONITOR_MODE` to the lock's `sm_monitor_mode`
  ([recipe-pins.md](recipe-pins.md), "Image delta").

Every `make system-manager` build stops on a failed gate:

- the digests of the patches and of the patched file (`sm_patch_sha256`, `sm_patched_config_sha256` in `sm.lock`);
- the M7 grants against [`system-manager/m7-grants.txt`](../../system-manager/m7-grants.txt), the `AP-S` and
  `AP-NS` grants, the refusal of A55 rights over the M7 and the secure window (`scripts/sm-grants-check.sh`), and the power-domain map (`scripts/sm-pd-map-check.sh`);
- the fault posture: `scripts/sm-fault-posture-check.py --strict` fails on any fault that is not closed
  ([fault-posture.md](fault-posture.md));
- the SCMI manifest: `scripts/sm-scmi-check.sh` compares the M7 agent's generated permissions with
  [`system-manager/m7-scmi.txt`](../../system-manager/m7-scmi.txt) ([build.md](build.md), section 7c);
- the monitor mode: `scripts/sm-monitor-check.py` reads each tree's map, ELF, image and `V=1` build log, and fails
  unless they carry the lock's `sm_monitor_mode`, 0 for the product image ([monitor-check.md](monitor-check.md)).

The recipe pins: `scripts/sm-recipe-pins-check.py` checks the image route against the lock. Its in-tree run with
`--strict-delta` (`test/sm_recipe_pins_check_test.sh`, one of the unit tests, which CI skips on a documentation-only
pull request) fails when a patch copy differs from its
source by a byte or when the distro conf's monitor mode differs from the lock; with meta-imx and meta-freescale
checked out it also checks the recipe BitBake selects ([recipe-pins.md](recipe-pins.md)).

## M7 fault delta (patch 0001)

> **Accepted configuration.** This section is the requirement and the acceptance criteria of
> [`system-manager/patches/0001-m7-faults-fail-closed.patch`](../../system-manager/patches/0001-m7-faults-fail-closed.patch)
> ([build.md](build.md), section 6).

### Requirement

The M7 runs the trusted firmware and the tamper response, so an M7 fault never leaves the A55 running unsupervised
([Fault reactions](#fault-reactions)). Patch 0001 changes four lines of the M7 LM (LM1) `Faults` block from `lm_reset`
to `sys_reset`, and nothing else: `FAULT_M7_LOCKUP`, `FAULT_M7_RESET`, `FAULT_SW1` and `FAULT_WDOG5`. `FAULT_SW0`
(the FuSa reaction) and every other line are unchanged. The cost is a restart loop on a persistent fault.

### Acceptance criteria

1. `test/sm_build_test.sh` checks offline that the committed patch changes only those four fault lines, each from
   `lm_reset` to `sys_reset` or `sys_shutdown`.
2. The patch is pinned: `sm.lock` carries the patches' digest (`sm_patch_sha256`) and the patched file's
   (`sm_patched_config_sha256`); `scripts/sm-build.sh` refuses to build on a mismatch.
3. On the patched file `scripts/sm-fault-posture-check.py --strict` reports the four M7 faults closed, in every
   `make system-manager` build ([fault-posture.md](fault-posture.md)).
4. Two `make system-manager` builds produce a byte-identical `m33_image.bin`.
5. On the board (step B4 of [docs/plans/379.md](../plans/379.md), not done): an M7 that stops serving `WDOG5`, or
   locks up, resets the whole system, and LM1 does not restart alone.

### Revert

Drop patch 0001 and restore the two `sm.lock` digests. The four faults are then `lm_reset` again, which the fault
posture check reports as not closed, so its `--strict` run stops the `make system-manager` build until the posture check's
closing values change as well.

## M7 grant delta (patch 0002)

> **Accepted configuration.** This section is the requirement and the acceptance criteria of
> [`system-manager/patches/0002-m7-no-test-grants.patch`](../../system-manager/patches/0002-m7-no-test-grants.patch).
> It belongs to the same `system-manager-config` row as the fault reactions; it is not a separate change.

### Requirement

In the shipped configuration the M7 logical machine (`SCMI_AGENT0 name="M7"`, LM1) holds no test-only grant. Patch 0002
removes exactly these, and nothing outside the M7 block:

- the `test=8` key of the M7 `MAILBOX` line (`type=mu, mu=9, priority=high` stays);
- the `BRD_SM_CTRL_TEST` grant;
- the `BRD_SM_CTRL_TEST_A` grant;
- the `test` key of `LPUART3`; the `OWNER` grant on `LPUART3` is kept, so the M7 keeps the UART;
- the `PD_M7 test` grant.

Kept: `CHANNEL db=0 ... type=a2p, test=default`. The configuration tool needs a default test channel, so it stays; it
is the one `test` key allowed in the M7 block. The others go because production builds carry no `test` keys or
test-only APIs. What the M7 keeps is the allowlist below, checked against the patched PRO file.

The M7 keeps full rights on its own performance domain (`PERF_M7`), and every `make system-manager` build checks that.
Whether the firmware needs them is shown by board step B3 of [docs/plans/379.md](../plans/379.md), not done.

### Acceptance criteria

1. The M7 block of the patched `mx95frdm-pro.cfg` equals the reviewed allowlist
   [`system-manager/m7-grants.txt`](../../system-manager/m7-grants.txt), line for line, checked by
   `scripts/sm-grants-check.sh` in every `scripts/sm-build.sh` build. A widened grant fails the build.
2. The M7 block holds no `test` key other than `CHANNEL test=default` and no `BRD_SM_CTRL_TEST*` grant: the allowlist
   has none, and the same script and `sm-build.sh` refuse to build otherwise.
3. `LPUART3 OWNER` is in the allowlist, so the M7 keeps its UART.
4. Patch 0002 touches only M7 block lines, each removed line carries `test` or `BRD_SM_CTRL_TEST`, each added line is a
   removed one without the key, and no `Faults`, `SYS` or `LMM_2` line changes: asserted offline by
   `test/sm_build_test.sh`, which also checks that the grants check fails on a fake M7 block that widens a grant.
5. The patch is pinned: `sm_patch_sha256` in `sm.lock` is the digest of the four patches in name order, and
   `sm_patched_config_sha256` that of the patched file; `scripts/sm-build.sh` refuses to build on a mismatch.
6. Two `make system-manager` builds produce a byte-identical `m33_image.bin`.

### Revert

Drop patch 0002, restore the two `sm.lock` digests, and regenerate the allowlist
(`scripts/sm-grants-check.sh --print` with `system-manager/m7-grants.txt`) from the file the other patches leave; the
`test` key check of `make system-manager` then fails on the M7 block until that check changes as well.

## Secure window delta (patch 0003)

> **Accepted configuration.** This section is the requirement and the acceptance criteria of
> [`system-manager/patches/0003-no-ddr-grant-over-secure-window.patch`](../../system-manager/patches/0003-no-ddr-grant-over-secure-window.patch)
> ([build.md](build.md), section 7b).

### Requirement

No DDR grant other than the `AP-S` agent's overlaps the A55 secure window `0x8A000000` to `0x8DFFFFFF`, pinned in
`secure-world/bsp.lock`. In the pinned file the `ELE` domain (`DOM0`) and the `V2X` domain (`DOM12`) held four DDR
grants over it. Patch 0003 splits each grant around the window and adds nothing: `ELE` keeps `DDR DATA` and `V2X`
keeps `DDR READONLY` over `0x080000000` to `0x089FFFFFF` and `0x08E000000` to `0x87FFFFFFF`; the `V2X` `DATA` range
`0x8B000000` to `0x8BFFFFFF`, wholly inside the window, is dropped.

### Acceptance criteria

1. `scripts/sm-grants-check.sh --secure-window` passes on the patched file in every `make system-manager` build, and
   fails on any non-`AP-S` DDR grant that overlaps the window.
2. `test/sm_build_test.sh` keeps the four unpatched lines, under their domain headers, as a fixture that must fail,
   and checks that 0003 turns them into a passing file and changes only `DDR` lines. It does not check which domain
   the lines belong to.
3. The patch is pinned by the two `sm.lock` digests, as for 0001.
4. On the board (step B1 of [docs/plans/379.md](../plans/379.md), not done): a container with this configuration
   boots from RAM with no ELE or V2X error, the console watched from the first byte.

### Revert

If B1 fails with 0003, ELE and V2X get only the ranges B1 shows they read, never the whole secure window. Until
then 0003 stays. Dropping 0003 and restoring the two `sm.lock` digests makes the secure-window check fail again, by
design.

## NoC fault delta (patch 0004)

> **Accepted configuration.** This section is the requirement and the acceptance criteria of
> [`system-manager/patches/0004-noc-faults-sys-reset.patch`](../../system-manager/patches/0004-noc-faults-sys-reset.patch)
> ([build.md](build.md), section 7d).

### Requirement

The Main, Mega and Central NoC faults react with a system reset, written out in the configuration and never inferred
from a missing entry ([Fault reactions](#fault-reactions)). The pinned file has no NoC fault line. Patch 0004 adds
`FAULT_MAIN_NOC`, `FAULT_MEGA_NOC` and `FAULT_CENTRAL_NOC`, each on `sys_reset`, to the LM0 fault list after
`FAULT_DRAM`, in the form of the 15x15 reference board file `configs/mx95frdm.cfg` lines 335-337, and changes nothing
else.

### Acceptance criteria

1. `test/sm_build_test.sh` checks offline that 0004 only adds lines, that they are exactly these three faults, each on
   `sys_reset`, and that `sm.lock` names 0004 and carries the patches' digest.
2. On the file with 0001 to 0004 applied, `scripts/sm-fault-posture-check.py --strict` exits 0 with every fault
   closed, in every `make system-manager` build ([fault-posture.md](fault-posture.md)).
3. `make system-manager` applies the four patches and builds twice; it is also the check that the configuration tool
   accepts the three names on this board file.

### Revert

Drop 0004 and restore the two `sm.lock` digests. The three faults are then open again in the posture check, whose
`--strict` run stops the `make system-manager` build.

## Missing

- What the System Manager documentation says of its configuration format, its SCMI protocols, agents and channels, and
  how a resource is assigned to the Cortex-M7: the document is listed in
  [references/README.md](../references/README.md), its content is not recorded here. The values this
  configuration gives the M7 are known, from the generated file
  ([`system-manager/m7-scmi.txt`](../../system-manager/m7-scmi.txt)); NXP's description of them is not recorded.
- IMX95RM: held ([references/README.md](../references/README.md)). The power-domain facts the design uses are now
  recorded in [power-domain-map.md](power-domain-map.md). The clock tree is still not recorded.
- How the Cortex-A55 side shares System Manager resources with the Cortex-M7: not recorded here. The NXP Linux BSP
  documentation is listed in [references/README.md](../references/README.md).
- The EdgeLock tamper pins ([SPEC.md](../SPEC.md), `hsm-self-defence` row).
- The 10 GbE expansion card documentation ([SPEC.md](../SPEC.md), `hsm-device-protocol` row).

## Open questions

- Every line marked *proposed* under [Security constraints](#security-constraints) waits for the owner's approval.
  The questions and their options are in [owner-questions.md](../owner-questions.md).
- Which PHY reset or enable pin, if any, the M7 may control. None is granted ([Power domains and
  PHYs](#power-domains-and-phys)).

## Board steps

The board steps B1 to B6 ([docs/plans/379.md](../plans/379.md), "Board steps") are not done. These rules hold for them:

- Each step boots its container from a removable microSD or by serial download to RAM. None writes the eMMC, RPMB or a
  fuse. The fuse words are read before and after each run, and both readings are kept in the run record.
- A boot from a microSD is for observation only and does not count as a RAM pass. The RAM runs that a release needs are
  serial downloads to RAM.
- The container with this configuration may be written to the eMMC boot partition, or signed with the production key,
  only after B1 to B4 pass from RAM, with a copy of the present boot partitions kept to restore, and with the owner's
  approval for each write. That is the `boot-container` row's step.
- A build with monitor mode 2 is for development and is never signed with the production key.
- The BSP baseline of the configuration is `lf-6.18.37-2.1.0`.

# system-manager-config — architecture

> **Status: NORMATIVE** · Scope: trusted-imx95 `system-manager-config` · Last verified: 2026-12-01
> The detail of the `system-manager-config` row of [SPEC.md](../SPEC.md). Conflicts with SPEC.md are defects in this file.

Every statement below cites a document and section listed in [references/README.md](../references/README.md).
A fact the documents do not give is under [Missing](#missing); a choice the owner has not yet made is under
[Open questions](#open-questions). No configuration value appears here that the references do not give.

## Problem

NXP's System Manager runs on the Cortex-M33 and stays NXP's code; this repository holds only its configuration
([SPEC.md](../SPEC.md), Boundaries). The configuration must give the Cortex-M7 firmware of trusted-firmware's
`imx95` row its clocks, power and resources through SCMI, and the power domains and PHYs that the
`hsm-self-defence` row acts on ([SPEC.md](../SPEC.md), `system-manager-config` row). That firmware, its board
profile and its use of these resources are trusted-firmware's `imx95` row and are not restated here.

## Status

- The configuration change is approved by the owner and follows the review of #167 ([SPEC.md](../SPEC.md),
  `system-manager-config` row), which asks whether the Cortex-M7 needs a `PERF_M7` line to set its own clock or
  performance level.
- The [M7 grant delta](#m7-grant-delta-patch-0002) below stays proposed, pending owner approval (#13).
- `make integration-test-system-manager-config` checks this row end to end, offline: `make system-manager` on a fake
  imx-sm whose patched M7 block is the committed allowlist, the grants that allowlist gives the Cortex-M7, and the
  statements of this file and of SPEC.md that the row rests on (`test/integration/system_manager_config_test.sh`).

## The cores and the System Manager

- The i.MX 95 on the FRDM-IMX95-PRO has six Cortex-A55, one Cortex-M33, one Cortex-M7, the EdgeLock secure
  enclave and the NPU (UM12527 §1.2, §2.1).
- The board boots on the Cortex-M33 (UM12527 §2.3), the core the System Manager runs on
  ([SPEC.md](../SPEC.md), Boundaries).
- The per-core debug UARTs are described in UM12527 §2.19.
- The processor data sheet gives electrical, pin and package facts and refers to IMX95RM for the programming
  model (IMX95CEC; [references/README.md](../references/README.md), "NXP documents"). The clocks, power domains
  and resources the System Manager controls are not given there; IMX95RM Rev. 7, held since 2026-11-30, covers
  them in Ch. 17-20. Its power domains are extracted in [power-domain-map.md](power-domain-map.md); the rest is not
  (see [Missing](#missing)).

## What the Cortex-M7 needs from it

- Clocks, power and resources, requested through SCMI ([SPEC.md](../SPEC.md), `system-manager-config` row). Which
  SCMI protocols, agents, channels and resource assignments the System Manager exposes, and their names and
  identifiers, are in the System Manager documentation (missing, see [Missing](#missing)); the clock and power
  chapters of IMX95RM Rev. 7 (Ch. 17-20) are not yet cited here. No value is configured here until they are.
- The precise set of resources the Cortex-M7 firmware requests is trusted-firmware's `imx95` row
  ([SPEC.md](../SPEC.md), Boundaries); this file links to it and does not restate it.
- [`system-manager/m7-scmi.txt`](../../system-manager/m7-scmi.txt) is the contract with trusted-firmware's
  `frdm-imx95-m7` profile: every SCMI permission the M7 agent holds, with its number, as the generated
  `config_scmi.h` gives it. Every build checks the generated table against it ([build.md](build.md), section 7c).
  The profile may request only what it lists; checking the profile against it is trusted-firmware's row.

## Power domains and PHYs

- The board's network interfaces are its two 1 GbE ports and a 10 GbE expansion card on the Slim-SAS connector
  (UM12527 §1.2, §2.18). Which PHYs serve them, as the System Manager sees them, is not given (see
  [Missing](#missing)). The 10 GbE card is not in the board kit and its documentation is
  missing ([SPEC.md](../SPEC.md), `hsm-device-protocol` row).
- The `hsm-self-defence` response acts through the System Manager on power domains and PHYs, and through the
  enclave on key zeroisation and shutdown ([SPEC.md](../SPEC.md), `hsm-self-defence` row). Which power domain
  feeds which PHY or block, who holds it and what switching it off cuts are in
  [power-domain-map.md](power-domain-map.md).
- The `hsm-self-defence` shutdown path is proposed until owner questions Q4 and Q5 of
  [docs/plans/379.md](../plans/379.md) are answered: the M7 shuts the AP LM down through LMM (`LMM_2 ALL`), with a
  system shutdown (`SYS ALL`) as the fallback, and holds no grant on the network's power domain (`PD_NETC` stays
  with `AP-NS`) or on a PHY (owner questions 255 and 256 in
  [owner-questions.md](../owner-questions.md)).

## Security constraints

These are this project's design constraints on the System Manager configuration, not vendor statements and not
configuration values taken from a reference. A configuration, build or board step that breaks one stops; none of them
is waived for a test. Where the build does not yet check a constraint, the line says so, and that gap is open. The
A55-side rules on the secure world (what the secure and non-secure A55 agents may hold, the secure window, debug) are
in [secure-world/architecture.md](../secure-world/architecture.md#security-constraints) and are not restated here.

### Boot and supervision

- The A55 never runs unsupervised: not while the Cortex-M7 logical machine (LM1) is stopped, suspended or not yet
  started (proposed, pending owner question 43). LM1 must not carry `skip=1`, and a missing or rejected M7 image is a boot error, never a reason to start
  the A55 alone. The pinned file carries `skip=1` on LM1 ([build.md](build.md) §5): an open finding, not yet changed.
- The release boot container carries the M7 image; a container without it fails acceptance
  ([signing-pipeline.md](../boot-container/signing-pipeline.md)) (proposed, pending owner questions 43 and 300).
- No logical machine other than the M7's is a safety execution environment (S-EENV).
- A watchdog the configuration assigns supervises nothing until the software on that core starts it. The M7's
  watchdog (`WDOG5`) counts as supervision only once the M7 firmware (trusted-firmware's `imx95` row) is shown to
  start and feed it.
- After any power-down of the M7 its image is reloaded and authenticated again before it runs; TCM contents are not
  assumed to survive.
- The tamper response cuts the network through `LMM_SHUTDOWN` of the A55 machine (LM2), with a system power-state
  request as the fallback ([build.md](build.md) §5) (proposed, pending owner question 255). The M7's own pins are not assumed to control any PHY.

### Fault reactions

- Every M7 fault (lock-up, reset, watchdog, its software faults) reacts with `sys_reset` or `sys_shutdown`, never with
  a reset of the M7 machine alone ([build.md](build.md) §6, patch 0001) (proposed, pending owner questions 241 and
  252).
- The NoC faults (`FAULT_MAIN_NOC`, `FAULT_MEGA_NOC`, `FAULT_CENTRAL_NOC`) and `FAULT_DRAM` react with a system reset,
  written out in the configuration; a reaction is never inferred from a missing entry. The pinned file has no NoC
  entries; patch 0004 lists all three on `sys_reset` after `FAULT_DRAM` ([build.md](build.md) §7d) (proposed,
  pending owner question 272).
- The fault collection unit's delayed system reset stays enabled.
- A System Manager that is alive but stops serving requests has no independent backstop yet. Until one exists, the
  tamper response is incomplete, and no release claims otherwise.
- Reset and fault records are private: only the agent that needs a record may read it, and the battery-backed
  general-purpose registers that hold the shutdown record are granted to no agent (proposed, pending owner questions
  245, 264 and 266).

### Agent rights

- Rights are deny by default: an agent holds only the grants on the reviewed list. The build checks this for the M7
  block ([M7 grant delta](#m7-grant-delta-patch-0002), criterion 1); a list for the A55 agents is open.
- The non-secure A55 agent (AP-NS) holds the system power protocol and the M7 machine (`LMM_1`) at notify or less:
  Linux never resets or powers off the system, and never boots, stops, suspends or re-vectors the M7 (proposed,
  pending owner questions 250 and 271).
- Only the owner of an M7 or System Manager resource holds power, clock, CPU, pin, reset or performance rights on it
  (the M7's power domain, clocks, CPU and watchdog clock; the PMIC I2C pins; the M7's pins).
- In a production configuration AP-NS does not own the debug-port pins (`PIN_DAP_*`), since it could remux them;
  they go to the System Manager or stay unowned. A development configuration may leave them with Linux. The pinned
  file's owner of these pins is not yet checked (proposed, pending owner question 289).
- AP-NS holds no voltage-protocol grant, and cannot move the trip points of, or switch off, a sensor the M7 watches
  (proposed, pending owner question 287).
- No agent holds a base-protocol grant over another agent.
- No object is held at exclusive or full rights by two agents unless the reviewed list names the hand-over; neither
  the configuration tool nor the System Manager refuses it.
- The secure and non-secure A55 agents share one logical machine and so one domain ID; the TRDC tells them apart by
  the secure attribute only. Two workloads that need a hardware boundary between them go in separate logical
  machines, and any new domain ID or memory split is checked against IMX95RM Rev. 7 §11.2 first.
- The M7 never executes from DDR that the A55 non-secure side can write. The pinned file's 32 MiB window shared by
  the M7 and AP-NS is an open finding until its use is confirmed and it is cut to what the messaging needs (proposed,
  pending owner question 278).
- Only the side that `secure-key-handling` chooses holds enclave key-store sessions. No enclave messaging unit that
  an A55 boot stage may use is removed until it is confirmed which units SPL and U-Boot use; the secure A55 agent's
  enclave units stay (proposed, pending owner questions 279 and 290).
- Removing a peripheral from AP-NS keeps every resource a boot stage needs: the boot device controller, the boot
  console and the enclave units above (proposed, pending owner question 285).

### Low power and wake

- Only the A55 machine suspends itself; no agent but the M7 suspends the M7 machine. Resume order is the M7, then the
  A55. A low-power mode that breaks either rule is blocked (proposed, pending owner question 249).
- No power-down of a mix whose enclave behaviour across it is unconfirmed (proposed, pending owner question 249).
- A TRDC loses its rules when its power domain turns off (IMX95RM Rev. 7 §11.2). A low-power mode that powers one
  down is enabled only once the rules are shown to be applied again before any agent runs on resume.
- Wake sources are only those the product needs; no debug or removable-media wake (proposed, pending owner question
  251).
- No logical machine boots automatically on an event an attacker can cause, such as a button press: the `auto=` key
  stays unset on every LM line.
- Secrets the A55 leaves in DDR across a suspend are guarded only by the TRDC carve-outs while it sleeps, with no
  protection against cold-boot reads; whether they are cleared before suspend is open, and A55 suspend is not enabled
  for a release until it is decided.
- A low-power mode is enabled only with board evidence that a request to suspend the M7 while the A55 runs is refused.

### Production build

- The debug monitor mode of production images (`M=0` or not) is open, owner question 260 in
  [owner-questions.md](../owner-questions.md); the Makefile and BSP defaults both enable the monitor. `T` stays unset, `GCOV=0`, `DEBUG` unset, and TRDC programming stays on (`R=1`).
  The pinned build passes `M=2` ([build.md](build.md) §1): its image is a development image and never ships or holds
  production keys.
- How a release build proves which monitor it carries is open, owner question 261; [monitor-check.md](monitor-check.md)
  is a tool for it, not the answer.
- No `DEBUG` domain line in a production configuration: the debug domain would reach every resource not marked
  `nodbg` (proposed, pending owner question 281).
- No `test` keys or test-only APIs for any agent in a production configuration. The build checks the M7 block
  ([M7 grant delta](#m7-grant-delta-patch-0002), criterion 2); the A55 agents are open.
- The System Manager's debug UART reveals M33 program counters and enclave reset causes; the product carrier does not
  expose it, and System Manager logs go over SCMI only to the agents that need them (proposed, pending owner
  questions 263 and 264).
- The OEI is built without `DEBUG=1` for release once a non-debug OEI is shown to train the DDR; until then this is
  open (proposed, pending owner question 297).

### Changes

- The configuration is one `.cfg` at a pinned imx-sm commit, changed only by reviewed patches under
  `system-manager/patches/`, each pinned in `sm.lock` ([build.md](build.md) §6) (proposed, pending owner questions
  265, 267, 282, 293 and 294).
- Every change rebuilds the image and the boot container, which is re-signed with the OEM key ([build.md](build.md)
  §4); there is no separate configuration blob to update.

## Boundaries

- The System Manager is never replaced; only its configuration lives here ([SPEC.md](../SPEC.md), Boundaries).
- The Cortex-M7 firmware and its `frdm-imx95-m7` board profile are trusted-firmware's `imx95` row
  ([SPEC.md](../SPEC.md), Boundaries); the firmware split is open for the owner ([SPEC.md](../SPEC.md), Release criteria).
- The `hsm-self-defence` row is blocked on go-xkms and go-quicbaas and is only named here
  ([SPEC.md](../SPEC.md), Features).
- The CompuLab UCM-iMX95 material is reference only and is not cited for this device
  ([references/README.md](../references/README.md), "The device").

## M7 grant delta (patch 0002)

> **Proposed, pending owner approval (#13).** This section is the requirement and the acceptance criteria of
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
is the one `test` key allowed in the M7 block. The others go because production builds carry no `test` keys or test-only APIs; what the M7 keeps is the
allowlist below, checked against the patched PRO file.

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
5. The patch is pinned: `sm.lock` carries its hash in `sm_patch_sha256` (0001 then 0002) and the patched file's hash in
   `sm_patched_config_sha256`; `scripts/sm-build.sh` refuses to build on a mismatch.
6. Two `make system-manager` builds produce a byte-identical `m33_image.bin`.

### Revert

If the owner rejects this delta is rejected: drop patch 0002, its entry in `sm.lock`, and the grants check
(`scripts/sm-grants-check.sh` with `system-manager/m7-grants.txt`); the build then runs on 0001 alone.

## Missing

- The System Manager documentation: its configuration format, its SCMI protocols, agents and channels, and how a
  resource is assigned to the Cortex-M7 ([SPEC.md](../SPEC.md), `system-manager-config` row).
- IMX95RM Rev. 7: held ([references/README.md](../references/README.md)). Its power domains, which slice powers each
  block and PHY, and each slice's resets and isolation are now extracted into
  [power-domain-map.md](power-domain-map.md). The clock tree in its CCM chapter is still not extracted.
- The NXP Linux BSP documentation: how the Cortex-A55 side shares System Manager resources with the Cortex-M7.
- The EdgeLock tamper pins ([SPEC.md](../SPEC.md), `hsm-self-defence` row).
- The 10 GbE expansion card documentation ([SPEC.md](../SPEC.md), `hsm-device-protocol` row).

## Open questions

- The firmware split between this repository and trusted-firmware's `imx95` row: the owner's decision ([SPEC.md](../SPEC.md),
  Release criteria).
- Whether the Cortex-A55 side of `hsm-self-defence` is built here: the owner's decision ([SPEC.md](../SPEC.md),
  `hsm-self-defence` row).

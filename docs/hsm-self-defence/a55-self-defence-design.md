# hsm-self-defence: what the Cortex-A55 side can and cannot do (design note)

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

The design is **provisional** while the go-xkms and trusted-firmware `hsm-self-defence` rows,
`system-manager-config` and the EdgeLock tamper-pin wiring are open. Nothing here was run on a
board. No key, fuse or zeroisation procedure is described, and no protocol or message format is
defined.

Scope: what the A55 Linux side should do about tampering. It does not edit
`system-manager-config`, go-xkms or trusted-firmware content.

## Principle: the A55 is a witness

The A55 runs the largest, most exposed software on the board, so it is the side under
attack. It can notice some things and write them down, but a compromised A55 kernel can
also lie, stay silent or switch its own checks off. So the A55 is a witness, not the
root of trust: its reports are hints that a trusted party may weigh, and the decision to
react to tampering belongs to the M7 and the System Manager, which the A55 does not
control. Nothing in this note lets an A55 observation be the only thing standing between
an attacker and a key.

The A55 Linux side is the caller of the enclave's key API, so one duty follows: when the M7
runs its tamper response, the A55 HSM service refuses new key operations, ends its key-store
sessions and does not retry. That is a reaction to the M7's event, not an A55 decision, and no
A55 observation of its own triggers a deletion. The
[tamper-response note](a55-tamper-response-design.md) holds the design; its message contract is
proposed.

## Inputs the A55 can use

Trust level "A55-self-reported" means a kernel or process on the A55 produced the
signal and a compromised A55 can forge or suppress it. "SM-reported" means the System
Manager produced the value and the A55 only relays it; a compromised A55 can still hide
it from others, but cannot change what the SM recorded. Every row is to be validated on
the board.

| Input | What it tells you | What it cannot tell you | Trust level |
|-------|-------------------|-------------------------|-------------|
| SM reset reason read at boot | Why the last reset or shutdown happened, as far as the SM records it | Which tamper source stood behind a fault: the SM records it as one reason code plus the fault number, and the mapping is not confirmed on the board. ELE-originated causes are not told apart: the kernel prints only the reason, origin and error number. The printout is once to the kernel log, at boot | SM-reported (relayed by the kernel) |
| `ele_stats` counters (`timeout_count`, `recovery_count`, `circuit_breaker_state`) | ELE message timeouts and late answers seen from the A55 | Any ELE tamper or abort event as such; only a failed or slow command shows up | A55-self-reported |
| Watchdog boot status | Nothing on this kernel: the board's watchdog is `wdog3`, and its driver `imx7ulp_wdt` never sets the status, so it reads 0 on every boot ([a55-input-paths.md](a55-input-paths.md#watchdog-boot-status)) | Whether the last restart was a watchdog reset, or why the watchdog fired | A55-self-reported |
| dm-verity events | A hash mismatch on a verified block as an I/O error, a rate-limited log line and a `change` uevent of the mapped device | Tampering with data never read; a kernel that disables the check; storage state before setup | A55-self-reported |
| Lockdown mode | The current mode (none, integrity, confidentiality) and denied operations | Whether the reporting kernel is intact; changes made before it started | A55-self-reported |
| Audit | Policy denials and configuration changes, as a log a daemon can ship; the image has no such daemon | Events from a compromised kernel or one that disables auditing | A55-self-reported |
| IMA | Measurement list for selected files ([ima.md](ima.md)) | Whether a compromised kernel altered the list: IMA starts before the firmware TPM exists, so PCR 10 is never extended and the list has no TPM anchor ([read from source](ima.md#init-order-ima-starts-before-the-firmware-tpm-exists), not confirmed on the board) | A55-self-reported |

The first three rows, and the path of the lockdown mode, are read from the NXP kernel source
([a55-input-paths.md](a55-input-paths.md)); so is the dm-verity row (`drivers/md/dm-verity-target.c`,
`verity_handle_err`). The missing TPM anchor of the IMA row is read from the kernel, OP-TEE and firmware TPM
sources ([ima.md](ima.md#init-order-ima-starts-before-the-firmware-tpm-exists)).
For audit the kernel option is on (`CONFIG_AUDIT=y` in `imx_v8_defconfig`), and
the table states general kernel knowledge that is **not confirmed** for this kernel. What the dm-verity, lockdown,
audit and IMA rows say is **not confirmed** on the board. A fact an answer rests on stays **unconfirmed** until a
board run shows it. On the image as
built, no dm-verity target is configured, no audit rules are loaded and the lockdown file does not exist.

## What the A55 cannot do

- **See ELE tamper.** The ELE driver gives a command channel and counters, not a tamper
  or failure event. There is no notification to userspace for an aborted ELE: the driver writes the
  abort line to its own log file, only when that log is switched on (`se_log`, off by default).
- **See BBSM tamper status on the i.MX 95.** The kernel's BBSM tamper code is wired for
  the i.MX 93 only (`ele_late_init` in `drivers/firmware/imx/ele_common.c`), and the BBNSM RTC and power-key drivers expose no tamper or violation
  status. Whether any i.MX 95 tamper source reaches the A55 at all is **not confirmed**.
- **Trust its own kernel after compromise.** Every A55-self-reported input above can be
  forged by a compromised kernel.
- **Know about the SM's own fault path.** Debug-activation, temperature and watchdog
  faults go to the SM; the A55 may only see the result as a reset reason. The SM
  source records a fault with the reason `FCCU` and its fault
  number. The mapping of debug-activation, temperature and watchdog faults to a reset reason is **not confirmed** on
  the board.

## What the SM and M7 carry

The detection and reaction path is on the M33 System Manager and the M7, not on the A55.
The statements below are read from the SM configuration this repository builds
(`configs/other/mx95frdm-pro.cfg` of the pinned `imx-sm`, with the patches in `system-manager/`;
see the [architecture note](../system-manager-config/architecture.md)) and from the SM source.
None was observed on a board. That the SM on this board runs these reactions is **not confirmed**.

- **Fault reactions.** The SM maps each fault to a reaction: LM reset, LM-group reset,
  system reset, FuSa notification and others, with a delayed system reset as backstop.
- **Watchdog routing.** The A55 watchdogs are assigned to the AP LM, and a timeout
  becomes a fault that the SM turns into an LM reset of the A55 LM only: `FAULT_WDOG3` and
  `FAULT_WDOG4` belong to the AP LM with `reaction=lm_reset`.
- **Reset reasons.** The SM records the reason of the last reset. The system record is kept in the
  first four general-purpose registers of the BBNSM and invalidated there when the SM loads it at its next
  boot; the record of an LM reset is kept in the SM's memory only. Where the SM stores each record is read from its
  source and **not confirmed** on the board.
- **The M7's rights.** The M7 may reset or shut down the A55 LM and the system (`LMM_2 ALL`, `SYS ALL`), and it
  owns two of the software fault inputs, `FAULT_SW0` (reaction: FuSa notification) and `FAULT_SW1`
  (system reset). `FAULT_SW2` belongs to the AP LM, `FAULT_SW3` and `FAULT_SW4` to the SM. Key deletion is a request to the ELE, not an SM
  function. The M7's tamper response is the M7's business and is not described here.

Which of those configuration choices the A55 side depends on (all to be validated on
the board, and none is changed by this note):

- **A55 watchdog faults reset only the AP LM.** The A55 watchdog as a recovery tool works
   only if the A55 watchdog faults have a reaction that restarts the AP LM and leaves the
   M7 running. This board's SM configuration has that reaction; it is not yet proven on the board.
- **The M7 keeps running and is notified** when the A55 LM resets, so that a response
   ladder step that depends on the M7 has a listener. The M7 has the grant for LM notifications
   about the A55 LM and must ask for them; whether its firmware does is **unconfirmed**. Linux has the
   grant for the M7 LM, but the kernel's LM protocol driver does not handle notifications.
- **The reset reason stays readable over SCMI** after an LM reset. The kernel read at boot depends on it. The SM source
   has no grant check on the Misc protocol's reset-reason request, so the non-secure A55 agent may read
   the system's and its own LM's record; the read is **unconfirmed** on the board. That the M7 needs no read grant for
   the reset reason is **unconfirmed** there too.
- **The M7 is not stopped while the A55 runs**: an A55 that keeps running with no tamper
   responder would make every rung of the ladder below pointless.

## Response ladder (provisional)

For an anomaly the A55 itself observes. Each rung is provisional and a higher rung does
not need the lower ones. Only the SM reset reason and the watchdog status may feed a rung above
Rung 1. The `ele_stats` counters, dm-verity events, lockdown, audit and IMA are
A55-self-reported and stay at Rung 1.

- Rung 1: **Log only.** Write the observation to the kernel log and the audit log, with the
   input name from the table. This is local to the A55, so a compromised A55 may drop it.
   The detector built here ([a55-detector.md](a55-detector.md)) writes to neither log: it writes a record file,
   `/run/hsd-a55/record`, and one summary line on stderr. No image installs it by default.
- Rung 2: **Report to the M7 or to go-xkms over an existing channel.** The channel is **not
   decided** (see [Open questions](#open-questions)). The report is a hint; the M7 decides what to do with it.
- Rung 3: **LM reset of the A55, by the M7.** The A55 only reports; it never requests the reset.
   A request from a compromised A55 can be a denial-of-service lever, and a missing request
   proves nothing. The A55's own watchdog (default below) is a related, separate recovery.
- Rung 4: **Leave zeroisation and shutdown to the M7 and ELE path.** The A55 never takes
   part in key deletion on the basis of an observation of its own.

Because the A55 is a witness, the ladder deliberately has no rung where the A55 takes a
strong action by itself.

## Provisional defaults

- **Reset reason at boot**: if the M7 can read the SM reset reason itself, the A55 keeps no
  record for others. The SM source allows the read to every agent; whether the M7 firmware does it is
  **unconfirmed**. Otherwise the A55 reads the reason once
  at boot and keeps it in a local file for the HSM service only. The A55 copy is only a witness
  statement.
- **A55 watchdog**: enabled in the baseline. It needs the SM's reaction to an A55 watchdog fault
  (LM reset of the A55) to be set explicitly, and the board's SM configuration sets it. systemd feeds the watchdog with a timeout of 30 s
  (`RuntimeWatchdogSec`); that value is **not confirmed** for this board.
- **debugfs**: a production image is to disable debugfs, so that the SM log is not exposed there;
  the reset reason is read at boot instead. The image does not do this yet: no kernel fragment
  turns debugfs off.
- **IMA and audit**: IMA measures only ([ima.md](ima.md)); audit is not in the baseline: the
  kernel option is on, but the image has no audit daemon and no rules.

## Board validation list

Every item is to be validated on the board.

- What the kernel prints for the reset reason after each reset cause, including a
  watchdog timeout and an ELE-originated reset.
- That the watchdog boot status reads 0 after a watchdog reset too.
- Whether `ele_stats` counters rise after a real ELE abort.
- Whether any BBSM or ELE tamper source reaches the A55.
- The mapping from SM faults (debug activation, temperature, watchdog) to reset reasons.
- That an A55 watchdog timeout resets only the AP LM and keeps the M7 running.
- That the non-secure A55 agent can read the reset reason.
- A55 watchdog timeout value.
- dm-verity, lockdown, audit and IMA behaviour on the board.

## Open questions

1. **Which channel carries an A55 report to the M7 or go-xkms?**
   - (a) Decide with the trusted-firmware and go-xkms rows.
   - (b) Use an existing SCMI notification path to the M7, which is **unconfirmed**.

   Recommendation: (a). The [tamper-response note](a55-tamper-response-design.md) names the
   candidates for the other direction, the M7's tamper event.

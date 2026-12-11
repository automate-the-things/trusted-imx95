# hsm-self-defence: what the Cortex-A55 side can and cannot do (design note)

Status: design note (issue #26); the owner has accepted the recommended answer to each of its open questions (owner decision 1873, queue item 456). Documentation only, and **provisional** while the go-xkms and trusted-firmware `hsm-self-defence` rows, `system-manager-config` and the
EdgeLock tamper-pin wiring are open. Nothing here was run on a board. No key, fuse or
zeroisation procedure is described, and no protocol or message format is defined.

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

The A55 Linux side is the caller of the enclave's key API (the owner's decision), so one duty follows: when the
M7 runs its tamper response, the A55 HSM service quarantines its key-store sessions. That
is a reaction to the M7's event, not an A55 decision; it is designed, as a proposal, in the [tamper-response note](a55-tamper-response-design.md), pending owner approval.

## Inputs the A55 can use

Trust level "A55-self-reported" means a kernel or process on the A55 produced the
signal and a compromised A55 can forge or suppress it. "SM-reported" means the System
Manager produced the value and the A55 only relays it; a compromised A55 can still hide
it from others, but cannot change what the SM recorded. Every row is to be validated on
the board.

| Input | What it tells you | What it cannot tell you | Trust level |
|-------|-------------------|-------------------------|-------------|
| SM reset reason read at boot | Why the last reset or shutdown happened, as far as the SM records it | The mapping from a tamper-like fault to a reason code is not confirmed; ELE-originated causes are not told apart; the printout is once to the kernel log | SM-reported (relayed by the kernel) |
| `ele_stats` counters (`timeout_count`, `recovery_count`, `circuit_breaker_state`) | ELE message timeouts and driver recoveries seen from the A55 | Any ELE tamper or abort event as such; only a failed or slow command shows up | A55-self-reported |
| Watchdog boot status | That the last restart was a watchdog "card reset", if the watchdog driver in use reports it | Which watchdog the i.MX 95 uses in the tree is not confirmed; says nothing about why the watchdog fired | A55-self-reported (reset flag set by hardware, read by the kernel) |
| dm-verity events | A hash mismatch on a verified block as an I/O error, a log line and a device-mapper event | Tampering with data never read; a kernel that disables the check; storage state before setup | A55-self-reported |
| Lockdown mode | The current mode (none, integrity, confidentiality) and denied operations | Whether the reporting kernel is intact; changes made before it started | A55-self-reported |
| Audit | Policy denials, appraisal failures and configuration changes, as a log a daemon can ship | Events from a compromised kernel or one that disables auditing | A55-self-reported |
| IMA | Measurement list for selected files ([ima.md](ima.md)) | Without a TPM anchor, whether the list was altered by a compromised kernel; not confirmed from source | A55-self-reported |

The first three rows are read from the NXP kernel source; the last four are general
kernel knowledge and **not confirmed** for this kernel.

## What the A55 cannot do

- **See ELE tamper.** The ELE driver gives a command channel and counters, not a tamper
  or failure event. There is no notification to userspace for an aborted ELE.
- **See BBSM tamper status on the i.MX 95.** The kernel's BBSM tamper code is wired for
  the i.MX 93 only, and the BBNSM RTC and power-key drivers expose no tamper or violation
  status. Whether any i.MX 95 tamper source reaches the A55 at all is **not confirmed**.
- **Trust its own kernel after compromise.** Every A55-self-reported input above can be
  forged by a compromised kernel.
- **Know about the SM's own fault path.** Debug-activation, temperature and watchdog
  faults go to the SM; the A55 may only see the result as a reset reason, and that mapping is **not confirmed**.

## What the SM and M7 carry

The detection and reaction path is on the M33 System Manager and the M7, not on the A55.

- **Fault reactions.** The SM maps each fault to a reaction: LM reset, LM-group reset,
  system reset, FuSa notification and others, with a delayed system reset as backstop.
- **Watchdog routing.** The A55 watchdogs are assigned to the AP LM, and a timeout
  becomes a fault that the SM turns into an LM reset of the A55 LM only. This is read from a reference board's SM configuration;
  the value for this board is **unconfirmed**.
- **Reset reasons.** The SM records the reason of the last reset; where this board's SM
  stores the record is **unconfirmed**.
- **The M7's rights.** The M7 may reset or shut down the A55 LM and the system, and it
  owns the software fault inputs. Key deletion is a request to the ELE, not an SM
  function. The M7's tamper response is the M7's business and is not described here.

Which of those configuration choices the A55 side depends on (all to be validated on
the board, and none is changed by this note):

- **A55 watchdog faults reset only the AP LM.** The A55 watchdog as a recovery tool works
   only if the A55 watchdog faults have a reaction that restarts the AP LM and leaves the
   M7 running. Whether this board's SM configuration has those reactions is **unconfirmed**.
- **The M7 keeps running and is notified** when the A55 LM resets, so that a response
   ladder step that depends on the M7 has a listener. The notification path for Linux and
   for the M7 is partly **unconfirmed**.
- **The reset reason stays readable over SCMI** after an LM reset. Whether the non-secure
   A55 agent may read it on this board is **unconfirmed**; the kernel read at boot depends on it.
- **The M7 is not stopped while the A55 runs**: an A55 that keeps running with no tamper
   responder would make every rung of the ladder below pointless.

## Response ladder (provisional)

For an anomaly the A55 itself observes. Each rung is provisional and a higher rung does
not need the lower ones. Which rung applies to which input is not decided; it is the owner's decision (question 4).

- Rung 1: **Log only.** Write the observation to the kernel log and the audit log, with the
   input name from the table. This is local to the A55, so a compromised A55 may drop it.
- Rung 2: **Report to the M7 or to go-xkms over an existing channel.** The channel is **not
   decided** (question 5). The report is a hint; the M7 decides what to do with it.
- Rung 3: **Request an LM reset of the A55.** Only if the owner lets the A55 ask for it (question
   2 below); otherwise the A55 reports and the M7 resets the LM. The A55's own watchdog
   (default below) is a related, separate recovery.
- Rung 4: **Leave zeroisation and shutdown to the M7 and ELE path.** The A55 never takes
   part in key deletion on the basis of an observation of its own.

Because the A55 is a witness, the ladder deliberately has no rung where the A55 takes a
strong action by itself.

## Provisional defaults

Each is a provisional default, not a decision. Each waits for the owner.

- **Reset reason at boot** (default, pending owner): read the SM reset reason once at boot and keep it in a file
  readable by the HSM service. The file format and its consumer are open (question 1).
- **A55 watchdog** (default, pending owner): keep the A55 watchdog enabled, with a timeout to be chosen on the
  board.
- **debugfs** (default, pending owner): the production image disables debugfs, so the SM log is not exposed there,
  and the reset reason is read at boot instead.
- **IMA and audit** (default, pending owner): IMA measures only ([ima.md](ima.md)); audit is not in the baseline.

## Board validation list

Every item is to be validated on the board.

- What the kernel prints for the reset reason after each reset cause, including a
  watchdog timeout and an ELE-originated reset.
- Whether the A55 watchdog is the one the kernel driver reports as a card reset.
- Whether `ele_stats` counters rise after a real ELE abort, and whether the abort line
  reaches the default kernel log.
- Whether any BBSM or ELE tamper source reaches the A55.
- The mapping from SM faults (debug activation, temperature, watchdog) to reset reasons.
- Whether the board's SM configuration resets only the AP LM on A55 watchdog timeout and
  keeps the M7 running.
- Whether the non-secure A55 agent may read the reset reason.
- A55 watchdog timeout value.
- dm-verity, lockdown, audit and IMA behaviour on the board.

## Open questions

These were the owner's to answer, and the owner has answered all six: the recommendation of each is
accepted (owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as
written), as its Answer line states. None stays open; a fact an answer rests on that is marked **unconfirmed**
or not confirmed stays so.

1. **Who consumes the A55 reset-reason record?**
   - (a) The HSM service only, as a local file.
   - (b) (a), and the A55 also forwards it to the M7 or go-xkms (channel not decided).
   - (c) Nobody: do not keep it, the M7 reads the reset reason itself.

   Recommendation: (c) if the M7 can read it (its read grant is **unconfirmed**), otherwise (a). The A55 copy is only a
   witness statement.

   Answer: accepted (owner decision 1873, queue item 456): (c) if the M7 can read it, otherwise (a).

2. **May the A55 request an LM reset itself, or only report?**
   - (a) Report only; the M7 decides.
   - (b) The A55 may request an LM reset of itself.

   Recommendation: (a). A request from a compromised A55 can be a denial-of-service
   lever, and a missing request proves nothing.

   Answer: accepted (owner decision 1873, queue item 456): (a).

3. **Is the A55 watchdog in the baseline?**
   - (a) Yes, enabled, timeout chosen on the board.
   - (b) No, rely on the SM and M7 only.

   Recommendation: (a); it needs the SM reaction to an A55 watchdog fault (LM reset of
   the A55) to be set explicitly.

   Answer: accepted (owner decision 1873, queue item 456): (a).

4. **Which A55 inputs feed a ladder rung above "log only"?**
   - (a) SM reset reason and watchdog status only.
   - (b) (a) plus `ele_stats` counters and dm-verity events.
   - (c) All inputs in the table.

   Recommendation: (a); the others are A55-self-reported, and the dm-verity, lockdown,
   audit and IMA rows are not confirmed.

   Answer: accepted (owner decision 1873, queue item 456): (a).

5. **Which channel carries an A55 report to the M7 or go-xkms?**
   - (a) Decide with the trusted-firmware and go-xkms rows.
   - (b) Use an existing SCMI notification path, if one is confirmed.

   Recommendation: (a). For the M7's tamper event the same question is question 1 of the
   [tamper-response note](a55-tamper-response-design.md), which names the candidates.

   Answer: accepted (owner decision 1873, queue item 456): (a).

6. **Does the A55 HSM service quarantine its key-store sessions on the M7's tamper event?**
   - (a) Yes, as the tamper-response note designs it: refuse new key operations, end the
     service's sessions, do not retry; no A55 observation of its own triggers deletion.
   - (b) No: the A55 stays a pure witness and the M7 alone stops it.

   Recommendation: (a). It costs one state machine on the side that holds the sessions
   and removes an open session from the window in which the M7 stops the A55 LM.

   Answer: accepted (owner decision 1873, queue item 456): (a).

# hsm-self-defence: the A55 HSM service's tamper response (design note)

> **Status: NORMATIVE** · Scope: trusted-imx95; the message contract and the A55 reaction are a design note, **proposed, pending owner approval** · Last verified: 2026-12-23
> Conflicts with this document are defects. Fix them here first.

The message contract takes effect with the owner's approval, and the A55 parser implements it as
proposed. Nothing here was run on a board.
No key, fuse or zeroisation procedure is described. A fact not yet confirmed is marked
**unconfirmed**.

Scope: what the Cortex-A55 Linux side does when the Cortex-M7 runs its tamper response.

## Scope

The Cortex-A55 Linux side is the caller of the enclave's key (HSM) API, and the Cortex-M7 is
not a caller (the `secure-key-handling` row). So the A55 HSM service holds the key-store
sessions with the EdgeLock secure enclave. The
[design note](a55-self-defence-design.md) treats the A55 as a witness only. This note adds
one duty and keeps the principle:

- Duty: when the M7 runs its tamper response, the A55 HSM service stops using keys,
  ends its key-store sessions and does not retry.
- Principle kept: no A55 observation alone triggers key deletion. The A55 never decides
  deletion and never issues a delete on its own account.

Out of scope: the M7's detection and response (trusted-firmware's `hsm-self-defence` row),
the SM configuration (`system-manager-config`), fuses and life-cycle steps, and how the
service is built.

## Who does what on a tamper event

| Party | Does | Does not |
|-------|------|----------|
| Cortex-M7 | Detects tamper, decides, acts through the SM (stop the A55 LM, shut down or reset the system) and the enclave | Call the HSM API in the normal path |
| System Manager | Applies the configured reaction; relays notifications | Decide that a tamper happened |
| Enclave | Deletes keys or aborts on request | Tell the A55 about tamper |
| A55 HSM service | Reacts to the M7's event: refuses new key operations, ends its key-store sessions, logs, waits for the LM reset | Decide deletion, retry after quarantine, ask the M7 to stand down |

Open (see [Open questions](#open-questions)): the board's SM configuration gives the M7 LM an enclave messaging
unit of its own (`MU_ELE5`), but whether the M7 can use the HSM services over it is **unconfirmed**, and the M7 is not a caller of the HSM API. How the M7's
zeroisation request reaches the enclave is therefore open, and so is who persists a strict
delete (the writer is a daemon on the A55 side).

## Candidate channels from the M7, through the SM, to the A55

No channel that carries an M7 tamper event to Linux is confirmed. The candidates follow. "What is
known" is read from the SM configuration this repository builds (`configs/other/mx95frdm-pro.cfg` of
the pinned `imx-sm`, with the patches in `system-manager/`), the SM source and the NXP kernel source,
not from a board.

| Channel | What is known | What is unconfirmed | Carries a record? |
|---------|---------------|---------------------|-------------------|
| A. SCMI notification of the M7 LM's state or of the system power state, to the non-secure A55 agent | The board's SM configuration grants that agent notify rights on the M7 LM (`LMM_1 NOTIFY`) and on the system protocol (`SYS NOTIFY`). The SM sends an LM event to every agent that asked for it when an LM stops. When another LM stops or resets the A55 LM or the system, it sends a system power notification first, and a forced stop follows without a wait. The kernel's LM protocol driver handles no notification; its system power driver (`CONFIG_ARM_SCMI_POWER_CONTROL=y`) does | That a notification reaches Linux before a forced stop of the A55 LM; how the service gets it from the kernel | No: it carries a state change, so the adapter of the contract below makes the record (source `0x02`) |
| B. FuSa notification relayed by the SM | The SM sends FuSa notifications for a fault to an agent of the safety environment that asked for them; on this board that is the M7 only | Any route from there to Linux | No |
| C. SCMI Misc protocol event or reset-reason read | The Misc protocol has a system reset reason query; the only Misc event the kernel handles is a change of a board control | Any tamper event; the reset reason is read after the fact | No |
| D. A direct M7-to-A55 message path (a messaging unit with shared memory, for example RPMsg) | The SM configuration gives the M7 LM and the non-secure A55 the same DDR window, `0x88000000` to `0x89ffffff`, and the board's device tree puts the RPMsg rings of the M7 node (`imx95-cm7`) at its start | That a message path runs over it, who owns it, and that trusted-firmware's M7 image uses it | Yes: the record of the contract below, in full |

Provisional default: **A as the always-on trigger, D for the
full record if it exists**. A is the only channel whose permission is set in the configuration and
that needs no new M7 code beyond the LM stop it already does; its weakness is that it
can say only "the M7 side is going down", which maps to the single event
`SHUTDOWN_IMMINENT`. D carries every event code, but only its memory window is confirmed. B and C cannot reach the A55 on the evidence read, so
they are not defaults. The contract below is channel-independent: a transport adapter
hands the service one byte buffer; the service does not know which channel produced it.

## The tamper-event message contract

A fixed-size, little-endian, versioned record. **Proposed.** Version 1 is 28 bytes.

### Fields

| Offset | Size | Field | Value |
|--------|------|-------|-------|
| 0 | 4 | magic | bytes `54 41 4d 50` (ASCII `TAMP`) |
| 4 | 2 | version | `0x0001` |
| 6 | 2 | length | total record length in bytes, `0x001c` (28) |
| 8 | 2 | event code | see the event-code table |
| 10 | 1 | source | `0x01` M7 firmware; `0x02` adapter built from an SM notification |
| 11 | 1 | flags | reserved, must be zero in version 1 |
| 12 | 8 | sequence | unsigned, starts at 1, strictly increasing per sender and boot |
| 20 | 4 | reserved | must be zero in version 1 |
| 24 | 4 | crc32 | CRC-32 (IEEE 802.3: reflected, polynomial `0xedb88320`, initial value and final xor `0xffffffff`) of bytes 0 to 23 |

Integrity: the CRC-32 detects accidental corruption only. It is not authentication: there
is no key on this path, and none should be put on the A55, which is the witness. Who sent a
record rests on the channel (the SM's SCMI channel for A; the owner of the shared region
for D). Delivery to the service must be through a node that only the kernel and root can
write, so that an unprivileged A55 process cannot inject a record. For an adapter record
(source `0x02`) the adapter in the service computes the CRC itself, so it protects nothing
on that path. In the board's SM configuration the M7's SCMI channels carry a CRC-32 check and the
AP channels carry none.

Meaning: the record is the board's notice and causes quarantine only. It never locks the key store beyond the A55's
reset and never has a key deleted. Only the M7's signed request to go-xkms (its row `ele-cross-domain-lock`) does either.

The M7 sends `TAMPER_ASSERTED` and `SHUTDOWN_IMMINENT` (trusted-firmware `docs/plans/50.md`, slices 1 and 5). It sends
neither zeroisation code: in a wipe the A55 is off before a key is deleted. The parser accepts them all the same.

### Event codes

| Code | Name | Meaning | Sent by |
|------|------|---------|---------|
| `0x0001` | TAMPER_ASSERTED | The M7 judged that tamper happened and starts its response | M7 (source `0x01`) |
| `0x0002` | ZEROISATION_STARTED | The M7 asked the enclave to delete keys | M7 |
| `0x0003` | ZEROISATION_DONE | The enclave acknowledged the deletion (as far as the M7 can tell) | M7 |
| `0x0004` | SHUTDOWN_IMMINENT | The M7 or the SM is about to stop the A55 LM or the system | M7 or the adapter (source `0x02`) |
| `0x00ff` | TEST_EVENT | Exercise the path; no effect on the state | M7 |

Codes `0x0005` to `0x00fe` and every code of `0x0100` and above are unassigned.

### Validation order and rejections

The service applies these checks in this order and stops at the first that fails. A
rejected record changes nothing except a log line and a counter; it never moves the state
machine and never updates the last sequence number. The reject names are stable (the
A55 parser returns them).

| Order | Reject | Condition |
|-------|--------|-----------|
| 1 | short | fewer than 8 bytes, or, for version 1, fewer than 28 |
| 2 | bad-magic | bytes 0 to 3 differ from `54 41 4d 50` |
| 3 | bad-version | version is not 1; the rest of the buffer is not interpreted |
| 4 | long | version 1 and more than 28 bytes |
| 5 | bad-length | the length field is not 28 |
| 6 | bad-crc | the CRC-32 does not match |
| 7 | bad-source | source is neither `0x01` nor `0x02` |
| 8 | source-code-mismatch | source `0x02` with a code other than `0x0004` |
| 9 | bad-reserved | flags or reserved field not zero |
| 10 | bad-sequence | sequence is 0 |
| 11 | replay | sequence is not greater than the last accepted one of the same sender |

Check 1 needs only the first 8 bytes. The size test for version 1 (fewer than 28 bytes is
also `short`, more is `long`) runs right after check 3, so an unknown version of any size
is `bad-version`, never `short` or `long`. A gap in the sequence (a value above the sender's last plus one) is accepted and logged,
since the channel may lose events.

Unknown event code on a record that passes every check above: **fail closed**, treat it as
TAMPER_ASSERTED (state `quarantined`, reason `unknown-code`), and log it.
Quarantine is the safe direction for a witness.
Unknown version: reject, no state change; this is fail-open for that record, and is the
reason the M7 firmware and the service must be released together.

### Test vectors

Bytes in hex, in wire order. "State before" is the service state and the last accepted
sequence. Each vector below was produced by the same layout and checked against the
CRC-32 rule above.

Accepted records, each delivered in state normal with last sequence 0:

| Id | Name | Bytes | State after |
|----|------|-------|-------------|
| V1 | TAMPER_ASSERTED | `54 41 4d 50 01 00 1c 00 01 00 01 00 01 00 00 00 00 00 00 00 00 00 00 00 d5 ad b7 75` | quarantined, last 1 |
| V2 | ZEROISATION_STARTED | `54 41 4d 50 01 00 1c 00 02 00 01 00 02 00 00 00 00 00 00 00 00 00 00 00 d7 cb e1 2b` | quarantined, last 2 |
| V3 | ZEROISATION_DONE | `54 41 4d 50 01 00 1c 00 03 00 01 00 03 00 00 00 00 00 00 00 00 00 00 00 29 16 2c 1e` | terminal, last 3 |
| V4 | SHUTDOWN_IMMINENT | `54 41 4d 50 01 00 1c 00 04 00 02 00 04 00 00 00 00 00 00 00 00 00 00 00 08 22 2c eb` | terminal, last 4 (source 2) |
| V5 | TEST_EVENT | `54 41 4d 50 01 00 1c 00 ff 00 01 00 05 00 00 00 00 00 00 00 00 00 00 00 ec 3e a8 d5` | normal, last 5 |
| V6 | UNKNOWN_CODE | `54 41 4d 50 01 00 1c 00 00 01 01 00 06 00 00 00 00 00 00 00 00 00 00 00 23 0e bc 16` | quarantined, last 6 |

Rejected records, each delivered in state normal with last sequence 0 unless the last
column says otherwise; every one leaves the state and the last sequence unchanged:

| Id | Reject | Bytes | Note |
|----|--------|-------|------|
| R1 | short | `54 41 4d 50 01 00 1c 00 01 00 01 00 01 00 00 00 00 00 00 00 00 00 00 00 d5 ad b7` | V1 without its last byte (27 bytes) |
| R2 | bad-magic | `54 41 4d 51 01 00 1c 00 01 00 01 00 01 00 00 00 00 00 00 00 00 00 00 00 4b 2e 6d ea` | CRC valid for these bytes |
| R3 | bad-version | `54 41 4d 50 02 00 1c 00 01 00 01 00 01 00 00 00 00 00 00 00 00 00 00 00 1f e0 1e da` | version 2, CRC valid |
| R4 | long | `54 41 4d 50 01 00 1c 00 01 00 01 00 01 00 00 00 00 00 00 00 00 00 00 00 d5 ad b7 75 00` | V1 plus one byte (29 bytes) |
| R5 | bad-length | `54 41 4d 50 01 00 20 00 01 00 01 00 01 00 00 00 00 00 00 00 00 00 00 00 f7 30 ab 1a` | length field 32, CRC valid |
| R6 | bad-crc | `54 41 4d 50 01 00 1c 00 01 00 01 00 00 00 00 00 00 00 00 00 00 00 00 00 d5 ad b7 75` | V1 with the sequence changed to 0, CRC not updated |
| R7 | bad-source | `54 41 4d 50 01 00 1c 00 01 00 7f 00 01 00 00 00 00 00 00 00 00 00 00 00 10 4b 43 54` | source `0x7f`, CRC valid |
| R8 | source-code-mismatch | `54 41 4d 50 01 00 1c 00 01 00 02 00 01 00 00 00 00 00 00 00 00 00 00 00 0e 88 d6 09` | source 2 with TAMPER_ASSERTED, CRC valid |
| R9 | bad-reserved | `54 41 4d 50 01 00 1c 00 01 00 01 01 01 00 00 00 00 00 00 00 00 00 00 00 50 74 21 a8` | flags `0x01`, CRC valid |
| R10 | bad-reserved | `54 41 4d 50 01 00 1c 00 01 00 01 00 01 00 00 00 00 00 00 00 01 00 00 00 b0 ca 0b cd` | reserved field 1, CRC valid |
| R11 | bad-sequence | `54 41 4d 50 01 00 1c 00 01 00 01 00 00 00 00 00 00 00 00 00 00 00 00 00 ba e1 12 ee` | sequence 0, CRC valid |
| R12 | replay | `54 41 4d 50 01 00 1c 00 01 00 01 00 01 00 00 00 00 00 00 00 00 00 00 00 d5 ad b7 75` | V1 delivered a second time, so last sequence is 1 (state quarantined after the first V1) |

Sequence tests for a parser: V1 then V2 then V3 are all accepted (1, 2, 3). V2 then V1:
V1 is `replay` (1 is not above 2) and the state stays as V2 left it. V5 then V1 is also
`replay`, so a test that wants both must send V1 first.

## The service's state machine

States: **normal**, **quarantined**, **terminal**.

- normal: key operations are served.
- quarantined: refuse every new key operation with one stable error, `KEYSTORE_QUARANTINED`
  (its numeric form is the implementer's choice, once, and does not change); end the
  service's key-store sessions; log the event and its reason once. In-flight operations
  are not retried.
- terminal: quarantined, and the service stops talking to the enclave altogether and waits
  for the A55 LM reset. A reset restarts the service in normal.

| Event, accepted | From normal | From quarantined | From terminal |
|-----------------|-------------|------------------|---------------|
| TAMPER_ASSERTED | quarantined | quarantined | terminal |
| ZEROISATION_STARTED | quarantined | quarantined | terminal |
| ZEROISATION_DONE | terminal | terminal | terminal |
| SHUTDOWN_IMMINENT | terminal | terminal | terminal |
| TEST_EVENT | normal | quarantined | terminal |
| unknown code | quarantined | quarantined | terminal |

Rules:

- No event moves a state back. Only an LM reset (a service restart) leaves quarantined or
  terminal. A later "all clear" is not defined and a record claiming one is an unknown code.
- After quarantine, an error from the enclave (a failed session end, a timeout, a
  circuit-breaker state) is logged once and is **not retried**. Retrying keeps an
  attacker's process talking to the enclave in the window the M7 is closing.
- The service never issues a key delete or any state-changing enclave command because of
  an event. Ending a session is not a deletion.
- The session end must not stop the persistence writer: it runs until the A55 LM stops. This rule
  holds while the zeroisation path that makes a strict delete durable is not named. The reason is
  **unconfirmed**:
  ending a key-store service drops any change not yet written to non-volatile storage, and the
  M7's zeroisation may rely on that writer.
- Test events do not change the state in normal; in quarantined and terminal the state is
  already stronger and stays. TEST_EVENT is accepted only in images built for validation. The
  state machine has no build switch for this yet: it accepts the event in every build.
- If the service starts after the event (the record was sent while it was not
  listening), it starts in normal. The M7 resends its latest state to a service that starts
  late; the M7's own response does not depend on it.

## What a compromised A55 can and cannot do to this path

- It **can** ignore the event: keep sessions open, kill the service, never subscribe. The
  M7's response does not depend on the A55: the M7 stops the A55 LM through
  the SM and asks the enclave to delete. This note adds no path where the A55 helps the M7
  and no path where the M7 waits for the A55. The case where the SM never acknowledges
  stays open.
- It **can** forge a record to itself. The effect is its own quarantine, the safe
  direction: it harms only the service it controls. It cannot forge a record into the M7.
- It **cannot** make the M7 stand down by any message defined here: there is no
  acknowledgement and no all-clear in the contract. An acknowledgement from a witness would
  prove nothing and give the M7 a reason to wait.
- It **can** use keys until the M7 stops the A55 LM. That window is the M7's to close, not
  this note's; the A55 side quarantine is a tidy shutdown, not a defence against a
  compromised A55.
- It **cannot**, on the evidence read, observe an ELE tamper event as such, so the
  event is the only sign it gets.

## Code

Portable C99, host-tested, built to the proposed message contract, with no enclave call and no device access. No image contains
it, and `make hsm-self-defence-check` refuses a build file that names it:

- `hsm-self-defence/a55/tamper_event.c` and `.h`: the parser. It returns the reject names
  of checks 1 to 10; an unknown event code passes it; the replay check (11) needs the last
  sequence, so the state machine makes it.
- `hsm-self-defence/a55/quarantine.c` and `.h`: the state machine of the table above. It
  returns action bits and the caller performs them:

  | Bit | Action | When |
  |-----|--------|------|
  | `0x01` | log | every call |
  | `0x02` | refuse new key operations | once, on leaving normal |
  | `0x04` | close the key-store sessions | once, on leaving normal |
  | `0x08` | await the LM reset | once, on entering terminal |
  | `0x10` | event rejected | a replay, a sequence of 0 or an unknown sender; the state does not change |

  It keeps one last sequence number for each sender, a counter of the events it rejects itself and
  a counter of accepted events that follow a sequence gap. It does not count a record that the
  parser rejected; that counter is the caller's.
- `hsm-self-defence/a55/tamper_event_test.c`, `quarantine_test.c`, run by
  `test/hsd_a55_test.sh`, which also checks that every vector of this note is in the
  parser test.

## Board validation list

Every item is to be validated on the board.

- Which channel of the table above reaches Linux when the M7 stops the A55 LM, and its
  latency against the A55 LM stop.
- That the notify grants on the M7 LM and the system protocol work for the non-secure A55
  agent.
- Whether a message path of type D works, who owns its shared region, and whether Linux can write to the
  M7's side of it. The SM configuration gives Linux write access to the whole window.
- That an unprivileged process cannot write to the service's delivery node.
- That ending a key-store session after an event leaves a strict delete issued by the M7
  (or by its writer) durable, and what a restored pre-deletion blob does.
- That the enclave's errors after session end are all logged once and none is retried.

## Open questions

6. **How does the M7's zeroisation request reach the enclave?** Question 6 is open.
   - (a) The M7 uses the enclave through its own messaging unit (not yet confirmed).
   - (b) The M7 asks the A55 HSM service to delete, which breaks the witness principle and
     is rejected here.
   - (c) The M7 uses an abort or a system reaction and no delete.

   Recommendation: none yet; (b) is rejected, and (a) against (c) needs the i.MX 95
   reference manual and the i.MX 95 Security Reference Manual.

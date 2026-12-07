# secure-key-handling: architecture

> **Status: DRAFT, awaiting the owner's approval** · Scope: trusted-imx95 · Last verified: 2026-11-12

The detail behind the `secure-key-handling` row of [SPEC.md](../SPEC.md): where the board's keys live, what protects
the key store, which enclave services the board uses, and what each open choice needs from the references. It
decides nothing the owner has not decided; the open choices are under [Open questions](#open-questions).

## Sources

The sources are RM00284 (EdgeLock Enclave Hardware Security Module API, Rev. 4.5) and UM12527 (FRDM-IMX95-PRO
Board User Manual, Rev. 1.0), indexed in [references/README.md](../references/README.md#nxp-documents-and-the-code-signing-tool-private-context-repository).
The vendor repository could not be read when this file was written. Every fact below is therefore given as the
SPEC row cites it, and each is listed under [Missing](#missing) as not yet checked against the document.

## Where the keys live

The board's keys are generated and held in the key store of the EdgeLock secure enclave, and never leave it in
the clear (RM00284 Rev. 4.5 §2.4, §3.2). The enclave is the trust boundary: no core, operating system or file system holds a
key in the clear, and what crosses the boundary is a request through the HSM API and its result (RM00284 Rev. 4.5 §2.4,
§3.2). This is what trusted-firmware's `imx95` row requires of the key tier ([SPEC.md](../SPEC.md), row
`secure-key-handling`).

The board's long-term keys are generated inside the enclave from its own randomness. None is imported from Linux or
from the SE051. The fTPM's identity keys are not board keys and are generated in OP-TEE (row `ftpm` of
[SPEC.md](../SPEC.md)).

## Key store rollback protection

A key update or a key deletion counts as rollback-protected only when the enclave acknowledges both the
strict-operation flag and the monotonic-counter flag for that operation; an operation acknowledged with only one of
them is not rollback-protected (RM00284 Rev. 4.5 §2.4.2; owner decision 241). An update made without both flags, or not yet
acknowledged for both, is not a committed update.

The acknowledgement alone does not show that the monotonic counter advanced. The public library's sources show that
past a key store's `max_updates_number` the enclave still accepts updates, returning the `HSM_KEY_STORE_COUNTER`
warning, without moving the counter, and that with no counter split written it returns warnings and gives no
rollback protection ([monotonic-counter-survey.md](monotonic-counter-survey.md) §3.1, §4). The rollback protection
therefore holds only if the caller fails closed. For the same update or deletion it must send both the strict-operation
flag and the monotonic-counter flag, and the enclave must acknowledge both, operation by operation. It treats every
counter warning as a failure and confirms that the counter split is configured. A missing flag, a missing
acknowledgement of either flag, or a counter warning means the update is not committed. A counter read before and
after the operation (`chip_monotonic_counter`) is an extra diagnostic only and never a substitute for the two flags.
Whether these checks are enough on the i.MX 95 is **unconfirmed** until tested on the board's firmware
([monotonic-counter-survey.md](monotonic-counter-survey.md) §6).

The monotonic counter fuses are configured once, during provisioning; that belongs to the `oem-key-provisioning`
row (RM00284 Rev. 4.5 §3.24, as cited by that row in [SPEC.md](../SPEC.md)).

## Enclave services the board uses

| Need | HSM API service | Source |
|---|---|---|
| Sign with a key held in the enclave | Signing | RM00284 Rev. 4.5 §3.4 |
| Store data under the enclave's protection | Data storage | RM00284 Rev. 4.5 §3.8 |
| Prove the device's state to a verifier | Attestation | RM00284 Rev. 4.5 §3.12 |
| Key store and key management | Key store, key management | RM00284 Rev. 4.5 §3.2 |

The Generic Crypto APIs are not available on the i.MX 95; nothing in this feature may depend on them
(RM00284 Rev. 4.5 §3.45).

## The calling side

Owner ruling 1234 decided that the Cortex-A55 Linux side calls the HSM API; the Cortex-M7 does not call it. The table
below stays as the record of the alternatives. The i.MX 95 has six Cortex-A55, one Cortex-M33, one Cortex-M7
and the EdgeLock secure enclave ([references/README.md](../references/README.md#the-device), from UM12527). The
Cortex-M33 runs NXP's System Manager, which stays NXP's code ([SPEC.md](../SPEC.md), row `system-manager-config`).
The candidates were the Cortex-A55 Linux side and the Cortex-M7 ([SPEC.md](../SPEC.md), row `secure-key-handling`).

| Choice | What it needs from the references | Where the references stand |
|---|---|---|
| Cortex-A55, Linux | The enclave's HSM API (RM00284 Rev. 4.5 §3.2, §3.4, §3.8, §3.12); a path from Linux to the enclave; the TrustZone configuration that decides whether the caller runs in the secure or the normal world | The HSM API is in RM00284 Rev. 4.5. The A55 path to the enclave and the TrustZone configuration are under [Missing](#missing); the latter is the `secure-world` row's open question ([SPEC.md](../SPEC.md)) |
| Cortex-M7 | The same HSM API (RM00284 Rev. 4.5 §3.2, §3.4, §3.8, §3.12); a path from the M7 to the enclave; the resources the System Manager grants the M7 ([SPEC.md](../SPEC.md), row `system-manager-config`) | The HSM API is in RM00284 Rev. 4.5. The M7 path to the enclave and the System Manager's resource grants are under [Missing](#missing) |

The chosen side's client (Linux, Cortex-A55) is in [client.md](client.md).

The keys stay in the enclave's key store (RM00284 Rev. 4.5 §2.4, §3.2), and the rollback rule applies
(RM00284 Rev. 4.5 §2.4.2) under the caller's fail-closed checks above.

## The SE051 secure element

The board also carries an NXP SE051 secure element: U28, on I2C2 at address 0x48, with the J4 control header
(UM12527 §1.1, §1.5 Table 3, §2.5 Table 9). Whether it holds any key, and its role beside the enclave, is the
owner's choice (see [Open questions](#open-questions)). A role for it needs the SE051's own documentation, which is
under [Missing](#missing).

## What this feature does not do

- It does not provision OEM keys, close the life cycle or configure the counter fuses: that is the
  `oem-key-provisioning` row (AN14861 §2, §5.2, §5.3; RM00284 Rev. 4.5 §3.20, §3.23, §3.24, as cited by that row in
  [SPEC.md](../SPEC.md)).
- It does not define the protocol between xkmsd and the board: that is the `hsm-device-protocol` row, which go-xkms
  defines ([SPEC.md](../SPEC.md), row `hsm-device-protocol`).
- It does not hold the container signing keys: their custody in an HSM is go-xkms's (AN14471, as indexed in
  [references/README.md](../references/README.md#nxp-documents-and-the-code-signing-tool-private-context-repository)).

## Missing

- **Not checked against the documents.** The vendor repository could not be read, so none of these was checked:
  RM00284 Rev. 4.5 §2.4 and §3.2 (keys generated and held in the enclave, never in the clear); RM00284 Rev. 4.5 §2.4.2
  (strict-operation flag, acknowledgement, monotonic counter); RM00284 Rev. 4.5 §3.4, §3.8, §3.12 (signing, data storage,
  attestation); RM00284 Rev. 4.5 §3.45 (no Generic Crypto APIs on the i.MX 95); UM12527 §1.1, §1.5 Table 3, §2.5 Table 9
  (SE051, U28, I2C2, 0x48, J4). Each needs a reader with access to confirm the section numbers and the facts.
- **IMX95RM**, the i.MX 95 Applications Processor Reference Manual, now held as Rev. 7: six enclave messaging units
  (0-5), IRQs 21-26 routed the same way to the M33, A55 and M7, enclave window `0x4750_0000`-`0x4757_FFFF` mapped for
  all three cores (§4.2 Table 22, p. 112, p. 115). Which unit serves which core and world, and how the TRDC gates
  them, need the Security Reference Manual.
- **The i.MX 95 Security Reference Manual**, not yet available: the messaging-unit assignment, the enclave's configuration on the i.MX 95, the fuse map behind the
  monotonic counter, and the TrustZone configuration.
- **The SE051 documentation**: its key storage, its API, and how it would sit beside the enclave.
- **The System Manager documentation**: which resources it grants the Cortex-M7, including any route to the enclave.
- **The Linux driver and library for the enclave's HSM API on the Cortex-A55**: no document in
  [references/](../references/README.md) names them.
- **The number of keys, key types and key store size** the board needs: the cited sections give no figures for the
  board's use.

## The policy check

`scripts/skh-policy-check.py` states this row as a fail-closed check of a trace of enclave operations, one JSON
object per line (`make skh-policy-check SKH_TRACE=<file>`). It does not talk to an enclave: it decides whether a
recorded run of the caller kept the row. A record fails when it uses an API other than the HSM API (RM00284 Rev. 4.5 §3.45),
an operation other than the services in the table above, carries a key in the clear or generates a key outside the
enclave (RM00284 Rev. 4.5 §2.4, §3.2). A key update or deletion passes only with both flags sent and acknowledged, no warning
and the counter split configured (RM00284 Rev. 4.5 §2.4.2; owner decision 241). A record with `claimed`, the commit
state its caller reported, is judged on that claim: a generate, update or deletion that claims `rollback-protected` must
pass that rule in full; `committed-not-rollback-protected`, `not-committed` and `outcome-unknown` are reported as
`not rollback-protected (reported)`, not refused; any other value fails. A record without `claimed` is judged as above.

`ele_client --trace-fd <fd>` is the caller that records the trace ([client.md](client.md), "The trace"): one line per
run with the flags sent and acknowledged, the counter warning and split, the key identifier, `claimed` and the exit
status, and never the nonce, a message, a signature or an attestation challenge. Data storage is not traced yet: the
client has no data-storage command.

`test/skh_policy_check_test.sh` holds one vector per rule, and `make integration-test-secure-key-handling` drives the
check through make end to end. What the trace cannot show, that the enclave on the board behaves as RM00284 Rev. 4.5 says, is
unconfirmed until the caller runs on the board.

## Owner decision 241

The proposal this file once made, that a key store update counts only when both flags are acknowledged for the same
operation, is the row's wording since owner decision 241 ([SPEC.md](../SPEC.md), row `secure-key-handling`). The same
rule applies to the restatements in [secure-world/architecture.md](../secure-world/architecture.md) and
[oem-key-provisioning/architecture.md](../oem-key-provisioning/architecture.md).

## Open questions

These are the owner's. They are recorded, not answered.

1. Closed: the Cortex-A55 Linux side calls the HSM API (owner ruling 1234).
2. Does the SE051 hold any key, and what is its role beside the enclave?

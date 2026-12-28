# secure-key-handling: architecture

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

The detail behind the `secure-key-handling` row of [SPEC.md](../SPEC.md): where the board's keys live, what protects
the key store, which enclave services the board uses, and what each open choice needs from the references. A rule marked
"open" is a proposal that the owner has not decided and is not in force yet; the mark names its entry under
[Open questions](#open-questions). The commands are in [cli.md](cli.md) and the C functions in [api.md](api.md).

## Sources

The sources are RM00284 (EdgeLock Enclave Hardware Security Module API, Rev. 4.5) and UM12527 (FRDM-IMX95-PRO
Board User Manual, Rev. 1.0), indexed in [references/README.md](../references/README.md).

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
them is not rollback-protected (RM00284 Rev. 4.5 §2.4.2). An update made without both flags, or not yet acknowledged for
both, is not a committed update.

The acknowledgement alone does not show that the monotonic counter advanced. The public library's sources show that
past a key store's `max_updates_number` the enclave still accepts updates, returning the `HSM_KEY_STORE_COUNTER`
warning, without moving the counter, and that with no counter split written it returns warnings and gives no
rollback protection. The rollback protection therefore holds only if the caller fails closed. For the same update or
deletion it must send both the strict-operation flag and the monotonic-counter flag, and the enclave must acknowledge
both, operation by operation. It treats every counter warning as a failure and confirms that the counter split is
configured. A missing flag, a missing acknowledgement of either flag, or a counter warning means the update is not
committed. A counter read before and after the operation (`chip_monotonic_counter`) is an extra diagnostic only and
never a substitute for the two flags. Whether these checks are enough on the i.MX 95 is **unconfirmed** until tested
on the board's firmware.

The monotonic counter fuses are configured once, during provisioning; that belongs to the `oem-key-provisioning`
row (RM00284 Rev. 4.5 §3.24, as cited by that row in [SPEC.md](../SPEC.md)).

## Enclave services the board uses

| Need | HSM API service | Source |
|---|---|---|
| Sign with a key held in the enclave | Signing | RM00284 Rev. 4.5 §3.4 |
| Store data under the enclave's protection | Data storage | RM00284 Rev. 4.5 §3.8 |
| Prove the device's state to a verifier | Attestation | RM00284 Rev. 4.5 §3.12 |
| Key store and key management | Key store, key management | RM00284 Rev. 4.5 §3.2 |
| Read the public half of a key held in the enclave | Public key recovery | RM00284 Rev. 4.5 §3.21 |

The Generic Crypto APIs are not available on the i.MX 95; nothing in this feature may depend on them
(RM00284 Rev. 4.5 §3.45).

## The calling side

The Cortex-A55 Linux side calls the HSM API; the Cortex-M7 does not call it. The i.MX 95 has Cortex-A55 cores, one Cortex-M33, one Cortex-M7 and the EdgeLock secure enclave
([references/README.md](../references/README.md#the-device)). The Cortex-M33 runs NXP's System Manager, which stays
NXP's code ([SPEC.md](../SPEC.md), row `system-manager-config`). The table gives what each side needs.

| Choice | What it needs from the references | Where the references stand |
|---|---|---|
| Cortex-A55, Linux | The enclave's HSM API (RM00284 Rev. 4.5 §3.2, §3.4, §3.8, §3.12); a path from Linux to the enclave; the TrustZone configuration that decides whether the caller runs in the secure or the normal world | The HSM API is in RM00284 Rev. 4.5. The A55 path to the enclave is below the table; the TrustZone configuration is under [Missing](#missing) and is the `secure-world` row's open question ([SPEC.md](../SPEC.md)) |
| Cortex-M7 | The same HSM API (RM00284 Rev. 4.5 §3.2, §3.4, §3.8, §3.12); a path from the M7 to the enclave; the resources the System Manager grants the M7 ([SPEC.md](../SPEC.md), row `system-manager-config`) | The HSM API is in RM00284 Rev. 4.5. The M7 path to the enclave and the System Manager's resource grants are under [Missing](#missing) |

The client on the Linux side is in [client.md](client.md). How it counts the counter acknowledgement is open
([Counter acknowledgement](#open-questions)). Its path to the enclave has these parts: the library is NXP's public secure-enclave user library at the commit `secure-key-handling/ele-lib.lock` pins, which
`make ele-lib-check` compares with the layer pins inside this repository
([ele-lib-pins.md](ele-lib-pins.md) gives the check against the layers themselves); the driver is the BSP kernel's enclave driver
at the revision `platform-image/manifest.lock` pins; the opt-in recipe of [client.md](client.md#the-image-recipe)
builds the client against that library; and the access rule of `platform-image/recipes-security/enclave-access/`
names the device node. That the node exists under that name, and the daemon's state, are unconfirmed until board
step B1 ([board-validation.md](board-validation.md)).

The keys stay in the enclave's key store (RM00284 Rev. 4.5 §2.4, §3.2), and the rollback rule applies
(RM00284 Rev. 4.5 §2.4.2) under the caller's fail-closed checks above.

## The SE051 secure element

The board also carries an NXP SE051 secure element (UM12527 §1.1, §1.5, §2.5). It holds no key: it stays
unused, and is held disabled if UM12527 §2.5 shows J4 can do that without rework. The owner has not decided this role
(open: [Role of the SE051](#open-questions)). Its data sheet and application notes are listed in
[references/README.md](../references/README.md); this page records nothing from them.

## What this feature does not do

- It does not provision OEM keys, close the life cycle or configure the counter fuses: that is the
  `oem-key-provisioning` row (AN14861 §2, §5.2, §5.3; RM00284 Rev. 4.5 §3.20, §3.23, §3.24, as cited by that row in
  [SPEC.md](../SPEC.md)).
- It does not define the protocol between xkmsd and the board: that is the `hsm-device-protocol` row, which go-xkms
  defines ([SPEC.md](../SPEC.md), row `hsm-device-protocol`).
- It does not hold the container signing keys: their custody in an HSM is go-xkms's (AN14471, as indexed in
  [references/README.md](../references/README.md)).

## Security constraints

These are this project's design constraints for the key tier, not vendor statements. Where a constraint is not met
yet, it says so; an unmet constraint is an open finding, never a waived one.

### Key custody and use

- A secret or private key is never exportable. Only the public half of a key pair leaves the enclave, through the
  enclave's public-key export; no key is created with an export usage.
- Each key carries one usage set and one permitted algorithm, the narrowest its role needs. A usage flag limits what a
  key does, not which process may ask for it: who may call is the job of the device-node access control
  ([hsm-device-protocol/xkmsd-node.md](../hsm-device-protocol/xkmsd-node.md), R6).
- Production keys and development keys carry separate life-cycle masks (open:
  [Life-cycle masks](#open-questions)). Which life-cycle states each mask allows is open, and so is how a production
  key's mask meets the provisioning pre-close check (both in the same entry).
- The permanent key attribute cannot be undone. It is set only on a key that must never be rotated or deleted.
- Transient and persistent keys never share a key group. Updates are committed per group, and a group counts as
  committed only under [Key store rollback protection](#key-store-rollback-protection) (open:
  [Key groups](#open-questions)).
- Running a private key in Linux memory, even one sealed at rest, does not meet the row and is refused unless a
  SPEC change approved by the owner allows it.
- An attestation signature shows which device made the evidence, not when; freshness comes only from a nonce the
  verifier chose.

### Rollback and counters

- The counter split is written once, with every word allocated, during OEM provisioning (open:
  [Counter split](#open-questions)). A board without it has no rollback protection, and the caller
  treats every update on it as uncommitted.
- The counter is backed by fuses and is finite: updates are batched and the cap is respected, and past the cap the
  caller fails closed on the `HSM_KEY_STORE_COUNTER` warning rather than carry on unprotected (batching is open:
  [Batching of updates](#open-questions)).
- The enclave counter protects the key store only. Other data, such as the audit trail, is not tied to it; it uses
  OP-TEE storage or RPMB (open: [Rollback protection of other data](#open-questions)).
- Replay protection for requests to the device uses a nonce or a sequence number held in RAM for the session, never a
  persistent counter.

### Key-store copies and recovery

- Until sealing of the key-store blob to this chip is confirmed on the board's firmware, every copy of the blob is
  treated as key material: access-controlled, encrypted at rest, and destroyed on zeroisation.
- A stale key-store blob is never restored. A snapshot, if one is kept, is retaken after each committed update
  (open: [Key-store snapshots](#open-questions)).
- Device identity keys cannot be recovered by design. A lost or replaced board gets new keys and is enrolled again,
  and its old identity is revoked ([device-lifecycle/architecture.md](../device-lifecycle/architecture.md))
  (open: [Replaced boards](#open-questions)).
- A wrapped re-import of a key is allowed only once an import service is confirmed on the i.MX 95 and an off-board
  wrapping key exists under custody. A replacement board is attested before any key is imported into it.
- Zeroisation ends only the board's copy of an importable key; after a tamper event, custody revokes or rotates that
  key as well.
- Data whose loss is not acceptable is never sealed only to a key bound to one device.
- Reprovisioning a board is a wipe, not a migration (open: [Reprovisioning](#open-questions)).

### Randomness

- The board's long-term keys are generated inside the enclave from its own randomness. None is imported from Linux or
  from the SE051. The fTPM's identity keys are not board keys and are generated in OP-TEE (row `ftpm` of
  [SPEC.md](../SPEC.md)).
- Randomness on the Linux side comes only from blocking `getrandom(2)`, never from reading `/dev/hwrng` directly. The
  enclave's TRNG driver is built into the kernel, not loaded as a module (open: [Enclave TRNG driver](#open-questions)).
- While Linux uses the enclave's RNG, OP-TEE keeps its own software generator, and its seeding is confirmed before
  OP-TEE generates any key (open: [OP-TEE's random generator](#open-questions)). **Unconfirmed** today.
- No key operation assumes that the enclave's RNG was started: the boot loader carries on after a failed start, and
  whether the enclave's key generation then waits for the RNG or fails safely is **unconfirmed** until a vendor
  document or a board test shows it. Until then, the RNG's state is checked before the first key is generated, and a
  failed or unknown state is a refusal.

### RPMB

- The RPMB key is written once per eMMC and cannot be undone. It is written only with the owner's approval, and only
  once the device is in its final security state: the platform hook that refuses key programming earlier stays in
  place (open: [RPMB key programming](#open-questions)).
- The hardware unique key the RPMB key derives from must be secret and stable; nothing that feeds the derivation
  changes after the key is written (open: [RPMB key derivation](#open-questions)).
- U-Boot never writes RPMB directly. RPMB is not shared between OP-TEE and any other writer, such as a boot-time
  rollback index, until a shared layout is validated (open: [RPMB writers](#open-questions)).
- No RPMB key is written on a development board.
- RPMB writes have a budget. The eMMC's RPMB write counter is 32 bits; once it is exhausted the device refuses
  every further authenticated write, and nothing in RPMB can be updated again. One update of an RPMB-backed object
  can take several authenticated writes: the data, the file-system metadata and, where it is kept in RPMB, the
  REE file-system root hash.
- The budget counts, over the product's service life, the peak and average rate of RPMB object updates (audit-chain
  head updates, counters, the time floor and any other RPMB object) times the authenticated writes per object
  update, and the total stays well below the counter's limit, with margin. Audit-head updates are therefore bounded
  in rate or batched, never one per audit record at signing rates.
- The authenticated writes per object update on the board's OP-TEE (its write amplification), the audit rate, the
  batch size, the product's service life and the endurance of the board's eMMC for the RPMB area are **unconfirmed**
  (see [Missing](#missing)). Until they are known, whether the counter lasts the product's life is **unconfirmed**.

### Audit trail

- The audit trail is tamper-evident, not tamper-proof. With the logger running on Linux, the only claim is that
  history already committed to an independent verifier cannot be rewritten unnoticed.
- The audit key is used for the audit trail only (open: [Audit key](#open-questions)). The verifier accepts
  its public half only when it is authenticated independently of Linux, by enclave evidence that binds it; until key
  attestation is confirmed, an audit key enrolled from a compromised Linux side belongs to the attacker.
- The enclave counter does not anchor the audit chain unless the chain head is committed atomically with the key-store
  update.
- Each record is written and flushed before the chain head moves. On recovery, before anything is appended,
  the chain is verified from a trusted starting point through the protected head. The trusted starting point is
  the genesis record, or a checkpoint kept in the same rollback-protected store as the head. A checkpoint that Linux
  can write is not a trusted starting point. Every frame up to the head has its tag, sequence number and link to the
  frame before checked. The frame at the head's sequence number must hash to the head's value; matching only the
  last committed record is not enough.
- A structurally incomplete frame at or before the protected head is tampering, and so is a frame that fails its
  tag, a broken link or sequence, a hash that does not match the head, or a log that ends before the head.
- Only a structurally incomplete final frame after the verified committed head may be dropped as a torn append, and
  only if its bytes are shorter than one maximum-size frame; it is logged, not reported as tampering. Every complete
  frame after the head must still pass its tag and chain checks. A tail longer than the configured batch size is
  tampering.
- If the trail cannot be written, the device refuses to sign (open: [Signing without an audit trail](#open-questions)).
- IMA measurement is not attested on this board, and the trail makes no claim from it.

### SE051

- The SE051 never holds a copy or backup of an enclave key.
- It is unused and still has its default SCP03 keys, so it is confirmed disabled and holds no project key (open:
  [Role of the SE051](#open-questions)).
- If it is ever given a role, Linux never holds its SCP03 keys: OP-TEE does, and SCP03 is on before OP-TEE leaves the secure world.
  Rotating the SCP03 keys is a one-time NVM change that needs the owner's approval, and more than one user reaches the part only
  through NXP's middleware (open: [SE051 access and SCP03 keys](#open-questions)).

### Algorithms

- A constant in the library header does not show that the firmware accepts an algorithm. An algorithm counts as
  supported only once it is confirmed on the board's firmware and silicon revision; SM2 and ML-DSA are not assumed
  on revisions up to B0, and the opaque-key signature check is not assumed on A1.
- The device offers no key agreement or KEM until an ML-KEM in the enclave is confirmed (open:
  [Key agreement and KEM](#open-questions)).
- OP-TEE's upstream ECC path works on keys in the clear and does not meet the row.
- Fuse and life-cycle commands of the HSM API belong to the boot-time path; this feature never calls or scripts them.
- No certification claim is made for the device (open: [Certification](#open-questions)).

## Missing

- **The i.MX 95 messaging units to the enclave**: which unit serves which core and world, and how the TRDC gates
  them (IMX95RM §4.2 and the i.MX 95 Security Reference Manual).
- **The i.MX 95 Security Reference Manual**: the enclave's configuration on the i.MX 95, the fuse map behind the
  monotonic counter, and the TrustZone configuration.
- **Facts from the SE051 documentation** (listed in [references/README.md](../references/README.md), not recorded
  here): its key storage, its API, and how it would sit beside the enclave.
- **Facts from the System Manager documentation** (listed in [references/README.md](../references/README.md), not
  recorded here): which resources it grants the Cortex-M7, including any route to the enclave.
- **The RPMB write budget's inputs**: the authenticated writes per object update on the board's OP-TEE, the board's
  eMMC part and its RPMB endurance, the audit rate and batch size, and the product's service life.
- **The number of keys, key types and key store size** the board needs: the cited sections give no figures for the
  board's use.

## Open questions

The owner has not decided these points. Each entry gives what is proposed and what the answer decides. An entry that
says "built" describes what the tree does today, which is not an approval. [owner-questions.md](../owner-questions.md)
holds the questions of every feature, with a recommendation for each
([secure key handling](../owner-questions.md#secure-key-handling)).

- **Counter acknowledgement.** The SPEC row leaves open how the client on the Linux side counts the acknowledgement of
  the monotonic-counter flag ([SPEC.md](../SPEC.md)). Built: the client fails closed. It never takes a bare success code
  as the acknowledgement and reports the update as not rollback-protected ([client.md](client.md#what-is-left-open)).
  That default is settled ([plan 380](../plans/380.md#owner-questions), Q1); the choice after board step B5 is not.
  The answer decides what counts as the acknowledgement, and so when an update can count as rollback-protected.
- **Life-cycle masks.** Proposed: production keys and development keys carry separate life-cycle masks. The answer
  decides whether they do, which life-cycle states each mask allows, and how a production key's mask meets the
  pre-close check of provisioning.
- **Key groups.** Proposed: transient and persistent keys never share a key group, and updates are committed per group.
  The answer decides how keys are placed in groups and what one commit covers.
- **Counter split.** Proposed: every word is allocated when the split is written. That the counter fuses are configured
  once, during provisioning, is in the SPEC row `oem-key-provisioning` and is not open. The answer decides how the
  words are divided, which cannot be changed afterwards.
- **Batching of updates.** Proposed: key-store updates are batched, to spend fewer steps of the finite counter. The
  answer decides whether the caller may group updates. Failing closed past the cap is not open.
- **Rollback protection of other data.** Proposed: data other than the key store, such as the audit trail, uses OP-TEE
  storage or RPMB and not the enclave counter. The answer decides where that data is kept and what protects it from
  rollback.
- **Key-store snapshots.** Proposed: a snapshot, if one is kept, is retaken after each committed update. The answer
  decides whether snapshots are kept at all and when they are retaken. That a stale blob is never restored is not open.
- **Replaced boards.** Proposed: a lost or replaced board gets new keys, is enrolled again, and its old identity is
  revoked. The answer decides how a board is replaced.
- **Reprovisioning.** Proposed: reprovisioning a board wipes it and migrates nothing. The answer decides whether any key
  or state may outlive a reprovisioning.
- **Enclave TRNG driver.** Proposed: the driver is built into the kernel, not loaded as a module. Built:
  `CONFIG_IMX_SEC_ENCLAVE=y` in the image's kernel configuration. The answer decides whether that stays the rule.
- **OP-TEE's random generator.** Proposed: OP-TEE keeps its own software generator while Linux uses the enclave's RNG,
  and its seeding is confirmed before OP-TEE generates a key. The answer decides which generator OP-TEE uses and what
  must be shown before its first key.
- **RPMB key programming.** Proposed: the key is written only once the device is in its final security state, and the
  platform hook that refuses it earlier stays in place. The SPEC row `ftpm` already limits the write to production
  devices, after the OEM close, at the provisioning station. The answer decides whether the key is programmed on
  production devices ([plan 378](../plans/378.md#open-questions)) and whether the hook stays. No write happens without
  the owner's approval, whatever the answer.
- **RPMB key derivation.** Proposed: nothing that feeds the derivation of the RPMB key changes after the key is written.
  The answer decides which later changes to the device and its firmware are ruled out.
- **RPMB writers.** Proposed: U-Boot never writes RPMB directly, and OP-TEE shares RPMB with no other writer until a
  shared layout is validated. The answer decides who may write RPMB, and so where a boot-time rollback index can be
  kept.
- **Audit key.** Proposed: the audit key is used for the audit trail and nothing else. The answer decides whether the
  trail has a key of its own.
- **Signing without an audit trail.** Proposed: the device refuses to sign when the trail cannot be written. The answer
  decides between stopping the signing service and signing without a record.
- **Role of the SE051.** Proposed: it stays unused, is confirmed disabled and holds no project key. The SPEC row leaves
  open whether it holds any key and what its role beside the enclave is. The answer decides both.
- **SE051 access and SCP03 keys.** Proposed, for the case that the SE051 gets a role: the SCP03 keys are rotated once,
  as an NVM change that needs the owner's approval, and more than one user reaches the part only through NXP's
  middleware. The answer decides whether the keys are rotated and how several users share the part.
- **Key agreement and KEM.** Proposed: the device offers neither until an ML-KEM in the enclave is confirmed. The answer
  decides whether the device may offer key agreement or a KEM before that.
- **Certification.** Proposed: no certification claim is made for the device. The answer decides whether one is sought.

## The policy check

`scripts/skh-policy-check.py` states this row as a fail-closed check of a trace of enclave operations, one JSON
object per line (`make skh-policy-check SKH_TRACE=<file>`). It does not talk to an enclave: it decides whether a
recorded run of the caller kept the row. A record fails when:

- it uses an API other than the HSM API (RM00284 Rev. 4.5 §3.45), or an operation other than `key_generate`,
  `key_update`, `key_delete`, `sign`, `data_storage`, `attest` and `pub_key_recovery`;
- it carries a key in the clear, or a key generation does not say that the key was generated in the enclave
  (RM00284 Rev. 4.5 §2.4, §3.2);
- it is an update or deletion with no `claimed` member, or a generation, update or deletion that claims
  `rollback-protected`, and does not show both flags sent and acknowledged, no warning and the counter split configured
  (RM00284 Rev. 4.5 §2.4.2);
- its `claimed` member, the commit state its caller reported, is not `rollback-protected`,
  `committed-not-rollback-protected`, `not-committed` or `outcome-unknown`, or stands on `sign`, `attest` or
  `pub_key_recovery`, which commit nothing;
- it is a `data_storage` record that gives a direction other than `store` or `retrieve`, a store with no claim, or a record
  that claims `rollback-protected`;
- it names key parameters (`key_params`) on an operation other than `key_generate`;
- it reports exit status 4, unsupported key parameters, and also flags sent to the enclave.

The three lesser claims are accepted on a key generation, update or deletion and on a `data_storage` record. When no
other rule fails, the record passes and is reported as `not rollback-protected (reported)`.

`ele_client --trace-fd <fd>`, the caller on the Cortex-A55, records the trace ([client.md](client.md), "The trace"): one line per
run with the operation and the exit status. A command line that does not parse, or a trace descriptor that is not open
for writing, ends the run without a line. A generation or deletion line also carries the flags sent and acknowledged,
the counter warning and split, and `claimed`; a generation line names its key parameters. The key identifier is on every
key operation that has one: an attestation has none, and neither has a generation that returned no key. No line carries
the nonce, a message, a signature or an attestation challenge. `ele_client put` and `get` record
`data_storage` lines, with the direction (`store` or `retrieve`) and the data identifier, and a `put` carries its claim.
Stored data is never rollback-protected (RM00284 Rev. 4.5 §3.8), so the check fails a `data_storage` record that claims
`rollback-protected`, and a `put` reports the object as stored and not rollback-protected, and succeeds.

`test/skh_policy_check_test.sh` holds one vector per rule, and `make integration-test-secure-key-handling` drives the
check through make end to end. What the trace cannot show, that the enclave on the board behaves as RM00284 Rev. 4.5 says, is
unconfirmed until the caller runs on the board.

The same two-flag rule applies to the restatements in [secure-world/architecture.md](../secure-world/architecture.md)
and [oem-key-provisioning/architecture.md](../oem-key-provisioning/architecture.md).

## The caller and the SE051

- The Cortex-A55 Linux side calls the HSM API. The Cortex-M7 does not.
- The SE051 holds no key and has no role beside the enclave. It stays unused, and is held disabled if UM12527 §2.5
  shows J4 can do that without rework (open: [Role of the SE051](#open-questions)).

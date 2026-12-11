# oem-key-provisioning — architecture

> **Status: NORMATIVE** · Scope: trusted-imx95 `oem-key-provisioning` · Last verified: 2026-12-01
> The detail of the `oem-key-provisioning` row of [SPEC.md](../SPEC.md). Conflicts with SPEC.md are defects in this file.

Every statement below cites a document and section listed in [references/README.md](../references/README.md).
A fact the documents do not give is under [Missing](#missing); a choice the owner has not made is under
[Open questions](#open-questions). No key, fuse address or fuse value appears here.

This row is blocked on the owner's approval ([SPEC.md](../SPEC.md), `oem-key-provisioning` row). This file is
documentation only: it describes the flow and runs nothing against a device.

## Problem

The board's OEM keys must be provisioned into the EdgeLock secure enclave through the vendor's flow, so that they
are generated or held in the enclave's key store and never leave it in the clear ([SPEC.md](../SPEC.md),
`oem-key-provisioning` and `secure-key-handling` rows; RM00284 §2.4, §3.2). The flow follows AN14861, NXP's
application note on secure OEM key provisioning with the EdgeLock secure enclave, which is written for the RT1180
([references/README.md](../references/README.md), NXP documents table; AN14861 §2). This file states the design of
the provisioning flow, the life-cycle close and the monotonic counter fuses, and names what the cited documents do
not give for the i.MX 95.

## Provisioning flow

The flow has two steps, in this order ([SPEC.md](../SPEC.md), `oem-key-provisioning` row):

1. **Key exchange.** The enclave and the provisioning side agree a key with which the OEM key is wrapped
   (AN14861 §2, §5.2; RM00284 §3.20).
2. **Import of the wrapped key.** The OEM key, wrapped under the exchanged key, is imported into the enclave's
   key store (AN14861 §5.3; RM00284 §3.2.6.3).

- The imported key lands in the enclave's key store, which the `secure-key-handling` row describes (RM00284 §2.4,
  §3.2). A key store update counts only after an operation with the strict-operation flag is acknowledged
  (RM00284 §2.4.2). The acknowledgement alone does not show that the monotonic counter advanced, so provisioning
  treats every counter warning as a failure and confirms that the counter split is configured and that the enclave
  acknowledged both the strict-operation flag and the monotonic-counter flag for the same import before it treats
  an import as committed
  ([secure-key-handling/architecture.md](../secure-key-handling/architecture.md#key-store-rollback-protection)).
- The message formats, key types, algorithms and the wrapping scheme of each step are defined in AN14861 §5.2,
  §5.3 and RM00284 §3.20, §3.2.6.3; this file restates none of them.
- The station tooling is NXP's Secure Provisioning SDK (SPSDK) ([references/README.md](../references/README.md),
  "Vendor SDKs and documentation online"; see [Station tooling](#station-tooling)).

## Life-cycle close

- The device's life cycle moves from OEM open to OEM closed through the enclave (RM00284 §3.23).
- **Irreversible. Needs the owner's explicit approval before it is run on any device.** Closing the life cycle is a
  one-way step; this project treats it as irreversible.
- **Station only (the owner's decision):** the life cycle is closed only at the provisioning station, never on a development board.
  Provisioning runs at that station. RPMB key programming for the [ftpm](../ftpm/README.md) row follows OEM close
  at that station; it is the owner's decision alone and nothing in this repository performs it.
  No script and no build target closes the life cycle; `test/no_lifecycle_close_test.sh` fails the build if a
  script, make target or workflow in this repository runs a life-cycle change or a fuse write.
- What closing the life cycle enforces on the i.MX 95, at boot and in the enclave, is cited at IMX95RM §16.2.2 and
  IMX95RM §13.17 and is in the i.MX 95 Security Reference Manual (see [Missing](#missing)). The boot-side effect on
  container verification is the `boot-container` row's concern ([SPEC.md](../SPEC.md)).

## Monotonic counter fuses

- The enclave's monotonic counter fuses are configured once (RM00284 §3.24).
- **Irreversible. Needs the owner's explicit approval before it is run on any device.** Configuring them is a fuse
  write (RM00284 §3.24).
- The anti-rollback floor of the `boot-container` row follows this counter (RM00284 §3.24; [SPEC.md](../SPEC.md),
  `boot-container` row; IMX95RM §13.12.2). This file names no fuse word or layout for the counter (see
  [Missing](#missing)).

## Host-side SRK hash check

A host-side check compares the SRK table hash of a public SRK set with an expected value; it programs nothing
([srk-hash-check.md](srk-hash-check.md), provisional). Programming the hash is the owner's decision alone. The write
needs the owner's recorded approval; on a development board it is accepted (owner decision 1873, queue item 456: every
recommendation of the board-row plans accepted as written; plan 381, question 3): no. At the station only, after B1,
plan 381's read-only read of the silicon revision, gives the revision and with it the hash width.

A host-side test builds and verifies a key-exchange signed message on a test SRK set; it sends nothing to a device
([key-exchange-msg.md](key-exchange-msg.md); wrapped-key blob format on test keys: [key-import-tlv.md](key-import-tlv.md), provisional).
A host-side test runs the chain from key exchange to import against a host-only enclave double on test keys
([key-chain.md](key-chain.md), provisional); it proves nothing about a device.

A host-side checker reads one station record file and refuses a missing field or a secret
([record-format.md](record-format.md), proposed, pending owner approval); it touches no device.

## Host-side policy check of a provisioning run

`scripts/okp-policy-check.py` is a host-side test and audit tool for provisioning traces. It is not part of the
provisioning interface: nothing in the provisioning flow calls it. It is the row's accepted audit tool (see
[Open questions](#open-questions), plan 381, question 1). It reads one
JSONL trace of one provisioning run, one JSON record per step in the order the steps ran, named by `OKP_TRACE`
(`make okp-policy-check OKP_TRACE=<file.jsonl>`) or passed as the script's argument. It performs no device step: it
talks to no enclave, writes no fuse and closes no life cycle. It decides, failing closed, whether a recorded run
kept this row, and refuses (exit 1) when it did not; a trace it cannot read or parse stops it with exit 2:

- every device step (`key_exchange`, `key_import`, `counter_fuse_config`, `lifecycle_close`) carries `warnings`,
  the list of warnings the enclave returned with it, and the list must be empty: the enclave can accept a step and
  answer it with only a warning (the counter warnings above; an exchange accepted with a signature warning in OEM
  open), so a step that
  returned a warning is a failed step, and an absent, null or non-list `warnings`, or a list holding a non-string,
  gives no proof the enclave returned none and fails too; `counter_fuse_evidence` is a read-only record and
  carries none;
- a `key_import` counts only after a `key_exchange` that succeeded earlier in the same run, with `"status": "ok"`
  and no warning, the vendor's order (AN14861 §2, §5.2, §5.3; RM00284 §3.20, §3.2.6.3), and only of a wrapped key;
- the import is committed only with the outcome `"status": "ok"` (an absent, null, error or other status is not
  committed) and when the enclave acknowledged both the strict-operation flag and the
  monotonic-counter flag, returned no warning and the counter split is configured (RM00284 §2.4.2; owner
  decision 241); the
  `warnings` field must be present and a list (empty means none), so an absent, null or non-list `warnings` is
  not committed;
- `counter_fuse_config` (RM00284 §3.24) and `lifecycle_close` from OEM open to OEM closed through the enclave
  (RM00284 §3.23) each carry a recorded owner approval and run at most once (the approval reference is the trace
  field `owner_approval`), and complete the run only with the outcome `"status": "ok"` and no warning (an absent,
  null, error, unknown or non-string status, or a warning, fails and completes nothing); a fuse write is accepted
  only when
  `already_configured` is present and the JSON boolean false, so fuses already configured, or a prior state that
  is absent, null or not a boolean, are not written;
- a `counter_fuse_evidence` record (`configured: true` and a non-empty `evidence` reference) is read-only and
  shows fuses configured before the run; it is refused after a fuse write in the same run;
- the run must be complete: at the end of the trace the check requires a committed import, the counter fuses
  configured (written in the run, or shown by `counter_fuse_evidence`) and the life-cycle close, so a trace that
  stops after the key exchange fails;
- a `pre_close_gate` record is the read-only station record of the
  [pre-close gate](#pre-close-gate-and-the-close): it needs no owner approval and changes no fuse, and it passes
  only with `"status": "ok"`, a non-empty `boot` naming the boot it ran on, a non-empty `device_uid` naming the
  device, `boot_image_digest` holding the digest value of the loaded boot image (lowercase hex, 64 or 128
  characters, as in [record-format.md](record-format.md#boot-image-digest)), and `items` holding exactly the seven
  items of that list, in its order, each `"pass"`: `lifecycle_oem_open` (1), `srk_hash_range` (2),
  `zero_enclave_events` (3), `keys_persist` (4), `counter_agrees` (5), `fuse_decisions` (6) and
  `boot_image_digest` (7); a missing, extra or other item fails and is named. The `lifecycle_close` must carry
  its `boot`, `device_uid` and `boot_image_digest`, and the record right before it must be a passing gate with the
  same three, with nothing in between; a field that is missing or differs fails and is named.
  A failed gate stops the close; it is not a fault of the run by itself when a later gate passes on a fresh boot
  (a boot that failed no gate), and the close then follows that gate;
- no record carries a key in the clear, and a step the flow does not have fails.

The relative order of the fuse write, the import and the close is not checked: the row's citations do not give it
(see [Missing](#missing)). `make integration-test-oem-key-provisioning` drives the check through make on runs that
keep and break the row.

## Order of the steps

The steps that cannot be undone are marked; each needs the owner's explicit approval. The row is blocked on that
approval ([SPEC.md](../SPEC.md), `oem-key-provisioning` row; RM00284 §3.23, §3.24).

| Step | Source | Reversible | Where it runs |
|---|---|---|---|
| Key exchange with the enclave | AN14861 §2, §5.2; RM00284 §3.20 | Not given (see [Missing](#missing)) | Provisioning station only; the repository holds a host-side exercise on test keys only ([key-exchange-msg.md](key-exchange-msg.md)) |
| Import of the wrapped OEM key into the key store | AN14861 §5.3; RM00284 §3.2.6.3 | Not given (see [Missing](#missing)) | Provisioning station only; the repository holds a host-side exercise on test keys only ([key-import-tlv.md](key-import-tlv.md)) |
| Configure the monotonic counter fuses | RM00284 §3.24 | No: fuse write, owner's explicit approval | Provisioning station only; never on a development board; nothing in this repository runs it ([no_lifecycle_close_test.sh](../../test/no_lifecycle_close_test.sh)) |
| Move the life cycle from OEM open to OEM closed | RM00284 §3.23 | No: life-cycle close, owner's explicit approval | Provisioning station only; never on a development board; nothing in this repository runs it ([no_lifecycle_close_test.sh](../../test/no_lifecycle_close_test.sh)) |

The order of the last two steps relative to each other, and relative to the key import, is not given by the
SPEC row's citations (see [Missing](#missing)); the table lists them in the SPEC row's order, not as a decision.
The station order is accepted (owner decision 1873, queue item 456: every recommendation of the board-row plans
accepted as written; plan 381, questions 4 to 6): the import runs before the close, in OEM open, with every warning a
failure; the counter fuse configuration runs at the station only, once, with the owner's approval recorded in the
trace as `okp-policy-check` requires, never on a development board; and the close runs in the same session as the
import, as the last step, after a read-only pre-close gate on the same boot
([Pre-close gate and the close](#pre-close-gate-and-the-close)). These answers fix no place of the counter fuse
configuration relative to the import. The order is to be revisited when the i.MX 95 Security Reference Manual is
held; until then `okp-policy-check` keeps not checking the order.

## Station safety rules

These rules bind any future provisioning station. They are this project's design constraints, not vendor statements.
This repository scripts none of the steps they guard.

### Key custody at the station

- Production import has two prerequisites. First, the wrap runs inside HSM or go-xkms custody. Second, the HSM side
  authenticates the enclave's key-agreement public key independently of the station. Until both are confirmed,
  there is no production import path ([key-import-tlv.md](key-import-tlv.md#production-prerequisites)).
- The station never holds an OEM private key, an SRK private key or a key-wrapping key in the clear. It never stores
  a PKCS#11 PIN or token for the signing HSM on disk. Its credential to go-xkms is short-lived and scoped to the wrap
  operation; it is not a key.
- The station may hold public material: the SRK table and its hash, the enclave's public key-exchange output, and
  certificates. It relays the enclave's key-agreement public key but is not trusted for it.

### Wrapped blob custody

Whether a wrapped blob is bound to one device is **unconfirmed** for the i.MX 95. In the flow of AN14861 §5.2 and
§5.3 the wrapping keys are shared by every device with the same SRK hash, and no held document shows a separately
authenticated device identifier in the import blob. Until device binding is confirmed from vendor documents, the
station treats every wrapped blob as a **possibly reusable provisioning credential**, not as harmless ciphertext:

- only the provisioning account can read a blob;
- a blob is kept only for the wrap-to-import window of the one device it was made for. It is then deleted, along
  with every temporary file and every other copy;
- a blob goes to no destination other than that device;
- the station record keeps a hash of each blob, never the blob ([record-format.md](record-format.md)).

This custody does not rely on a blob being useless on another device.

### The station record

- The station signs each provisioning record with a station key held in an HSM. This signature is the minimum
  protection of a record. It covers the whole record: the station identity, the operator role, the outcome, the
  step times and every other field, not only any device evidence the record carries. A record without a valid
  station signature is not a provisioning record.
- The envelope format of the signature is go-trusted-platform's choice ([record-format.md](record-format.md)).
- The station signature shows which station wrote a record, not that no record was withheld. Device-signed
  evidence, a trusted time-stamp and an append-only log can be added on top of it; none of them replaces it.

### Fuse writes and the SRK hash

- Every fuse write needs the owner's explicit, recorded approval and runs only at the provisioning station. This covers the SRK
  hash, any post-quantum SRK hash, debug, boot configuration, lock fields, the monotonic counter and firmware
  version commits. So does every life-cycle move, to OEM closed or to OEM locked; OEM locked is not planned (proposed, pending owner question 82). The
  station treats every fuse as one-time programmable: it writes an ECC-protected fuse word in one operation and
  never again, and only a redundant word may take several writes (IMX95RM §5.1.1, §5.3). The station knows which kind
  each word it writes is before the write, and a retry or recovery never writes an ECC-protected word a second time.
- Before any SRK hash write, the station identifies the silicon revision, and with it the hash width and the full
  word range; the width differs between silicon revisions. If the revision cannot be identified,
  it stops.
- The development board's silicon revision was read once, read-only, from its running stock Linux: the kernel's SoC
  bus (`/sys/devices/soc0`) reports i.MX95 revision 2.0, which is `B0` in the spelling of
  [record-format.md](record-format.md) (the bus reports major.minor: `A0` is 1.0, `A1` is 1.1, `B0` is 2.0), so the
  board takes the 512-bit SRK hash; the station still identifies the revision itself on every device before any SRK
  hash write, and the board's life cycle and the enclave's stored events are not read yet (they need the boot loader's
  prompt; the stock kernel logs no enclave firmware version).
- It writes only when the life cycle reads OEM open and every word in the range reads either zero or its expected
  value. Any other value makes the part an engineering sample: it is physically marked as one and never closed
  (proposed, pending owner question 97).
- The expected hash is computed from the SRK table in the signed image to be shipped. It is compared with a second
  computation made independently from the SRK public keys ([srk-hash-check.md](srk-hash-check.md)), and with the
  words to be written, in the order the device reads them.
- Only freshly loaded values count. After a write the station power-cycles the board and reads back the whole range,
  never a part of it: on a revision with the wider hash, a check over half the words passes on half a hash.
- The station holds the board on a power supply it controls through the SRK hash writes and the life-cycle close.
  This is because what an interruption of either step leaves is not given by any held document.

### Key import

- A missing acknowledgement of a strict operation is an **indeterminate update**. The enclave may already have
  written the key store, spent a counter fuse, or both. The station does not retry blindly. After a reset, it first
  checks whether the key store opens, whether the key is present with its expected attributes, and the counter
  state; only then may it retry. Every retry can spend one-time counter fuses.
- Every enclave warning on an import is a failure. This includes a failed signed-message check, which the enclave
  may report only as a warning while the life cycle is OEM open.
- When the monotonic counter is used up, the station stops provisioning that device. It does not accept key store
  updates that are no longer rollback-protected.
- Each imported key's life-cycle attribute must allow use in OEM closed. Before the close, the gate checks that each
  key persists with its expected attributes, which needs no operation with the key. Whether each key must also answer
  a test operation before the close (a mask that allows OEM open) or after it, before the device is accepted, is open,
  owner question 303 in [owner-questions.md](../owner-questions.md).

### Pre-close gate and the close

- The gate runs after the last reset or power cycle that provisioning needs. No fuse write, import or other image
  boot may come after that reset. The station boots the signed image to be shipped and re-checks, read-only and
  from freshly loaded values, that:

  1. the life cycle reads OEM open;
  2. the whole SRK hash range matches the expected hash;
  3. the boot reports zero enclave events;
  4. each imported key persists with its expected attributes;
  5. the counter state agrees with the key store;
  6. the one-time fuse decisions are made, and every fuse already written agrees with them (the fuse questions in
     [owner-questions.md](../owner-questions.md) stay open until the owner decides them);
  7. the digest of the boot image this boot loaded is recorded in the device's record (the required
     `boot_image_digest` field), and it equals the release's expected digest of the signed image to be shipped;
     [record-format.md](record-format.md#boot-image-digest) defines where each digest and the comparison are written.
     The gate's trace record carries that digest value and the device's `device_uid`, and the close must name the
     same two, so a gate record from another image or another board does not admit the close.

  Each result goes into the station record.
- Any failure, reset or power event stops the close, and the gate runs again from a fresh boot. The close runs only
  in the same boot as a passing gate, with nothing in between.
- After any negative test, for example a downgrade test after a version commit, no irreversible step follows until
  the release image is selected again on every boot slot and a boot with zero enclave events is checked.
- After the close, the station power-cycles the board, reads OEM closed and requires zero enclave events on the
  signed image. Then, before it accepts the device or takes any further irreversible step, it checks, in this order:

  1. an unsigned image is refused;
  2. if a version floor was committed before the close, an OEM container below that floor is refused;
  3. the release image is restored on every boot slot and boots with zero enclave events.

  A failure of any of these checks stops the station, and the device is not accepted.

## Station tooling

The station uses NXP's SPSDK, pinned at 3.14.1 in `scripts/ahab/requirements.txt`, together with `libuuu` 1.5.243
from the same hashed lock file. `test/okp_spsdk_lock_test.sh` keeps this section and the lock file in agreement.
The tools are installed with hash checking required. A hash mismatch stops the step, and so does a step that needs
a tool whose location variable is unset.

## Boundaries

- This row covers the enclave side of OEM key provisioning on this device. Holding signing keys is go-xkms's
  custody and is out of scope ([SPEC.md](../SPEC.md), Boundaries and Features).
- Device enrollment, the device registry and attestation verification belong to go-trusted-platform and go-xkms
  ([SPEC.md](../SPEC.md), Boundaries); the device side of attestation is the `device-lifecycle` row.
- The use of the provisioned keys by the HSM API (signing, data storage, attestation) is the
  `secure-key-handling` row (RM00284 §3.4, §3.8, §3.12).
- The NXP SE051 secure element on the board is not part of this flow; its role is an open question under the
  `secure-key-handling` row ([SPEC.md](../SPEC.md)).
- The CompuLab UCM-iMX95 material is reference only and is not cited for this device
  ([references/README.md](../references/README.md), "The device").

## Missing

- The security fuse words, such as where the monotonic counter fuses sit, and what the OEM closed life cycle
  enforces on the i.MX 95: the i.MX 95 Security Reference Manual, which this file does not cite.
- The life-cycle states beyond OEM open and OEM closed ([references/README.md](../references/README.md),
  "Still missing").
- How far AN14861's RT1180 flow carries over unchanged to the i.MX 95 enclave: no cited document states the
  i.MX 95 differences.
- Whether the key exchange and the key import can be repeated or undone, and in which order the fuse write, the
  key import and the life-cycle close must run: no held document gives it, and the i.MX 95 Security Reference
  Manual is not held. The accepted station order stands beside this gap (owner decision 1873, queue item 456: every
  recommendation of the board-row plans accepted as written; plan 381, question 6): the import before the close, in
  OEM open, with every warning a failure, to be revisited when that manual is held
  ([Order of the steps](#order-of-the-steps)).

## Open questions

- Answered by the owner, 2026-11-23: provisioning at the station uses SPSDK, pinned at 3.14.0 in `scripts/ahab/requirements.txt`. The 3.13.0 floor and the uuu/`libuuu` sub-choice are proposed, pending owner approval.
- Answered by the owner: `make okp-policy-check` as the row's audit tool is accepted (owner decision 1873, queue
  item 456: every recommendation of the board-row plans accepted as written; plan 381, question 1): yes, once slice 2
  is on main. Slice 2 is on main, so it is the row's accepted audit tool
  ([Host-side policy check of a provisioning run](#host-side-policy-check-of-a-provisioning-run)).
- Answered by the owner: on whether a development board may run a volatile key exchange and import on throwaway keys
  (B3 of plan 381), the answer is accepted (owner decision 1873, queue item 456: every recommendation of the
  board-row plans accepted as written; plan 381, question 2): not yet. Yes only after a reader who holds RM00284
  Rev. 4.5 confirms from §3.20, §3.2.6.3 and §2.4.2 that such a run writes neither the key store's non-volatile
  storage nor a counter bit, and that it does not need the SRK hash fused.
- Answered by the owner: SRK hash fuses on a development board, accepted (owner decision 1873, queue item 456: every
  recommendation of the board-row plans accepted as written; plan 381, question 3): no. At the station only, after B1,
  plan 381's read-only read of the silicon revision, gives the revision and with it the hash width; the write needs
  the owner's recorded approval.
- Answered by the owner: the counter fuse configuration, accepted (owner decision 1873, queue item 456: every
  recommendation of the board-row plans accepted as written; plan 381, question 4): at the station only, once, with
  the owner's approval recorded in the trace as `okp-policy-check` requires; never on a development board.
- Answered by the owner: the life-cycle close, accepted (owner decision 1873, queue item 456: every recommendation of
  the board-row plans accepted as written; plan 381, question 5): the same session as the import, as the last step,
  after a read-only pre-close gate on the same boot.
- Answered by the owner: the import before or after the close, accepted (owner decision 1873, queue item 456: every
  recommendation of the board-row plans accepted as written; plan 381, question 6): before, in OEM open, with every
  warning a failure. To be revisited when the i.MX 95 Security Reference Manual is held; until then
  `okp-policy-check` keeps not checking the order.
- Answered by the owner: RPMB key programming and eMMC boot-partition writes, accepted (owner decision 1873, queue
  item 456: every recommendation of the board-row plans accepted as written; plan 381, question 7): RPMB key
  programming stays where the SPEC row puts it, after the close at the station, never on a development board. No
  step of this row writes the boot partitions.
- Answered by the owner: whether a passed pre-close gate is a record the audit requires before the close, accepted
  (owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as written; plan 381,
  question 8): yes, after the owner adopts or amends the checklist of key-ceremony-survey.md §6. The owner adopted
  that checklist (owner decision 1881, queue item IM-2), so the answer is yes: the station runs the
  [pre-close gate](#pre-close-gate-and-the-close), and the policy check requires a passing gate record right before
  the close ([Host-side policy check of a provisioning run](#host-side-policy-check-of-a-provisioning-run)).
- Which side calls the enclave's HSM API, the Cortex-A55 Linux side or the Cortex-M7: the owner's, under `secure-key-handling` ([SPEC.md](../SPEC.md)).
- Which life-cycle attribute an imported production key carries. One that also allows OEM open lets the key answer the
  pre-close check, but leaves it usable on a part that is still open; one that allows only OEM closed keeps it unusable
  there, and the pre-close check then cannot exercise it.
- Who is present at a ceremony that uses the SRK keys or the import master key: one operator, or two people under dual
  control with a witness who signs the log.

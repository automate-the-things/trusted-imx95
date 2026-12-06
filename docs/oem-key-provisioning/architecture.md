# oem-key-provisioning — architecture

> **Status: NORMATIVE** · Scope: trusted-imx95 `oem-key-provisioning` · Last verified: 2026-11-24
> The detail of the `oem-key-provisioning` row of [SPEC.md](../SPEC.md). Conflicts with SPEC.md are defects in this file.

Every statement below cites a document and section listed in [references/README.md](../references/README.md).
A fact the documents do not give is under [Missing](#missing); a choice the owner has not made is under
[Open questions](#open-questions). No key, fuse address or fuse value appears here.

This row is blocked on the owner's approval ([SPEC.md](../SPEC.md), `oem-key-provisioning` row). This file is
documentation only: it describes the flow and runs nothing against a device.

## Problem

The board's OEM keys must be provisioned into the EdgeLock secure enclave through the vendor's flow, so that they
are generated or held in the enclave's key store and never leave it in the clear ([SPEC.md](../SPEC.md),
`oem-key-provisioning` and `secure-key-handling` rows; RM00284 §2.4, §3.2). AN14861 is NXP's application note on
secure OEM key provisioning with the EdgeLock secure enclave; it is written for the RT1180, and the enclave flow is
the same family ([references/README.md](../references/README.md), NXP documents table; AN14861 §2). This file
states what the cited sections give for the provisioning flow, the life-cycle close and the monotonic counter
fuses, and names what they do not give for the i.MX 95.

## Provisioning flow

The vendor's flow has two steps, in this order ([SPEC.md](../SPEC.md), `oem-key-provisioning` row):

1. **Key exchange.** The enclave and the provisioning side agree a key with which the OEM key is wrapped
   (AN14861 §2, §5.2; RM00284 §3.20).
2. **Import of the wrapped key.** The OEM key, wrapped under the exchanged key, is imported into the enclave's
   key store (AN14861 §5.3; RM00284 §3.2.6.3).

- The imported key lands in the enclave's key store, which the `secure-key-handling` row describes (RM00284 §2.4,
  §3.2). A key store update counts only after an operation with the strict-operation flag is acknowledged
  (RM00284 §2.4.2). The acknowledgement alone does not show that the monotonic counter advanced: past the store's
  update cap, or with no counter split written, the enclave accepts updates with only a warning and no rollback
  protection. Provisioning must treat every counter warning as a failure and confirm that the counter split is
  configured and that the enclave acknowledged both the strict-operation flag and the monotonic-counter flag for the same import before it treats an import as committed
  ([secure-key-handling/architecture.md](../secure-key-handling/architecture.md#key-store-rollback-protection)).
- The message formats, key types, algorithms and the wrapping scheme of each step are in AN14861 §5.2, §5.3 and
  RM00284 §3.20, §3.2.6.3; this digest was written without read access to them and restates none (see
  [Missing](#missing)).
- The enclave tooling the vendor publishes for provisioning is NXP's Secure Provisioning SDK (SPSDK)
  ([references/README.md](../references/README.md), "Vendor SDKs and documentation online"). Whether the flow uses
  it is not decided here (see [Open questions](#open-questions)).

## Life-cycle close

- The device's life cycle moves from OEM open to OEM closed through the enclave (RM00284 §3.23).
- **Irreversible. Needs the owner's explicit approval before it is run on any device.** Closing the life cycle is a
  one-way step; this project treats it as irreversible.
- **Owner ruling 1234:** the life cycle is closed only at the provisioning station, never on a development board.
  Provisioning runs at that station. RPMB key programming for the [ftpm](../ftpm/README.md) row follows OEM close
  at that station; it is the owner's decision alone and nothing in this repository performs it.
  No lane and no build target closes the life cycle; `test/no_lifecycle_close_test.sh` fails the build if a script,
  make target or workflow in this repository runs a life-cycle change or a fuse write.
- What closing the life cycle enforces on the i.MX 95: IMX95RM Rev. 7 gives only an outline. The enclave owns the
  life cycle and it only moves forward; in OEM open the ROM authenticates but ignores failures, and checks tighten
  from OEM closed (IMX95RM Rev. 7 §16.2.2, p. 360; §13.17, p. 334). The per-state rules, at boot and in the enclave,
  need the i.MX 95 Security Reference Manual, which is not yet available (see [Missing](#missing)). The boot-side effect on container
  verification is the `boot-container` row's concern ([SPEC.md](../SPEC.md)).

## Monotonic counter fuses

- The enclave's monotonic counter fuses are configured once (RM00284 §3.24).
- **Irreversible. Needs the owner's explicit approval before it is run on any device.** Configuring them is a fuse
  write (RM00284 §3.24).
- The anti-rollback floor of the `boot-container` row follows this counter (RM00284 §3.24; [SPEC.md](../SPEC.md),
  `boot-container` row). The SoC offers 16 monotonic fuse bits for firmware versions (IMX95RM Rev. 7 §13.12.2,
  p. 303), and an HSM API splits the monotonic-counter fuse words among users (RM00284 Rev. 4.5 §3.24,
  pp. 102-103). Which fuse words hold the counter, and their layout, need the i.MX 95 Security Reference Manual,
  which is not yet available (see [Missing](#missing)).

## Host-side SRK hash check

A host-side check compares the SRK table hash of a public SRK set with an expected value; it programs nothing
([srk-hash-check.md](srk-hash-check.md), provisional). Programming the hash is the owner's decision alone.

A host-side test builds and verifies a key-exchange signed message on a test SRK set; it sends nothing to a device
([key-exchange-msg.md](key-exchange-msg.md); wrapped-key blob format on test keys: [key-import-tlv.md](key-import-tlv.md), provisional).
A host-side test runs the chain from key exchange to import against a host-only enclave double on test keys
([key-chain.md](key-chain.md), provisional); it proves nothing about a device.

A host-side checker reads one station record file and refuses a missing field or a secret
([record-format.md](record-format.md), proposed, pending owner approval); it touches no device.

## Host-side policy check of a provisioning run

`scripts/okp-policy-check.py` is a host-side test and audit tool for provisioning traces. It is not part of the
provisioning interface: nothing in the provisioning flow calls it, and the SPEC row does not name it. It reads one
JSONL trace of one provisioning run, one JSON record per step in the order the steps ran, named by `OKP_TRACE`
(`make okp-policy-check OKP_TRACE=<file.jsonl>`) or passed as the script's argument. It performs no device step: it
talks to no enclave, writes no fuse and closes no life cycle. It decides, failing closed, whether a recorded run
kept this row, and refuses (exit 1) when it did not; a trace it cannot read or parse stops it with exit 2:

- every device step (`key_exchange`, `key_import`, `counter_fuse_config`, `lifecycle_close`) carries `warnings`,
  the list of warnings the enclave returned with it, and the list must be empty: the enclave can accept a step and
  answer it with only a warning (the counter warnings above; an exchange accepted with a signature warning in OEM
  open, [provisioning-failure-survey.md](provisioning-failure-survey.md) §3.2, §5 step 5), so a step that
  returned a warning is a failed step, and an absent, null or non-list `warnings`, or a list holding a non-string,
  gives no proof the enclave returned none and fails too; `counter_fuse_evidence` is a read-only record and
  carries none;
- a `key_import` counts only after a `key_exchange` that succeeded earlier in the same run, with `"status": "ok"`
  and no warning, the vendor's order (AN14861 §2, §5.2, §5.3; RM00284 §3.20, §3.2.6.3), and only of a wrapped key;
- the import is committed only with the outcome `"status": "ok"` (an absent, null, error or other status is not
  committed) and when the enclave acknowledged both the strict-operation flag and the
  monotonic-counter flag, returned no warning and the counter split is configured (RM00284 §2.4.2; owner
  decision 241); the `warnings` field must be present and a list (empty means none), so an absent, null or
  non-list `warnings` is not committed;
- `counter_fuse_config` (RM00284 §3.24) and `lifecycle_close` from OEM open to OEM closed through the enclave
  (RM00284 §3.23) each carry a recorded owner approval and run at most once, and complete the run only with the outcome
  `"status": "ok"` and no warning (an absent, null, error, unknown or non-string status, or a warning, fails and
  completes nothing); a fuse write is accepted only when
  `already_configured` is present and the JSON boolean false, so fuses already configured, or a prior state that
  is absent, null or not a boolean, are not written;
- a `counter_fuse_evidence` record (`configured: true` and a non-empty `evidence` reference) is read-only and
  shows fuses configured before the run; it is refused after a fuse write in the same run;
- the run must be complete: at the end of the trace the check requires a committed import, the counter fuses
  configured (written in the run, or shown by `counter_fuse_evidence`) and the life-cycle close, so a trace that
  stops after the key exchange fails;
- no record carries a key in the clear, and a step the flow does not have fails.

The relative order of the fuse write, the import and the close is not checked: the row's citations do not give it
(see [Missing](#missing)). `make integration-test-oem-key-provisioning` drives the check through make on runs that
keep and break the row.

## Order of the steps

The steps that cannot be undone are marked; each needs the owner's explicit approval. The row is blocked on that
approval ([SPEC.md](../SPEC.md), `oem-key-provisioning` row; RM00284 §3.23, §3.24).

| Step | Source | Reversible | Where it runs |
|---|---|---|---|
| Key exchange with the enclave | AN14861 §2, §5.2; RM00284 §3.20 | Not given (see [Missing](#missing)) | Provisioning station only (ruling 1234); the repository holds a host-side exercise on test keys only ([key-exchange-msg.md](key-exchange-msg.md)) |
| Import of the wrapped OEM key into the key store | AN14861 §5.3; RM00284 §3.2.6.3 | Not given (see [Missing](#missing)) | Provisioning station only (ruling 1234); the repository holds a host-side exercise on test keys only ([key-import-tlv.md](key-import-tlv.md)) |
| Configure the monotonic counter fuses | RM00284 §3.24 | No: fuse write, owner's explicit approval | Provisioning station only (ruling 1234); never on a development board; nothing in this repository runs it ([no_lifecycle_close_test.sh](../../test/no_lifecycle_close_test.sh)) |
| Move the life cycle from OEM open to OEM closed | RM00284 §3.23 | No: life-cycle close, owner's explicit approval | Provisioning station only (ruling 1234); never on a development board; nothing in this repository runs it ([no_lifecycle_close_test.sh](../../test/no_lifecycle_close_test.sh)) |

The order of the last two steps relative to each other, and relative to the key import, is not given by the
SPEC row's citations (see [Missing](#missing)); the table lists them in the SPEC row's order, not as a decision.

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

- The i.MX 95 Applications Processor Reference Manual (IMX95RM) is now held as Rev. 7
  ([references/README.md](../references/README.md)). It gives the fuse lock and ECC rules but not the security fuse
  words, such as where the monotonic counter fuses sit; those need the Security Reference Manual.
- The i.MX 95 Security Reference Manual, not yet available: the security fuse words, what the OEM closed life cycle enforces on the i.MX 95, and the
  life-cycle states beyond OEM open and OEM closed ([references/README.md](../references/README.md),
  "Still missing").
- How far AN14861's RT1180 flow carries over unchanged to the i.MX 95 enclave: AN14861 is written for the RT1180,
  and no cited document states the i.MX 95 differences.
- Whether the key exchange and the key import can be repeated or undone, and in which order the fuse write, the
  key import and the life-cycle close must run.
- What AN14861 §2, §5.2, §5.3 and RM00284 §3.20, §3.2.6.3, §3.23, §3.24 give beyond the facts above (message
  formats, key types, algorithms, wrapping scheme, preconditions, error returns): this digest was written from
  the citations already in [SPEC.md](../SPEC.md) and [references/README.md](../references/README.md), without
  read access to the private vendor context repository. A reader with access deepens each section from those
  documents, citing the section.

## Open questions

- Answered by the owner, 2026-11-23: provisioning at the station uses SPSDK, pinned at 3.14.0 in
  `scripts/ahab/requirements.txt`. The 3.13.0 floor and the uuu/`libuuu` sub-choice are proposed, pending owner
  approval ([provisioning-host-survey.md](provisioning-host-survey.md) §8, Q1 and Q7).
- Which side calls the enclave's HSM API, the Cortex-A55 Linux side or the Cortex-M7: the owner's, under
  `secure-key-handling` ([SPEC.md](../SPEC.md)).

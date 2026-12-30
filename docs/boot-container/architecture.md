# boot-container — architecture

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-23
> Conflicts with this document are defects. Fix them here first.

This page is the detail of the `boot-container` row of [SPEC.md](../SPEC.md).

Every statement below cites a document and section listed in [references/README.md](../references/README.md).
A fact the documents do not give is under [Missing](#missing); a choice not yet made is under
[Open questions](#open-questions) or in [owner-questions.md](../owner-questions.md), and a rule that depends on one is
marked "proposed, not decided". No vendor configuration value is restated here: the documents are cited by
revision and section.

## Problem

The platform image's boot container must be signed, and AHAB secure boot must verify the Cortex-M7 image of
trusted-firmware's `imx95` row as a signed container before it runs ([SPEC.md](../SPEC.md), `boot-container`
row). AN14471 is NXP's application note on code signing with keys held in a hardware security module (HSM). It is the
model for the custody of the signing keys only (AN14471 §3.1, §3.6): it does not cover AHAB. This file states the
design of the boot flow, the container, its signing and the anti-rollback floor, and names what is not yet settled.

## Boot flow

- The FRDM-IMX95-PRO boots on the Cortex-M33 (UM12527 §2.3). The i.MX 95 on the board has Cortex-A55 cores, a
  Cortex-M33, a Cortex-M7 and an NPU (UM12527 §1.2, §2.1), and the EdgeLock secure enclave (IMX95RM §2.3.3).
- The signed boot container sits on the board's default boot device, the eMMC; the boot media the board can
  select are in UM12527 §1.2, §2.3, §2.6, §2.9 and §2.10.
- The board's serial downloader mode and debug UARTs are described in UM12527 §2.3 and §2.19.
- The boot ROM loads the container set and has the enclave verify it as IMX95RM §13.5 and §13.12.3
  describe: V1, then O1, whose images follow the order of SPSDK's `mimx9596` boot target (OEI, System Manager,
  Cortex-M7 image, SPL); SPL then loads O2, the Cortex-A55 set, and is to have the enclave authenticate it
  ([boot-image.md](boot-image.md#containers-and-order-default), [Layout check](boot-image.md#layout-check)). SPL does so only
  when U-Boot is built with `CONFIG_AHAB_BOOT`, which no file of this repository sets
  ([ele-commit-path.md](ele-commit-path.md)): the `boot-container-verification` row of [SPEC.md](../SPEC.md) adds
  it and is planned. The test image's deviations from that layout that are not yet confirmed are named in
  [boot-image.md](boot-image.md#known-deviations-of-the-test-image) (see [Missing](#missing)).
- The enclave's event log and life cycle, as U-Boot's `ahab_status` prints them, are decoded on the host by
  `scripts/ele-event-decode.py` ([ele-events.md](ele-events.md)); an unknown code is reported raw.

## AHAB container

- The boot container is an AHAB container (IMX95RM §13.5, §13.6, §13.7).
- The container layout, its image types and cores, its offsets on each boot device, its fuse and software
  version fields follow IMX95RM §13.5; the SRK table and its SHA-512 hash, which the OEM fuses hold, follow
  IMX95RM §13.6.1.1 and §13.6.1.5. The values the build uses are in the
  code and configuration under `scripts/ahab/` ([boot-image.md](boot-image.md)).
- The boot image is three containers, in this order, each with a role. `scripts/ahab/boot-image-manifest.yaml` is
  the one manifest that names the role of each position and the image entries each role requires, for the build
  and the policy check alike ([boot-image.md](boot-image.md#containers-and-order-default)):
  - V1: the NXP EdgeLock enclave firmware container, taken as delivered and pinned by digest, never signed with
    the OEM key. In CI it is a labelled stand-in signed by a throwaway vendor test key set, so that the OEM anchor
    can never accept it.
  - O1: an OEM container holding OEI, the System Manager, the Cortex-M7 image and SPL; the set the boot ROM loads.
  - O2: an OEM container holding `bl31.bin` (TF-A), `tee.bin` (OP-TEE) and U-Boot; the set SPL loads
    after O1. SPL does not authenticate it yet ([Boot flow](#boot-flow)).
- Which fuse words hold the rollback floor and the key hashes is taken from the i.MX 95 Security Reference
  Manual (see [Missing](#missing)).

## Signing

- Containers are signed with keys held in an HSM, after AN14471's model for the custody of the signing keys
  (AN14471 §3.1, §3.6). Holding those keys is go-xkms's custody and is out of this file's scope.
- The signing tool is NXP's Secure Provisioning SDK (SPSDK): `nxpimage ahab export` signs,
  with ECDSA (P-384 by default) for the i.MX 95 B0, at the release pinned in `scripts/ahab/requirements.txt`
  ([signing-pipeline.md](signing-pipeline.md)). NXP's Code Signing Tool 3.1.0 (CST_UG; its HSM back end,
  CST-HSM_UG), which the SPEC row also allows, is not the signer
  ([references/README.md](../references/README.md), "The Code Signing Tool in the build").
- The Code Signing Tool is never read from this repository. `make cst-check` and `make docker-run` take its
  directory from `CST_PATH`, and `make cst-check` stops naming the variable when it is unset
  ([references/README.md](../references/README.md), "The Code Signing Tool in the build").
- The test-PKI boot image, its containers, inputs, pins and stand-ins are in
  [boot-image.md](boot-image.md).
- The pinned U-Boot's closed-device posture, measured from its resolved configuration and board environment
  against candidate closing values, is in [uboot-posture.md](uboot-posture.md) (report only).
- The custody model is tested before any real HSM: `make ahab-hsm-test` signs the Cortex-M7 container
  through SPSDK's `proxy` signature provider with a test HSM that holds the private key and receives
  only a digest (SHA-384 for the default P-384 keys, SHA-256 for P-256), never the container; the build holds public keys only
  ([signing-pipeline.md](signing-pipeline.md#hsm-custody-test)). With `AHAB_TEST_PQC` set, a second test HSM
  adds an ML-DSA signature; it is sent the signed bytes of the container and hashes them itself.
- A release image is signed by `make boot-image` through an external SPSDK signature provider (`BI_SIGNER`),
  never a key file, from real, pinned inputs only, and accepted by `scripts/ahab/accept.sh` against the reviewed
  policy file in `BI_POLICY`, which has no default ([signing-pipeline.md](signing-pipeline.md#external-signer)).
  `make boot-image-place` puts the accepted container in a built platform image file in place of the unsigned
  one, on the host only, never on a device
  ([boot-image.md](boot-image.md#the-signed-container-in-the-platform-image)).
- `make integration-test-boot-container` runs the row's tests end to end
  ([signing-pipeline.md](signing-pipeline.md#row-end-to-end)).

### Host tests

The whole test plan, with the board steps and what no test covers, is in
[secure-boot-test-plan.md](secure-boot-test-plan.md).

No host test touches a board, a fuse, the life cycle or RPMB, and none keeps a key:

- the trust anchor, the contents against the manifest, revocation and both version floors:
  `make ahab-policy-test`;
- the tamper matrix: `make ahab-tamper-test`;
- acceptance in three named stages on every fixture of [Negative fixtures](#negative-fixtures):
  `make ahab-accept-test`;
- the test-PKI image V1, O1, O2 from pinned inputs or labelled stand-ins: `make boot-image-test`;
- signing through an external signer, a test HSM on the loopback interface: `make boot-image-sign-test`;
- the signed container placed in an image file: `make ahab-wic-place-test`;
- the enclave event and life-cycle decoder: `test/ele_event_decode_test.sh` (in `make test`), and its code
  tables against the pinned U-Boot source: `make ele-event-codes-check`;
- the read-only `nxpele` wrapper, which lets no commit, life-cycle update or fuse write through:
  `test/nxpele_ro_test.sh` (in `make test`).

## Anti-rollback floor

- The anti-rollback floor follows the EdgeLock enclave's monotonic counter (RM00284 §3.24) and the AHAB version
  field ([SPEC.md](../SPEC.md), `boot-container` row).
- The monotonic counter fuses are configured once (RM00284 §3.24); configuring them belongs to the
  `oem-key-provisioning` row of [SPEC.md](../SPEC.md).
- A key update and a key deletion each count as rollback-protected only when the enclave acknowledges both the
  strict-operation flag (RM00284 §2.4.2) and the monotonic-counter flag, which is used together with the sync flag
  (RM00284 §3.2.3.1, §3.2.3.10), for that operation. The two are independent requirements:
  an acknowledgement of one does not imply the other, and an operation acknowledged with only one of them is not
  rollback-protected ([SPEC.md](../SPEC.md), `secure-key-handling` row).
- The device's life cycle moves from OEM open to OEM closed through the enclave (RM00284 §3.23). What closing
  the life cycle changes for the verification of a container is not settled here (see [Missing](#missing)).
- Every path that sends the ELE commit, and whether any runs without an operator:
  [ele-commit-path.md](ele-commit-path.md).

## Security constraints

These are this project's design constraints for the boot container, not vendor statements. Where a constraint is not
met yet, it says so; an unmet constraint is an open finding, never a waived one. The platform image's boot-chain,
update and irreversible-step constraints are in
[platform-image/architecture.md](../platform-image/architecture.md#security-constraints); the secure world's debug and
rollback constraints are in [secure-world/architecture.md](../secure-world/architecture.md#security-constraints).

### Keys and custody

- The device holds no signing key, only the fused SRK hash. Every SRK and signing key stays in the HSM
  ([Signing](#signing)); a build host holds public keys only
  ([signing-pipeline.md](signing-pipeline.md#hsm-custody-test)).
- All four SRKs are generated and in custody before their hash is fused. The spare SRKs do not share custody with the
  active one, and at least one is kept offline (proposed, not decided).
- The SRK keys only certify subordinate signing keys and are otherwise kept offline; images are signed with a
  subordinate key under the active SRK (proposed, not decided).
- No SRK hash is fused before the i.MX 95 Security Reference Manual has been read for the fuse words concerned (see
  [Missing](#missing)) (proposed, not decided).

### Test PKI separation

- No test private key is ever committed; test keys are generated per run and deleted with the run's work directory
  ([signing-pipeline.md](signing-pipeline.md#how-to-run)) (proposed, not decided). Every export runs without fuse scripts, and one found
  afterwards fails the run; the ones the parser writes are deleted unread. No fuse script is ever run (proposed, not decided).
- Test keys and their files carry a test-only marker in their names: **not implemented yet**, the scripts name the
  files `srk0` to `srk3`, with `vnd` or `pqc-srk` for the other test sets. A test-only SRK hash is never a value for a
  device's fuses.
- The build recomputes the SRK table hash from the image it signed. A production build fails if that hash is on the
  deny-list of known test and example SRK hashes, or if it differs from the recorded production hash; a test build
  fails unless the hash is on the test list. The vendor container is checked against its own pinned record, never
  against the OEM values ([signing-pipeline.md](signing-pipeline.md#policy-check)). Every signing run checks the
  SRK table and its hash against the deny-list of public test SRKs (`scripts/ahab/srk-denylist.txt`) before it
  signs, and `make boot-image` compares the hash with the policy file's at acceptance stage 2.2. The test list a
  test build must match is **not implemented yet**; the deny-list and the recorded production hash are proposed, not
  decided.
- The test PKI mirrors the production structure (certificate-authority flags, subordinate keys), so that a test pass
  says something about the production layout (proposed, not decided).

### Release acceptance

- A container is accepted on host checks against an SRK hash and policy record the owner approved independently of the build and
  kept outside it. The build's own output is never the reference, and a missing record is a rejection
  ([signing-pipeline.md](signing-pipeline.md#policy-check)). The reference values state explicitly that no SRK is
  revoked and what the current floor is (proposed, not decided).
- A container is accepted only when all three host stages pass: signature verification, the comparison with the
  approved trust anchor, and the revocation and version policy. Passing one or two of them never accepts it. The
  procedure accepts no container for a real device until every negative fixture has been rejected at its named stage,
  with the pinned tool versions (proposed, not decided).
- The three host stages are: 2.1, the signature verifier (structure, payload digests and signature against the SRK
  table inside the image; it has no approved-root input); 2.2, the trust-anchor check (each container against the
  anchor the owner approved for its role, and each OEM container's image entries against the entries its role requires; it
  checks no signature); 2.3, the revocation and version policy check (`used_srk_id`, `srk_revoke_mask`, `fuse_version`
  and `sw_version` against the record the owner approved for the role, and the used SRK index against that record's own
  revoke mask).
- A fixture passes only when the run's report shows the rejection coming from the stage the table names. If an earlier
  stage rejects it, the fixture has not tested its stage: that stage is run on the fixture alone, or the fixture is
  rebuilt. Each run records the tool version, the exact command, the stage that rejected and the output that shows it.
  The fixtures are in [Negative fixtures](#negative-fixtures).
- N4 and N5 are the only fixtures that isolate the cryptographic check: N1 can fail on a missing signature and N3 on
  a digest mismatch alone. A verifier that does not reject both N4 and N5 as signature failures is not a signature
  verifier for this procedure, and an independent check replaces it at 2.1 and is put through N1 and N3 to N6. A
  rejection reported only as "verify failed" does not meet N4 or N5. P1 catches an implementation that applies the
  OEM hash to every container. N7, N8 and N9 are made by signing, not by editing: N7 needs an approved SRK table with
  more than one key and a policy record marking one index revoked, N8 a recorded floor above the lowest version the
  build can set.
- The host checks C2 to C4 (wrong SRK table, revoked key, lower version) are policy checks only; a board does not
  confirm them until it is closed.
- A board run while OEM open is diagnostic only, never evidence of the signing root
  ([boot-image.md](boot-image.md#what-step-c-on-the-board-would-check)). Before close, the SRK hash is fused while
  open and a signed image must boot with an empty enclave event log (proposed, not decided). An open part ignores
  authentication errors (IMX95RM §13.17), so a boot alone does not show that the signature was accepted; the get-event
  call is in RM00284 §3.30. Any board run is the owner's call. The enclave event expected from a board run before the
  fuses are written is recorded from that board, never assumed.
- An event-log decoder reports an unknown event code raw, never drops it, and a pass/fail verdict fails on any unknown
  code (proposed, not decided). The decoder uses the i.MX 95 life-cycle decode, not another chip's.
- Writing a container to a board's boot media writes only the known-good file that has booted, identified by its
  SHA-256. A known-good container is kept beside every candidate. Board tooling runs with fuse scripts disabled, and
  enclave tooling runs only read commands (information, events, fuse reads) (proposed, not decided).
- A write is bound to the booted file only by the same SHA-256 and the same ROM-download session, or a fresh one
  whose log shows the ROM stage loading that file. A fastboot target that is already running proves nothing about
  what has booted, and a write through it alone is refused.
- On a device, the first OEM container carries the OEI, the System Manager, the Cortex-M7 image and the SPL; the test
  layout of [boot-image.md](boot-image.md#containers-and-order-default) does so, and acceptance stage 2.2 rejects an
  O1 without the Cortex-M7 image (N12). The OEM
  SRK hash is never compared with the vendor container's. Which agent loads the Cortex-M7 image is proposed, not decided.
- The silicon revision of the target is confirmed before the first signed image is made for it (proposed, not decided).

#### Negative fixtures

Every input a row does not name is valid. P1, P2 and N6 are controls that every stage accepts; N10 to N13 and N16 are
built from P1, and N14, N15 and N17 from P2. A hybrid container carries two SRK tables, ECDSA then ML-DSA, and a
signature made with a key of each. The stages are those of [Release acceptance](#release-acceptance).

| Fixture | Input (everything not named is valid) | Must be rejected at |
|---|---|---|
| N1 | an unsigned container | 2.1 |
| N2 | correctly signed with a key outside the approved SRK set, carrying that key's own SRK table; 2.1 must accept it | 2.2 |
| N3 | payload changed after signing, payload digest left as signed | 2.1 |
| N4 | bits flipped in the signature only; structure, digests and SRK table untouched | 2.1, as a signature failure |
| N5 | payload changed and its digest in the header recomputed to match; signature unchanged | 2.1, as a signature failure |
| N6 | none: a valid OEM container, unrevoked key the owner approved, `fuse_version` at or above the floor (control) | none, accepted by 2.1, 2.2 and 2.3 |
| N7 | correctly signed with an approved key whose index the policy marks revoked (`used_srk_id` names it); 2.1 and 2.2 must accept it | 2.3 |
| N8 | correctly signed, unrevoked key the owner approved, `fuse_version` below the floor; 2.1 and 2.2 must accept it | 2.3 |
| N9 | as N6, with a `srk_revoke_mask` other than the one the policy sets | 2.3 |
| P1 | none: a complete `flash.bin` as released: the vendor container identical to the pinned package, then O1 and O2 signed with an unrevoked key the owner approved at or above the floor (control) | none, accepted by 2.1, 2.2 and 2.3 for every container |
| N10 | as P1, the vendor container replaced by a different vendor-signed firmware that is not the pinned package; 2.1 must accept it | 2.2 |
| N11 | as P1, an OEM container added, removed or moved so the image no longer matches the manifest | 2.2 |
| N12 | as P1, built with `flash_a55`: O1 carries OEI, SM and SPL and no Cortex-M7 image, correctly signed; container count unchanged; 2.1 and 2.3 must accept it | 2.2, as a missing M7 entry |
| N13 | as P1, O1 and O2 swapped, both correctly signed; container count unchanged; 2.1 and 2.3 must accept them | 2.2, as entries not matching the role |
| P2 | none: as P1, O1 and O2 hybrid, the policy naming the hash of both SRK tables (control) | none, accepted by 2.1, 2.2 and 2.3 |
| N14 | as P2, one byte of O1's ML-DSA signature changed; its ECDSA signature untouched | 2.1, as a signature failure |
| N15 | as P2, the policy without `PQC_SRK_TABLE_HASH`; 2.1 must accept it | 2.2, as an anchor mismatch |
| N16 | as P1, the policy with `PQC_SRK_TABLE_HASH`; 2.1 must accept it | 2.2, as an anchor mismatch |
| N17 | as P2, the ML-DSA SRK table another one, correctly signed with its key; 2.1 must accept it | 2.2, as an anchor mismatch |

### Commits, revocation and the version floor

- `fuse_version` stays at 0 until the fuse word for the OEM floor is confirmed (IMX95RM §13.5). Proposed, not
  decided: it is a security epoch, raised only for a security fix, never per release. The build
  sets `fuse_version` and `sw_version` explicitly in every container, never by default (proposed, not decided).
- A floor is committed only after the recovery image is at or above the new floor, and only after the new image has
  booted and been marked good ([platform-image/architecture.md](../platform-image/architecture.md#irreversible-steps))
  (proposed, not decided).
- An SRK is revoked only on a confirmed or suspected compromise, since the number of revocations is small and each is
  permanent: the container's revoke bits cover the four SRKs, and the enclave writes them to fuses only when the commit
  command runs (IMX95RM §13.6.1.4). A planned retirement switches the subordinate key instead (proposed, not decided). The
  revoking image is signed by a surviving SRK and has booted on every board before the commit.
- A commit names only the bits it intends, chosen and reviewed per release bit by bit, never a broad mask (proposed, not decided). The enclave-firmware bit is committed only with a pinned, tested firmware package.
  Proposed, not decided: commits come from an owner-approved release step, are never
  scripted or automatic, and are never made on development boards.
- Open: what a revoked SRK does to debug authentication. IMX95RM Ch. 13 gives a certificate a permission for signing
  debug-authentication commands, but does not say what a revocation changes there. It is reviewed with each revocation.
- Each release records the enclave firmware package it shipped with alongside its `fuse_version` (proposed, not decided).
- Fuses that disable serial download or fix the boot mode are written only with the owner's approval.

### Vendor firmware

- The enclave firmware binary is never committed and never released on its own. It is fetched only after explicit
  acceptance of its licence and is pinned by SHA-256 ([boot-image.md](boot-image.md#inputs-and-their-pins)); the build
  never unpacks it by itself (proposed, not decided).

### Cortex-M7 load path

- The Cortex-M7 image is loaded from the signed boot container and started before any Cortex-A55 code runs; the A55
  never runs while the M7 is stopped or not yet started (proposed, not decided).
- Proposed, not decided: loading the M7 from Linux (remoteproc) or from a U-Boot command is rejected,
  and the M7 is updated only by replacing the boot image; Linux holds no more than notification rights over the M7's logical machine
  ([system-manager-config/architecture.md](../system-manager-config/architecture.md#security-constraints)).
- **Blocked:** an older signed M7 image with the same `fuse_version` still loads, so no rollback claim is made for the
  M7 image until a floor that covers it exists.

### Product U-Boot

- The closed build's U-Boot settings are open in [owner-questions.md](../owner-questions.md): the stored U-Boot
  environment, the U-Boot command prompt, the boot paths and commands it keeps, and the kernel authentication method.
  [uboot-posture.md](uboot-posture.md) measures the pinned build against candidate closing values without choosing
  them.
- Proposed, not decided: the closed build has no stored or writable environment, and a writable
  environment that can change the boot command is not a production setting.
- Proposed, not decided: the product U-Boot carries no fastboot, serial-download, fuse or storage-write
  commands, and the closed build carries no life-cycle close, USB mass-storage or DFU command either.
- Appending boot arguments is off in the pinned build; the kernel command line comes only from authenticated data
  (proposed, not decided).
- Every authentication failure ends in a halt or a reset, never a shell (proposed, not decided). The tamper cases are run against the closed
  build before release.
- Until a device-side floor exists for the kernel stage, its rollback floor and revocation are checked on the host.

### Encryption

- Proposed, not decided: the first release signs and does not encrypt, and boot images
  therefore carry no secret and no non-public code.
- If encrypted boot is adopted later: the data-encryption key blobs are made at factory provisioning (proposed, not decided), the clear key is
  never on a field device or in an image; that choice is the owner's. Whether the life cycle must be closed first is
  unconfirmed: IMX95RM §13.17 refers to the Security Reference Manual for encrypted boot (see [Missing](#missing)).
  Encryption gives no rollback protection, and a boot-time measurement stays a release gate either way.

## Boundaries

- This repository builds the boot container of the platform image; go-trusted-platform's image pipeline never
  builds it ([SPEC.md](../SPEC.md), Boundaries).
- The Cortex-M7 image inside the container is trusted-firmware's `imx95` row; this file does not restate it
  ([SPEC.md](../SPEC.md), Boundaries).
- Signing-key custody (go-xkms), the `hsm-device-protocol`, the `device-lifecycle` and the `hsm-self-defence`
  rows are out of scope here ([SPEC.md](../SPEC.md), Features).
- The CompuLab UCM-iMX95 material is reference only and is not cited for this device
  ([references/README.md](../references/README.md), "The device").

## Missing

- The i.MX 95 Security Reference Manual is not cited in this repository: which fuse words hold the rollback
  floor and the key hashes, what the OEM closed life cycle enforces at boot, and whether encrypted boot needs it.
- Which component enforces the AHAB `sw_version` floor on a device. Until that is known, the floor of both version
  fields is claimed for the host check only (`scripts/ahab/policy-check.sh`, acceptance stage 2.3).
- How the Cortex-M33 boot hands over to the System Manager and to the Cortex-M7 image: not recorded here. The System
  Manager documentation is listed in [references/README.md](../references/README.md).
- Whether the boot ROM takes the test image's three unconfirmed deviations (`ele-core-6`, `m7-load-m7-view`,
  `sig-align-4`): a board run or the Security Reference Manual settles them
  ([boot-image.md](boot-image.md#known-deviations-of-the-test-image)).
- Real inputs for the image: trusted-firmware's Cortex-M7 image, the licensed NXP enclave firmware container for
  V1, and the U-Boot, SPL and OEI of a platform-image build, which that build publishes and `BI_PLATFORM_IMAGE` names.
  Until each is supplied it is a labelled stand-in, and `make boot-image` refuses any stand-in ([boot-image.md](boot-image.md#left-open)).
- The check of the enclave code tables against RM00284 Rev. 4.5, and the events a board with no SRK hash fused
  reports for a signed image ([ele-events.md](ele-events.md#open)).

## Open questions

- How the anti-rollback floor is implemented on each of the two mechanisms, the enclave's monotonic counter and the
  AHAB version field (IMX95RM §13.5), once the fuse word that holds the floor is settled. Both are
  required (SPEC.md, `boot-container` and `secure-key-handling` rows); neither is offered alone.
- When the life cycle is closed and where provisioning runs: the owner's, under `oem-key-provisioning`
  ([SPEC.md](../SPEC.md)).
- What a boot in the open life cycle writes: whether starting an image changes a fuse word
  ([secure-boot-test-plan.md](secure-boot-test-plan.md#8-not-covered-by-a-test)). Slice 2 of
  [plan 376](../plans/376.md) answers it.

The other questions of the row are answered in [plan 376](../plans/376.md#owner-questions): no image is written to an
eMMC boot partition by this row, no fuse is programmed, no commit is sent and the life cycle does not move.

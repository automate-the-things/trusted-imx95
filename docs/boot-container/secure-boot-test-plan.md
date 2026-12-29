# Secure-boot test plan

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

What is tested for the `boot-container` row, where, and what no test covers. The design is in
[architecture.md](architecture.md); the slices and the board steps are in [plans/376.md](../plans/376.md). "CI" is the
coverage job, which runs every `test/*_test.sh`. No step writes a fuse, changes the life cycle, programs RPMB or writes
the board's eMMC.

## 1. Acceptance

`scripts/ahab/accept.sh` takes an image, a policy file and optionally a manifest, by default
`scripts/ahab/boot-image-manifest.yaml`, and runs three stages:

| Stage | Question |
|---|---|
| 2.1 | Is every container signed, and do its structure, digests and signatures verify? |
| 2.2 | Is the signing root the expected one, and are the contents those of the manifest? |
| 2.3 | Do the revocation state and both version floors hold? |

Each stage prints `stage <n>: PASS` or `stage <n>: REJECT <class>: <reason>`. The classes are `structure`, `digest`,
`signature`, `anchor`, `contents` and `policy`. `accept: OK` appears only when all three stages pass. The exit code is 0
for an accepted image, 1 for a rejected one and 2 for wrong usage or a missing input. A run of one stage with `--stage`
is a diagnosis, not acceptance.

## 2. Fixtures

Each fixture must fail at its own stage and for its own reason. They are defined in
[Negative fixtures](architecture.md#negative-fixtures). `test/ahab_accept_test.sh` makes and runs them;
`test/boot_container_fixtures_test.sh` checks that each one the documents name is defined.

| Fixture | Change ([definitions](architecture.md#negative-fixtures)) | Must stop at | Class |
|---|---|---|---|
| N1 | unsigned container | 2.1 | `signature` |
| N2 | signed with a key outside the expected set | 2.2 | `anchor` |
| N3 | payload changed | 2.1 | `digest` |
| N4 | bits flipped in the signature only | 2.1 | `signature` |
| N5 | payload changed, its digest recomputed | 2.1 | `signature` |
| N6 | nothing: a valid OEM container (control) | accepted by all three | |
| N7 | revoked key index | 2.3 | `policy` |
| N8 | `fuse_version` below the floor | 2.3 | `policy` |
| N9 | other revocation mask | 2.3 | `policy` |
| N10 | other vendor firmware | 2.2 | `anchor` |
| N11 | a container added, removed or moved; `accept.sh` itself is tested with a removed one | 2.2 | `contents` |
| N12 | first OEM container without the Cortex-M7 image | 2.2 | `contents` |
| N13 | the two OEM containers swapped | 2.2 | `contents` |
| P1 | nothing: a complete boot image (control) | accepted by all three | |

## 3. On the host and in CI

All of these run in the coverage job.

| What | Test |
|---|---|
| Every fixture of section 2, with its stage and reason | `test/ahab_accept_test.sh` |
| Policy and manifest: keys, contents, the hash of a second SRK table, the floors for `fuse_version` and `sw_version` | `test/ahab_policy_test.sh` |
| Changed containers and key tables | `test/ahab_tamper_test.sh` |
| Signing with test keys, the Cortex-M7 container included; the option table of the read-only `nxpele` wrapper | `test/ahab_sign_test.sh` |
| Signing through a test HSM; no fallback to a key file; the test HSM's own refusals; its ML-DSA signatures on a plain message; a hybrid container, ECDSA P-384 and ML-DSA, signed through two test HSMs, with a changed byte in either signature refused | `test/ahab_hsm_test.sh` |
| The layout, by a checker that does not use SPSDK | `test/ahab_rm_layout_test.sh` |
| The key set, the key-table hash and the deny list of test keys | `test/ahab_key_set_test.sh`, `test/srk_hash_check_test.sh`, `test/srk_denylist_test.sh` |
| The whole boot image, and the external signer | `test/boot_image_test.sh`, `test/boot_image_sign_test.sh` |
| Placing it in a disk image file, reading it back, undoing a failure; a device or a symlink is refused | `test/ahab_wic_place_test.sh` |
| Only read commands reach the enclave tool | `test/nxpele_ro_test.sh` |
| Decoding the enclave's events, against stand-in sources | `test/ele_event_decode_test.sh` |
| U-Boot: the scan for a commit path and the posture check, on synthetic trees | `test/ele_commit_scan_test.sh`, `test/uboot_posture_check_test.sh` |
| No life-cycle or fuse command in the repository's files: a text scan that skips `docs/`, every Markdown file and the files it lists | `test/no_lifecycle_close_test.sh` |
| The signing tool's own pins and guards | `test/spsdk_venv_check_test.sh`, `test/cst_guard_test.sh` |

## 4. On a host only

`make integration-test-boot-container` runs ten targets in one go. It is not in CI's integration job. It needs the
pinned SPSDK.

| Targets | What |
|---|---|
| `ahab-sign-test`, `ahab-m7-test`, `ahab-hsm-test` | signing, with throwaway keys |
| `ahab-policy-test`, `ahab-tamper-test`, `ahab-accept-test` | policy, tampering, acceptance |
| `boot-image-test`, `boot-image-sign-test`, `ahab-wic-place-test` | the whole image, the external signer, placing it |
| `ele-event-codes-check` | the decoder's code tables against the pinned U-Boot source, which it fetches |

Only the last one checks something CI does not. `ahab-sign-test`, `ahab-m7-test`, `ahab-hsm-test` and `boot-image-test`
run the signing and build scripts, not the test files of section 3. Start a test file that no target here runs directly,
as in `bash test/ahab_sign_test.sh`.

## 5. In the image build

| What | How | In CI |
|---|---|---|
| The unsigned container | the platform image's build | no |
| The signed image from real inputs; stand-ins are refused | `make boot-image` with `BI_SIGNER`, `BI_SRK_PUBKEYS`, `BI_POLICY` and the [inputs](boot-image.md#inputs-and-their-pins) | no: tests use stand-ins |
| The signed image in the disk image file, accepted before and after the write | `make boot-image-place` with `BI_WIC`, `BI_CONTAINER` and `BI_POLICY` | no: tests use synthetic images |

## 6. On the board

The steps are "Board steps" in [plans/376.md](../plans/376.md#board-steps). The board stays OEM open. None has been run.

| Step | What | Kept harmless by | Host stand-in |
|---|---|---|---|
| B1 | Load an image signed with test keys over the serial downloader and run it from RAM | the image first passes `accept.sh`; download only, no writing script. A power cycle brings back the installed boot chain | `test/boot_image_test.sh`, `test/ahab_accept_test.sh` |
| B2 | Read the enclave's information, life cycle and events | `scripts/ahab/nxpele-ro.sh` only: it lets `get-info`, `get-events`, `read-common-fuse` and `read-shadow-fuse` through and refuses the rest | `test/ele_event_decode_test.sh` |
| B3 | Capture `printenv` and scan it for a commit path with [`scripts/ele-commit-scan.py --env`](cli.md#ele-commit-scanpy); [ele-commit-path.md](ele-commit-path.md) explains the output | no `saveenv`, no `ahab_commit` | `test/ele_commit_scan_test.sh` |

B1 also depends on the first open point of section 8.

## 7. What a board result means

These steps are observations, never acceptance. An OEM-open device enforces neither the signing root, nor revocation,
nor the version floor, so a boot does not show that the signature was accepted. An event word is recorded raw; its
meaning is not asserted before the i.MX 95 Security Reference Manual is held (question 4 of section 9).
[boot-image.md](boot-image.md#what-step-c-on-the-board-would-check) says what
the run would add to the host checks.

## 8. Not covered by a test

- **Open: does starting an image on an OEM-open board change a fuse word?** No document in this repository states that
  it does not. The [fTPM board run](../ftpm/test-plan.md#on-the-board) waits for that statement for the unsigned
  `imx-boot`. B1 should wait for the same statement for the test image (proposed, not decided).
- Enforcement on a closed device. It needs a life-cycle change, which is outside this plan. The version floor is claimed
  for the host check only.
- The build from real inputs in CI, and the scan of the real U-Boot tree in CI.
- An added or a moved container as a case of `accept.sh` (N11 in
  [Negative fixtures](architecture.md#negative-fixtures)). The policy check behind stage 2.2 refuses any other number or
  order of containers, and `test/ahab_policy_test.sh` has a case for the order.
- The three layout points marked unconfirmed in `scripts/ahab/boot-image-rm-profile.txt`: `ele-core-6`,
  `m7-load-m7-view` and `sig-align-4`.
- The event codes against the vendor's manual, and the events that an unfused board records for a signed image.
- The hand-over from the Cortex-M33's first stage to the System Manager and the Cortex-M7.

[architecture.md](architecture.md#missing), [boot-image.md](boot-image.md#left-open) and [ele-events.md](ele-events.md)
list what the design itself leaves open.

## 9. Open questions

They are questions 49 to 54 of [owner-questions.md](../owner-questions.md), in this order. Questions 1, 2, 3, 4 and 6
below are answered as their recommendations say, question 4 as observation only; question 5 is open for the Security
Reference Manual. "Today" is what the code does.

1. **Which host verifier do the host tests run?** (a) SPSDK's `nxpimage ahab verify`, pinned; (b) a parser written here;
   (c) both. Recommendation: (a) to start. Today: acceptance uses the pinned SPSDK. The build of the boot image also
   runs `scripts/ahab/rm-layout-check.py`, which reads the layout without SPSDK and does not verify signatures.
2. **How are the keys for tampered test images made?** (a) Fresh for each run and discarded; (b) a fixed test PKI
   outside the repository; (c) the HSM's test partition. Recommendation: (a). Today: fresh for each run.
3. **Where are the expected SRK hash, the revoked SRKs and the floor recorded?** (a) A reviewed, versioned file apart
   from the image build; (b) the image's build configuration; (c) not until provisioning decides them. Recommendation:
   (a), with a missing file failing the check. Today: the path comes in `BI_POLICY`, there is no default, and a missing
   file stops the run before anything is signed. No policy file for a release is in the repository.
4. **Are manual OEM-open board tests run before the event codes are confirmed?** (a) Yes, recording raw event words;
   (b) wait for the Security Reference Manual. Recommendation: (b) for asserting results, (a) as observation only.
   Today: no board step has been run. The question covers B1 and B2.
5. **Request the Security Reference Manual and the reference manual under NDA?** (a) Yes; (b) no. Recommendation: (a).
   Today: the reference manual (IMX95RM) is held; the Security Reference Manual is not cited here.
6. **Do the tests target AHAB container version 2 only, or version 1 too?** (a) Version 2 only; (b) both.
   Recommendation: (a) if the board carries silicon revision B0 or later. Today: the tests build for revision B0, and
   the layout check accepts version 2 headers only.

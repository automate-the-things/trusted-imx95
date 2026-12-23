# Roadmap

> **Status: REFERENCE** · Last verified: 2026-11-06
> What is complete and what remains, in milestone order. Features and requirements: [docs/SPEC.md](docs/SPEC.md).

## Mission

The device repository for the NXP FRDM-IMX95-PRO, the portfolio's first HSM device: its firmware, Linux image, secure world and secure key handling.
go-xkms defines its wire protocol and runs xkmsd on it; go-trusted-platform is the party that provisions, enrolls and attests it and its image. Provisioning, enrollment and attestation are the planned rows `ftpm` and `device-lifecycle`; nothing attests the board until they ship.
Every hardware design cites the vendor documents in [docs/references/](docs/references/README.md).

## Milestones

None yet: a milestone opens once the owner approves this file and docs/SPEC.md.

## Complete

- **boot-container** — the AHAB-signed boot container, signed with keys in HSM custody — issue #12

## Now

- **system-manager-config** — NXP's System Manager configured for the Cortex-M7 over SCMI — issue #379 (earlier #13) — pinned, reproducible System Manager build exists (`make system-manager`, [build record](docs/system-manager-config/build.md)) on the pinned BSP release, with the board configuration's four patches, accepted: plan 379's recommended answer (owner decision 1873, queue item 456): 0001 the M7 faults fail closed, 0002 no M7 test grants, 0003 no ELE or V2X DDR grant over the secure window, 0004 the NoC faults reset the system; the image's recipe carries the same four patches; every build gates on the fault posture, the monitor mode (0, no debug monitor, in the product image), the SCMI manifest and the M7 grants, and CI checks the recipe pins against the lock; board steps B1 to B6 not done, nothing flashed or signed — approved after the survey of #167 (owner rulings 1243 and 1244)
- **xkms-board** — xkmsd from go-xkms on the board's Linux side, as the owner's 2026-11-24 directive asks: a reproducible static linux/arm64 build, a deploy with backup and automatic rollback, a burn-in suite and an eMMC rescue path — issue #139 — in progress, approved by the owner on 2026-11-25; build, deploy, rollback, burn-in suite and rescue are in the tree (#196); the burn-in run on the board remains
- **maintenance** — the standing row for dependency updates and CI-configuration changes, worked on `row/178-maintenance`; it never closes and gates no release, so it sits outside every release-gating milestone (owner ruling 1234) — issue #178 — standing; the next `ci.yml` template adoption lands from it
- **hsm-self-defence** — the HSM device side of the Cortex-M7 tamper response — issue #26 — in progress: the A55 tamper detector (#283) and the IMA log (#284) (owner, item 372 (a), 2026-11-30); the M7-facing parts blocked on the lower rows (trusted-firmware's and go-xkms's `hsm-self-defence` rows, `system-manager-config`) — blocked on vendor documents (the i.MX 95 Security Reference Manual, for the Cortex-M7-facing parts), deferred by the owner (ruling 2111, 2026-12-21); the parts that do not need them continue
  - NPU model: a later row (owner, item 372 (a)) — no issue yet

## Next

None yet.

## Later

Planned, undated. No issue is filed yet; each line gets its issue once the owner approves this file.

- **sbom** — signed CycloneDX SBOM per released artifact; licence check on every PR against `docs/licence-allowlist` (owner rulings 2121, 2122) — issue #885 — planned
- **docs-match-main** — the SPEC statuses, the feature folders, the README, the reference and the operator guides describe what main does today — issue #894 — open
- **platform-image** — the board's Linux image, booting from the eMMC and running xkmsd — issue #204 — blocked: owner approval (production boot medium, eMMC writes; the image build stays a provisional default, #14); built and checked: real builds of the production and debug images (the production image's two `--repro` builds identical), the audit target, the RAM boot bundle and the removable-media writer (`docs/platform-image/board-boot.md`), the on-target and console-log checks, not yet run on a board; waits on go-xkms (enclave key-custody backend, the SIGTERM answer) and on slices 8, 9 and 15 of plan 204
- **secure-world** — the Cortex-A55 secure world of owner ruling 771, with BL31 per ruling 1234: NXP's `imx-atf` from the BSP release and the NXP BSP's OP-TEE with the PKCS#11 TA, hosting the `ftpm` entry's firmware TPM TA, configured and built here — issue #377 — blocked: owner approval; needs platform-image, and boot-container to sign the BL31 and OP-TEE images; go-xkms's PKCS#11 backend and go-trusted-platform consume it — blocked on vendor documents (the i.MX 95 Security Reference Manual), deferred by the owner (ruling 2111, 2026-12-21); the parts that do not need them continue
  - (a) Pin the BSP: the NXP Linux BSP release tag, and the OP-TEE and `imx-optee-os` revisions it carries; BL31 is NXP's `imx-atf` at the BSP's revision (owner ruling 1234, which counts `imx-atf` as upstream TF-A and drops ruling 771's upstream v2.15.0 pin). State: sources pinned in `secure-world/bsp.lock`, with the BSP release `lf-6.18.37-2.1.0` PROVISIONAL until the owner chooses the baseline (#14 Q2); `scripts/bsp-recipe-pins-check.py` checks the lock's pins against the meta-imx recipes ([docs/secure-world/recipe-pins.md](docs/secure-world/recipe-pins.md)); not complete.
  - (b) Reproducible build: pinned sources, toolchain and build command; a byte-for-byte rebuild check; the OP-TEE configuration flags that enable the PKCS#11 TA (the fTPM TA's flags are the `ftpm` entry's). State: `make secure-world` builds both artefacts with a SHA-256 manifest; `scripts/secure-world-build.sh` builds twice in clean directories and fails unless both outputs are identical, and the `secure-world-build` CI job runs it. BL31 takes the TF-A release set of `imx-atf-flags.inc`, and `scripts/tfa-posture-check.py --make-db` stops the build on a setting not met, the stack protector an open finding ([docs/secure-world/tfa-posture.md](docs/secure-world/tfa-posture.md)). Each build records the OP-TEE CVE state of the fetched tree with `scripts/optee-cve-check.py`; the four CVEs are open on the pinned commit and close with the NXP release carrying OP-TEE 4.11.0, with no private patches (owner decision 1873, queue items 456 and 471; [docs/secure-world/optee-cves.md](docs/secure-world/optee-cves.md)). Nothing has run on the board.
  - (c) Verification on the board: TF-A and OP-TEE banners in the boot log; `/dev/tee0` present; `pkcs11-tool --list-slots` against the OP-TEE PKCS#11 TA; `xtest` if the BSP ships it. Hardware runs happen on the lab's board host, one run at a time, with any boot-media change announced first. State: not run. `scripts/secure-world-bootlog-check.py` checks a captured boot log and runtime transcript against the lock, proven only against test fixtures ([docs/secure-world/board-check.md](docs/secure-world/board-check.md)).
- **ftpm** — the board's firmware TPM 2.0 of owner ruling 927: the OP-TEE fTPM TA, the Linux `tpm_ftpm_tee` driver and `/dev/tpmrm0`, the TPM's NV storage, a first-boot EK certified by go-xkms, and measured boot — issue #378 — approved with the REE FS on development boards, no rollback protection, the NV kept on the `tee-data` partition and erased by a full-image flash, RPMB key NOT programmed (owner rulings 1243 and 1244); needs secure-world, platform-image, boot-container, and go-xkms's endorse-01, enroll-01 and device-attest-01; the redeploy is coordinated with Infra
  - (a) Build configuration: the OP-TEE `CFG_` flags that build the fTPM TA as an early TA, and the TA's source revision (to be pinned); the kernel's `CONFIG_TCG_FTPM_TEE`; the secure-storage selection, RPMB or REE FS (RPMB only with the owner's approval of programming its key). State: OP-TEE side built: `optee_ftpm` 4.10.0 on the pinned `ms-tpm-20-ref`, an early TA; the NV storage is selected by `TRUSTED_IMX95_FTPM_NV` per owner ruling 1234 (`reefs`, the default, for development boards; `rpmb` for production; OP-TEE never programs the RPMB key); the Yocto parse took `rpmb` ([docs/ftpm/rpmb-parse.md](docs/ftpm/rpmb-parse.md)), but no Yocto build built the image with it. Kernel side: `ftpm.cfg` sets `CONFIG_TCG_FTPM_TEE`, the kernel `.config` holds it under bitbake, and the debug image built with the default `reefs` ([docs/ftpm/build.md](docs/ftpm/build.md#what-the-build-host-showed)).
  - (b) Reproducible image build: the (a) configuration in the pinned image build, with a byte-for-byte rebuild check.
  - (c) Board test on the lab's board host: `tpm2_getcap`; `tpm2_createek`, or a read of the EK at its persistent handle; the same EK after a reboot. One lane at a time, the boot media unchanged (owner ruling 769), the redeploy coordinated with Infra together with the xkmsd web-console build and the barrier re-init.
  - (d) Provisioning: go-xkms endorse-01 issues the EK certificate only after an EdgeLock enclave attestation (owner ruling 1234), then enroll-01, then device-attest-01 in the `tpm` format.
  - (e) Measured boot: each stage that can extend the fTPM PCRs does, and each gap in [docs/ftpm/](docs/ftpm/README.md#measured-boot) is closed or accepted by the owner.
  - (f) NV protection level and class (#781, owner decision 1968): The fTPM's NV object protection level is reported: RPMB on production, REE FS with "no rollback protection" on development boards. The appraised result is `platform-rooted` with no `vtpm.boundary`. State: the level is stated, not appraised. Both images carry `/usr/share/trusted-imx95/ftpm-nv-level`, the line the fTPM TA's own build writes for its `TRUSTED_IMX95_FTPM_NV` (`ftpm-nv-level: REE FS, no rollback protection` under `reefs`, `ftpm-nv-level: RPMB` under `rpmb`), and `optee-os` refuses to build with a TA of the other selection ([docs/ftpm/README.md](docs/ftpm/README.md#nv-storage)). The file states the build selection only: nothing was read on a board and nothing appraised; how the level reaches an appraiser and whether it binds to evidence are open (questions 8 and 9 there).
- **measured-boot-chain** — every boot stage after the boot ROM measured into the firmware TPM with an event log the kernel reads, IMA anchored in the firmware TPM, the enclave firmware, the System Manager and the Cortex-M7 image covered by the enclave's report — [docs/measured-boot-chain/](docs/measured-boot-chain/README.md) — needs ftpm, secure-world, platform-image and boot-container; go-xkms reads the log (`boot-evidence`, `ima-evidence`)
- **secure-key-handling** — keys held in the EdgeLock key store, never in the clear — issue #380 — the Cortex-A55 Linux side calls the HSM API (owner ruling 1234) — blocked: owner approval; the plan's owner questions Q1 to Q9 are answered as it recommends ([plan](docs/plans/380.md#owner-questions); owner decision 1873, queue item 456); board steps B1 to B4 not run, and B5 belongs to the provisioning station ([board-validation.md](docs/secure-key-handling/board-validation.md)) — blocked on vendor documents (the i.MX 95 Security Reference Manual), deferred by the owner (ruling 2111, 2026-12-21); the parts that do not need them continue
- **oem-key-provisioning** — OEM keys imported and the life cycle closed through the enclave, closed only at the provisioning station and never on a development board (owner ruling 1234) — issue #381 — blocked: owner approval; IMX95RM and the Security Reference Manual missing — blocked on vendor documents (the i.MX 95 Reference Manual and Security Reference Manual), deferred by the owner (ruling 2111, 2026-12-21); the parts that do not need them continue
- **hsm-device-protocol** — the device side of go-xkms's xkmsd-to-device protocol over 1 GbE and 10 GbE — issue #24 — the HSM is an xkmsd node (owner rulings 1243 and 1244); needs go-xkms's wire protocol (`go-xkms#1521`)
- **device-lifecycle** — the device side of go-trusted-platform's provisioning, enrollment and attestation — issue #177 (folder index #25) — blocked: owner approval; per owner ruling 1234 the device first presents an EdgeLock enclave attestation (RM00284 §3.12, requested by the Cortex-A55), then go-xkms endorse-01 certifies the fTPM EK, then enroll-01 and device-attest-01 in the `tpm` format (ruling 927); the root, the EK binding and the wire format are open for go-xkms and go-trusted-platform
- **manifest-board-layers** — the board's evidence for every attestation-manifest layer for one nonce: the enclave attestation, the firmware TPM quote and event log, and the endorsement-key certificate — [docs/manifest-board-layers/](docs/manifest-board-layers/README.md) — needs measured-boot-chain and device-lifecycle; go-xkms hardware-root-endorsement
- **public-surface-stability** — the device protocol side, the evidence bundle, the image update interface and the provisioning record listed with versions; additive-only from the platform's version 1 freeze; guarded by the boundary check, golden bundles and an update-from-previous run — [docs/SPEC.md](docs/SPEC.md#features) — open
- **pq-ahab** — hybrid SRK signing of AHAB containers, blocked until the PQC SRK hash fuse at the v1 release candidate — [docs/pq-ahab/](docs/pq-ahab/README.md) — blocked: PQC SRK hash fuse, deferred to the v1 release candidate
- **enclave-key-parameters** — enclave device key curve, size and algorithm from the request — [docs/enclave-key-parameters/](docs/enclave-key-parameters/README.md) — open

## Future

None.

## Dependencies

Upstream:

- go-xkms defines the wire protocol, `hsm-device-protocol` — `go-xkms#1521`.
- go-trusted-platform is to provision and attest the device (rows `ftpm` and `device-lifecycle`, planned), `hsm-device-lifecycle` — `go-trusted-platform#884`.
- trusted-firmware's Cortex-M7 firmware on the board: its `imx95` row (`trusted-firmware#49`, closed 2026-10-25, the `frdm-imx95-m7` board) and its `hsm-self-defence` row (`trusted-firmware#50`, closed 2026-10-27); both sit on its open Cortex-M port, `trusted-firmware#161`, and its Phase 5 epic, `trusted-firmware#22`.
- The vendor documents listed as missing in [docs/references/](docs/references/README.md).
- NXP's Linux BSP release, which carries the `imx-atf` BL31 (owner ruling 1234) and the OP-TEE OS (owner ruling 771) the `secure-world` row builds; the release is provisional (#14).
- OP-TEE's `optee_ftpm` TA and Microsoft's `ms-tpm-20-ref`, at a revision to be pinned (`ftpm` row, owner ruling 927).
- go-xkms's endorse-01, enroll-01 and device-attest-01 workflows, which provision the board through its firmware TPM (`ftpm` row).

Downstream:

- go-xkms's `hsm-device-protocol` and go-trusted-platform's `hsm-device-lifecycle` need this repository's device side.
- go-xkms's PKCS#11 backend uses the OP-TEE PKCS#11 TA, and go-trusted-platform uses the firmware TPM through `/dev/tpmrm0` (`secure-world` and `ftpm` rows).

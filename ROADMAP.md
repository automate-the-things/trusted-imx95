# Roadmap

> **Status: REFERENCE** · Last verified: 2026-11-06
> What is complete and what remains, in milestone order. Features and requirements: [docs/SPEC.md](docs/SPEC.md).

## Mission

The device repository for the NXP FRDM-IMX95-PRO, the portfolio's first HSM device: its firmware, Linux image, secure world and secure key handling.
go-xkms defines its wire protocol and runs xkmsd on it; go-trusted-platform is the party that provisions, enrolls and attests it and its image. Provisioning, enrollment and attestation are the rows `ftpm` and `device-lifecycle`, both in progress; nothing attests the board until they ship.
Every hardware design cites the vendor documents in [docs/references/](docs/references/README.md).

## Milestones

- Dev complete — RC
- v0.5.0-rc, release candidate — RC

## Complete

None.

## Now

- **boot-container** — the AHAB-signed boot container, signed with keys in HSM custody — issue #376 — open: the pinned Cortex-M7 image, the memory training firmware in the OEI, the statement on what a boot writes, the board observations and the signature through go-xkms remain ([plan](docs/plans/376.md))
- **system-manager-config** — NXP's System Manager configured for the Cortex-M7 over SCMI — issue #379 — open: the record of the serial consoles and its check, the proof in every build that the Cortex-M7 is closed to the Cortex-A55 (#914), and the board steps remain ([build record](docs/system-manager-config/build.md))
- **xkms-board** — xkmsd from go-xkms on the board's Linux side, with a deploy, automatic rollback, a burn-in suite and an eMMC rescue path — issue #382 — open: the build at go-xkms's present tag set, the deploy of a build without the console and the board run remain ([plan](docs/plans/382.md))
- **platform-image** — the board's Linux image, booting from the eMMC and running xkmsd — issue #204 — open: the update in the field is not built; the production boot medium and the eMMC writes wait for the owner's approval, and the RAM boot and the on-target checks have not run on a board ([board-boot.md](docs/platform-image/board-boot.md))
- **secure-world** — BL31 and OP-TEE with the PKCS#11 TA for the Cortex-A55, built here — issue #377 — blocked: the i.MX 95 Security Reference Manual and the choice of BSP baseline (#14); the parts that do not need them continue, and nothing has run on the board ([docs/secure-world/](docs/secure-world/architecture.md))
- **ftpm** — the board's firmware TPM 2.0, from the OP-TEE TA to measured boot — issue #378 — open: the board test, the provisioning and the measured boot remain ([docs/ftpm/](docs/ftpm/README.md))
- **maintenance** — dependency updates and CI-configuration changes; gates no release — issue #178 — open
- **hsm-self-defence** — the HSM device side of the Cortex-M7 tamper response — issue #26 — in progress: the A55 tamper detector (#283) and the IMA log (#284); the M7-facing parts blocked on the lower rows (trusted-firmware's and go-xkms's `hsm-self-defence` rows, `system-manager-config`) and on the i.MX 95 Security Reference Manual
  - NPU model: a later row — no issue yet

## Next

- **secure-key-handling** — keys held in the EdgeLock key store, never in the clear — issue #380 — blocked: the i.MX 95 Security Reference Manual; the parts that do not need it continue, and the board steps have not run ([board-validation.md](docs/secure-key-handling/board-validation.md))
- **oem-key-provisioning** — OEM keys imported and the life cycle closed through the enclave, closed only at the provisioning station and never on a development board — issue #381 — blocked: the i.MX 95 Security Reference Manual; the parts that do not need it continue
- **hsm-device-protocol** — the device side of go-xkms's xkmsd-to-device protocol over 1 GbE and 10 GbE — issue #24 — blocked: go-xkms's wire protocol (go-xkms#1573)
- **device-lifecycle** — the device side of go-trusted-platform's provisioning, enrollment and attestation — issue #25 — blocked: the attestation root, the EK binding and the wire format, open for go-xkms and go-trusted-platform
- **enclave-key-parameters** — enclave device key curve, size and algorithm from the request — issue #764 — open
- **public-surface-stability** — every public surface listed with its version and guarded against an incompatible change — issue #759 — open
- **measured-boot-chain** — every boot stage after the boot ROM measured into the firmware TPM, with an event log the kernel reads — issue #761 — blocked: needs `ftpm`, `secure-world` and `platform-image`; the parts that do not need them continue
- **manifest-board-layers** — the board's evidence for every attestation-manifest layer, for one nonce — issue #762 — blocked: needs `measured-boot-chain`, `device-lifecycle` and go-xkms's `hardware-root-endorsement`; the parts that do not need them continue
- **docs-match-main** — the SPEC statuses, the feature folders, the README, the reference and the operator guides describe what main does today — issue #894 — open
- **pq-ahab** — hybrid SRK signing of AHAB containers — issue #763 — open: the test signing, the layout check and the policy check take a hybrid set; blocked: the release signing with go-xkms and the board acceptance, on the PQC SRK hash fuse, deferred to the v1 release candidate
- **sbom** — signed CycloneDX SBOM per released artifact; licence check on every PR against `docs/licence-allowlist` — issue #885 — open: the licence rows of the pins and the dependency inventory are built; the SBOM, its signature, the allowlist and the check remain

## Later

- **boot-container-verification** — the second container verified before any of it runs, held by a build check and a board check — issue #900 — open
- **debug-port-pin-ownership** — the debug-port pins kept with the System Manager or unowned in production, held by a build check — issue #901 — open

## Future

None.

## Dependencies

Upstream:

- go-xkms defines the wire protocol, `hsm-device-protocol` — go-xkms#1573.
- go-trusted-platform provisions and attests the device, `hsm-device-lifecycle` — go-trusted-platform#886 (rows `ftpm` and `device-lifecycle`, in progress).
- trusted-firmware's Cortex-M7 firmware on the board: its `imx95` row (trusted-firmware#49, closed) and its `hsm-self-defence` row (trusted-firmware#50, open).
- The vendor documents listed as missing in [docs/references/](docs/references/README.md).
- NXP's Linux BSP release, which carries the `imx-atf` BL31 and the OP-TEE OS the `secure-world` row builds; the release is provisional (#14).
- OP-TEE's `optee_ftpm` TA and Microsoft's `ms-tpm-20-ref`, pinned in `secure-world/bsp.lock` (`ftpm` row).
- go-xkms's endorse-01, enroll-01 and device-attest-01 workflows, which provision the board through its firmware TPM (`ftpm` row).

Downstream:

- go-xkms's `hsm-device-protocol` and go-trusted-platform's `hsm-device-lifecycle` need this repository's device side.
- go-xkms's PKCS#11 backend uses the OP-TEE PKCS#11 TA, and go-trusted-platform uses the firmware TPM through `/dev/tpmrm0` (`secure-world` and `ftpm` rows).

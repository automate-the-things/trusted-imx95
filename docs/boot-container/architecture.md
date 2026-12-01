# boot-container — architecture

> **Status: NORMATIVE** · Scope: trusted-imx95 `boot-container` · Last verified: 2026-11-12
> The detail of the `boot-container` row of [SPEC.md](../SPEC.md). Conflicts with SPEC.md are defects in this file.

Every statement below cites a document and section listed in [references/README.md](../references/README.md).
A fact the documents do not give is under [Missing](#missing); a choice not yet made is under
[Open questions](#open-questions). No vendor configuration value is restated here: the documents are cited by
revision and section.

## Problem

The platform image's boot container must be signed, and AHAB secure boot must verify the Cortex-M7 image of
trusted-firmware's `imx95` row as a signed container before it runs ([SPEC.md](../SPEC.md), `boot-container`
row). AN14471 is NXP's application note on signing AHAB containers with keys held in a hardware security module,
and it is the model for the custody of the signing keys (AN14471 §3.1, §3.6). This file states the design of the
boot flow, the container, its signing and the anti-rollback floor, and names what is not yet settled.

## Boot flow

- The FRDM-IMX95-PRO boots on the Cortex-M33 (UM12527 §2.3). The i.MX 95 on the board has Cortex-A55 cores, a
  Cortex-M33, a Cortex-M7, the EdgeLock secure enclave and an NPU (UM12527 §1.2, §2.1).
- The signed boot container sits on the board's default boot device, the eMMC; the boot media the board can
  select are in UM12527 §1.2, §2.3, §2.6, §2.9 and §2.10.
- The board's serial downloader mode and debug UARTs are described in UM12527 §2.3 and §2.19.
- The order in which the boot ROM loads and verifies the Cortex-M33, Cortex-M7 and Cortex-A55 images is not
  settled here (see [Missing](#missing)).

## AHAB container

- The boot container is an AHAB container; AN14471 describes signing AHAB containers with keys held in an HSM
  (AN14471 §3.1, §3.6).
- The container layout, its image types and cores, its offsets on each boot device, its fuse and software
  version fields and the SRK table digests follow IMX95RM Rev. 7 §13.5. The values the build uses are in the
  code and configuration under `scripts/ahab/` ([boot-image.md](boot-image.md)).
- Which fuse words hold the rollback floor and the key hashes is taken from the i.MX 95 Security Reference
  Manual (see [Missing](#missing)).

## Signing

- Containers are signed with keys held in an HSM, after AN14471's model for the custody of the signing keys
  (AN14471 §3.1, §3.6). Holding those keys is go-xkms's custody and is out of this file's scope.
- The signing tool is NXP's Secure Provisioning SDK (SPSDK), pinned with ECDSA P-384 for the i.MX 95 B0
  ([signing-pipeline.md](signing-pipeline.md)). NXP's Code Signing Tool 3.1.0 (CST_UG; its HSM back end,
  CST-HSM_UG) is the alternative ([references/README.md](../references/README.md), "Vendor SDKs and documentation
  online").
- The build never reads the Code Signing Tool from this repository: it takes the tool's directory from
  `CST_PATH`, and stops naming the variable when it is unset ([references/README.md](../references/README.md),
  "The Code Signing Tool in the build").
- The test-PKI boot image, its containers, inputs, pins and stand-ins are in
  [boot-image.md](boot-image.md) (provisional).
- The custody model is tested before any real HSM: `make ahab-hsm-test` signs the Cortex-M7 container
  through SPSDK's `proxy` signature provider with a test HSM that holds the private key and receives
  only a SHA-384 digest, never the container; the build holds public keys only
  ([signing-pipeline.md](signing-pipeline.md#hsm-custody-test)).
- `make integration-test-boot-container` runs the row's tests end to end
  ([signing-pipeline.md](signing-pipeline.md#row-end-to-end)).

## Anti-rollback floor

- The anti-rollback floor follows the EdgeLock enclave's monotonic counter (RM00284 §3.24) and the AHAB version
  field ([SPEC.md](../SPEC.md), `boot-container` row).
- The monotonic counter fuses are configured once (RM00284 §3.24); configuring them belongs to the
  `oem-key-provisioning` row of [SPEC.md](../SPEC.md).
- A key update and a key deletion each count as rollback-protected only when the enclave acknowledges both the
  strict-operation flag and the monotonic-counter flag for that operation. The two are independent requirements:
  an acknowledgement of one does not imply the other, and an operation acknowledged with only one of them is not
  rollback-protected (RM00284 §2.4.2; [SPEC.md](../SPEC.md), `secure-key-handling` row).
- The device's life cycle moves from OEM open to OEM closed through the enclave (RM00284 §3.23). What closing
  the life cycle changes for the verification of a container is not settled here (see [Missing](#missing)).

## Boundaries

- This repository builds the boot container of the platform image; go-trusted-platform's image pipeline never
  builds it ([SPEC.md](../SPEC.md), Boundaries).
- The Cortex-M7 image inside the container is trusted-firmware's `imx95` row; this file does not restate it
  ([SPEC.md](../SPEC.md), Boundaries).
- Signing-key custody (go-xkms), the `hsm-device-protocol`, the `device-lifecycle` and the `hsm-self-defence`
  rows are out of scope here ([SPEC.md](../SPEC.md), Features); `hsm-self-defence` is blocked on go-xkms and
  go-quicbaas and is only named.
- The CompuLab UCM-iMX95 material is reference only and is not cited for this device
  ([references/README.md](../references/README.md), "The device").

## Missing

- The i.MX 95 Security Reference Manual is not cited in this repository: which fuse words hold the rollback
  floor and the key hashes, and what the OEM closed life cycle enforces at boot.
- The System Manager documentation: how the Cortex-M33 boot hands over to the System Manager and to the
  Cortex-M7 image.
- The NXP Linux BSP documentation: how the Cortex-A55 images are placed in the container.
- The order in which the boot ROM loads and verifies the Cortex-M33, Cortex-M7 and Cortex-A55 images.

## Open questions

- How the anti-rollback floor is implemented on each of the two mechanisms, the enclave's monotonic counter and the
  AHAB version field (IMX95RM Rev. 7 §13.5), once the fuse word that holds the floor is settled. Both are
  required (SPEC.md, `boot-container` and `secure-key-handling` rows); neither is offered alone.
- When the life cycle is closed and where provisioning runs, under `oem-key-provisioning`
  ([SPEC.md](../SPEC.md)).

# secure-world — architecture

> **Status: NORMATIVE** · Scope: trusted-imx95 `secure-world` · Last verified: 2026-12-01
> The detail of the `secure-world` row of [SPEC.md](../SPEC.md). Conflicts with SPEC.md are defects in this file.

Every statement below cites a document and section listed in [references/README.md](../references/README.md).
A fact the documents do not give is under [Missing](#missing); a choice not yet made is under
[Open questions](#open-questions).

## Scope

[SPEC.md](../SPEC.md) (Boundaries, `secure-world` row, Release criteria) settles the secure world's scope:

- **Cortex-A55.** The secure world is Trusted Firmware-A (BL31) from NXP's `imx-atf`, at the revision the
  named NXP Linux BSP release carries (`bsp.lock`), and NXP's BSP OP-TEE OS, at the revision that same release
  carries. It is not this repository's own code: this repository configures it, builds it reproducibly, and puts
  its images in the boot container that AHAB verifies ([SPEC.md](../SPEC.md), `boot-container` row).
- **Trusted applications.** OP-TEE runs the PKCS#11 TA, which go-xkms's PKCS#11 backend uses, and hosts the
  firmware TPM TA, which Linux sees as `/dev/tpmrm0`. The firmware TPM has its own row, `ftpm`: the TA, the kernel
  driver, its NV storage, the EK and measured boot are designed in [ftpm/](../ftpm/README.md). Any custom TA is
  reached through `/dev/tee0`.
- **Linux.** go-trusted-platform and go-xkms run in Linux, on the Cortex-A55 cluster
  ([SPEC.md](../SPEC.md), `platform-image` row), and use TrustZone only through OP-TEE.
- **Cortex-M7.** trusted-firmware stays the Cortex-M (TrustZone-M) product; on the i.MX 95 that is the M7, with
  the firmware and board profile of its `imx95` row ([SPEC.md](../SPEC.md), Boundaries).
- **Cortex-M33.** The System Manager stays NXP's firmware; this repository holds only its configuration
  ([SPEC.md](../SPEC.md), `system-manager-config` row).
- **Enclave.** The EdgeLock secure enclave is the hardware root.

What the scope leaves in force or does not settle:

- Keys the fTPM and PKCS#11 TAs hold sit in OP-TEE's storage, not in the enclave. The `secure-key-handling` row
  still requires the board's keys to be generated and held in the enclave's key store and never to leave it in the
  clear (RM00284 §2.4, §3.2), so those keys are not where the board's enclave-held keys go.
- Whether the BSP release's `imx-atf` revision boots on the FRDM-IMX95-PRO is not confirmed here.
- No document in the references gives the i.MX 95's TrustZone configuration in full; see [Missing](#missing)
  ([references/README.md](../references/README.md), "Still missing").

## The cores

- The i.MX 95 on the FRDM-IMX95-PRO has Cortex-A55 cores, one Cortex-M33, one Cortex-M7, the EdgeLock secure
  enclave and the NPU (UM12527 §1.2, §2.1).
- The board boots on the Cortex-M33 (UM12527 §2.3). The Cortex-M33 runs NXP's System Manager, which stays NXP's
  code; this repository holds only its configuration ([SPEC.md](../SPEC.md), Boundaries, `system-manager-config`
  row).
- The Cortex-M7 runs the firmware of trusted-firmware's `imx95` row, with its `frdm-imx95-m7` board profile on
  that row's `cortex-m` port ([SPEC.md](../SPEC.md), Boundaries). AHAB secure boot verifies that image as a signed
  container before it runs ([SPEC.md](../SPEC.md), `boot-container` row).
- The Cortex-A55 cluster runs the platform image's Linux side, which runs xkmsd from go-xkms
  ([SPEC.md](../SPEC.md), `platform-image` row).
- The debug UARTs are described in UM12527 §2.19.
- The processor data sheet refers to IMX95RM for the programming model (IMX95CEC;
  [references/README.md](../references/README.md), "NXP documents"). The TrustZone outline is in IMX95RM Rev. 7
  §16.2.8.

## The EdgeLock secure enclave

- The board's keys are generated and held in the enclave's key store and never leave it in the clear
  (RM00284 §2.4, §3.2).
- A key store update counts only after an operation with the strict-operation flag is acknowledged
  (RM00284 §2.4.2). The acknowledgement alone does not show that the monotonic counter advanced. The caller must
  treat every counter warning as a failure and confirm that the counter split is configured and that the enclave
  acknowledged both the strict-operation flag and the monotonic-counter flag for the same update before it treats
  an update as committed
  ([secure-key-handling/architecture.md](../secure-key-handling/architecture.md#key-store-rollback-protection)).
- Signing, data storage and attestation are services of the enclave's HSM API (RM00284 §3.4, §3.8, §3.12).
- The Generic Crypto APIs are not available on the i.MX 95 (RM00284 §3.45).
- The device's life cycle moves from OEM open to OEM closed through the enclave (RM00284 §3.23).

The Cortex-A55 Linux side calls the HSM API
([secure-key-handling/architecture.md](../secure-key-handling/architecture.md#the-calling-side)). Which security
state on the Cortex-A55 opens a session to the enclave is not given by RM00284 as cited here.

## The SE051 secure element

The board also carries an NXP SE051 secure element (UM12527 §1.1, §1.5, §2.5). Its documentation is missing, and
whether it holds any key, or which world reaches it, is open ([SPEC.md](../SPEC.md), `secure-key-handling` row).

## What trusted-firmware's `imx95` row assumes

trusted-firmware's `imx95` row states what its Cortex-M7 firmware assumes of the board's secure world and of the
enclave key tier; that row is the authority and this file does not restate it. This repository records one
consequence of it: the board's keys stay in the enclave's key store as that row requires of the key tier
([SPEC.md](../SPEC.md), `secure-key-handling` row). The firmware split between this repository and that row is in
[Scope](#scope).

## Boundaries

- The System Manager on the Cortex-M33 is never replaced ([SPEC.md](../SPEC.md), Boundaries).
- The secure world never defines the wire protocol or implements xkmsd: go-xkms owns both
  ([SPEC.md](../SPEC.md), Boundaries).
- Device enrollment, the device registry and attestation verification are go-trusted-platform's and go-xkms's
  ([SPEC.md](../SPEC.md), Boundaries); the enclave's attestation service is the device side
  ([SPEC.md](../SPEC.md), `device-lifecycle` row; RM00284 §3.12).
- The CompuLab UCM-iMX95 material is reference only and is not cited for this device
  ([references/README.md](../references/README.md), "The device").

## Missing

- The i.MX 95 Security Reference Manual: the boot ROM's hand-off to each core and its security state, and the
  fuses that lock the configuration ([SPEC.md](../SPEC.md), `secure-world` row;
  [references/README.md](../references/README.md), "Still missing").
- The System Manager documentation: whether the System Manager assigns cores, memory or peripherals to a security
  state, and how ([SPEC.md](../SPEC.md), `system-manager-config` row).
- The NXP Linux BSP documentation: what secure-world software NXP's Linux BSP runs on the Cortex-A55, and the
  interface between it and Linux ([SPEC.md](../SPEC.md), `platform-image` row).
- The OP-TEE configuration that enables the PKCS#11 TA; the firmware TPM TA's configuration and revision are the
  `ftpm` row's ([ftpm/](../ftpm/README.md)).
- Which security state may open an enclave session, and whether the enclave distinguishes callers by core or
  security state: not in the RM00284 sections cited in [SPEC.md](../SPEC.md).
- The SE051 documentation ([SPEC.md](../SPEC.md), `secure-key-handling` row).

## Open questions

- The SE051's role beside the enclave, and whether it holds any key ([SPEC.md](../SPEC.md),
  `secure-key-handling` row).

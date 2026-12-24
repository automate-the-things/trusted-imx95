# secure-world — architecture

> **Status: NORMATIVE** · Scope: trusted-imx95 `secure-world` · Last verified: 2026-12-01
> The detail of the `secure-world` row of [SPEC.md](../SPEC.md). Conflicts with SPEC.md are defects in this file.

Every statement below cites a document and section listed in [references/README.md](../references/README.md).
A fact the documents do not give is under [Missing](#missing); a choice the owner has not yet made is under
[Open questions](#open-questions).

The host-side check of a captured board boot against the pinned build (step (c)) is [board-check.md](board-check.md).

## Scope

The owner's decision recorded in [SPEC.md](../SPEC.md) (Boundaries, `secure-world` row, Release criteria) settles the secure world's scope:

- **Cortex-A55.** The secure world is Trusted Firmware-A (BL31) from NXP's `imx-atf`, at the revision the
  named NXP Linux BSP release carries (the owner's decision, `bsp.lock`), and NXP's BSP OP-TEE OS, at the revision that same release
  carries. It is not this repository's own code: this repository configures it, builds it reproducibly, and puts
  its images in the boot container that AHAB verifies ([SPEC.md](../SPEC.md), `boot-container` row).
- **Trusted applications.** OP-TEE runs the PKCS#11 TA, which go-xkms's PKCS#11 backend uses, and hosts the
  firmware TPM TA, which Linux sees as `/dev/tpmrm0`. By the owner's decision the firmware TPM has its own row, `ftpm`: the TA, the kernel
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
  ([references/README.md](../references/README.md), "Missing documents").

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
  [references/README.md](../references/README.md), "NXP documents"). The design's secure/non-secure split
  rests on IMX95RM §16.2.8.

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
state on the Cortex-A55 opens a session to the enclave is not given by RM00284 as cited here, and is an open question for the owner ([SPEC.md](../SPEC.md), `secure-key-handling` row).

## The SE051 secure element

The board also carries an NXP SE051 secure element (UM12527 §1.1, §1.5, §2.5). Where to get its
documentation is listed in [references/README.md](../references/README.md). Whether it holds any key, or which world
reaches it, is an open question for the owner ([SPEC.md](../SPEC.md), `secure-key-handling` row).

## What trusted-firmware's `imx95` row assumes

trusted-firmware's `imx95` row states what its Cortex-M7 firmware assumes of the board's secure world and of the
enclave key tier; that row is the authority and this file does not restate it. This repository records one
consequence of it: the board's keys stay in the enclave's key store as that row requires of the key tier
([SPEC.md](../SPEC.md), `secure-key-handling` row). The firmware split between this repository and that row is in
[Scope](#scope).

## Security constraints

These are this project's design constraints for the secure world, not vendor statements. A build, image or board
step that breaks one stops; none of them is waived for a test.

### Memory isolation

- The A55 secure window (`SM_SECURE_BASE` to `SM_SECURE_END`, [build.md](build.md#the-pins)) lies outside every
  DDR range a non-secure agent, a non-secure DMA master or another domain may write. TF-A does not check this, so the
  build checks do ([build.md](build.md#the-pins)).
- Write access of the `V2X` domain into the window is removed by System Manager patch 0003, which splits that
  domain's DDR grant around the window; `scripts/sm-grants-check.sh --secure-window`, run by `scripts/sm-build.sh` on
  every System Manager build, fails a configuration in which any DDR grant other than the `AP-S` agent's overlaps the
  window. The patch is proposed, pending owner question 280.
- The BL32 window lies inside the secure window. The four places that name it (the lock's `BL32_BASE`/`BL32_SIZE`,
  OP-TEE's `CFG_TZDRAM_START`/`CFG_TZDRAM_SIZE`, the System Manager's `AP-S` DDR grant and the boot container's load
  addresses) agree, and a build that finds them different fails. An OP-TEE built outside NXP's tree sets
  `CFG_TZDRAM_START` and `CFG_TZDRAM_SIZE` explicitly.
- After boot the A55 MMU keeps the secure/non-secure split (IMX95RM §16.2.8).
- Which masters and memories the i.MX 95's TrustZone configuration makes secure is checked against no vendor
  document. This is an open finding: the reference that gives that configuration is missing ([Missing](#missing)).
- DRAM has no protection here against cold-boot reads or bus probing (IMX95RM §16.4), so the board's keys
  stay in the enclave, never in DRAM-backed OP-TEE state. The fTPM's identity keys do live in OP-TEE (row `ftpm`), and
  have no protection against these attacks.
- Every Linux DMA master stays in the A55 non-secure domain. The kernel command line never sets
  `iommu.passthrough=1`: `scripts/dma-posture-check.py` checks the kernel configuration, the device tree and a
  command line ([dma-posture.md](dma-posture.md)), and `scripts/platform-image-dt-check.sh` runs it on every blob of
  an image's deploy directory.
- Every DMA master behind the SMMU has an `iommu-map` entry, which `scripts/dma-posture-check.py` checks
  (`dt-master`). Requester ID `0x8` of `rcec@1,0` on the NETC bus is in no entry. This is an open finding, named in
  `platform-image/dt-open-findings.txt`, which `scripts/platform-image-dt-check.sh` reads and reports as open in place
  of a failure until a capture shows whether the collector issues DMA; no stream ID is guessed
  (accepted, owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as written).
- Unused PCIe and M.2 slots are disabled in the device tree. This is an open finding: which slots the product uses
  is not decided, and the device tree keeps the BSP's enablement.

### The System Manager as the control point

- The System Manager configuration is the one place where SCMI rights and TRDC access are set. It changes only through
  a System Manager rebuild and a re-signed boot container.
- The `AP-S` agent never holds Cortex-M7 control (`LMM_*`, `CPU_M7P`, `PD_M7`, `BASE_AGENT` over the M7); the build
  checks its grants against `system-manager/ap-s-grants.txt`. The `AP-NS` agent never holds the A55 CPUs, the ARM PLL,
  the secure messaging units (MU1, the ELE MUs the secure side uses) or any part of the secure window.
- If only the secure world or the M7 calls the enclave, the enclave's messaging units are removed from `AP-NS` (proposed, pending
  owner questions 279 and 290).

### Cortex-M7 boundary

- The M7's DDR is outside every non-secure A55 grant.
- Linux holding notify-only SCMI rights over the M7 does not stop the TF-A SiP calls that start, stop or reset the M7
  or another logical machine ([build.md](build.md#bsp-only-tf-a-services)). The M7 counts as controlled by the System
  Manager alone only once those SiP calls are removed, or restricted and tested. This is an open finding: the pinned
  `imx-atf` compiles those calls in with no make switch, and no board test has shown them refused. The pinned source
  stays as it is, and the control is the System Manager's grants: the `AP-S` agent, through which BL31 makes those
  calls, holds no Cortex-M7 control, which `scripts/sm-grants-check.sh --ap-s`, run by `scripts/sm-build.sh` on every
  System Manager build, checks. A negative test on the board runs only when losing the running M7 is acceptable
  (accepted, owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as written).
- Messages between the A55 and the M7 over shared memory: every descriptor lies inside the shared pool with a fixed
  size; the receiver copies a message before parsing it and never parses security data in place; ring indices and
  counts are bounded; the resource table is not read after the M7 starts; the shared window holds no secret and a
  buffer is cleared on release; the format is versioned with explicit lengths. A CRC is not authentication. The
  shared window is kept as small as the traffic needs (proposed, pending owner question 278).

### Debug lockdown

- A debug certificate is never issued for the all-zero UUID. Each one names a single device UUID and opens the fewest
  debug domains it needs (AN14579 Rev. 1.0 §2, §3.3). Issuing one is an SRK-key operation, held to the same custody as
  signing.
- A production image ships no System Manager monitor: its build sets the monitor off explicitly rather than relying on
  a default. The development build's monitor setting ([system-manager-config/build.md](../system-manager-config/build.md))
  is not a production setting: a build with the monitor is never signed with the production key (accepted, owner
  questions 260, 270 and 296, answered in [plan 379](../plans/379.md#open-questions), Q2). The debug domain of the
  shipped System Manager is still open (owner question 281).
- Production U-Boot prints output only: no interactive shell, and no fuse or `ahab_close` commands (proposed,
  pending owner questions 71, 72 and 169).
- No signed software reopens debug.
- Debug-disable fuses, the OEM locked state and field return are irreversible (life-cycle states: IMX95RM §16.2.2)
  and are never set without the owner's explicit approval. Development boards stay OEM open (proposed, pending owner question 82).

### TF-A release settings

BL31's build posture: [tfa-posture.md](tfa-posture.md). The offline checks of the Linux side of the secure window and
of the SMMU in front of the DMA masters: [linux-reservations.md](linux-reservations.md) and
[dma-posture.md](dma-posture.md).

- BL31 for a release is built with `DEBUG=0`, `LOG_LEVEL` 20 or lower, `ENABLE_ASSERTIONS=1`, `HARDEN_SLS=1` and
  `SEPARATE_CODE_AND_RODATA=1`, and SDEI stays off. `scripts/tfa-posture-check.py --make-db`, run by
  `scripts/secure-world-build.sh` on make's database of the `bl31` line, stops the build when one is not met.
- BL31 is built with `ENABLE_STACK_PROTECTOR=strong` once the i.MX 95 port supplies a canary source; until then the
  stack protector is off and that is an open finding, the one setting `scripts/tfa-posture-check.py --make-db`
  accepts as open, by name.
- U-Boot SPL is built with `CONFIG_AHAB_BOOT`; without it the second container loads unverified.
- The boot container's load addresses match `BL31_BASE`, `BL32_BASE` and the secure window.
- OP-TEE is at 4.11.0 or carries the fixes for CVE-2026-33317, CVE-2026-41434, CVE-2026-42546 and CVE-2026-53763;
  until then those are treated as open. Each build checks the fetched OP-TEE tree for those fixes with
  `scripts/optee-cve-check.py` and records the result in `build-info.txt`. On the pinned commit all four are an open
  finding ([optee-cves.md](optee-cves.md)); it closes with the NXP release carrying OP-TEE 4.11.0, taken with the
  baseline choice, with no private backport patches (accepted, owner decision 1873, queue items 456 and 471).
- The upstream OP-TEE driver path that handles enclave ECC keys in plain text stays disabled: enclave keys never leave
  the enclave in the clear.

### Firmware update and rollback

- The update unit is the whole second container.
- A container's software version alone is not rollback protection; rollback of the second container stays open until a
  committed version floor exists.
- Committing a fuse version floor (`ahab_commit`) is irreversible and is never scripted; each commit needs the owner's
  explicit approval (proposed, pending owner questions 2, 25 and 39).
- RPMB has one owner. The SPL rollback index and OP-TEE's RPMB file system are not used together (proposed, pending
  owner question 235).

### OP-TEE storage and TAs

- No RPMB key is programmed before the life-cycle close, and nothing a production device must keep in the field is
  written to OP-TEE secure storage before it; programming the RPMB key is a provisioning-station step
  ([ftpm/README.md](../ftpm/README.md#nv-storage)). The order, after the close and at the station, is settled (owner
  question 230; [SPEC.md](../SPEC.md), row `ftpm`). Who writes the key, and how, is open (owner question 229), and the
  rule on what may be stored before the close is proposed. This does not forbid the fTPM's persistent NV on development
  boards, which stay OEM open: [SPEC.md](../SPEC.md) (row `ftpm`) keeps it in OP-TEE secure storage on the REE file
  system, with no rollback protection, and a full-image flash erases it.
- `CFG_RPMB_WRITE_KEY` and `CFG_RPMB_TESTKEY` are development settings only.
- The default TA signing key is never deployed. A production build embeds only the TA public key; the private key stays
  in go-xkms custody.
- OP-TEE derives its hardware unique key from the enclave (OP-TEE 4.9.0 or later); a constant-key fallback is never
  built, since it leaves stored objects copyable between devices (proposed, pending owner question 195).
- REE FS storage alone has no rollback protection. A TA counts as revoked only after its successor has loaded and the
  new version floor has persisted in storage with rollback protection (RPMB); a floor kept on the REE file system alone
  can be rolled back with it, and revokes nothing.
- The board's keys of the `secure-key-handling` row stay in the enclave's key store
  ([secure-key-handling/](../secure-key-handling/architecture.md)): none is kept in OP-TEE storage, and none moves into
  the fTPM or PKCS#11 TAs. The fTPM's own keys are not board keys: its endorsement key and any attestation key are the
  device's TPM identity, and [SPEC.md](../SPEC.md) (row `ftpm`) places them in OP-TEE storage. A TA's confidentiality holds only once the secure window is locked.

### Trusted time

- `AP-NS` holds no right to set the RTC, the M7 refuses RTC set requests from Linux, and no secure-world handler sets
  the RTC for a normal-world caller (proposed, pending owner question 286).
- A time floor is kept only in storage with proven rollback protection, never by advancing a fuse counter. The NTS-KE
  bootstrap does not depend on that floor.
- A signed time counts as current only when it answers a device challenge within a bounded interval. Attestation
  freshness uses a verifier nonce, not device time.
- A CRL number is a rollback check, not proof of freshness; `nextUpdate` needs trusted time. Signatures are checked at
  the RFC 3161 `genTime`.
- Time checks made in Linux are not protected against root; this stays open.

### Board checks

Board checks of the secure world are read-only. Nothing changes a fuse, the life cycle, RPMB or tamper settings to test
anything; such a change needs the owner's explicit approval first.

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
  [references/README.md](../references/README.md), "Missing documents").
- From the System Manager documentation, whose source [references/README.md](../references/README.md) lists:
  whether the System Manager assigns cores, memory or peripherals to a security state, and how
  ([SPEC.md](../SPEC.md), `system-manager-config` row).
- From the NXP Linux BSP documentation (UG10163, UG10164, listed there too): what secure-world
  software NXP's Linux BSP runs on the Cortex-A55, and the interface between it and Linux ([SPEC.md](../SPEC.md), `platform-image` row).
- Which security state may open an enclave session, and whether the enclave distinguishes callers by core or
  security state: not in the RM00284 sections cited in [SPEC.md](../SPEC.md).
- What the SE051 offers beside the enclave: its documentation, whose source
  [references/README.md](../references/README.md) lists, is not used here ([SPEC.md](../SPEC.md), `secure-key-handling` row).

## Open questions

These are the owner's.

- The SE051's role beside the enclave, and whether it holds any key ([SPEC.md](../SPEC.md),
  `secure-key-handling` row).

# platform-image — architecture

> **Status: NORMATIVE** · Scope: trusted-imx95 `platform-image` · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

This page gives the design of the SPEC row [`platform-image`](../SPEC.md#features), whose status is `in progress`. A fact
that no cited document gives is under [Missing](#missing). A rule marked "open" is a proposal that the owner has not
decided and is not in force yet; the mark names its entry under [Open questions](#open-questions). To build, write and check an image, read the operator guide, [user.md](user.md);
every command is in [cli.md](cli.md).

## Sources

Board facts come from the citations of docs/SPEC.md to the FRDM-IMX95-PRO board user manual, UM12527 Rev. 1.0: §1.2,
§2.3, §2.6, §2.9 and §2.10 in the row `platform-image`, and §2.1 in Purpose. The vendor documents are
listed in [references/README.md](../references/README.md), "NXP documents".

## The problem

The FRDM-IMX95-PRO needs a Linux image built in this repository, which go-trusted-platform is to provision and attest
(docs/SPEC.md, Features, `platform-image`; Boundaries). Nothing attests the board until the rows `ftpm` and
`device-lifecycle` ship (docs/SPEC.md). The board's image is built here, never by
go-trusted-platform's image pipeline (docs/SPEC.md, Boundaries).

## The device the image runs on

- The board is the NXP FRDM-IMX95-PRO, built on the i.MX 95 (docs/SPEC.md, Purpose;
  [references/README.md](../references/README.md), "The device").
- The Linux image runs on the Cortex-A55 side; xkmsd from go-xkms runs on that Linux side (docs/SPEC.md, Purpose;
  Features, `platform-image`).
- The System Manager stays NXP's; this repository holds only its configuration (docs/SPEC.md, Boundaries; Features,
  `system-manager-config`).

## Boot devices

The SPEC row names the board's default boot device and its alternatives, and the board's boot-mode selection
(docs/SPEC.md, Features, `platform-image`; Interfaces). This document does not restate them.

- The signed boot container sits on the default boot device (docs/SPEC.md, Interfaces). Its signing and verification
  are the `boot-container` row's, not this row's (docs/SPEC.md, Features, `boot-container`).
- The eMMC's layout is in [emmc-layout.md](emmc-layout.md). The microSD gets the same `.wic` disk image. The serial
  NOR's layout is under [Missing](#missing).
- Two routes boot the image on a board without writing the eMMC ([board-boot.md](board-boot.md#boot-routes)). Route
  `ram` starts it from RAM with the bundle of `make platform-image-ram-bundle`. Route `media` boots it from a
  removable microSD.
- `make platform-image-write-sd` writes the microSD (`scripts/platform-image-write-sd.sh`). It writes only a whole
  disk that is an SD card or that the kernel reports removable. It refuses an eMMC, a partition, a read-only device,
  a device in use, and an image whose SHA-256 is not the one `SHA256SUMS` lists. It reads the image back after
  writing.
- A test image boots from a removable microSD or by serial download to RAM, for observation only. Neither route
  writes the eMMC boot partitions or any fuse.
- Writing this image to the eMMC, its boot partitions or its user area, is scripted nowhere and waits on the owner
  (open: [Writing the eMMC](#open-questions)). [Board rescue](../../scripts/board-rescue/README.md) does write
  the eMMC, but only to restore a stock backup.

## Component boundaries

| Piece | Owner | Source |
|---|---|---|
| The Linux image and its build | This repository; how it is built is the owner's decision | docs/SPEC.md, Boundaries; Release criteria |
| The boot container and its signing | This repository, row `boot-container` | docs/SPEC.md, Features, `boot-container` |
| The System Manager configuration | This repository, row `system-manager-config`; the System Manager itself is NXP's | docs/SPEC.md, Boundaries |
| xkmsd and the wire protocol | go-xkms, running xkmsd on the board's Linux side | docs/SPEC.md, Boundaries |
| Provisioning, enrollment and attestation of the device and its image | go-trusted-platform | docs/SPEC.md, Boundaries; Features, `device-lifecycle` |
| The Cortex-A55 secure world: TF-A (NXP's `imx-atf`) and the BSP's OP-TEE | This repository configures and builds it | docs/SPEC.md, Boundaries; Release criteria |
| The Cortex-M7 firmware and its board profile | trusted-firmware's `imx95` row | docs/SPEC.md, Boundaries; Release criteria |

## The build

The image is built as [build.md](build.md) has it: every choice there is a provisional default
(open: [Build system and build choices](#open-questions)), and the inputs are pinned in
`platform-image/manifest.lock`, which this document does not restate. On a build host, both images, the production
image and the debug image, have been built ([real-build-checks.md](real-build-checks.md); build.md, "Verified and not
verified"), and the two builds of a `--repro` run are identical (build.md, "Reproducibility status"). The checkers'
results on real builds, with their findings, are in [real-build-checks.md](real-build-checks.md);
`make platform-image-audit OUT=<dir>` runs every checker on one output directory
([build.md](build.md#all-checkers-on-one-output-directory)). The image is unsigned (build.md, "Reproducibility
status").

## Data flow

The image reaches the board on one of its boot devices and boots from it, from the default boot device unless the
boot mode selects another (docs/SPEC.md, Features, `platform-image`). After boot, go-trusted-platform's control plane
is to provision, enroll and attest the device and its image; that is the row `device-lifecycle`
(docs/SPEC.md, Features). The routes from RAM and from a removable microSD are in
[board-boot.md](board-boot.md#boot-routes); writing the eMMC and the update path are under [Missing](#missing).

## Trust boundaries

- AHAB secure boot authenticates the signed boot containers only. The guarantee docs/SPEC.md gives (Features,
  `boot-container`) is that the Cortex-M7 image is verified as a signed container before it runs. Verification of
  the kernel (an AHAB OS container or a signed FIT) and the integrity of the root filesystem (dm-verity) need
  separately configured controls and are **unresolved**: see TH1 in the [threat model](../threat-model.md).
  Boot-container authentication is not verification of the Linux image.
- go-trusted-platform is to attest the image, in this order: the EdgeLock enclave's attestation, then endorse-01
  certifies the fTPM's endorsement key (EK), then enroll-01, then device-attest-01 in `tpm` format (docs/SPEC.md,
  Features, `device-lifecycle`). None of it runs yet. What is still open is under
  [Enclave attestation](#open-questions).
- Keys stay in the EdgeLock secure enclave's key store (docs/SPEC.md, Features, `secure-key-handling`); the image
  holds no key in the clear.

## Security constraints

These are this project's design constraints for the platform image, not vendor statements. Where a constraint is not
met yet, it says so; an unmet constraint is an open finding, never a waived one. The secure-world constraints on
U-Boot SPL, debug and the second container are in [secure-world/architecture.md](../secure-world/architecture.md#security-constraints).

### Debug and production images

- The debug image (shells, debug tools, a package manager) is separate from the production image and never holds
  production keys ([build.md](build.md#the-image-recipes)) (open:
  [Separate debug image](#open-questions)). A debug image is never shipped as a product image.
- The production image is built from pinned inputs only, and its root file system is mounted read-only (open:
  [Production root file system](#open-questions)).

### Kernel and userspace hardening

- Root, and any compromised service, must not be able to read kernel memory, load unsigned kernel code or replace the
  running kernel. The kernel is therefore built without `/dev/mem`, `/dev/port` and kexec
  ([build.md](build.md#kernel-hardening-fragment)), and a release also needs kernel lockdown enabled early in
  confidentiality mode and module signatures enforced (open:
  [Lockdown and module signatures](#open-questions)). Lockdown and enforced module signatures are not set yet: until
  they are, no release may claim that root cannot change the running kernel.
- The module signing key is held offline (in the HSM), never on a build host; the release's public certificate is a
  pinned build input. A signing key generated per build is not used (open: [Module signing key](#open-questions)).
- xkmsd runs confined by its systemd sandbox, as an unprivileged user, with an empty capability set
  ([xkmsd.md](xkmsd.md#the-on-target-check)).

### Boot chain

- The boot containers are signed in a separate step after the build, with keys held in the HSM, never on a build host
  ([build.md](build.md#build-system-choices)). A container built without the enclave firmware
  (imx-mkimage's `_no_ahabfw` targets) is for development only. Signing as a separate step is
  open: [Signing step](#open-questions).
- The Cortex-M7 image sits inside the signed boot container, so that AHAB checks it before it runs (open:
  [Cortex-M7 image](#open-questions)).
- The product U-Boot verifies what it loads with AHAB container checks. Its stored U-Boot environment is open
  ([U-Boot environment](#open-questions)); its U-Boot command prompt is open ([U-Boot prompt](#open-questions)); the
  boot paths and commands it keeps are open ([U-Boot boot paths and commands](#open-questions)). Whatever is chosen,
  a check that an environment variable can switch off is not trusted.
- A writable environment that can change the boot command is not a production setting (open:
  [U-Boot environment](#open-questions)).
- The product U-Boot carries no fastboot, serial-download, fuse or storage-write commands (open:
  [U-Boot boot paths and commands](#open-questions)); `uuu` and fastboot are factory and development paths only.
- The kernel authentication method is open ([Kernel authentication](#open-questions)). The candidate here signs the
  kernel image, device tree and initramfs as a FIT configuration, not as single images. The dm-verity root hash for the
  root file system comes from that signed configuration. Both are **unresolved** today (see [Trust boundaries](#trust-boundaries)).
- A board that boots while OEM open is not proof that its signatures are correct: an open part ignores every
  authentication error (IMX95RM §13.17). Verification of a signed image on an open board requires an empty enclave
  event log.
- The enclave's glitch, voltage, clock and temperature detector settings are signed into the boot container. Their
  values are chosen together with the `hsm-self-defence` row and are never left at a default by omission (open:
  [Enclave detector settings](#open-questions)).

### Updates and rollback

These rules are not met yet: the image has no update path ([Missing](#missing)).

- An update's signature is verified before anything is written to the device. The device first checks the release
  statement, which is hybrid by default, and then the updater, RAUC, checks its bundle. The update signing key is held
  in go-xkms's hardware, signs updates only, and is separate from the SRK keys. An update is signed and not encrypted;
  it holds no secret, and it travels over TLS 1.3.
- One update signature covers the whole release as a single unit, so parts signed separately cannot be combined into a
  release that was never built.
- An update never leaves the device without a bootable image: the disk holds two systems, an update writes the one that
  is not running, and the previous good image stays bootable until the new one has booted and been marked good. The new
  one is started once and is marked good only after the control plane has appraised it.
- An update never writes `xkms-state` or `tee-data`.
- Downgrades are refused. AHAB's version check covers the boot containers only, so the kernel and root file system need
  their own rollback rule. That rule is a boot-time floor kept in RPMB, in the rollback index of OP-TEE's own
  `ta/avb`: U-Boot starts no system below it, and it rises only after the new image is marked good. The install step
  refuses a downgrade as well. A board whose RPMB key is not written gives no rollback protection and reports that.
- The boot script and environment may only choose among images that have been verified; they never select an image
  that skipped verification.
- The update path stores the order of the two systems and their tries in the U-Boot environment, and nothing else.
- The boot container is updated in two copies, one in `boot0` and one in `boot1`, never both at once. The boot ROM's
  fallback to a secondary container set (IMX95RM §13.3.2, §13.12.2, §13.13.10) starts the other copy. Until a test
  board has shown that fallback, the boot container is not updated in the field. The first write of each copy needs the
  owner's explicit approval.

### Irreversible steps

- Committing a version floor (`ahab_commit`) happens only after the new image has booted and been marked good, never
  at install time, never automatically and never from a script, and each commit needs the owner's explicit approval
  ([secure-world/architecture.md](../secure-world/architecture.md#firmware-update-and-rollback)) (open:
  [Version floor commit](#open-questions)).
- `fuse_version` stays at 0 in every container until the anti-rollback fuse map and its capacity are known. A
  container's fuse version must not be below the fused value, which has 16 monotonic bits; the manual does not say
  which fuse word holds them (IMX95RM §13.5). Each step of the floor uses fuses that cannot be recovered (open:
  [Fuse version](#open-questions)).
- Life-cycle close is irreversible and is done only at the provisioning station with the owner's approval
  ([oem-key-provisioning/architecture.md](../oem-key-provisioning/architecture.md#life-cycle-close)). Nothing in
  this row writes a fuse, the life-cycle state or an RPMB key ([emmc-layout.md](emmc-layout.md#board-steps)).

### Build inputs and outputs

- Every input is pinned by commit hash, not by tag, and checked against the lock before a build
  ([build.md](build.md#what-is-in-the-tree)) (open: [Input pinning](#open-questions)). A prebuilt binary
  input that cannot be rebuilt is pinned by digest and listed in the SBOM.
- The reproducibility check compares unsigned artefacts; a signature is checked on its own, since a signature need not
  be byte-identical across signings.
- The image carries vendor firmware that may not be redistributed, so built images and build caches stay private.
- Each released image's SBOM is kept with it and tied to the image digest (open: [SBOM and image digest](#open-questions)).

## What this row does not do

- It does not build the image with go-trusted-platform's image pipeline (docs/SPEC.md, Boundaries).
- It does not implement xkmsd or define the wire protocol: go-xkms owns both (docs/SPEC.md, Boundaries).
- It does not use the CompuLab Yocto image in `resources/` as the device's image: that image is reference material
  for another i.MX 95 board ([references/README.md](../references/README.md), "CompuLab reference material";
  docs/SPEC.md, Boundaries).
- It does not choose a build system: the build is the owner's decision and is under
  [Open questions](#open-questions) (docs/SPEC.md, Release criteria). The provisional default is in [build.md](build.md).

## Missing

- **The layout of the image on the serial NOR** is given by no document here. The part is a W25Q512NWEIQ (U16) on the
  FlexSPI/XSPI bus; the microSD socket J1 is on uSDHC2 (UM12527 §2.6, §2.10).
- **The i.MX 95 Security Reference Manual** is missing ([references/README.md](../references/README.md)). The boot
  ROM behaviour the design relies on is cited at IMX95RM §13.3 and IMX95RM §13.12.2. What the ROM enforces in each
  life-cycle state needs the Security Reference Manual.
- **The image's partition layout** is put together, region by region and with its sources, in
  [emmc-layout.md](emmc-layout.md) (open: [Partition layout](#open-questions)).
- **The update and rollback path** is given by no document in [references/](../references/README.md). Slices 24 to 29 of
  [plan 204](../plans/204.md#update-path) build it.
- **Writing the image to the eMMC**, its boot partitions or its user area, is given by no document and scripted
  nowhere: it waits on the owner's answers ([Writing the eMMC](#open-questions)). The RAM and microSD
  routes are in [board-boot.md](board-boot.md).
- **A boot on a board**: the image has not yet booted by any route. The on-target check
  (`make platform-image-target-check`) and the console-log check (`make platform-image-bootlog-check`,
  [board-boot.md](board-boot.md#the-console-log-check)) have run against fixtures only.

## Open questions

The owner has not decided these points; this document answers none of them. Each entry gives what is proposed and what
the answer decides. An entry that says "built" describes what the tree does today, which is not an approval.
[owner-questions.md](../owner-questions.md) holds the questions of every feature, with a recommendation where there is
one ([platform image](../owner-questions.md#platform-image), [boot container](../owner-questions.md#boot-container)).

The build and the images:

- **Build system and build choices.** Proposed: the provisional defaults of [build.md](build.md), which are built. The
  answer decides how the platform image is built (#14). The CompuLab Yocto image is reference only (docs/SPEC.md,
  Release criteria). [Plan 377](../plans/377.md#owner-questions) records the BSP release as confirmed, while the
  `secure-world` row of docs/SPEC.md still calls it provisional.
- **Separate debug image.** Proposed: the debug image is separate from the production image and never holds production
  keys. Built: there are two image recipes. The answer decides whether a debug image exists beside the product image.
- **Production root file system.** Proposed: the production image is built from pinned inputs only, and its root file
  system is mounted read-only. Built: both; dm-verity is not. The answer decides how the integrity of the root file
  system is protected.
- **Input pinning.** Proposed: every input is pinned by commit hash and checked against the lock before a build. Built:
  `platform-image/manifest.lock` and its check. The answer decides whether that stays the rule for every input.
- **SBOM and image digest.** Proposed: the SBOM of each released image is kept with it and tied to the image digest.
  The answer decides how an SBOM is bound to its image.

Kernel hardening:

- **Lockdown and module signatures.** Proposed: a release has kernel lockdown enabled early in confidentiality mode and
  enforces module signatures. Neither is set yet. The answer decides the lockdown mode and whether an unsigned module
  is refused.
- **Module signing key.** Proposed: the key is held offline in the HSM, the public certificate is a pinned build input,
  and no key is generated per build. The answer decides where the key is kept and who can sign a module.

Boot chain:

- **Signing step.** Proposed: the boot containers are signed in a separate step after the build. Built: the build signs
  nothing. The answer decides whether signing stays outside the build.
- **Cortex-M7 image.** Proposed: the image sits inside the signed boot container. Built:
  `scripts/ahab/m7-container.yaml`. That AHAB verifies it as a signed container before it runs is in the
  `boot-container` row of docs/SPEC.md and is not open. The answer decides whether it is in the boot container or
  loaded later, and which agent loads it.
- **U-Boot environment.** Proposed: a writable environment that can change the boot command is not a production setting.
  The update path stores two values there, the order of the two systems and their tries
  ([Updates and rollback](#updates-and-rollback)). The answer decides whether any other variable can be changed.
- **U-Boot prompt.** No rule is proposed here. The answer decides whether the product U-Boot gives a command prompt.
- **U-Boot boot paths and commands.** Proposed: no fastboot, serial-download, fuse or storage-write commands in the
  product U-Boot. The answer decides which boot paths and commands it keeps.
- **Kernel authentication.** Candidate: a signed FIT configuration that covers the kernel image, device tree and
  initramfs and carries the dm-verity root hash. The answer decides how the kernel is verified before it starts.
- **Enclave detector settings.** Proposed: the values are chosen together with the `hsm-self-defence` row and are never
  left at a default by omission. The answer decides the values that are signed into the boot container.

Updates and rollback:

- **Version floor commit.** Proposed: the floor is committed only after the new image has booted and been marked good,
  and never automatically. The answer decides when the floor is raised and by whom. No commit happens without the
  owner's explicit approval, whatever the answer.
- **Fuse version.** Proposed: `fuse_version` stays at 0 in every container until the anti-rollback fuse map and its
  capacity are known. The answer decides when the fuse version is first raised and what one step of it stands for.

Storage and attestation:

- **Partition layout.** Proposed: the layout of [emmc-layout.md](emmc-layout.md). Built: the image's `.wic` file follows
  it. The answer decides the partitions of the product image.
- **Writing the eMMC.** Nothing in this row writes the eMMC. The answers decide the production boot medium, and whether
  the image is written to the eMMC user area ([emmc-layout.md](emmc-layout.md#open-questions)).
- **Enclave attestation.** No design is proposed here. The answer decides the root the attestation chains to, how it
  binds the fTPM's EK, and its wire format (docs/SPEC.md, Features, `device-lifecycle`).

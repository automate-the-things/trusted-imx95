# platform-image — architecture

> **Status: NORMATIVE** · Scope: trusted-imx95 `platform-image` · Last verified: 2026-12-01
> A reference digest for the SPEC row [`platform-image`](../SPEC.md#features). Every statement cites a document and
> section; a fact the documents do not give is under [Missing](#missing), never guessed. Nothing here decides an open
> question: those are under [Open questions](#open-questions).

## Sources

Board facts come from the SPEC row's own citations (docs/SPEC.md, Features, `platform-image`), which cite the
FRDM-IMX95-PRO board user manual, UM12527 Rev. 1.0, §1.2, §2.1, §2.3, §2.6, §2.9 and §2.10. The vendor documents are
listed in [references/README.md](../references/README.md), "NXP documents and the Code Signing Tool".

## The problem

The FRDM-IMX95-PRO needs a Linux image built in this repository, which go-trusted-platform provisions and attests
(docs/SPEC.md, Features, `platform-image`; Boundaries). The board's image is built here, never by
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
- How each boot device is laid out is in [emmc-layout.md](emmc-layout.md) for the eMMC; the others are under
  [Missing](#missing).

## Component boundaries

| Piece | Owner | Source |
|---|---|---|
| The Linux image and its build | This repository; the build system is an open question | docs/SPEC.md, Boundaries; Release criteria |
| The boot container and its signing | This repository, row `boot-container` | docs/SPEC.md, Features, `boot-container` |
| The System Manager configuration | This repository, row `system-manager-config`; the System Manager itself is NXP's | docs/SPEC.md, Boundaries |
| xkmsd and the wire protocol | go-xkms, running xkmsd on the board's Linux side | docs/SPEC.md, Boundaries |
| Provisioning, enrollment and attestation of the device and its image | go-trusted-platform | docs/SPEC.md, Boundaries; Features, `device-lifecycle` |
| The Cortex-M7 firmware | trusted-firmware's `imx95` row; the split is an open question | docs/SPEC.md, Boundaries; Release criteria |

## Data flow

The image reaches the board on one of its boot devices and boots from it, from the default boot device unless the
boot mode selects another (docs/SPEC.md, Features, `platform-image`). After boot, go-trusted-platform's control plane
provisions, enrolls and attests the device and its image (docs/SPEC.md, Features, `device-lifecycle`). How the image
is written to each device and the update path are under [Missing](#missing).

## Trust boundaries

- AHAB secure boot authenticates the signed boot containers only. The guarantee docs/SPEC.md gives (Features,
  `boot-container`) is that the Cortex-M7 image is verified as a signed container before it runs. Verification of
  the kernel (an AHAB OS container or a signed FIT) and the integrity of the root filesystem (dm-verity) need
  separately configured controls and are **unresolved**: see TH1 in the [threat model](../threat-model.md).
  Boot-container authentication is not verification of the Linux image.
- The image is attested by go-trusted-platform; the evidence the device presents is an open question
  (docs/SPEC.md, Features, `device-lifecycle`).
- Keys stay in the EdgeLock secure enclave's key store (docs/SPEC.md, Features, `secure-key-handling`); the image
  holds no key in the clear.

## What this row does not do

- It does not build the image with go-trusted-platform's image pipeline (docs/SPEC.md, Boundaries).
- It does not implement xkmsd or define the wire protocol: go-xkms owns both (docs/SPEC.md, Boundaries).
- It does not use the CompuLab Yocto image in `resources/` as the device's image: that image is reference material
  for another i.MX 95 board ([references/README.md](../references/README.md), "CompuLab reference material";
  docs/SPEC.md, Boundaries).
- It does not choose a build system: the build system is under [Open questions](#open-questions) (docs/SPEC.md,
  Release criteria). The provisional default is in [build.md](build.md).

## Missing

- **The board facts are cited, not checked here** against UM12527 Rev. 1.0 itself: which section describes which
  boot device, and the boot-mode settings for each.
- **The non-eMMC boot devices' parts and controllers** are not given in any cited section.
- **The NXP Linux BSP documentation** the build needs is not in [references/](../references/README.md)
  (docs/SPEC.md, Features, `platform-image`; Release criteria).
- **The i.MX 95 Security Reference Manual** is missing ([references/README.md](../references/README.md)). The boot
  ROM behaviour, including the boot devices and the fallback to the secondary image set, is in IMX95RM Rev. 7, §13.3
  and §13.12.2. What the ROM enforces in each life-cycle state needs the Security Reference Manual.
- **The System Manager documentation** is missing (docs/SPEC.md, Features, `system-manager-config`).
- **The image's partition layout** is put together, region by region and with its sources, in
  [emmc-layout.md](emmc-layout.md) (proposed); the user-area part is #140's proposal.
- **The update and rollback path, and how the image is written to each boot device,** are given by no document in
  [references/](../references/README.md).

## Open questions

This document answers none of them.

1. How the platform image is built: the image build system (#14). The CompuLab Yocto image is reference only
   (docs/SPEC.md, Release criteria).
2. The firmware split between this repository and trusted-firmware's `imx95` row (docs/SPEC.md, Release criteria).
3. What evidence the device presents when go-trusted-platform attests the image, and the root it chains to
   (docs/SPEC.md, Features, `device-lifecycle`).

The provisional default build configuration is in [build.md](build.md).

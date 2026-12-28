# References

> **Status: REFERENCE** · Last verified: 2026-12-27
> Scope: the vendor documents this repository cites, their revisions and where to get them.

This page is the reader's guide to the vendor documents the design rests on. A design, ADR, issue or PR about the
hardware, boot, security, signing or connectors cites the document, its revision and the section it rests on. A fact
the documents do not give is reported as missing, never guessed.

## The device

The device is the NXP FRDM-IMX95-PRO board, built on the NXP i.MX 95 applications processor. The CompuLab UCM-iMX95
documents describe another i.MX 95 board; they are reference material, not documentation of this device.

## Getting your own copies

This repository never contains vendor documents, design files or tools, and it copies none of their content: NXP's
and CompuLab's terms do not allow redistribution. Readers who want to follow along download their own copies and keep
them in their own local documentation project, `vendor-nxp` for NXP's documents and tools and `vendor-compulab` for
CompuLab's, outside this repository.

- **NXP.** Most documents are on the i.MX 95 and FRDM-IMX95-PRO product pages on https://www.nxp.com (the
  processor's page is https://www.nxp.com/products/IMX95). Many need a free NXP
  account; some are served through NXP's secure download service after you accept NXP's terms.
- **CompuLab.** The UCM-iMX95 documents and design files are on CompuLab's site, https://www.compulab.com.

## NXP documents

| Document and revision | SPEC rows that use it | Where to get it |
|---|---|---|
| UM12527, FRDM-IMX95-PRO Board User Manual, Rev. 1.0 | all hardware rows | FRDM-IMX95-PRO board page, NXP account |
| IMX95CEC, i.MX 95 Applications Processors Data Sheet for Commercial Products, Rev. 8 | system-manager-config, secure-world, hsm-self-defence | i.MX 95 product page |
| IMX95RM, i.MX 95 Applications Processor Reference Manual | boot-container, system-manager-config, oem-key-provisioning, secure-world, hsm-self-defence, platform-image, secure-key-handling, pq-ahab | held: IMX95RM Rev. 7, 9 November 2026; i.MX 95 product page, NXP account |
| UG10210, i.MX 95 Hardware Design Guide, Rev. 2.0 | none; the [threat model](../threat-model.md) cites it | i.MX 95 product page, NXP account |
| AN14579, Secure Debug on ELE-AP based i.MX SoCs, Rev. 1.0 | secure-world, hsm-self-defence | NXP website, NXP account |
| FRDM-IMX95-PRO design files (schematic, netlist, BOM), board revision B1 | hsm-self-defence | FRDM-IMX95-PRO board page, NXP account |
| RM00284, EdgeLock Enclave Hardware Security Module API, Rev. 4.5 | secure-key-handling, oem-key-provisioning, device-lifecycle, boot-container, ftpm, secure-world | NXP secure download service |
| AN14861, Secure OEM Key Provisioning with EdgeLock Secure Enclave, Rev. 1.0 | oem-key-provisioning, secure-key-handling | NXP website, NXP account |
| AN14471, Using Hardware Security Module for Code Signing, Rev. 1.0 | boot-container, secure-key-handling | NXP website |
| HSM Code-Signing Journey (NXP presentation), 7 Jun 2024 | boot-container | NXP website |
| CST_UG and CST-HSM_UG, the guides of the NXP Code Signing Tool 3.1.0 | boot-container | NXP website, NXP account; see [The Code Signing Tool in the build](#the-code-signing-tool-in-the-build) |
| System Manager documentation, built from the pinned `nxp-imx/imx-sm` release; [sm.lock](../../system-manager/sm.lock) pins the release tag and commit | system-manager-config, hsm-self-defence, boot-container, secure-world, secure-key-handling | https://github.com/nxp-imx/imx-sm (doxygen build); configuration tool https://github.com/nxp-imx/imx-smct |
| UG10163, i.MX Linux User's Guide, the release matching the pinned BSP | platform-image, secure-world | https://nxp.com/docs/en/user-guide/UG10163.pdf |
| UG10164, i.MX Yocto Project User's Guide, the release matching the pinned BSP | platform-image, secure-world | https://nxp.com/docs/en/user-guide/UG10164.pdf |
| SE051 data sheet, Plug & Trust Secure Element, latest | secure-key-handling (the SE051 holds no key), device-lifecycle (it takes no part in enrollment) | https://www.nxp.com/products/SE051 |
| AN12973, SE051 configurations, latest | secure-key-handling | https://www.nxp.com/products/SE051 |
| AN13030, Plug & Trust Middleware Documentation, and AN13254, Secure attestation with EdgeLock SE05x, both latest | secure-key-handling, device-lifecycle | https://www.nxp.com/products/SE051, NXP secure download service |

No page cites AN12973, AN13030, AN13254 or the HSM Code-Signing Journey yet; the table names the rows they are for.
The [secure-world architecture](../secure-world/architecture.md) names UG10163 and UG10164 only as the source of facts
it still misses. The `platform-image` row of the [SPEC](../SPEC.md) names NXP's Linux BSP documentation without a
document number. Which documents need an NXP account, and which ones NXP gives only on request, was not confirmed for
the date above.
The two links to UG10163 and UG10164 were not confirmed either: they gave "not found" to an automated request.

## Where the code cites them

These files cite the document as the source of a value, a layout or a check. A document that is not listed is cited
only in the documentation, or not yet.

| Document | Files |
|---|---|
| UM12527 | [hdp-boundary-check.py](../../scripts/hdp-boundary-check.py) |
| IMX95RM | [power-domains.txt](../../system-manager/power-domains.txt), [sm-pd-map-check.sh](../../scripts/sm-pd-map-check.sh), [rm-layout-check.py](../../scripts/ahab/rm-layout-check.py), [boot-image-rm-profile.txt](../../scripts/ahab/boot-image-rm-profile.txt), [boot-image.sh](../../scripts/ahab/boot-image.sh), [msg-sig-check.py](../../scripts/ahab/msg-sig-check.py), [boot-image.yaml](../../scripts/ahab/boot-image.yaml), [container.yaml](../../scripts/ahab/container.yaml), [m7-container.yaml](../../scripts/ahab/m7-container.yaml) |
| RM00284 | [ele_client.h](../../secure-key-handling/client/ele_client.h), [ele_client_test.c](../../secure-key-handling/client/ele_client_test.c), [ele_hsm_backend.c](../../secure-key-handling/client/ele_hsm_backend.c), [ele_hsm_backend.h](../../secure-key-handling/client/ele_hsm_backend.h), [ele_hsm_consts_check.c](../../secure-key-handling/client/ele_hsm_consts_check.c), [skh-policy-check.py](../../scripts/skh-policy-check.py), [skh-capture-check.py](../../scripts/skh-capture-check.py), [okp-policy-check.py](../../scripts/okp-policy-check.py), [device-lifecycle-capture-check.py](../../scripts/device-lifecycle-capture-check.py) |
| AN14861 | [okp-policy-check.py](../../scripts/okp-policy-check.py) |
| AN14471 | [hsm-sign-test.sh](../../scripts/ahab/hsm-sign-test.sh), [test-hsm.py](../../scripts/ahab/test-hsm.py), the `ahab-hsm-test` target of the [Makefile](../../Makefile) |

## Other public documentation

| Document | Where |
|---|---|
| Arm DEN0056, System Control and Management Interface (SCMI) | https://developer.arm.com/documentation/den0056/latest/ |
| Das U-Boot, i.MX 95 EVK board documentation | https://docs.u-boot.org/en/latest/board/nxp/imx95_evk.html |
| Das U-Boot, i.MX AHAB secure boot introduction and guides | https://docs.u-boot.org/en/latest/imx/ahab/introduction_ahab.html |
| NXP meta-imx, the i.MX Yocto layers | https://github.com/nxp-imx/meta-imx |
| NXP Secure Provisioning SDK (SPSDK) | https://github.com/nxp-mcuxpresso/spsdk |
| MCUXpresso SDK documentation | https://mcuxpresso.nxp.com/mcuxsdk/latest/introduction/README.html, sources https://github.com/nxp-mcuxpresso/mcuxsdk-doc |

## CompuLab reference material

| Document | Where to get it |
|---|---|
| CompuLab UCM-iMX95 Reference Guide | CompuLab's UCM-iMX95 product page |
| CompuLab EB-EVCAMRPI camera evaluation board datasheet | CompuLab's site |
| CompuLab SB-UCMIMX95 carrier design files, UCM-iMX95 mechanical drawings and 3D model | CompuLab's UCM-iMX95 product page (see [resources/README.md](../../resources/README.md)) |

## The Code Signing Tool in the build

The NXP Code Signing Tool (CST) 3.1.0 is under NXP's licence and is never part of this repository. Get it from NXP's
website (free account, licence accepted on download) and extract it outside this repository, for example into your
own `vendor-nxp` project.

No build or signing step runs the CST. Containers are signed with NXP's SPSDK, at the version
[spsdk-venv.sh](../../scripts/ahab/spsdk-venv.sh) pins; see the
[boot container architecture](../boot-container/architecture.md).

Two targets read `CST_PATH`:

- `make cst-check` checks that it names an extracted CST. The script behind it,
  [cst-check.sh](../../scripts/cst-check.sh), exits 0 when the tree is valid, 1 when the path is not a directory, not a
  CST tree or inside this repository, and 2 when the variable is unset. `make` returns 2 for either failure.
- `make docker-run` mounts the directory read-only in the container. It refuses a directory inside the checkout.

`CST_PATH` is the directory that contains the extracted `release/` directory, not `release/` itself:
`$CST_PATH/release/docs/CST_UG.pdf` must exist. `.gitignore` keeps a CST archive or extracted tree out of the
repository, and `make check-tracked-cst` fails if one is tracked.

## Missing documents

The SPEC's release criteria ([SPEC.md](../SPEC.md), Release criteria) also need these two documents, which this
project does not have.

| Document | SPEC rows that need it | Access | Public substitute (partial) |
|---|---|---|---|
| i.MX 95 Security Reference Manual | boot-container, oem-key-provisioning, secure-key-handling, secure-world, hsm-self-defence, platform-image, pq-ahab | Not on the public product page; available from NXP on request | Das U-Boot's AHAB documentation; RM00284 |
| 10 GbE expansion card documentation | hsm-device-protocol | Unknown: the card is not named | None found; open, owner |

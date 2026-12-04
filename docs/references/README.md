# References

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

| Document | SPEC rows that use it | Revision | Where to get it |
|---|---|---|---|
| UM12527, FRDM-IMX95-PRO Board User Manual | all hardware rows | Rev. 1.0 | FRDM-IMX95-PRO board page, NXP account |
| IMX95CEC, i.MX 95 Applications Processors Data Sheet for Commercial Products | platform-image, hsm-self-defence | Rev. 8 | i.MX 95 product page |
| IMX95RM, i.MX 95 Applications Processor Reference Manual | boot-container, system-manager-config, oem-key-provisioning, secure-world, hsm-self-defence | Rev. 7 | i.MX 95 product page, NXP account |
| UG10210, i.MX 95 Hardware Design Guide | hsm-self-defence | Rev. 2.0 | i.MX 95 product page, NXP account |
| AN14579, Secure Debug on ELE-AP based i.MX SoCs | secure-world, boot-container | Rev. 1.0 | NXP website, NXP account |
| FRDM-IMX95-PRO design files (schematic, netlist, BOM) | hsm-self-defence | board revision B1 | FRDM-IMX95-PRO board page, NXP account |
| RM00284, EdgeLock Enclave Hardware Security Module API | secure-key-handling, oem-key-provisioning, device-lifecycle, hsm-device-protocol | Rev. 4.5 | NXP secure download service |
| AN14861, Secure OEM Key Provisioning with EdgeLock Secure Enclave | oem-key-provisioning | Rev. 1.0 | NXP website, NXP account |
| AN14471, Using Hardware Security Module for Code Signing | boot-container | Rev. 1.0 | NXP website |
| HSM Code-Signing Journey (NXP presentation) | boot-container | 7 Jun 2024 | NXP website |
| System Manager documentation | system-manager-config, hsm-self-defence, boot-container | built from the pinned `nxp-imx/imx-sm` release; which release tag the platform image uses is the owner's, not decided | https://github.com/nxp-imx/imx-sm (doxygen build); configuration tool https://github.com/nxp-imx/imx-smct |
| UG10163, i.MX Linux User's Guide | platform-image, device-lifecycle | the release matching the pinned BSP | https://nxp.com/docs/en/user-guide/UG10163.pdf |
| UG10164, i.MX Yocto Project User's Guide | platform-image | the release matching the pinned BSP | https://nxp.com/docs/en/user-guide/UG10164.pdf |
| SE051 data sheet, Plug & Trust Secure Element | secure-key-handling (whether the SE051 holds any key: open, owner), device-lifecycle (whether it takes part in attestation: open, owner) | latest | https://www.nxp.com/products/SE051 |
| AN12973, SE051 configurations | secure-key-handling | latest | https://www.nxp.com/products/SE051 |
| AN13030, Plug & Trust Middleware Documentation, and AN13254, Secure attestation with EdgeLock SE05x | secure-key-handling, device-lifecycle | latest | https://www.nxp.com/products/SE051, NXP secure download service |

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
own `vendor-nxp` project. The build takes the tool's directory from `CST_PATH`.

`CST_PATH` is the directory that contains the extracted `release/` directory, as `scripts/cst-check.sh` checks it
(`$CST_PATH/release/docs/CST_UG.pdf` must exist); it is not `release/` itself. The build runs CST's `cst` executable
as `$CST_PATH/release/linux64/bin/cst`; `srktool` and `ahab_pki_tree` sit beside it. A build that needs the tool and
finds `CST_PATH` unset stops and names the variable. `.gitignore` keeps a CST archive or extracted tree out of the
repository. Whether CST 3.1.0 is enough for the i.MX 95's AHAB containers, or CST 4.x is needed, is not confirmed.

## Missing documents

The SPEC's release criteria ([SPEC.md](../SPEC.md), Release criteria) need these documents, which are not public.

| Document | SPEC rows that need it | Access | Public substitute (partial) |
|---|---|---|---|
| i.MX 95 Security Reference Manual | boot-container, oem-key-provisioning, secure-key-handling, secure-world, hsm-self-defence | Not on the public product page; available from NXP on request | Das U-Boot's AHAB documentation; RM00284 |
| 10 GbE expansion card documentation | hsm-device-protocol | Unknown: the card is not named | None found; open, owner |

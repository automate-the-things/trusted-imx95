# Threat model: the FRDM-IMX95-PRO device

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

This document does not change [SPEC.md](SPEC.md). Where the two conflict, SPEC.md holds.

Scope: the device that [SPEC.md](SPEC.md) describes, the NXP FRDM-IMX95-PRO. The rows used
here are `platform-image`, `boot-container`, `boot-container-verification`, `system-manager-config`, `secure-world`,
`ftpm`, `secure-key-handling`, `oem-key-provisioning`, `hsm-device-protocol`, `device-lifecycle`, `hsm-self-defence`
and `debug-port-pin-ownership`. For each threat, this
document names the SPEC row that mitigates it and what this repository builds or checks for it. It marks a threat, or
the part that is left, **open, owner** when no row covers it or when the owner still has to decide.
A row named here is a requirement. Its status in SPEC.md says whether it is met.

Rules this document keeps: it contains no keys, no fuse steps and no life-cycle steps. The life-cycle and fuse
behaviour is described only as far as SPEC states it. It copies no vendor text. A vendor fact is cited through the
SPEC row that states it, together with the section that row cites. The vendor documents are listed in
[references/README.md](references/README.md). A point that neither SPEC nor a public source settles is marked **unconfirmed**.

## Sources

| Id | Title | Version | URL | Used for |
|---|---|---|---|---|
| P1 | trusted-imx95 specification, `docs/SPEC.md` | As of the current `main` | [SPEC.md](SPEC.md) | Every row cited below |
| P2 | trusted-imx95 references, `docs/references/README.md` | As of the current `main` | [references/README.md](references/README.md) | CST_PATH, the missing documents |
| P3 | NXP Secure Provisioning SDK (SPSDK) | Pinned by version and hash in `scripts/ahab/requirements.txt`; the link shows the repository head | https://github.com/nxp-mcuxpresso/spsdk | AHAB container signing and enclave provisioning (P2) |
| P4 | MCUXpresso SDK documentation | "latest", version not pinned (**unconfirmed**) | https://mcuxpresso.nxp.com/mcuxsdk/latest/introduction/README.html | The M7 and M33 boot flow (P2) |

The NXP documents that SPEC cites (UM12527, IMX95RM, RM00284, AN14471, AN14861, the CST 3.1.0 guides) come from NXP,
some only with an account or after its terms are accepted (P2). Whether each one is also publicly downloadable without a login was not checked:
**unconfirmed**.

## Assets

| Id | Asset | Row |
|---|---|---|
| A1 | The signed boot container and the images it carries, including the Cortex-M7 image of trusted-firmware's `imx95` row | `boot-container` |
| A2 | The container signing keys. The HSM holds them (AN14471 §3.1, §3.6, via `boot-container`) | `boot-container` |
| A3 | The anti-rollback floor: the monotonic counter and the AHAB version field (RM00284 §3.24, via `boot-container`) | `boot-container`, `secure-key-handling` |
| A4 | The keys in the EdgeLock enclave's key store, which never leave it in the clear (RM00284 §2.4, §3.2, via `secure-key-handling`) | `secure-key-handling` |
| A5 | The integrity of the key store against rollback (RM00284 §2.4.2, via `secure-key-handling`) | `secure-key-handling` |
| A6 | The OEM keys, while they are provisioned (AN14861 §2, §5.2, §5.3, via `oem-key-provisioning`) | `oem-key-provisioning` |
| A7 | The device's life-cycle state, OEM open or OEM closed (RM00284 §3.23, via `oem-key-provisioning`) | `oem-key-provisioning` |
| A8 | The Linux platform image and the xkmsd process running on it | `platform-image` |
| A9 | The System Manager configuration: clocks, power, resources, power domains, PHYs | `system-manager-config` |
| A10 | Device and image attestation evidence (RM00284 §3.12, via `device-lifecycle`) | `device-lifecycle` |
| A11 | Traffic of the device protocol between xkmsd and the board | `hsm-device-protocol` |
| A12 | The SE051 secure element (UM12527 §1.1, §2.5, via `secure-key-handling`). The design gives it no key and no use ([secure-key-handling/architecture.md](secure-key-handling/architecture.md#the-se051-secure-element)); whether it holds any key, and its role, is **open, owner** | `secure-key-handling` |

## Trust boundaries

| Id | Boundary | Source |
|---|---|---|
| B1 | Signing HSM to build: containers are signed with keys held in the HSM. The scripts here sign with SPSDK. The CST, where it is used, is taken from `CST_PATH` and never from this tree | `boot-container`, P2 |
| B2 | Boot media to SoC: eMMC by default, microSD or FlexSPI NOR set by the boot-mode switch | `platform-image` (UM12527 §2.3, §2.6, §2.9, §2.10) |
| B3 | Cortex-A55 Linux to the EdgeLock enclave, through the HSM API | `secure-key-handling` (RM00284 §3.4, §3.8, §3.12) |
| B4 | Cortex-M7 firmware to the enclave. The Cortex-A55 Linux side calls the HSM API; the Cortex-M7 does not | `secure-key-handling` |
| B5 | Cortex-M7 to the System Manager on the Cortex-M33, over SCMI | `system-manager-config` |
| B6 | Normal world to secure world: TF-A BL31 and OP-TEE, with the PKCS#11 and fTPM trusted applications | `secure-world`, `ftpm` |
| B7 | SoC to the SE051 over its serial bus | `secure-key-handling` (UM12527 §1.5, §2.5) |
| B8 | Device to network: two 1 GbE ports and a 10 GbE card on Slim-SAS, carrying the go-xkms protocol | `hsm-device-protocol` (UM12527 §1.2, §2.18) |
| B9 | Device to go-trusted-platform's control plane: provisioning, enrolment, attestation | `device-lifecycle` |
| B10 | Physical access to the board: the boot-mode switch, the USB serial downloader, the debug UARTs, the SE051 control header | SPEC Interfaces (UM12527 §2.3, §2.19), `secure-key-handling` |

## Attacker classes

| Id | Attacker | Assumed capability |
|---|---|---|
| T-NET | Remote attacker | Reads, injects, drops and replays traffic on B8 and B9 |
| T-SW | Local software attacker | Runs code in Linux on the A55, up to root after an exploit |
| T-PHY | Physical attacker, low cost | Holds the board: rewrites boot media, sets the boot-mode switch, uses the serial downloader, the debug UARTs and the SE051 control header, probes the SE051's bus |
| T-LAB | Physical attacker, lab grade | Fault injection, side channels, invasive attacks |
| T-SUP | Build and supply chain attacker | Tampers with sources, the toolchain or the CST tree under `CST_PATH`, or with the board before provisioning |
| T-INS | Insider | Can ask the signing HSM to sign, or runs provisioning |

## Threats

| Id | Threat | Attacker | Assets | Mitigated by |
|---|---|---|---|---|
| TH1 | A modified container or M7 image is written to boot media | T-PHY, T-SW | A1 | `boot-container`: AHAB secure boot verifies the M7 image as a signed container before it runs. The first OEM container also holds OEI, the System Manager and SPL; the second holds BL31, OP-TEE and U-Boot ([boot-container/architecture.md](boot-container/architecture.md#ahab-container)). The planned row `boot-container-verification` (#900) has SPL stop when the check of the second one fails. Neither covers Linux: how the kernel is verified is **open, owner**, and dm-verity, whose root hash comes from the object that verifies the kernel, is not built yet ([platform-image/architecture.md](platform-image/architecture.md#trust-boundaries)) |
| TH2 | A boot mode or the serial downloader is used to load an unsigned image | T-PHY | A1, A8 | Partly answered: the boot modes, and the fuses that can restrict them, are in UG10210 Rev. 2.0 §2 and IMX95RM §13.3 and §13.16.3. Any such restriction is a fuse write: **owner approval required, not planned**. What the ROM enforces per life-cycle state needs the Security Reference Manual, still missing (`boot-container`) |
| TH3 | The signing keys are stolen | T-SUP, T-SW on the build host | A2 | `boot-container`: keys held in an HSM, after AN14471 §3.1, §3.6 |
| TH4 | An insider has the HSM sign a malicious container | T-INS | A2, A1 | **Open, owner**: no row requires signing approval or an audit trail |
| TH5 | A tampered CST, or one in the wrong version, under `CST_PATH` | T-SUP | A1, A2 | Partly: the scripts here sign with SPSDK, and `scripts/ahab/spsdk-venv.sh` installs it and its dependencies only at the hashes in `scripts/ahab/requirements.txt`. For the CST, `make cst-check` refuses a tree inside this repository and a tree without the CST 3.1.0 user guide; it checks no checksum. Pinning a checksum of the CST is **open, owner** |
| TH6 | An older, validly signed, vulnerable container is booted | T-PHY, T-NET | A3, A1 | `boot-container`: the anti-rollback floor (RM00284 §3.24 and the AHAB version field). The container version fields and the firmware-version fuses are in IMX95RM §13.5 and §13.12.2. Which fuse word holds the OEM floor, and when ELE burns it, needs the Security Reference Manual, still missing. Whether a too-old container still boots in OEM open and is refused only in OEM closed or locked is **unverified** on the target, and the floor covers the containers only, not the OS |
| TH7 | The key store is rolled back to an earlier state | T-PHY | A5, A4 | `secure-key-handling`: an update or a deletion counts as rollback-protected only when the enclave acknowledges both the strict-operation flag and the monotonic-counter flag; either flag alone is not enough (SPEC row `secure-key-handling`, RM00284 §2.4.2). What the board actually acknowledges, and whether a restored earlier store is rejected after a reset, are **to be validated** on the target |
| TH8 | A key is extracted from the enclave in the clear | T-SW, T-PHY | A4 | `secure-key-handling`: keys are generated and held in the key store and never leave it in the clear (RM00284 §2.4, §3.2) |
| TH9 | Root on Linux uses the enclave as a signing oracle | T-SW | A4 | **Open, owner**: no row binds key use to an attested state. The Linux side is the one that calls the HSM API (`secure-key-handling`) |
| TH10 | The OEM keys are intercepted while they are provisioned | T-INS, T-SUP, T-NET | A6 | `oem-key-provisioning`: key exchange, then the import of a wrapped key (AN14861 §2, §5.2, §5.3; RM00284 §3.20). AN14861 is written for the RT1180, so whether it applies to the i.MX 95 is **unconfirmed**. Provisioning runs at the provisioning station |
| TH11 | A board left in OEM open, or closed too late, is reprovisioned | T-PHY, T-SUP | A7, A6 | `oem-key-provisioning` names the move to OEM closed (RM00284 §3.23). The life cycle is closed only at the provisioning station, never on a development board. The step is irreversible and needs the owner's approval; nothing in this repository performs it (IMX95RM §13.17, §16.2.2). The per-state effects need the Security Reference Manual, still missing |
| TH12 | The System Manager configuration is changed to cut power, clocks or PHYs, or to reassign resources | T-SUP, T-SW | A9 | `system-manager-config` holds the configuration. The System Manager image, which carries it, is an entry of the OEM-signed container ([boot-container/architecture.md](boot-container/architecture.md#ahab-container)). `system-manager/sm.lock` builds the product image without the debug monitor, and `scripts/sm-monitor-check.py` checks a build against it. That the target refuses a changed configuration at boot is **unconfirmed** |
| TH13 | The normal world reads secure-world memory or calls into it | T-SW | A4, A8 | Partly: `secure-world` sets the scope (BL31 and OP-TEE), `make secure-world` builds it from the revisions in `secure-world/bsp.lock`, and `scripts/tfa-posture-check.py` checks the TF-A build. No reference gives the TrustZone configuration, so the isolation on the target is **unconfirmed** |
| TH14 | An interposer on the SE051's bus reads or alters its traffic | T-PHY | A12 | `secure-key-handling`: in the design the SE051 holds no key and stays unused, so its bus carries no secret. The SPEC row leaves its role open: **open, owner** |
| TH15 | The device protocol is spoofed, replayed or altered on the network | T-NET | A11 | **Open, owner**: no device-side requirement exists until go-xkms#1573 is answered (`hsm-device-protocol`) |
| TH16 | Attestation evidence is forged or replayed, or chains to the wrong root | T-SW, T-NET | A10 | `device-lifecycle`: the enclave attestation comes first (RM00284 §3.12), then endorse-01 for the fTPM's endorsement key, enroll-01 and device-attest-01. The root the enclave attestation chains to, how it binds the endorsement key, and its wire format are **open, owner** |
| TH17 | Linux or xkmsd is compromised at runtime, after a clean boot | T-NET, T-SW | A8, A11 | Partly: the image builds a hardened kernel configuration (`platform-image/recipes-kernel/linux/files/hardening.cfg`), runs xkmsd as its own user in a systemd sandbox (`platform-image/recipes-security/xkmsd/files/xkmsd.service`), and measures files with IMA (`hsm-self-defence`, [ima.md](hsm-self-defence/ima.md)). The production image ships the xkmsd unit disabled, so the daemon does not start at boot ([platform-image/xkmsd.md](platform-image/xkmsd.md)). IMA only measures: it refuses nothing. The root filesystem has no dm-verity. Enforced runtime integrity is **open, owner** |
| TH18 | Debug access through the debug UARTs or other debug ports | T-PHY | A4, A8 | The planned row `debug-port-pin-ownership` (#901) is to keep the debug-port pins with the System Manager or unowned in production; no build checks this yet. Access over the debug UARTs is **open, owner**. The port mapping is not fixed (UM12527 §2.19, via SPEC Interfaces) |
| TH19 | Physical tampering with the board or enclosure is not detected or answered | T-PHY | A4, A9 | `hsm-self-defence`: power domains, PHYs, key zeroisation and shutdown through the System Manager and the enclave. The EdgeLock tamper pins are **unconfirmed**. A durable key zeroisation path that stays available during the response is **unresolved**. The Cortex-A55 detector is built and is a witness only ([a55-detector.md](hsm-self-defence/a55-detector.md)). The parts that face the Cortex-M7 are blocked, and `make hsm-self-defence-check` refuses a build of them |
| TH20 | Fault injection or side channels bypass verification or leak keys | T-LAB | A1, A4 | **Open, owner**: no row. How resistant the enclave and SE051 are was not checked: **unconfirmed** |
| TH21 | DRAM is read by probing or a cold boot | T-PHY, T-LAB | A4, A8 | **Open, owner**: no row covers memory encryption. The DDR inline encryption in IMX95RM §16.4 is not usable today |
| TH22 | The 10 GbE card, which is not in the kit, is malicious or reaches memory by DMA | T-SUP, T-PHY | A8, A11 | Partly: `scripts/dma-posture-check.py` checks that the SMMUv3 stays in front of the PCIe, Ethernet and USB masters. One named open finding stays: the requester ID of the event collector `rcec@1,0` on the NETC bus is in no `iommu-map` entry, and whether the collector issues any DMA is not known ([secure-world/dma-posture.md](secure-world/dma-posture.md#42-image-gate-verdict-on-the-recorded-inputs)). The card's documentation is missing (`hsm-device-protocol`), and the behaviour with the card fitted is **unconfirmed** |
| TH23 | A flood on the network or control plane blocks the protocol or attestation | T-NET | A10, A11 | **Open, owner**: availability has no row |
| TH24 | The build is compromised before signing (sources, toolchain, the Yocto layers) | T-SUP | A1, A8 | Partly: `platform-image/manifest.lock` pins the layers, `scripts/tool-pins.sh` pins the tools, the build option `--repro` builds the image twice and compares the results, and `make platform-image-audit` runs `scripts/platform-image-sbom-check.py` on the image's SBOM ([platform-image/build.md](platform-image/build.md)). CI builds no image and runs neither on one. The NXP BSP baseline is provisional: **open, owner** |

## Open items for the owner

1. How the Linux kernel is verified (TH1), and the boot ROM behaviour per
   life-cycle state (TH2; the boot modes are in IMX95RM §13.3; the per-state rules need the Security Reference
   Manual, #47).
2. Signing governance (TH4), and pinning the CST executable under `CST_PATH` by version and checksum (TH5).
3. Binding key use to an attested state (TH9).
4. The root of the enclave attestation, its binding to the endorsement key, and its wire format (TH16).
5. The device-side protocol security, once go-xkms#1573 is answered (TH15).
6. Enforced runtime integrity of Linux and xkmsd (TH17). Debug access in production (TH18).
7. Decisions to make or defer: fault and side-channel resistance (TH20), memory encryption (TH21) and availability
   (TH23).
8. The NXP BSP baseline (TH24).
9. The role of the SE051, and whether it holds any key (TH14).

## Not confirmed

- The fuse words of the OEM version floor and of the key hashes, and the ROM rules per life-cycle state: the
  Security Reference Manual, still missing (`boot-container`). The version fields, the boot modes and the ROM
  fallback are in IMX95RM §13.3, §13.5 and §13.12.2.
- That the target refuses a changed System Manager configuration at boot (TH12).
- Whether AN14861, written for the RT1180, matches the i.MX 95 flow (TH10).
- The TrustZone configuration on the target (TH13): no reference gives it.
- The EdgeLock tamper pins (TH19).
- The behaviour with the 10 GbE card fitted (TH22): the card's documentation is missing.
- Whether the NXP documents that SPEC cites are publicly downloadable without a login.
- The version of P4: it is not pinned.

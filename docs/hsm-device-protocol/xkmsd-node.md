# hsm-device-protocol: the board as an xkmsd node, the device-side design

> **Status: DESIGN; the HSM is an xkmsd node and the A55 calls the enclave key API (decided); each other requirement below is proposed, pending owner approval, unless marked decided** · Row: hsm-device-protocol · Issue: #24 · Written: 2026-11-24

Sources are the repository documents linked in each item and NXP's public driver and library sources. Where the sources show nothing, the item says **unconfirmed**. This document names no wire-protocol detail: go-xkms owns the protocol (go-xkms #1521 (GitHub #1573)). It runs or scripts no fuse, life-cycle or provisioning step.

## 1. What runs where

| Part | Where | Source |
|---|---|---|
| xkmsd | Cortex-A55 Linux, in the platform image | [SPEC.md](../SPEC.md) rows `platform-image`, `hsm-device-protocol` |
| Key operations | The enclave's HSM API, called from the A55 through the secure-key-handling client | SPEC row `secure-key-handling` |
| Board keys | The enclave's key store; they do not leave it in the clear | SPEC row `secure-key-handling` |
| Device identity | The firmware TPM in OP-TEE (device-attest-01, `tpm` format); its keys are not board keys | SPEC rows `ftpm`, `device-lifecycle` |
| Cortex-M7, System Manager | Unchanged: the M7 stays trusted-firmware's product and the System Manager stays NXP's | SPEC row `secure-world` |

The enclave HSM API caller is the A55 Linux user space. OP-TEE and the M7 do not call the enclave HSM API in this design.

## 2. The boundary

**go-xkms owns:** xkmsd, the wire protocol and the network protocol surface (go-xkms #1521; SPEC row `hsm-device-protocol`; the SPEC Purpose lines that say this repository never defines the protocol and never implements xkmsd).

**This repository owns:**

- the image integration of xkmsd (SPEC row `platform-image`);
- the enclave access path: the kernel driver, the user-space library and the key-store blob storage;
- the transports: the board's two 1 GbE ports now, and the 10 GbE card on the Slim-SAS connector, which is not in the kit and whose documentation is missing (SPEC row `hsm-device-protocol`);
- the hardening of the node (threat model TH15, TH17, TH23).

**How xkmsd is consumed (proposed):** as a tagged go-xkms release only. No copied code, no `replace` directive, no branch pin.

## 3. Requirements

Each item is proposed, pending owner approval, unless its status says decided.

| # | Requirement | Status | Source |
|---|---|---|---|
| R1 | xkmsd runs on the A55 Linux side of the platform image | decided | owner decision (#24); SPEC rows `platform-image`, `hsm-device-protocol` |
| R2 | xkmsd performs key operations through the enclave HSM API; the A55 is the caller | decided | owner decision (#24); SPEC row `device-lifecycle` |
| R3 | The image carries the enclave driver. NXP's tree has it, mainline does not, so the image builds on NXP's kernel tree or carries its patches | proposed, pending owner approval | SPEC row `platform-image`; [xkmsd-node.cfg](../../platform-image/recipes-kernel/linux/files/xkmsd-node.cfg), [kernel-required.txt](../../platform-image/kernel-required.txt) |
| R4 | The user-space enclave library is pinned by tag and commit with the kernel of the same BSP release | proposed, pending owner approval | `platform-image/manifest.lock`; [ele-lib-pins.md](../secure-key-handling/ele-lib-pins.md) |
| R5 | The key store blob storage has a place on the image, and a key update counts as committed only when the enclave acknowledges both the strict-operation flag and the monotonic-counter flag | proposed, pending owner approval | SPEC row `secure-key-handling`; [client.md](../secure-key-handling/client.md) |
| R6 | The enclave device nodes are reachable only by the xkmsd service account | decided | owner decision 1873, queue item 479; threat model TH9; [trusted-imx95-image.bb](../../platform-image/recipes-core/images/trusted-imx95-image.bb); [client.md](../secure-key-handling/client.md); [enclave-access.bb](../../platform-image/recipes-security/enclave-access/enclave-access.bb), [90-enclave-access.rules](../../platform-image/recipes-security/enclave-access/files/90-enclave-access.rules), [10-enclave.conf](../../platform-image/recipes-security/enclave-access/files/10-enclave.conf) |
| R7 | The device offers the 1 GbE ports as the network transport now; the 10 GbE card is added when it is in the kit and its documentation is in the repository | decided | owner decision 1873, queue item 479: DHCP for IPv4 on both ports, IPv6 off, no forwarding between ports, no discovery responder; SPEC row `hsm-device-protocol`; [trusted-imx95-image.bb](../../platform-image/recipes-core/images/trusted-imx95-image.bb), [xkmsd-node.cfg](../../platform-image/recipes-kernel/linux/files/xkmsd-node.cfg), [kernel-required.txt](../../platform-image/kernel-required.txt), [gbe-network.bb](../../platform-image/recipes-security/gbe-network/gbe-network.bb) |
| R8 | The network-facing listener and the key-holding process are separable, with a local socket and peer credentials between them if go-xkms's design has two processes | proposed, pending owner approval | go-xkms #1521 |
| R9 | The image runs xkmsd with runtime hardening and a defined integrity measurement; the form is chosen once the owner decides the IMA question | proposed, pending owner approval | threat model TH17; SPEC row `hsm-self-defence` |
| R10 | The device keeps answering or fails closed under a flood on its network ports; no key operation runs unauthenticated | decided | owner decision 1873, queue item 479: REST and gRPC on all interfaces with mutual TLS and go-xkms's default rate limits. Client certificates are verified against the board CA at `/var/lib/xkms/storage/ca-bundle.pem` (`tls.ca_file`), never the system roots; threat model TH15, TH23; [xkmsd.yaml](../../platform-image/recipes-security/xkmsd/files/xkmsd.yaml), [platform-image-xkmsd-netface.sh](../../scripts/platform-image-xkmsd-netface.sh) |
| R11 | A reset or loss of the enclave interface makes xkmsd fail closed and recover without leaving a key operation half done | proposed, pending owner approval | threat model TH9; [10-enclave.conf](../../platform-image/recipes-security/enclave-access/files/10-enclave.conf) |
| R12 | The device identity stays in the fTPM and is never the same key as a board key | proposed, pending owner approval | SPEC rows `ftpm`, `secure-key-handling` |

R6 to R11 carry no number or protocol detail on purpose: sizes, message formats and timeouts belong to go-xkms.
R10 is measured by `scripts/xkms/burnin/netface.sh` (see `docs/xkms-board/burn-in.md`); its thresholds are script options, and the measurement makes nothing a requirement: R10 stays proposed.

## 4. Open questions

For go-xkms, which has to define them first (go-xkms #1521):

1. The wire protocol and the network transport security the device has to offer. The owner's decision answers the transport security part: the existing go-xkms service API over mutual TLS, with no new protocol for this device. The direct-attach transport stays go-xkms's (go-xkms #1521, GitHub #1573, row PR #2382 not yet merged).
2. Whether xkmsd is one process or two (a network listener and a key holder), and so whether R8's local socket is needed.
3. How xkmsd asks for device attestation, and which evidence it expects beyond the fTPM's `tpm` format (SPEC row `device-lifecycle`).
4. The Go toolchain and build inputs of the tagged release. The image recipe pins a tag, with the commit it peels to ([xkmsd_git.bb](../../platform-image/recipes-security/xkmsd/xkmsd_git.bb)); a new go-xkms release changes the tag, `SRCREV`, `PV` and the surface list (`public-surface/surfaces.lock`) in one commit, and B6 of `make hdp-boundary-check` fails when the list and the recipe differ. The board today runs xkmsd built from a go-xkms commit by the xkms-board row ([docs/xkms-board/README.md](../xkms-board/README.md), owner order to run the latest go-xkms), while section 2's tagged-release proposal is for the image recipe and stays proposed, pending owner approval.

For the owner, or for this repository: 5. Whether the enclave interface allows several processes at once, its message size limit and its behaviour after an enclave reset. NXP's driver gives each open descriptor its own context but allows one command in flight per interface, and shows no reset handling beyond a timeout. The image's udev rule for the node (the enclave-access recipe, R6) sets its group and mode. Still **unconfirmed**: the message size limit, and what a descriptor sees after an enclave reset.
6. Whether the enclave driver works on the FRDM-IMX95-PRO: **unconfirmed**.
7. Whether the SE051 holds any key (SPEC row `secure-key-handling`).
8. The IMA log and the runtime integrity form (R9; threat model TH17).
9. The 10 GbE card: its availability and documentation, and the DMA protection its port needs.

What the board itself must confirm (the enclave node of question 6, the port paths, the access rule and the listener posture) is the read-only and RAM-only list in [board-validation.md](board-validation.md).

## 5. What this design does not do

- It defines no protocol message, port number, timeout or size.
- It builds nothing and touches no fuse, life-cycle or board step.

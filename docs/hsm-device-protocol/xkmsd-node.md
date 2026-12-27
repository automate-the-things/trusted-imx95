# hsm-device-protocol: the board as an xkmsd node, the device-side design

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

The HSM is an xkmsd node, and the A55 calls the enclave key API. Each other requirement below is proposed, pending owner approval, unless its status says decided.

Sources are the repository documents linked in each item and NXP's public driver and library sources. Where the sources show nothing, the item says **unconfirmed**. This document names no wire-protocol detail: go-xkms owns the protocol (go-xkms#1573). This document runs or scripts no fuse, life-cycle or provisioning step.

## 1. What runs where

| Part | Where | Source |
|---|---|---|
| xkmsd | Cortex-A55 Linux, in the platform image | [SPEC.md](../SPEC.md) rows `platform-image`, `hsm-device-protocol` |
| Key operations | The enclave's HSM API, called from the A55 through the secure-key-handling client | SPEC row `secure-key-handling` |
| Board keys | The enclave's key store; they do not leave it in the clear | SPEC row `secure-key-handling` |
| Device identity | The firmware TPM in OP-TEE (device-attest-01, `tpm` format); its keys are not board keys | SPEC rows `ftpm`, `device-lifecycle` |
| Cortex-M7, System Manager | Unchanged: the M7 stays trusted-firmware's product and the System Manager stays NXP's | SPEC row `secure-world` |

The enclave HSM API caller is the A55 Linux user space. OP-TEE and the M7 do not call the enclave HSM API in this design.

**What the image does today.** The production image installs xkmsd from a tagged go-xkms release, with the unit disabled. xkmsd refuses the packaged configuration ([xkmsd.yaml](../../platform-image/recipes-security/xkmsd/files/xkmsd.yaml)) and exits. It refuses the listener ports first: the file names none, go-xkms has no default port, and the daemon refuses port 0. Given ports, it refuses the missing key-custody backend: the file names none, because the pinned go-xkms release has no enclave backend. No key operation is available there until that backend exists. The debug image also installs a development profile, which enables the unit and runs xkmsd on software keys generated on the device ([the development profile](../platform-image/xkmsd.md#the-development-profile)); it never holds production keys. [xkmsd.md](../platform-image/xkmsd.md) has the detail.

## 2. The boundary

**go-xkms owns:** xkmsd, the wire protocol and the network protocol surface (go-xkms#1573; SPEC row `hsm-device-protocol`; the SPEC Purpose lines that say this repository never defines the protocol and never implements xkmsd).

**This repository owns:**

- the image integration of xkmsd (SPEC row `platform-image`);
- the enclave access path: the kernel driver, the user-space library and the key-store blob storage;
- the transports: the board's two 1 GbE ports now, and the 10 GbE card on the Slim-SAS connector, which is not in the kit and whose documentation is missing (SPEC row `hsm-device-protocol`);
- the hardening of the node (threat model TH15, TH17, TH23).

**How xkmsd is consumed:** as a tagged go-xkms release only. No copied code, no `replace` directive, no branch pin. This rule is decided, and check B5 of `make hdp-boundary-check` fails when a recipe breaks it. The recipe [xkmsd_git.bb](../../platform-image/recipes-security/xkmsd/xkmsd_git.bb) pins a tag, with the commit it peels to. A new go-xkms release changes the tag, `SRCREV`, `PV` and the surface list (`public-surface/surfaces.lock`) in one commit; check B6 of the same target fails when the list and the recipe differ. The board can also run an xkmsd built from a go-xkms commit, outside the image ([xkms-board](../xkms-board/README.md)); the rule here is for the image recipe.

## 3. Requirements

Each item is proposed, pending owner approval, unless its status says decided.

| # | Requirement | Status | Source |
|---|---|---|---|
| R1 | xkmsd runs on the A55 Linux side of the platform image | decided | SPEC rows `platform-image`, `hsm-device-protocol` (#24) |
| R2 | xkmsd performs key operations through the enclave HSM API; the A55 is the caller. The packaged configuration has no enclave backend yet (section 1) | decided | SPEC row `secure-key-handling` |
| R3 | The image carries the enclave driver. NXP's tree has it (`CONFIG_IMX_SEC_ENCLAVE`), so the image builds on NXP's kernel tree or carries its patches. That mainline lacks it is **unconfirmed**: this repository pins no mainline kernel | proposed, pending owner approval | SPEC row `platform-image`; [xkmsd-node.cfg](../../platform-image/recipes-kernel/linux/files/xkmsd-node.cfg), [kernel-required.txt](../../platform-image/kernel-required.txt) |
| R4 | The user-space enclave library is pinned with the kernel of the same BSP release: the layers by commit, the library by branch, commit and archive digest | proposed, pending owner approval | `platform-image/manifest.lock`; `secure-key-handling/ele-lib.lock`; [ele-lib-pins.md](../secure-key-handling/ele-lib-pins.md) |
| R5 | The key store blob storage has a place on the image, and a key update counts as rollback-protected only when the enclave acknowledges both the strict-operation flag and the monotonic-counter flag | proposed, pending owner approval | SPEC row `secure-key-handling`; [client.md](../secure-key-handling/client.md) |
| R6 | The enclave device node is reachable only by the xkmsd service account. The rule sets owner root, group `xkmsd` and mode 0660, so root and every member of that group can open it | decided | threat model TH9; [trusted-imx95-image.bb](../../platform-image/recipes-core/images/trusted-imx95-image.bb); [client.md](../secure-key-handling/client.md); [enclave-access.bb](../../platform-image/recipes-security/enclave-access/enclave-access.bb), [90-enclave-access.rules](../../platform-image/recipes-security/enclave-access/files/90-enclave-access.rules), [10-enclave.conf](../../platform-image/recipes-security/enclave-access/files/10-enclave.conf) |
| R7 | The device offers the 1 GbE ports as the network transport now; the 10 GbE card is added when it is in the kit and its documentation is in the repository. The ports use DHCP for IPv4, with IPv6 off, no forwarding between ports and no discovery responder | decided | SPEC row `hsm-device-protocol`; [trusted-imx95-image.bb](../../platform-image/recipes-core/images/trusted-imx95-image.bb), [xkmsd-node.cfg](../../platform-image/recipes-kernel/linux/files/xkmsd-node.cfg), [kernel-required.txt](../../platform-image/kernel-required.txt), [gbe-network.bb](../../platform-image/recipes-security/gbe-network/gbe-network.bb) |
| R8 | The network-facing listener and the key-holding process are separable, with a local socket and peer credentials between them if go-xkms's design has two processes | proposed, pending owner approval | go-xkms#1573 |
| R9 | The image runs xkmsd with runtime hardening and a defined integrity measurement. The image measures files with IMA, which refuses nothing ([ima.md](../hsm-self-defence/ima.md)); enforced runtime integrity is open | proposed, pending owner approval | threat model TH17; SPEC row `hsm-self-defence` |
| R10 | The device keeps answering or fails closed under a flood on its network ports; no key operation runs unauthenticated. REST and gRPC listen on all interfaces with mutual TLS and go-xkms's default rate limits. Client certificates are verified against the board CA at `/var/lib/xkms/storage/ca-bundle.pem` (`tls.ca_file`), never the system roots. The HTTP/3 listener that xkmsd opens with REST is an open finding ([xkmsd.md](../platform-image/xkmsd.md#runtime-results-on-v0670-alpha)) | decided | threat model TH15, TH23; [xkmsd.yaml](../../platform-image/recipes-security/xkmsd/files/xkmsd.yaml), [platform-image-xkmsd-netface.sh](../../scripts/platform-image-xkmsd-netface.sh) |
| R11 | A reset or loss of the enclave interface makes xkmsd fail closed and recover without leaving a key operation half done | proposed, pending owner approval | threat model TH9; [10-enclave.conf](../../platform-image/recipes-security/enclave-access/files/10-enclave.conf) |
| R12 | The device identity stays in the fTPM and is never the same key as a board key | proposed, pending owner approval | SPEC rows `ftpm`, `secure-key-handling` |

R6 to R11 set no size, message format or timeout: those belong to go-xkms.
R10 is measured by `scripts/xkms/burnin/netface.sh` (see [burn-in.md](../xkms-board/burn-in.md)). Its thresholds are script options, not requirements.

## 4. Open questions

For go-xkms, which has to define them first (go-xkms#1573):

1. The wire protocol and the direct-attach transport. The network transport security is settled: the existing go-xkms service API over mutual TLS, with no new protocol for this device.
2. Whether xkmsd is one process or two (a network listener and a key holder), and so whether R8's local socket is needed.
3. How xkmsd asks for device attestation, and which evidence it expects beyond the fTPM's `tpm` format (SPEC row `device-lifecycle`).

For the owner, or for this repository:

4. Whether the enclave interface allows several processes at once, its message size limit and its behaviour after an enclave reset. The driver source at the kernel commit in `platform-image/manifest.lock` (`drivers/firmware/imx/se_ctrl.c`, `ele_common.c`) shows this:
   - Several processes can open the interface. Each open descriptor has its own context, and one command is in flight per interface; the others wait.
   - The size field in the message header is 8 bits and counts 32-bit words, so a command message is at most 1020 bytes. The driver refuses a message whose length differs from that field.
   - The driver has no handling for an enclave reset, only a response timeout. The first command from user space raises the default timeout from 5 seconds to 5000 seconds; `/sys/kernel/se/se_rcv_msg_timeout` changes it. After a timeout, the driver refuses commands with `EBUSY` until a late response arrives or the `circuit_breaker_reset` attribute is written.

   Still **unconfirmed**: whether the enclave itself accepts less than the driver's limit, and what a descriptor sees after an enclave reset.
5. Whether the enclave driver works on the FRDM-IMX95-PRO: **unconfirmed**. The board's device tree in the pinned kernel describes the enclave interface.
6. The form of enforced runtime integrity (R9; threat model TH17). The IMA log is in the image and only measures.
7. The 10 GbE card: its availability and documentation, and the DMA protection its port needs.

The SE051 is not part of this design, which leaves it unused and puts no key in it. Its role is an open question for the owner ([architecture.md](../secure-key-handling/architecture.md#the-se051-secure-element)).

What the board itself must confirm (the enclave node of question 5, the port paths, the access rule and the listener posture) is the read-only and RAM-only list in [board-validation.md](board-validation.md).

## 5. What this design does not do

- It defines no protocol message, port number, timeout or size.
- It builds nothing and touches no fuse, life-cycle or board step.

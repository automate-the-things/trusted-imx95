# Stack — Architecture

> **Status: REFERENCE** · Last verified: 2026-12-09
> Where the FRDM-IMX95-PRO board sits in the stack. The whole stack is drawn in go-trusted-platform's [Stack Architecture](https://github.com/automate-the-things/go-trusted-platform/blob/main/docs/unified-architecture.md).

trusted-imx95 makes the NXP FRDM-IMX95-PRO a hardware security module for the stack. The board runs go-xkms's daemon, `xkmsd`, on its Linux side, with keys held by the EdgeLock secure enclave and the secure world. It is a remote member of the key tier: clients and the layers above reach it over the network, never in-process. go-xkms defines the wire protocol; go-trusted-platform provisions, enrolls and attests the board.

```mermaid
flowchart TB
    tp["go-trusted-platform<br/>provisions, enrolls, attests"]
    clients["go-xkms SDK clients"]
    subgraph board["FRDM-IMX95-PRO (this repository)"]
        direction TB
        xkmsd["xkmsd (go-xkms)<br/>platform-image recipe"]
        ele["EdgeLock enclave client<br/>secure-key-handling"]
        sw["secure world: TF-A, OP-TEE, fTPM"]
        sm["System Manager · boot container · self-defence"]
        m7["Cortex-M7: trusted-firmware board target"]
    end

    clients -->|"go-xkms service API, mutual TLS over 1 GbE / 10 GbE"| xkmsd
    tp -.->|"device lifecycle (planned)"| board
    xkmsd -.->|"ELE key store backend (planned)"| ele
    xkmsd -.->|"fTPM (planned)"| sw
```

| Piece | Status |
|---|---|
| `xkms-board`: a static arm64 `xkmsd` build, deployed with rollback, burn-in | In progress |
| `boot-container`, `system-manager-config`, `hsm-self-defence` | In progress |
| `platform-image`, `secure-world`, `ftpm`, `secure-key-handling`, `oem-key-provisioning` | Planned |
| `hsm-device-protocol`: how the board serves as a go-xkms HSM appliance | Planned; the transport and protocol are open questions in go-xkms ([xkmsd-node](../hsm-device-protocol/xkmsd-node.md)) |
| `device-lifecycle`: enrollment and attestation by go-trusted-platform | Planned |

The repository has no Go module. Its status per feature is in [SPEC](../SPEC.md).

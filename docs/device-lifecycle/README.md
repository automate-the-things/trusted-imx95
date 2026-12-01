# device-lifecycle: feature folder index

> **Status: INDEX, PROVISIONAL, pending go-trusted-platform's hsm-device-lifecycle row and the owner (#25, #177)** · Row: device-lifecycle · Issue: #25

## Purpose

This folder is the device side of go-trusted-platform's `hsm-device-lifecycle` row (see [SPEC.md](../SPEC.md), row `device-lifecycle`). The board has a firmware TPM, so the device attests through that TPM, and go-xkms's `device-attest-01` challenge, `tpm` format, is the route to a certificate. The go-trusted-platform row is blocked, so everything here is provisional (#25). The enclave attestation comes first and the Cortex-A55 calls the enclave ([architecture.md](architecture.md)). This index lists the documents and gathers their owner questions in one place; it decides nothing.

## Documents

| Document | Question it answers | Status (from the file's own status line) |
|---|---|---|
| [architecture.md](architecture.md) | The device-side order, the open items for go-xkms, and where the life cycle closes | PROVISIONAL, pending go-xkms and go-trusted-platform |
| [evidence-bundle.md](evidence-bundle.md) | What the device hands to endorse-01 | PROPOSED, pending owner approval, go-xkms and go-trusted-platform |
| [decommission-runbook.md](decommission-runbook.md) | The ordered decommission steps, who acts, and what is not described | PROPOSED, pending owner approval, documentation only; nothing here is scripted, and no step is run on a development board |
| [../ftpm/README.md](../ftpm/README.md) | The firmware TPM design: components, NV storage, EK lifecycle, measured boot | NORMATIVE |

## How the pieces fit

- The decided order and the open items for go-xkms: [architecture.md](architecture.md).
- TPM evidence: [ftpm](../ftpm/README.md).
- The evidence handed to endorse-01 (proposed): [evidence-bundle.md](evidence-bundle.md), and the A55 collector (`scripts/device-lifecycle/collect-evidence.sh`; it needs no Python, run-time needs and the opt-in recipe, which no image installs by default, in evidence-bundle.md). Verification and the wire format belong to go-xkms and go-trusted-platform; this repository ships no verifier.
- The row end to end: `make integration-test-device-lifecycle` (`test/integration/device_lifecycle_test.sh`) runs the A55 collector against doubles of the enclave call and the TPM, then a stand-in control plane, a test double and not an interface of this repository, through endorse-01, enroll-01 and device-attest-01 in the `tpm` format, and refuses every step out of order. It checks structure only; the root, the EK binding and the wire format stay open.
- Carriage and enrollment: go-trusted-platform's enrollment and attestation API (#884) and go-xkms's `hsm-device-protocol`.
- End of life: [decommission-runbook.md](decommission-runbook.md), where the life cycle closes, in [architecture.md](architecture.md#where-the-life-cycle-closes).

## What is open

- The root the enclave evidence chains to, and how the attestation binds the EK: go-xkms endorse-01 ([architecture.md](architecture.md#open-items-for-go-xkms)).
- The wire encoding and its carriage: go-trusted-platform #884 and go-xkms #1521.
- The EK template and handle: go-xkms endorse-01, with the fTPM row.
- A control-plane verb for decommissioning: go-trusted-platform.

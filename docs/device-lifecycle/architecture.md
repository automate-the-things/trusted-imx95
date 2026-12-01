# device-lifecycle: architecture

> **Status: PROVISIONAL, pending go-xkms and go-trusted-platform** · Row: device-lifecycle · Issue: #177

## Decision

go-xkms's endorse-01 requires an EdgeLock enclave attestation before it certifies the fTPM's endorsement key (EK), and the Cortex-A55 calls the enclave's key API. The decision names no root, no binding and no wire format. The board has a firmware TPM, and the device follows the endorse-01, enroll-01, device-attest-01 sequence ([ftpm](../ftpm/README.md)).

## Device-side order

1. The Cortex-A55 asks the enclave for an attestation through the enclave's HSM API (RM00284 §3.12), with a nonce chosen by the verifier.
2. The Cortex-A55 reads the fTPM's EK (public part and template) from `/dev/tpmrm0` ([ftpm](../ftpm/README.md)).
3. The device hands the enclave attestation and the EK to go-xkms. endorse-01 checks the attestation, then certifies the EK.
4. enroll-01, then device-attest-01 in the `tpm` format.

A device-side proposal for what step 3 hands over is in [evidence-bundle.md](evidence-bundle.md) (proposed).

Which channel carries step 3 stays with go-xkms's `hsm-device-protocol` and go-trusted-platform's enrollment API.

Where the device-side steps stop, and where the life cycle closes: [Where the life cycle closes](#where-the-life-cycle-closes).

## Where the life cycle closes

- Steps 1 to 4 above run on a board in any life-cycle state and move none.
- The life cycle closes only at the provisioning station, never on a development board. The station belongs to the OEM key provisioning feature ([docs/oem-key-provisioning/](../oem-key-provisioning/architecture.md)).
- Development boards stay open, and their firmware TPM keeps its state in the root file system (see [docs/ftpm/](../ftpm/README.md)). Nothing more about that is said here.
- The collector and everything in `scripts/device-lifecycle/` read and compose only: they write no fuse, no life-cycle state and no RPMB, and `test/device_lifecycle_docs_test.sh` checks the folder's scripts against a named deny list.
- The life-cycle steps of decommissioning stay not described here; see [Not in this runbook](decommission-runbook.md#not-in-this-runbook).

Open: whether the station's checklist records the enclave attestation as a precondition for closing. Default: no; that is a verifier's concern (the root, below).

## What the public references give about the root

This section fixes no root; the root stays open for go-xkms. Which key signs the enclave's attestation response, how its public key or certificate is published, and the response's signature algorithm are not confirmed by the public references. NXP's HSM API reference (RM00284 §3.12) is the document to read for them. Public key attestation trusts whatever key the caller names as the attesting key, so its trust depends on how that key was put in place.

## Open items for go-xkms

The public references do not give these. Nothing here fixes them.

| Item | Why open | Belongs to |
|---|---|---|
| The root the enclave attestation chains to | No root is named in the references; see [what the public references give](#what-the-public-references-give-about-the-root) | go-xkms endorse-01 verifier; no issue exists yet |
| How the attestation binds the EK | The attestation's nonce is the verifier's; the EK is read separately in step 2, so nothing yet ties the two | go-xkms endorse-01; no issue exists yet |
| The wire format of the attestation and its carriage | Not specified in the references; a device-side proposal exists ([evidence-bundle.md](evidence-bundle.md), proposed) | go-trusted-platform #884 (enrollment and attestation API); go-xkms #1521 (`hsm-device-protocol`) |

Any requirement on the device beyond this decision is proposed. NXP documents are cited only, never copied.

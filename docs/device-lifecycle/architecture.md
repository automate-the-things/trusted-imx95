# device-lifecycle: architecture

> **Status: PROVISIONAL, pending go-xkms and go-trusted-platform** · Row: device-lifecycle · Issue: #177

## Decision

The owner decided (2026-11-23): go-xkms's endorse-01 requires an EdgeLock enclave attestation before it certifies the fTPM's endorsement key (EK), and the Cortex-A55 calls the enclave's key API. The decision names no root, no binding and no wire format. By the owner's decision the board has a firmware TPM, and the device follows the endorse-01, enroll-01, device-attest-01 sequence ([ftpm](../ftpm/README.md)).

The device-side order below is accepted (owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as written; plan 25, O1). The evidence bundle stays a proposal until go-xkms and go-trusted-platform fix the format. The root, the binding's verification and the wire format stay with go-xkms and go-trusted-platform; the answers accepted for them, and no more, are in [README.md](README.md#open-questions-for-the-owner) (A2, B1, B3, C2, F2), from [plan 25](../plans/25.md#open-questions).

## Device-side order

1. The Cortex-A55 asks the enclave for an attestation through the enclave's HSM API (RM00284 §3.12), with a nonce chosen by the verifier.
2. The Cortex-A55 reads the fTPM's EK (public part and template) from `/dev/tpmrm0` ([ftpm](../ftpm/README.md)).
3. The device hands the enclave attestation and the EK to go-xkms. endorse-01 checks the attestation, then certifies the EK.
4. enroll-01, then device-attest-01 in the `tpm` format.

A device-side proposal for what step 3 hands over is in [evidence-bundle.md](evidence-bundle.md) (proposed, pending owner approval).

Which channel carries step 3 stays with go-xkms's `hsm-device-protocol` and go-trusted-platform's enrollment API.

Where the device-side steps stop, and where the life cycle closes: [Where the life cycle closes](#where-the-life-cycle-closes).

## Where the life cycle closes

> Status: the owner's decision, cited; anything beyond it is proposed, pending owner approval.

- Steps 1 to 4 above run on a board in any life-cycle state and move none.
- The life cycle closes only at the provisioning station, never on a development board. The station belongs to the OEM key provisioning feature ([docs/oem-key-provisioning/](../oem-key-provisioning/architecture.md)).
- Development boards stay open, and their firmware TPM keeps its state in the root file system (see [docs/ftpm/](../ftpm/README.md)). Nothing more about that is said here.
- The collector and everything in `scripts/device-lifecycle/` read and compose only: they write no fuse, no life-cycle state and no RPMB, and `test/device_lifecycle_docs_test.sh` checks the folder's scripts against a named deny list.
- The life-cycle steps of decommissioning stay not described here; see [Not in this runbook](decommission-runbook.md#not-in-this-runbook).

Owner question G1, accepted (owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as written): no, the station's checklist does not record the enclave attestation as a precondition for closing; it is the verifier's concern (A2, the root, below).

## What the public references give about the root

This section fixes no root; the root stays open for go-xkms. Which key signs the enclave's attestation response, how its public key or certificate is published, and the response's signature algorithm are not confirmed by the public references. NXP's HSM API reference (RM00284 §3.12) is the document to read for them. Public key attestation trusts whatever key the caller names as the attesting key, so its trust depends on how that key was put in place.

## Security constraints

These are this project's design constraints for the device side of the life cycle, not vendor statements, and they are
provisional with the rest of this file. They fix no root, binding or wire format for go-xkms.

### Attestation evidence

- An enclave attestation counts only once a verifier has checked its signature against a root it trusts. Reading or
  printing a response is not verification, and the device-side length checks are not either
  ([evidence-bundle.md](evidence-bundle.md)).
- The nonce is the verifier's, and the verifier checks that the response carries it. The device never puts a value of
  its own in the nonce field, since that would let a replayed response verify.
- The OEM SRK hash in the enclave evidence identifies the signing root that secure boot checks against; it is not an
  attestation of the booted image. No claim of image attestation is made: it stays **unresolved**.
- The enclave attestation and the EK are two items bound only by the session that carries them. That binding does not
  prove that both come from the same device, so a verifier does not treat it as proof (see
  [Open items for go-xkms](#open-items-for-go-xkms)).
- An attestation-key certificate in the TPM's attestation format does not by itself show that the attestation key
  sits in the same TPM as the EK. That binding is shown from outside the TPM, never taken from the certificate alone.
- The fTPM's EK derives from a seed in secure-world storage, not from the chip: wiping that storage changes the EK. Whether a
  copy of that storage carries the EK to another board depends on its encryption: OP-TEE encrypts its objects with keys
  derived from the hardware unique key, so if that key is bound to the chip, copied files do not decrypt on another
  board, and whether the i.MX 95 port derives it from the enclave is **unconfirmed**
  ([ftpm NV storage](../ftpm/README.md#nv-storage)). Copying the encrypted files is not the same as obtaining the
  decrypted seed: whoever holds the decrypted seed has the EK on any board. An EK alone is therefore never evidence of a particular chip, and a
  factory record of an EK is only as trustworthy as the place that made it.

### Enrollment

- The device's operational key is generated in the enclave and never leaves it. An enrollment in which the CA or any
  other party sends the device a private key does not meet this row.
- Possession is proved by the request's own signature over the key; the evidence that the key is enclave-held and of
  the device's state is carried with the request, not assumed.
- The attestation evidence names the requested public key, directly or by a reference a verifier can check. Evidence
  that does not cover the requested key is not accepted for the request.

### Life cycle and decommission

- Nothing on a development board moves the chip's life cycle; the life cycle closes only at the provisioning station
  ([Where the life cycle closes](#where-the-life-cycle-closes)). No script in this row calls a life-cycle change, fuse
  write or RPMB write, from U-Boot or from Linux.
- A life-cycle move is not an erase: it is not shown to remove any key, so the key-store wipe is mandatory before a
  board leaves custody ([decommission-runbook.md](decommission-runbook.md#board-side-wipe)).
- A key-store wipe counts as irreversible only after hardware shows that a restored pre-deletion blob is rejected after
  a reset. Until then no board is called or released as sanitised after the wipe alone.
- Certificate revocation and the revoked device record cannot be undone and are done only once the board is certain
  to be retired, certificate revocation list first
  ([decommission-runbook.md](decommission-runbook.md#order-of-steps)). Field return and any other chip state move stay
  out of scope, and no decommission step is scripted until the owner approves a procedure.

## Open items for go-xkms

The public references do not give these. Nothing here fixes them.

| Item | Why open | Belongs to |
|---|---|---|
| The root the enclave attestation chains to | No root is named in the references; see [what the public references give](#what-the-public-references-give-about-the-root) | go-xkms endorse-01 verifier; no issue exists yet |
| How the attestation binds the EK | The attestation's nonce is the verifier's; the EK is read separately in step 2, so nothing yet ties the two | go-xkms endorse-01; no issue exists yet |
| The wire format of the attestation and its carriage | Not specified in the references; a device-side proposal exists ([evidence-bundle.md](evidence-bundle.md), proposed, pending owner approval) | go-trusted-platform #884 (GitHub #886) (enrollment and attestation API); go-xkms #1521 (GitHub #1573) (`hsm-device-protocol`) |

Any requirement on the device beyond this decision is proposed, pending owner approval. NXP documents are cited only, never copied.

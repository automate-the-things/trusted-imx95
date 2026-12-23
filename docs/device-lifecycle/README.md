# device-lifecycle: feature folder index

> **Status: INDEX, PROVISIONAL, pending go-trusted-platform's hsm-device-lifecycle row and the owner (#25, #177)** · Row: device-lifecycle · Issue: #25

## Purpose

This folder is the device side of go-trusted-platform's `hsm-device-lifecycle` row (see [SPEC.md](../SPEC.md), row `device-lifecycle`). The board has a firmware TPM, so the device attests through that TPM, and go-xkms's `device-attest-01` challenge, `tpm` format, is the route to a certificate. The go-trusted-platform row is blocked, so everything here is provisional (#25). The owner decided the order and the caller: the enclave attestation comes first and the Cortex-A55 calls the enclave ([architecture.md](architecture.md)). This index lists the documents and gathers their owner questions in one place; it decides nothing.

## Documents

| Document | Question it answers | Status (from the file's own status line) |
|---|---|---|
| [architecture.md](architecture.md) | The device-side order, the open items for go-xkms, and where the life cycle closes | PROVISIONAL, pending go-xkms and go-trusted-platform |
| [evidence-bundle.md](evidence-bundle.md) | What the device hands to endorse-01 | PROPOSED, pending owner approval, go-xkms and go-trusted-platform |
| [board-validation.md](board-validation.md) | The board steps D1 to D3, their commands, files and classes, and the host check of a D3 capture | PROPOSED, pending owner approval; no step has been run on the board |
| [decommission-runbook.md](decommission-runbook.md) | The ordered decommission steps, who acts, and what is not described | PROPOSED, pending owner approval, documentation only; nothing here is scripted, and no step is run on a development board |
| [../ftpm/README.md](../ftpm/README.md) | The firmware TPM design: components, NV storage, EK lifecycle, measured boot | NORMATIVE |

## How the pieces fit

- The decided order and the open items for go-xkms: [architecture.md](architecture.md).
- TPM evidence: [ftpm](../ftpm/README.md).
- The evidence handed to endorse-01 (proposed): [evidence-bundle.md](evidence-bundle.md), and the A55 collector (`scripts/device-lifecycle/collect-evidence.sh`; it needs no Python, run-time needs and the opt-in recipe, which no image installs by default, in evidence-bundle.md). Verification and the wire format belong to go-xkms and go-trusted-platform; this repository ships no verifier.
- The row end to end: `make integration-test-device-lifecycle` (`test/integration/device_lifecycle_test.sh`) runs the A55 collector against doubles of the enclave call and the TPM, then a stand-in control plane, a test double and not an interface of this repository, through endorse-01, enroll-01 and device-attest-01 in the `tpm` format, and refuses every step out of order. It checks structure only; the root, the EK binding and the wire format stay open.
- On the board: [board-validation.md](board-validation.md) gives steps D1 to D3; `make device-lifecycle-capture-check DL_CAPTURE=<dir>` judges a capture of D3 on a host.
- Carriage and enrollment: go-trusted-platform's enrollment and attestation API (go-trusted-platform#886) and go-xkms's `hsm-device-protocol`.
- End of life: [decommission-runbook.md](decommission-runbook.md), where the life cycle closes, in [architecture.md](architecture.md#where-the-life-cycle-closes).

## Open questions for the owner

Thirty-one questions, each the owner's to decide; the owner has answered some of them. A1 and F1 are the owner's decision ([architecture.md](architecture.md#decision)). A2, A3, B1, B3, C1 to C3, E1 to E4, E6, E7, F2 and G1 are answered as [plan 25](../plans/25.md#open-questions) recommends: accepted (owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as written), and their "Rec." cell states the plan's answer, no more. For E1 to E7 the accepted answer adds: nothing is scripted and a development board's life cycle is left as it is. B2, B5 to B10 and D2 are settled as their cells state; programming the RPMB key on production devices stays open. Every other question stays open until the owner answers it. Where a question also stands in a linked document, that document's text wins. A "Rec." cell that does not start "accepted", "answered" or "settled" is the recommendation or provisional default, not a decision; "Overlap" names the questions that touch the same ground. Each lettered option a recommendation names is spelled out under [Options named in the recommendations](#options-named-in-the-recommendations).

The NXP root is the one answer that matters most. A2 (attestation Q2), C3 (enrollment Q3, first-request authority) and B1 (evidence-binding Q1) all turn on whether the enclave evidence chains to a root that go-trusted-platform will trust. A2 is the single answer that unblocks the others: C3 says it depends on it, and B1 says to re-examine (b) once it is known.

### Evidence and root

| Label | Question | Source | Rec. | Overlap |
|---|---|---|---|---|
| A1 | What evidence does the board present (enclave response, plus key attestation, token wrapper, or OP-TEE evidence)? | this list | answered: the owner's decision, see [architecture.md](architecture.md#decision) | C2 (wire encoding), B1 |
| A2 | What root does the evidence chain to (NXP key or CA, factory-pinned key, OEM-imported key)? | this list | accepted (owner decision 1873, queue item 456): a trust anchor held by go-xkms's endorse-01 verifier, taken from the vendor out of band and pinned there; never supplied by the device and never fetched from a vendor service when verifying. Which key it is waits for the vendor's answer | C3 and B1 turn on it; the answer here unblocks them |
| A3 | Which response versions are accepted, and how is freshness enforced? | this list | accepted (owner decision 1873, queue item 456): (a), versions 2 and 3, with the verifier's 16-byte nonce | B3 (nonce field) |
| A4 | Should EdgeLock 2GO be used for provisioning or attestation certificates? | this list | (c), decide after NXP confirms i.MX 95 support | C4 (NXP cloud in the enrollment path) |

### Binding and re-registration

| Label | Question | Source | Rec. | Overlap |
|---|---|---|---|---|
| B1 | Which binding between the TPM and the chip? | this list | accepted (owner decision 1873, queue item 456): (a) with (d), and B3 (b): the factory's record of the EK is what the verifier trusts, the attestation and the EK are presented in one session, and the session alone is not proof | A2 (root), A1, B3 |
| B2 | How is a re-created EK re-registered after an NV wipe? | this list | answered with B6: (b); the checks are go-xkms's endorse-01 | B6 is the same question from the ftpm side |
| B3 | Is a device-chosen value in the enclave nonce field acceptable at all? | this list | accepted (owner decision 1873, queue item 456): (b), the nonce stays the verifier's and carries nothing else | A3, B1 |
| B4 | Does the owner accept that the TPM's seeds are random, not chip-derived, on the code read? | this list | provisional default: (a) | B1, B7 |
| B5 | Which EK template (RSA 2048 or ECC P-256) and which handle? | [ftpm Q3](../ftpm/README.md#open-questions-for-the-owner) | settled: the RSA 2048 default template of the TCG EK Credential Profile, persistent at 0x81010001 ([EK lifecycle](../ftpm/README.md#ek-lifecycle)) | B2 |
| B6 | What clears the TPM, who may do it, and is the EK certificate revoked or reissued through endorse-01? | [ftpm Q4](../ftpm/README.md#open-questions-for-the-owner) | settled: only a full-image flash clears the TPM, this repository ships no `TPM2_Clear` path, and the certificate is reissued through endorse-01 against a fresh enclave statement ([EK lifecycle](../ftpm/README.md#ek-lifecycle)) | B2 (the same question), E4 (revocation) |
| B7 | Are the EK and attestation keys the device's TPM identity, held outside the enclave, rather than board keys under `secure-key-handling`? | [ftpm Q7](../ftpm/README.md#open-questions-for-the-owner) | settled: yes, they are the device's TPM identity, held outside the enclave ([EK lifecycle](../ftpm/README.md#ek-lifecycle)) | B1, B4 |
| B8 | Is RPMB wanted for the TPM's NV, or is REE FS accepted at first? | [ftpm Q1](../ftpm/README.md#open-questions-for-the-owner) | settled for the location: RPMB on production devices, the REE file system on development boards only ([NV storage](../ftpm/README.md#nv-storage)). Programming the RPMB key on production devices is open and the owner's alone | B6 (what a reflash does to NV) |
| B9 | Which fTPM TA source and revision? | [ftpm Q2](../ftpm/README.md#open-questions-for-the-owner) | settled: `optee_ftpm` 4.10.0 on the `ms-tpm-20-ref` commit that `secure-world/bsp.lock` pins | B4 |
| B10 | Image scope for the redeploy: the full image, or only part of it? | [ftpm Q5](../ftpm/README.md#open-questions-for-the-owner) | settled: the `ftpm` row needs no redeploy to the eMMC; an eMMC write is a separate approval, with the full image, after a backup of the stock contents ([later steps](../ftpm/README.md#later-steps-not-this-design)) | B6 |

### Enrollment protocol and first-request authority

| Label | Question | Source | Rec. | Overlap |
|---|---|---|---|---|
| C1 | Which enrollment protocol does the board use? | this list | accepted (owner decision 1873, queue item 456): (a), ACME with `device-attest-01`; the choice is go-trusted-platform's | F2 (channel) |
| C2 | How is the enclave's evidence encoded on the wire? | this list | accepted (owner decision 1873, queue item 456): (b), inside a RATS CMW; go-xkms and go-trusted-platform define the format (go-xkms#1573, go-trusted-platform#886), and the bundle here is offered to them as input | A1 (token wrapper), C1 |
| C3 | What authorises the first request? | this list | accepted (owner decision 1873, queue item 456): none until A2 is answered | A2 (the NXP root; the answer there unblocks this), B1 |
| C4 | Is an NXP cloud service acceptable in the enrollment path? | this list | (a), no | A4 |
| C5 | Does the SE051 take part in enrollment? | this list | (a), no, unless the `secure-key-handling` SE051 question is answered otherwise | B7 |

### Image attestation

| Label | Question | Source | Rec. | Overlap |
|---|---|---|---|---|
| D1 | How is the image attested (signing-root evidence only, plus a measured-boot or IMA log, or deferred)? | this list | image attestation stays unresolved; no pick | D2 |
| D2 | Measured-boot depth for `device-attest-01`: which gaps must close, and is evidence from U-Boot or the kernel accepted? | [ftpm Q6](../ftpm/README.md#open-questions-for-the-owner) | settled: on development boards every stage before Linux user space is accepted as a listed gap ([measured boot](../ftpm/README.md#measured-boot)) | D1 |

### End of life and RMA

| Label | Question | Source | Rec. | Overlap |
|---|---|---|---|---|
| E1 | What does end of life mean for a board: scrap, field return, or both? | this list | accepted (owner decision 1873, queue item 456): (a), scrap only, until its question 5 facts are confirmed | E5, E6 |
| E2 | Is the key-store wipe mandatory before a board leaves the owner's custody? | this list | accepted (owner decision 1873, queue item 456): (a), always | E3 |
| E3 | May any key outlive its device? | this list | accepted (owner decision 1873, queue item 456): (a), no key outlives its device, unless `hsm-device-protocol` needs migration | E2 |
| E4 | Which control-plane record is the revocation of record? | this list | accepted (owner decision 1873, queue item 456): (c), both, CRL first | B6 (revoked or reissued) |
| E5 | Should the board ever enter OEM locked? | this list | no recommendation | E1 |
| E6 | Who holds the authority to sign a field-return message? | this list | accepted (owner decision 1873, queue item 456): (b) if field return is allowed, otherwise (c) | E1 |
| E7 | Where should the decommission procedure live? | this list | accepted (owner decision 1873, queue item 456): (c), a runbook here plus a go-trusted-platform verb; runbook drafted, proposed ([decommission-runbook.md](decommission-runbook.md)) | none |

### Who calls the API

| Label | Question | Source | Rec. | Overlap |
|---|---|---|---|---|
| F1 | Which side calls the attestation API: Cortex-A55 Linux or Cortex-M7? | this list | answered: the owner's decision, see [architecture.md](architecture.md#decision) | none |
| F2 | Over which channel is the evidence carried: go-xkms's `hsm-device-protocol` or go-trusted-platform's enrollment and attestation API? | this list | accepted (owner decision 1873, queue item 456): go-xkms and go-trusted-platform define the channel (go-xkms#1573, go-trusted-platform#886); this list gives none, and plan 25's is the one xkmsd already holds to go-xkms under `hsm-device-protocol`, with no second listener on the device | C1 |

### Provisioning station

| Label | Question | Source | Rec. | Overlap |
|---|---|---|---|---|
| G1 | Should the provisioning station's checklist record the enclave attestation as a precondition for closing the life cycle? | [architecture.md](architecture.md#where-the-life-cycle-closes) | accepted (owner decision 1873, queue item 456): no, as proposed here: it is the verifier's concern (A2) | A2 |

### Options named in the recommendations

Each line spells out one lettered option from the Rec. column above, or from the paragraph on the NXP root; the letter belongs to that question only.

- **A3 (a)**: accept enclave responses of version 2 and version 3, and make every request carry a fresh 16-byte nonce that the verifier chooses.
- **A4 (c)**: make no EdgeLock 2GO choice until NXP confirms that the service supports the i.MX 95.
- **B1 (a)**: the factory records the TPM's endorsement key (EK) next to the chip's unique ID, and the verifier trusts that record the first time the device enrolls.
- **B1 (b)**: as (a), and the enclave response also covers the name of the TPM's attestation key, through a hash of the verifier's nonce and that name.
- **B1 (d)**: the device sends two independent pieces of evidence together, the enclave's signed statement and the TPM's own evidence, tied to each other only by arriving in the same session.
- **B2 (b)**: after an NV wipe, endorse-01 issues a new EK certificate against a fresh enclave statement.
- **B3 (b)**: the enclave's nonce field carries only the verifier's nonce, never a value the device chose, so the TPM is bound through B1 (d) instead.
- **B4 (a)**: accept TPM seeds that are random rather than derived from the chip, and rely on the EK the factory records under B1 (a).
- **C1 (a)**: the board enrolls over ACME with the `device-attest-01` challenge.
- **C2 (b)**: the enclave evidence travels inside a RATS conceptual message wrapper (CMW), so one encoding serves both an ACME challenge and a certificate request.
- **C4 (a)**: no NXP cloud service; enrollment talks only to go-trusted-platform.
- **C5 (a)**: the SE051 takes no part in enrollment; the enclave key is the device's identity.
- **E1 (a)**: a board at end of life is scrapped, and no part goes back to NXP.
- **E2 (a)**: the key store is always wiped before a board leaves the owner's custody.
- **E3 (a)**: no key ever leaves the enclave, so decommissioning destroys every key.
- **E4 (c)**: both the CA's revocation-list entry and the device record's revoked state count, the revocation-list entry first.
- **E6 (b)**: a field-return message is signed in a separate ceremony under two-person control.
- **E6 (c)**: nobody signs one, because policy disables field return.
- **E7 (c)**: both a runbook in this repository and a go-trusted-platform control-plane verb.

## What is blocked on what


- Waiting on go-trusted-platform: the format and channel that C2 and F2 leave to it (enrollment and attestation API, go-trusted-platform#886), and E7's control-plane verb.
- Blocked on go-xkms (#24 is in progress; the endorse-01 checks wait on go-xkms): the endorse-01 checks that B2 and B6 rely on; the trust anchor A2 pins in endorse-01, and the channel and format that C2 and F2 leave to it (`hsm-device-protocol`, go-xkms#1573).
- Blocked on NXP answers: which key A2's trust anchor is, A4 and C4 (EdgeLock 2GO support), E5 (what OEM locked does), and E1's question 5 facts. C3 follows A2.
- Decidable by the owner alone now: B4, C5, and the programming of the RPMB key on production devices (B8). D1 stays unresolved: no pick is supported yet.
- Answered by the owner: A1 and F1 ([architecture.md](architecture.md#decision)); A2, A3, B1, B3, C1 to C3, E1 to E4, E6, E7, F2 and G1, accepted (owner decision 1873, queue item 456) as [plan 25](../plans/25.md#open-questions) words them.

## What is open

- The root the enclave evidence chains to, and how the attestation binds the EK: go-xkms endorse-01 ([architecture.md](architecture.md#open-items-for-go-xkms)).
- The wire encoding and its carriage: go-trusted-platform#886 and go-xkms#1573.
- Programming the RPMB key on production devices: the owner ([ftpm](../ftpm/README.md#open-questions-for-the-owner)).
- A control-plane verb for decommissioning: go-trusted-platform.

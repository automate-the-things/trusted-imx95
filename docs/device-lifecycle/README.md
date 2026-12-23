# device-lifecycle: feature folder index

> **Status: NORMATIVE** · Scope: trusted-imx95 `device-lifecycle`, provisional (#25, #177) · Last verified: 2026-12-23
> Conflicts with this document are defects. Fix them here first.

## Purpose

This folder is the device side of go-trusted-platform's `hsm-device-lifecycle` row (see [SPEC.md](../SPEC.md), row `device-lifecycle`): how the board is attested, enrolled and retired. The board has a firmware TPM, so the device attests through that TPM, and go-xkms's `device-attest-01` challenge, `tpm` format, is the route to a certificate. An EdgeLock enclave attestation comes first, and the Cortex-A55 calls the enclave ([architecture.md](architecture.md)).

The row is provisional: go-trusted-platform's row and go-xkms's verifier are not done. Built here: the evidence collector, a host check of its board capture, and an integration test on test doubles. Not built here: a verifier, the wire format, enrollment against a real go-xkms, image attestation, and any decommissioning command. No step of [board-validation.md](board-validation.md) has a recorded board run.

## Documents

| Document | Question it answers | State |
|---|---|---|
| [architecture.md](architecture.md) | The device-side order, the security constraints, the open items for go-xkms, and where the life cycle closes | The order is fixed; root, EK binding and wire format are open |
| [evidence-bundle.md](evidence-bundle.md) | What the device hands to endorse-01 | The collector is built; the format is a proposal to go-xkms and go-trusted-platform |
| [cli.md](cli.md) | The commands: the collector, the capture check and the integration test, with every flag, variable and exit code | Built |
| [board-validation.md](board-validation.md) | The board steps D1 to D3, F1 and F2, their commands, files and classes, and the host check of a D3 capture | The check is built; no board run is recorded |
| [decommission-runbook.md](decommission-runbook.md) | The ordered decommission steps, who acts, and what is not described | Documentation only; nothing is scripted |
| [../ftpm/README.md](../ftpm/README.md) | The firmware TPM design: components, NV storage, EK lifecycle, measured boot | Row `ftpm` |

## How the pieces fit

- The order and the open items for go-xkms: [architecture.md](architecture.md).
- TPM evidence: [ftpm](../ftpm/README.md).
- The evidence handed to endorse-01: [evidence-bundle.md](evidence-bundle.md), composed on the Cortex-A55 by `scripts/device-lifecycle/collect-evidence.sh`. The collector needs no Python; its run-time needs and its opt-in recipe, which no image installs by default, are on that page. Verification and the wire format belong to go-xkms and go-trusted-platform; this repository ships no verifier.
- The row end to end on a host: `make integration-test-device-lifecycle` (`test/integration/device_lifecycle_test.sh`) runs the collector against doubles of the enclave call and the TPM, then a stand-in control plane (a test double, not an interface of this repository) through endorse-01, enroll-01 and device-attest-01 in the `tpm` format, and refuses every step out of order. It checks structure only.
- On the board: [board-validation.md](board-validation.md) gives the steps; `make device-lifecycle-capture-check DL_CAPTURE=<dir>` judges a capture of D3 on a host.
- Carriage and enrollment: go-trusted-platform's enrollment and attestation API (go-trusted-platform#886) and go-xkms's `hsm-device-protocol` (go-xkms#1573).
- End of life: [decommission-runbook.md](decommission-runbook.md); where the life cycle closes, in [architecture.md](architecture.md#where-the-life-cycle-closes).

## Rules

The labels A1 to G1 are used by the other pages and by [plan 25](../plans/25.md#open-questions). Each lettered option is spelled out under [Options named in the recommendations](#options-named-in-the-recommendations).

Nothing about retirement (E1 to E7) is scripted, and a development board's life cycle is left as it is.

| Label | Subject | Detail | Rule |
|---|---|---|---|
| A1 | The evidence the board presents | [architecture.md](architecture.md#decision) | The enclave's attestation response, before endorse-01 certifies the EK |
| A2 | The root the evidence chains to | [architecture.md](architecture.md#open-items-for-go-xkms) | A trust anchor held by go-xkms's endorse-01 verifier, taken from the vendor out of band and pinned there. The trust anchor is never supplied by the device and never fetched from a vendor service when verifying. Which key it is stays open |
| A3 | Response versions and freshness | [evidence-bundle.md](evidence-bundle.md#fields) | (a), versions 2 and 3, with the verifier's 16-byte nonce |
| B1 | The binding between the TPM and the chip | [architecture.md](architecture.md#attestation-evidence) | (a) with (d): the factory's record of the EK is what the verifier trusts. The attestation and the EK are presented in one session, and that session alone is not proof |
| B2 | Re-registration of an EK re-created after an NV wipe | [plan 378](../plans/378.md#owner-questions) | (b), a new certificate through endorse-01 |
| B3 | What the enclave nonce field carries | [evidence-bundle.md](evidence-bundle.md#fields) | (b), the verifier's nonce and nothing else |
| B5 | The EK template and handle | [ftpm, EK lifecycle](../ftpm/README.md#ek-lifecycle) | The TCG RSA 2048 default template, persistent at 0x81010001. The production image accepts no other value (`platform-image/recipes-core/images/trusted-imx95-image.bb:85`) |
| B6 | What clears the TPM | [plan 378](../plans/378.md#owner-questions) | A full-image flash only, where the NV is on `tee-data`; the repository ships no `TPM2_Clear` path. The certificate is then reissued as in B2 |
| B7 | The EK and the attestation keys | [ftpm, EK lifecycle](../ftpm/README.md#ek-lifecycle) | They are the device's TPM identity, held outside the enclave, not board keys of the `secure-key-handling` row |
| B8 | Where the TPM's NV lives | [ftpm, NV storage](../ftpm/README.md#nv-storage) | The REE file system on development boards, with no rollback protection; RPMB on production devices only. Programming the RPMB key is open (below) |
| B9 | The fTPM TA source and revision | [secure-world, the pins](../secure-world/build.md#the-pins) | `optee_ftpm` 4.10.0 |
| B10 | Writes to the eMMC for this work | [plan 378](../plans/378.md#owner-questions) | None is needed: the board steps boot from microSD or by serial download to RAM. A write of the eMMC needs its own approval |
| C1 | The enrollment protocol | go-trusted-platform | (a), ACME with `device-attest-01`; the choice is go-trusted-platform's |
| C2 | The encoding of the enclave's evidence | [evidence-bundle.md](evidence-bundle.md) | (b), inside a RATS CMW. go-xkms and go-trusted-platform define the format, and the bundle here is offered to them as input |
| C3 | What authorises the first request | go-xkms, go-trusted-platform | Nothing does until the key of A2 is known |
| C5 | The SE051 in enrollment | [secure-key-handling](../secure-key-handling/architecture.md) | (a), no part: the SE051 is unused |
| D2 | Measured-boot depth for `device-attest-01` | [ftpm, measured boot](../ftpm/README.md#measured-boot) | On development boards every stage before Linux user space is accepted as a listed gap |
| E1 | End of life | [decommission-runbook.md](decommission-runbook.md) | (a), scrap only, until NXP's field-return facts are confirmed |
| E2 | The key-store wipe before a board leaves custody | [decommission-runbook.md](decommission-runbook.md#board-side-wipe) | (a), always |
| E3 | Keys that outlive their device | [decommission-runbook.md](decommission-runbook.md#scope-and-defaults) | (a), none, unless `hsm-device-protocol` needs migration |
| E4 | The revocation of record | [decommission-runbook.md](decommission-runbook.md#control-plane-steps) | (c), both, the CRL first |
| E6 | Who signs a field-return message | [decommission-runbook.md](decommission-runbook.md#not-in-this-runbook) | (b) if field return is allowed, otherwise (c) |
| E7 | Where the decommission procedure lives | [decommission-runbook.md](decommission-runbook.md) | (c), a runbook here plus a go-trusted-platform verb; the verb does not exist |
| F1 | Who calls the attestation API | [architecture.md](architecture.md#decision) | Linux on the Cortex-A55 |
| F2 | The channel that carries the evidence | go-xkms, go-trusted-platform | The one xkmsd already holds to go-xkms under `hsm-device-protocol`, with no second listener on the device. go-xkms and go-trusted-platform define it |
| G1 | The enclave attestation in the provisioning station's checklist | [architecture.md](architecture.md#where-the-life-cycle-closes) | Not a precondition for closing the life cycle; it is the verifier's concern (A2) |

## Open questions for the owner

A "Rec." cell is a recommendation or a provisional default, not a decision.

| Label | Question | Waits on | Rec. |
|---|---|---|---|
| A4 | Should EdgeLock 2GO be used for provisioning or attestation certificates? | NXP: i.MX 95 support | (c), decide after NXP confirms i.MX 95 support |
| B4 | Is it accepted that the TPM's seeds are random, not chip-derived, on the code read? | the owner | (a) |
| B8 | When is the RPMB key programmed on production devices? | the owner ([ftpm question 1](../ftpm/README.md#open-questions-for-the-owner)) | none: the step is irreversible and needs the owner's approval; nothing in this repository performs it |
| C4 | Is an NXP cloud service acceptable in the enrollment path? | the owner, with A4 | (a), no |
| D1 | How is the image attested (signing-root evidence only, plus a measured-boot or IMA log, or deferred)? | the measured boot of the `ftpm` row | none; image attestation stays unresolved |
| E5 | Should the board ever enter OEM locked? | NXP: what OEM locked does | none |

### Options named in the recommendations

Each line spells out one lettered option of the tables above; the letter belongs to that label only.

- **A3 (a)**: accept enclave responses of version 2 and version 3, and make every request carry a fresh 16-byte nonce that the verifier chooses.
- **A4 (c)**: make no EdgeLock 2GO choice until NXP confirms that the service supports the i.MX 95.
- **B1 (a)**: the factory records the TPM's endorsement key (EK) next to the chip's unique ID, and the verifier trusts that record the first time the device enrolls.
- **B1 (d)**: the device sends two independent pieces of evidence together, the enclave's signed statement and the TPM's own evidence, tied to each other only by arriving in the same session.
- **B2 (b)**: after an NV wipe, endorse-01 issues a new EK certificate against a fresh enclave statement.
- **B3 (b)**: the enclave's nonce field carries only the verifier's nonce, never a value the device chose, so the TPM is bound through B1 (d) instead.
- **B4 (a)**: accept TPM seeds that are random rather than derived from the chip, and rely on the EK the factory records under B1 (a).
- **C1 (a)**: the board enrolls over ACME with the `device-attest-01` challenge.
- **C2 (b)**: the enclave evidence travels inside a RATS conceptual message wrapper (CMW), so one encoding serves both an ACME challenge and a certificate request.
- **C4 (a)**: no NXP cloud service; enrollment talks only to go-trusted-platform.
- **C5 (a)**: the SE051 takes no part in enrollment.
- **E1 (a)**: a board at end of life is scrapped, and no part goes back to NXP.
- **E2 (a)**: the key store is always wiped before a board leaves the owner's custody.
- **E3 (a)**: no key ever leaves the enclave, so decommissioning destroys every key.
- **E4 (c)**: both the CA's revocation-list entry and the device record's revoked state count, the revocation-list entry first.
- **E6 (b)**: a field-return message is signed in a separate ceremony under two-person control.
- **E6 (c)**: nobody signs one, because policy disables field return.
- **E7 (c)**: both a runbook in this repository and a go-trusted-platform control-plane verb.

## What is open

- The key the enclave evidence chains to, and how the attestation binds the EK: go-xkms endorse-01 ([architecture.md](architecture.md#open-items-for-go-xkms)). The verifier is go-xkms#2656. C3 waits on the key.
- The wire encoding and its carriage: go-trusted-platform#886 and go-xkms#1573.
- When the RPMB key is programmed on production devices (B8): the owner.
- How the TPM's NV protection level reaches the verifier. The image states it in `/usr/share/trusted-imx95/ftpm-nv-level`, and the bundle does not carry it; adding it needs a new bundle version ([ftpm questions 8 and 9](../ftpm/README.md#open-questions-for-the-owner)).
- A control-plane verb for decommissioning: go-trusted-platform.
- The questions of the table above.

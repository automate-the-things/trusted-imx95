# manifest-board-layers — design

> **Status: NORMATIVE** · Scope: trusted-imx95 `manifest-board-layers`, in progress · Last verified: 2026-12-23
> Conflicts with this document are defects. Fix them here first.

**Not complete.** This page is the target of the `manifest-board-layers` row of [SPEC.md](../SPEC.md); the slices are in
[plan 762](../plans/762.md). The collector is written, but no image recipe installs it and it has not been run on the board. There is no capture of the board. Today the board can compose only the enclave attestation and the TPM's endorsement key
([collect-evidence.sh](../device-lifecycle/cli.md#collect-evidencesh)). The collector, `scripts/manifest-board-layers/collect-layers.sh`,
puts that evidence, the quote, the event log, the IMA list and the endorsement-key certificate into one capture directory
for one nonce. It refuses a missing event log, so it can take no capture of the board until the boot stages measure. Its test
runs it on a host with doubles of the enclave command and the TPM tools; `tpm2_quote` has not been run against the
firmware TPM. [board-validation.md](board-validation.md) gives the steps for the board. The firmware and boot layers also wait on
[measured-boot-chain](../measured-boot-chain/README.md): its host check of a captured event log is built, and no boot
stage measures anything yet.

The host check of such a capture is built: `make manifest-evidence-capture-check` judges a directory of twelve named
files and verifies no signature. The collector writes ten of them; the operator adds the two fuse readings.
[cli.md](cli.md) lists the files and the checks.

When built, the row gives the verifier, for one nonce, enough hardware evidence to write
every layer of an attestation manifest for the board. The board
collects and forwards; verifying and writing the manifest are go-xkms's
(`hardware-root-endorsement`, `boot-evidence`, `ima-evidence`), and the format the
evidence travels in is the one go-xkms and go-trusted-platform define, to which
[device-lifecycle](../device-lifecycle/README.md) offers the board's side
([evidence-bundle.md](../device-lifecycle/evidence-bundle.md)).

## Evidence per manifest layer

| Manifest layer | Evidence the board is to supply | Source |
|---|---|---|
| hardware | the enclave's device attestation: chip identity, lifecycle, enclave firmware digest, root-key hash | the EdgeLock enclave, requested by the Cortex-A55 ([secure-key-handling](../secure-key-handling/architecture.md)) |
| firmware | the events of the secure monitor, the secure OS and the firmware TPM's trusted application, and the stages named as covered by the enclave's report | `measured-boot-chain` |
| boot | the events of the boot loader, the kernel, its command line and initrd | `measured-boot-chain` |
| os | the IMA measurement list | `measured-boot-chain`, [ima.md](../hsm-self-defence/ima.md) |
| binding | the firmware TPM quote over the registers, and the certificate that ties the TPM's endorsement key to the enclave's report | `ftpm`, go-xkms endorse-01 |

Every item is to be bound to the same verifier nonce: the enclave attestation
carries it, and the quote is taken over it.

## Acceptance

A capture of the board's evidence for one nonce, stored as a test fixture, holds
the enclave attestation, the quote, the event log and the endorsement-key
certificate, all bound to that nonce, and yields a claim for each of the
hardware, firmware, boot and os layers in go-xkms's verifier fixtures; the same
capture with the quote taken under a different nonce is refused.

# Decommission runbook for an i.MX 95 board

> **Status: PROPOSED, pending owner approval, documentation only; nothing here is scripted, and no step is run on a development board** · Row: device-lifecycle · Issue: #177

This runbook orders the decommission steps of a board and says who does what. It is not scripted until the owner approves.

## Scope and defaults

The four defaults below scope the runbook. Each stays proposed, pending the owner.

| Owner question | Default used here |
|---|---|
| What end of life means | Scrap only; no part goes back to NXP |
| Is the key-store wipe mandatory | Yes, always, before the board leaves the owner's custody |
| May a key outlive its device | No key outlives its device; step 2 therefore has nothing to export |
| The revocation of record | Both, the certificate revocation list first, then the device record |

No move of the chip's life cycle is described as a step to run on a development board, and the RPMB key is not programmed on development boards.

## Order of steps

Steps 3 and 4 come before the board leaves the operator's hands.

| # | Step | Who acts | Where | Section |
|---|---|---|---|---|
| 1 | Suspend the device (block its port, refuse boot credentials) | control plane operator, through go-trusted-platform | control plane | [Control-plane steps](#control-plane-steps) |
| 2 | Export or re-wrap a key that must outlive the device | nobody: under the defaults there is none | board | [Scope and defaults](#scope-and-defaults) |
| 3 | Wipe the enclave key store | technician with the board | board | [Board-side wipe](#board-side-wipe) |
| 4 | Revoke the device's certificates; publish the CRL | control plane operator | control plane | [Control-plane steps](#control-plane-steps) |
| 5 | Move the device record to revoked | control plane operator | control plane | [Control-plane steps](#control-plane-steps) |
| 6a | Wipe the rest of the board's storage | technician with the board | board | [Board-side wipe](#board-side-wipe) |
| 6b | Field return | not described here | board | [Not in this runbook](#not-in-this-runbook) |
| 6c | Retire for good by a chip state move | not described here | board | [Not in this runbook](#not-in-this-runbook) |
| 7 | Remove the serial from the fleet allow-list or EAB record | control plane operator | control plane | [Control-plane steps](#control-plane-steps) |

Steps 4 and 5 cannot be undone: a revoked serial stays revoked and the revoked record is terminal. Do them only once the board is certain to be retired.

## Board-side wipe

Step 3:

- Delete every key in the enclave key store with a deletion the enclave acknowledges for both the strict (sync) flag and the monotonic flag, as SPEC row `secure-key-handling` (owner decision 241) requires; close the store; remove the `nvm_daemon` storage directory.
- **Unresolved validation.** Whether the enclave rejects a restored pre-deletion blob after a reset is not yet shown. Until that is validated on hardware, the wipe is treated as recoverable, and a board is not called sanitised, and is not released as sanitised, after step 3 alone.
- The firmware TPM's NV and the PKCS#11 state live in the root file system and go with it, as [docs/SPEC.md](../SPEC.md) and [docs/ftpm/README.md](../ftpm/README.md#nv-storage) state; they are not restated here. On a board whose TPM data lives in the root file system, a cleared or erased root file system also ends the board's TPM identity (ftpm re-provisioning). A board with RPMB-backed fTPM storage ([docs/ftpm/README.md](../ftpm/README.md)) keeps its TPM identity across a root file system erase, and is not called sanitised until an owner-approved RPMB disposal procedure exists (proposed, pending owner approval); this runbook describes no RPMB step.

Step 6a (the rest of the storage):

- The eMMC wipe method and its effect on the media are **to be validated**; this page names no method.
- RPMB: nothing to wipe while RPMB is unused. RPMB stays with the owner; this runbook programs, wipes and enables
  nothing there.

## Control-plane steps

Steps 1, 4, 5 and 7 are requests to go-trusted-platform (issue #884 (GitHub #886)). Verb: none yet. Which go-trusted-platform operation moves a record to revoked is open. Until a verb exists, each step is a request to the control-plane operator, who acts in the order 1, then 4 (CRL first), then 5, then 7.

| # | Request | Verb |
|---|---|---|
| 1 | Suspend the device | none yet |
| 4 | Revoke the device's certificates at the platform CA; publish the CRL | none yet |
| 5 | Move the device record to revoked | none yet |
| 7 | Remove the serial from any fleet allow-list or EAB record | none yet |

## Not in this runbook

- 6b (field return) and 6c (retire for good by a chip state move): moves of the chip's state, treated as one-way. They stay not recommended pending the owner's decision, and this page gives no instruction for them.
- Any fuse or chip-state change on any board.
- RPMB: no key, no wipe, no enablement.
- A script, or a go-trusted-platform verb.

Both wait for the owner.

## Evidence of completion

The technician records, per board: the board serial; the date; the result of each step in the order table (done, not applicable, or refused, with the reason); and, for step 3, whether the enclave acknowledged both flags and whether the hardware validation above is done. A record holds no key, no secret and no key-store contents.

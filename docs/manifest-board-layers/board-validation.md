# manifest-board-layers: board validation

> **Status: PROPOSED, pending owner approval; no step has been run on the board** · Scope: trusted-imx95 `manifest-board-layers`, in progress (#762) · Last verified: 2026-12-27

**Not run, and not ready to run.** No step has been run on the board, and the steps are pending owner approval.
One question of the [plan](../plans/762.md) is open and holds the run back: where the capture that the row's
acceptance needs is stored (Q1). The key that signs the quote is the attestation key that go-xkms's enroll-01
certifies, and the EK certificate is the one that its endorse-01 stores in the TPM, at the NV index for EK certificates.
Neither exists yet: both wait for a go-xkms release ([plan](../plans/762.md), "Waits on other rows and projects").

The steps that take one capture of the evidence of every attestation-manifest layer on the reference board, and a
second capture under another nonce ([plan](../plans/762.md), "Board steps"). An operator runs them by hand; CI runs
none of them. Every step reads. None writes a fuse, the life cycle, the RPMB, a boot partition or a TPM NV index, and
none persists a key or extends a register. A TPM command can still make the firmware TPM save its own state, as
[the plan](../plans/762.md) says under its risks.

A capture is never committed to this repository: it carries the device's endorsement key (EK), the enclave's
identifiers and the fuse words.

## Before the steps

- The conditions of [device-lifecycle board validation](../device-lifecycle/board-validation.md#before-the-steps)
  hold here too, with two exceptions: this capture holds the twelve files that [cli.md](cli.md) lists, and a TPM
  command can make the firmware TPM save its own state ([plan](../plans/762.md), under its risks).
- No image recipe installs the layer collector. Copy `scripts/manifest-board-layers/collect-layers.sh`,
  `scripts/device-lifecycle/collect-evidence.sh` and the enclave client to a tmpfs on the board and run them from
  there. The collector needs `bash`, `coreutils` and `tpm2-tools`.
- The kernel shows the event log in `binary_bios_measurements`, a file it creates only when a boot stage hands it a
  log. By the pinned sources no stage does ([measured-boot.md](../ftpm/measured-boot.md)); no board run has confirmed
  that. The collector refuses a missing event log, so it writes no capture until the boot stages of the
  `measured-boot-chain` row (#761) measure.
- The operator supplies the quoting key and the EK certificate as arguments. The key is the enrolled
  attestation key; the file is a copy of the certificate that go-xkms's endorse-01 stored in the TPM.

## Steps

| Step | What the operator does | What it gives |
|---|---|---|
| M1 | reads the fuse words as step F1 of [device-lifecycle board validation](../device-lifecycle/board-validation.md#steps) | `fuses-before.txt` |
| M2 | makes the nonce on the host as step D3 there makes it, 32 lowercase hex digits | the nonce for M3 |
| M3 | runs the layer collector on the board, as below | the first capture directory, ten files |
| M4 | makes a second nonce as in M2 and runs the collector again with it and a new output directory | the second run's directory |
| M5 | reads the same fuse words again, in the same order, as step F2 there | `fuses-after.txt` |
| M6 | copies both directories to a host, adds the two fuse readings to the first, makes the different-nonce copy, and judges both, as below | the check lines |

**M3.** The command, run on the board:

```sh
ELE_ATTEST_CMD="<tmpfs>/ele_client attest" COLLECT_EVIDENCE_CMD="<tmpfs>/collect-evidence.sh" \
  <tmpfs>/collect-layers.sh --nonce <nonce> --response-version <version> \
  --ek-handle <handle> --ek-template <template> \
  --quote-key <key> --pcrs <selection> --ek-cert <file> -o <tmpfs>/<capture>
```

[cli.md](cli.md#collect-layerssh) describes every argument, default and exit code. For this step:

- `<version>`, `<handle>` and `<template>` are as step D3 of
  [device-lifecycle board validation](../device-lifecycle/board-validation.md#steps) takes them.
- `<key>` is a key that exists; the collector creates none. It is the attestation key that enroll-01 certified, named by its persistent handle.
- `<selection>` is the registers that the `measured-boot-chain` row allots.
- `<file>` is the EK certificate in DER. The operator reads it from the TPM's NV index first: `0x01C00002` for an RSA 2048 EK.

The collector checks every argument before it runs a command. It then takes the enclave attestation and the EK, then
the quote over the nonce and the public area of its key, and only then copies the event log, the IMA list and the
certificate. The lists only grow, so a list whose entries are extended into the quoted registers has a prefix that
replays to them; today IMA extends no register ([ima.md](../hsm-self-defence/ima.md)). The collector calls no TPM tool
but `tpm2_quote` and `tpm2_readpublic`. A failed step is named on stderr, the exit status is not zero, and no
directory is left.

`tpm2_quote` 5.7 has been run with a software TPM, with the collector's `-F serialized`, and the check of M6 reads the
quotes it wrote (`test/testdata/manifest-evidence-quote/`). That run did not pass the collector's `-f tss`, and it passed `-g sha256`, which
the collector does not.
`tpm2_quote` has not been run against the firmware TPM.

**M4.** The second run supplies the different-nonce case. On the host, once the first directory holds the fuse
readings, copy it and replace `quote.msg`, `quote.sig` and
`quote.pcrs` in the copy with those of the second run.

**M6.** On the host, for the first directory and for the copy of M4:

```sh
make manifest-evidence-capture-check MBL_CAPTURE=<dir>
```

Every check passes on the first directory. The copy of M4 fails `quote-nonce` and no other check. The check verifies
no signature and replays neither list; `scripts/manifest-evidence-capture-check.py --help` states what it judges and
what it does not.

## Results

No board run has been made. The test `test/manifest_layer_collector_test.sh` runs the collector on a host with
doubles of the enclave command and the TPM tools.

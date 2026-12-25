# device-lifecycle: board validation

> **Status: NORMATIVE** · Scope: trusted-imx95 `device-lifecycle`, provisional (#25); no step has a recorded board run · Last verified: 2026-12-23
> Conflicts with this document are defects. Fix them here first.

The steps that only the board can settle for this row, each with the command that is run, the file it writes into
the capture directory and its class. The classes are those of the plan ([plan](../plans/25.md), "Board steps"). None
of them is run by CI. D1 and D2 are the board steps of other rows and are judged by those rows' checks;
`make device-lifecycle-capture-check DL_CAPTURE=<dir>` judges the capture of D3 on a host, with no board.

Vendor document: RM00284 (EdgeLock Enclave Hardware Security Module API), Rev. 4.5, cited by section only.

## Before the steps

- No step writes the TPM, the enclave's storage or the eMMC. The collector and the enclave client are copied to a
  tmpfs on the board and run from there, and every file a step writes on the board is written there; nothing is
  installed.
- No step sets a fuse, changes the life cycle, writes the RPMB or an eMMC boot partition, reworks the board or arms
  tamper detection, and no step creates an EK or a key store.
- The board boots for these steps from microSD or from a serial
  download to RAM, never from its eMMC; every step only observes; and the fuse words are read before and after each
  run, and both readings go into the run record: steps F1 and F2 below, which the check below compares.
- The image is the `reefs` debug image, booted as the `ftpm` row boots its own board steps
  ([ftpm, board run](../ftpm/README.md#board-run)). It adds to the production image the `bash` the collector needs and
  a key-only ssh login (`platform-image/recipes-core/images/trusted-imx95-image-debug.bb`). It creates the same EK, and
  it carries `tpm2-tools`. The production image installs no debug shell and no ssh server. The opt-in collector recipe
  ([evidence-bundle.md](evidence-bundle.md#packaging)) is not needed: the collector runs from the tmpfs.
- The `ftpm` row's boot of this build's unsigned boot image waits for a statement that starting it changes no fuse word
  ([ftpm, board run](../ftpm/README.md#board-run)). These steps use the same boot and wait for the same statement.
- The enclave client is dynamically linked, and no image recipe names its library, `libele_hsm`. Copy the shared
  libraries that `scripts/ele-lib-build.sh` writes beside the client to the tmpfs too, and set `LD_LIBRARY_PATH` to that
  directory. This way of running the client has not been tried on a board.
- Run the steps on the board as root: only root and the group `xkmsd` can open the enclave node
  (`platform-image/recipes-security/enclave-access/`).
- A tmpfs does not survive a reboot. D2 reboots the board, so copy D1's files to the host before D2, and copy the
  collector, the client and its libraries to the board again before D3. Copy D3's files to the host before any reset
  for F2.
- The capture directory holds only the four files D3 names and the two fuse readings of F1 and F2. A capture is never
  committed to this repository: it carries the device's EK, the enclave's identifiers and the fuse words.

## Steps

| Step | Command | File it writes | Class |
|---|---|---|---|
| F1 | before D1: `nxpele read-common-fuse` for each fuse word of the run, run on the host through the [read-only wrapper](../oem-key-provisioning/cli.md#read-only-enclave-queries), its output saved in order on the host (or `fuse read` for the same words at the U-Boot prompt, saved from the console log) | `fuses-before.txt` | read-only fuse read |
| D1 | steps B1 and B2 of [secure-key-handling board validation](../secure-key-handling/board-validation.md) | that procedure's `b1-*` and `b2-*` files, in its own capture directory | read-only; the client runs from a tmpfs and writes there; a session only, no key store |
| D2 | the `ftpm` row's own board steps ([ftpm](../ftpm/README.md)) | that row's capture files | the `ftpm` row's; this procedure creates no EK |
| D3 | on the host, `od -An -tx1 -N16 /dev/urandom \| tr -d ' \n' > d3-nonce.hex`, copied to the board's tmpfs | `d3-nonce.hex` | host only |
| D3 | `ELE_ATTEST_CMD="<tmpfs>/ele_client attest" <tmpfs>/collect-evidence.sh --nonce "$(cat d3-nonce.hex)" --response-version <version> --ek-handle <handle> --ek-template <template> -o d3-bundle.json` | `d3-bundle.json` | RAM-only: the collector and the client run from a tmpfs and the bundle is written there; the TPM is only read (`tpm2_readpublic`) |
| D3 | `printf 'response_version=%s\nek_handle=%s\nek_template=%s\n' <version> <handle> <template> > d3-args.txt` | `d3-args.txt` | RAM-only |
| D3 | `tpm2_readpublic -c <handle> -f tss -o d3-ek.tss` | `d3-ek.tss` | read-only; the EK read a second time, at the same handle |
| F2 | after D3: the same command for the same words, in the same order, as F1 | `fuses-after.txt` | read-only fuse read |

**D1.** The enclave node, and `ele_client attest` with a fresh 16-byte challenge (RM00284 Rev. 4.5 §3.12). Judged by
`make skh-capture-check`.

**D2.** An EK is present at its handle and is the same after a reboot. The EK is the `ftpm` row's: RSA 2048 at
0x81010001 on the production image ([ftpm](../ftpm/README.md#ek-lifecycle)). Judged by `make ftpm-capture-check`.

**D3.** The collector, with `ELE_ATTEST_CMD` bound to the client and a nonce chosen on the host, writes a bundle from
the real enclave and the real fTPM. `<handle>` is the persistent handle D2 found, 0x81010001, and `<template>` is
`rsa2048`. `<version>` is the attestation API version of the response, 2 or 3, as the operator reads
it on the board: the client does not report it, so the bundle carries what the operator passes. How the operator reads
it is open ([client.md](../secure-key-handling/client.md#what-is-left-open)). The four files are copied from the tmpfs to
one capture directory on the host.

**F1 and F2.** The fuse words are read, never written, before the first step and after the last one, with the same
read-only command, the same words and the same order, so that the two readings are equal byte for byte when no step
changed a fuse. This document names no fuse word: the check compares the readings and parses no layout. Both files go
into the capture directory beside D3's four.

## The check

`make device-lifecycle-capture-check DL_CAPTURE=<dir>` prints one line per check and a summary, and exits 0 only when
no check fails ([cli.md](cli.md#make-device-lifecycle-capture-check)). An error a check does not expect fails that check with a line naming only the error's type, never a
traceback or the file's content, and the other checks still run. It makes the key-free checks of [evidence-bundle.md](evidence-bundle.md#checks-a-verifier-makes) and
verifies no signature: it holds no root, and the verifier is go-xkms's endorse-01.

| Check | Fails when |
|---|---|
| `files` | a file D3, F1 or F2 does not name, a missing file, an entry that is not a regular file |
| `bundle` | not one JSON object, a repeated key, another key set at any level, another `format`, `version` or `binding` than [evidence-bundle.md](evidence-bundle.md#fields), a response version other than the integer 2 or 3 or other than `d3-args.txt` passed, a signature or signed region that is not canonical unpadded base64url, a signature that is not 96 bytes, an empty signed region or one over 512 bytes; a `d3-args.txt` that is missing, is not UTF-8, has a line that is not one of its three `key=value` lines, repeats a key or lacks one |
| `nonce` | `d3-nonce.hex` missing, not UTF-8, not one line of hex or not 16 bytes, a bundle that is not one JSON object or has no `ele_attestation` object, a `verifier_nonce` or signed region that is not canonical unpadded base64url, a `verifier_nonce` other than `d3-nonce.hex`, the nonce not exactly once in the signed region |
| `ek` | a bundle that is not one JSON object or has no `ftpm_ek` object, `ftpm_ek.public` not canonical unpadded base64url or not equal to `d3-ek.tss`, a missing `d3-ek.tss`, an area under 4 bytes, a size field other than the remaining length, a type other than RSA (0x0001) or ECC (0x0023), a `d3-args.txt` that `bundle` refuses, a handle in it outside 0x81000000 to 0x81FFFFFF, a template in it that is not 1 to 64 of `[A-Za-z0-9._-]`, a template in the bundle other than the one in it |
| `fuses-unchanged` | `fuses-before.txt` or `fuses-after.txt` missing, not a regular file, empty, not ASCII or without a final newline, or the two not byte-equal; the line names the first line that differs and prints no fuse value |

The bundle carries no handle: the check confirms that `d3-ek.tss`, read at the handle `d3-args.txt` names, is the
EK of the bundle. A passing capture is no evidence that go-xkms accepts the bundle.

`test/device_lifecycle_capture_check_test.sh` writes passing captures with the real collector against doubles of the
enclave call and `tpm2_readpublic`, has the stand-in control plane's `endorse` accept each passing bundle, and checks
failing captures for each of the five checks. These rules have no failing capture:

- `bundle`: another key set at the top level or in `ftpm_ek`; an `ele_attestation` or `ftpm_ek` that is not an object; an
  integer `version` other than 1 (the capture has `true`); a signed region that is not base64url, and base64url that is
  not canonical; an empty signed region; a bundle that is not UTF-8.
- `d3-args.txt`, read by `bundle` and `ek`: not UTF-8, a repeated key, a missing key.
- `nonce`: more than one line in `d3-nonce.hex`; a bundle object without an `ele_attestation` object; a `verifier_nonce`
  or signed region that is not base64url.
- `ek`: a bundle object without an `ftpm_ek` object; an `ftpm_ek.public` that is not base64url; a template in
  `d3-args.txt` that the collector does not take.
- `fuses-unchanged`: a reading that is not ASCII, and one that is present but not a regular file.

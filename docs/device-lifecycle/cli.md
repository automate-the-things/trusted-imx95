# device-lifecycle: commands

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-23
> Conflicts with this document are defects. Fix them here first.

The commands of the `device-lifecycle` row. One runs on the board and only reads; the others run on a host. None writes a fuse, the RPMB, the TPM or the chip's life cycle.

| Command | Runs on | Purpose |
|---|---|---|
| [`collect-evidence.sh`](#collect-evidencesh) | board (Cortex-A55 Linux) | Compose the endorse-01 evidence bundle |
| [`make device-lifecycle-capture-check DL_CAPTURE=<dir>`](#make-device-lifecycle-capture-check) | host | Check a capture of board step D3 |
| [`device-lifecycle-capture-check.py`](#device-lifecycle-capture-checkpy) | host | The script behind that target |
| [`make integration-test-device-lifecycle`](#make-integration-test-device-lifecycle) | host | Run the row end to end on test doubles |

The `make` targets run from the repository root. There is no command that verifies a bundle, enrolls a board or decommissions one.

## collect-evidence.sh

`scripts/device-lifecycle/collect-evidence.sh` runs the enclave attestation, reads the firmware TPM's endorsement key (EK) and writes one JSON bundle. It verifies no signature. The bundle's fields are in [evidence-bundle.md](evidence-bundle.md#fields).

```text
ELE_ATTEST_CMD="<tmpfs>/ele_client attest" <tmpfs>/collect-evidence.sh --nonce HEX --response-version N \
    --ek-handle 0xHHHHHHHH --ek-template NAME -o OUT
```

It takes no positional argument. A flag given twice keeps the last value. There is no help flag: any unknown argument prints the usage line and exits 2.

| Flag | Value | Default | Required |
|---|---|---|---|
| `--nonce` | the verifier's nonce, exactly 32 hex digits (16 bytes) | none | yes |
| `--response-version` | the version of the enclave's attestation response, `2` or `3` | none | yes |
| `--ek-handle` | the EK's persistent handle, `0x81000000` to `0x81FFFFFF`, eight hex digits. The production image's EK is at `0x81010001` | none | yes |
| `--ek-template` | a name for the EK template, 1 to 64 characters of `A-Z a-z 0-9 . _ -`. It is copied into the bundle, not checked against the key. For the production image's EK use `rsa2048` | none | yes |
| `-o` | the bundle file to write. Not a directory, nor a link to one; its parent directory must exist and be writable. An existing file is replaced | none | yes |

| Variable | Value | Default | Required |
|---|---|---|---|
| `ELE_ATTEST_CMD` | the attestation command, split on spaces. It is run as `$ELE_ATTEST_CMD NONCE SIGNED_OUT SIGNATURE_OUT` and must write the signed region and the 96-byte signature to those two files and exit 0. With the client of this repository: `<path>/ele_client attest` ([client.md](../secure-key-handling/client.md)) | none | yes |

**Output.** On success, `collect-evidence: wrote OUT` on stdout, and OUT with mode 0600. Every refusal is one `collect-evidence: <reason>` line on stderr. OUT is written last, through a temporary file beside it, so a failed run leaves an existing OUT as it was.

| Exit code | Meaning |
|---|---|
| 0 | The bundle was written |
| 2 | Refused: a missing, unknown or malformed argument, `ELE_ATTEST_CMD` unset, a failed attestation, an empty output or a signature that is not 96 bytes, a failed `tpm2_readpublic`, an EK file with a wrong size, or OUT could not be written |
| other | A system tool failed outside those checks (for example `mktemp -d` with no writable temporary directory); its own status is returned |

When the attestation fails, or its output has the wrong shape, the TPM is not read.

**Needs.** `bash`, coreutils and `tpm2_readpublic` (tpm2-tools). No image installs the collector by default; [evidence-bundle.md](evidence-bundle.md#packaging) gives the opt-in recipe.

**Example.** `/run/d3` stands for a directory on a tmpfs of the board that already holds the collector and the client:

```bash
ELE_ATTEST_CMD="/run/d3/ele_client attest"
export ELE_ATTEST_CMD
/run/d3/collect-evidence.sh --nonce 00112233445566778899aabbccddeeff \
    --response-version 2 --ek-handle 0x81010001 --ek-template rsa2048 -o /run/d3/d3-bundle.json
```

In use, the nonce is a fresh one the verifier chose, never a fixed value.

## make device-lifecycle-capture-check

Checks a capture directory of board step D3 ([board-validation.md](board-validation.md)). It needs no board and verifies no signature.

| Variable | Value | Default | Required |
|---|---|---|---|
| `DL_CAPTURE` | the capture directory, from the environment or the `make` command line | none | yes |

The target runs `scripts/device-lifecycle-capture-check.py` with `python3 -I` on that directory.

| Exit code | Meaning |
|---|---|
| 0 | Every check passed |
| 2 | `DL_CAPTURE` is unset or empty, a check failed, or the directory is not usable. `make` returns 2 for any failed recipe; run the script itself to tell them apart |

```bash
make device-lifecycle-capture-check DL_CAPTURE=<dir>
```

## device-lifecycle-capture-check.py

Run `scripts/device-lifecycle-capture-check.py` with `python3 -I` from the repository root. It takes one positional argument, the capture directory, and no flag and no variable.

The directory holds exactly these files:

| File | Content |
|---|---|
| `d3-nonce.hex` | the nonce chosen on the host, one line of 32 hex digits |
| `d3-args.txt` | `response_version=`, `ek_handle=` and `ek_template=` lines, each once: the values passed to the collector |
| `d3-bundle.json` | the bundle the collector wrote |
| `d3-ek.tss` | the EK public area, read a second time at the same handle |
| `fuses-before.txt`, `fuses-after.txt` | the read-only fuse readings before the first step and after the last |

**Output.** One `PASS <check>: <detail>` or `FAIL <check>: <detail>` line for each of `files`, `bundle`, `nonce`, `ek` and `fuses-unchanged`, then a `SUMMARY` line that names the check and ends in `PASS` or `FAIL`. One failed check does not stop the others. What each check refuses is in [board-validation.md](board-validation.md#the-check).

| Exit code | Meaning |
|---|---|
| 0 | Every check passed |
| 1 | One or more checks failed |
| 2 | Usage: not exactly one argument, an argument that starts with `-`, or a path that is not a directory |

## make integration-test-device-lifecycle

Runs `test/integration/device_lifecycle_test.sh`: the collector against doubles of the enclave call and the TPM, then endorse-01, enroll-01 and device-attest-01 in the `tpm` format against a stand-in control plane. It takes no variable and needs no board and no TPM. It shows the order and the bundle's structure, not that go-xkms accepts the bundle.

| Exit code | Meaning |
|---|---|
| 0 | Every case passed |
| 2 | A case failed (`make`'s status for a failed recipe) |

```bash
make integration-test-device-lifecycle
```

`test/device_lifecycle/control_plane.py` and `test/device_lifecycle/bundle_fixture.py` are test doubles for this repository's own tests, not commands for users or for the provisioning station.

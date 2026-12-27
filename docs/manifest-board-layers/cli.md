# manifest-board-layers: commands

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

The commands of the `manifest-board-layers` row. One runs on the board: it reads the enclave, the firmware TPM and the
kernel's lists, and writes one new directory. The others run on a host, only read files and never touch a board, a TPM
or the enclave. The steps for the board are in [board-validation.md](board-validation.md).

| Command | Runs on | Purpose |
|---|---|---|
| [`collect-layers.sh`](#collect-layerssh) | board (Cortex-A55 Linux) | Write a capture of the evidence for one nonce |
| [`make manifest-evidence-capture-check MBL_CAPTURE=<dir>`](#make-manifest-evidence-capture-check) | host | Check a capture of the evidence for one nonce |
| [`manifest-evidence-capture-check.py`](#manifest-evidence-capture-checkpy) | host | The script behind that target |

`collect-layers.sh` writes ten of the [twelve files](#the-capture-directory) of a capture; the operator adds the two fuse
readings. It has not been run on the board, and no capture of the board is stored. The captures under
`test/fixtures/manifest-evidence/` are synthetic. The quotes under `test/testdata/manifest-evidence-quote/` were written by
`tpm2_quote` with a software TPM.

## collect-layers.sh

`scripts/manifest-board-layers/collect-layers.sh` takes the enclave attestation, the firmware TPM's endorsement key (EK)
and a quote over the nonce, copies the event log, the IMA list and the EK certificate, and writes them as one new
directory. It verifies nothing and creates no key.

```text
ELE_ATTEST_CMD="<tmpfs>/ele_client attest" COLLECT_EVIDENCE_CMD="<tmpfs>/collect-evidence.sh" \
  <tmpfs>/collect-layers.sh --nonce HEX32 --response-version N --ek-handle 0x81HHHHHH --ek-template NAME \
  --quote-key CONTEXT --pcrs SELECTION --ek-cert FILE [--event-log PATH] [--ima-list PATH] -o OUT_DIR
```

It takes no positional argument. A flag given twice keeps the last value. A value that holds a control character is
refused. There is no help flag: any unknown argument prints the usage line and exits 2.

| Flag | Value | Default | Required |
|---|---|---|---|
| `--nonce` | the verifier's nonce, exactly 32 lowercase hex digits (16 bytes) | none | yes |
| `--response-version` | the version of the enclave's attestation response, `2` or `3` | none | yes |
| `--ek-handle` | the EK's persistent handle, `0x81000000` to `0x81FFFFFF`, eight hex digits | none | yes |
| `--ek-template` | a name for the EK template, 1 to 64 characters of `A-Z a-z 0-9 . _ -` | none | yes |
| `--quote-key` | the key that signs the quote: a persistent handle in the same range, or a readable context file. The key must exist | none | yes |
| `--pcrs` | the registers to quote: a bank, a colon and registers `0` to `23` separated by commas, with `+` between banks, such as `sha256:0,1,2+sha1:10`. The banks are `sha1`, `sha256`, `sha384`, `sha512`, `sha3_256`, `sha3_384` and `sha3_512` | none | yes |
| `--ek-cert` | a readable file that holds the EK certificate in DER. The collector copies it and does not check its format | none | yes |
| `--event-log` | the boot event log, a readable file | `/sys/kernel/security/tpm0/binary_bios_measurements` | no |
| `--ima-list` | the IMA measurement list, a readable file | `/sys/kernel/security/ima/binary_runtime_measurements` | no |
| `-o` | the directory to write. It must not exist, not even as a link; its parent must be a directory in which the collector can create one. Slashes at the end are dropped | none | yes |

| Variable | Value | Default | Required |
|---|---|---|---|
| `COLLECT_EVIDENCE_CMD` | the command that runs [collect-evidence.sh](../device-lifecycle/cli.md#collect-evidencesh), split on spaces. The collector passes it the nonce, the response version, the two EK values and an output file | none | yes |
| `ELE_ATTEST_CMD` | the attestation command, which `collect-evidence.sh` runs; [its page](../device-lifecycle/cli.md#collect-evidencesh) describes it | none | yes |

**Output.** On success, `collect-layers: wrote OUT_DIR (add fuses-before.txt and fuses-after.txt)` on stdout, and OUT_DIR
with mode 0700. The files are those of [the capture directory](#the-capture-directory) without the two fuse readings. The
collector's own message for a refusal or a failed step is one `collect-layers: <reason>` line on stderr; the command that
failed can print more. OUT_DIR is built as a hidden temporary directory beside it and renamed last, so a run that fails
leaves no OUT_DIR.

| Exit code | Meaning |
|---|---|
| 0 | OUT_DIR was written |
| 1 | A step failed: the evidence bundle, `tpm2_quote`, `tpm2_readpublic`, a copy, an empty output file, the temporary directory or the rename. The message is `step failed: <step>; no capture was written` |
| 2 | Refused before any step ran: a missing, unknown or malformed argument, an unset variable, a file that cannot be read, an OUT_DIR that exists or a parent that is not a directory |
| 129, 130, 143 | Stopped by SIGHUP, SIGINT or SIGTERM. The temporary directory is removed |

A refusal of `collect-evidence.sh`, which exits 2 there, is a failed step here and exits 1.

**Needs.** `bash`, coreutils, `tpm2_quote` and `tpm2_readpublic` (tpm2-tools), `collect-evidence.sh` and the enclave client.
No image recipe installs the collector.

**Example.** `/run/m3` stands for a directory on a tmpfs of the board that already holds the two collectors, the client, a
context file of the quoting key and the EK certificate. The key, the registers and the certificate are placeholders:
[board-validation.md](board-validation.md#steps) says what a board run uses for each.

```bash
ELE_ATTEST_CMD="/run/m3/ele_client attest" COLLECT_EVIDENCE_CMD="/run/m3/collect-evidence.sh" \
  /run/m3/collect-layers.sh --nonce 00112233445566778899aabbccddeeff --response-version 2 \
  --ek-handle 0x81010001 --ek-template rsa2048 --quote-key /run/m3/ak.ctx --pcrs sha256:0,1,2 \
  --ek-cert /run/m3/ek-cert.der -o /run/m3/capture
```

In use, the nonce is a fresh one the verifier chose, never a fixed value.

## make manifest-evidence-capture-check

Run it from the repository root. It needs `python3`. First copy OUT_DIR from the board to the host and add
`fuses-before.txt` and `fuses-after.txt` to the copy, as steps M1, M5 and M6 of
[board-validation.md](board-validation.md#steps) say; without them the check fails.

| Variable | Value | Default | Required |
|---|---|---|---|
| `MBL_CAPTURE` | the capture directory. A path that holds a dollar sign is refused on the command line of `make`; set it in the environment: `MBL_CAPTURE='<dir>' make manifest-evidence-capture-check` | none | yes |

The target prints the script's lines. It exits 0 when every check passes. `make` returns 2 for every failure: a failed
check, a wrong directory or an unset `MBL_CAPTURE`. To tell them apart, read the output or run the script.

```bash
make manifest-evidence-capture-check MBL_CAPTURE=test/fixtures/manifest-evidence/good
```

## manifest-evidence-capture-check.py

Run `scripts/manifest-evidence-capture-check.py` with `python3 -I`. It takes one positional argument, the capture
directory. `-h` or `--help` prints the help text.

### The capture directory

The directory holds exactly these twelve files, with these names. Each one is a regular file, not a link, and not empty.

| File | Content | Largest size |
|---|---|---|
| `nonce.hex` | the verifier's nonce: 32 lowercase hex digits, with or without a newline at the end | 64 B |
| `args.txt` | the values passed to the collector | 16 KiB |
| `bundle.json` | the enclave attestation, as an [evidence bundle](../device-lifecycle/evidence-bundle.md#fields) | 64 KiB |
| `quote.msg` | the firmware TPM's quote (`TPMS_ATTEST`) | 4 KiB |
| `quote.sig` | the quote's signature (`TPMT_SIGNATURE`) | 4 KiB |
| `quote.pcrs` | the quoted register values, in the default format of `tpm2_quote -o` | 64 KiB |
| `ak.pub` | the public part of the key that signs the quote | 4 KiB |
| `event-log.raw` | the boot event log | 16 MiB |
| `ima-list.raw` | the IMA measurement list | 64 MiB |
| `ek-cert.der` | the certificate of the TPM's endorsement key | 64 KiB |
| `fuses-before.txt`, `fuses-after.txt` | the read-only fuse readings before the first step and after the last | 1 MiB each |

[`make measured-boot-check`](../measured-boot-chain/README.md) uses other file names, except `quote.msg` and `quote.sig`, and
another format for `quote.sig`, so it cannot read this directory as it is.

### The checks

| Check | Passes when |
|---|---|
| `files` | the directory holds the twelve files above and nothing else |
| `nonce` | `nonce.hex` has the form above |
| `hardware-nonce` | `bundle.json` follows the bundle rules of [device-lifecycle-capture-check.py](../device-lifecycle/cli.md#device-lifecycle-capture-checkpy), its `verifier_nonce` is the nonce, and the nonce occurs exactly once in the signed region |
| `quote-nonce` | `quote.msg` is one TPM quote, and its extra data is the nonce |
| `quote-registers` | `quote.pcrs` names the same registers as the quote, in the same order and at least one, each value has its bank's digest length, and the hash of the values is the digest in the quote. `quote.sig` names the hash, one of the seven below, and its scheme is RSASSA, RSAPSS or ECDSA |
| `quote-key` | `ak.pub` is one `TPM2B_PUBLIC` of an RSA or ECC (P-256, P-384 or P-521) key, with the `sign` attribute set and `decrypt` clear |
| `event-log` | `event-log.raw` is a crypto-agile log: the `Spec ID Event03` header event, then at least one event, each with one digest of the right length for every algorithm the header lists |
| `ima-list` | `ima-list.raw` is the kernel's binary list with SHA-1 template digests. It holds at least one entry, and each is for register 10 with the `ima-ng` or `ima-sig` template |
| `ek-certificate` | `ek-cert.der` is one X.509 certificate in DER, and its RSA or ECC (P-256, P-384 or P-521) public key is the key of `ftpm_ek.public` in `bundle.json` |
| `fuses-unchanged` | the two fuse files are the same, byte for byte |

A register selection, in `quote.msg` and in `quote.pcrs`, holds at most 16 banks, and the bitmap of each bank is 3 or 4
bytes long. Each bank is SHA-1, SHA-256, SHA-384, SHA-512, SHA3-256, SHA3-384 or SHA3-512. Any other selection in
`quote.msg` fails both `quote-nonce` and `quote-registers`; in `quote.pcrs` it fails `quote-registers`.

The script opens each file at most once, so every check that uses a file's content judges the same bytes.

### What a PASS does not say

- **No signature is verified.** The check holds no root key. It shows that the parts of a capture agree with each other,
  not who made them. Verifying is go-xkms's part.
- Only `files` looks at `args.txt`. The event log and the IMA list are checked for their form only: neither is replayed
  against the quoted registers, and no digest is recomputed.
- The certificate's key is compared with `ftpm_ek.public`. Its issuer, names, dates and extensions are not judged, and
  `ftpm_ek` is not compared with `args.txt`.
- The reader of `quote.pcrs` accepts files that `tpm2_quote` of tpm2-tools 5.7 wrote with a software TPM. It has not been
  tested on a file from the board.

### Output

One line for each check, in the order above: `PASS <check>: <detail>` or `FAIL <check>: <detail>`. A failed check does not
stop the others. The last line is `SUMMARY manifest-evidence-capture-check: PASS` or the same with `FAIL`. No fuse value is
printed. An unexpected error fails the check with `unexpected <error type>`.

| Exit code | Meaning |
|---|---|
| 0 | Every check passed, or the help text was printed |
| 1 | One or more checks failed |
| 2 | Usage: not exactly one argument, an argument that starts with `-` other than a lone `-h` or `--help`, or a path that is not a directory. The message goes to standard error |

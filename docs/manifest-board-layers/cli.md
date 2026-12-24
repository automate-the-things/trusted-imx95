# manifest-board-layers: commands

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-23
> Conflicts with this document are defects. Fix them here first.

The commands of the `manifest-board-layers` row. Both run on a host, only read files, and never touch a board, a TPM or
the enclave.

| Command | Runs on | Purpose |
|---|---|---|
| [`make manifest-evidence-capture-check MBL_CAPTURE=<dir>`](#make-manifest-evidence-capture-check) | host | Check a capture of the evidence for one nonce |
| [`manifest-evidence-capture-check.py`](#manifest-evidence-capture-checkpy) | host | The script behind that target |

No command in this repository writes such a capture yet. The board-side collector is a later slice of
[plan 762](../plans/762.md), and no capture of the board is stored. The captures under `test/fixtures/manifest-evidence/`
are synthetic. The quotes under `test/testdata/manifest-evidence-quote/` were written by `tpm2_quote` with a software TPM.

## make manifest-evidence-capture-check

Run it from the repository root. It needs `python3`.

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

[`make measured-boot-check`](../measured-boot-chain/README.md) uses other file names for its own capture, so it cannot
read this directory as it is.

### The checks

| Check | Passes when |
|---|---|
| `files` | the directory holds the twelve files above and nothing else |
| `nonce` | `nonce.hex` has the form above |
| `hardware-nonce` | `bundle.json` follows the bundle rules of [device-lifecycle-capture-check.py](../device-lifecycle/cli.md#device-lifecycle-capture-checkpy), its `verifier_nonce` is the nonce, and the nonce occurs exactly once in the signed region |
| `quote-nonce` | `quote.msg` is one TPM quote, and its extra data is the nonce |
| `quote-registers` | `quote.pcrs` names the same registers as the quote, at least one, and the hash of their values is the digest in the quote. The hash algorithm is the one `quote.sig` names, and its signature scheme is RSASSA, RSAPSS or ECDSA |
| `fuses-unchanged` | the two fuse files are the same, byte for byte |

A register selection, in `quote.msg` and in `quote.pcrs`, holds at most 16 banks, and the bitmap of each bank is 3 or 4
bytes long. Each bank is SHA-1, SHA-256, SHA-384, SHA-512, SHA3-256, SHA3-384 or SHA3-512. Any other selection in
`quote.msg` fails both `quote-nonce` and `quote-registers`; in `quote.pcrs` it fails `quote-registers`.

The script opens each file at most once, so every check that uses a file's content judges the same bytes.

### What a PASS does not say

- **No signature is verified.** The check holds no root key. It shows that the parts of a capture agree with each other,
  not who made them. Verifying is go-xkms's part.
- Only `files` looks at `args.txt`, `ak.pub`, `event-log.raw`, `ima-list.raw` and `ek-cert.der`. Their content is not read,
  and the event log is not replayed.
- The endorsement-key fields of the bundle are not compared with `args.txt` or with the certificate.
- The reader of `quote.pcrs` accepts files that `tpm2_quote` of tpm2-tools 5.7 wrote with a software TPM. It has not been
  tested on a file from the board.

### Output

One line for each check, in the order above: `PASS <check>: <detail>` or `FAIL <check>: <detail>`. A failed check does not
stop the others. The last line is `SUMMARY manifest-evidence-capture-check: PASS` or the same with `FAIL`. No fuse value is
printed.

| Exit code | Meaning |
|---|---|
| 0 | Every check passed |
| 1 | One or more checks failed |
| 2 | Usage: not exactly one argument, an unknown option, or a path that is not a directory |

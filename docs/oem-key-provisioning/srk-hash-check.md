# SRK hash check of a public SRK set

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-23
> Conflicts with this document are defects. Fix them here first.

This page belongs to the `oem-key-provisioning` row of [SPEC.md](../SPEC.md). [cli.md](cli.md) lists the commands.

A host-side check. It computes the SRK table hash of four public SRK keys or certificates and compares it with an
expected value kept in a file. It touches no board, no fuse and no life-cycle state; `test/okp_host_only_test.sh` reads its scripts and fails on any device-transport tool or path in them.

**Programming the SRK hash into a device is the owner's decision alone. It is not scripted here and this file gives
no command for it.** The same holds for the life-cycle close
([architecture.md](architecture.md#life-cycle-close)). The SRK hash fuses are never written on a
development board. They are written at the station only, with the owner's recorded approval, after a read-only read of
the silicon revision has given the hash width. The check prints no fuse word layout; where the hash goes on
the i.MX 95 is the fuse map's question.

## Use

```text
make srk-hash-check SRK_EXPECTED=<expected-hash-file> SRK_FILES="<srk0> <srk1> <srk2> <srk3>"
```

- `<expected-hash-file>` holds the expected hash as one hex string of 128 digits, any case. Whitespace is ignored.
  The check computes the B0 hash only; it cannot check the 64-digit hash of an A0 or A1 device.
- The four SRK files are PEM certificates (`BEGIN CERTIFICATE`) or PEM public keys in SubjectPublicKeyInfo form
  (`BEGIN PUBLIC KEY`), in SRK index order. Other labels are refused, including the PKCS#1 `BEGIN RSA PUBLIC KEY`.
  Convert such a key first, for example `openssl rsa -RSAPublicKey_in -pubin -in old.pem -pubout -out spki.pem`
  (the form `nxpcrypto key generate` writes as `.pub` is already SubjectPublicKeyInfo).
- Output: `SRK table hash: <hex>`, then `srk-hash-check: match` or `srk-hash-check: mismatch (expected <hex>)`,
  all on standard output. A refusal is one line on standard error; when an SPSDK step fails, the last lines of its log
  come before it.
- `AHAB_TEST_CURVE` is the curve of the throwaway signer: `secp384r1` (the default) or `secp256r1`. Any other value is
  refused. It does not change the hash.
- `SPSDK_VENV` and `TMPDIR` choose where the SPSDK environment and the work directory go; both must be outside the clone
  ([cli.md](cli.md#environment)).

The script's exit codes are 0 for a match, 1 for a mismatch or a failure to set up the SPSDK environment, and 2 for a
refused input or usage error. Only the line `srk-hash-check: mismatch` proves a mismatch. `make` returns 2 for any
failed recipe, so through `make` the causes look alike. A caller that must tell them apart runs the script directly:

```text
scripts/ahab/srk-hash-check.sh <expected-hash-file> <srk0> <srk1> <srk2> <srk3>
```

## What it refuses

- Any file whose PEM text holds a private key of any kind, encrypted or not.
- Any file that is not a PEM public key or PEM certificate (DER, empty, anything else).
- A key or certificate SPSDK cannot load, such as a truncated one.
- A file that does not exist.
- Any count of SRK files other than four.
- An expected-hash file that is not 128 hex digits.
- A work directory inside the clone.
- A value of `AHAB_TEST_CURVE` other than the two above.

It does not consult the list of public test SRKs. `scripts/ahab/srk-denylist.py` does
([cli.md](cli.md#public-test-srk-list)).

## How the hash is computed

With the SPSDK pinned in [scripts/ahab/requirements.txt](../../scripts/ahab/requirements.txt) (venv from
`scripts/ahab/spsdk-venv.sh`, outside the clone). `scripts/ahab/srk-hash.py` loads an AHAB configuration for the
`mimx9596` B0 OEM SRK set with the given files as the `srk_array` and prints the hash SPSDK derives from the table. It hashes only containers with `srk_set: oem`, never
a vendor (`nxp`) container wherever it stands, and fails closed when there is no OEM container or the OEM containers
carry different tables. `--srk-set nxp` selects the vendor-set containers instead, with the same fail-closed rules;
`scripts/ahab/boot-image.sh` takes both of its SRK table hashes this way, never by container position.
Nothing is signed or exported. SPSDK needs a signer to load a configuration; the script generates a throwaway key in
its own work directory (outside the clone, deleted on exit) and never uses it to sign. The check of the signing
side is in [boot-container/signing-pipeline.md](../boot-container/signing-pipeline.md).

`test/srk_hash_check_test.sh` covers match and mismatch with keys and with certificates, both signer curves, the refused
inputs (a wrong SRK count, a private key, a file that is not PEM, a truncated certificate, a bad expected-hash file and
another curve) and the container choice of `scripts/ahab/srk-hash.py`, on a test PKI generated per
run. Its expected value is the SRK hash that `nxpimage ahab verify` reports for a container exported
and signed with that PKI, not a value from the script under test.

## Provisional defaults

Each is the owner's to change.

- **Exactly four SRKs.** The i.MX 95 OEM SRK table in SPSDK holds four records; a set of another size is refused
  instead of padded.
- **PEM only.** Other encodings are refused rather than guessed.
- **Hash format.** The value SPSDK writes for the OEM SRK table (128 hex digits, SRK set `oem`, SRK table 0).
  Whether the device compares this digest or a truncation of it is the fuse map's question and is not confirmed
  here.
- **Expected-value custody.** The expected-hash file is supplied by the caller; this repository holds none for any
  device.

## Open

- Who writes the expected-hash file and from which ceremony record: the owner's.
- Whether the SRK set may have fewer than four keys on a real device: not given by the cited sources.

# OEM key provisioning — commands

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

This page lists the make targets and scripts of the `oem-key-provisioning` row of [SPEC.md](../SPEC.md): their
arguments, variables, defaults and exit codes, and whether each can reach a device. The design is in
[architecture.md](architecture.md).

## Rules for every command

- None of these commands writes a fuse, programs an RPMB key, changes a life cycle or imports a key into a device.
  Those steps need the owner's explicit approval, run at the provisioning station only and are not scripted here.
- Only `scripts/ahab/nxpele-ro.sh` can reach a device, and it only reads. Every other command runs on the host alone.
- Keys that the exercises make are throwaway test keys. Never use one on a device.
- Run the commands from the root of the clone.

## Summary

| Command | Purpose | Reaches a device |
|---|---|---|
| `make okp-keyexchange-test` | Build and check a key-exchange message on test keys | No |
| `make okp-import-tlv-test` | Build and check a wrapped-key blob on test keys | No |
| `make okp-chain-test` | Run the chain from exchange to import against a host-only double | No |
| `make okp-policy-check` | Check the trace of a provisioning run | No |
| `make okp-record-check` | Check the fields of one station record | No |
| `make integration-test-oem-key-provisioning` | Run the policy check on good and bad traces | No |
| `make srk-hash-check` | Compare an SRK table hash with an expected value | No |
| `scripts/ahab/srk-hash.py` | Print the SRK table hash of an AHAB configuration | No |
| `scripts/ahab/key-set.py` | Print the curve and hash of a set of SRK public keys | No |
| `scripts/ahab/srk-denylist.py` | Check keys or a hash against the public test SRKs | No |
| `scripts/ahab/srk-denylist-regen.sh` | Rebuild or check the list of public test SRKs | No |
| `scripts/ahab/okp-fixed-vectors-regen.sh` | Rebuild or check the fixed test vectors | No |
| `scripts/ahab/spsdk-venv.sh` | Create or check the pinned SPSDK environment | No |
| `scripts/ahab/nxpele-ro.sh` | Run one read-only `nxpele` command | **Yes, read only** |

`make` exits 0 when the recipe succeeds and 2 when it fails, whatever the script's own code was. Run the script
directly when the code matters.

## Environment

| Variable | Default | Meaning |
|---|---|---|
| `SPSDK_VENV` | `${XDG_CACHE_HOME:-$HOME/.cache}/trusted-imx95/spsdk-3.15.0-<id>` | Directory of the pinned SPSDK environment. `<id>` is the first 12 hex digits of the SHA-256 of the two lock files. It must be outside the clone. |
| `TMPDIR` | the system's temporary directory | Where the scripts make their work directory. It must be outside the clone. The work directory is removed on exit. |

Every command that uses SPSDK calls `scripts/ahab/spsdk-venv.sh` first, except the Python helpers, which are run with
that environment's `python`. The first call installs SPSDK and needs the network,
`python3 -m pip` and the flock utility.

## Exercises on test keys

These three targets take no argument and read the variables under [Environment](#environment). `okp-keyexchange-test`
also reads `AHAB_TEST_CURVE`, because it runs the [SRK hash check](#srk-hash-check); a value that check refuses fails
the target.

| Target | Test it runs | Exercise script | Described in |
|---|---|---|---|
| `okp-keyexchange-test` | `test/key_exchange_test.sh` | `scripts/ahab/key-exchange-test.sh` | [key-exchange-msg.md](key-exchange-msg.md) |
| `okp-import-tlv-test` | `test/key_import_test.sh` | `scripts/ahab/key-import-test.sh` | [key-import-tlv.md](key-import-tlv.md) |
| `okp-chain-test` | `test/key_chain_test.sh` | `scripts/ahab/key-chain-test.sh` | [key-chain.md](key-chain.md) |

```text
make okp-keyexchange-test
make okp-import-tlv-test
make okp-chain-test
```

Output: one `ok:` line per check that holds and one `FAIL:` line per check that does not. The exercise scripts take no
argument and exit 0 when every check holds, or 1 on a failed check or a setup failure.

### Helpers of the exercises

The exercises call these Python helpers. They use the `cryptography` package and not SPSDK, except that
`msg-sig-check.py` with a third argument reads the ML-DSA key with SPSDK's key class. Run them with the
`python` of the SPSDK environment. All are for test keys only.

| Command | Purpose | Exit codes |
|---|---|---|
| `msg-sig-check.py <message.bin> <signer public key PEM> [<ML-DSA signer public key>]` | Check the signature of a signed message, or with the third argument both signatures of a container with two SRK tables | 0 every signature valid; 1 a signature invalid, each one named; 2 message or key unusable, two SRK tables without the third argument, the third argument with one SRK table, or usage error |
| `key-import-check.py derive <own private key PEM> <peer public key PEM>` | Print the test master key as 64 hex digits | 0 printed; 2 input unusable or usage error |
| `key-import-check.py check <blob> <MK_SK hex file> <raw key file>` | Check a wrapped-key blob | 0 valid; 1 CMAC or key mismatch; 2 input unusable or usage error |
| `key-import-check.py kat <vectors JSON>` | Check the primitives against published vectors | 0 all match; 1 one differs; 2 file unusable or usage error |
| `enclave-double.py <own private key PEM> <message> <OEM public key PEM> <blob> <SHA-256 file>` | Play the device side of the import | 0 accepted; 1 refused; 2 input unusable or usage error |
| `okp-fixed-keys.py <output directory>` | Write the fixed test keys: `srk0.pem` to `srk3.pem`, `srk0.pub` to `srk3.pub`, `raw.bin` and `mksk.hex` | 0 written; 1 a file cannot be written; 2 not a directory, or usage error |

Anyone can recompute the keys that `okp-fixed-keys.py` writes. They protect nothing.

Examples, one shell session, on test keys. The keys go to a new directory outside the clone; delete it afterwards.

```text
PY="$(scripts/ahab/spsdk-venv.sh)/bin/python"
KEYS="$(mktemp -d)"
"$PY" -I scripts/ahab/okp-fixed-keys.py "$KEYS"
"$PY" -I scripts/ahab/msg-sig-check.py test/fixtures/okp-msg/key_exchange_req.msg test/fixtures/okp-msg/srk0.pub
"$PY" -I scripts/ahab/key-import-check.py check test/fixtures/okp-msg/key_import.tlv "$KEYS/mksk.hex" "$KEYS/raw.bin"
"$PY" -I scripts/ahab/key-import-check.py kat test/fixtures/okp-kat/rfc-vectors.json
```

`derive` needs two P-256 test keys:

```text
openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out "$KEYS/own.pem"
openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out "$KEYS/peer.pem"
openssl pkey -in "$KEYS/peer.pem" -pubout -out "$KEYS/peer.pub"
"$PY" -I scripts/ahab/key-import-check.py derive "$KEYS/own.pem" "$KEYS/peer.pub"
```

`enclave-double.py` needs a message and a blob made for the same key pair, as `scripts/ahab/key-chain-test.sh` makes them:

```text
"$PY" -I scripts/ahab/enclave-double.py <enclave.pem> <msg.bin> <oem.pub> <blob.bin> <key.sha256>
```

`scripts/ahab/okp-msg-config.sh` is sourced by the exercises, `scripts/ahab/okp-fixed-vectors-regen.sh`,
`scripts/ahab/srk-denylist-regen.sh` and `scripts/ahab/srk-hash-check.sh`, and is not a command. It sets `OKP_FAMILY` (`mimx9596`) and `OKP_REVISION` (`b0`) for the messages, and
`SRK_TABLE_FAMILY` and `SRK_TABLE_REVISION` with the same values for the SRK table. It defines the message configurations
they share and two byte helpers: `u16` prints a little-endian 16-bit value of a file, and `flip_byte` copies a file with
one byte changed.

## Provisioning trace check

```text
make okp-policy-check OKP_TRACE=<trace.jsonl>
python3 scripts/okp-policy-check.py <trace.jsonl>
```

Checks one recorded provisioning run against the rules in
[architecture.md](architecture.md#host-side-policy-check-of-a-provisioning-run). It reads the trace and the list of
public test SRKs, and nothing else.

| Input | Required | Meaning |
|---|---|---|
| `OKP_TRACE` | yes, for the make target | The trace: one JSON record per line, in the order the steps ran |
| first argument | yes, for the script | The same file |

| Exit code of the script | Meaning |
|---|---|
| 0 | The run kept every rule |
| 1 | A record breaks a rule, or the run is incomplete |
| 2 | The trace cannot be read or parsed, is not UTF-8 or holds no record, the list of public test SRKs cannot be loaded, or usage error |

Output: `ok N` or `FAIL N` for record N, `FAIL end of trace` for an incomplete run, then a summary.

`make integration-test-oem-key-provisioning` takes no variable. It runs the make target on traces that keep the rules
and traces that break them.

## Station record check

```text
make okp-record-check OKP_RECORD=<record.json>
python3 -I scripts/okp-record-check.py <record.json>
python3 -I scripts/okp-record-check.py --fields
```

Checks that one station record holds the required fields and no secret.
[record-format.md](record-format.md#what-the-checker-refuses) gives the rules. It opens that one file and prints no
value of the record. It does not check the station's signature: a pass is no proof of who wrote the record.

| Input | Required | Meaning |
|---|---|---|
| `OKP_RECORD` | yes, for the make target | The record, one JSON object |
| last argument | yes, for the script, except with `--fields` | The same file |
| `--fields` | no | Print the field names of a record, one per line, and read no file |

The script also has a mode for a record written before the irreversible step, with
[its own rules](record-format.md#pre-close-mode). `python3 -I scripts/okp-record-check.py -h` names its option.

| Exit code of the script | Meaning |
|---|---|
| 0 | The record is valid, or the field names are printed |
| 1 | The record is refused |
| 2 | The file cannot be read or is not JSON, or usage error |

Output: one line with `ok`, or one line per problem with the file and the JSON path.

## SRK hash check

```text
make srk-hash-check SRK_EXPECTED=<expected-hash-file> SRK_FILES="<srk0> <srk1> <srk2> <srk3>"
scripts/ahab/srk-hash-check.sh <expected-hash-file> <srk0> <srk1> <srk2> <srk3>
```

Compares the SRK table hash of four public keys or certificates with an expected value. [srk-hash-check.md](srk-hash-check.md)
gives the accepted files and what is refused.

| Variable | Required | Default | Meaning |
|---|---|---|---|
| `SRK_EXPECTED` | yes, for the make target | none | File with the expected hash, 128 hex digits |
| `SRK_FILES` | yes, for the make target | none | The four files in SRK index order. The value is split on spaces, so a path cannot hold one. |
| `AHAB_TEST_CURVE` | no | `secp384r1` | Curve of the throwaway signer SPSDK needs: `secp384r1` or `secp256r1`. It does not change the hash. |

| Exit code of the script | Meaning |
|---|---|
| 0 | The hashes match |
| 1 | The hashes differ, or the SPSDK environment could not be set up. Only the line `srk-hash-check: mismatch` proves a mismatch. |
| 2 | An input was refused, or usage error |

## SRK table hash and key set

Run both with the `python` of the SPSDK environment.

```text
"$(scripts/ahab/spsdk-venv.sh)/bin/python" -I scripts/ahab/srk-hash.py [--srk-set oem|nxp] <config.yaml>
"$(scripts/ahab/spsdk-venv.sh)/bin/python" -I scripts/ahab/key-set.py <public key>... [--pqc <public key>...]
```

- `srk-hash.py` prints the SRK table hash of an AHAB configuration in upper-case hex. `--srk-set` selects the OEM
  containers (`oem`, the default) or the vendor containers (`nxp`). Relative paths in the configuration resolve from
  the current directory. Exit codes: 0 printed; 1 no container of that set, containers with different tables, or a
  configuration SPSDK cannot load; 2 usage error.
- `key-set.py` prints `srk_type`, `curve`, `hash_type` and `prehash` for a set of ECDSA public keys on P-256, P-384 or
  P-521. With `--pqc` the set is hybrid: P-384 keys before the flag, ML-DSA-65 or ML-DSA-87 keys after it, and two more
  lines, `pqc_srk_type` and `pqc_param`. Exit codes: 0 printed; 1 a key or set it refuses; 2 no key, `--pqc` twice or
  without a key on each side, or another option.

Examples, with `PY` and `KEYS` from [Helpers of the exercises](#helpers-of-the-exercises):

```text
"$PY" -I scripts/ahab/srk-hash.py --srk-set oem <config.yaml>
"$PY" -I scripts/ahab/key-set.py "$KEYS/srk0.pub" "$KEYS/srk1.pub" "$KEYS/srk2.pub" "$KEYS/srk3.pub"
```

## Public test SRK list

`scripts/ahab/srk-denylist.txt` lists test SRKs whose private keys anyone can recompute. They must never sign an image
for a device or reach its fuses.

```text
"$(scripts/ahab/spsdk-venv.sh)/bin/python" -I scripts/ahab/srk-denylist.py check [--srk-hash <hex>] [<public key or certificate PEM>...]
"$(scripts/ahab/spsdk-venv.sh)/bin/python" -I scripts/ahab/srk-denylist.py derive <directory>
scripts/ahab/srk-denylist-regen.sh [--check]
```

- `check` needs `--srk-hash`, at least one PEM file, or both; `--srk-hash` comes first. Exit codes: 0 nothing is listed; 1 a
  key or the hash is listed, or the hash is malformed; 2 unreadable input or usage error. There is no override.
- `derive` prints the list lines for `srk0.pub` to `srk3.pub` in the directory. Exit codes: 0 printed; 1 a file is missing or
  holds no key; 2 usage error or no such directory.
- `srk-denylist-regen.sh` **overwrites** the list in the clone. With `--check` it writes nothing in the clone and
  compares a fresh list with the one there. Exit codes: 0 written, or equal; 1 different, usage error or a failure.

Examples, with `PY` and `KEYS` from [Helpers of the exercises](#helpers-of-the-exercises). The first exits 1, because
the key is on the list:

```text
"$PY" -I scripts/ahab/srk-denylist.py check "$KEYS/srk0.pub"
"$PY" -I scripts/ahab/srk-denylist.py derive "$KEYS"
scripts/ahab/srk-denylist-regen.sh --check
```

## Fixed test vectors

```text
scripts/ahab/okp-fixed-vectors-regen.sh [--check]
```

Without an option it **overwrites** `key_exchange_req.msg`, `key_import.tlv` and `srk0.pub` in `test/fixtures/okp-msg`.
With `--check` it writes nothing in the clone and compares fresh vectors with the ones there, except for the random
part of the message signature. Exit codes: 0 written, or equal; 1 different, usage error or a failure.

## SPSDK environment

```text
scripts/ahab/spsdk-venv.sh
```

Takes no argument. It creates the environment when it is absent, with hash checking required, or checks the version of
an existing one, then prints its path. Exit codes: 0 usable; 1 any failure, such as a hash mismatch, another SPSDK
version or a path inside the clone.

## Read-only enclave queries

```text
scripts/ahab/nxpele-ro.sh [global options] <command> [command options]
scripts/ahab/nxpele-ro.sh -f mimx9596 -p <serial port> get-info
```

**This command can reach a device.** It starts the first `nxpele` on `PATH`, and only for these commands, which read:
`get-info`, `get-events`, `read-common-fuse` and `read-shadow-fuse`. Any other command is refused before `nxpele`
starts.

| Global option | Value |
|---|---|
| `-t`, `--timeout`; `-p`, `--port`; `-u`, `--usb`; `-l`, `--lpcusbsio`; `-b`, `--buspal`; `-d`, `--device`; `-f`, `--family` | required |
| `--uboot-prompt`, `--buffer-addr`, `--buffer-size`, `--fb-addr`, `--fb-size` | required |
| `-v`, `-vv`, `-vvv`, `--verbose`, `--debug`, `--trace` | none |

The options and their defaults are `nxpele`'s own. A value follows as the next argument, or after `=` in the long form.
Any other option before the command, `--help` included, is refused.

Exit codes: 2 when the wrapper refuses the call or finds no `nxpele`; otherwise the exit code of `nxpele`, which can
also be 2. A refusal by the wrapper prints one line that starts with the wrapper's name.

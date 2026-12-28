# Secure key handling: commands

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

This page lists the make targets, the scripts and the client program of the secure-key-handling row, with every option,
default and exit code. The C functions are in [api.md](api.md). What the client does inside a call, and why, is in
[client.md](client.md).

## Make targets

Run them from the root of the repository. No target here reaches a board or an enclave. `make` itself exits 2 when a
recipe fails, whatever the exit code of the script; run the script directly to read its own exit code.

| Target | What it does | Network | In CI |
|---|---|---|---|
| `make ele-lib-check` | Checks the form of `secure-key-handling/ele-lib.lock` and the toolchain pin it names, then compares the lock with the platform image's pins inside this repository (`ele-lib-pins-check.py --tree-only`) | no | through the unit test `test/ele_lib_pins_check_test.sh`, on a copy of the tree |
| `make ele-lib` | Fetches the pinned library source, builds the library and `ele_client` for arm64, and writes them to `ELE_OUT` | yes | no |
| `make ele-client-test` | Fetches the pinned library source, then runs `test/ele_client_test.sh` with the backend tests required | yes | no |
| `make skh-policy-check SKH_TRACE=<file>` | Checks a trace of enclave operations against the row's rules | no | through the integration test |
| `make skh-capture-check SKH_CAPTURE=<dir>` | Checks the files captured by the steps of [board-validation.md](board-validation.md) | no | through the integration test |
| `make integration-test-secure-key-handling` | Runs both checks end to end on inputs that keep and break the rules | no | yes |

### Variables

| Variable | Used by | Default | Meaning |
|---|---|---|---|
| `ELE_BASE` | `ele-lib`, `ele-client-test` | `$XDG_CACHE_HOME/trusted-imx95/ele-lib`, or `$HOME/.cache/trusted-imx95/ele-lib` when `XDG_CACHE_HOME` is unset or empty | Work and cache directory. It must be outside the checkout. `ele-lib` uses `work` and `cache` under it, `ele-client-test` uses `src-work` |
| `ELE_OUT` | `ele-lib` | `.ele-lib/out` in the checkout | Output directory. It must be absent or empty, so empty it before a second build |
| `SKH_TRACE` | `skh-policy-check` | none; unset is an error | The trace file. Its value is expanded into the recipe's shell text, so use a plain path |
| `SKH_CAPTURE` | `skh-capture-check` | none; unset is an error | The capture directory. It is passed through the environment |
| `ELE_SRC` | `test/ele_client_test.sh` | unset | The unpacked library source. When it is unset, or has no `include/hsm`, the backend tests are skipped |
| `REQUIRE_ELE_SRC` | `test/ele_client_test.sh` | unset | `1` makes that skip a failure |

`make ele-client-test` sets `ELE_SRC` and `REQUIRE_ELE_SRC=1` itself.

## Scripts

### `scripts/ele-lib-build.sh`

```
scripts/ele-lib-build.sh --check-lock [--lock FILE]
scripts/ele-lib-build.sh --work DIR --out DIR [--cache DIR] [--lock FILE]
scripts/ele-lib-build.sh --work DIR --src-only [--lock FILE]
```

| Option | Default | Meaning |
|---|---|---|
| `--check-lock` | | Check the lock file and the toolchain pin it names, and stop. Offline |
| `--lock FILE` | `secure-key-handling/ele-lib.lock` | The lock file |
| `--work DIR` | none | Work directory. It must be outside the checkout and must not contain the checkout. It must be new, empty, or left by an earlier run (marked by the file `.ele-lib-build-work`). Only `src`, `git`, `toolchain` and `stage` under it are removed |
| `--out DIR` | none | Output directory, absent or empty |
| `--cache DIR` | `<work>/cache` | Where the toolchain archive is kept |
| `--src-only` | | Fetch and check the source into `<work>/src`, and build nothing |

The build writes the shared libraries (`*.so.*`), `ele_client` and `SHA256SUMS` to the output directory. The build log is
`<work>/build.log`. The script needs git, curl, sha256sum, tar with xz, make and a host C compiler. The cross toolchain is the one
`secure-world/bsp.lock` pins, named by `TOOLCHAIN_LOCK` in the lock file.

| Exit code | Meaning |
|---|---|
| 0 | Success |
| 1 | A refusal by the script, an unknown argument included, or a failed compile |
| other nonzero | A tool the script runs, such as git, curl or tar, failed; the script ends with that tool's status, which can also be 1 |

Check the lock offline, then build into two new directories outside the checkout:

```
scripts/ele-lib-build.sh --check-lock
scripts/ele-lib-build.sh --work /tmp/ele-work --out /tmp/ele-out
```

### `scripts/ele-lib-pins-check.py`

```
scripts/ele-lib-pins-check.py [--root DIR] [--tree-only] [--meta-imx DIR] [--meta-freescale DIR]
```

| Option | Default | Meaning |
|---|---|---|
| `--root DIR` | this repository | The tree to check |
| `--tree-only` | off | Run only the checks inside the repository. It cannot be joined with a layer option |
| `--meta-imx DIR` | none | A meta-imx checkout at the commit in `platform-image/manifest.lock`. Adds the recipe checks on the bbappend |
| `--meta-freescale DIR` | none | A meta-freescale checkout at the commit in `platform-image/manifest.lock`. Adds the `plat` check |

Each check prints `PASS`, `FAIL` or `INFO`, the check's name and a detail. The last line is `SUMMARY ele-lib-pins: PASS`
or `SUMMARY ele-lib-pins: FAIL`. On exit 2 there is no summary line, and the reason is on standard error. The checks are
described in [ele-lib-pins.md](ele-lib-pins.md).

| Exit code | Meaning |
|---|---|
| 0 | Every check passed |
| 1 | At least one check failed |
| 2 | Usage error, or an input the script cannot read |

Run the checks that need no layer checkout:

```
scripts/ele-lib-pins-check.py --tree-only
```

### `scripts/skh-policy-check.py`

```
scripts/skh-policy-check.py TRACE.jsonl
```

It takes one file and no option. The file holds one JSON object per line, as `ele_client --trace-fd` writes them. Each
record prints `ok N <verdict>` or `FAIL N <verdict>: <reasons>`. The last line is
`skh-policy-check: OK (N records keep the secure-key-handling row)`, or it says how many records break the row. The rules
are in [architecture.md](architecture.md#the-policy-check).

| Exit code | Meaning |
|---|---|
| 0 | Every record keeps the rules |
| 1 | At least one record breaks a rule |
| 2 | Usage error, unreadable file, a file that is not UTF-8, invalid JSON, a member given twice, a line that is not an object, a flag list that is not a list of strings, or no record |

Check the trace that the client examples below write:

```
scripts/skh-policy-check.py trace.jsonl
```

### `scripts/skh-capture-check.py`

```
scripts/skh-capture-check.py [--rule FILE] CAPTURE_DIR
```

| Option | Default | Meaning |
|---|---|---|
| `--rule FILE` | `platform-image/recipes-security/enclave-access/files/90-enclave-access.rules` | The access rule that gives the expected name, owner, group and mode of the enclave node. It must come first |

| Step | Files in the capture directory |
|---|---|
| B1, required | `b1-node.txt`, `b1-unit.txt` |
| B2, required | `b2-challenge.hex`, `b2-response-version.txt`, `b2-info.bin`, `b2-sig.bin`, `b2-trace.jsonl` |
| B3, optional | `b3-split.txt` |
| B4, optional | `b4-sig.bin`, `b4-trace.jsonl` |
| K1, optional | `k1-sig.bin`, `k1-pub.bin`, `k1-msg.bin`, `k1-trace.jsonl` |
| K2, optional | `k2-trace.jsonl` |

An optional step has all of its files or none. A file no step names is a failure.

The checks are `files`, `enclave-node`, `daemon-unit`, `attestation`, `trace`, `counter-split`, `signature`,
`k1-signature` and `k2-unsupported`. Each prints `PASS`, `FAIL`, `SKIP` or `UNKNOWN`. The last line is
`SUMMARY skh-capture-check: PASS` or `SUMMARY skh-capture-check: FAIL`.

K1 needs `openssl` on the host; without it K1 fails and is not skipped. K1 also writes temporary files, under `TMPDIR`
when it is set.

| Exit code | Meaning |
|---|---|
| 0 | No check is `FAIL` or `UNKNOWN` |
| 1 | At least one check is `FAIL` or `UNKNOWN` |
| 2 | Usage error, or the argument is not a directory |

Check a capture directory against the access rule of this repository:

```
scripts/skh-capture-check.py ./capture
```

## The client program

`ele_client` runs on the Cortex-A55 Linux side. `make ele-lib` builds it, and so does the opt-in image recipe
`trusted-imx95-ele-client`, which installs it in `${sbindir}`.

```
ele_client [options] <store-id> <nonce-fd> gen <key-params>
ele_client [options] <store-id> <nonce-fd> sign <key-params> <key-id> <msg-fd>
ele_client [options] <store-id> <nonce-fd> del <key-id>
ele_client [options] <store-id> <nonce-fd> put <data-id> <data-fd>
ele_client [options] <store-id> <nonce-fd> get <data-id>
ele_client [options] <store-id> <nonce-fd> pub <key-params> <key-id>
ele_client [options] attest <challenge-hex>
ele_client [options] attest <challenge-hex> <info-out> <sig-out>
```

`attest` opens no key store, so it takes no store identifier and no nonce.

### Commands

| Command | What it does | Standard output on success |
|---|---|---|
| `gen` | Generates a key pair inside the enclave | `key N <state>` |
| `sign` | Signs a message with an enclave key | The signature in hex, one line |
| `del` | Deletes a key | `deleted <state>` |
| `put` | Stores a data object | `stored N <state>` |
| `get` | Reads a data object | The data in hex, one line |
| `pub` | Reads the public key of an enclave key | X then Y in hex, one line |
| `attest` with one argument | Reads a device attestation | A line `info <hex>` and a line `sig <hex>` |
| `attest` with three arguments | The same, into two files | Nothing |

`<state>` is the commit state the client can claim; see [client.md](client.md).

**With the library that ships, `gen` and `del` never exit 0.** The library exposes no acknowledgement of the
rollback-protection flags, and the client does not claim one. They exit 1, or 3 when the outcome is unknown, and
write nothing to standard output. Read standard error: once the update may have run, it gives the commit state. After a
`gen` the key store may hold a key whose identifier is not printed; after a `del` that ran and exits 1,
the message names the key. The message of exit 3 names no key.

### Options

Options come before the command's first argument, in any order.

| Option | Accepted on | Meaning |
|---|---|---|
| `--split-confirmed` | `gen`, `sign`, `del` | The operator states that the enclave's counter split is configured. `gen` is refused without it, with exit 1, before the nonce is read. On `sign` and `del` it has no effect. The other commands refuse it with exit 2 |
| `--trace-fd N` | every command, once | Append one JSON record of the operation to descriptor N, which must be open for writing. `N` is a separate argument, at most 1023, and is not the nonce, message or data descriptor |
| `--raw` | `sign`, `get`, `pub`, `attest` with one argument | Write the result as bytes instead of hex. For `attest`, the signed information comes first, then the 96 signature bytes |

### Arguments

| Argument | Form |
|---|---|
| `<store-id>` | The key store identifier. Every number here is decimal, or hex after `0x`, and fits in 32 bits |
| `<nonce-fd>` | An open descriptor, at most 1023, that is not a terminal. It holds one line of 1 to 16 characters, ended by a newline or the end of the file: the key store nonce in decimal, or in hex after `0x`, at most 32 bits. The nonce is never taken from the command line |
| `<key-params>` | `ecdsa-p256` or `ecdsa-p384`. `ml-dsa-44`, `ml-dsa-65` and `ml-dsa-87` are known names that no firmware the client supports lists; they exit 4 |
| `<key-id>`, `<data-id>` | The identifier of the key or of the data object |
| `<msg-fd>` | An open descriptor, at most 1023, not the nonce's and not a terminal, holding 0 to 65536 bytes |
| `<data-fd>` | An open descriptor, at most 1023, not the nonce's and not a terminal, holding 1 to 2048 bytes |
| `<challenge-hex>` | 8 or 32 hex digits in either case, with no `0x`: a challenge of 4 or 16 bytes |
| `<info-out>`, `<sig-out>` | Two different paths for the signed region and the signature. Each file is written whole or not at all, with mode 0600. A failed second rename also removes an earlier signature file. The lock file `<info-out>.lock` stays beside the first, and neither path may be the other's path with `.lock` added ([client.md](client.md#attestation)) |

### Exit codes

| Exit code | Meaning |
|---|---|
| 0 | The operation succeeded and its result was written |
| 1 | The operation failed, or it succeeded without the claim the command needs, or the result or the trace could not be written. A key or a data object may exist: read the output |
| 2 | Usage error, or a setup failure before the operation: a descriptor, the nonce, the message or the data cannot be read, or the process cannot protect its memory |
| 3 | `gen`, `del` and `put` only. The result was lost after the enclave update started. The key store or the data storage may have changed, so inspect it before a retry |
| 4 | The key parameters are known and unsupported. The enclave was not called |

### Examples

The examples use key store 1, key 5 and data object 7. The nonce comes from a file that only the caller can read.

Sign a message file, and keep a trace:

```
ele_client --trace-fd 5 1 3 sign ecdsa-p256 5 4 3<nonce.txt 4<message.bin 5>>trace.jsonl
```

Read the public key of the same key, as bytes:

```
ele_client --raw 1 3 pub ecdsa-p256 5 3<nonce.txt >public-key.bin
```

Read a data object:

```
ele_client --raw 1 3 get 7 3<nonce.txt >data.bin
```

Read a device attestation for a fresh 16-byte challenge, into two files:

```
ele_client attest "$(od -An -tx1 -N16 /dev/urandom | tr -d ' \n')" info.bin sig.bin
```

**Warning: the next three commands change the device.** Run them only on a key store you may change.

`gen` creates a persistent key. Its update asks for the monotonic counter, which is backed by fuses and is finite, so a
used count does not come back. The client reads the counter split first and generates no key when none is configured.
State `--split-confirmed` only when the split is known to be configured:

```
ele_client --split-confirmed --trace-fd 5 1 3 gen ecdsa-p256 3<nonce.txt 5>>trace.jsonl
```

`put` stores the data under the identifier. The stored data is not rollback-protected:

```
ele_client 1 3 put 7 4 3<nonce.txt 4<data.bin
```

`del` deletes the key, and a deleted key cannot be recovered. Check the identifier first:

```
ele_client --trace-fd 5 1 3 del 5 3<nonce.txt 5>>trace.jsonl
```

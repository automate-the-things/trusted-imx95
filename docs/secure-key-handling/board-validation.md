# secure-key-handling: board validation

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

These are the steps that only the board can settle for the enclave client. Each has the command, the file it writes into
the capture directory and its class. CI runs none of them. No step has been run on the board.
`make skh-capture-check SKH_CAPTURE=<dir>` judges the capture on a host, with no enclave.

Vendor document: RM00284 (EdgeLock Enclave Hardware Security Module API), Rev. 4.5, cited by section only.

## Before the steps

- The capture directory holds only the files the steps below name. Any other file, a missing file of B1 or B2, or a
  step captured in part fails the check.
- Each attempt makes a new capture directory with `mkdir "$capture"`, which fails when the directory exists. Discard
  an attempt that fails or is interrupted as a whole and never resume it. The next attempt starts at B1 in another new
  directory, so files of two attempts never mix.
- `ele_client` is the host-built client of [client.md](client.md), copied to a tmpfs on the board and run from there.
  Nothing is installed, and no step writes outside the tmpfs.
- B4 and K1 take their key from a probe that is built outside the image and never installed. This procedure does not
  build that probe. The check judges the files it writes.
- No step sets a fuse, writes the RPMB or changes the life cycle. Only B4 and K1 would use a key store: a test key
  store with neither the strict nor the monotonic flag. No step creates a strict key store.
- **B4 and K1 are blocked** until the owner decides what evidence stands in for B3 ([B3](#b3-the-counter-split)). The
  check judges a B4 or K1 capture on its content. It does not decide whether the step may run.

## Steps

| Step | Command | File it writes | Class |
|---|---|---|---|
| B1 | `ls -l /dev/hsm0_ch0 > b1-node.txt` | `b1-node.txt` | read-only (listing and status commands) |
| B1 | `systemctl show -p Id -p LoadState -p ActiveState -p SubState <daemon-unit> > b1-unit.txt` | `b1-unit.txt` | read-only (listing and status commands) |
| B2 | `od -An -tx1 -N16 /dev/urandom \| tr -d ' \n' > b2-challenge.hex` in the capture directory, `$capture`; then, in an empty working directory on the tmpfs outside it, `ele_client --trace-fd 3 attest "$(cat "$capture"/b2-challenge.hex)" b2-info.bin b2-sig.bin 3> b2-trace.jsonl && cp b2-info.bin b2-sig.bin b2-trace.jsonl "$capture"/` | `b2-challenge.hex`, `b2-info.bin`, `b2-sig.bin`, `b2-trace.jsonl` | read-only; the binary is copied to a tmpfs and run from there, the attest writes into its working directory there and only the named files are copied into the capture after it exits 0; nothing is installed |
| B2 | `echo <version> > b2-response-version.txt` | `b2-response-version.txt` | read-only |
| B3 | the all-zero counter request, written as one line `counter_split=<a>:<b>` only when the request succeeded with no warning; on an error or a warning nothing is written | `b3-split.txt` | read-only as far as the public source shows ([client.md](client.md#what-is-bound)); the firmware is not public. Run it once, after B1 and B2 |
| B4 | the probe, which signs a message with a P-256 key it generates in the same run. `ele_client` cannot run this step ([K1](#k1-a-p-384-signature-that-verifies)) | `b4-sig.bin`, `b4-trace.jsonl` | blocked. RAM-only: a test key store whose blob directory is a tmpfs, a volatile key, neither flag |
| K1 | `head -c 64 /dev/urandom > k1-msg.bin`, then the probe | `k1-msg.bin`, `k1-sig.bin`, `k1-pub.bin`, `k1-trace.jsonl` | blocked. RAM-only: as B4, with a volatile P-384 key |
| K2 | `ele_client --trace-fd 3 <store-id> 4 gen ml-dsa-65 3> k2-trace.jsonl 4< <nonce-file>`, from a tmpfs | `k2-trace.jsonl` | RAM-only: the binary runs from a tmpfs and sends nothing to the enclave. Waits for the physical board |
| B5 | none | none | never a step here: it needs a configured counter split, which is a fuse write. It waits for the first board that `oem-key-provisioning` provisions at the station |

### B1: the enclave node and the daemon

The enclave node exists under the name the access rule expects, with the owner, group and mode that
`platform-image/recipes-security/enclave-access/` sets. The library's daemon unit is loaded, active and running.
`<daemon-unit>` is the unit of the library's storage daemon. Its name is not confirmed (the client recipe marks the
daemon's package `MISSING`), so the check accepts any service unit and records its name.

### B2: an attestation

An attestation with a fresh 16-byte challenge and two output paths (RM00284 Rev. 4.5 §3.12). `<version>` is the
attestation API version of the response, 2 or 3. How the operator reads it on the board is open
([client.md](client.md#what-is-left-open)).

The check makes the key-free checks of
[evidence-bundle.md](../device-lifecycle/evidence-bundle.md#checks-a-verifier-makes):

- the challenge is 16 bytes, in hex of either case, and occurs exactly once in the signed region;
- the signed region is 1 to 512 bytes and the signature is 96 bytes;
- the response version is 2 or 3;
- the trace passes `scripts/skh-policy-check.py` and holds an `attest` record that exited 0.

The signature is not verified on the host.

The attest leaves its lock file, `b2-info.bin.lock`, beside the information file
([client.md](client.md#attestation)). A capture with the lock file in it fails `files`. So the attest runs in a working
directory of its own, and only the three named files are copied, after it exits 0.

### B3: the counter split

The counter split as the device reports it. The check judges the form only: one line, `counter_split=unconfigured` or
`counter_split=<a>:<b>`, of at most 256 bytes. Judging the split itself belongs to the `oem-key-provisioning` row.
Without the file the check reports `SKIP`.

The shipped client sends the same all-zero request before every generate and delete.

**No B3 result shows that no split is configured.** The client's own read gives the same answer for no split, for an
enclave error and for a warning, so that answer alone is never written. The pinned library states that the request
succeeds on a provisioned device and fails when no configuration exists (`hsm_dev_mono_counter.h`). A board with no
split therefore cannot give a success reply. A count of zero for the enclave does not show that the whole partition is
unconfigured either.

B4 and K1 run only after B3 shows that no split is configured, and only with a test key store whose blobs stay on a
tmpfs, never on the eMMC. No B3 result shows that, so both stay blocked until the owner
decides what evidence stands in for it.

### B4: a signature from a key in the enclave

A P-256 signature (RM00284 Rev. 4.5 §3.4). The check requires 64 bytes, and a trace that passes
`scripts/skh-policy-check.py` and holds a `sign` record that exited 0. The signature is verified off the board against
the key's public part, not by the check. The step writes nothing to the eMMC and leaves nothing after a reboot. Without
the files the check reports `SKIP`.

### K1: a P-384 signature that verifies

A P-384 key in the enclave signs, and the signature verifies off the board (RM00284 Rev. 4.5 §3.2, §3.4, §3.21).

**The probe.** In one run, within one key-store service opened with neither flag, it generates a volatile P-384 key,
signs `k1-msg.bin` and reads back the public key. `k1-sig.bin` is the 96-byte `r||s`, and `k1-pub.bin` the 96-byte
`X||Y`. The probe stops at its first failure, and a retry is a new run. `ele_client` cannot do this:

- each run opens and closes its own key-store service, and closing it drops what the enclave holds only in memory
  (`hsm_key_store.h` of the pinned library), so a volatile key does not pass from one run to the next;
- it opens every key store with the strict and monotonic flags, and `gen` asks for a persistent key.

**The signature.** The check verifies it as ECDSA P-384 with SHA-384, with `openssl dgst -sha384 -verify`. It writes the
converted signature and key to a temporary directory on the host (`TMPDIR` when set). A host without `openssl`, or
without a writable temporary directory, fails the step. A message over 65,536 bytes, the most `ele_client` signs, fails
before `openssl` runs.

**The trace** must pass `scripts/skh-policy-check.py` and hold exactly one successful run:

- one `sign` and one `pub_key_recovery` record, in that order, after at most one `key_generate` record, and no other
  record;
- in each record, `exit` is the integer 0 and `key_id` the same integer, from 1 to 4,294,967,295;
- a `key_generate` record names `key_params` `ecdsa-p384` and claims `not-committed`, with `request_flags`,
  `ack_flags` and `warnings` present and empty, and `counter_split` `false`;
- a `sign` or `pub_key_recovery` record does not name `key_params`;
- no record names one member twice.

**With B3.** A K1 capture beside a `b3-split.txt` fails K1. A configured split contradicts the condition K1 runs on, and
`counter_split=unconfigured` is a reading that no B3 reply gives.

Without the files the check reports `SKIP`.

### K2: ML-DSA is refused

The board's binary refuses an ML-DSA request before any enclave call. `gen ml-dsa-65` exits 4: the parameter is known,
but no supported firmware lists it ([client.md](client.md#key-parameters)). The trace must pass
`scripts/skh-policy-check.py`, end with a newline and hold exactly one `key_generate` record:

- `key_params` is `ml-dsa-65` and `exit` the integer 4;
- `request_flags`, `ack_flags` and `warnings` are present and empty, and `counter_split` is `false`;
- there is no `key_id`, and `claimed` is `not-committed`;
- no member is named twice.

A trace without the final newline is an interrupted write: discard the capture. The step needs an `ele_client` that
writes `key_params` to the trace. Without the file the check reports `SKIP`.

### B5: the acknowledgement of both flags

Whether the enclave acknowledges both flags for one update (RM00284 Rev. 4.5 §2.4.2). It is never run here. The counter
split is not configured, and no strict key store is created, on the development board: both are permanent (counter
fuses; RM00284 Rev. 4.5 §3.24). They belong to `oem-key-provisioning` at the provisioning station. B5 waits for the
first board provisioned there, and for the owner's explicit approval ([plan 380](../plans/380.md#open-questions)).

## The check

`make skh-capture-check SKH_CAPTURE=<dir>` prints one line per check, `PASS`, `FAIL`, `SKIP` or `UNKNOWN`, and a
summary. The options are in [cli.md](cli.md).

| Exit | Meaning |
|---|---|
| 0 | no check is `FAIL` or `UNKNOWN` |
| 1 | a check is `FAIL`, or `UNKNOWN` because the access rule cannot be read or parsed |
| 2 | a usage error, or the capture is not a directory |

The record a step looks for counts only when its `exit` is the JSON integer the step expects: 0 for B2, B4 and K1, and 4
for K2. On that record `false`, `0.0`, `"0"` and a missing `exit` fail the check, and the line names the value found. A
B2 or B4 trace may also hold a record with another integer: that record does not count, and one that exited 0 is still
needed.

**How files are read.** The `files` check takes an inventory first: which steps were captured, and each file's device,
inode, size and times. A step in the inventory is judged even if its files are gone later: a missing file then fails the
step and is never a `SKIP`. Each file is opened once, without following a symbolic link and without waiting on a FIFO. It
must be a regular file with the same identity before and after the read. Every check, `scripts/skh-policy-check.py`
included, judges those same bytes. A larger file than its bound fails:

| File | Bound in bytes |
|---|---|
| `b1-node.txt`, `b2-challenge.hex`, `b2-info.bin`, `b2-sig.bin` | 4,096 |
| `b1-unit.txt`, `k1-msg.bin` | 65,536 |
| `b2-response-version.txt`, `b3-split.txt` | 256 |
| every trace, `b4-sig.bin`, `k1-sig.bin`, `k1-pub.bin` | 1 MiB |

**What each check fails on.** Every check also fails on a file it reads that is not a regular file, is gone, was replaced
after the inventory, or is over its bound.

| Check | Fails when |
|---|---|
| `files` | a file the steps do not name, a missing file of B1 or B2, a step captured in part, an entry that is not a regular file |
| `enclave-node` | a listing that is not one `ls -l` line, another node name, not a character device, another owner, group or mode than the access rule, or an access control list. The line names the rule file: the default, or the one given with `--rule` |
| `daemon-unit` | a line that is not `Property=value`, a property given twice, no service unit, or one that is not loaded, active and running |
| `attestation` | a B2 condition above on the challenge, the signed region, the signature or the version |
| `trace` | a B2 or B4 trace that `scripts/skh-policy-check.py` refuses, an `attest` (B2) or `sign` (B4) record whose `exit` is not a JSON integer, or no `attest` (B2) or `sign` (B4) record that exited 0 |
| `counter-split` | B3 in another form than the one line above (skipped without it) |
| `signature` | a B4 signature that is not 64 bytes (skipped without it) |
| `k1-signature` | a K1 condition above on the message, the signature, the public key, the trace or `b3-split.txt` (skipped without K1) |
| `k2-unsupported` | a K2 condition above on the trace (skipped without K2) |

`test/skh_capture_check_test.sh` builds a passing capture at run time and a failing capture for each rule.

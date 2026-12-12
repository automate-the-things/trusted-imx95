# secure-key-handling: board validation

The steps that only the board can settle for this row, each with the command that is run, the file it writes into
the capture directory and its class. The classes are those of the plan ([plan](../plans/380.md), "Board steps"). None
of them is run by CI; `make skh-capture-check SKH_CAPTURE=<dir>` judges the capture on a host, with no enclave.

Vendor document: RM00284 (EdgeLock Enclave Hardware Security Module API), Rev. 4.5, cited by section only.

## Before the steps

- The capture directory holds only the files the steps below name. Any other file, a missing file of B1 or B2, or a
  step captured in part fails the check.
- `ele_client` is the host-built client of [client.md](client.md), copied to a tmpfs on the board and run from there.
  Nothing is installed, and no step writes outside the tmpfs.
- No step creates a key store, sets a fuse, writes the RPMB or changes the lifecycle.

## Steps

| Step | Command | File it writes | Class |
|---|---|---|---|
| B1 | `ls -l /dev/hsm0_ch0 > b1-node.txt` | `b1-node.txt` | read-only (listing and status commands) |
| B1 | `systemctl show -p Id -p LoadState -p ActiveState -p SubState <daemon-unit> > b1-unit.txt` | `b1-unit.txt` | read-only (listing and status commands) |
| B2 | `od -An -tx1 -N16 /dev/urandom \| tr -d ' \n' > b2-challenge.hex`, then `ele_client --trace-fd 3 attest "$(cat b2-challenge.hex)" b2-info.bin b2-sig.bin 3> b2-trace.jsonl` | `b2-challenge.hex`, `b2-info.bin`, `b2-sig.bin`, `b2-trace.jsonl` | read-only; the binary is copied to a tmpfs and run from there, the two files are written there, nothing is installed |
| B2 | `echo <version> > b2-response-version.txt` | `b2-response-version.txt` | read-only |
| B3 | the all-zero request of `read_split`, written as one line `counter_split=<a>:<b>` or `counter_split=unconfigured` | `b3-split.txt` | owner question Q5, accepted (below): once, after B1 and B2; [client.md](client.md), "What is bound", takes it from the public source as a read; the firmware is not public |
| B4 | `ele_client --trace-fd 3 --raw <store-id> 4 sign ecdsa-p256 <key-id> 6 > b4-sig.bin 3> b4-trace.jsonl 4< <nonce-file> 6< <msg-file>`: the trace goes to fd 3, the store nonce comes from fd 4 and the message from fd 6 | `b4-sig.bin`, `b4-trace.jsonl` | RAM-only under the owner's answer to Q6, accepted (below): only after B3 shows no split is configured; a test key store whose blob directory is a tmpfs, a volatile key, neither flag, a probe built outside the image that is never installed |
| K1 | `head -c 64 /dev/urandom > k1-msg.bin`, then `ele_client --trace-fd 3 --raw <store-id> 4 sign ecdsa-p384 <key-id> 6 > k1-sig.bin 3> k1-trace.jsonl 4< <nonce-file> 6< k1-msg.bin`, then `ele_client --trace-fd 3 --raw <store-id> 4 pub ecdsa-p384 <key-id> > k1-pub.bin 3>> k1-trace.jsonl 4< <nonce-file>` | `k1-msg.bin`, `k1-sig.bin`, `k1-pub.bin`, `k1-trace.jsonl` | RAM-only, on the conditions of B4: only after B3 shows no split is configured; a test key store whose blob directory is a tmpfs, a volatile P-384 key, neither flag; the shipped `gen` asks for a persistent key and fails closed, so the key comes from a probe built outside the image that is never installed. Waits for the physical board (owner question Q6) |
| K2 | `ele_client --trace-fd 3 <store-id> 4 gen ml-dsa-65 3> k2-trace.jsonl 4< <nonce-file>`, from a tmpfs | `k2-trace.jsonl` | RAM-only: the binary runs from a tmpfs and sends nothing to the enclave. Waits for the physical board |
| B5 | none | none | needs a configured counter split, which is a fuse write: owner question Q4, accepted (below): never a step here; it waits for a board the owner assigns for it |

**B1.** The enclave node exists under the name the access rule expects, with the owner, group and mode that
`platform-image/recipes-security/enclave-access/` sets, and the library's daemon unit is loaded, active and running.
`<daemon-unit>` is the unit of the library's storage daemon; its name is not confirmed (the client recipe marks the
daemon's package `MISSING`), and the check accepts any service unit and records its name.

**B2.** An attestation with a fresh 16-byte challenge and two output paths (RM00284 Rev. 4.5 §3.12). `<version>` is the
attestation API version of the response, 2 or 3, as the operator reads it on the board; how it is read there is open
([client.md](client.md#what-is-left-open)). The check makes the key-free checks of
[evidence-bundle.md](../device-lifecycle/evidence-bundle.md#checks-a-verifier-makes): the challenge is 16 bytes and
occurs exactly once in the signed region, the signature is 96 bytes, the response version is 2 or 3. The signature is
not verified on the host. The trace must keep the row under `scripts/skh-policy-check.py` and hold an `attest` record
that exited 0.

**B3.** The counter split as the device reports it. The file is checked for its form only; the split itself is the
`oem-key-provisioning` row's to judge. Without the file the check reports `SKIP`. Owner question Q5 of the
[plan](../plans/380.md#owner-questions) asked whether the all-zero request may run on the development board; its
recommended answer is accepted (owner decision 1873, queue item 456: every recommendation of the board-row plans
accepted as written): yes, once, after B1 and B2. The public source reads the all-zero form as a query, and the
shipped client already sends it before every generate, so no key can be generated on any board without it.

**B4.** A signature from a key the enclave holds (RM00284 Rev. 4.5 §3.4): B4 stays a P-256 step (`ecdsa-p256`), so it is 64 bytes, and it is verified off the
board against the key's public part, not by the capture check. The trace must keep the row and hold a `sign` record
that exited 0. The key store and key it names exist only under the owner's answer to Q6 of the
[plan](../plans/380.md#owner-questions), whose recommended answer is accepted (owner decision 1873, queue item 456:
every recommendation of the board-row plans accepted as written): yes, only after B3 shows no split is configured,
with a probe built outside the image; it writes nothing to the eMMC and leaves nothing after a reboot. If B3 is not
approved, B4 is not run. Without the files the check reports `SKIP`.

**K1.** A P-384 key the enclave holds signs, and the signature verifies off the board (RM00284 Rev. 4.5 §3.2, §3.4,
§3.21). `k1-sig.bin` is the 96-byte r||s of `sign ecdsa-p384` over `k1-msg.bin`, and `k1-pub.bin` the 96-byte X||Y that
`pub ecdsa-p384` reads back for the same key. The check verifies the signature as ECDSA P-384 with SHA-384 with
`openssl dgst -sha384 -verify`: it converts r||s to DER and X||Y to a public key file in a temporary directory on the
host (the one `TMPDIR` names, when set), and a host without `openssl` or a temporary directory it cannot write fails
the step, it does not skip it. The trace must keep the row and hold a `sign` and a `pub_key_recovery` record that
exited 0, both naming the same integer `key_id`. K1 runs on the conditions of B4, only after B3 shows no split is
configured, and writes nothing to the eMMC: a capture with any K1 file must hold `b3-split.txt` reading
`counter_split=unconfigured`, else K1 fails. Every K1 file must be a regular file and not a symbolic link; otherwise
the step fails before any of them is opened. Without the files the check reports `SKIP`.

**K2.** An ML-DSA request is refused on the board's binary before any enclave call. `gen ml-dsa-65` exits 4: the
parameter is known but no firmware lists it ([client.md](client.md)). The trace must keep the row and hold exactly one
record, the `key_generate` record the client writes for the refusal: `exit` the integer 4, `request_flags` and
`ack_flags` both present and empty, no `key_id`, and `claimed` `not-committed`. A second record, a record with any
other exit, a flag sent or acknowledged, a key id or a committed outcome fails the step. `k2-trace.jsonl` must be a
regular file and not a symbolic link; otherwise the step fails before it is opened. Without the file the check
reports `SKIP`.

**B5.** Whether the enclave acknowledges both flags for one update (RM00284 Rev. 4.5 §2.4.2). It is never run here.
Owner question Q4 of the [plan](../plans/380.md#owner-questions) asked whether the counter split may be configured,
or a strict key store be created, on the development board; both are permanent (counter fuses; RM00284 Rev. 4.5
§3.24). Its recommended answer is accepted (owner decision 1873, queue item 456: every recommendation of the
board-row plans accepted as written): no. They stay with `oem-key-provisioning` at the provisioning station. B5 waits
for a board the owner assigns for it.

## The check

`make skh-capture-check SKH_CAPTURE=<dir>` prints one line per check and a summary, and exits 0 only when no check
fails. A trace record passes only when its `exit` is the JSON integer its operation expects: 0 for the `attest` record
of B2, the `sign` record of B4 and the `sign` and `pub_key_recovery` records of K1, and 4 for the `key_generate`
refusal of K2. `false`, `0.0`, `"0"` and a missing `exit` fail and the line names the value and its type. The `enclave-node` line names the access rule file it was judged
against, the default rule or the one given with `--rule`:

| Check | Fails when |
|---|---|
| `files` | a file the steps do not name, a missing file of B1 or B2, B4, K1 or K2 captured in part, an entry that is not a regular file |
| `enclave-node` | another node name, not a character device, another owner, group or mode than the access rule, an access control list |
| `daemon-unit` | no service unit, or not loaded, active and running |
| `attestation` | a challenge that is not 16 bytes, a response version other than 2 or 3, a signature that is not 96 bytes, an empty or oversized signed region, the challenge not exactly once in it |
| `trace` | a trace that `scripts/skh-policy-check.py` refuses, an `attest` or `sign` record whose `exit` is not a JSON integer (`false`, `0.0`, `"0"` or no `exit` at all), or no `attest` (B2) or `sign` (B4) record that exited with the integer 0 |
| `counter-split` | B3 captured in another form (skipped without it) |
| `signature` | a B4 signature that is not 64 bytes (skipped without it) |
| `k1-signature` | a K1 signature or public key that is not 96 bytes, a signature that does not verify over `k1-msg.bin` as ECDSA P-384 with SHA-384, no `openssl` on the host, a trace that `scripts/skh-policy-check.py` refuses, no `sign` and `pub_key_recovery` record that exited with the integer 0, the two naming different or no integer `key_id`, `b3-split.txt` missing or not reading `counter_split=unconfigured`, a K1 file that is not a regular file (nothing is opened), or a temporary directory that cannot be written (skipped without K1) |
| `k2-unsupported` | a trace that `scripts/skh-policy-check.py` refuses, a trace that is not a regular file (it is not opened), no `key_generate` record that exited with the integer 4, any second record, `request_flags` or `ack_flags` missing or not empty, a `key_id`, or `claimed` other than `not-committed` (skipped without K2) |

`test/skh_capture_check_test.sh` builds a passing capture at run time and one failing capture per rule.

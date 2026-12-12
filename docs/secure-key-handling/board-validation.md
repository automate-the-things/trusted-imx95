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
- No step sets a fuse, writes the RPMB or changes the lifecycle. Only B4 and K1 create a key store: each run of
  `ele_client probe` creates one test key store with neither the strict nor the monotonic flag, and no step creates
  a strict key store.

## Steps

| Step | Command | File it writes | Class |
|---|---|---|---|
| B1 | `ls -l /dev/hsm0_ch0 > b1-node.txt` | `b1-node.txt` | read-only (listing and status commands) |
| B1 | `systemctl show -p Id -p LoadState -p ActiveState -p SubState <daemon-unit> > b1-unit.txt` | `b1-unit.txt` | read-only (listing and status commands) |
| B2 | `od -An -tx1 -N16 /dev/urandom \| tr -d ' \n' > b2-challenge.hex`, then `ele_client --trace-fd 3 attest "$(cat b2-challenge.hex)" b2-info.bin b2-sig.bin 3> b2-trace.jsonl` | `b2-challenge.hex`, `b2-info.bin`, `b2-sig.bin`, `b2-trace.jsonl` | read-only; the binary is copied to a tmpfs and run from there, the two files are written there, nothing is installed |
| B2 | `echo <version> > b2-response-version.txt` | `b2-response-version.txt` | read-only |
| B3 | the all-zero request of `read_split`, written as one line `counter_split=<a>:<b>` or `counter_split=unconfigured` only when the query itself succeeded with no warning; on an enclave error or a warning nothing is written and the procedure stops before B4 and K1 (below) | `b3-split.txt` | owner question Q5, accepted (below): once, after B1 and B2; [client.md](client.md), "What is bound", takes it from the public source as a read; the firmware is not public |
| B4 | `ele_client --trace-fd 3 <store-id> 4 probe ecdsa-p256 6 7 8 3> b4-trace.jsonl 4< <nonce-file> 6< <msg-file> 7> b4-sig.bin 8> <pub-file>`: the trace goes to fd 3, the store nonce comes from fd 4, the message from fd 6, the signature to fd 7 and the public key to fd 8, a file on the tmpfs outside the capture directory | `b4-sig.bin`, `b4-trace.jsonl` | RAM-only under the owner's answer to Q6, accepted (below): only after B3 shows no split is configured; a test key store whose blob directory is a tmpfs, a volatile key, neither flag, a probe built outside the image that is never installed |
| K1 | `head -c 64 /dev/urandom > k1-msg.bin`, then `ele_client --trace-fd 3 <store-id> 4 probe ecdsa-p384 6 7 8 3> k1-trace.jsonl 4< <nonce-file> 6< k1-msg.bin 7> k1-sig.bin 8> k1-pub.bin`: in one lifetime of a key-store service opened with neither the strict nor the monotonic flag, it generates a volatile P-384 key, signs `k1-msg.bin` with it, recovers its public key, and only then closes the service | `k1-msg.bin`, `k1-sig.bin`, `k1-pub.bin`, `k1-trace.jsonl` | RAM-only, on the conditions of B4: only after B3 shows no split is configured; a test key store whose blob directory is a tmpfs, a volatile P-384 key, neither flag; `ele_client` is built on the host, outside the image, and never installed. Waits for the physical board (owner question Q6) |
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

`read_split` answers false alike for no split configured, for an enclave error and for a reply that carries a
warning, so its result alone is never written. `counter_split=unconfigured` is written only when the query itself
returned success with no warning and reported no split. On an enclave error or a warning, `b3-split.txt` is not
written and the procedure stops there: B4 and K1 are not run, and a capture with any K1 file and no `b3-split.txt`
reading `counter_split=unconfigured` fails K1.

**B4.** A signature from a key the enclave holds (RM00284 Rev. 4.5 §3.4): B4 stays a P-256 step (`ecdsa-p256`), so it is 64 bytes, and it is verified off the
board against the key's public part, not by the capture check. B4 runs `ele_client probe`, as K1 does, in one
key-store lifetime (below), so it generates its own volatile key rather than naming one: a key from an earlier run
does not survive that run. The probe writes the public key too; it is not a B4 file, so it goes to `<pub-file>`
outside the capture directory and is kept there for the verification off the board. The trace must keep the row and
hold a `sign` record that exited 0; the probe's `key_generate` and `pub_key_recovery` records stay in it. B4 and K1
name different test store ids, so neither run opens a store the other created. The key store and key it creates exist only under the owner's answer to Q6 of the
[plan](../plans/380.md#owner-questions), whose recommended answer is accepted (owner decision 1873, queue item 456:
every recommendation of the board-row plans accepted as written): yes, only after B3 shows no split is configured,
with a probe built outside the image; it writes nothing to the eMMC and leaves nothing after a reboot. If B3 is not
approved, B4 is not run. Without the files the check reports `SKIP`.

**K1.** A P-384 key the enclave holds signs, and the signature verifies off the board (RM00284 Rev. 4.5 §3.2, §3.4,
§3.21). `k1-sig.bin` is the 96-byte r||s the probe's sign step makes over `k1-msg.bin`, and `k1-pub.bin` the 96-byte
X||Y its public key recovery reads back for the same key. The check verifies the signature as ECDSA P-384 with SHA-384 with
`openssl dgst -sha384 -verify`: it converts r||s to DER and X||Y to a public key file in a temporary directory on the
host (the one `TMPDIR` names, when set), and a host without `openssl` or a temporary directory it cannot write fails
the step, it does not skip it. `k1-msg.bin` is at most 65,536 bytes, the most `ele_client` signs (`ELE_MSG_MAX`); a
longer message fails before `openssl` runs. The trace must keep the row and hold a `sign` and a `pub_key_recovery`
record that exited 0, both naming the same integer `key_id`; it holds the probe's records only: at most one
`key_generate`, which exited 0 and names the same key, and the `sign` and `pub_key_recovery` records. Any other
record, a `key_delete` or `key_update` among them, fails the step. K1 runs on the conditions of B4, only after B3
shows no split is configured, and writes nothing to the eMMC: a capture with any K1 file must hold `b3-split.txt`
reading `counter_split=unconfigured`, else K1 fails. Every K1 file must be a regular file and not a symbolic link;
otherwise the step fails before any of them is opened. Each file is then opened once, without following a symbolic
link and without waiting on a FIFO, judged a regular file on the opened descriptor and read once: an entry replaced
after the first check fails the step, and every check, `scripts/skh-policy-check.py` included (it reads the trace on
its standard input), judges those same bytes. Without the files the check reports `SKIP`.

The probe is one `ele_client` run, not a `gen`, a `sign` and a `pub` run. Each `ele_client` run opens and closes its
own key-store service, and closing the service drops what the enclave holds only in memory (the pinned
`imx-secure-enclave` library, `hsm_key_store.h`), so a volatile key cannot pass from one run to the next. Those
commands also open every key store with the strict and monotonic flags, and `gen` asks for a persistent key.
`ele_client probe` instead creates the store with neither flag, generates a volatile key with no flag, signs, recovers
the public key and closes the store once (`ele_client_cli.c`, `ele_hsm_backend.c`); a step that fails ends the run, and its trace holds
one record for each step it ran, the `key_generate` record claiming `not-committed`. The message is at most 65,536
bytes (`ELE_MSG_MAX`), as for `sign`.

**K2.** An ML-DSA request is refused on the board's binary before any enclave call. `gen ml-dsa-65` exits 4: the
parameter is known but no firmware lists it ([client.md](client.md)). The trace must keep the row and hold exactly one
record, the `key_generate` record the client writes for the refusal: `exit` the integer 4, `request_flags` and
`ack_flags` both present and empty, `warnings` present and empty, `counter_split` the JSON `false`, no `key_id`, and
`claimed` `not-committed`. Both `warnings` and `counter_split` come from the enclave's acknowledgement, which the
refusal never receives (`ele_trace.c`). A second record, a record with any other exit, a flag sent or acknowledged, a
warning, a counter split, a key id or a committed outcome fails the step. `k2-trace.jsonl` must be a regular file and
not a symbolic link; otherwise the step fails before it is opened; it is then read once, as K1's files are. Without
the file the check reports `SKIP`.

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
| `k1-signature` | a K1 signature or public key that is not 96 bytes, a signature that does not verify over `k1-msg.bin` as ECDSA P-384 with SHA-384, no `openssl` on the host, a trace that `scripts/skh-policy-check.py` refuses, no `sign` and `pub_key_recovery` record that exited with the integer 0, the two naming different or no integer `key_id`, a trace record other than one `key_generate` of the same key and the `sign` and `pub_key_recovery` records, a message over 65,536 bytes, `b3-split.txt` missing or not reading `counter_split=unconfigured`, a K1 file that is not a regular file (nothing is opened) or is replaced after that check, or a temporary directory that cannot be written (skipped without K1) |
| `k2-unsupported` | a trace that `scripts/skh-policy-check.py` refuses, a trace that is not a regular file (it is not opened) or is replaced after that check, no `key_generate` record that exited with the integer 4, any second record, `request_flags`, `ack_flags` or `warnings` missing or not empty, `counter_split` other than `false`, a `key_id`, or `claimed` other than `not-committed` (skipped without K2) |

`test/skh_capture_check_test.sh` builds a passing capture at run time and one failing capture per rule.

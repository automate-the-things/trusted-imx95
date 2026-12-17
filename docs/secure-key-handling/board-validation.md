# secure-key-handling: board validation

The steps that only the board can settle for this row, each with the command that is run, the file it writes into
the capture directory and its class. The classes are those of the plan ([plan](../plans/380.md), "Board steps"). None
of them is run by CI; `make skh-capture-check SKH_CAPTURE=<dir>` judges the capture on a host, with no enclave.

Vendor document: RM00284 (EdgeLock Enclave Hardware Security Module API), Rev. 4.5, cited by section only.

## Before the steps

- The capture directory holds only the files the steps below name. Any other file, a missing file of B1 or B2, or a
  step captured in part fails the check.
- Each attempt makes a new capture directory with `mkdir "$capture"`, which fails when the directory exists. An
  attempt that fails or is interrupted at any step is discarded whole and never resumed: the next attempt starts at B1
  in another new directory, so no file of one attempt sits beside a file of another.
- `ele_client` is the host-built client of [client.md](client.md), copied to a tmpfs on the board and run from there.
  Nothing is installed, and no step writes outside the tmpfs.
- K1, as B4, takes its key from a probe built outside the image and never installed ([plan 764](../plans/764.md),
  "Board steps"). This procedure does not build that probe; the capture check judges the files it writes.
- No step sets a fuse, writes the RPMB or changes the lifecycle. Only B4 and K1 would use a key store, a test key
  store with neither the strict nor the monotonic flag, and no step creates a strict key store.
- Running B4 or K1 on the board is blocked until the owner decides what evidence stands in for B3 (below), as
  [plan 764](../plans/764.md) records, and K1 and K2 wait for the physical board. The capture check judges a B4 or K1
  capture on its content: it does not decide whether the step may run.

## Steps

| Step | Command | File it writes | Class |
|---|---|---|---|
| B1 | `ls -l /dev/hsm0_ch0 > b1-node.txt` | `b1-node.txt` | read-only (listing and status commands) |
| B1 | `systemctl show -p Id -p LoadState -p ActiveState -p SubState <daemon-unit> > b1-unit.txt` | `b1-unit.txt` | read-only (listing and status commands) |
| B2 | `od -An -tx1 -N16 /dev/urandom \| tr -d ' \n' > b2-challenge.hex` in the capture directory, `$capture`; then, in an empty working directory on the tmpfs outside it, `ele_client --trace-fd 3 attest "$(cat "$capture"/b2-challenge.hex)" b2-info.bin b2-sig.bin 3> b2-trace.jsonl && cp b2-info.bin b2-sig.bin b2-trace.jsonl "$capture"/` | `b2-challenge.hex`, `b2-info.bin`, `b2-sig.bin`, `b2-trace.jsonl` | read-only; the binary is copied to a tmpfs and run from there, the attest writes into its working directory there and only the named files are copied into the capture after it exits 0; nothing is installed |
| B2 | `echo <version> > b2-response-version.txt` | `b2-response-version.txt` | read-only |
| B3 | the all-zero request of `read_split`, written as one line `counter_split=<a>:<b>` only when the query itself succeeded with no warning; on an enclave error or a warning nothing is written. No result of it shows that no split is configured, so it never authorizes B4 or K1 (below) | `b3-split.txt` | owner question Q5, accepted (below): once, after B1 and B2; [client.md](client.md), "What is bound", takes it from the public source as a read; the firmware is not public |
| B4 | `ele_client --trace-fd 3 --raw <store-id> 4 sign ecdsa-p256 <key-id> 6 > b4-sig.bin 3> b4-trace.jsonl 4< <nonce-file> 6< <msg-file>`: the trace goes to fd 3, the store nonce comes from fd 4 and the message from fd 6 | `b4-sig.bin`, `b4-trace.jsonl` | RAM-only under the owner's answer to Q6, accepted (below): only after B3 shows no split is configured; a test key store whose blob directory is a tmpfs, a volatile key, neither flag, a probe built outside the image that is never installed. No B3 result shows that, so B4 is not run (B3, below) |
| K1 | `head -c 64 /dev/urandom > k1-msg.bin`, then the out-of-image probe, built outside the image, as for B4: in one run, within one lifetime of a key-store service opened with neither the strict nor the monotonic flag, it generates a volatile P-384 key, signs `k1-msg.bin` with it (`sign ecdsa-p384`) and recovers its public key (`pub ecdsa-p384`), writing its trace to `k1-trace.jsonl` | `k1-msg.bin`, `k1-sig.bin`, `k1-pub.bin`, `k1-trace.jsonl` | blocked: physical board, and pending an owner decision as B4 (owner question Q6). RAM-only, on the conditions of B4: only after B3 shows no split is configured; a test key store whose blob directory is a tmpfs, a volatile P-384 key, neither flag; the probe is built outside the image and never installed |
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
that exited 0. The two-path attest leaves its lock file, `b2-info.bin.lock`, beside the information file
([client.md](client.md), "One writer per pair"), and the capture holds only the files the steps name, so the attest
runs in its own working directory and only `b2-info.bin`, `b2-sig.bin` and `b2-trace.jsonl` are copied into the
capture directory, and only after it exits 0. A capture with the lock file in it fails `files`. The capture directory
is new for each attempt (above), so a copy cut short leaves a B2 file missing or short beside no other attestation, and
never the files of two attestations together.

**B3.** The counter split as the device reports it. The file is checked for its form only; the split itself is the
`oem-key-provisioning` row's to judge. Without the file the check reports `SKIP`. Owner question Q5 of the
[plan](../plans/380.md#owner-questions) asked whether the all-zero request may run on the development board; its
recommended answer is accepted (owner decision 1873, queue item 456: every recommendation of the board-row plans
accepted as written): yes, once, after B1 and B2. The public source reads the all-zero form as a query, and the
shipped client already sends it before every generate, so no key can be generated on any board without it.

`read_split` answers false alike for no split configured, for an enclave error and for a reply that carries a
warning, so its result alone is never written. `counter_split=<a>:<b>` is written only when the query itself returned
success with no warning. The pinned `imx-secure-enclave` library (`hsm_dev_mono_counter.h`) states that the all-zero
query succeeds on a provisioned device and fails when no configuration exists, so a board with no split configured
cannot give a success reply, and a zero allocation to the enclave alone does not show the whole partition
unconfigured. No B3 result therefore shows that no split is configured. On its own, B3 is judged by its form as it
always was: one line, `counter_split=unconfigured` or `counter_split=<a>:<b>`, of at most 256 bytes, read once. The
reading the `counter-split` line prints is the one K1 is judged against, and neither form lets K1 pass (below).

B4 and K1 were to run only after B3 showed no split configured. Since no B3 result can show that, running either on
the board stays blocked until the owner decides what evidence stands in for it; the conservative answer is taken
until then. The capture check's verdicts are the host's: a B4 capture is judged as before (below), and a K1 capture
that passes every content check passes. A K1 capture next to a `b3-split.txt` fails K1: a configured split contradicts
the condition K1 runs on, and `counter_split=unconfigured` is a reading no B3 reply gives. A B3 capture with no K1
or K2 files is judged by its form alone.

**B4.** A signature from a key the enclave holds (RM00284 Rev. 4.5 §3.4): B4 stays a P-256 step (`ecdsa-p256`), so it is 64 bytes, and it is verified off the
board against the key's public part, not by the capture check. The trace must keep the row and hold a `sign` record
that exited 0. The key store and key it names exist only under the owner's answer to Q6 of the
[plan](../plans/380.md#owner-questions), whose recommended answer is accepted (owner decision 1873, queue item 456:
every recommendation of the board-row plans accepted as written): yes, only after B3 shows no split is configured,
with a probe built outside the image; it writes nothing to the eMMC and leaves nothing after a reboot. If B3 is not
approved, B4 is not run. No B3 result shows that no split is configured, so B4 is not run on the board (B3, above);
a B4 capture is still judged as before, by its `sign` record and its 64 bytes. Without the files the check reports
`SKIP`.

**K1.** A P-384 key the enclave holds signs, and the signature verifies off the board (RM00284 Rev. 4.5 §3.2, §3.4,
§3.21). `k1-sig.bin` is the 96-byte r||s the probe's sign step makes over `k1-msg.bin`, and `k1-pub.bin` the 96-byte
X||Y its public key recovery reads back for the same key. The check verifies the signature as ECDSA P-384 with SHA-384 with
`openssl dgst -sha384 -verify`: it converts r||s to DER and X||Y to a public key file in a temporary directory on the
host (the one `TMPDIR` names, when set), and a host without `openssl` or a temporary directory it cannot write fails
the step, it does not skip it. `k1-msg.bin` is at most 65,536 bytes, the most `ele_client` signs (`ELE_MSG_MAX`); a
longer message fails before `openssl` runs. The trace must keep the row and hold exactly one probe run that succeeded
to its end: a `sign` and a `pub_key_recovery` record, once each and in that order, after one `key_generate` record or
without it, each with `exit` the integer 0 and the same integer `key_id`, from 1 to 4,294,967,295 (a 32-bit key
identifier; 0 names no key). The probe stops at its first failure, so a failed record followed by a successful one, a
repeated record, another order or any other record, a `key_delete` or `key_update` among them, fails the step. A
`key_generate` record, when the trace holds one, must name `key_params` `ecdsa-p384`, the P-384 key the signature
is verified with, and claim `not-committed`, with `request_flags`, `ack_flags` and
`warnings` present and empty and `counter_split` the JSON `false`. A `sign` or `pub_key_recovery` record that names
`key_params` fails: the client writes it on a `key_generate` record only, and `scripts/skh-policy-check.py` refuses
it on any other. A record that names one member twice, two `exit` or two `request_flags` members for instance, fails
the step: a reader would otherwise judge whichever value its decoder keeps. K1 runs on the conditions of B4 and writes nothing
to the eMMC; running it on the board is blocked as B4 is (B3, above), and a capture that passes every check above
passes K1. Every K1 file must be a regular file and not a symbolic link; otherwise the step fails before any of them
is opened. The same holds for every capture file, B1 and B2 included: each is read once, by the path described here,
up to its own bound (4,096 bytes for `b1-node.txt`, `b2-challenge.hex`, `b2-info.bin` and `b2-sig.bin`, 65,536 for
`b1-unit.txt`, 256 for `b2-response-version.txt` and `b3-split.txt`, 1 MiB for a trace), and a larger file fails. The `files` check takes the inventory: which steps were captured, and each file's device, inode, size and
modification and change times. A step the inventory found is judged even if its files are gone later: a missing
file fails the step, never `SKIP`. Each file is then opened once, without following a symbolic link and without waiting
on a FIFO, and judged on the opened descriptor: it must be a regular file with that same identity before and after it
is read, so an entry replaced after the first check, by another regular file too, or rewritten, fails the step, and every check, `scripts/skh-policy-check.py` included (it reads the trace on
its standard input), judges those same bytes. Without the files the check reports `SKIP`.

The probe is one run, not a `gen`, a `sign` and a `pub` run of `ele_client`. Each `ele_client` run opens and closes its
own key-store service, and closing the service drops what the enclave holds only in memory (the pinned
`imx-secure-enclave` library, `hsm_key_store.h`), so a volatile key cannot pass from one run to the next. Those
commands also open every key store with the strict and monotonic flags, and `gen` asks for a persistent key whose
usage is `SIGN_HASH`, unchanged by the board-validation work ([plan 764](../plans/764.md), slice 1). The probe that
runs K1 is therefore built outside the image, as for B4, and never installed; it waits for the physical board. A step
that fails ends its run, so a K1 trace holds one record for each step that succeeded, and a retry is a second run.
The message is at most 65,536 bytes (`ELE_MSG_MAX`), as for `sign`.

**K2.** An ML-DSA request is refused on the board's binary before any enclave call. `gen ml-dsa-65` exits 4: the
parameter is known but no firmware lists it ([client.md](client.md)). The trace must keep the row and hold exactly one
record, the `key_generate` record the client writes for the refusal: `key_params` `ml-dsa-65`, the key parameter the
command asked for (`ele_trace.c`), so the record is bound to `gen ml-dsa-65`; `exit` the integer 4, `request_flags` and
`ack_flags` both present and empty, `warnings` present and empty, `counter_split` the JSON `false`, no `key_id`, and
`claimed` `not-committed`. Both `warnings` and `counter_split` come from the enclave's acknowledgement, which the
refusal never receives (`ele_trace.c`). A second record, a refusal of another command or of another key parameter, a
record that names no key parameter, a record with any other exit, a flag sent or acknowledged, a warning, a counter
split, a key id, a committed outcome or a record that names one member twice fails the step, as does a trace that does not end with a newline: the client
ends its record with one and keeps exit 4 even when the trace write fails, so a trace cut after the closing brace is
an interrupted capture, which the procedure discards. K2 evidence needs an
`ele_client` built from the change that added `key_params` to the trace or a later one, because earlier clients do not
name the requested parameters. `k2-trace.jsonl` must be a regular file and not a symbolic link; otherwise the step
fails before it is opened; it is then read once, and refused if replaced, as K1's files are. Without the file the
check reports `SKIP`.

**B5.** Whether the enclave acknowledges both flags for one update (RM00284 Rev. 4.5 §2.4.2). It is never run here.
Owner question Q4 of the [plan](../plans/380.md#owner-questions) asked whether the counter split may be configured,
or a strict key store be created, on the development board; both are permanent (counter fuses; RM00284 Rev. 4.5
§3.24). Its recommended answer is accepted (owner decision 1873, queue item 456: every recommendation of the
board-row plans accepted as written): no. They stay with `oem-key-provisioning` at the provisioning station. B5 waits
for a board the owner assigns for it.

## The check

`make skh-capture-check SKH_CAPTURE=<dir>` prints one line per check and a summary, and exits 0 only when no check
fails. A trace record passes only when its `exit` is the
JSON integer its operation expects: 0 for the `attest` record of B2, the `sign` record of B4 and every probe record of K1, and 4 for the `key_generate`
refusal of K2. `false`, `0.0`, `"0"` and a missing `exit` fail and the line names the value and its type. The `enclave-node` line names the access rule file it was judged
against, the default rule or the one given with `--rule`:

| Check | Fails when |
|---|---|
| `files` | a file the steps do not name, a missing file of B1 or B2, B4, K1 or K2 captured in part, an entry that is not a regular file; it takes the inventory the later checks judge by |
| `enclave-node` | another node name, not a character device, another owner, group or mode than the access rule, an access control list; or a file it reads that is not a regular file (nothing is opened), is gone or is replaced after the inventory, or is larger than its bound |
| `daemon-unit` | no service unit, or not loaded, active and running; or a file it reads that is not a regular file (nothing is opened), is gone or is replaced after the inventory, or is larger than its bound |
| `attestation` | a challenge that is not 16 bytes, a response version other than 2 or 3, a signature that is not 96 bytes, an empty or oversized signed region, the challenge not exactly once in it; or a file it reads that is not a regular file (nothing is opened), is gone or is replaced after the inventory, or is larger than its bound |
| `trace` | a trace that `scripts/skh-policy-check.py` refuses, an `attest` or `sign` record whose `exit` is not a JSON integer (`false`, `0.0`, `"0"` or no `exit` at all), no `attest` (B2) or `sign` (B4) record that exited with the integer 0, or a B2 or B4 trace that is not a regular file (nothing is opened), is gone or is replaced after the inventory, or is over 1 MiB |
| `counter-split` | B3 captured in another form than one `counter_split=unconfigured` or `counter_split=<a>:<b>` line, a file over 256 bytes, or a file that is not a regular file, is gone or is replaced after the inventory (skipped without it) |
| `signature` | a B4 signature that is not 64 bytes, or a B4 file that is not a regular file, is gone or is replaced after the inventory (skipped without it) |
| `k1-signature` | a K1 signature or public key that is not 96 bytes, a signature that does not verify over `k1-msg.bin` as ECDSA P-384 with SHA-384, no `openssl` on the host, a trace that `scripts/skh-policy-check.py` refuses, a trace that is not exactly `sign` and `pub_key_recovery`, once each and in that order, after one `key_generate` record or without it, each exiting with the integer 0 and naming one integer `key_id`, a `key_generate` record that does not claim `not-committed` or whose `request_flags`, `ack_flags` or `warnings` are missing or not empty or whose `counter_split` is not `false`, a message over 65,536 bytes, a K1 file that is not a regular file (nothing is opened) or is replaced or rewritten after that check, a temporary directory that cannot be written, a `key_id` outside 1 to 4,294,967,295, a `key_generate` record whose `key_params` is missing or not `ecdsa-p384`, a K1 file gone after the inventory, `b3-split.txt` reading a configured split or `counter_split=unconfigured`, or not usable (skipped without K1) |
| `k2-unsupported` | a trace that does not end with a newline (an interrupted write), a trace that `scripts/skh-policy-check.py` refuses, a trace that is not a regular file (it is not opened), is gone or is replaced after the inventory, no `key_generate` record that exited with the integer 4, a record whose `key_params` is missing or not `ml-dsa-65`, any second record, a record that names one member twice, `request_flags`, `ack_flags` or `warnings` missing or not empty, `counter_split` other than `false`, a `key_id`, or `claimed` other than `not-committed` (skipped without K2) |

`test/skh_capture_check_test.sh` builds a passing capture at run time and one failing capture per rule.

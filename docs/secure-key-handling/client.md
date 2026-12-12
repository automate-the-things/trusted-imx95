# secure-key-handling: the enclave HSM API client

> **Status: the Linux-side client is the chosen design; the fail-closed rule is decided; other defaults below are PROVISIONAL, awaiting the owner's answer** · Scope: trusted-imx95 · Last verified: 2026-12-01

A minimal key-store client over the EdgeLock enclave's HSM API, built from NXP's public secure-enclave user library
at a pinned revision. It follows [architecture.md](architecture.md). Every default marked provisional below can be changed without losing
the work.

## The calling side

The client runs on the Cortex-A55 Linux side, which calls the HSM API (the owner's decision). The policy code reaches the library through an
ops table. A generate or delete through the shipped ELE library is reported as failed with "NOT rollback-protected",
because the library does not expose the counter acknowledgement ([Fail-closed rule](#fail-closed-rule)).

## The library, pinned

[`secure-key-handling/ele-lib.lock`](../../secure-key-handling/ele-lib.lock) pins NXP's public library
(`NXP/imx-secure-enclave`) by repository, commit and the SHA-256 of `git archive --format=tar` of that commit.
The revision is the one the BSP's recipe uses: the `imx-secure-enclave%.bbappend` in meta-imx, at the commit
[platform-image/manifest.lock](../../platform-image/manifest.lock) names, sets `SRCREV`, and meta-freescale's
`imx-secure-enclave_git.bb` builds it with `PLAT = "ele"` for the i.MX 9 machines. The toolchain is the Arm GNU
Toolchain pin of [secure-world/bsp.lock](../../secure-world/bsp.lock), read by name from that file.
[ele-lib-pins.md](ele-lib-pins.md) describes the check that the lock and those layers agree.

**Reproduce the vendor read.** The tree every file:line citation here refers to is the public repository
`https://github.com/NXP/imx-secure-enclave.git` at commit `463845060a79dd9a6d39db3b3d8dff60225b9dfd` (`ELE_COMMIT` in
`ele-lib.lock`; branch `lf-6.18.37_2.1.0`). A shallow fetch of that commit gives the same tree. Nothing of it is copied
into this repository:

```
git init vendor-ele && cd vendor-ele
git remote add origin https://github.com/NXP/imx-secure-enclave.git
git fetch --depth 1 origin 463845060a79dd9a6d39db3b3d8dff60225b9dfd
git checkout --detach FETCH_HEAD
```

- `make ele-lib-check` (the same check, with its refusals, runs in `make test`) parses the lock and the toolchain pin offline and refuses a short
  commit, a bad digest, an `UNREAD` value, a missing or repeated name, a non-https repository and a toolchain lock
  outside the tree.
- `make ele-lib` fetches the commit outside the checkout, checks the commit and the archive digest, checks the
  toolchain digest before it unpacks it, and cross-builds the library part for aarch64 (`make PLAT=ele libs`; the
  library's tests and tools need OpenSSL and mbedTLS for the target and are not built). It fails closed on a
  mismatch and checks the output is AArch64. It needs the network and is not in CI.

Vendor documentation is not copied here; the library's public headers are the interface, and RM00284 Rev. 4.5 is cited by
section only.

## The client and its policy

[`secure-key-handling/client/`](../../secure-key-handling/client/ele_client.h) holds a small C client: key generate,
sign and delete. No key material crosses its interface: a key is a numeric id and sign returns only a signature.

An update or delete reports **rollback-protected** only when both the strict-operation flag and the
monotonic-counter flag were sent and acknowledged for that same operation, with no counter warning and the counter split configured (owner decision 241; RM00284 Rev. 4.5 §2.4.2; [architecture.md](architecture.md#key-store-rollback-protection)).

| Flags sent and acknowledged | No counter warning, split configured | Result |
|---|---|---|
| Both | yes | rollback-protected |
| Both | no (warning, or no split) | the call fails; state kept: committed, not rollback-protected |
| Strict only | n/a | the call fails, no key handle; state kept: committed, not rollback-protected |
| Monotonic counter only | n/a | not committed (the call fails) |
| Neither | n/a | not committed (the call fails) |

The table is for an update that can carry both flags (key generate). A delete cannot, so it is at best committed, never
rollback-protected ([below](#delete-is-never-rollback-protected-a-gap-accepted-as-reported)).

**The call fails, and the command exits nonzero, whenever the update is not what was asked for:** a counter warning
(`HSM_KEY_STORE_COUNTER`: accepted, counter not advanced, so the prior blob can still be replayed;
[architecture.md](architecture.md#key-store-rollback-protection)), a missing strict acknowledgement, or a send of both
flags that is not rollback-protected (counter not acknowledged, or the split not configured). The commit state is still
returned and printed (`generate failed (...)` or `delete failed (...)`: the operation ran on the device), so the diagnostic is kept. **Strict mode fails closed (the owner's decision, [Fail-closed rule](#fail-closed-rule)):** a generate returns an error and releases no key handle unless the counter flag was sent and acknowledged; a
strict-only generate, or one whose counter acknowledgement failed or is absent (always so through the shipped
library), returns key id 0 and the command prints `generate failed (...): a key was created but NOT rollback-protected,
and no key handle is released without the counter acknowledgement: the key store may hold an unnamed key; reconcile the
key store; <reason>`.
The enclave may still hold the key, unnamed. Only when the counter was acknowledged but the update was refused (a
counter warning, or the split not configured) is the identifier returned with the failure and printed
(`generate failed (...): key N created but NOT rollback-protected: reconcile or delete it; <reason>`) so it can be reconciled or deleted, not presented as a protected
key. A strict-only send (a delete) does **not** succeed:
`ele_delete_key` returns failure unless the counter is acknowledged, which the binding never reports (the fail-closed rule). The
delete may nevertheless have taken effect on the device while failing the rollback policy, so a caller must treat the
key as possibly deleted; the commit state is returned for that.

The host tests (`test/ele_client_test.sh`, run by `make test`) cover all four combinations, a counter warning, a
missing split and an acknowledgement of one flag only, against a stub that holds no key. The default client sends
both flags.

## A lost result after the update started is an unknown outcome

The key-store child writes a one-byte marker to the parent just before the vendor update call (`hsm_generate_key` or
`hsm_delete_key`): `S` = started; `N` precedes a result when no update call was started. The parent tells two cases apart:

- **Before the marker** (the child died, exited nonzero or sent a short result before the update call, or any setup
  step failed): a plain failure, state `not-committed`, exit 1 (or 2 for setup).
- **After the marker** (the child died, exited nonzero, or the result was short or unreadable, or `waitpid` failed, **or
  a complete result carries status -1 or any vendor error code**): a
  generate or a delete returns `ELE_OP_UNKNOWN`, the client sets `ELE_OUTCOME_UNKNOWN` (`outcome-unknown`), and the CLI
  prints that the result was lost, that the key store may have changed and that the operator must check it before any
  retry, then exits **3**. Success is never reported and nothing is retried. A sign is not an update and stays a plain
  failure. If the marker itself cannot be written, the update is not run.

Exit codes: 0 success, 1 failure (including a generate or delete that ran on the device and is reported failed), 2 usage or setup (including a lock or nonce read failure), 3
outcome unknown (the key store may have changed; check it before retrying), 4 unsupported (a key parameter the client
knows but no firmware it supports lists, refused before any HSM call; see "The key parameter" below). Tests: the backend test splits the
child-killed, exits-nonzero, short-result, status -1 and vendor-error-code cases into before-marker (plain failure) and
after-marker (unknown) cases for generate and delete, and `test/ele_client_test.sh` drives exit 3 end to end.

**A generate that returns `HSM_NO_ERROR` with the key id still at the zero sentinel is an unknown outcome too.** A
success reply that names no key cannot be reconciled or deleted by id, so the child leaves status -1 (exit 3,
`ele_hsm_backend.c`, `op_service`) and never reports a committed key. The only other result path that reads an
identifier from a success reply is sign, which reads the signature and its size, not a key id (a size other than 64 is
refused); delete takes the id from the caller. Tests: `ele_hsm_backend_test.c` and `test/ele_client_test.sh` use the
fake's `ELE_FAKE_ID_ZERO` to return `HSM_NO_ERROR` with id 0 and assert the unknown outcome and exit 3.

**Why every error after the marker is unknown.** The vendor may report a lost device reply as an error after the
update was applied, so the error code does not tell applied from not applied. The classification therefore does not
depend on the vendor's error mapping: after the marker, only a verified success (status 0 in a complete result of a
normal child exit) is anything but unknown. `ELE_NOT_COMMITTED` stays for failures before the marker.

*Vendor call path (citations only, pinned commit 463845060a79).* The update runs through
`src/common/hsm_api/hsm_key_generate.c:hsm_generate_key` and `src/common/hsm_api/hsm_delete_key.c:hsm_delete_key`, which build
the message in `src/common/sab_msg/sab_key_generate.c` and `src/common/sab_msg/sab_delete_key.c` and send it through
`src/common/sab_msg/sab_process_msg.c:process_sab_msg`; the sign runs through `src/common/hsm_api/hsm_sign_gen.c`.

*What a dispatched message whose reply is lost, short or malformed returns* (traced on the
fetched tree, SHA-256 matching `ele-lib.lock`; paths relative to `src/common/` unless given in full). Key generate,
delete and signature generate are not in the v2 error-handling list (`sab_msg/sab_process_msg.c:105-157`), so they take
the legacy path:

- Each API call starts with `rsp_code` set to `SAB_NO_MESSAGE_RATING` (0x00) (`hsm_api/hsm_key_generate.c:26`,
  `hsm_api/hsm_delete_key.c:25`, `hsm_api/hsm_sign_gen.c:122`), maps the return of `process_sab_msg` and then `rsp_code`
  through `sab_rating_to_hsm_err` (generate `:47`, `:54`, `:61`, returned at `:67`; delete `:42`, `:49`, `:55`, returned at
  `:62`; sign `:140`, `:147`, `:153`, returned at `:159`).
- **Lost reply, driver failure, wrong length.** `plat_os_abs_cmd_snd_rcv_rsp` fails, or the received length is 0 or
  neither the expected length nor the header's size (`src/plat/ele/ele_utils.c:198-209`, `val_rcv_rsp_len` at `:85-107`):
  `process_sab_msg` returns `SAB_NO_MESSAGE_RATING` (`sab_msg/sab_process_msg.c:271-278`) and `rsp_code` is not assigned.
  Rating 0x00 is not the success tag, so `sab_rating_to_hsm_err` takes the error map, whose index 0 is
  `HSM_GENERAL_ERROR` (`src/plat/ele/include/plat_err_def.h:14`).
- **Cancelled wait** returns `SAB_SHE_GENERAL_ERROR_RATING` 0xDC (`sab_msg/sab_process_msg.c:288`,
  `sab_msg/include/sab_msg_def.h:199`); **a long reply failing its CRC** returns `SAB_NO_MESSAGE_RATING`
  (`sab_msg/sab_process_msg.c:292-302`). Both are errors.
- **Short reply accepted by its header size** (`src/plat/ele/ele_utils.c:202-211`): the response buffer was zeroed
  (`sab_msg/sab_process_msg.c:175`) and `rsp_code` is the reply's status word (`:313`). A one-word reply gives status 0,
  an error. A short reply that carries the device's success tag runs the response handler on zero-filled fields, and the
  legacy path sets the result to the success tag whatever the handler returned (`:346-350`; the handlers do not check
  the length), so the API returns `HSM_NO_ERROR`. That needs a success-tagged word from the device itself; the fields
  read as zero: the sign handler leaves `exp_signature_size` 0, which the backend refuses (it needs the key parameter's length, 64 or 96), and a generate
  or delete with `HSM_NO_ERROR` is refused by `fill_ack` anyway (the counter is never acknowledged).
- **No stale `exp_signature_size`.** The backend zeroes the argument structure before the call and accepts a signature
  only if the call returns `HSM_NO_ERROR` and `exp_signature_size` equals the key parameter's length (64 or 96), and each child runs one operation, so a size
  left over from an earlier call cannot be read.

Result: no path returns `HSM_NO_ERROR` without a success-tagged reply word from the device, and every return code
after the marker is already the unknown outcome (exit 3), so no code change follows. The classification after the
marker stays "unknown for any non-verified result". **Open (narrowed):** the success tag's value comes from the kernel
driver by ioctl (`src/plat/ele/ele_os_abs_linux.c:78`), not from this tree; the trace assumes it is neither 0x00 nor
0xDC, which only the driver or a board can confirm.

**The nonce is parsed in the locked slot.** The nonce does not go through the generic `ele_parse_u32`, whose running
value lives in an ordinary automatic variable that is never erased. A dedicated parser, `ele_nonce_parse`, applies the
same strict-hex rules and accumulates straight into the locked slot through a volatile pointer; its one other local
(a digit) is erased on every path, and the slot value is zeroed on every refusal. A test counts calls to the generic
parser and shows the nonce path makes none. Stack residue in the optimized binary is minimised by this, not proven
absent.

## Fail-closed rule

**Decided by the owner (2026-11-24, option (c)).** A generate or delete through the shipped ELE library is reported
as failed with "NOT rollback-protected", because the library does not expose the counter acknowledgement. Options (a),
patching the library, and (b), accepting `HSM_NO_ERROR`, are not taken. The rule is not in [SPEC.md](../SPEC.md); this
section is the one statement of it, and the other sections link here.

**What the pinned library cannot show.** At the pinned commit, a success-tagged reply that carries a warning rating is
mapped to `HSM_NO_ERROR`: `hsm_api/hsm_utils.c:24-48` logs the rating (counter-warning rating 0x10 included) and
`:223-224` takes that branch for a success-tagged reply, so `:228` returns `HSM_NO_ERROR` (the ELE map,
`src/plat/ele/include/plat_err_def.h:289`, names success rating 0x10 `HSM_KEY_STORE_COUNTER`; read
twice). No reply field exposes the counter acknowledgement, and the library's delete
has no counter flag. So `fill_ack` (`ele_hsm_backend.c`) never sets `counter_acked`, and `HSM_NO_ERROR` is not taken as
the acknowledgement.

**What that means in production.** Generate and delete never report success through the shipped backend:

- the strict flag acknowledged and the counter acknowledgement unprovable: the operation runs on the device and is then
  reported failed: exit 1, nothing on stdout, and on stderr `generate failed (...): a key was created but NOT
  rollback-protected, and no key handle is released without the counter acknowledgement: the key store may hold an
  unnamed key; reconcile the key store; <reason>` (no key id is printed) or `delete failed (...): key N deleted but NOT
  rollback-protected: the old key-store state may be replayable; reconcile the key store; <reason>`, where the reason is `the pinned library cannot prove the monotonic-counter
  acknowledgement (fail closed)`;
- any other return code after the started marker (`HSM_KEY_STORE_COUNTER` included), a lost result or a dead child:
  exit 3, an unknown outcome (see above).

**Sign is unaffected.** It is not a key-store update, so the counter acknowledgement does not gate it.

**The tests.** `ele_hsm_backend_test.c` (`fail_closed_default`) drives generate and delete through the shipped backend
over the fake for `HSM_NO_ERROR`, `HSM_KEY_STORE_COUNTER` and three other codes, with the child dying before the started
marker and not dying: the return is nonzero, the state is never rollback-protected and the counter is never reported
acknowledged. `test/ele_client_test.sh` runs the CLI over the shipped backend plus the fake with `HSM_NO_ERROR`: gen and
del exit 1 with empty stdout and the three stderr items, and `rollback-protected` never appears without `NOT`. The same
script checks that the `ele_client` link line in `scripts/ele-lib-build.sh` names neither `ele_hsm_cli_double.c` (the
test-only double that answers every update as committed) nor `ele_hsm_fake.c`, shows the check refuses a copy of the
script with the double added, and checks with `nm` that a host CLI built the shipped way has none of the double's symbols.

**Two options not taken:**

- (a) A build-time patch of the pinned library, outside the tree, to surface the raw SAB rating.
- (b) Accept strict plus `HSM_NO_ERROR` as a committed but not rollback-protected success.

Owner question Q1 of the [plan](../plans/380.md#owner-questions) asked which stands while the shipped client can
produce no usable key. Its recommended answer is accepted (owner decision 1873, queue item 456: every recommendation
of the board-row plans accepted as written): keep fail closed as the shipped default until B5 can run. Then choose
between surfacing the reply's raw rating from the library and a vendor request; do not accept a bare success code as
the acknowledgement. So (b) is not taken: a bare success code is never the acknowledgement. After B5 the choice is
between surfacing the raw rating and a vendor request, and that choice is still open.

## Import is out of scope

Wrapped-key import is out of scope for this row and belongs to oem-key-provisioning (`docs/SPEC.md:36`). The client has
generate, sign and delete only.

## Delete is never rollback-protected (a gap accepted as reported)

The library's key delete takes the strict-operation flag only: `op_delete_key_args_t` has a key identifier and
flags, and its one flag is `HSM_OP_DEL_KEY_FLAGS_STRICT_OPERATION` (`internal/hsm_delete_key.h`). There is no
monotonic-counter flag on a delete, so the enclave can never acknowledge both flags for one. The rollback rule is not
weakened: the client sends the strict flag alone on a delete and reports every delete as committed but **not
rollback-protected**, and a test asserts it. The consequence is that a deleted key can come back if the key store is
rolled back to an earlier copy. Owner question Q2 of the [plan](../plans/380.md#owner-questions) put this gap to
the owner; its recommended answer is accepted (owner decision 1873, queue item 456: every recommendation of the
board-row plans accepted as written): accept it as reported today (deleted, not rollback-protected, exit 1) and put
the question to the vendor; add no second deletion route. The gap is recorded here, not solved.

## What is bound

[`ele_hsm_backend.c`](../../secure-key-handling/client/ele_hsm_backend.c) is the ops-table backend over the pinned
library's HSM API (`include/hsm/hsm_api.h` and `include/hsm/internal/*.h` at the pinned commit), built with
`PSA_COMPLIANT` as the library's `PLAT=ele` build is (its build log). It calls:

- session and key store: `hsm_open_session`, `hsm_open_key_store_service` (flags `LOAD`, `STRICT_OPERATION`,
  `MONOTONIC`; never `CREATE` here), `hsm_close_key_store_service`, `hsm_close_session`;
- key management: `hsm_open_key_management_service`, `hsm_generate_key` (flags `STRICT_OPERATION` 1<<7 and
  `MONOTONIC_COUNTER` 1<<5; `PLAINTEXT_KEY` is never set, so no key leaves the enclave), `hsm_delete_key` (strict
  only), `hsm_close_key_management_service`;
- signing: `hsm_open_signature_generation_service`, `hsm_generate_signature` (ECDSA P-256 with SHA-256),
  `hsm_close_signature_generation_service`;
- data storage (RM00284 Rev. 4.5 §3.8): `hsm_open_data_storage_service` (no flag set),
  `hsm_data_storage` with the store flag (`ele_store_data`, `put`) or the retrieve flag (`ele_retrieve_data`, `get`),
  `hsm_close_data_storage_service`. The EL2GO flag is never set.

**Data storage holds data, never a key from outside the enclave.** `put` stores 1 to 2048 bytes under a numeric data
id and `get` reads them back; neither takes or returns key material, and no key is imported through it (import stays
out of scope, [above](#import-is-out-of-scope)). A store sends no rollback flag, so stored data is **never
rollback-protected**: a successful `put` prints `stored <id> committed-not-rollback-protected` and exits 0, and nothing
in the client reports stored data otherwise. The store runs in the same one-child operation path as a generate or
delete: the started marker is written just before `hsm_data_storage`, so a result lost after it is an unknown outcome,
exit 3 ("the data storage may have changed"), never a success and never retried. A retrieve is not an update: any
failure is a plain failure (exit 1), and a reported length of 0 or over 2048 bytes is refused with the buffer erased.

The return code maps to the acknowledgement: `HSM_NO_ERROR` acknowledges the strict flag sent; any other code, `HSM_KEY_STORE_COUNTER` (0x10) included, is
not a result the client can vouch for: it comes from an error-tagged response, which does not show whether the update
was applied. After the started marker it is an unknown outcome for generate and delete (exit 3, "the key store may have
changed; check it before retrying"), and generate never reports a key. Before the marker an error stays a plain failure.
The result table above for a counter warning therefore applies only to a library that exposes it separately; the
binding does not.
**The counter flag is never reported acknowledged (fail closed, decided).** The library cannot show the counter
acknowledgement, so the backend reports no operation rollback-protected; see
[Fail-closed rule](#fail-closed-rule).
**The counter split is read from the device, never taken from the caller (issue #230).** This is the client's side of
the SPEC `secure-key-handling` requirement that a key update or deletion counts as rollback-protected only when the
enclave acknowledges both the strict-operation flag and the monotonic-counter flag. Without a configured counter split
the enclave applies no rollback protection, so the split is checked on every generate and delete.

- The read. In each generate or delete, the forked child (`op_child`) calls `hsm_dev_mono_counter` right after the
  session opens and before the key store opens: `if (rq->kind != OP_SIGN) split = read_split(sess);`. The argument
  structure is zeroed by the backend (`memset(&a, 0, sizeof(a));` in `read_split`), and nothing the caller passes
  reaches it. A sign makes no read.
- The comparison. `read_split` returns `false` when `hsm_dev_mono_counter(sess, &a) != HSM_NO_ERROR`, and otherwise
  `a.warning == 0 && a.ele_hsm_fuse_word != 0`. The split is configured only when the read returns `HSM_NO_ERROR`, the
  reply carries no warning rating, and the ELE HSM has at least one fuse word. A failed read, a read that gives the ELE
  HSM no fuse word, and a success-tagged reply with a warning rating (which the library returns as `HSM_NO_ERROR` with
  the counts copied, see the trace below) all count as not configured (fail closed).
- Generate, the failure condition. `if (rq->kind == OP_GEN && !split)` the child closes the session and returns before
  the started marker (status -1, not started): no key store opens and no generate call is made. `ele_client` exits 1
  with `ele_client: failed`, whatever `--split-confirmed` says.
- Delete. The delete still runs; `fill_ack` records `ack->split_configured = split;` and, as for every update,
  `ack->counter_acked = false;`. `ele_client` exits 1 with `ele_client: delete failed (committed-not-rollback-protected):
  key <id> deleted but NOT rollback-protected: the old key-store state may be replayable; reconcile the key store;`
  followed by the fail-closed reason.

The backend test (`isolation`) drives each not-configured answer of the test double (no ELE HSM word, a failed read,
a warning rating) and checks that a generate is refused with only `open_session`, `dev_mono_counter` and
`close_session` called, and that a delete reports `split_configured` false.

*Fuse safety: the zero-argument call is a read (vendor trace, pinned commit
`463845060a79dd9a6d39db3b3d8dff60225b9dfd`, 1-based lines, citations only).* The trace below covers the library. The
firmware is not public, so the firmware side rests on the API's own documentation.

- API, `src/common/hsm_api/hsm_dev_mono_counter.c:15-71`. A nonzero count sum with any count at 0 and no `enforce_fuse`
  is refused in the library (`:38-50`); an all-zero structure passes that check. The call sends
  `ROM_DEV_MONO_COUNTER_REQ` (`:52-57`; 0xC9 in `src/common/include/sab_msg_def.h:135`). It stores the reply rating in
  `warning` (`:59`) and returns an error for a library failure or an error rating (`:60-66`). The header documents the
  call as partitioning the counter fuse words, issued once per device (`include/hsm/internal/hsm_dev_mono_counter.h:37-39`).
  It documents a nil configuration (all counts 0) as a read that succeeds on a provisioned device and fails when no
  configuration exists (`:48-50`). Without a configuration, counter operations warn and apply no rollback protection
  (`:40-41`).
- Request builder, `src/common/sab_msg/sab_dev_mono_counter.c:16-32`. It copies exactly the three 8-bit counts into
  the message (`:24-26`). `enforce_fuse` is never sent, and the message holds only the three counts and a reserved
  byte (`src/common/sab_msg/include/sab_dev_mono_counter.h:11-17`). The command buffer is zeroed before the builder
  runs (`src/common/sab_msg/sab_process_msg.c:174`), so a zero-argument call sends a message whose every count is 0.
  The handler is registered for `ROM_DEV_MONO_COUNTER_REQ` (`src/common/sab_msg/sab_init_proc_msg.c:323-328`), and
  the message exists on the ELE platform only (`src/plat/ele/sab_msg.def:74`).
- Response handler, `src/common/sab_msg/sab_dev_mono_counter.c:34-54`. On a failure status it returns without touching
  the counts (`:46-47`), so they stay 0 and the split reads as not configured. Otherwise it copies the three 8-bit
  counts from the reply (`:49-51`; reply layout `sab_dev_mono_counter.h:19-26`). The backend tests `ele_hsm_fuse_word`
  for nonzero, which is the decoding the library gives, and `warning` for 0.
- NXP's own read in the library's tests is the same zero structure (`test/common/test_dev_mono_counter.c:42-55`).

**Read-only, as far as the public source shows.** Nothing in the library turns a zero-argument call into a
configuration, and the only documented meaning of an all-zero request is a read. Whether the ROM ever programs fuses
on an all-zero request is firmware behaviour, and the public tree says only that it does not. The backend never sets
an argument. The test double counts any nonzero field, `warning` included. The backend test drives generate, delete
and sign across every request-flag set, the operator assertion and every device answer, and checks that only the
all-zero form reaches the call, once per generate or delete and never on a sign (`read_form_only`). Every test checks
that no call carried a nonzero field. Nothing here is run on a board.

**The `ele_client` command** (`ele_client [--trace-fd <fd>] [--split-confirmed] <store-id> <nonce-fd> gen <key-params> |
sign <key-params> <key-id> <msg-fd> | del <key-id>`) is the front end of this backend. The nonce is an access credential for the key store, so it is read from a file
descriptor (`3<nonce-file`; a terminal is refused) and never from the arguments, where a process listing would show
it. Every number (store id, descriptor, key id) is parsed strictly (decimal or `0x` hex, no sign, no space, no
trailing character, at most `UINT32_MAX`) and the whole command line is checked before any HSM service is opened, so
`del 4294967297` is refused rather than truncated to key 1. `--split-confirmed` is the operator's assertion that the
counter split is configured. It is recorded (`operator_split_asserted`) but never sets `split_configured`, which comes
from the device read above. Without the flag, generate is refused before any HSM call is made (a test asserts zero
generate calls on the double). With the flag and a device split that is not configured or cannot be read, generate
still fails (tests over the success double and over the shipped backend).

**The key parameter** (`gen <key-params>`) names the key to generate, and it is required. The names the command
accepts are `ecdsa-p256` (a NIST P-256 key signing with ECDSA over SHA-256) and `ecdsa-p384` (NIST P-384, ECDSA over
SHA-384); the backend passes the matching key size and permitted algorithm to the generate call. A `gen` without a
name, with an unknown name (`ecdsa-p521`, `ECDSA-P256`, an empty string, a name with a trailing space) or with an
extra argument is a usage error: it exits 2 before the nonce is read and before any HSM call. Tests:
`ele_cli_args_test.c` (both names set the parameter, the others are refused), `ele_client_test.c` (a missing
parameter makes no backend call), `ele_hsm_backend_test.c` (the fake receives 256 bits and the SHA-256 algorithm for
P-256, 384 bits and SHA-384 for P-384) and `test/ele_client_test.sh` (the refused names over the CLI, and the size
and algorithm each name reaches the library fake with).

**Unlisted key parameters.** The client also knows `ml-dsa-44`, `ml-dsa-65` and `ml-dsa-87`, and no firmware it
supports lists them (architecture.md, "Algorithms": a header constant does not show firmware support). Their entries
carry no key type and no size. `gen` or `sign` with one of them parses, and is then refused before the split check,
the nonce read and any HSM call: `ele_client: unsupported <name>` on stderr, exit 4, nothing sent (`ele_generate_key`
and `ele_sign` return `ELE_OP_UNSUPPORTED` before any backend call). An unknown name stays a usage error (exit 2). The
trace line carries exit 4 and no flag sent, and `scripts/skh-policy-check.py` fails a record with exit 4 whose
`request_flags` are not empty. Tests: `ele_client_test.c` and `ele_hsm_backend_test.c` (no backend or library call,
not committed, no key id), `ele_cli_args_test.c` (the names parse unlisted), `test/ele_client_test.sh` (exit 4 for
`gen` and `sign` with no library call, the trace line kept by the policy check) and `test/skh_policy_check_test.sh`
(exit 4 with a flag sent fails, with none passes).

`sign <key-params>` takes the same names and is required too: it is the parameter the key was generated with. The
backend sends the matching signature scheme (ECDSA over SHA-256 for `ecdsa-p256`, over SHA-384 for `ecdsa-p384`) and
the signature length (64 bytes for P-256, 96 for P-384, `r||s`), and accepts a reply only when the size the library
returns equals that length. A reply of any other size (a 64-byte reply to a P-384 request, say) is refused: the
caller's buffer is zeroed, nothing is printed and the command exits 1. The library refuses a scheme other than the
key's, so a name that does not match the key fails the same way. A `sign` without the name (the old `sign <key-id>
<msg-fd>`) or with an unknown name is a usage error (exit 2, no HSM call). Tests: `ele_cli_args_test.c` (both names,
the 96-byte length for P-384, the refused forms), `ele_hsm_backend_test.c` (the scheme the fake receives, 64 and 96
bytes, the refused sizes 0, 64, 95, 97 and 128 for P-384 with the buffer zeroed, a buffer under 96 bytes refused
before the call, both wrong-scheme cases) and `test/ele_client_test.sh` (`sign ecdsa-p384` prints 96 bytes, a
64-byte reply to it exits 1 with no signature, both wrong-scheme cases exit 1, the old grammar exits 2).

**The message to sign** comes from a file descriptor too (`sign <key-params> <key-id> <msg-fd>`, e.g. `6<msg-file`), never from the
arguments. The descriptor follows the nonce's rules: at most 1023, and it must differ from `<nonce-fd>`. A terminal
is refused. The message is read to EOF, before the nonce and before any HSM service is opened. It may be empty and is
at most 65536 bytes; a longer message is refused, never truncated. A read failure exits 2 with `ele_client: cannot read
the message from fd N`. A message on the command line is a usage error (exit 2), and tests check both. Because the
message is read to EOF, a FIFO or pipe whose writer never closes its end blocks `ele_client` (no signature, no HSM
call) until the writer closes it; the caller must close the write end once the message is written.

**The data-storage commands** (`ele_client [--trace-fd <fd>] <store-id> <nonce-fd> put <data-id> <data-fd>` and
`ele_client [--trace-fd <fd>] [--raw] <store-id> <nonce-fd> get <data-id>`). The data for `put` is read from a file
descriptor under the message's rules (at most 1023, not `<nonce-fd>`, not a terminal, read to EOF), but only
after the process memory is locked and the nonce is read, so the data never sits in unlocked memory, and before any
HSM call: when the memory cannot be locked the data descriptor is not read at all. It must hold 1 to 2048 bytes, and anything else exits 2 with no HSM call, never truncated. `get`
prints the data as one line of lowercase hex, or the raw bytes with `--raw`. `--split-confirmed` is a usage error on
both, and `--raw` on `put`. Tests: `ele_cli_args_test.c` (the grammar and the read limits) and `test/ele_client_test.sh`
(a put then a get over the shipped backend and the fake return the same bytes, hex and `--raw`; the exact `put` line;
2049 and 0 bytes refused with no HSM call; exit 3 when the result is lost after the marker; the trace).

**`sign` output.** `sign` writes the signature bytes to stdout as one line of lowercase hex, or as raw bytes with
`--raw` (`ele_client --raw <store-id> <nonce-fd> sign <key-params> <key-id> <msg-fd>`; `--raw` applies to `sign`, `get`, `pub` and `attest` only). A test
compares the output with the double's known signature bytes exactly.

**The public-key command** (`ele_client [--trace-fd <fd>] [--raw] <store-id> <nonce-fd> pub <key-params> <key-id>`).
`pub` reads the public key of enclave key `<key-id>` with `hsm_pub_key_recovery` and prints its coordinates, X then Y:
64 bytes for `ecdsa-p256` and 96 for `ecdsa-p384`, as one line of lowercase hex, or exactly those bytes with `--raw`.
`<key-params>` is the parameter the key was generated with; it names the coordinate size the client asks for and
expects back. `pub` is a read, not an update: no request flags, no started marker, no commit state, and
`--split-confirmed` is a usage error. Exit statuses: 0 on success; 1 when the call fails or the enclave reports a
public key of any other size (`exp_out_key_size` not twice the coordinate size: a P-256 key read as `ecdsa-p384`, or a
short reply), with `ele_client: failed` on stderr, nothing on stdout and the output buffer zeroed, never an unknown
outcome; 2 on a usage error (an unknown parameter name, a key id that is not a strict number, a missing or extra
argument); 4 for a known parameter no firmware lists (`pub ml-dsa-65`), refused before the nonce is read and with no
HSM call, like `gen` and `sign`. The trace line is `{"api":"hsm","op":"pub_key_recovery","key_id":N,"exit":E}`, with
no coordinates. Tests: `ele_cli_args_test.c` (the grammar, `--raw` accepted, an unknown name refused),
`ele_client_test.c` (`case_pub`: 64 and 96 bytes, a reply of the wrong length refused with the output zeroed, an unlisted
parameter with no call), `ele_hsm_backend_test.c` (`pub_key`: the arguments sent, the sizes 0, 64, 95, 97 and 128
refused for P-384, a library error, no update call) and `test/ele_client_test.sh` (96 and 64 bytes over the fake, hex
and `--raw`, a 64-byte reply to a P-384 request exits 1, `pub ml-dsa-65` exits 4 with no library call, the trace
passes `make skh-policy-check`).

**The `attest` command** (`ele_client [--raw] attest <challenge-hex>`, or
`ele_client attest <challenge-hex> <info-out> <sig-out>`) asks the enclave for its device attestation
through the library's `hsm_dev_attest` (RM00284 Rev. 4.5, section 3.12). It opens a session only: no key store, no
nonce descriptor, no credential, no counter-split read.

- Arguments. Exactly one, the challenge, as hex digits (upper or lower case, no `0x`, no space), or exactly three:
  the challenge, then the information file and the signature file. The challenge is public, so it is taken from the
  arguments. `--split-confirmed`, a store id, a nonce descriptor, two or more than three arguments after `attest`,
  an empty path, two paths that name the same file (equal strings, or `a` and `./a`, or two paths through a symlinked
  directory), a path that names the other path's lock file (`<info-out>.lock` or `<sig-out>.lock`, in any of those
  spellings) and `--raw` together with paths are usage errors, refused before any HSM call.
- Challenge size. 8 or 32 hex digits: a 4-byte challenge (attestation API version 1) or a 16-byte one (versions 2
  and 3; i.MX 95). Any other length, an odd digit count or a non-hex character is refused before any HSM call. The
  client does not check which size the device expects; the library refuses one that does not match it.
- Output. Without `--raw`, two lines of lowercase hex: `info <hex>`, the signed information buffer as the enclave
  returned it, then `sig <hex>`, the 96-byte signature. With `--raw`, the information bytes then the 96 signature bytes,
  nothing else. With the two paths, the information bytes go to `<info-out>` and the 96 signature bytes to
  `<sig-out>`, raw, and nothing goes to stdout. Each is written to a new temporary file in its target's directory
  (created exclusively, mode 0600); both are renamed onto their targets only after the call succeeded and both were
  written in full. On any failure the temporary files are removed and an existing target is left as it was; if the
  second rename fails, the new first target and any previous second target are both removed. A failure never leaves one
  file of a pair, with one exception: when the second rename fails and the previous `<sig-out>` cannot be removed, the
  command exits 1 and says so ("could not be removed"), and no information file is left beside that old signature, so
  nothing pairs with it. Nothing is parsed or verified: the verifier holds the enclave's public key.
- One writer per pair. The two-path form takes an exclusive `flock` on `<info-out>.lock` (created mode 0600, a
  symlink refused, left in place afterwards) before it writes either temporary file and holds it until both renames
  are done, so a second `ele_client attest` to the same `<info-out>` waits for the first to finish. A writer that
  names the same `<sig-out>` with a different `<info-out>` takes a different lock and is not serialized.
- Interruption. SIGINT, SIGTERM, SIGHUP and SIGQUIT are blocked from just before the first rename until the second
  rename is done (or rolled back); a signal that arrives in that window acts once the pair is complete. A stop that
  cannot be blocked (SIGKILL, a power loss) between the two renames can leave the new information file beside the
  old signature file, or the new information file with no signature file; such a pair fails verification, since the
  signature does not cover that information (fail closed). A stop before the first rename can leave a temporary file
  (`.<name>.XXXXXX`) beside a target; the targets are unchanged.
- Binding. The three-argument form is the binding of the evidence collector's contract
  ([evidence-bundle.md](../device-lifecycle/evidence-bundle.md)): `ELE_ATTEST_CMD="<path>/ele_client attest"`.
  `test/ele_client_test.sh` runs `scripts/device-lifecycle/collect-evidence.sh` with it over the fake; it is untested
  on a board.
- Fail closed. The call runs in one forked, memory-locked child like the other operations. A library error, a session
  that does not open, a child that cannot lock its memory, a signature other than 96 bytes, or an information buffer
  that is empty or over 512 bytes fails the command, and nothing is printed on stdout.
- Exit codes: 0 success; 1 the attestation failed (`ele_client: attest failed`) or the response could not be written
  to stdout (`ele_client: cannot write the attestation response to stdout`) or to the two files; 2 usage or setup. Attestation is not a
  key-store update, so it never exits 3.

Tests: `ele_cli_args_test.c` (the argument rules), `ele_hsm_backend_test.c` (`attest`: the call sequence, both
challenge sizes, every fail-closed case) and `test/ele_client_test.sh` (the CLI over the shipped backend and the fake,
hex and `--raw` output, usage errors with no HSM call, a failed attest, stdout on `/dev/full`; the two-file form,
a failed attest and unwritable target directories leaving no file of a pair, and the collector bound to the client). **Checked against the
fake only; no board run yet**, so the information buffer's size and layout on the i.MX 95 are unconfirmed.

**The trace (`--trace-fd <fd>`).** `--trace-fd` comes before the command, in every form (`ele_client --trace-fd 8
--split-confirmed 5 3 gen ecdsa-p256 8>>trace.jsonl`, `ele_client --trace-fd 8 attest <challenge-hex>`). The descriptor is parsed
like the others (strict decimal or `0x` hex, at most 1023) and must differ from `<nonce-fd>` and `<msg-fd>`; given
twice, without a value, after the command or as `--trace-fd=N`, it is a usage error. Every run whose command line parses appends
one JSON line to that descriptor, after the operation's own report and before the exit, in the fields
`scripts/skh-policy-check.py` reads ([architecture.md](architecture.md), "The policy check"):

- `api` (`hsm`) and `op`: `key_generate`, `key_delete`, `sign`, `attest`, `pub_key_recovery` (`pub`, with the
  numeric `key_id`, no flags and no claim) or `data_storage` (with `direction` `store` for `put`, `retrieve` for
  `get`, and the numeric `data_id`);
- on a `put`, `claimed`, the commit state the command reported, never `rollback-protected` (the writer refuses
  it, and `scripts/skh-policy-check.py` fails a `data_storage` record that claims it); a `get` carries no claim;
- on a generate, `generated_in` (`enclave`: the client has no import path);
- on a generate or delete, `request_flags` and `ack_flags` (`strict`, `monotonic`: the flags the update sent and the
  ones the enclave acknowledged for it), `warnings` (`counter` for the counter warning), `counter_split` (the device
  read, never `--split-confirmed`), and `claimed`, the commit state the command reported (`rollback-protected`,
  `committed-not-rollback-protected`, `not-committed` or `outcome-unknown`);
- the numeric key identifier where there is one (a generate that released no key has none);
- `exit`, the command's exit status (0 to 4; a line with exit 4, an unsupported key parameter, has no flag sent).

The flags and the acknowledgement come from a recorder around the backend (`ele_trace.c`), so the line holds what was
sent and returned, not what the command concluded. A refused generate (no `--split-confirmed`) and a setup failure
write a line too, with nothing sent. The line never holds the nonce, a message, a signature, an attestation challenge
or response: none of them is passed to the writer. A descriptor that is not open for writing (closed, or open
read-only) is refused before any enclave call: `ele_client: trace fd N is not open for writing`, exit 2, no line.
A trace that cannot be written in full at the end (`/dev/full`) prints `ele_client: cannot write the trace to fd N`
after the operation's own report and turns a success into exit 1; any other status is kept.

Tests: `ele_cli_args_test.c` (the option's grammar) and `test/ele_client_test.sh`: the exact lines over the success
double, traces over the double and over the shipped backend and the fake that `make skh-policy-check SKH_TRACE=<trace>`
accepts, a test-only double and classifier changed to claim protection without the counter acknowledgement whose
trace the check refuses, no nonce, message, signature or challenge bytes in any trace, and unwritable descriptors.

**Nonce handling.** The command first sets the process non-dumpable (`prctl(PR_SET_DUMPABLE, 0)`) and `RLIMIT_CORE` to
0. The nonce is held in one slot, an anonymous mapping of its own, locked with `mlock` for its whole life: when the lock
fails (for example `RLIMIT_MEMLOCK`) the command stops before it reads the credential, and the slot is unlocked only
after it is erased (locks are per page, so a shared page would be unlocked under a live credential). A `gen` without
`--split-confirmed` is refused straight after the arguments are parsed, before the nonce is read and before any HSM
call (session, key store or service). `ele_hsm_open` takes a pointer to the slot's value, and the
buffer, the library argument structure's `authentication_nonce` copy and the text buffer it was read through are erased
with a non-elidable volatile erase (`ele_secure.h`) on every exit path, success or error. A test hook shows the buffer
is zero after `ele_hsm_open` returns, on success, a key-store open failure and a session open failure.

**Isolation, one child per operation.** The library keeps a stack copy of the nonce that this client cannot reach:
`process_sab_msg` (`src/common/sab_msg/sab_process_msg.c:170`) declares the `cmd[]` word buffer on its stack,
`prepare_sab_msg` fills it (`sab_process_msg.c:216`, from `sab_msg/sab_key_store.c:32`,
`cmd->password = op_args->authentication_nonce`), the message is sent from it (`:268`) and the function returns (`:368`)
without wiping it. No vendor source is patched or copied. Each CLI operation that opens the key store (sign, generate,
delete) runs as one unit in a single forked child (`run_op`, `ele_hsm_backend.c`): open the session, open the key store
with the nonce, open the service, do the operation, close all of them, write one fixed-size result and `_exit()`. The
parent holds no session or key-store handle and never calls the vendor library; `ele_hsm_open` only locks memory and
records the store id and the caller's nonce slot (one operation per open).

- ordering: `mlockall` is not inherited across `fork`, so the child never inherits the credential. Before the fork the
  parent moves the nonce into its own page (locked under the parent's `mlockall`, marked `MADV_WIPEONFORK`, so it is
  zero in the child) and wipes the caller's slot. The child sets `PR_SET_DUMPABLE` 0 and calls `mlockall` (exit 3 if
  that fails, before saying anything), then writes one byte `L` to the parent. Only after reading `L` does the
  parent write the nonce over a pipe into the child's local, already locked, variable, wipe its page and close the pipe.
  A child that cannot lock gets nothing and the operation fails closed. The backend test logs the events in order
  (child locked, parent sending, child received) and checks a child that fails to lock never sees the nonce;
- the child erases its nonce and arguments copies, scrubs its stack after the key-store open, and writes the result
  (status, and for sign the signature, 64 or 96 bytes) to the same pipe back;
- the parent accepts only a normal exit 0, exactly one full-size result with status 0, and for sign the key
  parameter's length (64 for P-256, 96 for P-384). A
  signal, a nonzero exit, a short or long result, a wrong signature length, or a failed `pipe`, `fork`, `read` or
  `waitpid` fails the operation closed. Generate and delete still fail closed on the counter acknowledgement. The
  parent first locks its own memory (`ELE_HSM_OPEN_NOLOCK`, exit 2, nonce erased and never handed over, when that fails).

**What this covers.** The vendor `cmd[]` frame exists only in the child. When the child exits its pages are released, and
the kernel hands out pages zero-filled: an anonymous mapping is "initialized to zero" (`mmap(2)`, `MAP_ANONYMOUS`), and
the kernel clears a page before it reaches another process. The credential is never in a swappable or dumpable page (the
child is locked and non-dumpable). The parent process never holds a vendor copy at all, so a later core, `ptrace` or
stack inspection of the long-lived process finds none. **What it does not cover:** a freed physical page keeps its bytes
until the kernel reuses and zeroes it (unless the host boots with `init_on_free`, which is not assumed), so root or a
physical-memory attacker in that window still sees them; registers and the device driver's own buffers are out of reach;
the in-process stack scrub that remains (16 KiB, in both processes) is defence in depth and **is not evidence of erasure**
of the vendor's copy. A hook test shows the child's arguments copy is zero and the parent's buffer is zero; it cannot
show what the vendor frame held.

**Nothing runs in the parent.** Generate, sign and delete run in the same child as the key-store open, so no handle
crosses a process boundary: the session and key-store handles are created and closed inside the one child.

**Every key-store update fails closed.** `ele_generate_key` and `ele_delete_key` both report success only with the
counter acknowledgement established (counter acknowledged, no warning, split configured), which the binding never
establishes. The reason, the outcomes and the tests are in
[Fail-closed rule](#fail-closed-rule). A delete exits 1 with
`delete failed (...): key N deleted but NOT rollback-protected: the old key-store state may be replayable; reconcile the
key store; <reason>`; the delete ran on the device and may have taken effect and its old key-store blob may stay replayable. Memory-lock tests: the open is refused when the lock
fails (a stub, and the real `mlockall` in a child with `RLIMIT_MEMLOCK` 0); `test/ele_client_test.sh` raises the soft
memory-lock limit to the hard one and fails, naming the limit, on a host where the lock still cannot be taken. Isolation
tests (`ele_hsm_backend_test.c`, the double records into shared memory): the vendor call runs in a different pid; a child
killed by a signal, a nonzero child exit, and a short result (0 and 7 of 8 bytes) each fail the open; the parent's nonce
buffer is zero after every outcome; the signature length check (64 or 96 bytes, from the key parameter) is unchanged.

**A result that cannot be written.** `gen` and `del` check `printf` and `fflush`. When stdout cannot be written (a full
disk, a closed pipe) the command exits 1 and prints the key id and its commit state on stderr
(`key N was generated, commit state S`, `key N was deleted, commit state S`), because the HSM operation has already
happened. A test sends stdout to `/dev/full` and asserts exit 1 and the key id on stderr. The command ignores `SIGPIPE`
before any HSM call, so a reader that has gone away reaches the same checked path (`EPIPE`) instead of killing the
process after the operation; a closed-reader test asserts exit 1 and the key id on stderr. Because the binding never
reports a rollback-protected generate (above), a failed `gen` through it releases no key id: stderr says a key was
created but NOT rollback-protected and that the key store may hold an unnamed key (a `gen` whose counter was
acknowledged but whose update failed names `key N created but NOT rollback-protected`); the checked
stdout path of `gen` is kept for a backend that can acknowledge the counter.

**Contract evidence and tests.** `scripts/ele-lib-build.sh` compiles `ele_hsm_consts_check.c`, whose `_Static_assert`s
pin the flag and return-code values to the library's headers (a mismatch fails the build); that is the evidence the
constants match the pinned library's contract. `test/ele_client_test.sh` also builds the shipped backend against
`ele_hsm_fake.c`, a test double of the library's calls compiled on the same headers, and checks the request flags it
sends (key store `LOAD`, `STRICT_OPERATION` and `MONOTONIC`, never `CREATE`; generate strict and counter, never
`PLAINTEXT_KEY`; delete strict only) and its translation of `HSM_NO_ERROR`, `HSM_KEY_STORE_COUNTER` and another code,
and runs the command over the double. These need the fetched source, `ELE_SRC`. In the toolchain
image it comes from the Dockerfile's `ele-src` stage, which runs `scripts/ele-lib-build.sh --src-only`: the commit and
archive digest pinned by `ele-lib.lock` are checked, and the source is unpacked to `/opt/ele-src` (`ENV ELE_SRC`).
Outside the image, set `ELE_SRC=<work>/src` from a `--src-only` run. With `ELE_SRC` unset the test prints that these
parts were skipped (`skip: ELE_SRC unset`), unless `REQUIRE_ELE_SRC=1` is set, in which case it fails instead. The
toolchain image sets `REQUIRE_ELE_SRC=1` beside `ELE_SRC`, so the GitHub CI job that runs `make coverage` in that image
(`scripts/in-toolchain-image.sh`) fails when the source is missing; `make test` and `make coverage` themselves do not set
it, so they skip on a host without the image. `CI=true` alone does not require it. The build script runs the constants check on every build. Whether the firmware acknowledges the flags as assumed is board validation, below.

`scripts/ele-lib-build.sh` then cross-builds `ele_client` for aarch64 and links it
against the built `libele_hsm`; the script checks the result is AArch64 and needs that library. `test/ele_client_test.sh` runs the same
check when `ELE_SRC` names the fetched source, and shows that a wrong value fails it. No vendor header or text is
copied into this repository.

## Reproduce the vendor read

Vendor source is never copied into this repository. A reviewer fetches the pinned tree outside the checkout:

- upstream: `https://github.com/NXP/imx-secure-enclave.git`, commit `463845060a79dd9a6d39db3b3d8dff60225b9dfd`;
- archive digest (SHA-256 of `git archive --format=tar` of that commit, `ELE_ARCHIVE_SHA256` in
  [`ele-lib.lock`](../../secure-key-handling/ele-lib.lock)):
  `31f7baedab12e5c5b1efe088d609243e63e5992bea9701082f0942fc4c90c079`;
- the command, which fetches the commit, checks the commit and the digest, and fails closed on a mismatch:

```
scripts/ele-lib-build.sh --work <dir> --src-only
```

`<dir>` must be a new or empty directory outside the checkout (the script refuses one inside it or above it); the
source is then `<dir>/src`. `ELE_SRC=<dir>/src REQUIRE_ELE_SRC=1 bash test/ele_client_test.sh` runs the backend tests
against it.

`make ele-client-test` does both steps: it fetches into `src-work` under the ele-lib cache directory (`ELE_BASE`,
outside the checkout) and runs the backend tests with `REQUIRE_ELE_SRC=1`, so a missing source fails and is not
skipped. It needs network and is not in CI; `make test` still skips the backend test when `ELE_SRC` is unset.

To keep the source inside the checkout, where `--work` is refused, the same fetch can be done by hand into the
git-ignored `out/ele-src`: `git init` a scratch directory outside the clone, `git fetch --depth 1` the upstream URL for
the commit above, check that `git rev-parse FETCH_HEAD` prints that commit, pipe `git archive --format=tar FETCH_HEAD`
through `sha256sum` and stop unless it prints the digest above, then `tar -xf` it into `out/ele-src`. Nothing under
`out/` is committed. That tree passes `ELE_SRC=out/ele-src REQUIRE_ELE_SRC=1 bash test/ele_client_test.sh`.

**A further reading.** In a tree fetched as above (digest matched), three items were read again; line numbers are
1-based at the pinned commit, paths as in the table below. "Twice" means two separate searches of the lines.

- *PSA argument semantics.* The PSA build accepts a null `key_identifier` and checks only that `args` is set
  (`hsm_api/hsm_key_generate.c:32-34`). The request copies `flags`, `key_type` and `key_group`
  (`sab_msg/sab_key_generate.c:31-33`), and on the non-plaintext branch the identifier from `*key_identifier` when the
  pointer is non-null (`:49-53`), then `key_lifetime`, `key_usage`, `bit_key_sz` and `permitted_algo` (`:56-59`). The
  reply writes the identifier back only when the pointer is non-null (`:94-95`). The flag values are the PSA ones:
  plaintext `1<<3`, monotonic counter `1<<5` (`include/hsm/internal/hsm_key_generate.h:23-31`); the group range is 0-99
  (`:71-72`); an opaque key must not set the plaintext flag (`:58-60`). Twice for `sab_key_generate.c:31-59` and
  `:94-95`; once for the header lines.
- *Response decoding.* `sab_rating_to_hsm_err` takes the success path when the status tag is the success tag
  (`hsm_api/hsm_utils.c:219-228`), whose rating map lookup is at `:26` and falls to `HSM_NO_ERROR` at `:48`; the
  error path reaches `HSM_KEY_STORE_COUNTER` at `:118`. Generate decodes the call result at `hsm_key_generate.c:54`
  and the response code at `:61`. A sign stores the size in `exp_signature_size` (`sab_msg/sab_sign_gen.c:172-178`;
  declared at `include/hsm/internal/hsm_sign_gen.h:222`), not in `signature_size`. Twice for `hsm_utils.c:219-228`;
  once for the others.
- *Nonce-copy assumptions.* `process_sab_msg` keeps the command in a stack array (`sab_msg/sab_process_msg.c:170`),
  zeroes it before use (`:174`), has the message builder fill it (`:216`; the key-store builder copies the nonce at
  `sab_msg/sab_key_store.c:32`), and sends it (`:268`). A search for `memset` in the file finds no wipe after the
  send; the function returns at `:368`, so the stack copy is left to be overwritten. Each line was read once in
  this reading; the "read twice" mark on the table row comes from the earlier second reading. The backend therefore runs each call in a child process and
  erases its own nonce (the table row below).

Nothing in these three readings contradicts a row of the table below.

## The library contract the backend relies on

Paths are in the pinned tree (`ele-lib.lock`), under `src/common/` unless stated; line numbers are 1-based and were
re-checked against the fetched source. Nothing here is copied from it. "Provisional" means the source does not settle it
and only the board can. "Read twice" means a second, separate reading re-read the row in a tree fetched by
`scripts/ele-lib-build.sh --src-only`, whose archive SHA-256 matched `ELE_ARCHIVE_SHA256` in `ele-lib.lock`.

| Behaviour the backend assumes | Where in the pinned source | Status |
|---|---|---|
| `PLAT=ele` builds with `-DPSA_COMPLIANT`, so the PSA branches of the message code are the ones compiled | `src/plat/ele/ele.mk:41` | read twice |
| A success-tagged response with a warning rating maps to `HSM_NO_ERROR` (the warning is only logged), so a counter warning on a success-tagged reply is invisible to the caller | `hsm_api/hsm_utils.c:223-224`, `:24-48` (the map lookup at `:26`; every case falls through to `HSM_NO_ERROR` at `:48`); success rating 0x10 is `HSM_KEY_STORE_COUNTER` in `src/plat/ele/include/plat_err_def.h:289` | read twice |
| `HSM_KEY_STORE_COUNTER` reaches the caller only from an error-tagged response | `hsm_api/hsm_utils.c:226` (error path, through the error map at `:54`), `:118` (the error case); the result is returned at `:228` | read twice |
| No per-flag acknowledgement is exposed; "both flags acknowledged" is inferred from `HSM_NO_ERROR` | no field in the argument structures; see the two rows above and the next row | **provisional** (the inference itself; the absence of a field is read twice, next row) |
| No reply field, accessor or delete flag carries the counter acknowledgement for one operation | searched `include/hsm/`, `src/common/hsm_api/`, `src/common/sab_msg/` and `include/common/` for monotonic, counter, rollback and acknowledge: `include/hsm/internal/hsm_delete_key.h:29-34` (key id and flags; the only flag, strict, at `:54`); `include/hsm/internal/hsm_key_generate.h:28-30` (the counter flag is a request, documented as completing only when the counter is updated); `include/hsm/internal/hsm_utils.h:68-70` (the `HSM_KEY_STORE_COUNTER` code). Two indicators that are not a per-operation acknowledgement: `hsm_get_info` returns the device-wide `chip_monotonic_counter` (`include/common/get_info.h:25`, filled at `src/common/sab_msg/sab_get_info.c:57`), a value, not a per-call result; `hsm_dev_mono_counter` (`include/hsm/internal/hsm_dev_mono_counter.h:17-57`) partitions counter fuse words, a provisioning step; the backend calls it only in its all-zero read form, to read the split (see [What is bound](#what-is-bound)), never to configure it. The counter-exhausted warning is documented as returned on each key-store export to the NVM (`include/hsm/mainpage.h:71`, `:148`); the export status is handled on the NVM manager's path (`src/common/sab_msg/sab_storage_export_finish.c:43-52`), not in the client's reply | read twice; for the owner (see "What is left open") |
| Generate writes the key id into the caller's variable whatever the rating | `sab_msg/sab_key_generate.c:94-95` (the handler does not check the rating); the response handler runs at `sab_msg/sab_process_msg.c:333` | read twice |
| A successful sign does not update `signature_size`; the PSA build stores the response size in `exp_signature_size` instead | `sab_msg/sab_sign_gen.c:178` | read twice |
| The signature is 64 bytes for P-256 and 96 bytes for P-384 (`r\|\|s`) | not stated at the call; the reply carries a 16-bit `signature_size` (`sab_msg/include/sab_sign_gen.h:75-82`) and the backend refuses any size but the key parameter's (64 or 96) | **provisional** (size not fixed by the library; board) |
| The library keeps an unwiped stack copy of the key-store nonce | `sab_msg/sab_process_msg.c:170, 216, 268, 368`; `sab_msg/sab_key_store.c:32` | read twice; the call runs in a child process |
| `pub` reads an enclave key's public key with `hsm_pub_key_recovery(key_store_hdl, args)` on the open key store, sending the key id, the output buffer and its size (RM00284 Rev. 4.5 §3.21) | `include/hsm/internal/hsm_key_recovery.h:29-47` (`op_pub_key_recovery_args_t`: `key_identifier` `:32`, `out_key` `:34`, `out_key_size` `:36`), `:58` (the function); `ele_hsm_consts_check.c` asserts the field sizes | read once |
| A successful public key read reports the response size in `exp_out_key_size` (PSA build only), not in `out_key_size`; the backend refuses any size but twice the key parameter's coordinate size (64 or 96) and zeroes the output | `include/hsm/internal/hsm_key_recovery.h:40` (the field, under `PSA_COMPLIANT`); `sab_msg/sab_key_recovery.c:66` (set from the response) | read once; the coordinate order, X then Y, is **provisional** (board) |

Consequences in the backend: `hsm_sign` refuses a buffer shorter than the key parameter's signature length (64 for
P-256, 96 for P-384) before the call, reads `exp_signature_size` after the call and accepts only that length: any other
length is refused, the caller's buffer is zeroed and nothing is printed; on a success it reports that length. The CLI's signature buffer starts zeroed. A generate that fails still returns the key id it was given. The test
double (`ele_hsm_fake.c`) follows the same source: a sign leaves `signature_size` alone.

## The image recipe

`platform-image/recipes-security/secure-key-handling/trusted-imx95-ele-client_1.0.bb` builds `ele_client` from this
directory's sources (a local file source, no fetch) against the image's own `imx-secure-enclave`, compiles
`ele_hsm_consts_check.c` before the link so that a library whose constants differ fails the build, and installs the
binary to `${sbindir}` only: no unit, no access rule, no storage directory, and no variable of the library's recipe.
Its source list is the client link line of `scripts/ele-lib-build.sh`. It is opt-in: no image recipe names it, and a
builder takes it with `CORE_IMAGE_EXTRA_INSTALL += "trusted-imx95-ele-client"`. Installing it by default is owner
question Q8 of the [plan](../plans/380.md#owner-questions), whose recommended answer is accepted (owner decision
1873, queue item 456: every recommendation of the board-row plans accepted as written): not until Q1 and Q7 are
answered; the recipe stays opt-in. Q7, where the key-store blobs live, is accepted by the same decision: (a), as OQ4
recommends: a directory of its own on `xkms-state`, readable only by the account the library's storage daemon runs
as (the answer names that account; OQ4 names `xkmsd`). Until the answer no image starts the daemon. Q1 stays open in
its second half (the choice after B5), so the client stays opt-in. The sysroot's header paths and the daemon's
package name are marked `MISSING` in
the recipe. CI builds nothing from it: `test/platform_image_ele_client_test.sh` reads it statically, and only
`make platform-image-parse` and an image build on a build host would show that it parses and builds, which has not
happened, so the recipe is not counted as tested.

## What is left open

- **Owner, answered:** accepted (owner decision 1873, queue item 456: every recommendation of the board-row plans
  accepted as written). The delete gap (above) is reported as today (deleted, not rollback-protected, exit 1) and put
  to the vendor; no second deletion route is added. The SE051 stays unused, and is held disabled if UM12527 §2.5 shows
  J4 can do that without rework. A stored data object needs no two-flag rule: a `put` reports the object as stored and
  not rollback-protected, and succeeds. The calling side is decided, and fail closed stays the shipped default until B5
  can run; the counter acknowledgement is then taken from the reply's raw rating surfaced by the library or from a
  vendor answer, never from a bare success code. From the second reading, for the counter acknowledgement (no code change made on it): the counter-flag request is documented as completing
  only once the counter is updated, but the exhausted-counter warning reaches the caller as `HSM_NO_ERROR` on a
  success-tagged reply and is otherwise documented on the NVM export path, which the NVM manager handles, not the
  client; a before-and-after read of `chip_monotonic_counter` through `hsm_get_info` would be indirect evidence only
  (see the contract table).
- **Needs the board, none run here:** the client was built and linked, never run. The key-store identifier, nonce,
  the key store's creation and its counter split are provisioning (`oem-key-provisioning` row); the structure
  members and key attributes the backend sets (ECC NIST P-256, persistent, sign-hash) are taken from the library's
  headers by compilation and are untested against the enclave. What only the board can settle, by step of
  [board-validation.md](board-validation.md), each judged by `make skh-capture-check`:
  - **B1:** that the enclave node exists under the name, owner, group and mode the access rule sets, and the name
    and state of the library's daemon unit.
  - **B2:** that `ele_client attest` returns a response of the assumed shape (RM00284 Rev. 4.5 §3.12): a 96-byte
    signature, the challenge once in the signed region, and the response version, which the client does not print
    and the operator records; how it is read on the board is open.
  - **B3:** the counter split as the device reports it; runs once, after B1 and B2 (Q5 of the
    [plan](../plans/380.md#owner-questions), owner decision 1873, queue item 456).
  - **B4:** a signature from a key the enclave holds, its size and that it verifies off the board
    (RM00284 Rev. 4.5 §3.4); runs only after B3 shows no split is configured, on a test key store on a tmpfs with a
    probe built outside the image (Q6, owner decision 1873, queue item 456).
  - **B5:** whether the i.MX 95 firmware acknowledges the two flags as the architecture assumes; it stays
    **unconfirmed** ([architecture.md](architecture.md#key-store-rollback-protection)) and needs a configured
    counter split, a fuse write. It belongs to the provisioning station (`oem-key-provisioning`), on a board the
    owner assigns for it, never to the development board (Q4, owner decision 1873, queue item 456), so it is never
    run here.
- **The TrustZone configuration** is under Missing in [architecture.md](architecture.md#missing).
- The counter fuse split is provisioning, the `oem-key-provisioning` row's; nothing here sets it.

# secure-key-handling: the enclave HSM API client

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

`ele_client` is a small key-store client over the EdgeLock enclave's HSM API. It is built from NXP's public
secure-enclave user library at a pinned revision and follows [architecture.md](architecture.md).

This page says how the client behaves and why. The command line, every option and every exit code are in
[cli.md](cli.md). The C functions and types are in [api.md](api.md).

## The calling side

The client runs on the Cortex-A55 Linux side, which calls the HSM API. The policy code reaches the library through a
table of operations. A generate or delete through the shipped library is reported as failed with "NOT
rollback-protected", because the library does not expose the counter acknowledgement
([Fail-closed rule](#fail-closed-rule)).

## The library, pinned

[`secure-key-handling/ele-lib.lock`](../../secure-key-handling/ele-lib.lock) pins NXP's public library
(`NXP/imx-secure-enclave`) by repository, branch, commit and the SHA-256 of `git archive --format=tar` of that commit.
The platform image builds the same revision: the `imx-secure-enclave%.bbappend` in meta-imx, at the commit
[platform-image/manifest.lock](../../platform-image/manifest.lock) names, sets `SRCREV`, and meta-freescale's
`imx-secure-enclave_git.bb` builds it with `PLAT = "ele"`. The cross toolchain is the Arm GNU Toolchain pin of
[secure-world/bsp.lock](../../secure-world/bsp.lock), read by name from that file. [ele-lib-pins.md](ele-lib-pins.md)
describes the check that the lock and those layers agree.

- `make ele-lib-check` parses the lock and the toolchain pin offline. It refuses a short commit, a bad digest, an
  `UNREAD` value, a missing or repeated name, a repository that is not https and a toolchain lock outside the tree. It
  then runs the part of the pin check that needs no layer.
- `make ele-lib` fetches the commit outside the checkout, checks the commit and the archive digest, checks the
  toolchain digest before it unpacks it, and cross-builds the library (`make PLAT=ele libs`) and `ele_client` for
  aarch64. The library's tests and tools are not built. It stops on a mismatch and checks that the output is AArch64.

Vendor documentation is not copied here. The interface is the library's public headers, and RM00284 Rev. 4.5 is cited by
section only.

## The client and its policy

[`secure-key-handling/client/`](../../secure-key-handling/client/ele_client.h) holds the client: generate, sign and
delete a key, store and retrieve data, read a public key, and attest the device. No secret key material crosses its
interface. A key is a numeric identifier.

An update or delete is **rollback-protected** only when the strict-operation flag and the monotonic-counter flag were
both sent and acknowledged for that same operation, with no counter warning and the counter split configured (RM00284
Rev. 4.5 §2.4.2; [architecture.md](architecture.md#key-store-rollback-protection)). For an update that can carry both
flags, which is a key generate:

| Flags sent and acknowledged | No counter warning, split configured | Result |
|---|---|---|
| Both | yes | rollback-protected |
| Both | no | the call fails; state: committed, not rollback-protected |
| Strict only | n/a | the call fails, no key identifier; state: committed, not rollback-protected |
| Monotonic counter only | n/a | the call fails; state: not committed |
| Neither | n/a | the call fails; state: not committed |

**The call fails, and the command exits nonzero, whenever the update is not what was asked for.** The commit state is
still returned and printed, because the operation did run on the device:

- When the counter acknowledgement is missing, a generate returns key identifier 0 and prints no identifier. This is
  always so through the shipped library. The enclave may still hold the key, unnamed, and the key store must be
  reconciled.
- When the counter was acknowledged but the update was refused (a counter warning, or no split), the identifier is
  returned with the failure, so that the key can be reconciled or deleted.
- A delete carries the strict flag only, so it always fails the policy. The key may be gone. Treat it as possibly
  deleted.

## A lost result after the update started is an unknown outcome

The child process that talks to the enclave writes a one-byte marker, `S`, to its parent just before the library call
that changes something: `hsm_generate_key`, `hsm_delete_key`, or `hsm_data_storage` with the store flag. It writes `N`
before a result when no such call was started. The parent tells two cases apart:

- **Before the marker**, any failure is a plain failure: state `not-committed`, exit 1, or 2 for a setup failure.
- **After the marker**, only a complete result with status 0 from a child that exited normally is a known outcome.
  Anything else gives state `outcome-unknown` and exit **3**: a dead child, a nonzero exit, a short or unreadable
  result, or any error code of the library. Nothing is retried. Check the key store or the data storage before a retry.

If the marker cannot be written, the update is not run. Sign, get, pub and attest change nothing, so they never exit 3.

**Every error after the marker is unknown** because the library may report a lost reply as an error after the enclave
applied the update. The error code does not tell the two apart.

**A generate that succeeds with key identifier 0 is unknown too.** A success reply that names no key cannot be
reconciled by identifier, so the child reports it as a failure after the marker, and the command exits 3.

**What a lost, short or malformed reply returns.** Paths are in the pinned tree, relative to `src/common/` unless given
in full. Generate, delete and sign are not in the library's list for its newer error handling
(`sab_msg/sab_process_msg.c:105-157`), so they take the older path:

- Each call starts with `rsp_code` 0x00 (`hsm_api/hsm_key_generate.c:26`, `hsm_api/hsm_delete_key.c:25`,
  `hsm_api/hsm_sign_gen.c:122`) and maps the return of `process_sab_msg`, then `rsp_code`, through
  `sab_rating_to_hsm_err`.
- A lost reply, a driver failure or a wrong length (`src/plat/ele/ele_utils.c:198-209`) returns rating 0x00
  (`sab_msg/sab_process_msg.c:271-278`). That is not the success tag and maps to `HSM_GENERAL_ERROR`
  (`src/plat/ele/include/plat_err_def.h:14`).
- A cancelled wait returns 0xDC (`sab_msg/sab_process_msg.c:280-289`;
  `src/common/include/sab_msg_def.h:199`). A long reply that fails its CRC returns rating 0x00
  (`sab_msg/sab_process_msg.c:292-302`). Both are errors.
- A reply shorter than expected, whose length matches its own header, is accepted (`src/plat/ele/ele_utils.c:202-211`).
  The reply buffer was zeroed first (`sab_msg/sab_process_msg.c:175`), so missing fields read as zero. A one-word reply
  gives status 0, an error. A short reply that carries the success tag returns `HSM_NO_ERROR` with zero fields: the
  client then refuses the signature size, and the counter is never acknowledged.

So no path returns `HSM_NO_ERROR` without a success-tagged word from the device. **Unconfirmed:** the value of the
success tag comes from the kernel driver (`src/plat/ele/ele_os_abs_linux.c:78`). The trace assumes that it is neither
0x00 nor 0xDC.

## Fail-closed rule

A generate or delete through the shipped library is reported as failed with "NOT rollback-protected", because the
library does not expose the counter acknowledgement. This section is the one statement of the rule; other sections link
here.

- Fail closed is the shipped default. It stays until board step B5 can run
  ([board-validation.md](board-validation.md)).
- A bare success code is never taken as the acknowledgement.
- The pinned library is not patched.

**What the pinned library cannot show.** A success-tagged reply that carries a warning rating is mapped to
`HSM_NO_ERROR`: `hsm_api/hsm_utils.c:24-48` only logs the rating, `:223-224` takes that branch, and `:228` returns the
result. The success rating 0x10 is the counter warning (`src/plat/ele/include/plat_err_def.h:289`). No reply field
exposes the acknowledgement, and the library's delete has no counter flag. So `fill_ack` in `ele_hsm_backend.c` never
sets `counter_acked`.

**What that means in production.** Generate and delete never report success through the shipped backend:

- When the library returns `HSM_NO_ERROR`, the operation ran on the device and is reported failed: exit 1, nothing on
  standard output, and a message on standard error that names the commit state and the reason, `the pinned library
  cannot prove the monotonic-counter acknowledgement (fail closed)`. A generate prints no key identifier.
- Any other return code after the started marker, `HSM_KEY_STORE_COUNTER` included, is an unknown outcome: exit 3.

**Sign is unaffected.** It is not a key-store update, so the counter acknowledgement does not gate it.

`test/ele_client_test.sh` checks that the shipped link line names no test double, and that the shipped backend never
claims rollback protection.

## Import is out of scope

The client imports no key. Wrapped-key import belongs to the `oem-key-provisioning` row ([SPEC.md](../SPEC.md)).

## Delete is never rollback-protected

The library's key delete takes the strict-operation flag only: `op_delete_key_args_t` has a key identifier and flags,
and the one flag is `HSM_OP_DEL_KEY_FLAGS_STRICT_OPERATION` (`include/hsm/internal/hsm_delete_key.h:29-34`, `:54`). The
enclave can therefore never acknowledge both flags for a delete. The client sends the strict flag alone. A
delete that the library reports as done is reported as deleted, **not rollback-protected**, with exit 1; any other
result after the delete started is an unknown outcome, exit 3. A deleted key can come back if the key store is
rolled back to an earlier copy. The gap is a question for the vendor, and the client has no second way to delete.

## What is bound

[`ele_hsm_backend.c`](../../secure-key-handling/client/ele_hsm_backend.c) binds the pinned library's HSM API, built
with `PSA_COMPLIANT` as the library's `PLAT=ele` build is. It calls:

- session and key store: `hsm_open_session`, `hsm_open_key_store_service` (flags `LOAD`, `STRICT_OPERATION` and
  `MONOTONIC`, never `CREATE`), `hsm_close_key_store_service`, `hsm_close_session`;
- counter split: `hsm_dev_mono_counter`, in its all-zero read form only;
- key management: `hsm_open_key_management_service`, `hsm_generate_key` (flags `STRICT_OPERATION` and
  `MONOTONIC_COUNTER`, never `PLAINTEXT_KEY`), `hsm_delete_key` (strict only), `hsm_close_key_management_service`;
- signing: `hsm_open_signature_generation_service`, `hsm_generate_signature` (ECDSA P-256 with SHA-256, or P-384 with
  SHA-384), `hsm_close_signature_generation_service`;
- data storage (RM00284 Rev. 4.5 §3.8): `hsm_open_data_storage_service`, `hsm_data_storage` with the store or the
  retrieve flag, `hsm_close_data_storage_service`. The EL2GO flag is never set;
- public key: `hsm_pub_key_recovery` (RM00284 Rev. 4.5 §3.21);
- attestation: `hsm_dev_attest` (RM00284 Rev. 4.5 §3.12).

A generated key is a NIST-curve key pair in key group 0, with persistent lifetime and sign-hash usage. The request
passes identifier 0, so the enclave picks the identifier.

**Data storage holds data, never a key.** A store sends no rollback flag, so stored data is **never
rollback-protected**. A successful `put` prints `stored <id> committed-not-rollback-protected` and exits 0. A retrieve
that reports a length of 0 or over 2048 bytes is refused and the buffer is erased.

**The counter split is read from the device, never taken from the caller.** Without a configured split the enclave
applies no rollback protection, so every generate and delete reads it. Sign, put, get, pub and attest make no read.

- The child calls `hsm_dev_mono_counter` with a zeroed structure right after the session opens and before the key store
  opens. The split counts as configured only when the call returns `HSM_NO_ERROR`, the reply has no warning rating and
  the ELE HSM has at least one fuse word.
- A generate without a configured split stops there: no key store is opened, no key is generated, and the command exits
  1 with `ele_client: failed`, whatever `--split-confirmed` says.
- A delete still runs, and the trace records the split.

**The all-zero request is a read, as far as the public source shows.** The firmware is not public, so its side rests on
the API's own documentation.

- `src/common/hsm_api/hsm_dev_mono_counter.c:15-71`: a nonzero sum with any count at 0 and no `enforce_fuse` is refused
  (`:38-50`), and an all-zero structure passes. The call sends `ROM_DEV_MONO_COUNTER_REQ` (`:52-57`; 0xC9 in
  `src/common/include/sab_msg_def.h:135`), stores the reply rating in `warning` (`:59`), and returns an error for a
  library failure or an error rating (`:60-66`).
- `include/hsm/internal/hsm_dev_mono_counter.h`: the configuration can be issued once per device (`:39`). An all-zero
  request is a read that succeeds on a provisioned device and fails when no configuration exists (`:48-50`). Without a
  configuration, counter operations warn and apply no rollback protection (`:40-41`).
- `src/common/sab_msg/sab_dev_mono_counter.c`: the request holds only the three counts (`:24-26`), and `enforce_fuse` is
  never sent. On a failure status the reply handler leaves the counts at 0 (`:46-47`); otherwise it copies them
  (`:49-51`).
- The library's own test reads the split with the same zero structure (`test/common/test_dev_mono_counter.c:42-55`).

Whether the ROM could ever program fuses on an all-zero request is firmware behaviour and cannot be read here.

## Key parameters

`gen`, `sign` and `pub` require the name of the key parameters: `ecdsa-p256` (ECDSA over SHA-256) or `ecdsa-p384`
(ECDSA over SHA-384). The name sets the key size, the permitted algorithm, the signature scheme and the length of the
result: 64 bytes for P-256 and 96 for P-384, for a signature (`r||s`) and for a public key (X then Y). `sign` and `pub`
need the name the key was generated with. A result of any other length is refused, the buffer is zeroed, nothing is
printed and the command exits 1.

The client also knows `ml-dsa-44`, `ml-dsa-65` and `ml-dsa-87`. No firmware it supports lists them, so it refuses them
with exit 4, before the nonce is read and before any enclave call. An unknown name is a usage error, exit 2.

## The command's inputs

**The nonce** is the access credential of the key store. It is read from a file descriptor and never from the
arguments, where a process listing would show it. **The message** and **the data** are read from descriptors too, up to
the end of the file. An input that is too long is refused, never truncated. A pipe whose writer never closes its end
blocks the command until the writer closes it. The data for `put` is read only after the process memory is locked.

Every number is parsed strictly: decimal, or hex after `0x`, with no sign, no space and no trailing character, and at
most 32 bits. The whole command line is checked before any HSM service opens, so `del 4294967297` is refused, not
truncated to key 1.

**`--split-confirmed`** is the operator's assertion that the counter split is configured. It is required for a generate
and never stands in for the device read.

## Attestation

`attest` opens a session only: no key store, no nonce and no counter read. The client does not check which challenge
size the device expects, and it verifies nothing. The verifier holds the enclave's public key. A signature other than
96 bytes, or a signed region that is empty or over 512 bytes, fails the command with nothing on standard output.

With two paths, each part is written to a new temporary file (mode 0600) beside its target and flushed to disk. Both are
renamed onto their targets only when both are complete.

- **Refused paths.** Exit 2 for two paths that name the same file, or a path that names the other's lock file.
- **One writer per pair.** The command holds an exclusive lock on `<info-out>.lock` until both renames are done. The
  lock file is created with mode 0600 and left in place, and a symbolic link is refused. When the lock file's path is
  too long, or it cannot be opened or locked, the command exits 1 and writes nothing. A writer that uses the same
  `<sig-out>` with another `<info-out>` takes another lock and is not serialized.
- **Failure.** The temporary files are removed and an existing target stays as it was. When the second rename fails, the
  new information file and any earlier signature file are both removed. If the earlier signature file cannot be removed,
  the command says so, and no information file is left beside it.
- **Interruption.** SIGINT, SIGTERM, SIGHUP and SIGQUIT wait until both renames are done. SIGKILL or a power loss
  between the renames can leave a new information file beside an old signature. Such a pair fails verification. A stop
  before the first rename can leave a temporary file (`.<name>.XXXXXX`).

The evidence collector uses this form: `ELE_ATTEST_CMD="<path>/ele_client attest"`
([evidence-bundle.md](../device-lifecycle/evidence-bundle.md)). The size and layout of the signed region on the i.MX 95
are unconfirmed.

## The trace

`--trace-fd <fd>` appends one JSON line per run to a descriptor, after the operation's own report and before the exit.
`scripts/skh-policy-check.py` reads it ([architecture.md](architecture.md#the-policy-check)). A command line that does
not parse writes no line. A refused generate and a setup failure write a line with nothing sent.

| Member | Present on | Value |
|---|---|---|
| `api` | every line | `hsm` |
| `op` | every line | `key_generate`, `key_delete`, `sign`, `data_storage`, `pub_key_recovery` or `attest` |
| `generated_in` | `key_generate` | `enclave` |
| `key_params` | `key_generate` | the name the command asked for |
| `request_flags`, `ack_flags` | `key_generate`, `key_delete` | the flags sent, and those the enclave acknowledged: `strict`, `monotonic` |
| `warnings` | `key_generate`, `key_delete` | `counter` for the counter warning |
| `counter_split` | `key_generate`, `key_delete` | what the device read gave, never the operator's assertion; `false` when the library call failed or its outcome is unknown, whatever the device holds |
| `claimed` | `key_generate`, `key_delete`, a store | `rollback-protected`, `committed-not-rollback-protected`, `not-committed` or `outcome-unknown`; never `rollback-protected` on a store |
| `key_id` | where there is one | a number; a generate that released no key has none |
| `direction`, `data_id` | `data_storage` | `store` or `retrieve`, and a number |
| `exit` | every line | the exit status, 0 to 4 |

The flags and the acknowledgement come from a recorder around the backend (`ele_trace.c`), so the line holds what was
sent and returned. It never holds the nonce, a message, stored data, a signature, a public key, an attestation challenge
or a response.

A descriptor that is not open for writing is refused before any enclave call, with exit 2. A trace that cannot be
written in full at the end turns a success into exit 1. Any other status is kept.

## Nonce handling

The command makes its process non-dumpable and sets `RLIMIT_CORE` to 0. The nonce is held in a memory mapping of its
own, locked with `mlock`. When the lock fails, the command stops before it reads the nonce. A dedicated parser writes
straight into the locked slot, and the slot, the library argument's copy and the text buffer are erased on every path.

**One child per operation.** The library keeps an unwiped copy of the nonce on its stack: `process_sab_msg` declares the
command buffer (`src/common/sab_msg/sab_process_msg.c:170`), the key-store builder copies the nonce into it
(`src/common/sab_msg/sab_key_store.c:32`), the message is sent (`sab_process_msg.c:268`) and the function returns
(`sab_process_msg.c:368`) without a wipe. So each command runs in one forked child: open the session, open the key store
with the nonce, do the operation, close everything, write one fixed-size result and exit. The parent holds no handle and
never calls the library.

- The parent locks its memory and holds the nonce in a page that is zero in the child. The child makes itself
  non-dumpable, locks its own memory and only then tells the parent, which sends the nonce over a pipe and wipes its
  copy. A child that cannot lock its memory gets nothing, and the operation fails closed.
- The parent accepts only a normal exit and exactly one full-size result. For `sign` and `pub` the length must also be
  the key parameters'.
- `attest` runs in the same kind of child, with a session only and no nonce.

**What this covers.** The library's copy exists only in the child, and the kernel zeroes a page before another process
gets it. The nonce is never in a page that can be swapped or dumped. **What it does not cover:** a freed physical page
keeps its bytes until the kernel reuses it, so root or an attacker with physical access to the memory can still see them
in that window. Registers and the driver's buffers are out of reach. The stack scrub that remains is defence in depth
and is not evidence that the library's copy was erased.

## A result that cannot be written

Every command checks its write to standard output. When it fails, the command exits 1. For `gen`, `del` and `put` the
operation has already happened, so standard error names the identifier and the commit state. The command ignores
`SIGPIPE`, so a closed reader takes the same path.

## Tests

`make test` runs `test/ele_client_test.sh` against test doubles. No enclave is involved. The tests of the backend need
the library's headers, from the source `ELE_SRC` names, and are skipped without it. The devcontainer image fetches the
pinned source to `/opt/ele-src` and sets `ELE_SRC` and `REQUIRE_ELE_SRC=1`, so a missing source fails there. On another
host, `make ele-client-test` does both steps.

`scripts/ele-lib-build.sh` compiles `ele_hsm_consts_check.c`, whose static assertions hold the client's flag and return
codes to the library's headers. A mismatch fails the build.

## Reproduce the vendor read

No vendor source is copied into this repository. This command fetches the pinned commit, checks the commit and the
archive digest of `ele-lib.lock`, and leaves the source in `<dir>/src`:

```
scripts/ele-lib-build.sh --work <dir> --src-only
```

`<dir>` must be outside the checkout and must not contain it. It must be new, empty, or left by an earlier run of the
script. Then run the backend tests against it:

```
ELE_SRC=<dir>/src REQUIRE_ELE_SRC=1 bash test/ele_client_test.sh
```

## The library contract the backend relies on

Paths are in the pinned tree, under `src/common/` unless they start with `src/` or `include/`. Line numbers start at 1.
"Source" means that the pinned source shows the behaviour. **Provisional** means that only the board can settle it.

| Behaviour the backend assumes | Where in the pinned source | Status |
|---|---|---|
| `PLAT=ele` builds with `-DPSA_COMPLIANT` | `src/plat/ele/ele.mk:41` | source |
| A success-tagged reply with a warning rating maps to `HSM_NO_ERROR`, and the warning is only logged | `hsm_api/hsm_utils.c:223-224`, `:24-48`; success rating 0x10 is `HSM_KEY_STORE_COUNTER` in `src/plat/ele/include/plat_err_def.h:289` | source |
| `HSM_KEY_STORE_COUNTER` reaches the caller only from an error-tagged reply | `hsm_api/hsm_utils.c:226`, `:54`, `:118`; returned at `:228` | source |
| `HSM_NO_ERROR` acknowledges the strict flag that was sent | no field shows it (next row) | **provisional** |
| No dedicated reply field and no delete flag carries the counter acknowledgement for one operation | `include/hsm/internal/hsm_delete_key.h:29-34`, `:54`; `include/hsm/internal/hsm_key_generate.h:28-31` (the counter flag is a request); `include/common/get_info.h:26` and `sab_msg/sab_get_info.c:57` (`chip_monotonic_counter` is a value of the device, not of a call); `include/hsm/mainpage.h:72` (the exhausted-counter warning comes on the export to the NVM; the text names i.MX8ULP and i.MX93, not i.MX 95) and `sab_msg/sab_storage_export_finish.c:48-54` (the NVM manager handles the export status) | source |
| Generate writes the key identifier into the caller's variable whatever the rating | `sab_msg/sab_key_generate.c:94-95`; the handler runs at `sab_msg/sab_process_msg.c:333`, but not after a send failure, a cancel or a CRC failure (`:271-302`) | source |
| Sign stores the reply's size in `exp_signature_size`, not in `signature_size` | `sab_msg/sab_sign_gen.c:178`; `include/hsm/internal/hsm_sign_gen.h:222` | source |
| The signature is 64 bytes for P-256 and 96 bytes for P-384 | the reply carries a 16-bit size (`sab_msg/include/sab_sign_gen.h:75-82`); the library does not fix it | **provisional** |
| The library keeps an unwiped stack copy of the nonce | `sab_msg/sab_process_msg.c:170, 216, 268, 368`; `sab_msg/sab_key_store.c:32` | source |
| `hsm_pub_key_recovery` takes the open key store, the key identifier and the output buffer with its size | `include/hsm/internal/hsm_key_recovery.h:30-47`, `:58` | source |
| A public key read reports its size in `exp_out_key_size`, not in `out_key_size` | `include/hsm/internal/hsm_key_recovery.h:40`; `sab_msg/sab_key_recovery.c:66` | source |
| The public key is X then Y | not stated | **provisional** |

## The image recipe

`platform-image/recipes-security/secure-key-handling/trusted-imx95-ele-client_1.0.bb` builds `ele_client` from this
repository's sources against the image's own `imx-secure-enclave`. It compiles `ele_hsm_consts_check.c` first, so a
library whose constants differ fails the build. It installs the binary to `${sbindir}` and nothing else: no unit, no
access rule and no storage directory. Its source list is the client link line of `scripts/ele-lib-build.sh`.

The recipe is opt-in. No image recipe names it. A builder takes it with
`CORE_IMAGE_EXTRA_INSTALL += "trusted-imx95-ele-client"`. It stays opt-in while the choice after board step B5 is open
([below](#what-is-left-open)).

The library's header paths in the sysroot and the package of its storage daemon are marked `MISSING` in the recipe.
`test/platform_image_ele_client_test.sh` reads the recipe statically. No build has parsed or built it, so it is
**untested**.

The key-store blobs belong in a directory of their own on `xkms-state`, readable only by the account the library's
storage daemon runs as. That account is `xkmsd`, the only service account that may open the enclave's device node. The daemon is
a unit of its own. No image starts it until the directory and the unit exist.

## What is left open

- **After board step B5:** whether the counter acknowledgement is taken from the reply's raw rating, surfaced by the
  library, or from a vendor answer. Reading `chip_monotonic_counter` before and after an update would be indirect
  evidence only.
- **For the vendor:** how a delete can be rollback-protected.
- **The client has never run on a board.** The key-store identifier, the nonce, the creation of the key store and its
  counter split belong to the `oem-key-provisioning` row. The steps of [board-validation.md](board-validation.md)
  settle the rest:
  - **B1:** that the enclave node exists with the name, owner, group and mode the access rule sets, and the name and
    state of the library's daemon unit.
  - **B2:** that `attest` returns a response of the assumed shape. The client does not print the response version; how
    the operator reads it on the board is open.
  - **B3:** the counter split as the device reports it.
  - **B4:** a signature from a key the enclave holds, and that it verifies off the board. Blocked.
  - **B5:** whether the i.MX 95 firmware acknowledges the two flags as the architecture assumes. **Unconfirmed.** It
    needs a configured counter split, which is a fuse write, so it is never run on the development board.
- **The TrustZone configuration** is under Missing in [architecture.md](architecture.md#missing).

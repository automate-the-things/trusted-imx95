# secure-key-handling: the C interface of the client

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

This page lists the functions, types and constants that the headers in `secure-key-handling/client/` declare. [client.md](client.md) says why the client behaves as it does, and [cli.md](cli.md) describes the program built from it.

The client is not packaged as a library. `scripts/ele-lib-build.sh` compiles the sources into one program, `ele_client`, and the opt-in image recipe installs only that program. There is no shared library, no installed header and no stable ABI. To use the interface, compile the sources into your own program.

| Header | Content | Needs the vendor library |
|---|---|---|
| `ele_client.h` | The policy: key and data operations over a table of calls | no |
| `ele_hsm_backend.h` | The table that calls the enclave library, and attestation | yes, to compile and link `ele_hsm_backend.c` |
| `ele_trace.h` | The recorder and writer of the trace line | no |
| `ele_cli_args.h` | Command-line parsing and the reading of the nonce and the message | no |
| `ele_secure.h` | `ele_secure_zero` | no |

No function takes or returns a private or symmetric key. A key is a 32-bit identifier.

## Call order

1. `ele_nonce_slot_new` and `ele_nonce_slot_read`, or `ele_cli_open_nonce`, which also locks the process memory.
2. `ele_hsm_open` with the key-store identifier and a pointer to the nonce.
3. `ele_client_init` with `&ele_hsm_ops` and the context. To record a trace, first call `ele_trace_wrap`, then pass `&ele_trace_ops` and the recorder.
4. **One** operation. The operation spends the nonce, so a second operation on the same context fails. Open again for the next one.
5. `ele_hsm_close`, then `ele_nonce_slot_free`.

`ele_hsm_attest` needs none of these steps.

The interface keeps no lock of its own. Use one context from one thread.

## `ele_client.h`: the policy

### Constants

| Name | Value | Meaning |
|---|---|---|
| `ELE_REQ_STRICT_OPERATION` | `0x1` | Request flag: strict operation |
| `ELE_REQ_MONOTONIC_COUNTER` | `0x2` | Request flag: monotonic counter |
| `ELE_OP_UNKNOWN` | `-2` | A table call returns it when an update may have run and its result is lost or is an error |
| `ELE_OP_UNSUPPORTED` | `-3` | The key parameters are known by name, but no supported firmware lists them. Nothing was sent |
| `ELE_DATA_MAX` | `2048` | Largest stored data object, in bytes |
| `ELE_PUB_MAX` | `96` | Largest public key, in bytes |

### Types

`struct ele_ack`: what the enclave reported for one update.

| Member | Type | Meaning |
|---|---|---|
| `strict_acked` | `bool` | The strict-operation flag counts as acknowledged. The shipped backend infers it: true when the flag was sent and the library returned success. The library gives no separate answer for the flag |
| `counter_acked` | `bool` | The monotonic-counter flag was acknowledged |
| `counter_warning` | `bool` | The enclave gave a counter warning. The shipped backend never sets it to true: a warning that the library returns as an error gives `ELE_OUTCOME_UNKNOWN`, and one that it returns as success is not visible |
| `split_configured` | `bool` | The counter split is configured |

`enum ele_commit`: the outcome of an update.

| Value | `ele_commit_name` | Meaning |
|---|---|---|
| `ELE_NOT_COMMITTED` (0) | `not-committed` | On a generate or a delete, the strict-operation flag was not sent or not acknowledged. On any update, the call was refused or failed before the update started |
| `ELE_COMMITTED_UNPROTECTED` | `committed-not-rollback-protected` | Committed, but an old key-store state may be replayable |
| `ELE_ROLLBACK_PROTECTED` | `rollback-protected` | Both flags were sent and acknowledged, there was no counter warning, and the split is configured |
| `ELE_OUTCOME_UNKNOWN` | `outcome-unknown` | The update started, and its result is lost or is an error, whatever the error code. The update may have run. Check the key store before any retry |

`enum ele_key_alg`: `ELE_KEY_ECDSA_P256`, `ELE_KEY_ECDSA_P384`.

`struct ele_key_params`: one entry of the table of key parameters.

| Member | Type | Meaning |
|---|---|---|
| `name` | `const char *` | The request name |
| `alg` | `enum ele_key_alg` | The algorithm. No meaning when `listed` is false |
| `bits` | `uint32_t` | Key size in bits. 0 when `listed` is false |
| `sig_len` | `size_t` | Length of the raw `r‖s` signature in bytes. 0 when `listed` is false |
| `listed` | `bool` | True when a supported firmware lists the parameters |

| Name | `bits` | `sig_len` | `listed` |
|---|---|---|---|
| `ecdsa-p256` | 256 | 64 | true |
| `ecdsa-p384` | 384 | 96 | true |
| `ml-dsa-44`, `ml-dsa-65`, `ml-dsa-87` | 0 | 0 | false |

`struct ele_ops`: the table of calls to the library. Each call returns 0 or a negative error, and takes the caller's context as its first argument.

| Member | Operation |
|---|---|
| `generate(ctx, kp, flags, key_id, ack)` | Generate a key |
| `sign(ctx, kp, key_id, msg, msg_len, sig, sig_len)` | Sign a message |
| `del(ctx, flags, key_id, ack)` | Delete a key |
| `data_store(ctx, flags, data_id, data, len, ack)` | Store data |
| `data_retrieve(ctx, data_id, out, out_len)` | Read stored data |
| `pubkey(ctx, kp, key_id, out, out_len)` | Read the public key of a key |

A table may leave a member null. The function that needs it then returns -1.

`struct ele_client`: `ops` (the table), `ctx` (its context) and `flags` (the request flags of an update).

### Functions

```c
enum ele_commit ele_classify(uint32_t flags_sent, const struct ele_ack *ack);
const char *ele_commit_name(enum ele_commit c);
const struct ele_key_params *ele_key_params_find(const char *name);
void ele_client_init(struct ele_client *c, const struct ele_ops *ops, void *ctx);
int ele_generate_key(struct ele_client *c, const struct ele_key_params *kp,
                     uint32_t *key_id, enum ele_commit *state);
int ele_sign(struct ele_client *c, const struct ele_key_params *kp, uint32_t key_id,
             const uint8_t *msg, size_t msg_len, uint8_t *sig, size_t *sig_len);
int ele_delete_key(struct ele_client *c, uint32_t key_id, enum ele_commit *state);
int ele_store_data(struct ele_client *c, uint32_t data_id,
                   const uint8_t *data, size_t len, enum ele_commit *state);
int ele_retrieve_data(struct ele_client *c, uint32_t data_id, uint8_t *out, size_t *out_len);
size_t ele_pub_len(const struct ele_key_params *kp);
int ele_public_key(struct ele_client *c, const struct ele_key_params *kp, uint32_t key_id,
                   uint8_t *out, size_t *out_len);
```

| Function | Behaviour |
|---|---|
| `ele_classify` | Applies the rollback rule to the flags sent and the acknowledgement. No side effect. A null `ack` gives `ELE_NOT_COMMITTED` |
| `ele_commit_name` | The name in the table above, or `unknown` for another value |
| `ele_key_params_find` | The entry for a name, an unlisted one included. `NULL` for a null or unknown name |
| `ele_client_init` | Fills the client and sets both request flags |
| `ele_generate_key` | 0 only when the outcome is `ELE_ROLLBACK_PROTECTED`. -1 on failure, `ELE_OP_UNSUPPORTED` for unlisted parameters. `*state` and `*key_id` are reset before the call. After a failure `*key_id` is nonzero only when the counter flag was acknowledged and the update was still refused |
| `ele_sign` | 0 with the signature and its length. -1 on failure, `ELE_OP_UNSUPPORTED` for unlisted parameters. `*sig_len` is the capacity on entry |
| `ele_delete_key` | Sends the strict-operation flag only. 0 only when the counter flag was acknowledged with no warning and a configured split. The enclave library has no counter flag on a delete, so with the shipped backend this function always fails. `*state` tells whether the key may be gone |
| `ele_store_data` | Stores 1 to `ELE_DATA_MAX` bytes. 0 with `ELE_COMMITTED_UNPROTECTED`: stored data is never rollback-protected. -1 otherwise |
| `ele_retrieve_data` | `*out_len` is the capacity on entry, 1 to `ELE_DATA_MAX`, and must be the real size of `out`. 0 with the length. On failure -1, `*out_len` is 0 and `out` is zeroed |
| `ele_pub_len` | 64 for `ecdsa-p256`, 96 for `ecdsa-p384`, 0 for null or unlisted parameters |
| `ele_public_key` | 0 with X then Y, no prefix byte. The capacity must be at least `ele_pub_len(kp)`. On failure -1, or `ELE_OP_UNSUPPORTED` for unlisted parameters, with `*out_len` 0 and `out` zeroed |

`ele_generate_key`, `ele_delete_key` and `ele_store_data` return -1 with `ELE_OUTCOME_UNKNOWN` when the table call returns `ELE_OP_UNKNOWN`. Never retry such a call before the key store has been checked.

No generate succeeds with the shipped backend, because the enclave library does not show whether the counter flag was acknowledged ([client.md](client.md), "Fail-closed rule").

## `ele_hsm_backend.h`: the enclave

| Constant | Value | Meaning |
|---|---|---|
| `ELE_HSM_OPEN_NOLOCK` | `-2` | `ele_hsm_open` could not lock the process memory |
| `ELE_ATTEST_CHALLENGE_V1` | `4` | Challenge length on attestation version 1, in bytes |
| `ELE_ATTEST_CHALLENGE_V2` | `16` | Challenge length on versions 2 and 3, in bytes. The i.MX 95 takes this one |
| `ELE_ATTEST_INFO_MAX` | `512` | Largest information buffer, in bytes |
| `ELE_ATTEST_SIG_LEN` | `96` | Length of the attestation signature, in bytes |

`struct ele_hsm_ctx`: the context of one operation.

| Member | Type | Meaning |
|---|---|---|
| `store_id` | `uint32_t` | Key-store identifier |
| `nonce` | `uint32_t *` | The caller's nonce. The operation erases it |
| `open` | `bool` | True until the one operation runs |
| `operator_split_asserted` | `bool` | Records `--split-confirmed`. It has no effect on the backend, which reads the counter split from the device |

`struct ele_attest_resp`: `info_len` and `sig_len` (`uint16_t`), `info[ELE_ATTEST_INFO_MAX]` and `sig[ELE_ATTEST_SIG_LEN]`.

```c
extern const struct ele_ops ele_hsm_ops;
int ele_hsm_open(struct ele_hsm_ctx *ctx, uint32_t key_store_id, uint32_t *nonce);
void ele_hsm_close(struct ele_hsm_ctx *ctx);
int ele_hsm_attest(const uint8_t *challenge, size_t challenge_len, struct ele_attest_resp *out);
```

| Function | Behaviour |
|---|---|
| `ele_hsm_open` | Locks the process memory and records the store and the nonce. It calls nothing in the enclave library. 0, -1 for a null nonce, or `ELE_HSM_OPEN_NOLOCK` with the nonce erased |
| `ele_hsm_close` | Erases a nonce that no operation used and clears the context |
| `ele_hsm_attest` | One attestation. 0, or -1 with `*out` all zero. The challenge is 4 or 16 bytes. It opens no key store, reads no nonce and verifies nothing |

`ele_hsm_ops` runs each operation in a forked child process, which opens, uses and closes the session. The key store is loaded, never created.

## `ele_trace.h`: the trace

`struct ele_trace_rec`: the recorder. `inner` and `inner_ctx` are the wrapped table and its context. `flags_sent` and `ack` hold what the last update sent and what it returned. `ack` is all false when the call failed, and always for a data store.

`enum ele_trace_op`: `ELE_TRACE_GENERATE`, `ELE_TRACE_DELETE`, `ELE_TRACE_SIGN`, `ELE_TRACE_ATTEST`, `ELE_TRACE_DATA_PUT`, `ELE_TRACE_DATA_GET`, `ELE_TRACE_PUB_KEY`.

`struct ele_trace_line`: the input of one line.

| Member | Type | Meaning |
|---|---|---|
| `op` | `enum ele_trace_op` | The operation |
| `rec` | `const struct ele_trace_rec *` | Generate and delete: the recorder. Null means nothing was sent |
| `key_params` | `const char *` | Generate only: the request name. Null leaves the field out |
| `has_key_id`, `key_id` | `bool`, `uint32_t` | The key identifier, or the data identifier on data storage |
| `claimed` | `const char *` | The commit state. Required on generate, delete and data store; null on every other operation |
| `exit_code` | `int` | The exit status |

```c
extern const struct ele_ops ele_trace_ops;
void ele_trace_wrap(struct ele_trace_rec *t, const struct ele_ops *inner, void *inner_ctx);
int ele_trace_format(char *buf, size_t size, const struct ele_trace_line *l);
int ele_trace_write(int fd, const struct ele_trace_line *l);
```

| Function | Behaviour |
|---|---|
| `ele_trace_wrap` | Points the recorder at a table and clears what it recorded |
| `ele_trace_format` | Writes the line, newline included, to `buf`. Returns its length, or -1 when it does not fit or a field is not valid. A data store claimed `rollback-protected` is not valid |
| `ele_trace_write` | Formats the line in a 512-byte buffer and writes it to `fd`. 0, or -1 when it was not written in full |

[client.md](client.md), "The trace", describes the fields of the line.

## `ele_cli_args.h`: arguments and credentials

| Constant | Value | Meaning |
|---|---|---|
| `ELE_MSG_MAX` | `65536` | Largest message to sign, in bytes |
| `ELE_CLI_NONCE_BAD` | `-1` | The nonce could not be read or is malformed |
| `ELE_CLI_NONCE_NOLOCK` | `-2` | The process could not be made non-dumpable, its memory could not be locked, the slot could not be made, or `out` is null. Nothing was read |

`enum ele_cli_op`: `ELE_CLI_GEN`, `ELE_CLI_SIGN`, `ELE_CLI_DEL`, `ELE_CLI_ATTEST`, `ELE_CLI_PUT`, `ELE_CLI_GET`, `ELE_CLI_PUB`.

`struct ele_cli_cmd`: the parsed command line.

| Member | Type | Set for |
|---|---|---|
| `split_confirmed` | `bool` | `gen`, `sign`, `del` |
| `raw` | `bool` | `sign`, `get`, `pub`, `attest` |
| `store_id`, `nonce_fd` | `uint32_t`, `int` | Every command except `attest`, where `nonce_fd` is -1 |
| `op` | `enum ele_cli_op` | Every command |
| `params` | `const struct ele_key_params *` | `gen`, `sign`, `pub`; otherwise null |
| `key_id` | `uint32_t` | `sign`, `del`, `pub` |
| `data_id` | `uint32_t` | `put`, `get` |
| `msg_fd` | `int` | `sign` (message), `put` (data); otherwise -1 |
| `challenge`, `challenge_len` | `uint8_t[16]`, `size_t` | `attest` |
| `info_out`, `sig_out` | `const char *` | `attest` with two output paths; otherwise null |
| `trace_fd` | `int` | Every command; -1 without `--trace-fd` |

`struct ele_nonce_slot`: the text of the nonce (`text`, `char[18]`) and its value (`value`, `uint32_t`), in locked memory of its own. Pass `&slot->value` to `ele_hsm_open`.

```c
int ele_parse_u32(const char *s, uint32_t *out);
int ele_cli_parse(int argc, char **argv, struct ele_cli_cmd *cmd);
int ele_cli_read_msg(int fd, uint8_t *buf, size_t cap, size_t *len);
struct ele_nonce_slot *ele_nonce_slot_new(void);
void ele_nonce_slot_free(struct ele_nonce_slot *s);
int ele_nonce_slot_read(int fd, struct ele_nonce_slot *s);
int ele_nonce_parse(const char *text, uint32_t *acc);
int ele_cli_open_nonce(int fd, struct ele_nonce_slot **out);
int ele_harden_process(void);
```

| Function | Behaviour |
|---|---|
| `ele_parse_u32` | Decimal digits, or `0x` or `0X` and hexadecimal digits, at most 32 bits. No sign, space or other character. 0 or -1 |
| `ele_cli_parse` | Checks the whole command line. Opens nothing. 0 or -1 |
| `ele_cli_read_msg` | Reads `fd` to its end. A terminal, a read error or more than `cap` bytes gives -1. An empty message is accepted |
| `ele_nonce_slot_new` | A locked slot, or null when the memory cannot be locked |
| `ele_nonce_slot_free` | Erases the slot, then unlocks and releases it |
| `ele_nonce_slot_read` | Reads one line of 1 to 16 characters, ended by a newline or the end of the file, and parses it. Refuses a terminal. Erases the text on every path. 0 or -1 |
| `ele_nonce_parse` | The rules of `ele_parse_u32`, with the running value kept only in `*acc`. `*acc` is 0 after a refusal |
| `ele_cli_open_nonce` | Makes the process non-dumpable, locks its memory, creates the slot, and only then reads the nonce. 0, `ELE_CLI_NONCE_BAD` or `ELE_CLI_NONCE_NOLOCK` |
| `ele_harden_process` | Makes the process non-dumpable and sets the core-file limit to 0. 0 or -1 |

## `ele_secure.h`

`ele_secure_zero(void *p, size_t n)` writes zero to `n` bytes in a way the compiler does not remove.

## Test build

`-DELE_TEST` adds hooks for the host tests: `ele_hsm_wipe_hook`, `ele_hsm_result_len_override`, `ele_hsm_event_hook`, `ele_hsm_lockall_override`, `ele_hsm_scrub_hook`, `ele_cli_lockall_override`, `ele_cli_read_hook` and the counter `ele_parse_u32_calls`. The shipped program is built without it and has none of them.

# IMA measurement-list record layout

> **Status: REFERENCE** · Scope: the measurement-list code of the pinned linux-imx kernel, not trusted-imx95 code · Last verified: 2026-12-23
> Conflicts with this document are defects. Fix them here first.

This page records the measurement-list layout that `scripts/ima-log-check.py`
parses, checked against the pinned kernel: linux-imx
6e694eda40aabd6671fca82b5416dbd76beeebb9 (tag lf-6.18.37-2.1.0, the
`kernel_commit` of `platform-image/manifest.lock`). Every citation is a file
under `security/integrity/ima/` in that tree, with 1-based line numbers.

## Which file and which bank

- `binary_runtime_measurements` is a symlink to
  `binary_runtime_measurements_sha1` (`ima_fs.c:525-526`). Each further
  bank has its own `binary_runtime_measurements_<algo>` file
  (`ima_fs.c:420-424`); the file's inode selects the bank
  (`ima_fs.c:138-144`). The checker's default bank for a binary list is
  therefore `sha1`, and `--bank` names another file's bank.
- The ASCII files follow the same rule (`ima_fs.c:235-241`).

## Binary record (`ima_measurements_show`, `ima_fs.c:127-196`)

| # | Field | Size | Source |
|---|---|---|---|
| 1 | PCR index | u32 | `ima_fs.c:159-160` |
| 2 | template digest | digest size of the file's bank | `ima_fs.c:163` |
| 3 | template name length | u32 | `ima_fs.c:166-168` |
| 4 | template name | name length, no NUL | `ima_fs.c:171` |
| 5 | template data length | u32, absent for the legacy `ima` template only | `ima_fs.c:174-181` |
| 6 | template data | each field as u32 length + bytes | `ima_fs.c:183-194`, `ima_template_lib.c:142-161` |

The u32 values are in CPU order, or little-endian when the kernel boots with
`ima_canonical_fmt` (`ima_fs.c:29`, and the `cpu_to_le32` at each field
above). On arm64 both are little-endian, which is what the checker reads.
The template name is the descriptor's name, or its format string when the
name is empty (`ima_fs.c:151-152`).

## Template data fields

The built-in templates (`ima_template.c:19-30`) the checker accepts:

| Template | Fields |
|---|---|
| `ima-ng` | `d-ng`, `n-ng` (`ima_template.c:21`) |
| `ima-sig` | `d-ng`, `n-ng`, `sig` (`ima_template.c:22`) |

Each field in a binary record is a u32 length followed by that many bytes
(`ima_template_lib.c:150-160`); a zero length writes the length only.

- `d-ng`: `<algo>` + `:` + NUL + the file digest
  (`ima_template_lib.c:289-339`, the prefix at `:317`), `<algo>` being the
  kernel's `hash_algo_name` of the file hash (`ima_template_lib.c:408-425`).
  A violation has no digest: the field keeps the prefix and holds zeros of
  the algorithm's digest size (`ima_template_lib.c:331-335`).
- `n-ng`: the path with every space written as `_`, plus a terminating NUL
  counted in the length (`ima_template_lib.c:45-77`: the NUL at `:53`, the
  `_` at `:71`).
- `sig`: the raw `security.ima` signature bytes. When the file has none, the
  field takes the portable EVM signature from `security.evm`, or stays empty
  when there is none either (`ima_template_lib.c:552-564`, `:611-634`).

## Template digest and the PCR 10 replay

- The template digest is the bank's hash over, for each field, the u32
  length followed by the field bytes (`ima_crypto.c:578-620`, the length at
  `:597`): the same bytes as field 6 of the binary record. The checker
  hashes field 6.
- A violation is stored with no template hash computed
  (`ima_api.c:111`), so its list digest is zeros, and PCR 10 is extended
  with all-`0xff` instead (`ima_queue.c:206-207`, `:286`). The checker's
  replay does the same.

## ASCII record (`ima_ascii_measurements_show`, `ima_fs.c:226-271`)

`%2d` PCR, a space, the template digest in hex, a space and the template
name; then, per field, a space and the field, an empty field writing only
the space (`ima_fs.c:262-267`). `d-ng` prints `<algo>:` and the digest in
hex, `n-ng` the path and `sig` hex (`ima_template_lib.c:79-140`). An
`ima-sig` entry with no signature therefore ends in a space, and the
checker takes the signature as what follows the last space (a path holds
no space).

## Result

The binary and ASCII framing of `ima-ng` and `ima-sig` at the pinned
revision is what `scripts/ima-log-check.py` parses.
`test/ima_log_check_test.sh` carries a violation entry built as the kernel
writes it (zero template digest, zero `d-ng` digest, `0xff` extend).

## Not covered

- `ima-ngv2` and `ima-sigv2` (`ima_template.c:23-24`) use the `d-ngv2`
  field, `<type>:<algo>:` + NUL + digest with `<type>` `ima` or `verity`
  (`ima_template_lib.c:431-451`). The kernel fragment selects `ima-ng`
  (`CONFIG_IMA_NG_TEMPLATE`), so the checker refuses these templates; a
  policy `template=` rule naming them makes the list fail to parse.
- `ima-buf`, `ima-modsig`, `evm-sig` and the legacy `ima` template are
  refused the same way.
- Anchoring PCR 10 and the board run are outside this page.

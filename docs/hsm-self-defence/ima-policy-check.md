# Offline IMA policy check

`scripts/ima-policy-check.py` (issue #346) reads the image's IMA policy,
`platform-image/recipes-security/ima/files/ima-policy`, and the kernel config
fragment, `platform-image/recipes-kernel/linux/files/ima.cfg`. It checks every
rule against the rule grammar of the pinned kernel. It changes neither file,
loads nothing into a kernel and needs no board.

## What it proves and what it does not

It proves:

- Every rule starts with an action the kernel knows.
- Every keyword, `func=` and `mask=` value, and every value form it checks, is
  one the kernel's parser takes.
- No option is given twice where the parser refuses that.
- No option is one that `ima_validate_rule` refuses with the rule's action or `func=`.
- The config symbols that an option needs are not turned off in the fragment.

It does not prove:

- That an LSM label (`obj_*=`, `subj_*=`) names a label the running LSM knows.
- That a `template=` name or `appraise_algos=` list is valid. Both are listed
  under "Unsettled grammar entries" below.
- That the policy measures what `ima.md` says it measures, or that the
  `fsuuid=` matches the root file system. `test/platform_image_ftpm_test.sh`
  checks that UUID against the wks file.
- Anything about the kernel's built-in or architecture policy, or about the
  config symbols that the fragment leaves unset. The kernel's defaults decide
  those; the check reports them as INFO.

## Sources

Kernel: linux-imx tag `lf-6.18.37-2.1.0`, commit
`6e694eda40aabd6671fca82b5416dbd76beeebb9`.

- `security/integrity/ima/ima_policy.c`:
  - `ima_check_policy`: 1021-1026.
  - `enum policy_opt`: 1064-1081.
  - `ima_lsm_rule_init`: 1132-1162.
  - `ima_log_string_op`: 1164-1191.
  - `ima_validate_rule`: 1244-1379.
  - `ima_parse_rule`: 1409-1915.
  - `ima_parse_add_rule`: 1924-1960.
  - `ima_delete_rules`: 1969-1978.
- `security/integrity/ima/ima_fs.c`:
  - `ima_read_policy`: 292-330.
  - `ima_write_policy`: 332-375.
  - `ima_open_policy`: 438-454.
  - `ima_release_policy`: 463-495.
- `security/integrity/ima/ima.h`: `measured_pcrs` at 192, the width the `INVALID_PCR` macro bounds `pcr=` by; the `ima_filter_rule_init` stub at 559-563.
- `security/integrity/ima/Kconfig`:
  - IMA: 4-31.
  - IMA_MEASURE_PCR_IDX: 47-54.
  - IMA_LSM_RULES: 56-61.
  - IMA_WRITE_POLICY: 125-133.
  - IMA_READ_POLICY: 135-142.
  - IMA_APPRAISE: 144-156.
  - IMA_APPRAISE_MODSIG: 233-244.
  - IMA_MEASURE_ASYMMETRIC_KEYS: 300-303.
- `Documentation/ABI/testing/ima_policy`: the rule grammar at 20-79 and the default policy at 80-112.
- `lib/uuid.c`: 88-121. `lib/kstrtox.c`: 25-40, 131-137 and 258-271. `lib/parser.c`: 34-99.

systemd: v259, commit `9ca433482f2281d71718718705ca8cd3bf562ad6`.

- `src/core/ima-setup.c`, `ima_setup`, 20-89: systemd writes the path
  `/etc/ima/ima-policy` to `/sys/kernel/security/ima/policy`. If that write
  fails, it writes the file again line by line and skips empty lines. A failed
  line write is an error.
- `src/core/main.c`, `initialize_security`, 2914-2961: that error becomes
  "Failed to load IMA policy".
- `src/core/main.c`, `main`, 3032-3493: PID 1 then goes to its failure path
  (emergency status, then freeze or reboot) and does not continue the boot.

### What a rejected rule does at boot

1. The kernel stops at the first bad line. When the file is closed, it deletes
   the rules it had taken (`ima_release_policy`, `ima_delete_rules`).
2. systemd's line-by-line retry hits the same line, and the kernel deletes the
   rules again on close.
3. PID 1 does not continue the boot.
4. The custom policy is never active. Because the failed load never reaches
   the step that drops write permission, `/sys/kernel/security/ima/policy`
   stays writable.

An empty policy fails the same way: `ima_check_policy` refuses a load with no rules.

## Checks

Each output line is `PASS|FAIL|INFO <check> <line>: <detail>`. The last line is
`SUMMARY ima-policy-check: PASS|FAIL`. Exit 0 on pass, 1 on any FAIL, and 2 on
a usage error or a file it cannot read.

| Check | Rule |
|---|---|
| `action` | Each rule has exactly one action from `measure`, `dont_measure`, `appraise`, `dont_appraise`, `audit`, `hash` or `dont_hash`. An unknown first word, a second action and a rule with no action each FAIL. |
| `option` | The keyword is one the parser knows. The value is checked by kind: `func=` and `mask=` come from the parser's lists, and `mask=` may carry `^`. `fsuuid=` is 8-4-4-4-12 hex digits. `uid`/`euid`/`gid`/`egid`/`fowner`/`fgroup` with `=`, `<` or `>` take decimal 0 to 4294967294. `fsmagic=` is hex as `kstrtoul` reads it. `pcr=` is a decimal PCR index from 0 to 63: `kstrtoint` base 10, then `INVALID_PCR` in `ima.h` refuses a negative index and one not below the bit width of `measured_pcrs`, an `unsigned long` (64 bits on arm64). `digest_type=` is `verity`, and `appraise_type=` is `imasig`, `sigv3` or `imasig\|modsig`, in the order the parser needs. An unknown keyword or value FAILs, naming it. |
| `duplicate` | An option given twice FAILs where the parser refuses that. `uid` and `euid` share one slot, and `gid` and `egid` another. `fsname=`, `pcr=`, `digest_type=`, `appraise_type=` and `appraise_flag=` may repeat. |
| `action-option` | The rule's options against its action and `func=`, as `ima_validate_rule` checks them. `pcr=` goes with `measure` only. `appraise_type=` and `appraise_algos=` go with `appraise` only. Each `func=` group has its own allowed set. `KEXEC_CMDLINE`, `KEY_CHECK` and `CRITICAL_DATA` go with `measure`/`dont_measure` only. `SETXATTR_CHECK` goes with `appraise` and needs `appraise_algos=`. `template=` goes after `measure` only. |
| `kconfig` | `func=KEY_CHECK` and `keyrings=` need IMA_MEASURE_ASYMMETRIC_KEYS. `imasig\|modsig` needs IMA_APPRAISE_MODSIG, which depends on IMA_APPRAISE. LSM options need IMA_LSM_RULES. The check FAILs when the fragment turns a symbol (or one it depends on) off, and gives INFO when the fragment leaves it unset. CONFIG_IMA off FAILs. |
| `rules` | A policy with no rules FAILs. |
| `summary` | INFO, one line per rule in canonical form: the action, then the options in file order, single-spaced. |

The check splits lines the way the kernel does. It takes one rule per `\n`
line, skips leading blanks and `#` lines, splits tokens on space and tab only,
and stops at a token that starts with `#`.

## Unsettled grammar entries

The check leaves these out, or reports them as INFO, because step 1 could not settle them:

- **The `policy_tokens` table initializer** (ima_policy.c, about 1083-1129) could
  not be read with the lane's tools. The keyword spellings come from the ABI
  grammar (20-79) and from the audit keys `ima_parse_rule` logs. The `<` and `>`
  forms come from `enum policy_opt` and `ima_log_string_op`.
- **`template=` names.** The built-in template table in `ima_template.c` was
  not read. Any name gives INFO.
- **`appraise_algos=` values.** The hash-algorithm list was not read. Any value gives INFO.
- **LSM labels.** Whether the running LSM knows the label is not checked
  offline. The value gives INFO.
- **A last line with no trailing newline.** It is unsettled whether
  `ima_read_policy` takes such a line or leaves it as remaining bytes. The
  check treats it as a rule.

## How to run

```
python3 scripts/ima-policy-check.py                     # the repository's policy and ima.cfg
python3 scripts/ima-policy-check.py --policy FILE --kconfig FILE
python3 scripts/ima-policy-check.py --root DIR          # another checkout
bash test/ima_policy_check_test.sh
```

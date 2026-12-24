# Offline IMA policy check

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-23
> Conflicts with this document are defects. Fix them here first.

`scripts/ima-policy-check.py` reads the image's IMA policy,
`platform-image/recipes-security/ima/files/ima-policy`, and the kernel config
fragment, `platform-image/recipes-kernel/linux/files/ima.cfg`. It checks every
rule against the rule grammar of the pinned kernel. It changes neither file,
loads nothing into a kernel and needs no board.

## What it proves and what it does not

It proves:

- Every rule has exactly one action, and the kernel knows it.
- Every keyword, `func=` and `mask=` value, and every value form it checks, is
  one the kernel's parser takes.
- No option is given twice where the parser refuses that.
- No option is one that `ima_validate_rule` refuses with the rule's action or `func=`.
- The config symbols that an option needs are not off once Kconfig applies the
  fragment, its defaults and its dependencies (see the `kconfig` row).
- No rule carries `appraise_flag=`, which the kernel ignores (see below).

It does not prove:

- That an LSM label (`obj_*=`, `subj_*=`) names a label the running LSM knows.
  On the first policy written, the kernel refuses a rule whose label the LSM
  does not know (`ima_lsm_rule_init`). The check gives INFO.
- That the running kernel has each `appraise_algos=` algorithm built in
  (`crypto_has_alg`). The check gives INFO for that.
- That a `template=` format set at boot with `ima_template_fmt=` is known. The
  check takes only the built-in template names and formats; the repository
  sets no such boot parameter.
- That the policy measures what `ima.md` says it measures, or that the
  `fsuuid=` matches the root file system. `test/platform_image_ftpm_test.sh`
  checks that UUID against the wks file.
- Anything about the kernel's built-in or architecture policy.
- The value of a symbol outside the IMA Kconfig (AUDIT, the LSMs,
  ASYMMETRIC_PUBLIC_KEY_SUBTYPE, INTEGRITY_ASYMMETRIC_KEYS) that the fragment
  leaves unset. The base config decides it; the check gives INFO.

## Sources

Kernel: linux-imx tag `lf-6.18.37-2.1.0`, commit
`6e694eda40aabd6671fca82b5416dbd76beeebb9`.

- `security/integrity/ima/ima_policy.c`: `ima_check_policy`,
  `enum policy_opt`, the `policy_tokens` table, `ima_lsm_rule_init`,
  `ima_log_string_op`, `ima_alloc_rule_opt_list`, `ima_parse_appraise_algos`,
  `ima_validate_rule`, `ima_parse_rule`, `ima_parse_add_rule`,
  `ima_delete_rules`, and the `INVALID_PCR` macro.
- `security/integrity/ima/ima_fs.c`: `ima_read_policy`, `ima_write_policy`,
  `ima_open_policy`, `ima_release_policy`.
- `security/integrity/ima/ima.h`: `measured_pcrs` in `struct ima_iint_cache`,
  the width that `INVALID_PCR` bounds `pcr=` by; the `ima_filter_rule_init` stub.
- `security/integrity/ima/ima_template.c`: `builtin_templates`,
  `lookup_template_desc`, `ima_template_setup`.
- `lib/crypto/hash_info.c`: `hash_algo_name`.
- `security/integrity/ima/Kconfig`: IMA, IMA_MEASURE_PCR_IDX, IMA_LSM_RULES,
  IMA_WRITE_POLICY, IMA_READ_POLICY, IMA_APPRAISE, IMA_APPRAISE_MODSIG,
  IMA_MEASURE_ASYMMETRIC_KEYS.
- `Documentation/ABI/testing/ima_policy`: the rule grammar and the default policy.
- `lib/uuid.c`: `uuid_is_valid`, `__uuid_parse`. `lib/kstrtox.c`:
  `_parse_integer_fixup_radix`, `kstrtoull`, `kstrtoint`. `lib/parser.c`:
  `match_one`, `match_token`.

systemd: v259.5, commit `b3d8fc43e9cb531d958c17ef2cd93b374bc14e8a`.

- `src/core/ima-setup.c`, `ima_setup`: systemd writes the path
  `/etc/ima/ima-policy` to `/sys/kernel/security/ima/policy`. If that write
  fails, it writes the file again line by line and skips empty lines. A failed
  line write is an error.
- `src/core/main.c`, `initialize_security`: that error becomes
  "Failed to load IMA policy".
- `src/core/main.c`, `main`: PID 1 then goes to its failure path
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

### What a policy with no rules does at boot

This failure is silent. `ima_check_policy` refuses a load with no rules, but
only when the file is closed, after systemd has logged that the policy loaded.
The boot goes on without a policy and IMA measures no file. The `rules` check
below is what catches it.

### `appraise_flag=` is refused on purpose

At the pinned kernel, `ima_parse_rule` only logs `appraise_flag=`
(`Opt_appraise_flag`) and sets no flag; the ABI file marks it deprecated. The
kernel takes the rule, so `appraise_flag=check_blacklist` looks like a
blacklist check but adds none. The check FAILs every `appraise_flag=`, on any
action and with any value, so that the policy never claims a check the kernel
does not make. This is stricter than the kernel. On an `appraise` rule,
`appraise_type=` sets the blacklist check.

## Checks

Each output line is `FAIL|INFO <check> <line>: <detail>`; a check that holds
prints no line of its own. The line number is 0 for a finding about the whole
file. The last line is `SUMMARY ima-policy-check: PASS|FAIL`. Exit 0 on pass, 1 on any FAIL, and 2 on
a usage error or a file it cannot read.

| Check | Rule |
|---|---|
| `action` | Each rule has exactly one action from `measure`, `dont_measure`, `appraise`, `dont_appraise`, `audit`, `hash` or `dont_hash`. An unknown first word, a second action and a rule with no action each FAIL. An action that is not the first word gives INFO: the kernel takes it. |
| `option` | The keyword is one the parser knows. The value is checked by kind: `func=` and `mask=` come from the parser's lists, and `mask=` may carry `^`. `fsuuid=` is 8-4-4-4-12 hex digits; the kernel ignores anything after the first 36 characters, and the check gives INFO for it. `uid`/`euid`/`gid`/`egid`/`fowner`/`fgroup` with `=`, `<` or `>` take decimal 0 to 4294967294. `fsmagic=` is hex as `kstrtoul` reads it. `pcr=` is a decimal PCR index from 0 to 63: `kstrtoint` base 10 (one leading `+` or `-`), then `INVALID_PCR` in `ima_policy.c` refuses a negative index and one not below the bit width of `measured_pcrs`, an `unsigned long` (64 bits on arm64). `digest_type=` is `verity`, and `appraise_type=` is `imasig`, `sigv3` or `imasig\|modsig`, in the order the parser needs. `keyrings=` and `label=` are `\|` lists with no empty item (`ima_alloc_rule_opt_list`). `appraise_algos=` is a `,` list of names from `hash_algo_name`, exact and case-sensitive, with no empty item (`ima_parse_appraise_algos`). `template=` is a built-in template name or format (`lookup_template_desc`), the legacy `ima` and `d\|n` included: `Opt_template` refuses only a missing template, a second `template=` and a non-`measure` action, and only the `ima_template=` boot parameter refuses `ima` (`ima_template_setup`). `appraise_flag=` always FAILs (see above). An unknown keyword or value FAILs, naming it. |
| `duplicate` | An option given twice FAILs where the parser refuses that. `uid` and `euid` share one slot, and `gid` and `egid` another. `keyrings=`, `label=`, `appraise_algos=` and `template=` may not repeat. `fsname=`, `pcr=`, `digest_type=` and `appraise_type=` may repeat, and so may `fsmagic=` or `fsuuid=` when the value before was zero. |
| `action-option` | The rule's options against its action and `func=`, as `ima_validate_rule` checks them. `pcr=` goes with `measure` only. `appraise_type=` and `appraise_algos=` go with `appraise` only. Each `func=` group has its own allowed set. `KEXEC_CMDLINE`, `KEY_CHECK` and `CRITICAL_DATA` go with `measure`/`dont_measure` only. `SETXATTR_CHECK` goes with `appraise` and needs `appraise_algos=`. LSM options do not go with `KEY_CHECK` or `CRITICAL_DATA`. An `appraise` rule with `digest_type=verity` needs `appraise_type=sigv3`. `template=` goes after `measure` only (`Opt_template`). |
| `kconfig` | `func=KEY_CHECK` and `keyrings=` need IMA_MEASURE_ASYMMETRIC_KEYS. `imasig\|modsig` needs IMA_APPRAISE_MODSIG. LSM options need IMA_LSM_RULES. The check computes each symbol as Kconfig does. Every IMA symbol depends on CONFIG_IMA, which has no default, so a fragment that turns it off or leaves it unset FAILs. IMA_APPRAISE_MODSIG has a prompt and defaults to n; it needs IMA_APPRAISE (default n) and INTEGRITY_ASYMMETRIC_KEYS, so it FAILs unless the fragment sets it. IMA_MEASURE_ASYMMETRIC_KEYS and IMA_LSM_RULES have no prompt and default to y: a fragment line for them has no effect (INFO), and they follow their dependencies. These are ASYMMETRIC_PUBLIC_KEY_SUBTYPE=y (`m` is off) for the first, and AUDIT plus one of SECURITY_SELINUX, SECURITY_SMACK and SECURITY_APPARMOR for the second. A dependency the fragment turns off FAILs; one it leaves unset gives INFO. |
| `rules` | A policy with no rules FAILs. |
| `summary` | INFO, one line per rule in canonical form: the action, then the options in file order, single-spaced. |

The check splits lines the way the kernel does. It takes one rule per `\n`
line, skips leading blanks and `#` lines, splits tokens on space and tab only,
and stops at a token that starts with `#`.

## Unsettled grammar entries

The check reports these as INFO, because they cannot be settled offline:

- **LSM labels.** Whether the running LSM knows the label is not checked
  offline. The value gives INFO. An unknown label fails the first policy
  load (`ima_lsm_rule_init`).
- **`appraise_algos=` algorithms.** Whether the running kernel has each
  algorithm built in is not checked offline (`crypto_has_alg`).

## A last line with no trailing newline

The check treats such a line as a rule, and the image loads it. The kernel's
own read of the file (`ima_read_policy`) parses the line but then returns an
error, because its count of remaining bytes does not end at zero. systemd's
line-by-line retry writes the same rules again, and that load succeeds.

## How to run

```
python3 scripts/ima-policy-check.py                     # the repository's policy and ima.cfg
python3 scripts/ima-policy-check.py --policy FILE --kconfig FILE
python3 scripts/ima-policy-check.py --root DIR          # another checkout
bash test/ima_policy_check_test.sh
```

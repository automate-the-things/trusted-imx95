#!/usr/bin/env bash
# Tests for scripts/ima-policy-check.py (issue #346): the real IMA policy and
# kernel fragment pass, and mutated copies in a temp dir fail with the line
# that names the fault. The real files are only read and copied.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

CHECK="$ROOT/scripts/ima-policy-check.py"
POLICY="$ROOT/platform-image/recipes-security/ima/files/ima-policy"
KCONFIG="$ROOT/platform-image/recipes-kernel/linux/files/ima.cfg"
UUID=7c0b6f1e-5a3d-4e1c-9b52-0d1a1c9e0004

cp "$POLICY" "$TMP_ROOT/ima-policy"
cp "$KCONFIG" "$TMP_ROOT/ima.cfg"

# mutate <out> <from> <to>: a copy of the policy with the first <from> replaced.
mutate() {
	local p
	p=$(<"$TMP_ROOT/ima-policy")
	printf '%s\n' "${p/"$2"/"$3"}" >"$TMP_ROOT/$1"
}

# policy <file> [kconfig]: run the check on a temp policy.
policy() {
	run python3 "$CHECK" --policy "$TMP_ROOT/$1" --kconfig "$TMP_ROOT/${2:-ima.cfg}"
}

# The real files, by default path and as copies.
run python3 "$CHECK"
check "real policy and ima.cfg pass" 0 "SUMMARY ima-policy-check: PASS" \
	"INFO summary 8: measure func=BPRM_CHECK mask=MAY_EXEC" \
	"INFO summary 10: measure func=FILE_MMAP mask=MAY_EXEC" \
	"INFO summary 16: measure func=FILE_CHECK mask=MAY_READ fsuuid=$UUID"
n=$(grep -c '^INFO summary ' <<<"$OUT")
expect "real policy has three summary lines" test "$n" = 3
expect "real policy has no FAIL line" test "$(grep -c '^FAIL ' <<<"$OUT")" = 0
policy ima-policy
check "copies of the real files pass" 0 "SUMMARY ima-policy-check: PASS"

# Unknown func= value.
mutate bad-func BPRM_CHECK BPRM_CHEK
policy bad-func
check "func=BPRM_CHEK fails" 1 "FAIL option 8: unknown func= value 'BPRM_CHEK'" \
	"SUMMARY ima-policy-check: FAIL"

# Unknown mask= value.
mutate bad-mask mask=MAY_EXEC mask=MAY_EXECUTE
policy bad-mask
check "mask=MAY_EXECUTE fails" 1 "FAIL option 8: unknown mask= value 'MAY_EXECUTE'"

# Unknown keyword: the kernel has no path= condition.
mutate bad-path "mask=MAY_EXEC" "mask=MAY_EXEC path=/usr/bin/xkmsd"
policy bad-path
check "path= keyword fails" 1 "FAIL option 8: unknown keyword 'path' in 'path=/usr/bin/xkmsd'"

# fsuuid= one hex digit short.
mutate short-uuid "$UUID" "${UUID%?}"
policy short-uuid
check "fsuuid= one digit short fails" 1 "FAIL option 16: fsuuid= value '${UUID%?}' is not a UUID"

# fsuuid= given twice.
mutate twice-uuid "fsuuid=$UUID" "fsuuid=$UUID fsuuid=$UUID"
policy twice-uuid
check "fsuuid= given twice fails" 1 "FAIL duplicate 16: fsuuid= given twice"

# Unknown action.
mutate bad-action "measure func=BPRM_CHECK" "audits func=BPRM_CHECK"
policy bad-action
check "action audits fails" 1 "FAIL action 8: unknown action 'audits'"

# An option ima_validate_rule refuses on a measure rule: appraise_type is
# appraise only.
mutate measure-sig "mask=MAY_EXEC" "mask=MAY_EXEC appraise_type=imasig"
policy measure-sig
check "appraise_type= on a measure rule fails" 1 \
	"FAIL action-option 8: appraise_type=imasig is refused on a measure rule (appraise only)"

# A func= value whose config symbol the fragment turns off.
p=$(<"$TMP_ROOT/ima-policy")
printf '%s\nmeasure func=KEY_CHECK\n' "$p" >"$TMP_ROOT/key-check"
policy key-check
check "func=KEY_CHECK with the symbol unset is INFO" 0 \
	"INFO kconfig 17: func=KEY_CHECK needs CONFIG_IMA_MEASURE_ASYMMETRIC_KEYS, which the fragment does not set"
cp "$TMP_ROOT/ima.cfg" "$TMP_ROOT/no-keys.cfg"
printf '# CONFIG_IMA_MEASURE_ASYMMETRIC_KEYS is not set\n' >>"$TMP_ROOT/no-keys.cfg"
policy key-check no-keys.cfg
check "func=KEY_CHECK with the symbol off fails" 1 \
	"FAIL kconfig 17: func=KEY_CHECK needs CONFIG_IMA_MEASURE_ASYMMETRIC_KEYS, which the fragment turns off"

# Forms the kernel takes: comment and blank lines, the ABI default-policy
# fsmagic rule, a "^" mask, extra spaces and a tab between tokens, leading
# blanks and a suffixed comment.
printf '%s\n' \
	'# comment' \
	'' \
	'   ' \
	'dont_measure fsmagic=0x9fa0' \
	'measure func=FILE_CHECK mask=^MAY_READ' \
	"measure   func=BPRM_CHECK	  mask=MAY_EXEC" \
	'  measure func=FILE_MMAP mask=MAY_EXEC # trailing comment' >"$TMP_ROOT/forms"
policy forms
check "accepted forms pass" 0 "SUMMARY ima-policy-check: PASS" \
	"INFO summary 4: dont_measure fsmagic=0x9fa0" \
	"INFO summary 5: measure func=FILE_CHECK mask=^MAY_READ" \
	"INFO summary 6: measure func=BPRM_CHECK mask=MAY_EXEC" \
	"INFO summary 7: measure func=FILE_MMAP mask=MAY_EXEC"

# Empty policy: step 1 found that the kernel refuses a write with no rules
# when the file is closed (ima_check_policy, ima_policy.c), so a
# policy of comments only fails.
printf '# nothing\n\n' >"$TMP_ROOT/empty"
policy empty
check "empty policy fails" 1 "FAIL rules 0: no rules"

# rules <file> <rule>...: a temp policy of the given rules, one per line.
rules() {
	local f=$1
	shift
	printf '%s\n' "$@" >"$TMP_ROOT/$f"
}

# pcr=: kstrtoint base 10 (one leading "+" or "-"), then INVALID_PCR
# (ima_policy.c): 0 to 63 on arm64.
rules pcr-ok 'measure func=FILE_CHECK pcr=0' 'measure func=FILE_CHECK pcr=63' \
	'measure func=FILE_CHECK pcr=+10'
policy pcr-ok
check "pcr= 0, 63 and +10 pass" 0 "SUMMARY ima-policy-check: PASS" \
	"INFO summary 1: measure func=FILE_CHECK pcr=0" \
	"INFO summary 2: measure func=FILE_CHECK pcr=63"
rules pcr-bad 'measure func=FILE_CHECK pcr=64' 'measure func=FILE_CHECK pcr=-1' \
	'measure func=FILE_CHECK pcr=2147483648' 'measure func=FILE_CHECK pcr=0x0a' \
	'measure func=FILE_CHECK pcr=1e1' 'measure func=FILE_CHECK pcr=10.0'
policy pcr-bad
check "pcr= out of range or not decimal fails" 1 \
	"FAIL option 1: pcr= value '64' is not a decimal PCR index from 0 to 63" \
	"FAIL option 2: pcr= value '-1' is not a decimal PCR index from 0 to 63" \
	"FAIL option 3: pcr= value '2147483648' is not a decimal PCR index" \
	"FAIL option 4: pcr= value '0x0a' is not a decimal PCR index" \
	"FAIL option 5: pcr= value '1e1' is not a decimal PCR index" \
	"FAIL option 6: pcr= value '10.0' is not a decimal PCR index"

# digest_type= and appraise_type=: sigv3 only after digest_type=verity,
# imasig not after it, and digest_type= not after any appraise_type=.
rules digest-ok 'appraise func=BPRM_CHECK digest_type=verity appraise_type=sigv3' \
	'appraise func=BPRM_CHECK appraise_type=imasig'
policy digest-ok
check "digest_type=verity then appraise_type=sigv3 passes" 0 "SUMMARY ima-policy-check: PASS" \
	"INFO summary 1: appraise func=BPRM_CHECK digest_type=verity appraise_type=sigv3"
rules digest-bad 'appraise func=BPRM_CHECK appraise_type=sigv3 digest_type=verity' \
	'appraise func=BPRM_CHECK appraise_type=imasig digest_type=verity' \
	'appraise func=BPRM_CHECK digest_type=verity appraise_type=imasig' \
	'appraise func=BPRM_CHECK digest_type=verity'
policy digest-bad
check "digest_type=/appraise_type= in the wrong order fails" 1 \
	"FAIL option 1: appraise_type=sigv3 needs digest_type=verity before it" \
	"FAIL option 2: digest_type= after appraise_type= is refused" \
	"FAIL option 3: appraise_type=imasig after digest_type=verity is refused" \
	"FAIL action-option 4: an appraise rule with digest_type=verity needs appraise_type=sigv3"

# uid and euid share one slot, gid and egid another.
rules ids-ok 'measure func=FILE_CHECK uid=0 gid=0' 'measure func=FILE_CHECK euid>0 egid<100' \
	'measure func=FILE_CHECK uid=0 fowner=0 fgroup=0'
policy ids-ok
check "uid with gid, euid with egid pass" 0 "SUMMARY ima-policy-check: PASS"
rules ids-bad 'measure func=FILE_CHECK uid=0 euid=0' 'measure func=FILE_CHECK euid>0 uid<5' \
	'measure func=FILE_CHECK gid=0 egid=0' 'measure func=FILE_CHECK egid=0 gid>5' \
	'measure func=FILE_CHECK uid=0 uid=1'
policy ids-bad
check "uid/euid and gid/egid in one slot fail" 1 \
	"FAIL duplicate 1: euid= after uid= (one slot per rule)" \
	"FAIL duplicate 2: uid< after euid= (one slot per rule)" \
	"FAIL duplicate 3: egid= after gid= (one slot per rule)" \
	"FAIL duplicate 4: gid> after egid= (one slot per rule)" \
	"FAIL duplicate 5: uid= given twice"

# func=SETXATTR_CHECK: appraise only, appraise_algos= required, nothing else.
rules setxattr-ok 'appraise func=SETXATTR_CHECK appraise_algos=sha256'
policy setxattr-ok
check "appraise func=SETXATTR_CHECK appraise_algos= passes" 0 "SUMMARY ima-policy-check: PASS" \
	"INFO summary 1: appraise func=SETXATTR_CHECK appraise_algos=sha256"
rules setxattr-bad 'measure func=SETXATTR_CHECK' 'appraise func=SETXATTR_CHECK' \
	'appraise func=SETXATTR_CHECK appraise_algos=sha256 uid=0'
policy setxattr-bad
check "func=SETXATTR_CHECK off its requirements fails" 1 \
	"FAIL action-option 1: func=SETXATTR_CHECK is refused on a measure rule" \
	"FAIL action-option 2: func=SETXATTR_CHECK needs appraise_algos=" \
	"FAIL action-option 3: uid=0 is refused with func=SETXATTR_CHECK"

# appraise_flag=: the kernel logs it and sets no flag (deprecated), so the
# check refuses it on every action, stricter than the kernel.
rules flag-bad 'measure func=FILE_CHECK appraise_flag=check_blacklist' \
	'appraise func=BPRM_CHECK appraise_type=imasig appraise_flag=check_blacklist'
policy flag-bad
check "appraise_flag= fails on measure and appraise rules" 1 \
	"FAIL option 1: appraise_flag=check_blacklist: appraise_flag= is deprecated and the kernel ignores it" \
	"FAIL option 2: appraise_flag=check_blacklist: appraise_flag= is deprecated and the kernel ignores it"

# keyrings= and label=: a "|" list with no empty item (ima_alloc_rule_opt_list).
rules list-bad 'measure func=KEY_CHECK keyrings=.ima||.evm' \
	'measure func=CRITICAL_DATA label=|selinux' 'measure func=CRITICAL_DATA label=selinux|'
policy list-bad
check "keyrings=/label= with an empty item fail" 1 \
	"FAIL option 1: keyrings= value '.ima||.evm' has an empty item between '|'" \
	"FAIL option 2: label= value '|selinux' has an empty item between '|'" \
	"FAIL option 3: label= value 'selinux|' has an empty item between '|'"

# appraise_algos=: a "," list of hash_algo_name entries, exact spelling.
rules algos-bad 'appraise func=BPRM_CHECK appraise_algos=sha256,sha257' \
	'appraise func=BPRM_CHECK appraise_algos=sha256,' 'appraise func=BPRM_CHECK appraise_algos=SHA256'
policy algos-bad
check "appraise_algos= with an unknown or empty name fails" 1 \
	"FAIL option 1: appraise_algos= value 'sha256,sha257' has an item that is not a hash algorithm name: 'sha257'" \
	"FAIL option 2: appraise_algos= value 'sha256,' has an item that is not a hash algorithm name: ''" \
	"FAIL option 3: appraise_algos= value 'SHA256' has an item that is not a hash algorithm name: 'SHA256'"

# template=: a built-in template name or format (lookup_template_desc).
rules template-bad 'measure func=FILE_CHECK template=ima-foo' \
	'measure func=FILE_CHECK template=d-ng|n-ng|bogus'
policy template-bad
check "template= with an unknown name or format fails" 1 \
	"FAIL option 1: template= value 'ima-foo' is neither a built-in template name nor a built-in format" \
	"FAIL option 2: template= value 'd-ng|n-ng|bogus' is neither a built-in template name nor a built-in format"

# The values the kernel takes for those options: checked, so no "not checked
# offline" line, and appraise_algos= notes the runtime crypto_has_alg test.
rules options-ok 'measure func=FILE_CHECK template=ima-ng' \
	'measure func=FILE_CHECK template=d-ng|n-ng|sig' \
	'appraise func=BPRM_CHECK appraise_type=imasig appraise_algos=sha256,sha3-256' \
	'measure func=KEY_CHECK keyrings=.ima|.builtin_trusted_keys' \
	'measure func=CRITICAL_DATA label=selinux|kernel_info'
policy options-ok
check "built-in templates, known algorithms and '|' lists pass" 0 "SUMMARY ima-policy-check: PASS" \
	"INFO option 3: appraise_algos=sha256,sha3-256: whether the running kernel has each algorithm (crypto_has_alg) is not checked offline"
expect "checked option values print no 'not checked offline' line" \
	test "$(grep -c 'not checked offline (unsettled' <<<"$OUT")" = 0

# Usage and read errors.
run python3 "$CHECK" --policy "$TMP_ROOT/missing" --kconfig "$TMP_ROOT/ima.cfg"
check "missing policy exits 2" 2 "cannot read"
run python3 "$CHECK" --bogus
check "unknown option exits 2" 2 "unrecognized arguments"
run python3 "$CHECK" --help
check "--help exits 0" 0 "usage:" "--policy" "--kconfig"

finish

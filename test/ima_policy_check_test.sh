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
# when the file is closed (ima_check_policy, ima_policy.c:1021-1026), so a
# policy of comments only fails.
printf '# nothing\n\n' >"$TMP_ROOT/empty"
policy empty
check "empty policy fails" 1 "FAIL rules 0: no rules"

# Usage and read errors.
run python3 "$CHECK" --policy "$TMP_ROOT/missing" --kconfig "$TMP_ROOT/ima.cfg"
check "missing policy exits 2" 2 "cannot read"
run python3 "$CHECK" --bogus
check "unknown option exits 2" 2 "unrecognized arguments"
run python3 "$CHECK" --help
check "--help exits 0" 0 "usage:" "--policy" "--kconfig"

finish

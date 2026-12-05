#!/usr/bin/env bash
# test/ftpm_capture_check_test.sh: scripts/ftpm-capture-check.py on the
# synthetic capture sets under test/fixtures/ftpm-capture/ and on broken copies
# of them: the good set passes, each bad set fails on exactly its own check, a
# missing, empty, truncated or unparsable input is UNKNOWN, and the expected
# values follow the optee-ftpm recipe's pin. No TPM, no board.
set -uo pipefail

# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

CHECK=(python3 -I "$ROOT/scripts/ftpm-capture-check.py")
FIX="$ROOT/test/fixtures/ftpm-capture"
RECIPE="$ROOT/platform-image/recipes-security/optee/optee-ftpm_4.10.0.bb"
CHECKS=(tpm-identity firmware-version sha256-bank ek-stable)

# verdicts <name> <rc> <status>x4: the last run exited <rc> and printed exactly
# four lines, "<status> <check>: ..." for each check in order.
verdicts() {
	local name=$1 rc=$2 i want lines=()
	shift 2
	expect_rc "$name" "$rc" || return 0
	mapfile -t lines < <(printf '%s\n' "$OUT")
	if [ "${#lines[@]}" -ne 4 ]; then
		fail "$name" "${#lines[@]} lines, want 4; output: $OUT"
		return 0
	fi
	for i in 0 1 2 3; do
		want="$1 ${CHECKS[$i]}: "
		shift
		if [[ "${lines[$i]}" != "$want"* ]]; then
			fail "$name" "line $((i + 1)) is '${lines[$i]}', want '$want...'"
			return 0
		fi
	done
	pass "$name"
}

# copy_set <set>: a writable copy of a fixture set; prints its path.
copy_set() {
	local d
	d=$(mktemp -d "$TMP_ROOT/cap.XXXXXX")
	cp "$FIX/$1"/* "$d/"
	printf '%s\n' "$d"
}

# --- The fixture sets: the good one passes, each bad one fails its own check.
run "${CHECK[@]}" "$FIX/good"
verdicts "good set: every check PASS" 0 PASS PASS PASS PASS
run "${CHECK[@]}" "$FIX/good"
check "good set: device-node PASS" 0 "PASS device-node:"
run "${CHECK[@]}" "$FIX/other-manufacturer"
verdicts "other manufacturer: tpm-identity FAIL" 1 FAIL PASS PASS PASS
run "${CHECK[@]}" "$FIX/wrong-firmware"
verdicts "wrong firmware version: firmware-version FAIL" 1 PASS FAIL PASS PASS
run "${CHECK[@]}" "$FIX/no-sha256"
verdicts "no sha256 bank: sha256-bank FAIL" 1 PASS PASS FAIL PASS
run "${CHECK[@]}" "$FIX/ek-differs"
verdicts "EK differs after reboot: ek-stable FAIL" 1 PASS PASS PASS FAIL
run "${CHECK[@]}" "$FIX/truncated"
verdicts "truncated EK file: ek-stable UNKNOWN" 1 PASS PASS PASS UNKNOWN

# --- Missing, empty, truncated or unparsable inputs are UNKNOWN, never PASS.
d=$(copy_set good); rm "$d/properties-fixed.txt"
run "${CHECK[@]}" "$d"
verdicts "missing properties-fixed.txt: UNKNOWN" 1 UNKNOWN UNKNOWN PASS PASS
d=$(copy_set good); : >"$d/pcrs.txt"
run "${CHECK[@]}" "$d"
verdicts "empty pcrs.txt: UNKNOWN" 1 PASS PASS UNKNOWN PASS
d=$(copy_set good); rm "$d/ek-before.pub"
run "${CHECK[@]}" "$d"
verdicts "missing ek-before.pub: UNKNOWN" 1 PASS PASS PASS UNKNOWN
d=$(copy_set good); : >"$d/ek-after.pub"
run "${CHECK[@]}" "$d"
verdicts "empty ek-after.pub: UNKNOWN" 1 PASS PASS PASS UNKNOWN
d=$(copy_set good); head -c 300 "$FIX/good/properties-fixed.txt" >"$d/properties-fixed.txt"
run "${CHECK[@]}" "$d"
verdicts "properties-fixed.txt cut mid-line: UNKNOWN" 1 UNKNOWN UNKNOWN PASS PASS
d=$(copy_set good)
while IFS= read -r line; do
	[ "$line" = "TPM2_PT_FIRMWARE_VERSION_1:" ] && break
	printf '%s\n' "$line"
done <"$FIX/good/properties-fixed.txt" >"$d/properties-fixed.txt"
run "${CHECK[@]}" "$d"
verdicts "properties-fixed.txt cut before the firmware version: firmware-version UNKNOWN" 1 PASS UNKNOWN PASS PASS
d=$(copy_set good)
printf 'TPM2_PT_MANUFACTURER:\n  raw: 0x4D534654\n' >>"$d/properties-fixed.txt"
run "${CHECK[@]}" "$d"
verdicts "a property given twice: UNKNOWN" 1 UNKNOWN UNKNOWN PASS PASS
d=$(copy_set good); printf 'ERROR: Esys_GetCapability failed\n' >"$d/pcrs.txt"
run "${CHECK[@]}" "$d"
verdicts "an error message for pcrs.txt: UNKNOWN" 1 PASS PASS UNKNOWN PASS
d=$(copy_set good); printf 'selected-pcrs:\n' >"$d/pcrs.txt"
run "${CHECK[@]}" "$d"
verdicts "pcrs.txt with no bank: UNKNOWN" 1 PASS PASS UNKNOWN PASS
d=$(copy_set good); printf '\000\002\000\010' >"$d/ek-before.pub"; cp "$d/ek-before.pub" "$d/ek-after.pub"
run "${CHECK[@]}" "$d"
verdicts "EK of a type neither RSA nor ECC: UNKNOWN" 1 PASS PASS PASS UNKNOWN

# --- The expected values follow the recipe's pin, never a literal.
s="$TMP_ROOT/recipe"; mkdir -p "$s"
recipe=$(<"$RECIPE")
printf '%s\n' "$recipe" >"$s/optee-ftpm_4.11.0.bb"
run "${CHECK[@]}" --recipe "$s/optee-ftpm_4.11.0.bb" "$FIX/good"
verdicts "recipe version bumped: the good set FAILs the pinned checks" 1 FAIL FAIL PASS PASS
printf '%s\n' "${recipe//a09269b15de635e1816fe832e26adfbfb44c5455/1111111111111111111111111111111111111111}" >"$s/optee-ftpm_4.10.0.bb"
run "${CHECK[@]}" --recipe "$s/optee-ftpm_4.10.0.bb" "$FIX/good"
verdicts "recipe SRCREV_ftpm moved: the good set FAILs the pinned checks" 1 FAIL FAIL PASS PASS
printf '%s\nPV = "4.11.0"\n' "$recipe" >"$s/optee-ftpm_4.10.0.bb"
run "${CHECK[@]}" --recipe "$s/optee-ftpm_4.10.0.bb" "$FIX/good"
verdicts "recipe PV set to another version: FAIL" 1 FAIL FAIL PASS PASS
printf '%s\n' "${recipe//SRCREV_ftpm =/SRCREV_other =}" >"$s/optee-ftpm_4.10.0.bb"
run "${CHECK[@]}" --recipe "$s/optee-ftpm_4.10.0.bb" "$FIX/good"
verdicts "recipe without SRCREV_ftpm: UNKNOWN" 1 UNKNOWN UNKNOWN PASS PASS
cp "$RECIPE" "$s/optee-ftpm_4.10.0.bb"
run "${CHECK[@]}" --recipe "$s/optee-ftpm_4.10.0.bb" "$FIX/good"
verdicts "an unchanged copy of the recipe: PASS" 0 PASS PASS PASS PASS
run "${CHECK[@]}" --recipe "$s/absent.bb" "$FIX/good"
verdicts "an absent recipe: UNKNOWN" 1 UNKNOWN UNKNOWN PASS PASS

# --- Usage errors and the make target.
run "${CHECK[@]}"
check "no capture directory: exit 2" 2 "give one capture directory"
run "${CHECK[@]}" "$TMP_ROOT/no-such-dir"
check "a capture directory that is not one: exit 2" 2 "is not a directory"
run "${CHECK[@]}" --bogus "$FIX/good"
check "an unknown option: exit 2" 2 "unknown option"
run env -u FTPM_CAPTURE make -s -C "$ROOT" ftpm-capture-check
check "make ftpm-capture-check without FTPM_CAPTURE: exit 2" 2 "set FTPM_CAPTURE"
run make -s -C "$ROOT" ftpm-capture-check FTPM_CAPTURE="$FIX/other-manufacturer"
check "make ftpm-capture-check on a bad set: fails" nonzero "FAIL tpm-identity:" "PASS ek-stable:"
run make -s -C "$ROOT" ftpm-capture-check FTPM_CAPTURE="$FIX/good"
verdicts "make ftpm-capture-check on the good set: exit 0" 0 PASS PASS PASS PASS

finish

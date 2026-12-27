#!/usr/bin/env bash
# test/ftpm_capture_check_test.sh: scripts/ftpm-capture-check.py on the
# synthetic capture sets under test/fixtures/ftpm-capture/ and on broken copies
# of them: the good set passes, each bad set fails on exactly its own check, a
# missing, empty, truncated or unparsable input is UNKNOWN, the expected
# values follow the optee-ftpm recipe's pin, and nv-protection takes the line
# ftpm-nv-level prints for the expected selection. No TPM, no board.
set -uo pipefail

# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

CHECK=(python3 -I "$ROOT/scripts/ftpm-capture-check.py")
FIX="$ROOT/test/fixtures/ftpm-capture"
RECIPE="$ROOT/platform-image/recipes-security/optee/optee-ftpm_4.10.0.bb"
CHECKS=(tpm-identity firmware-version sha256-bank ek-stable device-node tpm-target pcr-unextended fuses-unchanged nv-protection)

# verdicts <name> <rc> <status>x9: the last run exited <rc> and printed exactly
# nine lines, "<status> <check>: ..." for each check in order.
verdicts() {
	local name=$1 rc=$2 i want lines=()
	shift 2
	expect_rc "$name" "$rc" || return 0
	mapfile -t lines < <(printf '%s\n' "$OUT")
	if [ "${#lines[@]}" -ne 9 ]; then
		fail "$name" "${#lines[@]} lines, want 9; output: $OUT"
		return 0
	fi
	for i in 0 1 2 3 4 5 6 7 8; do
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
verdicts "good set: every check PASS" 0 PASS PASS PASS PASS PASS PASS PASS PASS PASS
run "${CHECK[@]}" "$FIX/no-device"
verdicts "no /dev/tpmrm0: device-node FAIL" 1 PASS PASS PASS PASS FAIL PASS PASS PASS PASS
run "${CHECK[@]}" "$FIX/target-inactive"
verdicts "trusted-imx95-tpm.target inactive: tpm-target FAIL" 1 PASS PASS PASS PASS PASS FAIL PASS PASS PASS
run "${CHECK[@]}" "$FIX/pcr-extended"
verdicts "PCR 0 and 7 extended: pcr-unextended FAIL" 1 PASS PASS PASS PASS PASS PASS FAIL PASS PASS
check "pcr-unextended FAIL names the extended PCRs" 1 "FAIL pcr-unextended: PCR 0, 7 extended"
run "${CHECK[@]}" "$FIX/other-manufacturer"
verdicts "other manufacturer: tpm-identity FAIL" 1 FAIL PASS PASS PASS PASS PASS PASS PASS PASS
run "${CHECK[@]}" "$FIX/wrong-firmware"
verdicts "wrong firmware version: firmware-version FAIL" 1 PASS FAIL PASS PASS PASS PASS PASS PASS PASS
run "${CHECK[@]}" "$FIX/no-sha256"
verdicts "no sha256 bank: sha256-bank FAIL" 1 PASS PASS FAIL PASS PASS PASS PASS PASS PASS
run "${CHECK[@]}" "$FIX/ek-differs"
verdicts "EK differs after reboot: ek-stable FAIL" 1 PASS PASS PASS FAIL PASS PASS PASS PASS PASS
run "${CHECK[@]}" "$FIX/truncated"
verdicts "truncated EK file: ek-stable UNKNOWN" 1 PASS PASS PASS UNKNOWN PASS PASS PASS PASS PASS

# --- Missing, empty, truncated or unparsable inputs are UNKNOWN, never PASS.
d=$(copy_set good); rm "$d/properties-fixed.txt"
run "${CHECK[@]}" "$d"
verdicts "missing properties-fixed.txt: UNKNOWN" 1 UNKNOWN UNKNOWN PASS PASS PASS PASS PASS PASS PASS
d=$(copy_set good); : >"$d/pcrs.txt"
run "${CHECK[@]}" "$d"
verdicts "empty pcrs.txt: UNKNOWN" 1 PASS PASS UNKNOWN PASS PASS PASS PASS PASS PASS
d=$(copy_set good); rm "$d/ek-before.pub"
run "${CHECK[@]}" "$d"
verdicts "missing ek-before.pub: UNKNOWN" 1 PASS PASS PASS UNKNOWN PASS PASS PASS PASS PASS
d=$(copy_set good); : >"$d/ek-after.pub"
run "${CHECK[@]}" "$d"
verdicts "empty ek-after.pub: UNKNOWN" 1 PASS PASS PASS UNKNOWN PASS PASS PASS PASS PASS
d=$(copy_set good); head -c 300 "$FIX/good/properties-fixed.txt" >"$d/properties-fixed.txt"
run "${CHECK[@]}" "$d"
verdicts "properties-fixed.txt cut mid-line: UNKNOWN" 1 UNKNOWN UNKNOWN PASS PASS PASS PASS PASS PASS PASS
d=$(copy_set good)
while IFS= read -r line; do
	[ "$line" = "TPM2_PT_FIRMWARE_VERSION_1:" ] && break
	printf '%s\n' "$line"
done <"$FIX/good/properties-fixed.txt" >"$d/properties-fixed.txt"
run "${CHECK[@]}" "$d"
verdicts "properties-fixed.txt cut before the firmware version: firmware-version UNKNOWN" 1 PASS UNKNOWN PASS PASS PASS PASS PASS PASS PASS
d=$(copy_set good)
printf 'TPM2_PT_MANUFACTURER:\n  raw: 0x4D534654\n' >>"$d/properties-fixed.txt"
run "${CHECK[@]}" "$d"
verdicts "a property given twice: UNKNOWN" 1 UNKNOWN UNKNOWN PASS PASS PASS PASS PASS PASS PASS
d=$(copy_set good); printf 'ERROR: Esys_GetCapability failed\n' >"$d/pcrs.txt"
run "${CHECK[@]}" "$d"
verdicts "an error message for pcrs.txt: UNKNOWN" 1 PASS PASS UNKNOWN PASS PASS PASS PASS PASS PASS
d=$(copy_set good); printf 'selected-pcrs:\n' >"$d/pcrs.txt"
run "${CHECK[@]}" "$d"
verdicts "pcrs.txt with no bank: UNKNOWN" 1 PASS PASS UNKNOWN PASS PASS PASS PASS PASS PASS
d=$(copy_set good); printf '\000\002\000\010' >"$d/ek-before.pub"; cp "$d/ek-before.pub" "$d/ek-after.pub"
run "${CHECK[@]}" "$d"
verdicts "EK of a type neither RSA nor ECC: UNKNOWN" 1 PASS PASS PASS UNKNOWN PASS PASS PASS PASS PASS
d=$(copy_set good); rm "$d/device.txt"
run "${CHECK[@]}" "$d"
verdicts "missing device.txt: device-node UNKNOWN" 1 PASS PASS PASS PASS UNKNOWN PASS PASS PASS PASS
d=$(copy_set good); printf 'ls: cannot access the device\n' >"$d/device.txt"
run "${CHECK[@]}" "$d"
verdicts "device.txt not ls -l output: device-node UNKNOWN" 1 PASS PASS PASS PASS UNKNOWN PASS PASS PASS PASS
d=$(copy_set good); printf -- '-rw-r--r-- 1 root root 0 Jan  1 00:00 /dev/tpm0\ncrw-rw---- 1 tss tss 253, 65536 Jan  1 00:00 /dev/tpmrm0\n' >"$d/device.txt"
run "${CHECK[@]}" "$d"
verdicts "/dev/tpm0 a regular file: device-node FAIL" 1 PASS PASS PASS PASS FAIL PASS PASS PASS PASS
d=$(copy_set good); rm "$d/units.txt"
run "${CHECK[@]}" "$d"
verdicts "missing units.txt: tpm-target UNKNOWN" 1 PASS PASS PASS PASS PASS UNKNOWN PASS PASS PASS
d=$(copy_set good); printf 'active\n' >"$d/units.txt"
run "${CHECK[@]}" "$d"
verdicts "units.txt with one state: tpm-target UNKNOWN" 1 PASS PASS PASS PASS PASS UNKNOWN PASS PASS PASS
d=$(copy_set good); printf 'Failed to connect to bus\n' >"$d/units.txt"
run "${CHECK[@]}" "$d"
verdicts "units.txt holding an error message: tpm-target UNKNOWN" 1 PASS PASS PASS PASS PASS UNKNOWN PASS PASS PASS
d=$(copy_set good); printf 'active\nfailed\n' >"$d/units.txt"
run "${CHECK[@]}" "$d"
verdicts "tee-supplicant failed: tpm-target FAIL" 1 PASS PASS PASS PASS PASS FAIL PASS PASS PASS
check "tpm-target FAIL names the unit" 1 "tee-supplicant@teepriv0.service is failed"
d=$(copy_set good); rm "$d/pcr-values.txt"
run "${CHECK[@]}" "$d"
verdicts "missing pcr-values.txt: pcr-unextended UNKNOWN" 1 PASS PASS PASS PASS PASS PASS UNKNOWN PASS PASS
d=$(copy_set good); printf 'ERROR: Esys_PCR_Read failed\n' >"$d/pcr-values.txt"
run "${CHECK[@]}" "$d"
verdicts "pcr-values.txt holding an error message: pcr-unextended UNKNOWN" 1 PASS PASS PASS PASS PASS PASS UNKNOWN PASS PASS
d=$(copy_set good)
while IFS= read -r line; do
	[ "$line" = "    16: 0x$(printf '0%.0s' {1..64})" ] && break
	printf '%s\n' "$line"
done <"$FIX/good/pcr-values.txt" >"$d/pcr-values.txt"
run "${CHECK[@]}" "$d"
verdicts "pcr-values.txt without PCR 16: pcr-unextended UNKNOWN" 1 PASS PASS PASS PASS PASS PASS UNKNOWN PASS PASS
d=$(copy_set good); printf '  sha256:\n    0 : 0x00\n' >"$d/pcr-values.txt"
run "${CHECK[@]}" "$d"
verdicts "a PCR value that is not 32 bytes: pcr-unextended UNKNOWN" 1 PASS PASS PASS PASS PASS PASS UNKNOWN PASS PASS

# --- The fuse words read before and after the run: both parse as fuse word
# lines and are equal, or FAIL, and the output never carries a fuse value.
run "${CHECK[@]}" "$FIX/fuses-differ"
verdicts "a fuse word changed during the run: fuses-unchanged FAIL" 1 PASS PASS PASS PASS PASS PASS PASS FAIL PASS
check "fuses-unchanged FAIL names the first differing line" 1 \
	"FAIL fuses-unchanged: fuses-after.txt differs from fuses-before.txt at line 4"
if [[ "$OUT" == *5a5a* ]]; then
	fail "fuses-unchanged FAIL prints no fuse value" "output: $OUT"
else
	pass "fuses-unchanged FAIL prints no fuse value"
fi
d=$(copy_set good); printf 'word 4: 0x00000000\n' >>"$d/fuses-after.txt"
run "${CHECK[@]}" "$d"
verdicts "a fuse line added after the run: fuses-unchanged FAIL" 1 PASS PASS PASS PASS PASS PASS PASS FAIL PASS
check "fuses-unchanged FAIL on an added line names it" 1 "at line 6"
d=$(copy_set good); rm "$d/fuses-before.txt"
run "${CHECK[@]}" "$d"
verdicts "missing fuses-before.txt: fuses-unchanged UNKNOWN" 1 PASS PASS PASS PASS PASS PASS PASS UNKNOWN PASS
d=$(copy_set good); rm "$d/fuses-after.txt"
run "${CHECK[@]}" "$d"
verdicts "missing fuses-after.txt: fuses-unchanged UNKNOWN" 1 PASS PASS PASS PASS PASS PASS PASS UNKNOWN PASS
d=$(copy_set good); : >"$d/fuses-before.txt"; : >"$d/fuses-after.txt"
run "${CHECK[@]}" "$d"
verdicts "both fuse files empty: fuses-unchanged UNKNOWN, never PASS" 1 PASS PASS PASS PASS PASS PASS PASS UNKNOWN PASS
d=$(copy_set good); : >"$d/fuses-after.txt"
run "${CHECK[@]}" "$d"
verdicts "empty fuses-after.txt: fuses-unchanged UNKNOWN" 1 PASS PASS PASS PASS PASS PASS PASS UNKNOWN PASS
d=$(copy_set good); printf 'word 0: 0x0000' >"$d/fuses-before.txt"; cp "$d/fuses-before.txt" "$d/fuses-after.txt"
run "${CHECK[@]}" "$d"
verdicts "fuse files cut mid-line: fuses-unchanged UNKNOWN" 1 PASS PASS PASS PASS PASS PASS PASS UNKNOWN PASS
d=$(copy_set good); printf 'word 0: \377\n' >"$d/fuses-before.txt"; cp "$d/fuses-before.txt" "$d/fuses-after.txt"
run "${CHECK[@]}" "$d"
verdicts "fuse files not ASCII text: fuses-unchanged UNKNOWN" 1 PASS PASS PASS PASS PASS PASS PASS UNKNOWN PASS

# fuse_unknown <name> <file>: the last run made fuses-unchanged UNKNOWN naming
# <file>, and its line carries no fuse value and no line of either file.
fuse_unknown() {
	local name=$1 file=$2 last
	verdicts "$name: fuses-unchanged UNKNOWN" 1 PASS PASS PASS PASS PASS PASS PASS UNKNOWN PASS
	check "$name: names $file" 1 "UNKNOWN fuses-unchanged: $file"
	last=${OUT##*$'\n'}
	if [[ "$last" =~ 0x[0-9a-fA-F] || "$last" == *"Permission denied"* ]]; then
		fail "$name: prints no fuse value or file line" "output: $last"
	else
		pass "$name: prints no fuse value or file line"
	fi
}
# A fuse read that does not parse is UNKNOWN, never PASS and never FAIL.
d=$(copy_set good)
printf 'fuse read: Permission denied\n' >"$d/fuses-before.txt"; cp "$d/fuses-before.txt" "$d/fuses-after.txt"
run "${CHECK[@]}" "$d"
fuse_unknown "the same error text in both fuse reads" fuses-before.txt
d=$(copy_set good); printf 'fuse read: Permission denied\n' >"$d/fuses-after.txt"
run "${CHECK[@]}" "$d"
fuse_unknown "error text read after the run" fuses-after.txt
d=$(copy_set good); : >"$d/fuses-before.txt"
run "${CHECK[@]}" "$d"
fuse_unknown "empty fuses-before.txt" fuses-before.txt
d=$(copy_set good)
printf 'word 0: 0x00000000\nword 1: 0x0000\n' >"$d/fuses-before.txt"; cp "$d/fuses-before.txt" "$d/fuses-after.txt"
run "${CHECK[@]}" "$d"
fuse_unknown "fuse reads cut inside a word" fuses-before.txt
d=$(copy_set good)
printf 'word 0: 0x00000000\nword 2: 0x00000000\n' >"$d/fuses-before.txt"; cp "$d/fuses-before.txt" "$d/fuses-after.txt"
run "${CHECK[@]}" "$d"
fuse_unknown "a gap in the fuse word index" fuses-before.txt
d=$(copy_set good)
printf '# synthetic fixture: not a reading of any board\n' >"$d/fuses-before.txt"; cp "$d/fuses-before.txt" "$d/fuses-after.txt"
run "${CHECK[@]}" "$d"
fuse_unknown "fuse reads with no word" fuses-before.txt

# --- The image's statement of its fTPM NV protection level: PASS only on the
# line of the expected selection (--nv, default reefs), FAIL on the other
# selection's line, UNKNOWN on anything else.
REEFS_LINE='ftpm-nv-level: REE FS, no rollback protection'
RPMB_LINE='ftpm-nv-level: RPMB'
GEN="$ROOT/platform-image/recipes-security/optee/optee-ftpm/ftpm-nv-level"
run "${CHECK[@]}" "$FIX/good"
check "nv-protection PASS quotes the development line" 0 "PASS nv-protection: nv-level.txt states '$REEFS_LINE', the reefs level"
run "${CHECK[@]}" --nv reefs "$FIX/good"
verdicts "--nv reefs on the good set: every check PASS" 0 PASS PASS PASS PASS PASS PASS PASS PASS PASS
run "${CHECK[@]}" "$FIX/nv-level-rpmb"
verdicts "an RPMB image checked for reefs: nv-protection FAIL" 1 PASS PASS PASS PASS PASS PASS PASS PASS FAIL
check "nv-protection FAIL names the level found and the level expected" 1 \
	"FAIL nv-protection: nv-level.txt states the rpmb level ('$RPMB_LINE'), expected the reefs level ('$REEFS_LINE')"
run "${CHECK[@]}" --nv rpmb "$FIX/nv-level-rpmb"
verdicts "an RPMB image checked with --nv rpmb: every check PASS" 0 PASS PASS PASS PASS PASS PASS PASS PASS PASS
check "nv-protection PASS quotes the production line" 0 "PASS nv-protection: nv-level.txt states '$RPMB_LINE', the rpmb level"
run "${CHECK[@]}" --nv rpmb "$FIX/good"
verdicts "a REE FS image checked with --nv rpmb: nv-protection FAIL" 1 PASS PASS PASS PASS PASS PASS PASS PASS FAIL
check "nv-protection FAIL under --nv rpmb names both levels" 1 \
	"FAIL nv-protection: nv-level.txt states the reefs level ('$REEFS_LINE'), expected the rpmb level ('$RPMB_LINE')"
run "${CHECK[@]}" "$FIX/nv-level-garbled"
verdicts "a garbled level line: nv-protection UNKNOWN" 1 PASS PASS PASS PASS PASS PASS PASS PASS UNKNOWN
run "${CHECK[@]}" --nv rpmb "$FIX/nv-level-garbled"
verdicts "a garbled level line under --nv rpmb: nv-protection UNKNOWN" 1 PASS PASS PASS PASS PASS PASS PASS PASS UNKNOWN
d=$(copy_set good); rm "$d/nv-level.txt"
run "${CHECK[@]}" "$d"
verdicts "missing nv-level.txt: nv-protection UNKNOWN" 1 PASS PASS PASS PASS PASS PASS PASS PASS UNKNOWN
check "missing nv-level.txt: names the file" 1 "UNKNOWN nv-protection: nv-level.txt is missing"
d=$(copy_set good); : >"$d/nv-level.txt"
run "${CHECK[@]}" "$d"
verdicts "empty nv-level.txt: nv-protection UNKNOWN" 1 PASS PASS PASS PASS PASS PASS PASS PASS UNKNOWN
d=$(copy_set good); printf '%s\n%s\n' "$REEFS_LINE" "$REEFS_LINE" >"$d/nv-level.txt"
run "${CHECK[@]}" "$d"
verdicts "a two-line nv-level.txt: nv-protection UNKNOWN" 1 PASS PASS PASS PASS PASS PASS PASS PASS UNKNOWN
check "a two-line nv-level.txt: says so" 1 "UNKNOWN nv-protection: nv-level.txt holds more than one line"
d=$(copy_set good); printf '%s\n%s\n' "$REEFS_LINE" "$RPMB_LINE" >"$d/nv-level.txt"
run "${CHECK[@]}" --nv rpmb "$d"
verdicts "both lines in nv-level.txt under --nv rpmb: nv-protection UNKNOWN" 1 PASS PASS PASS PASS PASS PASS PASS PASS UNKNOWN
d=$(copy_set good); printf '%s' "$REEFS_LINE" >"$d/nv-level.txt"
run "${CHECK[@]}" "$d"
verdicts "the level line without its newline: nv-protection UNKNOWN" 1 PASS PASS PASS PASS PASS PASS PASS PASS UNKNOWN
d=$(copy_set good); printf '%s \n' "$REEFS_LINE" >"$d/nv-level.txt"
run "${CHECK[@]}" "$d"
verdicts "the level line with a trailing space: nv-protection UNKNOWN" 1 PASS PASS PASS PASS PASS PASS PASS PASS UNKNOWN
d=$(copy_set good); printf 'cat: /usr/share/trusted-imx95/ftpm-nv-level: No such file or directory\n' >"$d/nv-level.txt"
run "${CHECK[@]}" "$d"
verdicts "an error message for nv-level.txt: nv-protection UNKNOWN" 1 PASS PASS PASS PASS PASS PASS PASS PASS UNKNOWN

# The checker takes what the image carries: the tree's generator, run for each
# selection into a copy of the good set, passes under the matching --nv.
d=$(copy_set good); sh "$GEN" reefs >"$d/nv-level.txt"
run "${CHECK[@]}" "$d"
verdicts "ftpm-nv-level reefs from the tree: every check PASS by default" 0 PASS PASS PASS PASS PASS PASS PASS PASS PASS
run "${CHECK[@]}" --nv reefs "$d"
verdicts "ftpm-nv-level reefs from the tree: every check PASS with --nv reefs" 0 PASS PASS PASS PASS PASS PASS PASS PASS PASS
run "${CHECK[@]}" --nv rpmb "$d"
verdicts "ftpm-nv-level reefs from the tree: nv-protection FAIL with --nv rpmb" 1 PASS PASS PASS PASS PASS PASS PASS PASS FAIL
d=$(copy_set good); sh "$GEN" rpmb >"$d/nv-level.txt"
run "${CHECK[@]}" --nv rpmb "$d"
verdicts "ftpm-nv-level rpmb from the tree: every check PASS with --nv rpmb" 0 PASS PASS PASS PASS PASS PASS PASS PASS PASS
run "${CHECK[@]}" "$d"
verdicts "ftpm-nv-level rpmb from the tree: nv-protection FAIL by default" 1 PASS PASS PASS PASS PASS PASS PASS PASS FAIL

# --- The expected values follow the recipe's pin, never a literal.
s="$TMP_ROOT/recipe"; mkdir -p "$s"
recipe=$(<"$RECIPE")
printf '%s\n' "$recipe" >"$s/optee-ftpm_4.11.0.bb"
run "${CHECK[@]}" --recipe "$s/optee-ftpm_4.11.0.bb" "$FIX/good"
verdicts "recipe version bumped: the good set FAILs the pinned checks" 1 FAIL FAIL PASS PASS PASS PASS PASS PASS PASS
printf '%s\n' "${recipe//a09269b15de635e1816fe832e26adfbfb44c5455/1111111111111111111111111111111111111111}" >"$s/optee-ftpm_4.10.0.bb"
run "${CHECK[@]}" --recipe "$s/optee-ftpm_4.10.0.bb" "$FIX/good"
verdicts "recipe SRCREV_ftpm moved: the good set FAILs the pinned checks" 1 FAIL FAIL PASS PASS PASS PASS PASS PASS PASS
printf '%s\nPV = "4.11.0"\n' "$recipe" >"$s/optee-ftpm_4.10.0.bb"
run "${CHECK[@]}" --recipe "$s/optee-ftpm_4.10.0.bb" "$FIX/good"
verdicts "recipe PV set to another version: FAIL" 1 FAIL FAIL PASS PASS PASS PASS PASS PASS PASS
printf '%s\n' "${recipe//SRCREV_ftpm =/SRCREV_other =}" >"$s/optee-ftpm_4.10.0.bb"
run "${CHECK[@]}" --recipe "$s/optee-ftpm_4.10.0.bb" "$FIX/good"
verdicts "recipe without SRCREV_ftpm: UNKNOWN" 1 UNKNOWN UNKNOWN PASS PASS PASS PASS PASS PASS PASS
cp "$RECIPE" "$s/optee-ftpm_4.10.0.bb"
run "${CHECK[@]}" --recipe "$s/optee-ftpm_4.10.0.bb" "$FIX/good"
verdicts "an unchanged copy of the recipe: PASS" 0 PASS PASS PASS PASS PASS PASS PASS PASS PASS
run "${CHECK[@]}" --recipe "$s/absent.bb" "$FIX/good"
verdicts "an absent recipe: UNKNOWN" 1 UNKNOWN UNKNOWN PASS PASS PASS PASS PASS PASS PASS

# --- Usage errors and the make target.
run "${CHECK[@]}"
check "no capture directory: exit 2" 2 "give one capture directory"
run "${CHECK[@]}" "$TMP_ROOT/no-such-dir"
check "a capture directory that is not one: exit 2" 2 "is not a directory"
run "${CHECK[@]}" --bogus "$FIX/good"
check "an unknown option: exit 2" 2 "unknown option"
run "${CHECK[@]}" --nv RPMB "$FIX/good"
check "--nv with another value: exit 2" 2 "--nv needs reefs or rpmb"
run "${CHECK[@]}" --nv emmc "$FIX/good"
check "--nv with an unknown level: exit 2" 2 "--nv needs reefs or rpmb"
run "${CHECK[@]}" --nv "" "$FIX/good"
check "--nv with an empty value: exit 2" 2 "--nv needs reefs or rpmb"
run "${CHECK[@]}" "$FIX/good" --nv
check "--nv with no value: exit 2" 2 "--nv needs reefs or rpmb"
run env -u FTPM_CAPTURE make -s -C "$ROOT" ftpm-capture-check
check "make ftpm-capture-check without FTPM_CAPTURE: exit 2" 2 "set FTPM_CAPTURE"
run make -s -C "$ROOT" ftpm-capture-check FTPM_CAPTURE="$FIX/other-manufacturer"
check "make ftpm-capture-check on a bad set: fails" nonzero "FAIL tpm-identity:" "PASS ek-stable:"
run make -s -C "$ROOT" ftpm-capture-check FTPM_CAPTURE="$FIX/good"
verdicts "make ftpm-capture-check on the good set: exit 0" 0 PASS PASS PASS PASS PASS PASS PASS PASS PASS
run make -s -C "$ROOT" ftpm-capture-check FTPM_CAPTURE="$FIX/nv-level-rpmb"
check "make ftpm-capture-check on the RPMB set without FTPM_NV: nv-protection FAIL" nonzero \
	"PASS fuses-unchanged:" "FAIL nv-protection: nv-level.txt states the rpmb level"
run make -s -C "$ROOT" ftpm-capture-check FTPM_CAPTURE="$FIX/nv-level-rpmb" FTPM_NV=rpmb
verdicts "make ftpm-capture-check FTPM_NV=rpmb on the RPMB set: exit 0" 0 PASS PASS PASS PASS PASS PASS PASS PASS PASS
run env FTPM_NV=rpmb make -s -C "$ROOT" ftpm-capture-check FTPM_CAPTURE="$FIX/good"
check "FTPM_NV=rpmb from the environment on the REE FS set: nv-protection FAIL" nonzero \
	"PASS fuses-unchanged:" "FAIL nv-protection: nv-level.txt states the reefs level ('$REEFS_LINE'), expected the rpmb level"
run make -s -C "$ROOT" ftpm-capture-check FTPM_CAPTURE="$FIX/good" FTPM_NV=bogus
check "make ftpm-capture-check FTPM_NV=bogus: exit 2" 2 "--nv needs reefs or rpmb"

# --- An image that measures its boot (--measured-boot on): pcr-measured takes
# the place of pcr-unextended, and measured-boot-level reads the image's
# statement. The captures are made here from the good set.
OFF_LINE='ftpm-measured-boot: off'
ON_LINE='ftpm-measured-boot: on'

# measured_verdicts <name> <rc> <pcr check> <its status> <level status>: the last
# run exited <rc> and printed ten lines, PASS for each check but the two given.
measured_verdicts() {
	local name=$1 rc=$2 pcr=$3 i want lines=()
	expect_rc "$name" "$rc" || return 0
	mapfile -t lines < <(printf '%s\n' "$OUT")
	if [ "${#lines[@]}" -ne 10 ]; then
		fail "$name" "${#lines[@]} lines, want 10; output: $OUT"
		return 0
	fi
	for i in 0 1 2 3 4 5 6 7 8 9; do
		case $i in
		6) want="$4 $pcr: " ;;
		9) want="$5 measured-boot-level: " ;;
		*) want="PASS ${CHECKS[$i]}: " ;;
		esac
		if [[ "${lines[$i]}" != "$want"* ]]; then
			fail "$name" "line $((i + 1)) is '${lines[$i]}', want '$want...'"
			return 0
		fi
	done
	pass "$name"
}

# extend_pcr <dir> <pcr>...: give each PCR of the capture a value other than reset.
extend_pcr() {
	local d=$1 text line pcr
	shift
	text=$(<"$d/pcr-values.txt")
	while IFS= read -r line; do
		for pcr in "$@"; do
			[[ "$line" =~ ^[[:space:]]+${pcr}[[:space:]]*: ]] && line="${line%%0x*}0x$(printf 'A5%.0s' {1..32})"
		done
		printf '%s\n' "$line"
	done <<<"$text" >"$d/pcr-values.txt"
}

m=$(copy_set good); extend_pcr "$m" 0 4; printf '%s\n' "$ON_LINE" >"$m/measured-boot-level.txt"
run "${CHECK[@]}" --measured-boot on "$m"
measured_verdicts "measuring image, --measured-boot on: every check PASS" 0 pcr-measured PASS PASS
check "pcr-measured PASS names the PCRs and the check that judges them" 0 \
	"PASS pcr-measured: PCR 0, 4 extended; make measured-boot-check judges the values" \
	"PASS measured-boot-level: measured-boot-level.txt states '$ON_LINE'"
run "${CHECK[@]}" "$m"
measured_verdicts "measuring image without the option: both checks FAIL" 1 pcr-unextended FAIL FAIL
check "measured-boot-level FAIL names both statements" 1 \
	"FAIL measured-boot-level: measured-boot-level.txt states '$ON_LINE', expected '$OFF_LINE'"
d=$(copy_set good); printf '%s\n' "$ON_LINE" >"$d/measured-boot-level.txt"
run "${CHECK[@]}" --measured-boot on "$d"
measured_verdicts "every PCR at reset with --measured-boot on: pcr-measured FAIL" 1 pcr-measured FAIL PASS
run "${CHECK[@]}" "$d"
measured_verdicts "statement on, PCRs at reset, no option: measured-boot-level FAIL" 1 pcr-unextended PASS FAIL
d=$(copy_set good); extend_pcr "$d" 16; printf '%s\n' "$ON_LINE" >"$d/measured-boot-level.txt"
run "${CHECK[@]}" --measured-boot on "$d"
measured_verdicts "only PCR 16 extended with --measured-boot on: PASS" 0 pcr-measured PASS PASS
d=$(copy_set good); extend_pcr "$d" 23; printf '%s\n' "$ON_LINE" >"$d/measured-boot-level.txt"
run "${CHECK[@]}" --measured-boot on "$d"
measured_verdicts "only PCR 23 extended with --measured-boot on: pcr-measured FAIL" 1 pcr-measured FAIL PASS
d=$(copy_set good); extend_pcr "$d" 0; printf '%s\n' "$OFF_LINE" >"$d/measured-boot-level.txt"
run "${CHECK[@]}" --measured-boot on "$d"
measured_verdicts "statement off with --measured-boot on: measured-boot-level FAIL" 1 pcr-measured PASS FAIL
d=$(copy_set good); extend_pcr "$d" 0
run "${CHECK[@]}" --measured-boot on "$d"
measured_verdicts "missing statement with --measured-boot on: measured-boot-level UNKNOWN" 1 pcr-measured PASS UNKNOWN
check "missing statement: names the file" 1 "UNKNOWN measured-boot-level: measured-boot-level.txt is missing"
d=$(copy_set good); rm "$d/pcr-values.txt"; printf '%s\n' "$ON_LINE" >"$d/measured-boot-level.txt"
run "${CHECK[@]}" --measured-boot on "$d"
measured_verdicts "missing pcr-values.txt with --measured-boot on: pcr-measured UNKNOWN" 1 pcr-measured UNKNOWN PASS
d=$(copy_set good); printf '%s\n' "$OFF_LINE" >"$d/measured-boot-level.txt"
run "${CHECK[@]}" "$d"
measured_verdicts "statement off without the option: every check PASS" 0 pcr-unextended PASS PASS
run "${CHECK[@]}" --measured-boot off "$d"
measured_verdicts "statement off with --measured-boot off: every check PASS" 0 pcr-unextended PASS PASS
run "${CHECK[@]}" --measured-boot off "$FIX/good"
verdicts "--measured-boot off and no statement: the nine checks PASS" 0 PASS PASS PASS PASS PASS PASS PASS PASS PASS

# A statement that is not one of the two lines is UNKNOWN in both modes.
for bad in '' "$ON_LINE" "$ON_LINE"$'\n'"$ON_LINE"$'\n' "$ON_LINE"$'\n'"$OFF_LINE"$'\n' "$OFF_LINE "$'\n' \
	$'ftpm-measured-boot: yes\n' $'cat: ftpm-measured-boot: No such file or directory\n' $'\377\n'; do
	printf '%s' "$bad" >"$m/measured-boot-level.txt"
	run "${CHECK[@]}" --measured-boot on "$m"
	measured_verdicts "statement $(printf '%q' "$bad") with --measured-boot on: UNKNOWN" 1 pcr-measured PASS UNKNOWN
	printf '%s' "$bad" >"$d/measured-boot-level.txt"
	run "${CHECK[@]}" "$d"
	measured_verdicts "statement $(printf '%q' "$bad") without the option: UNKNOWN" 1 pcr-unextended PASS UNKNOWN
done
rm "$d/measured-boot-level.txt"; ln -s absent "$d/measured-boot-level.txt"
run "${CHECK[@]}" "$d"
measured_verdicts "statement a dangling link without the option: UNKNOWN" 1 pcr-unextended PASS UNKNOWN

for bad in yes ON ""; do
	run "${CHECK[@]}" --measured-boot "$bad" "$FIX/good"
	check "--measured-boot '$bad': exit 2" 2 "--measured-boot needs off or on"
done
run "${CHECK[@]}" "$FIX/good" --measured-boot
check "--measured-boot with no value: exit 2" 2 "--measured-boot needs off or on"

printf '%s\n' "$ON_LINE" >"$m/measured-boot-level.txt"
run make -s -C "$ROOT" ftpm-capture-check FTPM_CAPTURE="$m" FTPM_MEASURED_BOOT=on
measured_verdicts "make ftpm-capture-check FTPM_MEASURED_BOOT=on: exit 0" 0 pcr-measured PASS PASS
run env FTPM_MEASURED_BOOT=on make -s -C "$ROOT" ftpm-capture-check FTPM_CAPTURE="$m"
measured_verdicts "FTPM_MEASURED_BOOT=on from the environment: exit 0" 0 pcr-measured PASS PASS
run make -s -C "$ROOT" ftpm-capture-check FTPM_CAPTURE="$m"
check "make ftpm-capture-check on the measuring image without FTPM_MEASURED_BOOT: fails" nonzero \
	"FAIL pcr-unextended:" "FAIL measured-boot-level:"
cp "$FIX/nv-level-rpmb/nv-level.txt" "$m/nv-level.txt"
run make -s -C "$ROOT" ftpm-capture-check FTPM_CAPTURE="$m" FTPM_NV=rpmb FTPM_MEASURED_BOOT=on
measured_verdicts "make ftpm-capture-check with FTPM_NV=rpmb and FTPM_MEASURED_BOOT=on: exit 0" 0 pcr-measured PASS PASS
# shellcheck disable=SC2016 # the dollar sign is the case: it must reach the script as text
run env FTPM_MEASURED_BOOT='$(touch '"$TMP_ROOT"'/ran)' make -s -C "$ROOT" ftpm-capture-check FTPM_CAPTURE="$m"
check "FTPM_MEASURED_BOOT holding a shell command: exit 2" 2 "--measured-boot needs off or on"
if [ -e "$TMP_ROOT/ran" ]; then
	fail "FTPM_MEASURED_BOOT holding a shell command: not run" "the command ran"
else
	pass "FTPM_MEASURED_BOOT holding a shell command: not run"
fi

# --- The make help line names every check the script runs, in its order.
# The names come from the script's checks tuple, so a check added there and
# not to the help line fails here.
names=()
while IFS= read -r line; do
	[[ "$line" =~ ^[[:space:]]+\(\"([a-z0-9-]+)\",[[:space:]] ]] && names+=("${BASH_REMATCH[1]}")
done <"$ROOT/scripts/ftpm-capture-check.py"
help=
while IFS= read -r line; do
	[[ "$line" == "ftpm-capture-check: ## "* ]] && help=$line
done <"$ROOT/Makefile"
if [ "${#names[@]}" -ne "${#CHECKS[@]}" ] || [ "${names[*]}" != "${CHECKS[*]}" ]; then
	fail "the script's checks tuple read back" "got '${names[*]}', want '${CHECKS[*]}'"
elif [ -z "$help" ]; then
	fail "make help line of ftpm-capture-check" "no 'ftpm-capture-check: ## ' line in the Makefile"
else
	rest=$help missing=
	for name in "${names[@]}"; do
		if [[ "$rest" == *"$name"* ]]; then
			rest=${rest#*"$name"}
		else
			missing+=" $name"
		fi
	done
	if [ -n "$missing" ]; then
		fail "make help line names every check in order" "missing or out of order:$missing"
	elif [[ "$help" != *"host-side, no TPM"* ]]; then
		fail "make help line names every check in order" "it no longer says host-side, no TPM"
	else
		pass "make help line names every check in order"
	fi
	if [[ "$help" == *FTPM_MEASURED_BOOT=on*pcr-measured*measured-boot-level* ]]; then
		pass "make help line names the measured boot option and its checks"
	else
		fail "make help line names the measured boot option and its checks" "got: $help"
	fi
fi

finish

#!/usr/bin/env bash
# scripts/ftpm-board-check.py: the ftpm row's board check (ROADMAP "ftpm" (c))
# against fixtures written here at run time, in the layout tpm2-tools 5.7
# prints (tools/tpm2_getcap.c, lib/pcr.c, tools/tpm2_readpublic.c,
# lib/tpm2_util.c). The expected values come from the script's own reading
# of the optee-ftpm recipe (--print-expected); the recipe's SRCREV is read
# here too. EK public areas are made-up hex built from sha256 of seed words,
# not keys. No capture is committed.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

CHK="$ROOT/scripts/ftpm-board-check.py"
RECIPE="$ROOT/platform-image/recipes-security/optee/optee-ftpm_4.10.0.bb"
F="$TMP_ROOT/fx"
mkdir -p "$F"

# The expected values, as the script reads them from the recipe.
run python3 "$CHK" --print-expected
check "--print-expected reads the recipe" 0 "TPM2_PT_MANUFACTURER" "ek-policy"
declare -A EXP
while read -r key raw _; do
	EXP[$key]=$raw
done <<<"$OUT"
srcrev=
while IFS= read -r line; do
	case $line in 'SRCREV_ftpm = "'*) srcrev=${line#*\"} srcrev=${srcrev%\"} ;; esac
done <"$RECIPE"
same_rev() { [ -n "$srcrev" ] && [ "${EXP[optee_ftpm]:-}" = "$srcrev" ]; }
expect "the expected values belong to the recipe's optee_ftpm SRCREV" same_rev

# chars4 <raw>: the ASCII text of a 32-bit property, NUL bytes dropped.
chars4() {
	local v=$(($1)) i b hx s=
	for ((i = 3; i >= 0; i--)); do
		b=$(((v >> (i * 8)) & 255))
		[ "$b" -eq 0 ] && continue
		printf -v hx '%02x' "$b"
		s+=$(printf '%b' "\\x$hx")
	done
	printf '%s' "$s"
}

# hexof <seed> <n>: n*64 made-up hex digits from sha256 of the seed.
hexof() {
	local i out=
	for ((i = 0; i < $2; i++)); do
		out+=$(printf '%s-%s' "$1" "$i" | sha256sum)
		out=${out%% *}
	done
	printf '%s' "$out"
}

# raw4 <text>: the big-endian 32-bit value of up to four ASCII characters.
raw4() {
	local s=$1 v=0 i c
	for ((i = 0; i < 4; i++)); do
		c=0
		[ "$i" -lt "${#s}" ] && printf -v c '%d' "'${s:i:1}"
		v=$((v * 256 + c))
	done
	printf '0x%X' "$v"
}

# fixed <file> <family> <manufacturer> <vendor1> <vendor2> <fw1> <fw2>
fixed() {
	local f=$1
	shift
	local name raws=("$@") names=(FAMILY_INDICATOR MANUFACTURER VENDOR_STRING_1 VENDOR_STRING_2 FIRMWARE_VERSION_1 FIRMWARE_VERSION_2)
	: >"$f"
	for i in "${!names[@]}"; do
		name=${names[$i]}
		printf 'TPM2_PT_%s:\n  raw: %s\n' "$name" "${raws[$i]}" >>"$f"
		case $name in
		FIRMWARE*) ;;
		*) printf '  value: "%s"\n' "$(chars4 "${raws[$i]}")" >>"$f" ;;
		esac
		if [ "$name" = VENDOR_STRING_2 ]; then
			printf 'TPM2_PT_VENDOR_STRING_%s:\n  raw: 0x0\n  value: ""\n' 3 4 >>"$f"
			printf 'TPM2_PT_VENDOR_TPM_TYPE:\n  raw: 0x0\n' >>"$f"
		fi
	done
	printf 'TPM2_PT_PCR_COUNT:\n  raw: 0x18\n' >>"$f"
}

# pcrs <file> <bank>=<last PCR>...: banks with PCRs 0..last.
pcrs() {
	local f=$1 b list
	shift
	echo "selected-pcrs:" >"$f"
	for b in "$@"; do
		list=$(seq -s ', ' 0 "${b#*=}")
		printf '  - %s: [ %s ]\n' "${b%=*}" "$list" >>"$f"
	done
}

# ek <file> <seed> <type rsa|ecc> [type raw]: a tpm2_readpublic public area.
ek() {
	local f=$1 seed=$2 kind=$3 typeraw=${4:-}
	local name
	name="000b$(hexof "$seed-name" 1)"
	if [ -z "$typeraw" ]; then
		typeraw=0x23
		[ "$kind" = ecc ] || typeraw=0x1
	fi
	{
		printf 'name: %s\nqualified name: %s\n' "$name" "000b$(hexof "$seed-qn" 1)"
		printf 'name-alg:\n  value: sha256\n  raw: 0xb\n'
		printf 'attributes:\n  value: fixedtpm|fixedparent|sensitivedataorigin|adminwithpolicy|restricted|decrypt\n  raw: %s\n' "${EXP[ek-attributes]}"
		printf 'type:\n  value: %s\n  raw: %s\n' "$kind" "$typeraw"
		if [ "$kind" = rsa ]; then
			printf 'exponent: 65537\nbits: 2048\n'
			printf 'scheme:\n  value: null\n  raw: 0x10\nscheme-halg:\n  value: (null)\n  raw: 0x0\n'
		else
			printf 'curve-id:\n  value: NIST p256\n  raw: 0x3\n'
			printf 'kdfa-alg:\n  value: null\n  raw: 0x10\nkdfa-halg:\n  value: (null)\n  raw: 0x0\n'
			printf 'scheme:\n  value: null\n  raw: 0x10\nscheme-halg:\n  value: (null)\n  raw: 0x0\n'
		fi
		printf 'sym-alg:\n  value: aes\n  raw: 0x6\nsym-mode:\n  value: cfb\n  raw: 0x43\nsym-keybits: 128\n'
		if [ "$kind" = rsa ]; then
			printf 'rsa: %s\n' "$(hexof "$seed-rsa" 8)"
		else
			printf 'x: %s\ny: %s\n' "$(hexof "$seed-x" 1)" "$(hexof "$seed-y" 1)"
		fi
		printf 'authorization policy: %s\n' "${EXP[ek-policy]}"
	} >"$f"
}

good_fixed() {
	fixed "$1" "${EXP[TPM2_PT_FAMILY_INDICATOR]}" "${EXP[TPM2_PT_MANUFACTURER]}" \
		"${EXP[TPM2_PT_VENDOR_STRING_1]}" "${EXP[TPM2_PT_VENDOR_STRING_2]}" \
		"${EXP[TPM2_PT_FIRMWARE_VERSION_1]}" "${EXP[TPM2_PT_FIRMWARE_VERSION_2]}"
}

good_fixed "$F/fixed"
pcrs "$F/pcrs" sha1=23 sha256=23
ek "$F/ek" board rsa
cp "$F/ek" "$F/ek-again"

# chk <fixed> <pcrs> <ek> [more args]: run the checker.
chk() {
	run python3 "$CHK" --getcap-fixed "$1" --getcap-pcrs "$2" --ek "$3" "${@:4}"
}

chk "$F/fixed" "$F/pcrs" "$F/ek" --ek-after-reboot "$F/ek-again"
check "a good capture with the same EK after the reboot passes" 0 \
	"PASS family:" "PASS manufacturer:" "PASS firmware:" "PASS pcr-sha256:" "INFO pcr-sha1:" \
	"PASS ek-handle: 0x81010001" "PASS ek-present:" "PASS ek-template: EK template L-1 RSA 2048" \
	"PASS ek-persistence:" "SUMMARY ftpm-board: PASS"
expect "a full pass names no skip" test "${OUT/skipped/}" = "$OUT"

chk "$F/fixed" "$F/pcrs" "$F/ek"
check "without the after-reboot capture the persistence check is skipped, named in SUMMARY" 0 \
	"SKIP ek-persistence:" "SUMMARY ftpm-board: PASS (skipped: ek-persistence)"
expect "a missing after-reboot capture never passes ek-persistence" test "${OUT/PASS ek-persistence/}" = "$OUT"

ek "$F/ek-ecc" board ecc
chk "$F/fixed" "$F/pcrs" "$F/ek-ecc" --ek-type ecc --ek-handle 0x81010002
check "an L-2 ECC EK passes with --ek-type ecc" 0 "PASS ek-template: EK template L-2 ECC NIST P256"

printf -- '- 0x81000001\n- 0x81010001\n' >"$F/handles"
chk "$F/fixed" "$F/pcrs" "$F/ek" --getcap-handles "$F/handles"
check "the EK handle listed persistent passes" 0 "PASS ek-handle: 0x81010001 is listed persistent"

# Mutants, each one fault.
fixed "$F/family12" 0x312E3200 "${EXP[TPM2_PT_MANUFACTURER]}" "${EXP[TPM2_PT_VENDOR_STRING_1]}" \
	"${EXP[TPM2_PT_VENDOR_STRING_2]}" "${EXP[TPM2_PT_FIRMWARE_VERSION_1]}" "${EXP[TPM2_PT_FIRMWARE_VERSION_2]}"
chk "$F/family12" "$F/pcrs" "$F/ek"
check "family 1.2 fails" 1 "FAIL family: TPM2_PT_FAMILY_INDICATOR is '1.2'" "SUMMARY ftpm-board: FAIL"

fixed "$F/other-maker" "${EXP[TPM2_PT_FAMILY_INDICATOR]}" "$(raw4 IFX)" "$(raw4 SLB9)" "$(raw4 '670 ')" \
	"${EXP[TPM2_PT_FIRMWARE_VERSION_1]}" "${EXP[TPM2_PT_FIRMWARE_VERSION_2]}"
chk "$F/other-maker" "$F/pcrs" "$F/ek"
check "another manufacturer fails and is named" 1 "FAIL manufacturer: answered by manufacturer 'IFX'" "'SLB9'"

fixed "$F/other-vendor" "${EXP[TPM2_PT_FAMILY_INDICATOR]}" "${EXP[TPM2_PT_MANUFACTURER]}" "$(raw4 'xCG ')" \
	"${EXP[TPM2_PT_VENDOR_STRING_2]}" "${EXP[TPM2_PT_FIRMWARE_VERSION_1]}" "${EXP[TPM2_PT_FIRMWARE_VERSION_2]}"
chk "$F/other-vendor" "$F/pcrs" "$F/ek"
check "the right manufacturer with another vendor string fails" 1 "FAIL manufacturer:" "'xCG '"

fixed "$F/other-fw" "${EXP[TPM2_PT_FAMILY_INDICATOR]}" "${EXP[TPM2_PT_MANUFACTURER]}" "${EXP[TPM2_PT_VENDOR_STRING_1]}" \
	"${EXP[TPM2_PT_VENDOR_STRING_2]}" "$(printf '0x%X' $((EXP[TPM2_PT_FIRMWARE_VERSION_1] + 1)))" "${EXP[TPM2_PT_FIRMWARE_VERSION_2]}"
chk "$F/other-fw" "$F/pcrs" "$F/ek"
check "another firmware version fails" 1 "FAIL firmware:" "is not optee_ftpm 4.10.0's"

pcrs "$F/no-sha256" sha1=23
chk "$F/fixed" "$F/no-sha256" "$F/ek"
check "no sha256 bank fails" 1 "FAIL pcr-sha256: no sha256 bank"

pcrs "$F/sha256-23" sha1=23 sha256=22
chk "$F/fixed" "$F/sha256-23" "$F/ek"
check "a sha256 bank with 23 PCRs fails" 1 "FAIL pcr-sha256: sha256 bank has 23 of 24 PCRs, missing 23"

printf 'selected-pcrs:\n  - sha256: [ ]\n' >"$F/empty-bank"
chk "$F/fixed" "$F/empty-bank" "$F/ek"
check "an empty sha256 bank fails" 1 "FAIL pcr-sha256: sha256 bank present but no PCR allocated"

: >"$F/ek-missing"
chk "$F/fixed" "$F/pcrs" "$F/ek-missing"
check "the EK missing fails, and says createek needs a go-ahead" 1 "FAIL ek-present:" "needs the coordinator's go-ahead"

printf 'ERROR: Esys_ReadPublic(0x18B) - tpm:handle(1):the handle is not correct for the use\n' >"$F/ek-error"
chk "$F/fixed" "$F/pcrs" "$F/ek-error"
check "a readpublic error in place of the EK fails as missing" 1 "FAIL ek-present:"

ek "$F/ek-ecc-in-rsa" board ecc
chk "$F/fixed" "$F/pcrs" "$F/ek-ecc-in-rsa"
check "an ECC key where the RSA EK is expected fails" 1 "FAIL ek-template:" "type 0x23, want 0x1"

ek "$F/ek-keyedhash" board rsa 0x8
chk "$F/fixed" "$F/pcrs" "$F/ek-keyedhash"
check "an EK of the wrong type fails" 1 "FAIL ek-template:" "type 0x8, want 0x1"

ek "$F/ek-user" board rsa
text=$(<"$F/ek-user")
printf '%s\n' "${text/raw: 0x300b2/raw: 0x300f2}" >"$F/ek-user"
chk "$F/fixed" "$F/pcrs" "$F/ek-user"
check "EK attributes with userWithAuth fail" 1 "FAIL ek-template:" "attributes 0x300f2, want 0x300b2"

ek "$F/ek-rebooted" reflashed rsa
chk "$F/fixed" "$F/pcrs" "$F/ek" --ek-after-reboot "$F/ek-rebooted"
check "an EK that differs after the reboot fails" 1 "FAIL ek-persistence:" "NV lost or reset" "name"

chk "$F/fixed" "$F/pcrs" "$F/ek" --ek-after-reboot "$F/ek-missing"
check "no EK after the reboot fails" 1 "FAIL ek-persistence: no EK after the reboot: NV lost or reset"

chk "$F/fixed" "$F/pcrs" "$F/ek" --ek-handle 0x81000001
check "a handle outside the endorsement range fails" 1 "FAIL ek-handle: 0x81000001 is outside"

printf -- '- 0x81000001\n' >"$F/handles-no-ek"
chk "$F/fixed" "$F/pcrs" "$F/ek" --getcap-handles "$F/handles-no-ek"
check "the EK handle absent from the persistent handles fails" 1 "FAIL ek-handle: 0x81010001 is not in the persistent handles"

# Input it cannot parse, and usage errors: exit 2.
printf 'TPM2_PT_FAMILY_INDICATOR: {{{\n  - [\n' >"$F/bad-yaml"
chk "$F/bad-yaml" "$F/pcrs" "$F/ek"
check "unparsable properties-fixed YAML exits 2" 2 "ftpm-board-check:"

printf 'selected-pcrs:\n  - sha256: 0, 1\n' >"$F/bad-pcrs"
chk "$F/fixed" "$F/bad-pcrs" "$F/ek"
check "unparsable pcrs YAML exits 2" 2 "not a PCR bank line"

printf 'name: 000b00\n  raw: [\ntype:\n  raw: zz\n' >"$F/bad-ek"
chk "$F/fixed" "$F/pcrs" "$F/bad-ek"
check "unparsable readpublic YAML exits 2" 2 "ftpm-board-check:"

printf 'selected-pcrs:\n  - sha256: [ 0 ]\n' >"$F/pcrs-as-fixed"
chk "$F/pcrs-as-fixed" "$F/pcrs" "$F/ek"
check "the wrong capture in --getcap-fixed exits 2" 2 "ftpm-board-check:"

chk "$F/fixed" "$F/pcrs" "$F/missing-file"
check "a missing capture exits 2" 2 "ftpm-board-check:"

run python3 "$CHK"
check "no argument exits 2" 2 "--getcap-fixed --getcap-pcrs --ek required"

run python3 "$CHK" --getcap-fixed "$F/fixed" --no-such-option
check "an unknown option exits 2" 2 "usage:"

chk "$F/fixed" "$F/pcrs" "$F/ek" --ek-handle zz
check "a handle that is not hex exits 2" 2 "is not hex"

run python3 "$CHK" --help
check "--help exits 0" 0 "usage: ftpm-board-check.py" "--ek-after-reboot"

for v in ftpm mstpm; do
	: >"$F/recipe-$v"
	while IFS= read -r line; do
		case $line in "SRCREV_$v = "*) line="SRCREV_$v = \"$(hexof "$v" 1 | cut -c1-40)\"" ;; esac
		printf '%s\n' "$line" >>"$F/recipe-$v"
	done <"$RECIPE"
	chk "$F/fixed" "$F/pcrs" "$F/ek" --recipe "$F/recipe-$v"
	check "a recipe that pins another $v revision exits 2" 2 "ftpm-board-check:"
done

finish

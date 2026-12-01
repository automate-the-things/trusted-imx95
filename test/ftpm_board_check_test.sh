#!/usr/bin/env bash
# scripts/ftpm-board-check.py: the ftpm row's board check (ROADMAP "ftpm" (c))
# against fixtures written here at run time, in the layout tpm2-tools 5.7
# prints (tools/tpm2_getcap.c, lib/pcr.c, tools/tpm2_readpublic.c,
# lib/tpm2_util.c). The fixtures are built from an oracle written here from
# the pinned sources and the EK Credential Profile (PolicyA recomputed with
# sha256sum and held to the published digest), and the script's own expected
# values (--print-expected) are compared with it; the recipe's SRCREV is read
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

# hexbin <hex>: the bytes the hex digits spell, on stdout.
hexbin() {
	local h=$1 i
	for ((i = 0; i < ${#h}; i += 2)); do printf '%b' "\\x${h:i:2}"; done
}

# policysecret <handle hex>: the SHA-256 policy digest of one
# TPM2_PolicySecret(<handle>) with an empty policyRef, from the empty digest:
# PolicyUpdate extends TPM_CC_PolicySecret (0x151) and the handle's name, then
# the policyRef (TPM 2.0 Library Part 3, TPM2_PolicySecret and PolicyUpdate).
# Computed here with sha256sum, apart from the script's Python.
policysecret() {
	local d
	d=$(hexbin "$(printf '%064d' 0)00000151$1" | sha256sum)
	d=$(hexbin "${d%% *}" | sha256sum)
	printf '%s' "${d%% *}"
}

# The oracle the fixtures are built from: the pinned values written here from
# their sources, not read from the script, so a wrong constant or digest in the
# script fails the comparisons below and every capture built from these.
#   family "2.0": ms-tpm-20-ref 98b60a4 TpmTypes.h:291 (SPEC_FAMILY)
#   manufacturer "MSFT", vendor strings "SSE ", "fTPM", "", "", firmware
#   versions: ms-tpm-20-ref 98b60a4 VendorString.h:43, :59-62, :79, :84
#   EK attributes 0x300b2 (fixedTPM fixedParent sensitiveDataOrigin
#   adminWithPolicy restricted decrypt): EK Credential Profile V2.5 R2 B.3.3
#   PolicyA, PolicySecret(TPM_RH_ENDORSEMENT 0x4000000B): the same profile,
#   B.3.2, whose published SHA-256 digest is the literal below.
declare -A ORC=(
	[TPM2_PT_FAMILY_INDICATOR]=0x322E3000
	[TPM2_PT_MANUFACTURER]=0x4D534654
	[TPM2_PT_VENDOR_STRING_1]=0x53534520
	[TPM2_PT_VENDOR_STRING_2]=0x6654504D
	[TPM2_PT_VENDOR_STRING_3]=0x0
	[TPM2_PT_VENDOR_STRING_4]=0x0
	[TPM2_PT_FIRMWARE_VERSION_1]=0x20180710
	[TPM2_PT_FIRMWARE_VERSION_2]=0x00105300
	[ek-attributes]=0x300b2
)
ORC[ek-policy]=$(policysecret 4000000b)
policy_a_published=837197674484b3f81a90cc8d46a5d724fd52d76e06520b64f2a1da1b331469aa
expect "PolicyA computed here is the EK Credential Profile's published digest" \
	test "${ORC[ek-policy]}" = "$policy_a_published"
expect "the oracle's text values read MSFT / SSE / fTPM" \
	test "$(chars4 "${ORC[TPM2_PT_MANUFACTURER]}")/$(chars4 "${ORC[TPM2_PT_VENDOR_STRING_1]}")/$(chars4 "${ORC[TPM2_PT_VENDOR_STRING_2]}")" = "MSFT/SSE /fTPM"

# same_as_oracle <key>: the script's expected value equals the oracle's.
same_as_oracle() {
	local a=${EXP[$1]:-} b=${ORC[$1]}
	[ -n "$a" ] || return 1
	case $1 in
	ek-policy) [ "${a,,}" = "$b" ] ;;
	*) [ $((a)) -eq $((b)) ] ;;
	esac
}
for key in "${!ORC[@]}"; do
	expect "the script's $key is the oracle's ${ORC[$key]}" same_as_oracle "$key"
done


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
		printf 'attributes:\n  value: fixedtpm|fixedparent|sensitivedataorigin|adminwithpolicy|restricted|decrypt\n  raw: %s\n' "${ORC[ek-attributes]}"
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
		printf 'authorization policy: %s\n' "${ORC[ek-policy]}"
	} >"$f"
}

good_fixed() {
	fixed "$1" "${ORC[TPM2_PT_FAMILY_INDICATOR]}" "${ORC[TPM2_PT_MANUFACTURER]}" \
		"${ORC[TPM2_PT_VENDOR_STRING_1]}" "${ORC[TPM2_PT_VENDOR_STRING_2]}" \
		"${ORC[TPM2_PT_FIRMWARE_VERSION_1]}" "${ORC[TPM2_PT_FIRMWARE_VERSION_2]}"
}

# fixed_full <file> [nested]: every property tpm2-tools 5.7 prints for
# properties-fixed, in its order and layout (tools/tpm2_getcap.c:259-267,
# 320-513: TPM2_PT_LEVEL's raw in decimal, TPM2_PT_REVISION's value a float,
# TPM2_PT_MEMORY raw only, TPM2_PT_MODES raw then a value line per flag). The
# pinned values are the oracle's; the rest are made up. With "nested", lines
# indented four spaces are added under fields, flags and a decoy raw among
# them, as another tpm2-tools layout might print them.
fixed_full() {
	local f=$1 nested=${2:-} p
	{
		printf 'TPM2_PT_FAMILY_INDICATOR:\n  raw: %s\n  value: "%s"\n' \
			"${ORC[TPM2_PT_FAMILY_INDICATOR]}" "$(chars4 "${ORC[TPM2_PT_FAMILY_INDICATOR]}")"
		[ -n "$nested" ] && printf '    raw: 0x312E3200\n'
		printf 'TPM2_PT_LEVEL:\n  raw: 0\nTPM2_PT_REVISION:\n  raw: 0x8A\n  value: 1.38\n'
		printf 'TPM2_PT_DAY_OF_YEAR:\n  raw: 0x0\nTPM2_PT_YEAR:\n  raw: 0x0\n'
		for p in MANUFACTURER VENDOR_STRING_1 VENDOR_STRING_2 VENDOR_STRING_3 VENDOR_STRING_4; do
			printf 'TPM2_PT_%s:\n  raw: %s\n  value: "%s"\n' "$p" "${ORC[TPM2_PT_$p]}" "$(chars4 "${ORC[TPM2_PT_$p]}")"
		done
		printf 'TPM2_PT_VENDOR_TPM_TYPE:\n  raw: 0x0\n'
		printf 'TPM2_PT_FIRMWARE_VERSION_1:\n  raw: %s\n' "${ORC[TPM2_PT_FIRMWARE_VERSION_1]}"
		printf 'TPM2_PT_FIRMWARE_VERSION_2:\n  raw: %s\n' "${ORC[TPM2_PT_FIRMWARE_VERSION_2]}"
		for p in INPUT_BUFFER=0x400 HR_TRANSIENT_MIN=0x3 HR_PERSISTENT_MIN=0x7 HR_LOADED_MIN=0x3 \
			ACTIVE_SESSIONS_MAX=0x40 PCR_COUNT=0x18 PCR_SELECT_MIN=0x3 CONTEXT_GAP_MAX=0xFFFF \
			NV_COUNTERS_MAX=0x0 NV_INDEX_MAX=0x800 MEMORY=0x6 CLOCK_UPDATE=0x1000 CONTEXT_HASH=0xB \
			CONTEXT_SYM=0x6 CONTEXT_SYM_SIZE=0x100 ORDERLY_COUNT=0xFF MAX_COMMAND_SIZE=0x1000 \
			MAX_RESPONSE_SIZE=0x1000 MAX_DIGEST=0x40 MAX_OBJECT_CONTEXT=0x714 MAX_SESSION_CONTEXT=0x148 \
			PS_FAMILY_INDICATOR=0x1 PS_LEVEL=0x0 PS_REVISION=0x0 PS_DAY_OF_YEAR=0x0 PS_YEAR=0x0 \
			SPLIT_MAX=0x80 TOTAL_COMMANDS=0x71 LIBRARY_COMMANDS=0x68 VENDOR_COMMANDS=0x0 NV_BUFFER_MAX=0x400; do
			printf 'TPM2_PT_%s:\n  raw: %s\n' "${p%%=*}" "${p#*=}"
			if [ -n "$nested" ] && [ "${p%%=*}" = MEMORY ]; then
				printf '  value:\n    sharedNV\n    objectCopiedToRam\n    - sharedRAM: clear\n'
			fi
		done
		printf 'TPM2_PT_MODES:\n  raw: 0x1\n  value: TPMA_MODES_FIPS_140_2\n'
		[ -n "$nested" ] && printf '    TPMA_MODES_FIPS_140_2: set\n'
	} >"$f"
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
check "without the after-reboot capture the run is INCOMPLETE, exit 3, never a pass" 3 \
	"SKIP ek-persistence:" "SUMMARY ftpm-board: INCOMPLETE (skipped: ek-persistence)"
expect "a missing after-reboot capture never passes ek-persistence" test "${OUT/PASS ek-persistence/}" = "$OUT"
expect "a missing after-reboot capture never prints SUMMARY PASS" test "${OUT/ftpm-board: PASS/}" = "$OUT"

fixed "$F/family12" 0x312E3200 "${ORC[TPM2_PT_MANUFACTURER]}" "${ORC[TPM2_PT_VENDOR_STRING_1]}" \
	"${ORC[TPM2_PT_VENDOR_STRING_2]}" "${ORC[TPM2_PT_FIRMWARE_VERSION_1]}" "${ORC[TPM2_PT_FIRMWARE_VERSION_2]}"
chk "$F/family12" "$F/pcrs" "$F/ek"
check "a fail outranks a skip: FAIL, exit 1" 1 "SUMMARY ftpm-board: FAIL (failed: family; skipped: ek-persistence)"

ek "$F/ek-ecc" board ecc
chk "$F/fixed" "$F/pcrs" "$F/ek-ecc" --ek-type ecc --ek-handle 0x81010002 --ek-after-reboot "$F/ek-ecc"
check "an L-2 ECC EK passes with --ek-type ecc" 0 "PASS ek-template: EK template L-2 ECC NIST P256" \
	"SUMMARY ftpm-board: PASS"

printf -- '- 0x81000001\n- 0x81010001\n' >"$F/handles"
chk "$F/fixed" "$F/pcrs" "$F/ek" --getcap-handles "$F/handles" --ek-after-reboot "$F/ek-again"
check "the EK handle listed persistent passes" 0 "PASS ek-handle: 0x81010001 is listed persistent" \
	"SUMMARY ftpm-board: PASS"

fixed_full "$F/fixed-full"
chk "$F/fixed-full" "$F/pcrs" "$F/ek" --ek-after-reboot "$F/ek-again"
check "a complete tpm2-tools 5.7 properties-fixed capture passes" 0 "PASS family:" "PASS manufacturer:" \
	"PASS firmware:" "INFO pcr-count: TPM2_PT_PCR_COUNT 24" "SUMMARY ftpm-board: PASS"

fixed_full "$F/fixed-nested" nested
chk "$F/fixed-nested" "$F/pcrs" "$F/ek" --ek-after-reboot "$F/ek-again"
check "nested display lines are skipped and never replace a property's raw" 0 \
	"PASS family: TPM2_PT_FAMILY_INDICATOR is 2.0" "PASS manufacturer:" "SUMMARY ftpm-board: PASS"

# Mutants, each one fault.
fixed "$F/family12" 0x312E3200 "${ORC[TPM2_PT_MANUFACTURER]}" "${ORC[TPM2_PT_VENDOR_STRING_1]}" \
	"${ORC[TPM2_PT_VENDOR_STRING_2]}" "${ORC[TPM2_PT_FIRMWARE_VERSION_1]}" "${ORC[TPM2_PT_FIRMWARE_VERSION_2]}"
chk "$F/family12" "$F/pcrs" "$F/ek"
check "family 1.2 fails" 1 "FAIL family: TPM2_PT_FAMILY_INDICATOR is '1.2'" "SUMMARY ftpm-board: FAIL"

fixed "$F/other-maker" "${ORC[TPM2_PT_FAMILY_INDICATOR]}" "$(raw4 IFX)" "$(raw4 SLB9)" "$(raw4 '670 ')" \
	"${ORC[TPM2_PT_FIRMWARE_VERSION_1]}" "${ORC[TPM2_PT_FIRMWARE_VERSION_2]}"
chk "$F/other-maker" "$F/pcrs" "$F/ek"
check "another manufacturer fails and is named" 1 "FAIL manufacturer: answered by manufacturer 'IFX'" "'SLB9'"

fixed "$F/other-vendor" "${ORC[TPM2_PT_FAMILY_INDICATOR]}" "${ORC[TPM2_PT_MANUFACTURER]}" "$(raw4 'xCG ')" \
	"${ORC[TPM2_PT_VENDOR_STRING_2]}" "${ORC[TPM2_PT_FIRMWARE_VERSION_1]}" "${ORC[TPM2_PT_FIRMWARE_VERSION_2]}"
chk "$F/other-vendor" "$F/pcrs" "$F/ek"
check "the right manufacturer with another vendor string fails" 1 "FAIL manufacturer:" "'xCG '"

fixed "$F/other-fw" "${ORC[TPM2_PT_FAMILY_INDICATOR]}" "${ORC[TPM2_PT_MANUFACTURER]}" "${ORC[TPM2_PT_VENDOR_STRING_1]}" \
	"${ORC[TPM2_PT_VENDOR_STRING_2]}" "$(printf '0x%X' $((ORC[TPM2_PT_FIRMWARE_VERSION_1] + 1)))" "${ORC[TPM2_PT_FIRMWARE_VERSION_2]}"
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

# PolicySecret(TPM_RH_OWNER 0x40000001) in place of PolicyA: a policy digest of
# the right shape for the wrong hierarchy.
ek "$F/ek-owner-policy" board rsa
text=$(<"$F/ek-owner-policy")
printf '%s\n' "${text/authorization policy: ${ORC[ek-policy]}/authorization policy: $(policysecret 40000001)}" >"$F/ek-owner-policy"
expect "the wrong-policy fixture carries another digest" test "$(<"$F/ek-owner-policy")" != "$text"
chk "$F/fixed" "$F/pcrs" "$F/ek-owner-policy" --ek-after-reboot "$F/ek-owner-policy"
check "an EK whose policy is not PolicyA fails" 1 "FAIL ek-template:" \
	"authorization policy is not PolicySecret(TPM_RH_ENDORSEMENT)" "SUMMARY ftpm-board: FAIL"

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

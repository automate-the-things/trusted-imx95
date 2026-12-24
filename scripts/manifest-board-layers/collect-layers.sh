#!/usr/bin/env bash
# collect-layers.sh: writes the capture directory of the attestation-manifest
# layers for one verifier nonce (docs/plans/762.md, "The capture directory").
# It runs on the board, reads only, and verifies nothing.
#
#   $COLLECT_EVIDENCE_CMD  runs scripts/device-lifecycle/collect-evidence.sh, which
#                          runs $ELE_ATTEST_CMD. Neither has a default.
#   --quote-key            the key that signs the quote: a persistent handle or a
#                          context file. The key must exist; none is created here.
#   --pcrs                 the registers to quote, such as sha256:0,1,2+sha1:10.
#   --ek-cert              the file that holds the EK certificate, in DER.
#
# The TPM commands issued here are tpm2_quote and tpm2_readpublic only. The two
# fuse readings of a capture are the operator's: this script writes the other ten
# files. Exit 0 when OUT_DIR is written, 2 for a refused argument, 1 for a failed
# step; a run that fails leaves no directory.
set -euo pipefail
# The ranges in the patterns below are ASCII ranges.
LC_ALL=C
umask 077

usage="usage: collect-layers.sh --nonce HEX32 --response-version N --ek-handle 0x81HHHHHH --ek-template NAME --quote-key CONTEXT --pcrs SELECTION --ek-cert FILE [--event-log PATH] [--ima-list PATH] -o OUT_DIR"

refuse() {
	echo "collect-layers: $*" >&2
	exit 2
}

failed() {
	echo "collect-layers: step failed: $*; no capture was written" >&2
	exit 1
}

nonce='' version='' handle='' template='' key='' pcrs='' cert='' out=''
event_log=/sys/kernel/security/tpm0/binary_bios_measurements
ima_list=/sys/kernel/security/ima/binary_runtime_measurements
while [ $# -gt 0 ]; do
	case "$1" in
	--nonce | --response-version | --ek-handle | --ek-template | --quote-key | --pcrs | --ek-cert | --event-log | --ima-list | -o)
		[ $# -ge 2 ] || refuse "$1 needs a value"
		# args.txt holds one argument per line.
		[[ "$2" != *[[:cntrl:]]* ]] || refuse "$1: a control character in the value"
		case "$1" in
		--nonce) nonce=$2 ;;
		--response-version) version=$2 ;;
		--ek-handle) handle=$2 ;;
		--ek-template) template=$2 ;;
		--quote-key) key=$2 ;;
		--pcrs) pcrs=$2 ;;
		--ek-cert) cert=$2 ;;
		--event-log) event_log=$2 ;;
		--ima-list) ima_list=$2 ;;
		-o) out=$2 ;;
		esac
		shift 2
		;;
	*) refuse "$usage" ;;
	esac
done

for value in "$nonce" "$version" "$handle" "$template" "$key" "$pcrs" "$cert" "$out"; do
	[ -n "$value" ] || refuse "$usage"
done
[ -n "${ELE_ATTEST_CMD:-}" ] || refuse "ELE_ATTEST_CMD is not set (no default)"
[ -n "${COLLECT_EVIDENCE_CMD:-}" ] || refuse "COLLECT_EVIDENCE_CMD is not set (no default)"
export ELE_ATTEST_CMD

[[ "$nonce" =~ ^[0-9a-f]{32}$ ]] || refuse "--nonce must be 32 lowercase hex digits"
[[ "$version" =~ ^[23]$ ]] || refuse "--response-version must be 2 or 3 (decimal)"
persistent='^0x81[0-9a-fA-F]{6}$'
[[ "$handle" =~ $persistent ]] || refuse "--ek-handle must be in 0x81000000-0x81FFFFFF"
[[ "$template" =~ ^[A-Za-z0-9._-]{1,64}$ ]] || refuse "--ek-template must match [A-Za-z0-9._-]{1,64}"
register='([0-9]|1[0-9]|2[0-3])'
bank="(sha1|sha256|sha384|sha512|sha3_256|sha3_384|sha3_512):$register(,$register)*"
[[ "$pcrs" =~ ^$bank(\+$bank)*$ ]] || refuse "--pcrs must name banks and registers 0 to 23, such as sha256:0,1,2"

# readable NAME PATH: a file this run can read. The kernel's lists show size 0 until
# they are read, so emptiness is judged on the copies.
readable() {
	[ -f "$2" ] && [ -r "$2" ] || refuse "$1: $2 is not a readable file"
}
[[ "$key" =~ $persistent ]] || readable --quote-key "$key"
readable --ek-cert "$cert"
readable --event-log "$event_log"
readable --ima-list "$ima_list"

while [[ "$out" == */ && "$out" != / ]]; do out=${out%/}; done
[ ! -e "$out" ] && [ ! -L "$out" ] || refuse "$out exists; -o names a new directory"
parent=$(dirname -- "$out")
[ -d "$parent" ] || refuse "$parent is not a directory"

tmp=
trap '[ -z "$tmp" ] || rm -rf -- "$tmp"' EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
tmp=$(mktemp -d "$parent/.$(basename -- "$out").XXXXXX") || failed "a temporary directory beside $out"

# written STEP FILE...: the step wrote every file, none of them empty.
written() {
	local step=$1 f
	shift
	for f in "$@"; do [ -s "$tmp/$f" ] || failed "$step ($f is missing or empty)"; done
}

# 1. The enclave attestation and the EK public area.
# shellcheck disable=SC2086 # the command may carry its own arguments
$COLLECT_EVIDENCE_CMD --nonce "$nonce" --response-version "$version" --ek-handle "$handle" \
	--ek-template "$template" -o "$tmp/bundle.json" >/dev/null || failed "the evidence bundle"
written "the evidence bundle" bundle.json

# 2. The quote over the nonce, then the public area of its key. "-F
# serialized" is the layout manifest-evidence-capture-check.py reads, confirmed by a
# run of tpm2_quote 5.7 with a software TPM; its command is recorded in
# test/manifest_evidence_capture_check_test.sh. That command passes no -f, so
# "-f tss" is not confirmed by a run.
tpm2_quote -c "$key" -l "$pcrs" -q "$nonce" -m "$tmp/quote.msg" -s "$tmp/quote.sig" -f tss \
	-o "$tmp/quote.pcrs" -F serialized >/dev/null || failed "tpm2_quote"
written "tpm2_quote" quote.msg quote.sig quote.pcrs
tpm2_readpublic -c "$key" -f tss -o "$tmp/ak.pub" >/dev/null || failed "tpm2_readpublic of the quoting key"
written "tpm2_readpublic of the quoting key" ak.pub

# 3. The two lists. They only grow, so a copy made after the quote has a prefix that
# replays to the quoted registers. A copy made before could lack a quoted entry.
cat -- "$event_log" >"$tmp/event-log.raw" || failed "the copy of the event log"
written "the copy of the event log" event-log.raw
cat -- "$ima_list" >"$tmp/ima-list.raw" || failed "the copy of the IMA list"
written "the copy of the IMA list" ima-list.raw

# 4. The certificate, the nonce and the arguments.
cat -- "$cert" >"$tmp/ek-cert.der" || failed "the copy of the EK certificate"
written "the copy of the EK certificate" ek-cert.der
printf '%s\n' "$nonce" >"$tmp/nonce.hex" || failed "nonce.hex"
printf '%s\n' "response_version=$version" "ek_handle=$handle" "ek_template=$template" "quote_key=$key" \
	"pcrs=$pcrs" "ek_cert=$cert" "event_log=$event_log" "ima_list=$ima_list" >"$tmp/args.txt" || failed "args.txt"

# 5. Publish. mv -T never moves into a directory, but it replaces an empty one.
[ ! -e "$out" ] && [ ! -L "$out" ] || failed "the rename ($out appeared during the run)"
mv -T -- "$tmp" "$out" || failed "the rename to $out"
tmp=
echo "collect-layers: wrote $out (add fuses-before.txt and fuses-after.txt)"

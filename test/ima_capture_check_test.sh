#!/usr/bin/env bash
# scripts/ima-capture-check.py: the host-side check of a board's IMA capture
# (#284, slice 2 of docs/plans/284.md). Every capture here is synthetic and
# written at run time from the repository's own expected values; no board.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

cd "$ROOT" || exit 1
CHK=scripts/ima-capture-check.py
T=$TMP_ROOT

rnd() { od -An -N16 -tx1 /dev/urandom | tr -d ' \n'; }
sha() { python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$1"; }
zeros() { local i s=''; for ((i = 0; i < $1; i++)); do s="${s}0"; done; printf '%s\n' "$s"; }

# The built root file system and its manifest.
R=$T/rootfs
mkdir -p "$R/usr/bin" "$R/etc/xkms"
printf 'xkmsd %s\n' "$(rnd)" >"$R/usr/bin/xkmsd"
printf 'listen: %s\n' "$(rnd)" >"$R/etc/xkms/xkmsd.yaml"
python3 -I scripts/ima-log-check.py manifest "$R" >"$T/manifest" || exit 1
# The edited program the board ran from tmpfs (not in the manifest).
EDIT=/run/ima-edit/xkmsd
printf 'edited %s\n' "$(rnd)" >"$T/edited"
other=$T/other
printf 'other %s\n' "$(rnd)" >"$other"

# An ima-ng list generator, independent of the checkers: sha1 template
# digests, sha256 file hashes. Arguments: ASCII BINARY [--bad-digest N] ENTRY...
# with ENTRY boot_aggregate or PATH=FILE.
cat >"$T/gen.py" <<'EOF'
import hashlib, struct, sys
asc_path, bin_path, *rest = sys.argv[1:]
bad = 0
if rest[:1] == ["--bad-digest"]:
    bad, rest = int(rest[1]), rest[2:]
asc, binv = [], b""
for i, spec in enumerate(rest, 1):
    if spec == "boot_aggregate":
        path, fd = spec, bytes(32)
    else:
        path, _, src = spec.partition("=")
        fd = hashlib.sha256(open(src, "rb").read()).digest()
    d = b"sha256:\0" + fd
    n = path.encode() + b"\0"
    data = struct.pack("<I", len(d)) + d + struct.pack("<I", len(n)) + n
    td = hashlib.sha1(data).digest()
    if i == bad:
        td = bytes([td[0] ^ 1]) + td[1:]
    asc.append(f"10 {td.hex()} ima-ng sha256:{fd.hex()} {path}\n")
    binv += struct.pack("<I", 10) + td + struct.pack("<I", 6) + b"ima-ng" + struct.pack("<I", len(data)) + data
open(asc_path, "w").write("".join(asc))
open(bin_path, "wb").write(binv)
EOF
ENTRIES=(boot_aggregate "/usr/bin/xkmsd=$R/usr/bin/xkmsd" "/etc/xkms/xkmsd.yaml=$R/etc/xkms/xkmsd.yaml" "$EDIT=$T/edited")
gen() { python3 "$T/gen.py" "$@"; }

# PID 1's policy-load line, as the kernel log holds it.
LOADED='[    2.500000] systemd[1]: Successfully loaded the IMA custom policy /etc/ima/ima-policy.'

# The good capture.
G=$T/good
mkdir -p "$G"
while IFS= read -r line; do
	case $line in
	IMA*=n) printf '# CONFIG_%s is not set\n' "${line%%=*}" ;;
	IMA*=*) printf 'CONFIG_%s\n' "$line" ;;
	esac
done <platform-image/kernel-required.txt >"$G/config"
printf '# CONFIG_EVM is not set\nCONFIG_INTEGRITY=y\n' >>"$G/config"
printf '[    0.900000] tpm_tis: no device\n[    1.000000] ima: %s\n' 'No TPM chip found, activating TPM-bypass!' >"$G/dmesg"
printf '%s\n' "$LOADED" >>"$G/dmesg"
while IFS= read -r line; do
	line=${line%%#*}
	# The kernel prints the FILE_MMAP hook as MMAP_CHECK.
	[ -n "${line// /}" ] && printf '%s\n' "${line/func=FILE_MMAP/func=MMAP_CHECK}"
done <platform-image/recipes-security/ima/files/ima-policy >"$G/policy"
gen "$G/ascii_runtime_measurements" "$G/binary_runtime_measurements" "${ENTRIES[@]}"
zeros 40 >"$G/pcr10-sha1"
zeros 64 >"$G/pcr10-sha256"
echo 4 >"$G/count"
echo 0 >"$G/violations"
echo '123.45 400.00' >"$G/uptime"
echo 'Startup finished in 2.000s (kernel) + 5.000s (userspace) = 7.000s' >"$G/boot-time"
printf 'path=%s\nsha256=%s\nstatus=0\n' "$EDIT" "$(sha "$T/edited")" >"$G/edited-run"
# fuses <file> <value>...: a fuse word file of the capture, one word per value.
fuses() {
	local f=$1 i=0 v
	shift
	printf '# synthetic fixture: not a reading of any board\n' >"$f"
	for v in "$@"; do
		printf 'word %d: 0x%s\n' "$i" "$v" >>"$f"
		i=$((i + 1))
	done
}
fuses "$G/fuses-before.txt" 00000000 00000000 00000000 00000000
fuses "$G/fuses-after.txt" 00000000 00000000 00000000 00000000

has() { [[ "$OUT" == *"$1"* ]]; }
lacks() { [[ "$OUT" != *"$1"* ]]; }
cap() { IMA_CAPTURE=$1 IMA_MANIFEST=${2:-$T/manifest} python3 -I "$CHK"; }
# verdicts: the check lines of the last run as tokens, e.g. "P1 P2 F3 P4 P5 P6 P7 P8".
verdicts() {
	local line rest v=
	while IFS= read -r line; do
		case $line in
		PASS\ [1-8]\ * | FAIL\ [1-8]\ * | UNKNOWN\ [1-8]\ *)
			rest=${line#* }
			v+="${v:+ }${line:0:1}${rest%% *}"
			;;
		esac
	done <<<"$OUT"
	printf '%s\n' "$v"
}
# only <token>...: every check passes but the tokens given (e.g. F3).
only() {
	local n t v='' tok
	for n in 1 2 3 4 5 6 7 8; do
		tok=P$n
		for t in "$@"; do [ "${t:1}" = "$n" ] && tok=$t; done
		v+="${v:+ }$tok"
	done
	printf '%s\n' "$v"
}
# variant <name>: a copy of the good capture to break.
variant() { rm -rf "${T:?}/$1"; cp -R "$G" "$T/$1"; printf '%s\n' "$T/$1"; }
# judge <name> <substring> <token>...: run the capture, exit 1, only those tokens.
judge() {
	local name=$1 s=$2 got want
	shift 2
	run cap "$T/$name"
	got=$(verdicts)
	want=$(only "$@")
	if [ "$got" != "$want" ]; then
		fail "$name: verdicts" "got '$got', want '$want'; output: $OUT"
		return 0
	fi
	check "$name" 1 "$s"
	expect "$name: no traceback" lacks Traceback
}

# --- the good capture ---
run cap "$G"
check "the good capture passes every check" 0 "PASS 1 config" "PASS 4 lists: both lists: 4 entries" \
	"PCR 10 (sha1) checked" "boot-time: Startup finished" "PASS 7 edited-run: $EDIT ran" \
	"PASS 8 fuses-unchanged: the 4 fuse words read after the run equal those read before"
expect "the good capture: eight PASS lines" [ "$(verdicts)" = "$(only)" ]
expect "the lists' output is passed through" has "  binary: ima-log-check: OK (4 entries"
d=$(variant nosha1)
rm "$d/pcr10-sha1"
run cap "$d"
check "no sha1 bank: the lists pass without a PCR value" 0 "no pcr10-sha1"
d=$(variant spaces)
while IFS= read -r line; do printf '  %s \n' "${line// /   }"; done <"$G/policy" >"$d/policy"
run cap "$d"
check "the policy read back with other white space passes" 0 "PASS 3 policy"
expect "the good capture reads back func=MMAP_CHECK" grep -q 'func=MMAP_CHECK' "$G/policy"
expect "the good capture has no func=FILE_MMAP" [ "$(grep -c FILE_MMAP "$G/policy")" = 0 ]
d=$(variant policy-filemmap)
while IFS= read -r line; do printf '%s\n' "${line/func=MMAP_CHECK/func=FILE_MMAP}"; done <"$G/policy" >"$d/policy"
run cap "$d"
check "the policy read back with func=FILE_MMAP passes" 0 "PASS 3 policy"
d=$(variant hexprefix)
printf '0x%s\n' "$(zeros 64)" >"$d/pcr10-sha256"
run cap "$d"
check "a 0x prefix on a PCR value passes" 0 "PASS 5 pcr10-sha256"

# --- one capture per failing check ---
d=$(variant cfg-write)
printf 'CONFIG_IMA_WRITE_POLICY=y\n' >>"$d/config"
judge cfg-write "IMA_WRITE_POLICY=y, want n" F1
d=$(variant cfg-pcr)
printf 'CONFIG_IMA_MEASURE_PCR_IDX=11\n' >>"$d/config"
judge cfg-pcr "IMA_MEASURE_PCR_IDX=11, want 10" F1
d=$(variant cfg-evm)
printf 'CONFIG_EVM=y\n' >>"$d/config"
judge cfg-evm "set: CONFIG_EVM" F1
d=$(variant cfg-missing-ima)
printf 'CONFIG_INTEGRITY=y\n' >"$d/config"
judge cfg-missing-ima "IMA=n, want y" F1
d=$(variant dmesg)
printf '[    1.000000] ima: Allocated hash algorithm: sha256\n[    0.5] tpm_tis: 2.0 TPM\n[    2.0] usb 1-1: new device\n%s\n' "$LOADED" >"$d/dmesg"
judge dmesg "no 'No TPM chip found" F2
expect "dmesg: the IMA and TPM lines are printed" has "  [    0.5] tpm_tis: 2.0 TPM"
expect "dmesg: other lines are not" lacks "usb 1-1"
d=$(variant policy-short)
n=0
while IFS= read -r line; do n=$((n + 1)); [ "$n" -gt 1 ] && printf '%s\n' "$line"; done <"$G/policy" >"$d/policy"
judge policy-short "rules read back, not the" F3
d=$(variant policy-extra)
printf 'appraise func=BPRM_CHECK\n' >>"$d/policy"
judge policy-extra "want: measure func=BPRM_CHECK" F3
# Only FILE_MMAP and MMAP_CHECK are one hook: any other name in that rule fails,
# PATH_CHECK for FILE_CHECK (an alias in the kernel too) included.
for hook in MMAP_CHECK:MMAP_CHECK_REQPROT MMAP_CHECK:MODULE_CHECK MMAP_CHECK:FILE_CHECK \
	FILE_CHECK:PATH_CHECK BPRM_CHECK:MMAP_CHECK; do
	name=policy-hook-${hook#*:}-for-${hook%%:*}
	d=$(variant "$name")
	while IFS= read -r line; do
		printf '%s\n' "${line/func=${hook%%:*} /func=${hook#*:} }"
	done <"$G/policy" >"$d/policy"
	judge "$name" "rules read back, not the" F3
done
d=$(variant policy-mmap-mask)
while IFS= read -r line; do printf '%s\n' "${line/MMAP_CHECK mask=MAY_EXEC/MMAP_CHECK mask=MAY_READ}"; done \
	<"$G/policy" >"$d/policy"
judge policy-mmap-mask "got:  measure func=MMAP_CHECK mask=MAY_READ" F3
d=$(variant no-load-line)
printf '[    1.000000] ima: %s\n[    2.0] systemd[1]: Started something.\n' \
	'No TPM chip found, activating TPM-bypass!' >"$d/dmesg"
judge no-load-line "dmesg has no 'loaded the IMA custom policy" U3
# A journal file is not part of the capture: the line there does not count.
printf '%s\n' "$LOADED" >"$d/journal"
judge no-load-line "dmesg has no 'loaded the IMA custom policy" U3
d=$(variant list-digest)
gen "$d/ascii.tmp" "$d/binary_runtime_measurements" --bad-digest 2 "${ENTRIES[@]}"
rm "$d/ascii.tmp"
judge list-digest "binary list failed ima-log-check" F4
d=$(variant list-hash)
gen "$d/ascii_runtime_measurements" "$d/binary_runtime_measurements" boot_aggregate \
	"/usr/bin/xkmsd=$other" "/etc/xkms/xkmsd.yaml=$R/etc/xkms/xkmsd.yaml" "$EDIT=$T/edited"
judge list-hash "ascii and binary list failed" F4
d=$(variant pcr-sha1)
printf '%s\n' "$(rnd)$(rnd | cut -c1-8)" >"$d/pcr10-sha1"
judge pcr-sha1 "not zeros: something else extended PCR 10" F4
d=$(variant replay)
gen "$d/a.tmp" "$d/binary_runtime_measurements" boot_aggregate \
	"/etc/xkms/xkmsd.yaml=$R/etc/xkms/xkmsd.yaml" "/usr/bin/xkmsd=$R/usr/bin/xkmsd" "$EDIT=$T/edited"
rm "$d/a.tmp"
judge replay "replays differ" F4
d=$(variant grew)
gen "$d/ascii_runtime_measurements" "$d/a.tmp" "${ENTRIES[@]}" "/usr/lib/x=$other"
rm "$d/a.tmp"
judge grew "lengths differ: ascii 5, binary 4, count 4" U4
d=$(variant count)
echo 6 >"$d/count"
judge count "capture again" U4
d=$(variant pcr-sha256)
printf '%s%s\n' "$(rnd)" "$(rnd)" >"$d/pcr10-sha256"
judge pcr-sha256 "not the reset value" F5
d=$(variant violations)
echo 2 >"$d/violations"
judge violations "violations 2, not 0" F6
d=$(variant edited-status)
printf 'path=%s\nsha256=%s\nstatus=1\n' "$EDIT" "$(sha "$T/edited")" >"$d/edited-run"
judge edited-status "exited 1" F7
d=$(variant edited-hash)
printf 'path=%s\nsha256=%s\nstatus=0\n' "$EDIT" "$(sha "$other")" >"$d/edited-run"
judge edited-hash "in the list without the manifest's sha256" F7
d=$(variant edited-path)
printf 'path=%s\nsha256=%s\nstatus=0\n' /run/ima-edit/nothere "$(sha "$T/edited")" >"$d/edited-run"
judge edited-path "is not in the list" F7

# --- inputs that do not parse: UNKNOWN ---
d=$(variant cfg-none)
printf 'not a config\n' >"$d/config"
judge cfg-none "no CONFIG_ line" U1
d=$(variant truncated)
printf 'ima: No TPM chip' >"$d/dmesg"
judge truncated "does not end with a newline" U2 U3
d=$(variant ascii-garbage)
printf 'garbage line\n' >"$d/ascii_runtime_measurements"
judge ascii-garbage "ascii: ima-log-check exited 1 without a verdict" U4 U7
d=$(variant sha1-bad)
printf 'xyz\n' >"$d/pcr10-sha1"
judge sha1-bad "pcr10-sha1 is not 20 bytes of hex" U4
d=$(variant uptime)
printf 'soon\n' >"$d/uptime"
judge uptime "uptime does not start with a number" U6
d=$(variant count-word)
printf 'many\n' >"$d/count"
judge count-word "count does not start with a whole number" U4 U6
d=$(variant edited-fields)
printf 'path=%s\n' "$EDIT" >"$d/edited-run"
judge edited-fields "edited-run lacks path=" U7
d=$(variant bad-manifest)
run cap "$d" "$d/policy"
expect "a malformed manifest: lists UNKNOWN" [ "$(verdicts)" = "$(only U4)" ]
# Any fault importing the row check is UNKNOWN 1, not a traceback: a copy of
# the check in a scratch tree (ROOT is the script's own tree) whose row check
# raises ImportError at import.
S=$T/import-fault
rm -rf "$S"
mkdir -p "$S/scripts" "$S/platform-image/recipes-security/ima/files"
cp "$CHK" scripts/ima-log-check.py "$S/scripts/"
cp platform-image/kernel-required.txt "$S/platform-image/"
cp platform-image/recipes-security/ima/files/ima-policy "$S/platform-image/recipes-security/ima/files/"
printf 'raise ImportError("planted import fault")\n' >"$S/scripts/hsm-self-defence-check.py"
run env IMA_CAPTURE="$G" IMA_MANIFEST="$T/manifest" python3 -I "$S/$CHK"
check "an import fault in the row check: UNKNOWN 1" nonzero "UNKNOWN 1 config" "ImportError: planted import fault"
expect "an import fault in the row check: no traceback" lacks Traceback
expect "an import fault in the row check: only check 1 UNKNOWN" [ "$(verdicts)" = "$(only U1)" ]
# A row check that exits at import is UNKNOWN 1 as well: the checker exits 1,
# never 0 with no verdict lines, never the planted code. <plant>|<message>
for plant in 'raise SystemExit(0)|SystemExit: 0' 'import sys; sys.exit(3)|SystemExit: 3' \
	'raise SystemExit("planted exit")|SystemExit: planted exit'; do
	printf '%s\n' "${plant%%|*}" >"$S/scripts/hsm-self-defence-check.py"
	run env IMA_CAPTURE="$G" IMA_MANIFEST="$T/manifest" python3 -I "$S/$CHK"
	n="a row check running ${plant%%|*} at import"
	check "$n: UNKNOWN 1" 1 "UNKNOWN 1 config" "${plant#*|}"
	expect "$n: no traceback" lacks Traceback
	expect "$n: only check 1 UNKNOWN" [ "$(verdicts)" = "$(only U1)" ]
done

# --- every file missing, then empty: UNKNOWN, never PASS ---
for spec in config:U1 dmesg:U2:U3 policy:U3 ascii_runtime_measurements:U4:U7 \
	binary_runtime_measurements:U4 pcr10-sha256:U5 count:U4:U6 violations:U6 uptime:U6 \
	boot-time:U6 edited-run:U7; do
	f=${spec%%:*}
	IFS=: read -r -a toks <<<"${spec#*:}"
	d=$(variant "missing-$f")
	rm "$d/$f"
	judge "missing-$f" "$f is missing" "${toks[@]}"
	d=$(variant "empty-$f")
	: >"$d/$f"
	judge "empty-$f" "$f is empty" "${toks[@]}"
done
d=$(variant empty-sha1)
: >"$d/pcr10-sha1"
judge empty-sha1 "pcr10-sha1 is empty" U4

# --- usage errors exit 2 ---
run env -u IMA_CAPTURE -u IMA_MANIFEST python3 -I "$CHK"
check "no IMA_CAPTURE exits 2" 2 "set IMA_CAPTURE=<dir> and IMA_MANIFEST=<manifest.txt>"
run env IMA_CAPTURE="$G" IMA_MANIFEST="$T/manifest" python3 -I "$CHK" extra
check "an argument exits 2" 2 "takes no arguments"
run env IMA_CAPTURE="$T/nothere" IMA_MANIFEST="$T/manifest" python3 -I "$CHK"
check "a capture that is not a directory exits 2" 2 "is not a directory"
run env IMA_CAPTURE="$G" IMA_MANIFEST="$T/nothere" python3 -I "$CHK"
check "a manifest that is not a file exits 2" 2 "is not a file"

# --- an IMA_REFUSING that is not a usable pattern: UNKNOWN 1 ---
S=$T/refusing-type
rm -rf "$S"
mkdir -p "$S/scripts" "$S/platform-image/recipes-security/ima/files"
cp "$CHK" scripts/ima-log-check.py "$S/scripts/"
cp platform-image/kernel-required.txt "$S/platform-image/"
cp platform-image/recipes-security/ima/files/ima-policy "$S/platform-image/recipes-security/ima/files/"
for spec in 'str:is a str, not a compiled pattern:IMA_REFUSING = "CONFIG_IMA_APPRAISE"' \
	'int:is a int, not a compiled pattern:IMA_REFUSING = 7' \
	'nogroup:has no capture group:import re\nIMA_REFUSING = re.compile(r"^CONFIG_IMA")'; do
	name=${spec%%:*}
	rest=${spec#*:}
	want=${rest%%:*}
	printf '%b\n' "${rest#*:}" >"$S/scripts/hsm-self-defence-check.py"
	run env IMA_CAPTURE="$G" IMA_MANIFEST="$T/manifest" python3 -I "$S/$CHK"
	check "an IMA_REFUSING ($name) that is not a usable pattern: UNKNOWN 1" nonzero \
		"UNKNOWN 1 config" "IMA_REFUSING" "$want"
	expect "an IMA_REFUSING ($name) that is not a usable pattern: no traceback" lacks Traceback
	expect "an IMA_REFUSING ($name) that is not a usable pattern: only check 1 UNKNOWN" \
		[ "$(verdicts)" = "$(only U1)" ]
done

# --- the make target ---
run env -u IMA_CAPTURE -u IMA_MANIFEST make -s --no-print-directory ima-capture-check
check "make ima-capture-check without the variables exits 2" 2 "set IMA_CAPTURE=<dir> and IMA_MANIFEST=<manifest.txt>"
run make -s --no-print-directory ima-capture-check IMA_CAPTURE="$G" IMA_MANIFEST="$T/manifest"
check "make ima-capture-check passes the good capture" 0 "PASS 7 edited-run"
run make -s --no-print-directory ima-capture-check IMA_CAPTURE="$T/violations" IMA_MANIFEST="$T/manifest"
check "make ima-capture-check fails a bad capture" nonzero "FAIL 6 service"

# --- check 8: test images boot from microSD or a serial download to RAM,
# observation only, and no fuse word changes (owner decision 1873, queue item
# 457); check 8 confirms it by comparing the fuse words read (read-only)
# before the run with those read after it. Each case is a copy of the good capture; no message may
# print a fuse value or the text of a line it refuses. ---
Z=00000000
# no_value: the last output holds no 0x followed by a hex digit (the wanted
# form "0x<8 hex digits>" of a refusal is not a value).
no_value() { [[ ! $OUT =~ 0x[0-9A-Fa-f] ]]; }
# fuse_case <name> <substring> <token>: judge, then no value and no line text.
fuse_case() {
	judge "$1" "$2" "$3"
	expect "$1: no fuse value printed" no_value
	expect "$1: no refused line text printed" lacks "Permission denied"
}
d=$(variant fuse-word-differs)
fuses "$d/fuses-after.txt" "$Z" "$Z" 00000100 "$Z"
fuse_case fuse-word-differs "FAIL 8 fuses-unchanged: fuse word 2 read after the run differs" F8
d=$(variant fuse-word-more)
fuses "$d/fuses-after.txt" "$Z" "$Z" "$Z" "$Z" "$Z"
fuse_case fuse-word-more "FAIL 8 fuses-unchanged: 5 fuse words read after the run, 4 before" F8
d=$(variant fuse-before-missing)
rm "$d/fuses-before.txt"
fuse_case fuse-before-missing "UNKNOWN 8 fuses-unchanged: fuses-before.txt is missing" U8
d=$(variant fuse-after-empty)
: >"$d/fuses-after.txt"
fuse_case fuse-after-empty "UNKNOWN 8 fuses-unchanged: fuses-after.txt is empty" U8
# Byte-equal garbage in both files must not pass.
d=$(variant fuse-both-error)
printf 'fuse read: Permission denied\n' >"$d/fuses-before.txt"
cp "$d/fuses-before.txt" "$d/fuses-after.txt"
fuse_case fuse-both-error "UNKNOWN 8 fuses-unchanged: fuses-before.txt line 1 is not a fuse word line" U8
# A failed read after the run is UNKNOWN, not FAIL.
d=$(variant fuse-after-error)
printf 'fuse read: Permission denied\n' >"$d/fuses-after.txt"
fuse_case fuse-after-error "UNKNOWN 8 fuses-unchanged: fuses-after.txt line 1 is not a fuse word line" U8
d=$(variant fuse-index-gap)
printf 'word 0: 0x%s\nword 2: 0x%s\n' "$Z" "$Z" >"$d/fuses-before.txt"
cp "$d/fuses-before.txt" "$d/fuses-after.txt"
fuse_case fuse-index-gap "UNKNOWN 8 fuses-unchanged: fuses-before.txt line 2 is not word 1" U8
d=$(variant fuse-comment-only)
printf '# synthetic fixture: not a reading of any board\n' >"$d/fuses-before.txt"
cp "$d/fuses-before.txt" "$d/fuses-after.txt"
fuse_case fuse-comment-only "UNKNOWN 8 fuses-unchanged: fuses-before.txt holds no fuse word line" U8
d=$(variant fuse-upper-hex)
fuses "$d/fuses-before.txt" "$Z" 0000ABCD
cp "$d/fuses-before.txt" "$d/fuses-after.txt"
fuse_case fuse-upper-hex "UNKNOWN 8 fuses-unchanged: fuses-before.txt line 3 is not a fuse word line (word <n>: 0x<8 hex digits>)" U8
d=$(variant fuse-late-comment)
fuses "$d/fuses-before.txt" "$Z" "$Z"
printf '# late\n' >>"$d/fuses-before.txt"
cp "$d/fuses-before.txt" "$d/fuses-after.txt"
fuse_case fuse-late-comment "UNKNOWN 8 fuses-unchanged: fuses-before.txt line 4 is not a fuse word line" U8
d=$(variant fuse-truncated)
printf 'word 0: 0x%s' "$Z" >"$d/fuses-after.txt"
fuse_case fuse-truncated "UNKNOWN 8 fuses-unchanged: fuses-after.txt does not end with a newline" U8

finish

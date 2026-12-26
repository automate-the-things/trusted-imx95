#!/usr/bin/env bash
# srk_hash_check_test.sh: scripts/ahab/srk-hash-check.sh on a throwaway test PKI
# generated per run in a mktemp -d outside the clone and deleted on exit.
# The expected hash comes from nxpimage ahab export of a container signed with
# the test PKI, not from the script under test: the export runs with
# --no-fuse-scripts (it writes no hash file and no .bcf fuse script) and the
# hash is the SRKH fuse group nxpimage ahab verify prints for the exported
# binary. No board, no fuse.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
root=$(cd "$here/.." && pwd -P)
check=$root/scripts/ahab/srk-hash-check.sh

umask 077
fails=0
ok() { echo "ok: $1"; }
bad() { echo "FAIL: $1" >&2; fails=$((fails + 1)); }

# Fuse-script rule (plan 376 slice 4), checked statically before any venv or
# key work: every nxpimage ahab export under scripts/ and test/ passes
# --no-fuse-scripts, with no exception, and every export under scripts/ is
# followed by the .bcf check (the "left a fuse script" die) before the next
# export. A file the rule cannot read fails it: its exports are unchecked.
# Scripts the matcher must find an export in: a matcher that finds none fails.
fuse_script_known=(scripts/ahab/sign-test.sh scripts/ahab/boot-image.sh scripts/ahab/boot-image-sign.sh scripts/ahab/hsm-sign-test.sh)
# fuse_script_rule <tree>: one line per breach of the rule in <tree> (the
# clone or a scratch copy of it); returns 1 on any breach. An export is the
# nxpimage command word followed by "ahab export" and an option, ")" or the
# end of the line (continuation lines joined); comments and messages
# ("nxpimage ahab export failed") are not exports.
fuse_script_rule() {
	local d=$1 re='nxpimage"?[[:space:]]+ahab[[:space:]]+export([[:space:]]+-|[[:space:]]*\)|[[:space:]]*$)'
	local f rel n start line logical pending a seen=" " breaches=0 list rc=0
	local -a lines=() files=()
	local -A listed=()
	# grep exits 1 when no file matches (an empty list) and above 1 when it
	# could not read a file or directory: that file was never checked.
	list=$(grep -rlE 'ahab[[:space:]]+export' "$d/scripts" "$d/test" 2>/dev/null) || rc=$?
	if [ "$rc" -gt 1 ]; then
		echo "grep over scripts/ and test/ exited $rc: a file it could not read was not checked"
		breaches=$((breaches + 1))
	fi
	# The known signing scripts are read whatever grep listed.
	for a in "${fuse_script_known[@]}"; do
		files+=("$d/$a")
		listed[$d/$a]=1
	done
	while IFS= read -r f; do
		[ -n "$f" ] && [ -z "${listed[$f]:-}" ] || continue
		files+=("$f")
		listed[$f]=1
	done <<<"$list"
	for f in "${files[@]}"; do
		rel=${f#"$d"/}
		if ! { mapfile -t lines <"$f"; } 2>/dev/null; then
			echo "$rel: cannot read it: its exports are unchecked"
			breaches=$((breaches + 1))
			continue
		fi
		n=0 start=0 pending=0 logical=
		for line in "${lines[@]}"; do
			n=$((n + 1))
			[ -n "$logical" ] || start=$n
			if [[ $line == *\\ ]]; then
				logical+="${line%\\} "
				continue
			fi
			line=$logical$line logical=
			[[ $line =~ ^[[:space:]]*# ]] && continue
			if [[ $line =~ $re ]]; then
				seen+="$rel "
				if [[ $rel == scripts/* ]]; then
					if [ "$pending" -ne 0 ]; then
						echo "$rel:$pending: no .bcf check (\"left a fuse script\" die) before the next export"
						breaches=$((breaches + 1))
					fi
					pending=$start
				fi
				if [[ $line != *--no-fuse-scripts* ]]; then
					echo "$rel:$start: nxpimage ahab export without --no-fuse-scripts"
					breaches=$((breaches + 1))
				fi
			elif [[ $line == *"left a fuse script"* ]]; then
				pending=0
			fi
		done
		if [ "$pending" -ne 0 ]; then
			echo "$rel:$pending: no .bcf check (\"left a fuse script\" die) after the export"
			breaches=$((breaches + 1))
		fi
	done
	for a in "${fuse_script_known[@]}"; do
		if [[ $seen != *" $a "* ]]; then
			echo "$a: the matcher found no nxpimage ahab export"
			breaches=$((breaches + 1))
		fi
	done
	[ "$breaches" -eq 0 ]
}
st=$(mktemp -d)
trap 'rm -rf "$st"' EXIT
case "$(cd "$st" && pwd -P)/" in "$root"/*) echo "FAIL: scratch directory $st is inside the clone; set TMPDIR outside it" >&2; exit 1 ;; esac
if out=$(fuse_script_rule "$root"); then ok "fuse-script rule holds"; else bad "fuse-script rule: $out"; fi
# The rule must be able to fail: scratch copies of the export files, each with
# one change, must break it with the named breach.
(cd "$root" && grep -rlE 'ahab[[:space:]]+export' scripts test) | while IFS= read -r f; do
	mkdir -p "$st/base/${f%/*}"
	cp "$root/$f" "$st/base/$f"
done
if out=$(fuse_script_rule "$st/base"); then ok "fuse-script rule holds on the scratch copy"; else bad "fuse-script rule on the scratch copy: $out"; fi
# fuse_script_mutant <name> <breach glob> <file> <from> <to>: <file> in a copy
# of the scratch tree with <from> replaced by <to> (an empty <from>: a new file
# holding <to>) must fail the rule with a breach matching <breach glob>.
fuse_script_mutant() {
	local name=$1 want=$2 file=$3 from=$4 to=$5 t=$st/$1 s
	cp -R "$st/base" "$t"
	if [ -z "$from" ]; then
		printf '%s\n' "$to" >"$t/$file"
	else
		s=$(<"$t/$file")
		[[ $s == *"$from"* ]] || { bad "fuse-script mutant $name: '$from' not in $file"; return 0; }
		printf '%s\n' "${s//"$from"/"$to"}" >"$t/$file"
	fi
	fuse_script_expect "$name" "$want" "$t"
}
# fuse_script_expect <name> <breach glob> <tree>: the rule must fail on <tree>
# with a breach line matching the glob.
fuse_script_expect() {
	local name=$1 want=$2 t=$3 out
	if out=$(fuse_script_rule "$t"); then
		bad "fuse-script mutant $name: the rule passed it"
	elif [[ $out != *$want* ]]; then
		bad "fuse-script mutant $name: no breach matching '$want' in: $out"
	else
		ok "fuse-script rule fails on $name"
	fi
}
fuse_script_mutant option-dropped "scripts/ahab/sign-test.sh:*: nxpimage ahab export without --no-fuse-scripts" \
	scripts/ahab/sign-test.sh --no-fuse-scripts ""
fuse_script_mutant bcf-check-dropped "scripts/ahab/boot-image.sh:*: no .bcf check" \
	scripts/ahab/boot-image.sh "left a fuse script" "left a file"
ex='ahab export'
fuse_script_mutant third-test-file "test/zz_fuse_rule_test.sh:1: nxpimage ahab export without --no-fuse-scripts" \
	test/zz_fuse_rule_test.sh "" "(cd \"\$d\" && \"\$venv/bin/nxpimage\" $ex -c c.yaml)"
fuse_script_mutant test-option-dropped "test/ahab_policy_test.sh:*: nxpimage ahab export without --no-fuse-scripts" \
	test/ahab_policy_test.sh "$ex --no-fuse-scripts -c c.yaml" "$ex -c c.yaml"
fuse_script_mutant reference-option-dropped "test/srk_hash_check_test.sh:*: nxpimage ahab export without --no-fuse-scripts" \
	test/srk_hash_check_test.sh "$ex --no-fuse-scripts -c container.yaml" "$ex -c container.yaml"
fuse_script_mutant matcher-finds-none "scripts/ahab/boot-image-sign.sh: the matcher found no nxpimage ahab export" \
	scripts/ahab/boot-image-sign.sh "$ex -c sign.yaml" "ahab exports -c sign.yaml"
# A grep fault: a tree without test/ makes grep exit 2.
cp -R "$st/base" "$st/grep-fault"
rm -rf "$st/grep-fault/test"
fuse_script_expect grep-fault "grep over scripts/ and test/ exited 2" "$st/grep-fault"
# Unreadable inputs: root reads a mode-000 file, so each mutant uses a
# self-referencing symlink, which no uid can open (ELOOP). grep -r skips
# symlinks it meets while recursing, so the test/ mutant makes test/ itself
# the loop: grep follows a command-line operand and exits 2.
cp -R "$st/base" "$st/unreadable-test"
rm -rf "$st/unreadable-test/test"
ln -s test "$st/unreadable-test/test"
fuse_script_expect unreadable-test-dir "grep over scripts/ and test/ exited 2" "$st/unreadable-test"
cp -R "$st/base" "$st/unreadable-known"
rm -f "$st/unreadable-known/scripts/ahab/hsm-sign-test.sh"
ln -s hsm-sign-test.sh "$st/unreadable-known/scripts/ahab/hsm-sign-test.sh"
fuse_script_expect unreadable-known-script "scripts/ahab/hsm-sign-test.sh: cannot read it" "$st/unreadable-known"
rm -rf "$st"
[ "$fails" -eq 0 ] || { echo "srk_hash_check_test: $fails FAILED (fuse-script rule)" >&2; exit 1; }

# srk_table_text [<family> <revision>]: the srk_table_config text, with OKP_FAMILY
# and OKP_REVISION set to the arguments after the file is sourced.
srk_table_text() (
	# shellcheck source=scripts/ahab/okp-msg-config.sh
	. "$root/scripts/ahab/okp-msg-config.sh"
	# shellcheck disable=SC2034 # srk_table_config must not read them
	[ $# -eq 0 ] || { OKP_FAMILY=$1 OKP_REVISION=$2; }
	srk_table_config srk0.pem pub
)
srk_table_want='family: mimx9596
revision: b0
target_memory: standard
output: unused.bin
containers:
  - container:
      srk_set: oem
      used_srk_id: 0
      srk_revoke_mask: '"'0x00'"'
      fuse_version: 0
      sw_version: 0
      signer: type=file;file_path=srk0.pem
      images: []
      srk_table:
        srk_array:
          - srk0.pub
          - srk1.pub
          - srk2.pub
          - srk3.pub'
got=$(srk_table_text)
if [ "$got" = "$srk_table_want" ]; then
	ok "srk_table_config writes the expected text"
else
	bad "srk_table_config wrote: $got"
fi
got=$(srk_table_text other a1)
if [ "$got" = "$srk_table_want" ]; then
	ok "srk_table_config does not read OKP_FAMILY and OKP_REVISION"
else
	bad "srk_table_config with other OKP_FAMILY and OKP_REVISION wrote: $got"
fi

venv=$("$root/scripts/ahab/spsdk-venv.sh")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
case "$(cd "$work" && pwd -P)/" in "$root"/*) echo "FAIL: work directory $work is inside the clone; set TMPDIR outside it" >&2; exit 1 ;; esac

# Five test SRKs; srk4 is the odd one out.
for i in 0 1 2 3 4; do
	"$venv/bin/nxpcrypto" key generate -k secp384r1 -o "$work/srk$i.pem" >/dev/null 2>&1
done
# The private keys stay in $work/srk*.pem; the checker only ever sees the .pub files.

# srkh_from_verify <nxpimage ahab verify output>: the first SRKH fuse group
# (the first OEM container's SRK table hash) as hex: each 32-bit OTP word is
# the hash's next four bytes, little-endian. Anything but 16 words fails.
srkh_from_verify() {
	local line w out="" n=0 in=0
	while IFS= read -r line; do
		if [[ $line == *"Grouped register name: SRKH "* ]]; then
			in=1
		elif [ "$in" -eq 1 ] && [[ $line =~ OTP\ ID:\ [0-9]+,\ Value:\ 0x([0-9A-Fa-f]{8})$ ]]; then
			w=${BASH_REMATCH[1]}
			out+=${w:6:2}${w:4:2}${w:2:2}${w:0:2}
			n=$((n + 1))
		elif [ "$n" -gt 0 ]; then
			break
		fi
	done <"$1"
	[ "$n" -eq 16 ] || return 1
	printf '%s\n' "${out^^}"
}
# ref_hash <dir>: the SRK table hash of <dir>/container.bin, exported there
# with --no-fuse-scripts; the export must have left no .bcf fuse script.
ref_hash() {
	local f
	for f in "$1"/*.bcf; do
		[ ! -e "$f" ] || { echo "FAIL: the reference export left a fuse script ($f)" >&2; return 1; }
	done
	"$venv/bin/nxpimage" ahab verify -f mimx9596 -b "$1/container.bin" >"$1/verify.log" 2>&1 ||
		{ tail -n 5 "$1/verify.log" >&2; echo "FAIL: nxpimage ahab verify of the reference" >&2; return 1; }
	srkh_from_verify "$1/verify.log" || { echo "FAIL: no 16-word SRKH group in $1/verify.log" >&2; return 1; }
}

# Reference hash from the signing pipeline itself.
mkdir "$work/ref"
cp "$root/scripts/ahab/container.yaml" "$work/ref/"
for i in 0 1 2 3; do cp "$work/srk$i.pem" "$work/srk$i.pub" "$work/ref/"; done
head -c 4096 /dev/urandom >"$work/ref/payload.bin"
(cd "$work/ref" && "$venv/bin/nxpimage" ahab export --no-fuse-scripts -c container.yaml) >"$work/ref.log" 2>&1 ||
	{ tail -n 5 "$work/ref.log" >&2; echo "FAIL: reference export" >&2; exit 1; }
ref_hash "$work/ref" >"$work/expected.txt" || exit 1
exp=$(tr -d '[:space:]' <"$work/expected.txt")
case "${exp:0:1}" in 0) first=1 ;; *) first=0 ;; esac
printf '%s\n' "$first${exp:1}" >"$work/wrong.txt"
tr 'A-F' 'a-f' <"$work/expected.txt" >"$work/expected-lower.txt"
pub=("$work/srk0.pub" "$work/srk1.pub" "$work/srk2.pub" "$work/srk3.pub")

run() { # run <name> <expected rc> <expected output substring> -- args...
	local name=$1 rc=$2 want=$3 got=0
	shift 4
	"$check" "$@" >"$work/out.log" 2>&1 || got=$?
	if [ "$got" -ne "$rc" ]; then
		bad "$name: exit $got, want $rc"
		tail -n 3 "$work/out.log" >&2
	elif ! grep -q -- "$want" "$work/out.log"; then
		bad "$name: output lacks '$want'"
	else
		ok "$name"
	fi
}

run match 0 "srk-hash-check: match" -- "$work/expected.txt" "${pub[@]}"
run match-lowercase-expected 0 "srk-hash-check: match" -- "$work/expected-lower.txt" "${pub[@]}"
run mismatch-expected 1 "srk-hash-check: mismatch" -- "$work/wrong.txt" "${pub[@]}"
run mismatch-other-key 1 "srk-hash-check: mismatch" -- "$work/expected.txt" "${pub[@]:0:3}" "$work/srk4.pub"
run wrong-count-three 2 "exactly 4" -- "$work/expected.txt" "${pub[@]:0:3}"
run wrong-count-five 2 "exactly 4" -- "$work/expected.txt" "${pub[@]}" "$work/srk4.pub"
run private-key-refused 2 "private key" -- "$work/expected.txt" "$work/srk0.pem" "${pub[@]:1}"
head -c 120 /dev/urandom >"$work/not-pem.der"
run non-pem-refused 2 "neither a PEM" -- "$work/expected.txt" "$work/not-pem.der" "${pub[@]:1}"
printf 'zz\n' >"$work/bad-hex.txt"
run bad-expected-file 2 "not a hex string" -- "$work/bad-hex.txt" "${pub[@]}"

# PEM certificate input: disposable self-signed certificates over the same test
# keys; the reference hash is an AHAB export that names those certificates.
cat >"$work/mkcert.py" <<'PYEOF'
import datetime
import sys

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.x509.oid import NameOID

key = serialization.load_pem_private_key(open(sys.argv[1], "rb").read(), password=None)
name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, sys.argv[3])])
now = datetime.datetime.now(datetime.timezone.utc)
cert = (
    x509.CertificateBuilder()
    .subject_name(name)
    .issuer_name(name)
    .public_key(key.public_key())
    .serial_number(x509.random_serial_number())
    .not_valid_before(now - datetime.timedelta(days=1))
    .not_valid_after(now + datetime.timedelta(days=2))
    .sign(key, hashes.SHA384())
)
open(sys.argv[2], "wb").write(cert.public_bytes(serialization.Encoding.PEM))
PYEOF
for i in 0 1 2 3 4; do
	"$venv/bin/python" -I "$work/mkcert.py" "$work/srk$i.pem" "$work/srk$i.crt" "srk-hash-check-test-$i" >/dev/null 2>"$work/mkcert.log" ||
		{ tail -n 3 "$work/mkcert.log" >&2; echo "FAIL: could not make test certificate $i" >&2; exit 1; }
done
mkdir "$work/refc"
cfg=$(<"$root/scripts/ahab/container.yaml")
for i in 0 1 2 3; do
	cfg=${cfg//srk$i.pub/srk$i.crt}
	cp "$work/srk$i.pem" "$work/srk$i.crt" "$work/refc/"
done
printf '%s\n' "$cfg" >"$work/refc/container.yaml"
cp "$work/ref/payload.bin" "$work/refc/"
(cd "$work/refc" && "$venv/bin/nxpimage" ahab export --no-fuse-scripts -c container.yaml) >"$work/refc.log" 2>&1 ||
	{ tail -n 5 "$work/refc.log" >&2; echo "FAIL: reference export with certificates" >&2; exit 1; }
ref_hash "$work/refc" >"$work/expected-crt.txt" || exit 1
crt=("$work/srk0.crt" "$work/srk1.crt" "$work/srk2.crt" "$work/srk3.crt")
{ head -n 3 "$work/srk0.crt"; } >"$work/bad.crt"

run cert-match 0 "srk-hash-check: match" -- "$work/expected-crt.txt" "${crt[@]}"
run cert-substituted-mismatch 1 "srk-hash-check: mismatch" -- "$work/expected-crt.txt" "${crt[@]:0:3}" "$work/srk4.crt"
run cert-malformed-refused 2 "SPSDK could not load" -- "$work/expected-crt.txt" "$work/bad.crt" "${crt[@]:1}"

# The output states the hash and names no fuse step.
"$check" "$work/expected.txt" "${pub[@]}" >"$work/out.log" 2>&1 || true
if grep -q "SRK table hash: $(cat "$work/expected.txt")" "$work/out.log"; then ok "hash printed"; else bad "hash not printed"; fi
if grep -qiE "fuse (prog|write)|efuse|blhost|\.bcf" "$work/out.log"; then bad "output names a fuse step"; else ok "no fuse step in output"; fi

# srk-hash.py hashes the OEM SRK table, never a vendor (srk_set nxp) container,
# whatever the container order, and fails closed with no OEM container or with
# OEM containers that disagree. The vendor container is signed by srk4 + srk1-3.
cp "$work/srk4.pem" "$work/srk4.pub" "$work/ref/"
cfg=$(<"$root/scripts/ahab/container.yaml")
head=${cfg%%containers:*}containers:
oem_blk=${cfg#*containers:}
nxp_blk=${oem_blk//srk_set: oem/srk_set: nxp}
nxp_blk=${nxp_blk//srk0.pub/srk4.pub}
nxp_blk=${nxp_blk//srk0.pem/srk4.pem}
printf '%s%s\n' "$head" "$oem_blk" >"$work/ref/h-oem.yaml"
printf '%s%s%s\n' "$head" "$nxp_blk" "$oem_blk" >"$work/ref/h-nxp-first.yaml"
printf '%s%s\n' "$head" "$nxp_blk" >"$work/ref/h-nxp-only.yaml"
printf '%s%s%s\n' "$head" "$oem_blk" "${nxp_blk//srk_set: nxp/srk_set: oem}" >"$work/ref/h-oem-differ.yaml"
hrun() { # hrun <name> <config> <expected rc> <expected stdout, or a stderr substring when rc != 0>
	local name=$1 c=$2 rc=$3 want=$4 got=0 out
	out=$(cd "$work/ref" && "$venv/bin/python" -I "$root/scripts/ahab/srk-hash.py" "$c" 2>"$work/hash.err") || got=$?
	if [ "$got" -ne "$rc" ]; then
		bad "srk-hash.py $name: exit $got, want $rc"
		tail -n 3 "$work/hash.err" >&2
	elif [ "$rc" -eq 0 ] && [ "$out" != "$want" ]; then
		bad "srk-hash.py $name: printed '$out', want the OEM table hash"
	elif [ "$rc" -ne 0 ] && { [ -n "$out" ] || ! grep -q -- "$want" "$work/hash.err"; }; then
		bad "srk-hash.py $name: output '$out' or stderr lacks '$want'"
	else
		ok "srk-hash.py $name"
	fi
}
hrun one-oem h-oem.yaml 0 "$exp"
hrun vendor-first h-nxp-first.yaml 0 "$exp"
hrun vendor-only h-nxp-only.yaml 1 "no container with srk_set oem"
hrun oem-tables-differ h-oem-differ.yaml 1 "different SRK tables"

# --srk-set nxp hashes the vendor table (srk_set nxp containers only), whatever the
# container order, and fails closed the same way; --srk-set oem is the default. The
# vendor table's reference hash is the default (OEM) mode's on a config whose one
# container carries that table labelled oem.
printf '%s%s\n' "$head" "${nxp_blk//srk_set: nxp/srk_set: oem}" >"$work/ref/h-vnd-as-oem.yaml"
printf '%s%s%s\n' "$head" "${oem_blk//srk_set: oem/srk_set: nxp}" "$nxp_blk" >"$work/ref/h-nxp-differ.yaml"
vexp=$(cd "$work/ref" && "$venv/bin/python" -I "$root/scripts/ahab/srk-hash.py" h-vnd-as-oem.yaml 2>/dev/null) || vexp=
if [ -n "$vexp" ] && [ "$vexp" != "$exp" ]; then ok "vendor reference hash"; else bad "vendor reference hash '$vexp'"; fi
hset() { # hset <name> <set> <config> <expected rc> <expected stdout, or a stderr substring>
	local name=$1 set=$2 c=$3 rc=$4 want=$5 got=0 out
	out=$(cd "$work/ref" && "$venv/bin/python" -I "$root/scripts/ahab/srk-hash.py" --srk-set "$set" "$c" 2>"$work/hash.err") || got=$?
	if [ "$got" -ne "$rc" ]; then
		bad "srk-hash.py --srk-set $set $name: exit $got, want $rc"
		tail -n 3 "$work/hash.err" >&2
	elif [ "$rc" -eq 0 ] && [ "$out" != "$want" ]; then
		bad "srk-hash.py --srk-set $set $name: printed '$out', want '$want'"
	elif [ "$rc" -ne 0 ] && { [ -n "$out" ] || ! grep -q -- "$want" "$work/hash.err"; }; then
		bad "srk-hash.py --srk-set $set $name: output '$out' or stderr lacks '$want'"
	else
		ok "srk-hash.py --srk-set $set $name"
	fi
}
hset vendor-first nxp h-nxp-first.yaml 0 "$vexp"
hset vendor-only nxp h-nxp-only.yaml 0 "$vexp"
hset oem-explicit oem h-nxp-first.yaml 0 "$exp"
hset no-vendor nxp h-oem.yaml 1 "no container with srk_set nxp"
hset vendor-tables-differ nxp h-nxp-differ.yaml 1 "different SRK tables"
hset unknown-set none h-nxp-first.yaml 2 "usage"

# The test PKI's curve (AHAB_TEST_CURVE): for secp256r1 and for secp384r1, four
# SRKs on that curve, a reference export whose image hash_type follows the
# curve, and the checker with a throwaway signer on that curve must match it;
# the P-256 set's hash must not match the P-384 one. A curve outside the two is
# refused (exit 2) before a key is made.
for curve in secp256r1 secp384r1; do
	case "$curve" in secp256r1) h=sha256 ;; *) h=sha384 ;; esac
	d=$work/curve-$curve
	mkdir "$d"
	for i in 0 1 2 3; do
		"$venv/bin/nxpcrypto" key generate -k "$curve" -o "$d/srk$i.pem" >/dev/null 2>&1
	done
	while IFS= read -r l; do
		if [[ "$l" =~ ^([[:space:]]+)hash_type: ]]; then
			printf '%shash_type: %s\n' "${BASH_REMATCH[1]}" "$h"
		else
			printf '%s\n' "$l"
		fi
	done <"$root/scripts/ahab/container.yaml" >"$d/container.yaml"
	head -c 4096 /dev/urandom >"$d/payload.bin"
	if ! (cd "$d" && "$venv/bin/nxpimage" ahab export --no-fuse-scripts -c container.yaml) >"$d/ref.log" 2>&1; then
		tail -n 5 "$d/ref.log" >&2
		bad "$curve: reference export"
		continue
	fi
	ref_hash "$d" >"$d/expected.txt" || { bad "$curve: reference hash"; continue; }
	export AHAB_TEST_CURVE=$curve
	run "$curve-match" 0 "srk-hash-check: match" -- "$d/expected.txt" "$d"/srk[0-3].pub
	unset AHAB_TEST_CURVE
done
if [ -s "$work/curve-secp256r1/expected.txt" ]; then
	export AHAB_TEST_CURVE=secp384r1
	run curve-other-set 1 "srk-hash-check: mismatch" -- "$work/curve-secp256r1/expected.txt" "$work"/curve-secp384r1/srk[0-3].pub
	unset AHAB_TEST_CURVE
fi
export AHAB_TEST_CURVE=secp521r1
run curve-refused 2 "AHAB_TEST_CURVE=secp521r1" -- "$work/expected.txt" "${pub[@]}"
unset AHAB_TEST_CURVE

[ "$fails" -eq 0 ] || { echo "srk_hash_check_test: $fails FAILED" >&2; exit 1; }
echo "srk_hash_check_test: OK"

#!/usr/bin/env bash
# srk_hash_check_test.sh: scripts/ahab/srk-hash-check.sh on a throwaway test PKI
# generated per run in a mktemp -d outside the clone and deleted on exit.
# The expected hash comes from nxpimage ahab export of a container signed with
# the test PKI, not from the script under test. No board, no fuse.
#
# Stated exception to plan 376 slice 4 ("every nxpimage ahab export passes
# --no-fuse-scripts"): the two reference exports below run without the option
# on purpose. The reference hash is ahab_oem0_srk0_hash.txt, which the export
# writes only without --no-fuse-scripts; the .bcf fuse script it writes beside
# it is never run. They run only in the mktemp -d work directory outside the
# clone, deleted on exit. The static fuse-script case below allows exactly two
# such files under test/ (fuse_script_allow): this one and ahab_policy_test.sh.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
root=$(cd "$here/.." && pwd -P)
check=$root/scripts/ahab/srk-hash-check.sh

umask 077
fails=0
ok() { echo "ok: $1"; }
bad() { echo "FAIL: $1" >&2; fails=$((fails + 1)); }

# Fuse-script rule (plan 376 slice 4), checked statically before any venv or
# key work: every nxpimage ahab export under scripts/ passes --no-fuse-scripts
# and is followed by the .bcf check (the "left a fuse script" die) before the
# next export; under test/ only the files in fuse_script_allow export without
# the option, and each of them must still do so.
fuse_script_allow=(test/srk_hash_check_test.sh test/ahab_policy_test.sh)
# Scripts the matcher must find an export in: a matcher that finds none fails.
fuse_script_known=(scripts/ahab/sign-test.sh scripts/ahab/boot-image.sh scripts/ahab/boot-image-sign.sh scripts/ahab/hsm-sign-test.sh)
# fuse_script_rule <tree>: one line per breach of the rule in <tree> (the
# clone or a scratch copy of it); returns 1 on any breach. An export is the
# nxpimage command word followed by "ahab export" and an option, ")" or the
# end of the line (continuation lines joined); comments and messages
# ("nxpimage ahab export failed") are not exports.
fuse_script_rule() {
	local d=$1 re='nxpimage"?[[:space:]]+ahab[[:space:]]+export([[:space:]]+-|[[:space:]]*\)|[[:space:]]*$)'
	local f rel n start line logical pending a seen=" " breaches=0
	local -A allowed=() bare=()
	for a in "${fuse_script_allow[@]}"; do allowed[$a]=1; done
	while IFS= read -r f; do
		rel=${f#"$d"/}
		n=0 start=0 pending=0 logical=
		while IFS= read -r line || [ -n "$line" ]; do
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
					if [[ $rel == test/* ]] && [ -n "${allowed[$rel]:-}" ]; then
						bare[$rel]=1
					else
						echo "$rel:$start: nxpimage ahab export without --no-fuse-scripts"
						breaches=$((breaches + 1))
					fi
				fi
			elif [[ $line == *"left a fuse script"* ]]; then
				pending=0
			fi
		done <"$f"
		if [ "$pending" -ne 0 ]; then
			echo "$rel:$pending: no .bcf check (\"left a fuse script\" die) after the export"
			breaches=$((breaches + 1))
		fi
	done < <(grep -rlE 'ahab[[:space:]]+export' "$d/scripts" "$d/test" 2>/dev/null || true)
	for a in "${fuse_script_allow[@]}"; do
		if [ -z "${bare[$a]:-}" ]; then
			echo "$a: in fuse_script_allow, but no export there runs without --no-fuse-scripts: drop the entry"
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
	local name=$1 want=$2 file=$3 from=$4 to=$5 t=$st/$1 s out
	cp -r "$st/base" "$t"
	if [ -z "$from" ]; then
		printf '%s\n' "$to" >"$t/$file"
	else
		s=$(<"$t/$file")
		[[ $s == *"$from"* ]] || { bad "fuse-script mutant $name: '$from' not in $file"; return 0; }
		printf '%s\n' "${s//"$from"/"$to"}" >"$t/$file"
	fi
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
fuse_script_mutant allow-entry-unused "test/ahab_policy_test.sh: in fuse_script_allow*drop the entry" \
	test/ahab_policy_test.sh "$ex -c c.yaml" "$ex --no-fuse-scripts -c c.yaml"
rm -rf "$st"
[ "$fails" -eq 0 ] || { echo "srk_hash_check_test: $fails FAILED (fuse-script rule)" >&2; exit 1; }

venv=$("$root/scripts/ahab/spsdk-venv.sh")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
case "$(cd "$work" && pwd -P)/" in "$root"/*) echo "FAIL: work directory $work is inside the clone; set TMPDIR outside it" >&2; exit 1 ;; esac

# Five test SRKs; srk4 is the odd one out.
for i in 0 1 2 3 4; do
	"$venv/bin/nxpcrypto" key generate -k secp384r1 -o "$work/srk$i.pem" >/dev/null 2>&1
done
# The private keys stay in $work/srk*.pem; the checker only ever sees the .pub files.

# Reference hash from the signing pipeline itself.
mkdir "$work/ref"
cp "$root/scripts/ahab/container.yaml" "$work/ref/"
for i in 0 1 2 3; do cp "$work/srk$i.pem" "$work/srk$i.pub" "$work/ref/"; done
head -c 4096 /dev/urandom >"$work/ref/payload.bin"
(cd "$work/ref" && "$venv/bin/nxpimage" ahab export -c container.yaml) >"$work/ref.log" 2>&1 ||
	{ tail -n 5 "$work/ref.log" >&2; echo "FAIL: reference export" >&2; exit 1; }
tr -d '[:space:]' <"$work/ref/ahab_oem0_srk0_hash.txt" >"$work/expected.txt"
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
(cd "$work/refc" && "$venv/bin/nxpimage" ahab export -c container.yaml) >"$work/refc.log" 2>&1 ||
	{ tail -n 5 "$work/refc.log" >&2; echo "FAIL: reference export with certificates" >&2; exit 1; }
tr -d '[:space:]' <"$work/refc/ahab_oem0_srk0_hash.txt" >"$work/expected-crt.txt"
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

[ "$fails" -eq 0 ] || { echo "srk_hash_check_test: $fails FAILED" >&2; exit 1; }
echo "srk_hash_check_test: OK"

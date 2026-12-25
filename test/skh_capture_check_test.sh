#!/usr/bin/env bash
# scripts/skh-capture-check.py: a passing capture of the secure-key-handling
# board steps (docs/secure-key-handling/board-validation.md), built here at run
# time, and one failing capture per rule. No enclave, no board.
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
check="$root/scripts/skh-capture-check.py"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fail=0

# The good capture: B1 and B2, the files the procedure names.
good="$work/good"
mkdir "$good"
python3 -I - "$good" <<'EOF'
import os, sys
d = sys.argv[1]
challenge = bytes(range(0xa0, 0xb0))
def put(name, data):
    with open(os.path.join(d, name), "wb") as fh:
        fh.write(data)
put("b1-node.txt", b"crw-rw---- 1 root xkmsd 245, 0 Jan  1 00:00 /dev/hsm0_ch0\n")
put("b1-unit.txt", b"Id=ele-nvm.service\nLoadState=loaded\nActiveState=active\nSubState=running\n")
put("b2-challenge.hex", challenge.hex().encode() + b"\n")
put("b2-response-version.txt", b"2\n")
put("b2-info.bin", bytes(40) + challenge + bytes(40))
put("b2-sig.bin", bytes(range(96)))
put("b2-trace.jsonl", b'{"api":"hsm","op":"attest","exit":0}\n')
EOF

run() { # run <dir> <log>; prints the exit status
	local rc=0
	python3 -I "$check" "$1" >"$2" 2>&1 || rc=$?
	echo "$rc"
}

expect_pass() { # expect_pass <name> <dir>
	local rc
	rc=$(run "$2" "$work/out")
	if [ "$rc" = 0 ] && grep -q "SUMMARY skh-capture-check: PASS" "$work/out"; then
		echo "ok   $1"
	else
		echo "FAIL $1: rc=$rc"; cat "$work/out"; fail=1
	fi
}

expect_fail() { # expect_fail <name> <check> <dir> [<message text>]
	local rc
	rc=$(run "$3" "$work/out")
	if [ "$rc" = 1 ] && grep -q "^FAIL $2: " "$work/out" &&
		{ [ -z "${4:-}" ] || grep -qF -- "$4" "$work/out"; }; then
		echo "ok   $1"
	else
		echo "FAIL $1: rc=$rc, expected FAIL $2"; cat "$work/out"; fail=1
	fi
}

case_dir() { # case_dir <name>: a fresh copy of the good capture
	rm -rf "$work/case"
	cp -R "$good" "$work/case"
	echo "$work/case"
}

binfile() { # binfile <path> <python bytes expression>
	python3 -I -c 'import sys; open(sys.argv[1], "wb").write(eval(sys.argv[2]))' "$1" "$2"
}

expect_pass "B1 and B2 pass, B3 and B4 skip" "$good"
if grep "^PASS enclave-node: " "$work/out" |
	grep -qF "judged against the access rule platform-image/recipes-security/enclave-access/files/90-enclave-access.rules"; then
	echo "ok   enclave-node names the default rule"
else
	echo "FAIL enclave-node does not name the default rule"; cat "$work/out"; fail=1
fi
grep -q "^SKIP counter-split: " "$work/out" || { echo "FAIL counter-split not skipped"; fail=1; }
grep -q "^SKIP signature: " "$work/out" || { echo "FAIL signature not skipped"; fail=1; }
grep -q "^SKIP k1-signature: " "$work/out" || { echo "FAIL k1-signature not skipped"; fail=1; }
grep -q "^SKIP k2-unsupported: " "$work/out" || { echo "FAIL k2-unsupported not skipped"; fail=1; }

expect_check() { # expect_check <name> <check> <dir> <message text>: all pass or skip; <check> PASSes with <message text>
	local rc
	rc=$(run "$3" "$work/out")
	if [ "$rc" = 0 ] && grep -q "^PASS $2: " "$work/out" && grep "^PASS $2: " "$work/out" | grep -qF -- "$4"; then
		echo "ok   $1"
	else
		echo "FAIL $1: rc=$rc, expected PASS $2: ... $4"; cat "$work/out"; fail=1
	fi
}

# One K1 probe run (out of image, as for B4): generate, sign, pub_key_recovery, in order.
k1_gen='{"api":"hsm","op":"key_generate","generated_in":"enclave","key_params":"ecdsa-p384","request_flags":[],"ack_flags":[],"warnings":[],"counter_split":false,"key_id":7,"claimed":"not-committed","exit":0}'
k1_sign='{"api":"hsm","op":"sign","key_id":7,"exit":0}'
k1_pub='{"api":"hsm","op":"pub_key_recovery","key_id":7,"exit":0}'
gen_head='{"api":"hsm","op":"key_generate","generated_in":"enclave","key_params":"ecdsa-p384","key_id":7'

# B3 reads a split and records it.
d=$(case_dir); echo "counter_split=0:0" >"$d/b3-split.txt"
expect_pass "B3 reading a split passes" "$d"
grep -q "^PASS counter-split: read as 0:0" "$work/out" || { echo "FAIL counter-split not read as 0:0"; cat "$work/out"; fail=1; }
# B4 is judged as the row first wrote it (Codex round 2 at 25f0b57e): the
# regression fixture is the original capture, one sign record that exited 0
# and a 64-byte signature, with B3 or without it.
b4_sign='{"api":"hsm","op":"sign","key_id":7,"exit":0}'
d=$(case_dir)
binfile "$d/b4-sig.bin" 'bytes(range(64))'
printf '%s\n' "$b4_sign" >"$d/b4-trace.jsonl"
expect_check "the original B4 sign record passes" signature "$d" "64 bytes (verified off the board, not here)"
grep -q "^PASS trace: .*b4-trace.jsonl keeps the row and records sign" "$work/out" ||
	{ echo "FAIL the B4 trace not judged"; cat "$work/out"; fail=1; }
echo "counter_split=0:0" >"$d/b3-split.txt"
expect_pass "B1 to B4 pass" "$d"

# files
d=$(case_dir); echo x >"$d/notes.txt"
expect_fail "a file the procedure does not name" files "$d"
d=$(case_dir); mkdir "$d/sub"
expect_fail "a directory the procedure does not name" files "$d"
d=$(case_dir); rm "$d/b2-sig.bin"
expect_fail "a missing required file" files "$d"
d=$(case_dir); rm "$d/b1-unit.txt"
expect_fail "a missing B1 file" files "$d"
d=$(case_dir); binfile "$d/b4-sig.bin" 'bytes(64)'
expect_fail "B4 captured in part" files "$d"

# B2 as the procedure stages it: the attest writes its two files, its trace
# and its lock file, b2-info.bin.lock, in a working directory of its own, and
# only the named files are copied into the capture. An attest run in the
# capture directory leaves the lock there, and the capture fails.
# shellcheck disable=SC2016 # the documented command, expanded where it runs
b2_cp='cp b2-info.bin b2-sig.bin b2-trace.jsonl "$capture"/'
if grep -qF -- "&& $b2_cp" "$root/docs/secure-key-handling/board-validation.md"; then
	echo "ok   the B2 step copies only the named files after the attest succeeds"
else
	echo "FAIL board-validation.md does not stage B2 with: && $b2_cp"; fail=1
fi
attest="$work/attest"
rm -rf "$attest"; mkdir "$attest"
for f in b2-info.bin b2-sig.bin b2-trace.jsonl; do cp "$good/$f" "$attest/$f"; done
: >"$attest/b2-info.bin.lock"
capture=$(case_dir)
for f in b2-info.bin b2-sig.bin b2-trace.jsonl; do rm "$capture/$f"; done
(cd "$attest" && eval "$b2_cp")
expect_pass "B2 staged from its own working directory passes" "$capture"
[ ! -e "$capture/b2-info.bin.lock" ] || { echo "FAIL the staged B2 copied the lock file"; fail=1; }
d=$(case_dir); : >"$d/b2-info.bin.lock"
expect_fail "the attest's lock file beside B2 in the capture" files "$d" "b2-info.bin.lock"
# Each attempt makes a new capture directory (Codex round 5 at 664c6d5f): a
# retry into an earlier attempt's directory could leave one attestation's
# signed region beside another's signature. In a new directory, a copy cut
# short after b2-info.bin, or after b2-sig.bin, leaves a B2 file missing.
# shellcheck disable=SC2016 # the documented command, expanded where it runs
b2_new='mkdir "$capture"'
if grep -qF -- "$b2_new" "$root/docs/secure-key-handling/board-validation.md"; then
	echo "ok   each attempt makes a new capture directory"
else
	echo "FAIL board-validation.md does not make each capture with: $b2_new"; fail=1
fi
capture="$work/attempt"
rm -rf "$capture"; eval "$b2_new"
if (eval "$b2_new") 2>/dev/null; then
	echo "FAIL $b2_new succeeded on an existing directory"; fail=1
else
	echo "ok   a second attempt cannot reuse the first attempt's directory"
fi
rm -rf "$capture"
for copied in "b2-info.bin" "b2-info.bin b2-sig.bin"; do
	d=$(case_dir)
	for f in b2-info.bin b2-sig.bin b2-trace.jsonl; do rm "$d/$f"; done
	for f in $copied; do cp "$attest/$f" "$d/$f"; done
	expect_fail "a B2 copy cut short after $copied, in a new capture" files "$d"
done
rm -rf "$attest"

# enclave-node
d=$(case_dir); echo "crw-rw---- 1 root xkmsd 245, 0 Jan  1 00:00 /dev/hsm0_ch1" >"$d/b1-node.txt"
expect_fail "another node name" enclave-node "$d"
d=$(case_dir); echo "brw-rw---- 1 root xkmsd 245, 0 Jan  1 00:00 /dev/hsm0_ch0" >"$d/b1-node.txt"
expect_fail "not a character device" enclave-node "$d"
d=$(case_dir); echo "crw-rw-rw- 1 root xkmsd 245, 0 Jan  1 00:00 /dev/hsm0_ch0" >"$d/b1-node.txt"
expect_fail "a wider mode" enclave-node "$d"
d=$(case_dir); echo "crw-rw----+ 1 root xkmsd 245, 0 Jan  1 00:00 /dev/hsm0_ch0" >"$d/b1-node.txt"
expect_fail "an access control list" enclave-node "$d"
d=$(case_dir); echo "crw-rw---- 1 xkmsd xkmsd 245, 0 Jan  1 00:00 /dev/hsm0_ch0" >"$d/b1-node.txt"
expect_fail "another owner" enclave-node "$d"
d=$(case_dir); echo "crw-rw---- 1 root root 245, 0 Jan  1 00:00 /dev/hsm0_ch0" >"$d/b1-node.txt"
expect_fail "another group" enclave-node "$d"
d=$(case_dir); echo "ls: /dev/hsm0_ch0: No such file or directory" >"$d/b1-node.txt"
expect_fail "no node" enclave-node "$d"

# daemon-unit
d=$(case_dir); printf 'Id=ele-nvm.service\nLoadState=loaded\nActiveState=failed\nSubState=failed\n' >"$d/b1-unit.txt"
expect_fail "the daemon not active" daemon-unit "$d"
d=$(case_dir); printf 'Id=ele-nvm.socket\nLoadState=loaded\nActiveState=active\nSubState=running\n' >"$d/b1-unit.txt"
expect_fail "not a service unit" daemon-unit "$d"
d=$(case_dir); printf 'Id=ele-nvm.service\nLoadState=not-found\nActiveState=inactive\nSubState=dead\n' >"$d/b1-unit.txt"
expect_fail "the unit not loaded" daemon-unit "$d"

# attestation
d=$(case_dir); python3 -I -c 'print(bytes(range(0xa0, 0xaf)).hex())' >"$d/b2-challenge.hex"
expect_fail "a 15-byte challenge" attestation "$d"
d=$(case_dir); echo "1" >"$d/b2-response-version.txt"
expect_fail "response version 1" attestation "$d"
d=$(case_dir); echo "4" >"$d/b2-response-version.txt"
expect_fail "response version 4" attestation "$d"
d=$(case_dir); binfile "$d/b2-sig.bin" 'bytes(95)'
expect_fail "a 95-byte signature" attestation "$d"
d=$(case_dir); binfile "$d/b2-sig.bin" 'bytes(97)'
expect_fail "a 97-byte signature" attestation "$d"
d=$(case_dir); binfile "$d/b2-info.bin" 'bytes(96)'
expect_fail "the challenge not in the signed region" attestation "$d"
d=$(case_dir); binfile "$d/b2-info.bin" 'bytes(range(0xa0, 0xb0)) * 2'
expect_fail "the challenge twice in the signed region" attestation "$d"
d=$(case_dir); : >"$d/b2-info.bin"
expect_fail "an empty signed region" attestation "$d"

# trace
d=$(case_dir); printf '%s\n' '{"api":"generic","op":"attest","exit":0}' >"$d/b2-trace.jsonl"
expect_fail "a trace that breaks the row" trace "$d"
d=$(case_dir); printf '%s\n' '{"api":"hsm","op":"attest","exit":1}' >"$d/b2-trace.jsonl"
expect_fail "no attest record that exited 0" trace "$d" "no attest record that exited 0"
d=$(case_dir); printf '%s\n' '{"api":"hsm","op":"attest","exit":false}' >"$d/b2-trace.jsonl"
expect_fail "an attest exit of false" trace "$d" 'attest record exit false is a bool, expected the integer 0'
d=$(case_dir); printf '%s\n' '{"api":"hsm","op":"attest","exit":0.0}' >"$d/b2-trace.jsonl"
expect_fail "an attest exit of 0.0" trace "$d" 'attest record exit 0.0 is a float, expected the integer 0'
d=$(case_dir); printf '%s\n' '{"api":"hsm","op":"attest","exit":"0"}' >"$d/b2-trace.jsonl"
expect_fail "an attest exit of \"0\"" trace "$d" 'attest record exit "0" is a str, expected the integer 0'
d=$(case_dir); printf '%s\n' '{"api":"hsm","op":"attest"}' >"$d/b2-trace.jsonl"
expect_fail "an attest record without an exit" trace "$d" 'attest record has no exit'
d=$(case_dir); printf '%s\n' '{"api":"hsm","op":"attest","exit":1}' '{"api":"hsm","op":"attest","exit":0}' >"$d/b2-trace.jsonl"
expect_pass "an attest retry that exits the integer 0" "$d"
d=$(case_dir); : >"$d/b2-trace.jsonl"
expect_fail "an empty trace" trace "$d"

# counter-split (B3): one bounded line; no B3 reply shows no split configured.
d=$(case_dir); echo "split ok" >"$d/b3-split.txt"
expect_fail "a split read in no known form" counter-split "$d"
# A B3-only capture reading counter_split=unconfigured, with no K1 or K2
# files, judges as on main: the format check records it.
d=$(case_dir); echo "counter_split=unconfigured" >"$d/b3-split.txt"
expect_check "a B3-only counter_split=unconfigured passes as on main" counter-split "$d" \
	"read as unconfigured (recorded; the split is provisioning's to judge)"
d=$(case_dir); printf 'counter_split=0:0\ncounter_split=1:1\n' >"$d/b3-split.txt"
expect_fail "two B3 lines" counter-split "$d" "b3-split.txt: 2 lines, one expected"
d=$(case_dir); binfile "$d/b3-split.txt" 'b"counter_split=0:0" + b" " * 240 + b"\n"'
expect_fail "a B3 file over 256 bytes" counter-split "$d" "b3-split.txt is larger than 256 bytes"

# signature and trace (B4): one sign record that exited 0, 64 bytes.
b4_dir() { # b4_dir <trace line>...: the good capture with B4, no B3
	local d
	d=$(case_dir)
	binfile "$d/b4-sig.bin" 'bytes(range(64))'
	printf '%s\n' "$@" >"$d/b4-trace.jsonl"
	echo "$d"
}
d=$(b4_dir "$b4_sign"); binfile "$d/b4-sig.bin" 'bytes(63)'
expect_fail "a 63-byte B4 signature" signature "$d" "b4-sig.bin is 63 bytes, not 64"
d=$(b4_dir '{"api":"hsm","op":"sign","key_id":7,"plaintext_key":"","exit":0}')
expect_fail "a B4 trace that breaks the row" trace "$d"
d=$(b4_dir '{"api":"hsm","op":"sign","key_id":7,"exit":1}')
expect_fail "a B4 sign that failed" trace "$d" "b4-trace.jsonl: no sign record that exited 0"
# B4 does not consult B3: a configured split is recorded, B4 still passes.
d=$(b4_dir "$b4_sign"); echo "counter_split=3:1" >"$d/b3-split.txt"
expect_check "B4 next to a configured split" signature "$d" "64 bytes"

# K1 and K2. The P-384 key is generated here, in the work directory, and
# removed with it: no key material is committed. The capture holds r||s and
# X||Y, as the enclave returns them.
k1="$work/k1"
mkdir "$k1"
openssl ecparam -name secp384r1 -genkey -noout -out "$k1/key.pem" 2>/dev/null
openssl ec -in "$k1/key.pem" -pubout -outform DER -out "$k1/pub.der" 2>/dev/null
binfile "$k1/k1-msg.bin" 'b"skh capture check K1 message " + bytes(range(256))'
openssl dgst -sha384 -sign "$k1/key.pem" -out "$k1/sig.der" "$k1/k1-msg.bin"
python3 -I - "$k1" <<'EOF'
import os, sys
d = sys.argv[1]
der = open(os.path.join(d, "sig.der"), "rb").read()
assert der[0] == 0x30 and der[1] == len(der) - 2
def integer(buf, at):
    assert buf[at] == 0x02
    n = buf[at + 1]
    return int.from_bytes(buf[at + 2:at + 2 + n], "big"), at + 2 + n
r, at = integer(der, 2)
s, _ = integer(der, at)
open(os.path.join(d, "k1-sig.bin"), "wb").write(r.to_bytes(48, "big") + s.to_bytes(48, "big"))
pub = open(os.path.join(d, "pub.der"), "rb").read()
assert pub[-97] == 0x04
open(os.path.join(d, "k1-pub.bin"), "wb").write(pub[-96:])
EOF
printf '%s\n' "$k1_gen" "$k1_sign" "$k1_pub" >"$k1/k1-trace.jsonl"
# The client's record of the refused generate (ele_trace.c), and parts of it.
k2_head='{"api":"hsm","op":"key_generate","generated_in":"enclave","key_params":"ml-dsa-65","request_flags":[]'
k2_tail='"warnings":[],"counter_split":false,"claimed":"not-committed","exit":4}'
k2_line="$k2_head,\"ack_flags\":[],$k2_tail"
printf '%s\n' "$k2_line" >"$k1/k2-trace.jsonl"

k_dir() { # k_dir: the good capture with the K1 and K2 files, no B3
	local d
	d=$(case_dir)
	cp "$k1/k1-sig.bin" "$k1/k1-pub.bin" "$k1/k1-msg.bin" "$k1/k1-trace.jsonl" "$k1/k2-trace.jsonl" "$d/"
	echo "$d"
}

d=$(k_dir)
# A valid K1 capture passes its host verdict (Codex round 2 at 25f0b57e);
# running K1 on the board stays blocked by docs/plans/764.md.
expect_check "a valid K1 capture passes; K2 passes" k1-signature "$d" \
	"k1-sig.bin verifies over k1-msg.bin (285 bytes) as ECDSA P-384 with SHA-384 under k1-pub.bin; k1-trace.jsonl holds one successful probe run of key 7"
grep -q "^PASS k2-unsupported: " "$work/out" || { echo "FAIL k2-unsupported not judged"; cat "$work/out"; fail=1; }
# K2 stands alone: it runs while K1 is blocked, so a B1/B2/K2 capture with no
# K1 file passes, with K1 skipped.
k2_dir() { # k2_dir: the good capture with the K2 trace only
	local d
	d=$(case_dir)
	cp "$k1/k2-trace.jsonl" "$d/"
	echo "$d"
}
d=$(k2_dir)
expect_pass "a B1/B2/K2 capture without K1 passes" "$d"
grep -q "^PASS k2-unsupported: " "$work/out" || { echo "FAIL k2-unsupported not judged without K1"; cat "$work/out"; fail=1; }
grep -q "^SKIP k1-signature: " "$work/out" || { echo "FAIL k1-signature not skipped without K1"; cat "$work/out"; fail=1; }
# The policy check reads an omitted request_flags as empty: K2's own check
# requires the member.
d=$(k2_dir); printf '%s\n' "${k2_line/\"request_flags\":\[\],/}" >"$d/k2-trace.jsonl"
expect_fail "a standalone K2 record without request_flags" k2-unsupported "$d" \
	"no request_flags, expected the explicit empty list"
d=$(k_dir); python3 -I -c 'import sys; p = sys.argv[1]; b = bytearray(open(p, "rb").read()); b[95] ^= 1; open(p, "wb").write(bytes(b))' "$d/k1-sig.bin"
expect_fail "an altered K1 signature" k1-signature "$d" "does not verify"
d=$(k_dir); echo "another message" >"$d/k1-msg.bin"
expect_fail "a K1 signature over another message" k1-signature "$d" "does not verify"
d=$(k_dir); binfile "$d/k1-sig.bin" 'bytes(range(64))'
expect_fail "a 64-byte K1 signature" k1-signature "$d" "k1-sig.bin is 64 bytes, not 96"
d=$(k_dir); binfile "$d/k1-pub.bin" 'bytes(range(64))'
expect_fail "a 64-byte K1 public key" k1-signature "$d" "k1-pub.bin is 64 bytes, not 96"
d=$(k_dir); binfile "$d/k1-pub.bin" 'bytes(range(96))'
expect_fail "a K1 public key not on the curve" k1-signature "$d" "does not verify"
d=$(k_dir); printf '%s\n' '{"api":"hsm","op":"sign","key_id":7,"exit":0}' >"$d/k1-trace.jsonl"
expect_fail "a K1 trace without pub_key_recovery" k1-signature "$d" "no pub_key_recovery record that exited 0"
d=$(k_dir); printf '%s\n' '{"api":"hsm","op":"sign","key_id":7,"exit":1}' \
	'{"api":"hsm","op":"pub_key_recovery","key_id":7,"exit":0}' >"$d/k1-trace.jsonl"
expect_fail "a K1 sign that did not exit 0" k1-signature "$d" "no sign record that exited 0"
d=$(k_dir); echo x >"$d/k3-trace.jsonl"
expect_fail "a K file the procedure does not name" files "$d" "k3-trace.jsonl"
# The K1 and K2 files themselves are named: only the other file is refused.
if grep "^FAIL files: " "$work/out" | grep -q "k[12]-"; then
	echo "FAIL the files check refused a K1 or K2 file"; cat "$work/out"; fail=1
fi
# K2 names one file, its trace: a K2 file the step does not name fails.
d=$(k_dir); echo x >"$d/k2-out.txt"
expect_fail "a K2 file the step does not name" files "$d" "k2-out.txt"
if grep "^FAIL files: " "$work/out" | grep -q "k2-trace"; then
	echo "FAIL the files check refused the K2 trace"; cat "$work/out"; fail=1
fi
d=$(k_dir); rm "$d/k1-pub.bin"
expect_fail "K1 captured in part" files "$d" "K1 (k1-pub.bin missing)"
# K2 is the refusal of gen ml-dsa-65 with exit 4, before any enclave call.
d=$(k_dir); printf '%s\n' "${k2_line/\"exit\":4/\"exit\":0}" >"$d/k2-trace.jsonl"
expect_fail "a K2 record with exit 0" k2-unsupported "$d" "no key_generate record that exited 4"
d=$(k_dir); printf '%s\n' '{"api":"hsm","op":"key_generate","generated_in":"enclave","request_flags":[],"exit":4}' \
	'{"api":"hsm","op":"key_generate","generated_in":"enclave","request_flags":[],"exit":0}' >"$d/k2-trace.jsonl"
expect_fail "a K2 trace with a generate that went further" k2-unsupported "$d" "2 operation records"
d=$(k_dir); printf '%s\n' "${k2_line/\"request_flags\":\[\]/\"request_flags\":[\"strict\"]}" >"$d/k2-trace.jsonl"
expect_fail "a K2 record that sent a flag" k2-unsupported "$d"
d=$(k_dir); printf '%s\n' "${k2_line/\"exit\":4/\"exit\":true}" >"$d/k2-trace.jsonl"
expect_fail "a K2 exit of true" k2-unsupported "$d" "is a bool, expected the integer 4"
# K2 is bound to its command, gen ml-dsa-65: a refusal of another parameter,
# of another command, or a record that names no parameter fails.
k2_bare='{"api":"hsm","op":"key_generate","generated_in":"enclave","request_flags":[]'
d=$(k_dir); printf '%s\n' "${k2_line/\"key_params\":\"ml-dsa-65\"/\"key_params\":\"ecdsa-p384\"}" >"$d/k2-trace.jsonl"
expect_fail "a K2 refusal of another key parameter" k2-unsupported "$d" 'key_params "ecdsa-p384", expected "ml-dsa-65"'
d=$(k_dir); printf '%s\n' "$k2_bare,\"ack_flags\":[],$k2_tail" >"$d/k2-trace.jsonl"
expect_fail "a K2 record that names no key parameter" k2-unsupported "$d" 'no key_params, expected "ml-dsa-65"'
d=$(k_dir); printf '%s\n' '{"api":"hsm","op":"sign","key_id":7,"exit":4}' >"$d/k2-trace.jsonl"
expect_fail "a K2 refusal from another command (sign)" k2-unsupported "$d" "no key_generate record that exited 4"
# A record that names a member twice is refused: the default decoder keeps
# the last value, so the flags sent or the exit would be the reader's choice
# (Codex round 4 at 5d4627c2). Each fixture's last values are the good ones.
for member in request_flags exit; do
	set -- "$member"
	case "$1" in
	request_flags) dup="${k1_gen/\"request_flags\":\[\]/\"request_flags\":[\"strict\",\"monotonic\"],\"request_flags\":[]}" ;;
	*) dup="${k1_gen/\"exit\":0/\"exit\":1,\"exit\":0}" ;;
	esac
	d=$(k_dir); printf '%s\n' "$dup" "$k1_sign" "$k1_pub" >"$d/k1-trace.jsonl"
	expect_fail "a K1 key_generate record with two $1 members" k1-signature "$d" "member '$1' appears more than once in one object"
	rc=0; python3 -I - "$check" "$d/k1-trace.jsonl" >"$work/out" 2>&1 <<'EOF' || rc=$?
import importlib.util, sys
spec = importlib.util.spec_from_file_location("skh_capture_check", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
try:
    mod.trace_records("k1-trace.jsonl", open(sys.argv[2], "rb").read())
except mod.Failed as err:
    print(err)
    sys.exit(1)
EOF
	if [ "$rc" = 1 ] && grep -qF "k1-trace.jsonl: a record names the member \"$1\" more than once" "$work/out"; then
		echo "ok   the capture check's own decoder refuses two $1 members"
	else
		echo "FAIL the capture check's own decoder took two $1 members: rc=$rc"; cat "$work/out"; fail=1
	fi
done
# The K2 record likewise: the first value of each pair is a bad one, the
# last the good one, so a decoder that kept the last would pass it.
for dup in "${k2_head/\"request_flags\":\[\]/\"request_flags\":[\"strict\"],\"request_flags\":[]},\"ack_flags\":[],$k2_tail request_flags" \
	"$k2_head,\"ack_flags\":[],\"exit\":0,$k2_tail exit" \
	"${k2_head/\"key_params\":\"ml-dsa-65\"/\"key_params\":\"ecdsa-p384\",\"key_params\":\"ml-dsa-65\"},\"ack_flags\":[],$k2_tail key_params"; do
	member=${dup##* }
	d=$(k_dir); printf '%s\n' "${dup% *}" >"$d/k2-trace.jsonl"
	expect_fail "a K2 record with two $member members" k2-unsupported "$d" "member '$member' appears more than once in one object"
done

# A K1 input that is not a regular file is refused before anything is opened:
# a FIFO would block the read.
d=$(k_dir); rm "$d/k1-pub.bin"; mkfifo "$d/k1-pub.bin"
rc=0; timeout 20 python3 -I "$check" "$d" >"$work/out" 2>&1 || rc=$?
if [ "$rc" = 124 ]; then
	echo "FAIL a FIFO at k1-pub.bin: the checker hung"; fail=1
elif [ "$rc" = 1 ] && grep -q "^FAIL k1-signature: K1 not judged, nothing opened: k1-pub.bin is not a regular file" "$work/out" &&
	grep -q "^PASS k2-unsupported: " "$work/out" && grep -q "^SUMMARY skh-capture-check: FAIL" "$work/out"; then
	echo "ok   a FIFO at k1-pub.bin fails K1 without a read"
else
	echo "FAIL a FIFO at k1-pub.bin: rc=$rc"; cat "$work/out"; fail=1
fi
d=$(k_dir); rm "$d/k1-trace.jsonl"; ln -s "$k1/k1-trace.jsonl" "$d/k1-trace.jsonl"
expect_fail "a symlinked K1 trace" k1-signature "$d" "k1-trace.jsonl is not a regular file"
d=$(k_dir); rm "$d/k2-trace.jsonl"; ln -s "$k1/k2-trace.jsonl" "$d/k2-trace.jsonl"
expect_fail "a symlinked K2 trace" k2-unsupported "$d" "K2 not judged, nothing opened: k2-trace.jsonl is not a regular file"

# K1 waits for B3 evidence that no result gives; a configured split read by
# B3 contradicts the probe's own generate record.
d=$(k_dir); echo "counter_split=3:1" >"$d/b3-split.txt"
expect_fail "K1 after B3 read a configured split" k1-signature "$d" "K1: B3 read the configured split 3:1"
grep -q "^PASS counter-split: read as 3:1" "$work/out" || { echo "FAIL counter-split not read as 3:1"; cat "$work/out"; fail=1; }
# B3 reading unconfigured is no evidence K1 may use: no B3 reply shows it.
d=$(k_dir); echo "counter_split=unconfigured" >"$d/b3-split.txt"
expect_fail "K1 next to B3 reading unconfigured" k1-signature "$d" "K1: b3-split.txt reads counter_split=unconfigured, which no B3 reply shows"
grep -q "^PASS counter-split: read as unconfigured" "$work/out" || { echo "FAIL counter-split not read as unconfigured"; cat "$work/out"; fail=1; }

# The signing key and the recovered key are one key.
d=$(k_dir); printf '%s\n' "$k1_gen" "$k1_sign" '{"api":"hsm","op":"pub_key_recovery","key_id":8,"exit":0}' >"$d/k1-trace.jsonl"
expect_fail "K1 sign and pub_key_recovery of different keys" k1-signature "$d" "name keys 7, 8; one probe run uses one key"
d=$(k_dir); printf '%s\n' "$k1_gen" '{"api":"hsm","op":"sign","key_id":"7","exit":0}' "$k1_pub" >"$d/k1-trace.jsonl"
expect_fail "a K1 key_id that is not an integer" k1-signature "$d" 'the sign record key_id "7", expected an integer in 1..4294967295'
# A probe key_id is a uint32_t key identifier, and 0 names no key: 1 and
# 4294967295 pass, 0, -1 and 4294967296 fail (Codex round 2 at 25f0b57e).
k1_ids() { # k1_ids <key_id>: the good K capture whose three probe records name <key_id>
	local d
	d=$(k_dir)
	printf '%s\n' "${k1_gen/\"key_id\":7/\"key_id\":$1}" "${k1_sign/\"key_id\":7/\"key_id\":$1}" \
		"${k1_pub/\"key_id\":7/\"key_id\":$1}" >"$d/k1-trace.jsonl"
	echo "$d"
}
for id in 1 4294967295; do
	d=$(k1_ids "$id")
	expect_check "a K1 key_id of $id passes" k1-signature "$d" "one successful probe run of key $id"
done
for id in 0 -1 4294967296; do
	d=$(k1_ids "$id")
	expect_fail "a K1 key_id of $id" k1-signature "$d" "the key_generate record key_id $id, expected an integer in 1..4294967295"
done

# K2 holds the one refused generate and nothing that went further.
d=$(k_dir); printf '%s\n' "$k2_head,\"ack_flags\":[],\"key_id\":9,$k2_tail" >"$d/k2-trace.jsonl"
expect_fail "a K2 record with a key_id" k2-unsupported "$d" "a refused generate returns no key"
d=$(k_dir); printf '%s\n' "$k2_head,\"ack_flags\":[\"strict\"],$k2_tail" >"$d/k2-trace.jsonl"
expect_fail "a K2 record with acknowledged flags" k2-unsupported "$d" 'ack_flags ["strict"], expected []'
d=$(k_dir); printf '%s\n' "${k2_line/\"claimed\":\"not-committed\"/\"claimed\":\"committed-not-rollback-protected\"}" >"$d/k2-trace.jsonl"
expect_fail "a K2 record with a committed outcome" k2-unsupported "$d" 'claimed "committed-not-rollback-protected"'
d=$(k_dir); printf '%s\n' "$k2_head,$k2_tail" >"$d/k2-trace.jsonl"
expect_fail "a K2 record without ack_flags" k2-unsupported "$d" "no ack_flags, expected the explicit empty list"
# An interrupted trace write: the client keeps exit 4 when the write fails,
# and a record cut after its closing brace still parses. Only the newline
# shows the write completed.
d=$(k_dir); printf '%s' "$k2_line" >"$d/k2-trace.jsonl"
expect_fail "a K2 trace cut before its final newline" k2-unsupported "$d" \
	"the trace does not end with a newline, an incomplete or interrupted write"
d=$(k_dir); printf '%s' "${k2_line%\"exit\":4\}}" >"$d/k2-trace.jsonl"
expect_fail "a K2 trace cut inside its record" k2-unsupported "$d" "the trace does not end with a newline"
d=$(k_dir); printf '%s\n' "$k2_line" '{"api":"hsm","op":"attest","exit":0}' >"$d/k2-trace.jsonl"
expect_fail "a K2 trace with a second operation record" k2-unsupported "$d" "2 operation records"
# The refusal never reaches the enclave: a warning or a split is a reply.
d=$(k_dir); printf '%s\n' "${k2_line/\"warnings\":\[\]/\"warnings\":[\"counter\"]}" >"$d/k2-trace.jsonl"
expect_fail "a K2 record with a warning" k2-unsupported "$d" 'warnings ["counter"], expected []'
d=$(k_dir); printf '%s\n' "${k2_line/\"warnings\":\[\],/}" >"$d/k2-trace.jsonl"
expect_fail "a K2 record without warnings" k2-unsupported "$d" "no warnings, expected the explicit empty list"
d=$(k_dir); printf '%s\n' "${k2_line/\"counter_split\":false/\"counter_split\":true}" >"$d/k2-trace.jsonl"
expect_fail "a K2 record with counter_split true" k2-unsupported "$d" "counter_split true, expected false"
d=$(k_dir); printf '%s\n' "${k2_line/\"counter_split\":false/\"counter_split\":0}" >"$d/k2-trace.jsonl"
expect_fail "a K2 record with counter_split 0" k2-unsupported "$d" "counter_split 0, expected false"


# The K1 trace holds the one probe run: generate, sign, pub_key_recovery,
# once each and in that order; the probe stops at its first failure.
seq_msg="one probe run writes exactly sign, pub_key_recovery, once each and in that order, after one key_generate or without it"
# The two records the plan names, sign and pub_key_recovery of one key with
# exit 0, pass without a key_generate record (Codex round 3 at b9dd9737).
d=$(k_dir); printf '%s\n' "$k1_sign" "$k1_pub" >"$d/k1-trace.jsonl"
expect_check "a K1 trace of sign and pub_key_recovery only passes" k1-signature "$d" \
	"k1-sig.bin verifies over k1-msg.bin (285 bytes) as ECDSA P-384 with SHA-384 under k1-pub.bin; k1-trace.jsonl holds one successful probe run of key 7"
d=$(k_dir); printf '%s\n' "$k1_sign" '{"api":"hsm","op":"pub_key_recovery","key_id":8,"exit":0}' >"$d/k1-trace.jsonl"
expect_fail "a K1 sign and pub_key_recovery of different keys, no generate" k1-signature "$d" "name keys 7, 8; one probe run uses one key"
d=$(k_dir); printf '%s\n' "$k1_pub" "$k1_sign" >"$d/k1-trace.jsonl"
expect_fail "a K1 trace of pub_key_recovery before sign, no generate" k1-signature "$d" "$seq_msg"
d=$(k_dir); printf '%s\n' "$k1_gen" "$k1_gen" "$k1_sign" "$k1_pub" >"$d/k1-trace.jsonl"
expect_fail "a K1 trace with two generates" k1-signature "$d" "$seq_msg"
d=$(k_dir); printf '%s\n' "$k1_gen" '{"api":"hsm","op":"sign","key_id":7,"exit":1}' "$k1_sign" "$k1_pub" >"$d/k1-trace.jsonl"
expect_fail "a K1 sign that failed, then succeeded" k1-signature "$d" "$seq_msg"
d=$(k_dir); printf '%s\n' "$k1_gen" "$k1_sign" "$k1_sign" "$k1_pub" >"$d/k1-trace.jsonl"
expect_fail "a K1 trace with a duplicated sign" k1-signature "$d" "$seq_msg"
d=$(k_dir); printf '%s\n' "$k1_gen" "$k1_pub" "$k1_sign" >"$d/k1-trace.jsonl"
expect_fail "a K1 trace with pub_key_recovery before sign" k1-signature "$d" "$seq_msg"
d=$(k_dir); printf '%s\n' "$k1_pub" "$k1_sign" "$k1_gen" >"$d/k1-trace.jsonl"
expect_fail "a K1 trace in reverse order" k1-signature "$d" "$seq_msg"
d=$(k_dir); printf '%s\n' \
	'{"api":"hsm","op":"key_generate","generated_in":"enclave","key_params":"ecdsa-p384","request_flags":[],"ack_flags":[],"warnings":[],"counter_split":false,"key_id":8,"claimed":"not-committed","exit":0}' \
	"$k1_sign" "$k1_pub" >"$d/k1-trace.jsonl"
expect_fail "a K1 generate of another key" k1-signature "$d" "name keys 7, 8; one probe run uses one key"
d=$(k_dir); printf '%s\n' "$k1_gen" "$k1_sign" "$k1_pub" \
	'{"api":"hsm","op":"key_delete","key_id":7,"request_flags":[],"ack_flags":[],"warnings":[],"counter_split":false,"claimed":"committed-not-rollback-protected","exit":0}' \
	>"$d/k1-trace.jsonl"
expect_fail "a K1 trace with a committed key_delete" k1-signature "$d" "$seq_msg"
d=$(k_dir); printf '%s\n' "$k1_gen" "$k1_sign" "$k1_pub" '{"api":"hsm","op":"attest","exit":0}' >"$d/k1-trace.jsonl"
expect_fail "a K1 trace with an attest" k1-signature "$d" "$seq_msg"
# The probe's generate keeps the key in RAM.
d=$(k_dir); printf '%s\n' "$gen_head,\"request_flags\":[],\"ack_flags\":[],\"warnings\":[],\"counter_split\":false,\"claimed\":\"committed-not-rollback-protected\",\"exit\":0}" \
	"$k1_sign" "$k1_pub" >"$d/k1-trace.jsonl"
expect_fail "a K1 generate that claims a committed key" k1-signature "$d" 'claimed "committed-not-rollback-protected", expected "not-committed"'
d=$(k_dir); printf '%s\n' "$gen_head,\"request_flags\":[],\"ack_flags\":[],\"warnings\":[],\"counter_split\":true,\"claimed\":\"not-committed\",\"exit\":0}" \
	"$k1_sign" "$k1_pub" >"$d/k1-trace.jsonl"
expect_fail "a K1 generate with counter_split true" k1-signature "$d" "counter_split true, expected false"
d=$(k_dir); printf '%s\n' "$gen_head,\"request_flags\":[],\"ack_flags\":[],\"counter_split\":false,\"claimed\":\"not-committed\",\"exit\":0}" \
	"$k1_sign" "$k1_pub" >"$d/k1-trace.jsonl"
expect_fail "a K1 generate without warnings" k1-signature "$d" "no warnings, expected the explicit empty list"
d=$(k_dir); printf '%s\n' "$gen_head,\"request_flags\":[],\"warnings\":[],\"counter_split\":false,\"claimed\":\"not-committed\",\"exit\":0}" \
	"$k1_sign" "$k1_pub" >"$d/k1-trace.jsonl"
expect_fail "a K1 generate without ack_flags" k1-signature "$d" "no ack_flags, expected the explicit empty list"
d=$(k_dir); printf '%s\n' "$gen_head,\"request_flags\":[],\"ack_flags\":[],\"warnings\":[\"counter\"],\"counter_split\":false,\"claimed\":\"not-committed\",\"exit\":0}" \
	"$k1_sign" "$k1_pub" >"$d/k1-trace.jsonl"
expect_fail "a K1 generate with a warning" k1-signature "$d"
d=$(k_dir); printf '%s\n' "$gen_head,\"request_flags\":[],\"ack_flags\":[],\"warnings\":[],\"counter_split\":false,\"claimed\":\"not-committed\",\"exit\":1}" \
	"$k1_sign" "$k1_pub" >"$d/k1-trace.jsonl"
expect_fail "a K1 generate that failed" k1-signature "$d" "the key_generate record exit 1, expected the integer 0"
# The generate asks for the key K1 judges: a P-384 signature and key next to
# a generate of another parameter, or of none named, fail (Codex round 4 at
# 5d4627c2).
d=$(k_dir); printf '%s\n' "${k1_gen/\"key_params\":\"ecdsa-p384\"/\"key_params\":\"ecdsa-p256\"}" "$k1_sign" "$k1_pub" >"$d/k1-trace.jsonl"
expect_fail "a K1 generate of ecdsa-p256 next to a valid P-384 signature" k1-signature "$d" \
	'the key_generate record has key_params "ecdsa-p256", expected "ecdsa-p384"'
d=$(k_dir); printf '%s\n' "${k1_gen/\"key_params\":\"ecdsa-p384\",/}" "$k1_sign" "$k1_pub" >"$d/k1-trace.jsonl"
expect_fail "a K1 generate that names no key parameter" k1-signature "$d" \
	'the key_generate record has no key_params, expected "ecdsa-p384"'
# key_params belongs to the generate alone (ele_trace.c refuses it on any
# other record): a sign or a public key recovery that names a curve, next to
# a valid P-384 signature and key, fails (Codex round 5 at 664c6d5f).
d=$(k_dir); printf '%s\n' "$k1_gen" "${k1_sign/\"key_id\":7,/\"key_id\":7,\"key_params\":\"ecdsa-p256\",}" "$k1_pub" >"$d/k1-trace.jsonl"
expect_fail "a K1 sign record that names ecdsa-p256 next to a valid P-384 signature" k1-signature "$d" \
	"FAIL 2 sign: refused: key_params on sign: only a key_generate record names the key parameters it asked for"
d=$(k_dir); printf '%s\n' "${k1_sign/\"key_id\":7,/\"key_id\":7,\"key_params\":\"ecdsa-p256\",}" "$k1_pub" >"$d/k1-trace.jsonl"
expect_fail "a K1 sign record that names ecdsa-p256, no generate" k1-signature "$d" \
	"FAIL 1 sign: refused: key_params on sign"
d=$(k_dir); printf '%s\n' "$k1_gen" "$k1_sign" "${k1_pub/\"key_id\":7,/\"key_id\":7,\"key_params\":\"ecdsa-p384\",}" >"$d/k1-trace.jsonl"
expect_fail "a K1 pub_key_recovery record that names key_params" k1-signature "$d" \
	"FAIL 3 pub_key_recovery: refused: key_params on pub_key_recovery"

# A message larger than ele_client signs (ELE_MSG_MAX, 65536 bytes) fails K1
# before openssl, even with a good signature over it; 65536 bytes pass.
k1_resign() { # k1_resign <dir>: sign <dir>/k1-msg.bin with the test key into <dir>/k1-sig.bin
	openssl dgst -sha384 -sign "$k1/key.pem" -out "$1/sig.der" "$1/k1-msg.bin"
	python3 -I -c '
import sys
der = open(sys.argv[1] + "/sig.der", "rb").read()
def integer(buf, at):
    n = buf[at + 1]
    return int.from_bytes(buf[at + 2:at + 2 + n], "big"), at + 2 + n
r, at = integer(der, 2)
s, _ = integer(der, at)
open(sys.argv[1] + "/k1-sig.bin", "wb").write(r.to_bytes(48, "big") + s.to_bytes(48, "big"))
' "$1"
	rm "$1/sig.der"
}
d=$(k_dir); binfile "$d/k1-msg.bin" 'bytes(range(256)) * 256'; k1_resign "$d"
expect_check "a 65536-byte K1 message passes" k1-signature "$d" "over k1-msg.bin (65536 bytes)"
d=$(k_dir); binfile "$d/k1-msg.bin" 'bytes(range(256)) * 256 + b"x"'; k1_resign "$d"
expect_fail "a 65537-byte K1 message" k1-signature "$d" "k1-msg.bin is larger than 65536 bytes, the most ele_client signs (ELE_MSG_MAX); not verified"

# An input replaced after the type check is judged on the opened descriptor:
# a FIFO is not waited on, a symbolic link is not followed, and another
# regular file (here a copy with the same bytes, as from another run) is not
# the file the check found.
# swap.py <checker> <dir> <file> fifo|link|regular|rewrite|delete|create <step> <k1> [read]:
# replace <file> once the step's regular_inputs passed, or with "read" once
# the file was first read, or with the step "files" once the files check took
# the inventory, then run the checker on <dir>. "rewrite" writes
# counter_split=unconfigured into the same file; "delete" removes it;
# "create" puts a regular copy of <k1>/<file> at the name, whatever is there.
cat >"$work/swap.py" <<'EOF'
import importlib.util, os, shutil, sys
check, d, name, kind, step, k1 = sys.argv[1:7]
after_read = sys.argv[7:] == ["read"]
spec = importlib.util.spec_from_file_location("skh_capture_check", check)
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
done = []
def swap():
    if done:
        return
    done.append(1)
    path = os.path.join(d, name)
    if kind == "rewrite":
        with open(path, "wb") as fh:
            fh.write(b"counter_split=unconfigured\n")
        return
    if kind == "delete":
        os.unlink(path)
        return
    if kind == "create":
        tmp = os.path.join(os.path.dirname(d), "swap.tmp")
        shutil.copyfile(os.path.join(k1, name), tmp)
        os.replace(tmp, path)
        return
    if kind == "regular":
        tmp = os.path.join(os.path.dirname(d), "swap.tmp")
        shutil.copyfile(path, tmp)
        os.replace(tmp, path)
        return
    os.unlink(path)
    if kind == "fifo":
        os.mkfifo(path)
    else:
        os.symlink(os.path.join(k1, name), path)
orig_inputs, orig_read = mod.regular_inputs, mod.read_snapshot
def swapped_inputs(capture, what, names):
    orig_inputs(capture, what, names)
    if not after_read and what == step + " not judged":
        swap()
def swapped_read(capture, fname, *args, **kw):
    data = orig_read(capture, fname, *args, **kw)
    if after_read and fname == name:
        swap()
    return data
orig_files = mod.check_files
def swapped_files(capture):
    try:
        return orig_files(capture)
    finally:
        if step == "files":
            swap()
mod.regular_inputs, mod.read_snapshot, mod.check_files = swapped_inputs, swapped_read, swapped_files
sys.exit(mod.main(["skh-capture-check", d]))
EOF
for swap in "k1-msg.bin fifo K1 k1-signature" "k1-trace.jsonl link K1 k1-signature" "k2-trace.jsonl fifo K2 k2-unsupported" \
	"k2-trace.jsonl link K2 k2-unsupported" "k1-trace.jsonl regular K1 k1-signature" "k2-trace.jsonl regular K2 k2-unsupported" \
	"b1-node.txt regular B1 enclave-node" "b1-node.txt fifo B1 enclave-node" "b2-challenge.hex regular B2 attestation"; do
	# shellcheck disable=SC2086 # four words: file, kind, step, check
	set -- $swap
	case "$2" in
	fifo) want="$1 is not a regular file when opened; not read" ;;
	link) want="$1 is not a regular file when opened (a symbolic link); not read" ;;
	*) want="$1 when opened is not the file the first check found (replaced or changed); not read" ;;
	esac
	d=$(k_dir); rc=0; timeout 20 python3 -I "$work/swap.py" "$check" "$d" "$1" "$2" "$3" "$k1" >"$work/out" 2>&1 || rc=$?
	if [ "$rc" = 124 ]; then
		echo "FAIL $1 replaced by a $2 after the check: the checker hung"; fail=1
	elif [ "$rc" = 1 ] && grep -q "^FAIL $4: " "$work/out" && grep -qF -- "$want" "$work/out"; then
		echo "ok   $1 replaced by a $2 after the check fails $3"
	else
		echo "FAIL $1 replaced by a $2 after the check: rc=$rc"; cat "$work/out"; fail=1
	fi
done

# A required input that is a FIFO is refused before anything is opened, and
# one larger than its bound is not read in full.
for fifo in "b1-unit.txt B1 daemon-unit" "b2-trace.jsonl B2 trace"; do
	# shellcheck disable=SC2086 # three words: file, step, check
	set -- $fifo
	d=$(case_dir); rm "$d/$1"; mkfifo "$d/$1"
	rc=0; timeout 20 python3 -I "$check" "$d" >"$work/out" 2>&1 || rc=$?
	if [ "$rc" = 124 ]; then
		echo "FAIL a FIFO at $1: the checker hung"; fail=1
	elif [ "$rc" = 1 ] && grep -qF "FAIL $3: $2 not judged, nothing opened: $1 is not a regular file" "$work/out"; then
		echo "ok   a FIFO at the required $1 fails $3 without a read"
	else
		echo "FAIL a FIFO at the required $1: rc=$rc"; cat "$work/out"; fail=1
	fi
done
d=$(case_dir); binfile "$d/b1-node.txt" 'b"crw-rw---- 1 root xkmsd 245, 0 Jan  1 00:00 /dev/hsm0_ch0" + b" " * 5000 + b"\n"'
expect_fail "a b1-node.txt over 4096 bytes" enclave-node "$d" "b1-node.txt is larger than 4096 bytes"

# A file replaced or rewritten between two checks that judge it: the later
# check refuses it instead of reading other bytes. B3's one reading is the one
# K1 judges.
d=$(b4_dir "$b4_sign")
rc=0; timeout 20 python3 -I "$work/swap.py" "$check" "$d" b4-trace.jsonl regular B4 "$k1" read >"$work/out" 2>&1 || rc=$?
if [ "$rc" = 1 ] && grep -q "^PASS trace: .*b4-trace.jsonl keeps the row and records sign" "$work/out" &&
	grep -qF "FAIL signature: B4 not judged, nothing opened: b4-trace.jsonl was replaced or changed after the first check" "$work/out"; then
	echo "ok   b4-trace.jsonl replaced between the trace and signature checks fails B4"
else
	echo "FAIL b4-trace.jsonl replaced between checks: rc=$rc"; cat "$work/out"; fail=1
fi
d=$(k_dir); echo "counter_split=3:1" >"$d/b3-split.txt"
rc=0; timeout 20 python3 -I "$work/swap.py" "$check" "$d" b3-split.txt rewrite B3 "$k1" read >"$work/out" 2>&1 || rc=$?
if [ "$rc" = 1 ] && grep -q "^PASS counter-split: read as 3:1" "$work/out" &&
	grep -qF "FAIL k1-signature: K1: b3-split.txt not usable next to the K1 capture (B3 not judged, nothing opened: b3-split.txt was replaced or changed after the first check)" "$work/out"; then
	echo "ok   b3-split.txt rewritten to unconfigured after B3 read it fails K1"
else
	echo "FAIL b3-split.txt rewritten after B3: rc=$rc"; cat "$work/out"; fail=1
fi
# B3 and K1 together open b3-split.txt once.
cat >"$work/opens.py" <<'EOF'
import importlib.util, os, sys
check, d = sys.argv[1:3]
spec = importlib.util.spec_from_file_location("skh_capture_check", check)
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
opens = []
real_open = os.open
def counting_open(path, *args, **kw):
    if os.fspath(path).endswith("b3-split.txt"):
        opens.append(path)
    return real_open(path, *args, **kw)
os.open = counting_open
rc = mod.main(["skh-capture-check", d])
print(f"b3-split.txt opened {len(opens)} times")
sys.exit(rc)
EOF
d=$(k_dir); echo "counter_split=3:1" >"$d/b3-split.txt"
binfile "$d/b4-sig.bin" 'bytes(range(64))'
printf '%s\n' "$b4_sign" >"$d/b4-trace.jsonl"
rc=0; python3 -I "$work/opens.py" "$check" "$d" >"$work/out" 2>&1 || rc=$?
if [ "$rc" = 1 ] && grep -q "^b3-split.txt opened 1 times" "$work/out" &&
	grep -q "^PASS counter-split: read as 3:1" "$work/out" &&
	grep -q "^PASS signature: 64 bytes" "$work/out" &&
	grep -qF "FAIL k1-signature: K1: B3 read the configured split 3:1" "$work/out"; then
	echo "ok   B3 and K1 judge one read of b3-split.txt"
else
	echo "FAIL one read of b3-split.txt: rc=$rc"; cat "$work/out"; fail=1
fi

# The files check takes the inventory: a file of a step it found that is gone
# when the step is judged fails that step, never SKIP (Codex round 2 at
# 25f0b57e).
for gone in "k1-sig.bin K1 k1-signature k" "k1-trace.jsonl K1 k1-signature k" "k2-trace.jsonl K2 k2-unsupported k" \
	"b3-split.txt B3 counter-split k" "b4-sig.bin B4 signature b4" "b4-trace.jsonl B4 trace b4"; do
	# shellcheck disable=SC2086 # four words: file, step, check, capture
	set -- $gone
	if [ "$4" = k ]; then d=$(k_dir); echo "counter_split=3:1" >"$d/b3-split.txt"; else d=$(b4_dir "$b4_sign"); fi
	rc=0; timeout 20 python3 -I "$work/swap.py" "$check" "$d" "$1" delete files "$k1" >"$work/out" 2>&1 || rc=$?
	if [ "$rc" = 1 ] && grep -q "^PASS files: " "$work/out" &&
		grep -qF "FAIL $3: $2 not judged, nothing opened: $1 missing" "$work/out" && ! grep -q "^SKIP $3: " "$work/out"; then
		echo "ok   $1 removed after the inventory fails $3"
	else
		echo "FAIL $1 removed after the inventory: rc=$rc"; cat "$work/out"; fail=1
	fi
done

# A name the inventory found missing or not a regular file stays refused when
# a regular file with the right bytes appears there before its step reads it
# (Codex round 4 at 5d4627c2).
for late in "b1-unit.txt fifo B1 daemon-unit" "b2-sig.bin missing B2 attestation" \
	"k1-pub.bin fifo K1 k1-signature" "k1-msg.bin missing K1 k1-signature"; do
	# shellcheck disable=SC2086 # four words: file, state at the inventory, step, check
	set -- $late
	d=$(k_dir); rm "$d/$1"
	case "$2" in
	fifo) mkfifo "$d/$1"; want="$1 is not a regular file in the inventory" ;;
	*) want="$1 missing from the inventory" ;;
	esac
	case "$1" in b*) src=$good ;; *) src=$k1 ;; esac
	rc=0; timeout 20 python3 -I "$work/swap.py" "$check" "$d" "$1" create files "$src" >"$work/out" 2>&1 || rc=$?
	if [ "$rc" = 124 ]; then
		echo "FAIL $1 $2 at the inventory, then a regular file: the checker hung"; fail=1
	elif [ "$rc" = 1 ] && [ -f "$d/$1" ] && grep -q "^FAIL files: " "$work/out" &&
		grep -qF "FAIL $4: $3 not judged, nothing opened: $want" "$work/out" && ! grep -q "^PASS $4: " "$work/out"; then
		echo "ok   $1 $2 at the inventory, then a regular file, fails $4"
	else
		echo "FAIL $1 $2 at the inventory, then a regular file: rc=$rc"; cat "$work/out"; fail=1
	fi
done

# An unusable TMPDIR fails K1 with a message; K2 and the summary still run.
d=$(k_dir); : >"$work/notadir"
rc=0; TMPDIR="$work/notadir" python3 -I "$check" "$d" >"$work/out" 2>&1 || rc=$?
if [ "$rc" = 1 ] && grep -q "^FAIL k1-signature: the temporary files for openssl could not be written" "$work/out" &&
	grep -q "^PASS k2-unsupported: " "$work/out" && grep -q "^SUMMARY skh-capture-check: FAIL" "$work/out"; then
	echo "ok   an unusable TMPDIR fails K1 and the checker goes on"
else
	echo "FAIL an unusable TMPDIR: rc=$rc"; cat "$work/out"; fail=1
fi

# A host without openssl fails K1; it does not skip it.
d=$(k_dir); mkdir "$work/nobin"
py=$(command -v python3)
rc=0; PATH="$work/nobin" "$py" -I "$check" "$d" >"$work/out" 2>&1 || rc=$?
if [ "$rc" = 1 ] && grep -q "^FAIL k1-signature: openssl not found" "$work/out"; then
	echo "ok   K1 without openssl fails"
else
	echo "FAIL K1 without openssl: rc=$rc"; cat "$work/out"; fail=1
fi

# The access rule is read, not restated: a rule with another group moves the check.
d=$(case_dir)
rule_file="$work/rule"
python3 -I -c 'import sys; open(sys.argv[1], "w").write("KERNEL==\"hsm0_ch0\", OWNER=\"root\", GROUP=\"root\", MODE=\"0660\"\n")' "$rule_file"
rc=0; python3 -I "$check" --rule "$rule_file" "$d" >"$work/out" 2>&1 || rc=$?
if [ "$rc" = 1 ] && grep -q "^FAIL enclave-node: " "$work/out"; then echo "ok   the group comes from the rule"; else echo "FAIL rule group: rc=$rc"; fail=1; fi
if grep "^FAIL enclave-node: " "$work/out" | grep -qF "judged against the access rule $rule_file"; then
	echo "ok   enclave-node names the --rule file"
else
	echo "FAIL enclave-node does not name the --rule file"; cat "$work/out"; fail=1
fi
python3 -I -c 'import sys; open(sys.argv[1], "w").write("# no rule\n")' "$rule_file"
rc=0; python3 -I "$check" --rule "$rule_file" "$d" >"$work/out" 2>&1 || rc=$?
if [ "$rc" = 1 ] && grep -q "^UNKNOWN enclave-node: " "$work/out"; then echo "ok   a rule with no line is unknown"; else echo "FAIL rule missing: rc=$rc"; fail=1; fi
printf '# \377\n' >"$rule_file"
rc=0; python3 -I "$check" --rule "$rule_file" "$d" >"$work/out" 2>&1 || rc=$?
if [ "$rc" = 1 ] && grep -qxF "UNKNOWN enclave-node: access rule $rule_file: not UTF-8 text" "$work/out" &&
	grep -q "^PASS daemon-unit: " "$work/out" && grep -q "^SUMMARY skh-capture-check: FAIL" "$work/out"; then
	echo "ok   a rule that is not UTF-8 is unknown and the later checks run"
else
	echo "FAIL a rule that is not UTF-8: rc=$rc"; cat "$work/out"; fail=1
fi

# Usage
rc=0; python3 -I "$check" >/dev/null 2>&1 || rc=$?
if [ "$rc" = 2 ]; then echo "ok   no argument is a usage error"; else echo "FAIL usage rc=$rc"; fail=1; fi
rc=0; python3 -I "$check" "$work/absent" >/dev/null 2>&1 || rc=$?
if [ "$rc" = 2 ]; then echo "ok   not a directory is a usage error"; else echo "FAIL not-dir rc=$rc"; fail=1; fi

# Through make
rc=0; make -s -C "$root" skh-capture-check SKH_CAPTURE="$good" >"$work/out" 2>&1 || rc=$?
if [ "$rc" = 0 ]; then echo "ok   make skh-capture-check passes the good capture"; else echo "FAIL make good rc=$rc"; cat "$work/out"; fail=1; fi
rc=0; make -s -C "$root" skh-capture-check SKH_CAPTURE= >"$work/out" 2>&1 || rc=$?
if [ "$rc" != 0 ]; then echo "ok   make skh-capture-check without SKH_CAPTURE fails"; else echo "FAIL make unset"; fail=1; fi

if [ "$fail" -ne 0 ]; then
	echo "skh_capture_check_test: FAIL"
	exit 1
fi
echo "skh_capture_check_test: PASS"

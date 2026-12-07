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
	cp -r "$good" "$work/case"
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

# B3 and B4 present and well formed.
d=$(case_dir)
echo "counter_split=unconfigured" >"$d/b3-split.txt"
binfile "$d/b4-sig.bin" 'bytes(range(64))'
printf '%s\n' '{"api":"hsm","op":"sign","key_id":7,"exit":0}' >"$d/b4-trace.jsonl"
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

# counter-split (B3)
d=$(case_dir); echo "split ok" >"$d/b3-split.txt"
expect_fail "a split read in no known form" counter-split "$d"

# signature and trace (B4)
d=$(case_dir); binfile "$d/b4-sig.bin" 'bytes(63)'
printf '%s\n' '{"api":"hsm","op":"sign","key_id":7,"exit":0}' >"$d/b4-trace.jsonl"
expect_fail "a 63-byte B4 signature" signature "$d"
d=$(case_dir); binfile "$d/b4-sig.bin" 'bytes(64)'
printf '%s\n' '{"api":"hsm","op":"sign","key_id":7,"plaintext_key":"","exit":0}' >"$d/b4-trace.jsonl"
expect_fail "a B4 trace that breaks the row" trace "$d"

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

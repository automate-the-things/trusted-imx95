#!/usr/bin/env bash
# The secure-key-handling row end to end through make: make skh-policy-check
# on a trace that keeps the row (keys generated in the enclave, signing, data
# storage and attestation through the HSM API, an update and a deletion with
# both rollback flags acknowledged) and on traces that break it. Runs offline
# on a read-only root (make integration-test, make
# integration-test-secure-key-handling); writes only under $TMP_ROOT.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

both='"request_flags":["strict","monotonic"],"ack_flags":["strict","monotonic"],"warnings":[],"counter_split":true'
good="$TMP_ROOT/good.jsonl"
printf '%s\n' \
	'{"op":"key_generate","api":"hsm","generated_in":"enclave"}' \
	'{"op":"sign","api":"hsm"}' \
	'{"op":"data_storage","api":"hsm"}' \
	'{"op":"attest","api":"hsm"}' \
	"{\"op\":\"key_update\",\"api\":\"hsm\",$both}" \
	"{\"op\":\"key_delete\",\"api\":\"hsm\",$both}" >"$good"

run make -s -C "$ROOT" skh-policy-check SKH_TRACE="$good"
check "make skh-policy-check: a run that keeps the row passes" 0 \
	"ok 5 key_update: rollback-protected" "ok 6 key_delete: rollback-protected" "skh-policy-check: OK (6 records"

# One flag alone, either flag, for an update and for a deletion: never protected.
for op in key_update key_delete; do
	for flag in strict monotonic; do
		t="$TMP_ROOT/$op-$flag.jsonl"
		printf '%s\n' "{\"op\":\"$op\",\"api\":\"hsm\",\"request_flags\":[\"$flag\"],\"ack_flags\":[\"$flag\"],\"warnings\":[],\"counter_split\":true}" >"$t"
		run make -s -C "$ROOT" skh-policy-check SKH_TRACE="$t"
		check "make skh-policy-check: $op acknowledged with $flag alone is not rollback-protected" nonzero \
			"FAIL 1 $op: not rollback-protected"
	done
done

t="$TMP_ROOT/generic.jsonl"
printf '%s\n' '{"op":"attest","api":"generic-crypto"}' >"$t"
run make -s -C "$ROOT" skh-policy-check SKH_TRACE="$t"
check "make skh-policy-check: the Generic Crypto APIs are refused" nonzero "is not the HSM API"

t="$TMP_ROOT/clear.jsonl"
printf '%s\n' '{"op":"key_generate","api":"hsm","generated_in":"enclave","plaintext_key":"00"}' >"$t"
run make -s -C "$ROOT" skh-policy-check SKH_TRACE="$t"
check "make skh-policy-check: a key leaving the enclave in the clear fails" nonzero "key material in the clear"

run make -s -C "$ROOT" skh-policy-check
check "make skh-policy-check: no SKH_TRACE names the variable" nonzero "set SKH_TRACE="

# Records with `claimed`, as ele_client --trace-fd writes them: a kept run
# (a protected generate, a delete reported as not rollback-protected, a
# refused generate, sign and attest) passes; a protection claim the flags do
# not support, and a claim outside the four commit states, fail.
t="$TMP_ROOT/claimed-kept.jsonl"
printf '%s\n' \
	"{\"api\":\"hsm\",\"op\":\"key_generate\",\"generated_in\":\"enclave\",$both,\"key_id\":7,\"claimed\":\"rollback-protected\",\"exit\":0}" \
	'{"api":"hsm","op":"key_delete","request_flags":["strict"],"ack_flags":["strict"],"warnings":[],"counter_split":true,"key_id":7,"claimed":"committed-not-rollback-protected","exit":1}' \
	'{"api":"hsm","op":"key_generate","generated_in":"enclave","request_flags":[],"ack_flags":[],"warnings":[],"counter_split":false,"claimed":"not-committed","exit":1}' \
	'{"api":"hsm","op":"sign","key_id":7,"exit":0}' \
	'{"api":"hsm","op":"attest","exit":0}' >"$t"
run make -s -C "$ROOT" skh-policy-check SKH_TRACE="$t"
check "make skh-policy-check: claimed records that keep the row pass" 0 \
	"ok 1 key_generate: rollback-protected" "ok 2 key_delete: not rollback-protected (reported)" \
	"ok 3 key_generate: not rollback-protected (reported)" "skh-policy-check: OK (5 records"

t="$TMP_ROOT/claimed-over.jsonl"
printf '%s\n' '{"api":"hsm","op":"key_generate","generated_in":"enclave","request_flags":["strict","monotonic"],"ack_flags":["strict"],"warnings":[],"counter_split":true,"key_id":7,"claimed":"rollback-protected","exit":0}' >"$t"
run make -s -C "$ROOT" skh-policy-check SKH_TRACE="$t"
check "make skh-policy-check: a protection claim without the counter acknowledgement fails" nonzero \
	"FAIL 1 key_generate: not rollback-protected" "monotonic flag not acknowledged"

t="$TMP_ROOT/claimed-unknown.jsonl"
printf '%s\n' "{\"api\":\"hsm\",\"op\":\"key_delete\",$both,\"key_id\":7,\"claimed\":\"protected\",\"exit\":0}" >"$t"
run make -s -C "$ROOT" skh-policy-check SKH_TRACE="$t"
check "make skh-policy-check: a claim outside the four commit states fails" nonzero \
	"FAIL 1 key_delete:" "claimed 'protected' is not a commit state"

# make skh-capture-check on a capture of board steps B1 and B2
# (docs/secure-key-handling/board-validation.md), built here, and on the same
# capture with the attestation challenge occurring twice in the signed region.
cap="$TMP_ROOT/capture"
mkdir -p "$cap"
python3 -I -c '
import os, sys
d = sys.argv[1]
challenge = bytes(range(0x30, 0x40))
files = {
    "b1-node.txt": b"crw-rw---- 1 root xkmsd 245, 0 Jan  1 00:00 /dev/hsm0_ch0\n",
    "b1-unit.txt": b"Id=ele-nvm.service\nLoadState=loaded\nActiveState=active\nSubState=running\n",
    "b2-challenge.hex": challenge.hex().encode() + b"\n",
    "b2-response-version.txt": b"3\n",
    "b2-info.bin": bytes(64) + challenge + bytes(64),
    "b2-sig.bin": bytes(range(96)),
    "b2-trace.jsonl": b"{\"api\":\"hsm\",\"op\":\"attest\",\"exit\":0}\n",
}
for name, data in files.items():
    with open(os.path.join(d, name), "wb") as fh:
        fh.write(data)
' "$cap"
run make -s -C "$ROOT" skh-capture-check SKH_CAPTURE="$cap"
check "make skh-capture-check: a capture of B1 and B2 passes" 0 \
	"PASS attestation:" "SKIP counter-split:" "SUMMARY skh-capture-check: PASS"

python3 -I -c '
import sys
challenge = bytes(range(0x30, 0x40))
open(sys.argv[1], "wb").write(challenge + bytes(8) + challenge)
' "$cap/b2-info.bin"
run make -s -C "$ROOT" skh-capture-check SKH_CAPTURE="$cap"
check "make skh-capture-check: a challenge twice in the signed region fails" nonzero \
	"FAIL attestation: the challenge occurs 2 times" "SUMMARY skh-capture-check: FAIL"

run make -s -C "$ROOT" skh-capture-check
check "make skh-capture-check: no SKH_CAPTURE names the variable" nonzero "set SKH_CAPTURE="

finish

#!/usr/bin/env bash
# scripts/skh-policy-check.py: the secure-key-handling row of docs/SPEC.md as
# a fail-closed check of a trace of enclave operations. Each vector is one
# record; the two-flag rule (RM00284 §2.4.2) is checked
# flag by flag, so a record with one flag alone fails.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

CHK="$ROOT/scripts/skh-policy-check.py"

# vec <name> <record...>: write the records, one per line, to $TMP_ROOT/<name>.jsonl.
vec() {
	local name=$1
	shift
	printf '%s\n' "$@" >"$TMP_ROOT/$name.jsonl"
}

both='"request_flags":["strict","monotonic"],"ack_flags":["strict","monotonic"],"warnings":[],"counter_split":true'

vec good \
	'{"op":"key_generate","api":"hsm","generated_in":"enclave"}' \
	"{\"op\":\"key_update\",\"api\":\"hsm\",$both}" \
	"{\"op\":\"key_delete\",\"api\":\"hsm\",$both}" \
	'{"op":"sign","api":"hsm"}' \
	'{"op":"data_storage","api":"hsm"}' \
	'{"op":"attest","api":"hsm"}'
run python3 "$CHK" "$TMP_ROOT/good.jsonl"
check "a trace that keeps the row passes, updates and deletions rollback-protected" 0 \
	"ok 2 key_update: rollback-protected" "ok 3 key_delete: rollback-protected" "ok 4 sign: ok" \
	"skh-policy-check: OK (6 records"

for op in key_update key_delete; do
	vec "$op-strict-only" "{\"op\":\"$op\",\"api\":\"hsm\",\"request_flags\":[\"strict\"],\"ack_flags\":[\"strict\"],\"warnings\":[],\"counter_split\":true}"
	run python3 "$CHK" "$TMP_ROOT/$op-strict-only.jsonl"
	check "$op with the strict-operation flag alone is not rollback-protected" 1 \
		"FAIL 1 $op: not rollback-protected" "monotonic flag not sent"

	vec "$op-counter-only" "{\"op\":\"$op\",\"api\":\"hsm\",\"request_flags\":[\"monotonic\"],\"ack_flags\":[\"monotonic\"],\"warnings\":[],\"counter_split\":true}"
	run python3 "$CHK" "$TMP_ROOT/$op-counter-only.jsonl"
	check "$op with the monotonic-counter flag alone is not rollback-protected" 1 \
		"FAIL 1 $op: not rollback-protected" "strict flag not sent"

	vec "$op-half-acked" "{\"op\":\"$op\",\"api\":\"hsm\",\"request_flags\":[\"strict\",\"monotonic\"],\"ack_flags\":[\"strict\"],\"warnings\":[],\"counter_split\":true}"
	run python3 "$CHK" "$TMP_ROOT/$op-half-acked.jsonl"
	check "$op with both flags sent and one acknowledged is not rollback-protected" 1 \
		"FAIL 1 $op: not rollback-protected" "monotonic flag not acknowledged"
done

vec counter-warning '{"op":"key_update","api":"hsm","request_flags":["strict","monotonic"],"ack_flags":["strict","monotonic"],"warnings":["HSM_KEY_STORE_COUNTER"],"counter_split":true}'
run python3 "$CHK" "$TMP_ROOT/counter-warning.jsonl"
check "a counter warning makes an acknowledged update not rollback-protected" 1 \
	"not rollback-protected" "enclave warning HSM_KEY_STORE_COUNTER"

vec no-split '{"op":"key_delete","api":"hsm","request_flags":["strict","monotonic"],"ack_flags":["strict","monotonic"],"warnings":[]}'
run python3 "$CHK" "$TMP_ROOT/no-split.jsonl"
check "no counter split configured: not rollback-protected" 1 "counter split not configured"

vec generic '{"op":"sign","api":"generic-crypto"}'
run python3 "$CHK" "$TMP_ROOT/generic.jsonl"
check "the Generic Crypto APIs are refused" 1 "FAIL 1 sign: refused" "is not the HSM API"

vec unknown-op '{"op":"key_export","api":"hsm"}'
run python3 "$CHK" "$TMP_ROOT/unknown-op.jsonl"
check "an op the row does not use fails closed" 1 "op 'key_export' is not an HSM API service"

vec clear-key '{"op":"sign","api":"hsm","plaintext_key":"00"}'
run python3 "$CHK" "$TMP_ROOT/clear-key.jsonl"
check "a key in the clear fails" 1 "key material in the clear"

vec host-gen '{"op":"key_generate","api":"hsm","generated_in":"host"}'
run python3 "$CHK" "$TMP_ROOT/host-gen.jsonl"
check "a key generated outside the enclave fails" 1 "key not generated in the enclave"

vec mixed '{"op":"sign","api":"hsm"}' '{"op":"key_update","api":"hsm","request_flags":["strict"],"ack_flags":["strict"],"counter_split":true}'
run python3 "$CHK" "$TMP_ROOT/mixed.jsonl"
check "one bad record fails the trace and is counted" 1 "ok 1 sign: ok" "1 of 2 records break"

vec bad-json '{"op":'
run python3 "$CHK" "$TMP_ROOT/bad-json.jsonl"
check "a record that is not JSON stops the check" 2 "bad-json.jsonl:1:"

# A record naming one member twice: the default decoder would keep the last
# (here the good) value, so the record is refused instead.
vec dup-flags '{"api":"hsm","op":"key_generate","generated_in":"enclave","key_params":"ml-dsa-65","request_flags":["strict","monotonic"],"request_flags":[],"ack_flags":[],"warnings":[],"counter_split":false,"claimed":"not-committed","exit":4}'
run python3 "$CHK" "$TMP_ROOT/dup-flags.jsonl"
check "a record with two request_flags members stops the check" 2 "dup-flags.jsonl:1:" \
	"member 'request_flags' appears more than once in one object"
vec dup-exit '{"api":"hsm","op":"key_generate","generated_in":"enclave","key_params":"ml-dsa-65","request_flags":[],"ack_flags":[],"exit":0,"warnings":[],"counter_split":false,"claimed":"not-committed","exit":4}'
run python3 "$CHK" "$TMP_ROOT/dup-exit.jsonl"
check "a record with two exit members stops the check" 2 "dup-exit.jsonl:1:" \
	"member 'exit' appears more than once in one object"

vec bad-flags '{"op":"key_update","api":"hsm","request_flags":"strict"}'
run python3 "$CHK" "$TMP_ROOT/bad-flags.jsonl"
check "flags that are not a list stop the check" 2 "request_flags must be a list of strings"

vec not-object '[1]'
run python3 "$CHK" "$TMP_ROOT/not-object.jsonl"
check "a record that is not an object stops the check" 2 "a record must be a JSON object"

: >"$TMP_ROOT/empty.jsonl"
run python3 "$CHK" "$TMP_ROOT/empty.jsonl"
check "an empty trace stops the check" 2 "no record"

run python3 "$CHK" "$TMP_ROOT/missing.jsonl"
check "a missing trace stops the check" 2 "skh-policy-check:"

# The bad byte comes after a good record: no verdict is printed for that record.
printf '{"op":"sign","api":"hsm"}\n{"op":"sign","api":"hsm","note":"\377"}\n' >"$TMP_ROOT/not-utf8.jsonl"
run python3 "$CHK" "$TMP_ROOT/not-utf8.jsonl"
check "a trace that is not UTF-8 stops the check" 2 "skh-policy-check: $TMP_ROOT/not-utf8.jsonl: not UTF-8 text"
case $OUT in *Traceback*) fail "a trace that is not UTF-8 printed a traceback" "$OUT" ;; esac
case $OUT in *"ok 1 "*) fail "a trace that is not UTF-8 printed a verdict" "$OUT" ;; esac

printf '{"op":"sign","api":"hsm","note":"\303\251"}\n' >"$TMP_ROOT/utf8.jsonl"
run python3 "$CHK" "$TMP_ROOT/utf8.jsonl"
check "a trace with valid UTF-8 text outside ASCII keeps its verdict" 0 "ok 1 sign: ok" "skh-policy-check: OK (1 records"

run python3 "$CHK"
check "no argument prints the usage" 2 "usage: skh-policy-check.py"

# Records that carry `claimed` (ele_client --trace-fd): judged on the claim.
# A rollback-protected claim must pass the full two-flag rule; a lesser claim
# is reported, not refused; a value outside the four commit states fails.
gen='"op":"key_generate","api":"hsm","generated_in":"enclave"'
vec claimed-kept \
	"{$gen,$both,\"key_id\":7,\"claimed\":\"rollback-protected\",\"exit\":0}" \
	"{\"op\":\"key_update\",\"api\":\"hsm\",$both,\"claimed\":\"rollback-protected\",\"exit\":0}" \
	"{\"op\":\"key_delete\",\"api\":\"hsm\",$both,\"key_id\":7,\"claimed\":\"rollback-protected\",\"exit\":0}" \
	'{"op":"key_delete","api":"hsm","request_flags":["strict"],"ack_flags":["strict"],"warnings":[],"counter_split":true,"key_id":7,"claimed":"committed-not-rollback-protected","exit":1}' \
	'{"op":"key_update","api":"hsm","request_flags":[],"ack_flags":[],"warnings":[],"counter_split":false,"claimed":"not-committed","exit":1}' \
	"{$gen,\"request_flags\":[\"strict\",\"monotonic\"],\"ack_flags\":[],\"warnings\":[],\"counter_split\":true,\"claimed\":\"outcome-unknown\",\"exit\":3}" \
	'{"op":"sign","api":"hsm","key_id":7,"exit":0}' \
	'{"op":"attest","api":"hsm","exit":0}'
run python3 "$CHK" "$TMP_ROOT/claimed-kept.jsonl"
check "each claimed commit state is judged on its claim" 0 \
	"ok 1 key_generate: rollback-protected" "ok 2 key_update: rollback-protected" \
	"ok 3 key_delete: rollback-protected" "ok 4 key_delete: not rollback-protected (reported)" \
	"ok 5 key_update: not rollback-protected (reported)" "ok 6 key_generate: not rollback-protected (reported)" \
	"ok 7 sign: ok" "ok 8 attest: ok" "skh-policy-check: OK (8 records"
case $OUT in *FAIL*) fail "a kept claimed trace printed a FAIL line" ;; esac

for op in key_generate key_update key_delete; do
	base="\"op\":\"$op\",\"api\":\"hsm\""
	[ "$op" = key_generate ] && base=$gen
	vec "$op-claim-half-acked" "{$base,\"request_flags\":[\"strict\",\"monotonic\"],\"ack_flags\":[\"strict\"],\"warnings\":[],\"counter_split\":true,\"claimed\":\"rollback-protected\",\"exit\":0}"
	run python3 "$CHK" "$TMP_ROOT/$op-claim-half-acked.jsonl"
	check "$op claiming rollback protection with the counter flag unacknowledged fails" 1 \
		"FAIL 1 $op: not rollback-protected" "monotonic flag not acknowledged"

	vec "$op-claim-warning" "{$base,\"request_flags\":[\"strict\",\"monotonic\"],\"ack_flags\":[\"strict\",\"monotonic\"],\"warnings\":[\"counter\"],\"counter_split\":true,\"claimed\":\"rollback-protected\",\"exit\":0}"
	run python3 "$CHK" "$TMP_ROOT/$op-claim-warning.jsonl"
	check "$op claiming rollback protection with a counter warning fails" 1 \
		"FAIL 1 $op: not rollback-protected" "enclave warning counter"

	vec "$op-claim-no-split" "{$base,\"request_flags\":[\"strict\",\"monotonic\"],\"ack_flags\":[\"strict\",\"monotonic\"],\"warnings\":[],\"counter_split\":false,\"claimed\":\"rollback-protected\",\"exit\":0}"
	run python3 "$CHK" "$TMP_ROOT/$op-claim-no-split.jsonl"
	check "$op claiming rollback protection without the counter split fails" 1 \
		"FAIL 1 $op: not rollback-protected" "counter split not configured"

	vec "$op-claim-unknown" "{$base,$both,\"claimed\":\"protected\",\"exit\":0}"
	run python3 "$CHK" "$TMP_ROOT/$op-claim-unknown.jsonl"
	check "$op with a claimed value outside the four commit states fails" 1 \
		"FAIL 1 $op:" "claimed 'protected' is not a commit state"
done

vec claim-not-string "{$gen,$both,\"claimed\":true,\"exit\":0}"
run python3 "$CHK" "$TMP_ROOT/claim-not-string.jsonl"
check "a claimed value that is not a string fails" 1 "FAIL 1 key_generate:" "claimed True is not a commit state"

vec claim-on-sign '{"op":"sign","api":"hsm","key_id":7,"claimed":"rollback-protected","exit":0}'
run python3 "$CHK" "$TMP_ROOT/claim-on-sign.jsonl"
check "a claim on an operation that commits nothing fails" 1 "FAIL 1 sign: refused" "sign commits nothing"

vec claim-host-gen '{"op":"key_generate","api":"hsm","generated_in":"host","request_flags":[],"ack_flags":[],"warnings":[],"counter_split":false,"claimed":"not-committed","exit":1}'
run python3 "$CHK" "$TMP_ROOT/claim-host-gen.jsonl"
check "a lesser claim keeps the other rules: a key generated outside the enclave fails" 1 \
	"FAIL 1 key_generate:" "key not generated in the enclave"

# Exit 4 (an unlisted key parameter, ele_client refuses it before any HSM
# call): kept only when no request flag was sent.
vec unsupported-flag "{$gen,\"request_flags\":[\"strict\",\"monotonic\"],\"ack_flags\":[],\"warnings\":[],\"counter_split\":false,\"claimed\":\"not-committed\",\"exit\":4}"
run python3 "$CHK" "$TMP_ROOT/unsupported-flag.jsonl"
check "exit 4 with a request flag sent fails" 1 "FAIL 1 key_generate: refused" \
	"exit 4 (unsupported key parameter" "strict, monotonic"
vec unsupported-strict "{$gen,\"request_flags\":[\"strict\"],\"ack_flags\":[],\"warnings\":[],\"counter_split\":false,\"claimed\":\"not-committed\",\"exit\":4}"
run python3 "$CHK" "$TMP_ROOT/unsupported-strict.jsonl"
check "exit 4 with the strict flag alone sent fails" 1 "FAIL 1 key_generate: refused" "with request flags sent: strict"
vec unsupported-none \
	"{$gen,\"request_flags\":[],\"ack_flags\":[],\"warnings\":[],\"counter_split\":false,\"claimed\":\"not-committed\",\"exit\":4}" \
	'{"op":"sign","api":"hsm","key_id":7,"exit":4}'
run python3 "$CHK" "$TMP_ROOT/unsupported-none.jsonl"
check "exit 4 with no flag sent passes" 0 "ok 1 key_generate: not rollback-protected (reported)" "ok 2 sign: ok"
# key_params is optional on a generate: a client from before the field and
# one that names the parameter asked for are judged alike.
vec key-params-optional \
	"{$gen,\"request_flags\":[],\"ack_flags\":[],\"warnings\":[],\"counter_split\":false,\"claimed\":\"not-committed\",\"exit\":4}" \
	"{$gen,\"key_params\":\"ml-dsa-65\",\"request_flags\":[],\"ack_flags\":[],\"warnings\":[],\"counter_split\":false,\"claimed\":\"not-committed\",\"exit\":4}"
run python3 "$CHK" "$TMP_ROOT/key-params-optional.jsonl"
check "a generate is accepted with and without key_params" 0 "ok 1 key_generate: not rollback-protected (reported)" \
	"ok 2 key_generate: not rollback-protected (reported)"

# ele_client writes key_params on a generate only: a sign or a public key
# recovery that names one is a trace it cannot write.
vec key-params-sign '{"api":"hsm","op":"sign","key_id":7,"key_params":"ecdsa-p256","exit":0}'
run python3 "$CHK" "$TMP_ROOT/key-params-sign.jsonl"
check "a sign record that names key_params fails" 1 \
	"FAIL 1 sign: refused: key_params on sign: only a key_generate record names the key parameters it asked for"
vec key-params-pub '{"api":"hsm","op":"pub_key_recovery","key_id":7,"key_params":"ecdsa-p384","exit":0}'
run python3 "$CHK" "$TMP_ROOT/key-params-pub.jsonl"
check "a pub_key_recovery record that names key_params fails" 1 \
	"FAIL 1 pub_key_recovery: refused: key_params on pub_key_recovery: only a key_generate record names the key parameters it asked for"

# Data storage (ele_client put/get): a store claims at most
# committed-not-rollback-protected; a rollback-protected claim is a fault.
vec data-kept \
	'{"api":"hsm","op":"data_storage","direction":"store","data_id":9,"claimed":"committed-not-rollback-protected","exit":0}' \
	'{"api":"hsm","op":"data_storage","direction":"store","data_id":9,"claimed":"outcome-unknown","exit":3}' \
	'{"api":"hsm","op":"data_storage","direction":"retrieve","data_id":9,"exit":0}'
run python3 "$CHK" "$TMP_ROOT/data-kept.jsonl"
check "data storage: a store's lesser claim is reported, a retrieve is ok" 0 \
	"ok 1 data_storage: not rollback-protected (reported)" "ok 2 data_storage: not rollback-protected (reported)" \
	"ok 3 data_storage: ok"
vec data-claim-protected '{"api":"hsm","op":"data_storage","direction":"store","data_id":9,"request_flags":["strict","monotonic"],"ack_flags":["strict","monotonic"],"warnings":[],"counter_split":true,"claimed":"rollback-protected","exit":0}'
run python3 "$CHK" "$TMP_ROOT/data-claim-protected.jsonl"
check "data storage claimed rollback-protected fails, whatever the acknowledgement" 1 \
	"FAIL 1 data_storage: refused" "stored data is never rollback-protected"
vec data-store-no-claim '{"api":"hsm","op":"data_storage","direction":"store","data_id":9,"exit":0}'
run python3 "$CHK" "$TMP_ROOT/data-store-no-claim.jsonl"
check "a data storage store record without a claim fails" 1 \
	"FAIL 1 data_storage: refused" "a data_storage store record carries no claim"
for dir in '"wipe"' '""' 'null' '7'; do
	vec data-direction-bad "{\"api\":\"hsm\",\"op\":\"data_storage\",\"direction\":$dir,\"data_id\":9,\"claimed\":\"committed-not-rollback-protected\",\"exit\":0}"
	run python3 "$CHK" "$TMP_ROOT/data-direction-bad.jsonl"
	check "a data storage record with direction $dir fails" 1 \
		"FAIL 1 data_storage: refused" "is neither store nor retrieve"
done
vec data-retrieve-no-claim '{"api":"hsm","op":"data_storage","direction":"retrieve","data_id":9,"exit":0}'
run python3 "$CHK" "$TMP_ROOT/data-retrieve-no-claim.jsonl"
check "a data storage retrieve record without a claim is ok" 0 "ok 1 data_storage: ok"

# Public key recovery (ele_client pub): a read of the key's public
# coordinates (RM00284 §3.21), no update and no claim.
vec pub-key \
	'{"op":"pub_key_recovery","api":"hsm","key_id":7,"exit":0}' \
	'{"op":"pub_key_recovery","api":"hsm","key_id":7,"exit":1}' \
	'{"op":"pub_key_recovery","api":"hsm","key_id":7,"exit":4}'
run python3 "$CHK" "$TMP_ROOT/pub-key.jsonl"
check "a pub_key_recovery record that exited 0 passes, and failed reads too" 0 \
	"ok 1 pub_key_recovery: ok" "skh-policy-check: OK (3 records"

# Without `claimed`, a record is judged exactly as before: a generate is ok,
# and an update with one flag fails whatever its exit status.
vec no-claim '{"op":"key_generate","api":"hsm","generated_in":"enclave","exit":0}' \
	'{"op":"key_delete","api":"hsm","request_flags":["strict"],"ack_flags":["strict"],"warnings":[],"counter_split":true,"exit":0}'
run python3 "$CHK" "$TMP_ROOT/no-claim.jsonl"
check "records without claimed keep their verdicts" 1 "ok 1 key_generate: ok" \
	"FAIL 2 key_delete: not rollback-protected" "monotonic flag not sent"

finish

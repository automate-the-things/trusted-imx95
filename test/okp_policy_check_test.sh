#!/usr/bin/env bash
# scripts/okp-policy-check.py: the oem-key-provisioning row of docs/SPEC.md as
# a fail-closed check of the trace of one provisioning run. Each vector is one
# run; the vendor's order (key exchange, then the wrapped-key import), the
# two-flag commit of the import, and the once-only, owner-approved fuse write
# and life-cycle close are checked one by one.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

CHK="$ROOT/scripts/okp-policy-check.py"

# vec <name> <record...>: write the records, one per line, to $TMP_ROOT/<name>.jsonl.
vec() {
	local name=$1
	shift
	printf '%s\n' "$@" >"$TMP_ROOT/$name.jsonl"
}

both='"status":"ok","request_flags":["strict","monotonic"],"ack_flags":["strict","monotonic"],"warnings":[],"counter_split":true'
# Every device step carries "warnings", the list the enclave returned; a clean
# step's list is empty. counter_fuse_evidence is a read-only record and has none.
kx='{"step":"key_exchange","status":"ok","warnings":[]}'
imp="{\"step\":\"key_import\",\"wrapped\":true,$both}"
fuse='{"step":"counter_fuse_config","status":"ok","owner_approval":"OD-test","already_configured":false,"warnings":[]}'
evid='{"step":"counter_fuse_evidence","configured":true,"evidence":"OD-test-readout"}'
# The device and the boot image the gate and the close ran on: the close is
# compared against the gate's device_uid and boot_image_digest value.
DEV=uid-0001
DIGEST=$(printf 'ab%.0s' {1..32})
DIGEST2=$(printf 'cd%.0s' {1..32})
close='{"step":"lifecycle_close","status":"ok","from":"oem_open","to":"oem_closed","via":"enclave","owner_approval":"OD-test","warnings":[],"boot":"boot-1","device_uid":"'"$DEV"'","boot_image_digest":"'"$DIGEST"'"}'
# The pre-close gate (architecture.md, "Pre-close gate and the close"): a
# read-only record of the seven checklist items, in the same boot as the close.
# gate_rec <boot> <status> <items...>: items are key:value pairs.
gate_rec() {
	local boot=$1 status=$2 items='' kv
	shift 2
	for kv in "$@"; do
		items="$items${items:+,}\"${kv%%:*}\":\"${kv#*:}\""
	done
	printf '{"step":"pre_close_gate","status":"%s","boot":"%s","device_uid":"%s","boot_image_digest":"%s","items":{%s}}' \
		"$status" "$boot" "$DEV" "$DIGEST" "$items"
}
ITEMS="lifecycle_oem_open srk_hash_range zero_enclave_events keys_persist counter_agrees fuse_decisions boot_image_digest"
# all_items <value of the first item> [extra key] [item to leave out]: the
# seven items, every one "pass" but the first.
all_items() {
	local first=$1 i out=''
	for i in $ITEMS; do
		[ "$i" = "${3:-}" ] && continue
		if [ -z "$out" ]; then out="$i:$first"; else out="$out $i:pass"; fi
	done
	[ -n "${2:-}" ] && out="$out $2:pass"
	printf '%s' "$out"
}
read -ra items <<<"$(all_items pass)"
gate=$(gate_rec boot-1 ok "${items[@]}")

vec good "$kx" "$imp" "$fuse" "$gate" "$close"
run python3 "$CHK" "$TMP_ROOT/good.jsonl"
check "a run that keeps the row passes" 0 \
	"ok 1 key_exchange: ok" "ok 2 key_import: committed" "ok 3 counter_fuse_config: ok" \
	"ok 4 pre_close_gate: passed" "ok 5 lifecycle_close: ok" "okp-policy-check: OK (5 records"

vec good-evidence "$kx" "$imp" "$evid" "$gate" "$close"
run python3 "$CHK" "$TMP_ROOT/good-evidence.jsonl"
check "evidence of fuses configured before the run stands in for the write" 0 \
	"ok 3 counter_fuse_evidence: ok" "okp-policy-check: OK (5 records"

# A trace that passed before the gate rule, with no gate before its close, now fails.
vec no-gate "$kx" "$imp" "$fuse" "$close"
run python3 "$CHK" "$TMP_ROOT/no-gate.jsonl"
check "a close with no pre-close gate fails" 1 "FAIL 4 lifecycle_close: refused" \
	"no passing pre-close gate in the same boot, with nothing in between" "FAIL end of trace: no life-cycle close"

read -ra items <<<"$(all_items fail)"
vec gate-item-fail "$kx" "$imp" "$fuse" "$(gate_rec boot-1 ok "${items[@]}")" "$close"
run python3 "$CHK" "$TMP_ROOT/gate-item-fail.jsonl"
check "a gate with one item failed does not admit the close" 1 \
	"FAIL 4 pre_close_gate: not passed: item lifecycle_oem_open 'fail', not 'pass'" \
	"FAIL 5 lifecycle_close: refused" "no passing pre-close gate in the same boot"

read -ra items <<<"$(all_items pass '' boot_image_digest)"
vec gate-item-missing "$kx" "$imp" "$fuse" "$(gate_rec boot-1 ok "${items[@]}")" "$close"
run python3 "$CHK" "$TMP_ROOT/gate-item-missing.jsonl"
check "a gate missing an item does not admit the close" 1 \
	"FAIL 4 pre_close_gate: not passed: item boot_image_digest missing" "FAIL 5 lifecycle_close: refused"

read -ra items <<<"$(all_items pass operator_ok)"
vec gate-item-extra "$kx" "$imp" "$fuse" "$(gate_rec boot-1 ok "${items[@]}")" "$close"
run python3 "$CHK" "$TMP_ROOT/gate-item-extra.jsonl"
check "a gate with an eighth item does not admit the close" 1 \
	"FAIL 4 pre_close_gate: not passed: item 'operator_ok' is not an item of the pre-close checklist" \
	"FAIL 5 lifecycle_close: refused"

read -ra items <<<"$(all_items pass)"
vec gate-other-boot "$kx" "$imp" "$fuse" "$(gate_rec boot-0 ok "${items[@]}")" "$close"
run python3 "$CHK" "$TMP_ROOT/gate-other-boot.jsonl"
check "a gate in another boot than the close does not admit it" 1 \
	"ok 4 pre_close_gate: passed" "FAIL 5 lifecycle_close: refused" "no passing pre-close gate in the same boot"

vec gate-then-record "$kx" "$imp" "$gate" "$fuse" "$close"
run python3 "$CHK" "$TMP_ROOT/gate-then-record.jsonl"
check "a record between the gate and the close fails the close" 1 \
	"ok 3 pre_close_gate: passed" "ok 4 counter_fuse_config: ok" "FAIL 5 lifecycle_close: refused" \
	"with nothing in between"

read -ra items <<<"$(all_items pass)"
vec gate-status "$kx" "$imp" "$fuse" "$(gate_rec boot-1 error "${items[@]}")" "$close"
run python3 "$CHK" "$TMP_ROOT/gate-status.jsonl"
check "a gate whose status is not ok does not admit the close" 1 \
	"FAIL 4 pre_close_gate: not passed: pre-close gate status 'error', not ok" "FAIL 5 lifecycle_close: refused"

vec close-no-boot "$kx" "$imp" "$fuse" "$gate" \
	'{"step":"lifecycle_close","status":"ok","from":"oem_open","to":"oem_closed","via":"enclave","owner_approval":"OD-test","warnings":[]}'
run python3 "$CHK" "$TMP_ROOT/close-no-boot.jsonl"
check "a close without its boot fails" 1 "FAIL 5 lifecycle_close: refused" \
	"lifecycle_close needs \"boot\"" "no passing pre-close gate in the same boot"

# The gate record binds the close to one device and one boot image: it carries the
# device_uid and the boot_image_digest value (record-format.md), and the close must
# name the same two, so a gate record from another board or image is refused.
vec gate-no-digest "$kx" "$imp" "$fuse" "${gate/,\"boot_image_digest\":\"$DIGEST\"/}" "$close"
run python3 "$CHK" "$TMP_ROOT/gate-no-digest.jsonl"
check "a gate without the image digest value does not admit the close" 1 \
	"FAIL 4 pre_close_gate: not passed" "pre_close_gate needs \"boot_image_digest\"" \
	"FAIL 5 lifecycle_close: refused"

vec gate-digest-pass "$kx" "$imp" "$fuse" "${gate/\"boot_image_digest\":\"$DIGEST\"/\"boot_image_digest\":\"pass\"}" "$close"
run python3 "$CHK" "$TMP_ROOT/gate-digest-pass.jsonl"
check "a gate whose digest is not a hex value does not admit the close" 1 \
	"FAIL 4 pre_close_gate: not passed" "boot_image_digest is not lowercase hex of 64 or 128 characters" \
	"FAIL 5 lifecycle_close: refused"

vec gate-digest-width "$kx" "$imp" "$fuse" "${gate/$DIGEST/${DIGEST}ab}" "$close"
run python3 "$CHK" "$TMP_ROOT/gate-digest-width.jsonl"
check "a gate whose digest has another width does not admit the close" 1 \
	"FAIL 4 pre_close_gate: not passed" "boot_image_digest is not lowercase hex of 64 or 128 characters"

vec gate-no-device "$kx" "$imp" "$fuse" "${gate/,\"device_uid\":\"$DEV\"/}" "$close"
run python3 "$CHK" "$TMP_ROOT/gate-no-device.jsonl"
check "a gate without the device id does not admit the close" 1 \
	"FAIL 4 pre_close_gate: not passed" "pre_close_gate needs \"device_uid\"" \
	"FAIL 5 lifecycle_close: refused"

vec close-other-digest "$kx" "$imp" "$fuse" "$gate" "${close/$DIGEST/$DIGEST2}"
run python3 "$CHK" "$TMP_ROOT/close-other-digest.jsonl"
check "a close on another boot image than the gate's is refused" 1 \
	"ok 4 pre_close_gate: passed" "FAIL 5 lifecycle_close: refused" \
	"boot_image_digest differs from the pre-close gate's"

vec close-other-device "$kx" "$imp" "$fuse" "$gate" "${close/\"device_uid\":\"$DEV\"/\"device_uid\":\"uid-0002\"}"
run python3 "$CHK" "$TMP_ROOT/close-other-device.jsonl"
check "a close on another device than the gate's is refused" 1 \
	"ok 4 pre_close_gate: passed" "FAIL 5 lifecycle_close: refused" "device_uid differs from the pre-close gate's"

vec close-no-device "$kx" "$imp" "$fuse" "$gate" "${close/,\"device_uid\":\"$DEV\"/}"
run python3 "$CHK" "$TMP_ROOT/close-no-device.jsonl"
check "a close without its device id is refused" 1 \
	"FAIL 5 lifecycle_close: refused" "lifecycle_close needs \"device_uid\""

vec close-no-digest "$kx" "$imp" "$fuse" "$gate" "${close/,\"boot_image_digest\":\"$DIGEST\"/}"
run python3 "$CHK" "$TMP_ROOT/close-no-digest.jsonl"
check "a close without its image digest is refused" 1 \
	"FAIL 5 lifecycle_close: refused" "lifecycle_close needs \"boot_image_digest\""

D512=$DIGEST$DIGEST
vec gate-sha512 "$kx" "$imp" "$fuse" "${gate/$DIGEST/$D512}" "${close/$DIGEST/$D512}"
run python3 "$CHK" "$TMP_ROOT/gate-sha512.jsonl"
check "a gate and a close on the same device and SHA-512 image digest pass" 0 \
	"ok 4 pre_close_gate: passed" "ok 5 lifecycle_close: ok"

read -ra items <<<"$(all_items fail)"
vec gate-failed-same-boot "$kx" "$imp" "$fuse" "$(gate_rec boot-1 ok "${items[@]}")" "$gate" "$close"
run python3 "$CHK" "$TMP_ROOT/gate-failed-same-boot.jsonl"
check "a gate run again on the boot that failed does not pass" 1 \
	"FAIL 4 pre_close_gate: not passed" "FAIL 5 pre_close_gate: not passed" \
	"already failed a gate: the gate runs again from a fresh boot" "FAIL 6 lifecycle_close: refused"

read -ra items <<<"$(all_items fail)"
vec gate-fresh-boot "$kx" "$imp" "$fuse" "$(gate_rec boot-0 ok "${items[@]}")" "$gate" "$close"
run python3 "$CHK" "$TMP_ROOT/gate-fresh-boot.jsonl"
check "a failed gate, then a passing gate on a fresh boot, then the close passes" 0 \
	"FAIL 4 pre_close_gate: not passed: item lifecycle_oem_open 'fail'" \
	"ok 5 pre_close_gate: passed on a fresh boot after 1 failed gate(s)" "ok 6 lifecycle_close: ok" \
	"okp-policy-check: OK (6 records" "1 failed pre-close gate(s) run again on a fresh boot"

read -ra items <<<"$(all_items fail)"
vec gate-failed-last "$kx" "$imp" "$fuse" "$gate" "$close" "$(gate_rec boot-2 ok "${items[@]}")"
run python3 "$CHK" "$TMP_ROOT/gate-failed-last.jsonl"
check "a failed gate that no passing gate follows stays a fault" 1 \
	"ok 5 lifecycle_close: ok" "FAIL 6 pre_close_gate: not passed" "okp-policy-check: 1 of 6 records"

vec kx-only "$kx"
run python3 "$CHK" "$TMP_ROOT/kx-only.jsonl"
check "a trace that stops after the key exchange fails" 1 "ok 1 key_exchange: ok" \
	"FAIL end of trace: no key import committed" "no counter_fuse_config" "no life-cycle close"

vec no-import "$kx" "$fuse" "$close"
run python3 "$CHK" "$TMP_ROOT/no-import.jsonl"
check "a run with no import fails" 1 "FAIL end of trace: no key import committed"

vec no-fuse "$kx" "$imp" "$close"
run python3 "$CHK" "$TMP_ROOT/no-fuse.jsonl"
check "a run with the fuses not shown configured fails" 1 "FAIL end of trace: the counter fuses are not shown configured"

vec no-close "$kx" "$imp" "$fuse"
run python3 "$CHK" "$TMP_ROOT/no-close.jsonl"
check "a run with no life-cycle close fails" 1 "FAIL end of trace: no life-cycle close"

vec refused-import-only "$kx" "{\"step\":\"key_import\",\"wrapped\":false,$both}" "$fuse" "$close"
run python3 "$CHK" "$TMP_ROOT/refused-import-only.jsonl"
check "an import that was refused does not count as committed" 1 "FAIL end of trace: no key import committed"

nowarn='"status":"ok","request_flags":["strict","monotonic"],"ack_flags":["strict","monotonic"],"counter_split":true'
for w in absent null string; do
	case $w in
	absent) field= ;;
	null) field=',"warnings":null' ;;
	string) field=',"warnings":"none"' ;;
	esac
	vec "import-warnings-$w" "$kx" "{\"step\":\"key_import\",\"wrapped\":true,$nowarn$field}" "$fuse" "$close"
	run python3 "$CHK" "$TMP_ROOT/import-warnings-$w.jsonl"
	check "an import with warnings $w is not committed" 1 "FAIL 2 key_import: not committed" "warnings absent or not a list"
done

# An import whose outcome is not the string "ok" is not committed, whatever its flags say.
for st in error null absent unknown number; do
	case $st in
	error) field='"status":"error",' ;;
	null) field='"status":null,' ;;
	absent) field= ;;
	unknown) field='"status":"pending",' ;;
	number) field='"status":0,' ;;
	esac
	vec "import-status-$st" "$kx" "{\"step\":\"key_import\",$field\"wrapped\":true,\"request_flags\":[\"strict\",\"monotonic\"],\"ack_flags\":[\"strict\",\"monotonic\"],\"warnings\":[],\"counter_split\":true}" "$fuse" "$close"
	run python3 "$CHK" "$TMP_ROOT/import-status-$st.jsonl"
	check "an import with status $st is not committed" 1 "FAIL 2 key_import: not committed" \
		"import outcome: status" "FAIL end of trace: no key import committed"
done

for p in absent null true-string false-string; do
	case $p in
	absent) field= ;;
	null) field=',"already_configured":null' ;;
	true-string) field=',"already_configured":"true"' ;;
	false-string) field=',"already_configured":"false"' ;;
	esac
	vec "fuse-prior-$p" "$kx" "$imp" "{\"step\":\"counter_fuse_config\",\"status\":\"ok\",\"owner_approval\":\"OD-test\"$field}" "$close"
	run python3 "$CHK" "$TMP_ROOT/fuse-prior-$p.jsonl"
	check "a fuse write with the prior state $p fails" 1 "FAIL 3 counter_fuse_config: refused" \
		"already_configured must be present and the JSON boolean false"
done

fuse_body='"owner_approval":"OD-test","already_configured":false'
close_body='"from":"oem_open","to":"oem_closed","via":"enclave","owner_approval":"OD-test"'
for s in counter_fuse_config lifecycle_close; do
	case $s in
	counter_fuse_config) body=$fuse_body ;;
	lifecycle_close) body=$close_body ;;
	esac
	for st in absent null error unknown number list; do
		case $st in
		absent) field= ;;
		null) field='"status":null,' ;;
		error) field='"status":"error",' ;;
		unknown) field='"status":"pending",' ;;
		number) field='"status":0,' ;;
		list) field='"status":["ok"],' ;;
		esac
		rec="{\"step\":\"$s\",$field$body}"
		if [ "$s" = counter_fuse_config ]; then
			vec "$s-status-$st" "$kx" "$imp" "$rec" "$close"
		else
			vec "$s-status-$st" "$kx" "$imp" "$fuse" "$rec"
		fi
		run python3 "$CHK" "$TMP_ROOT/$s-status-$st.jsonl"
		check "$s with status $st fails and does not complete the run" 1 \
			"$s outcome: status" "FAIL end of trace"
	done
done

vec evid-bad '{"step":"counter_fuse_evidence","configured":true}'
run python3 "$CHK" "$TMP_ROOT/evid-bad.jsonl"
check "evidence without a reference fails" 1 "FAIL 1 counter_fuse_evidence" "non-empty \"evidence\""

vec evid-false '{"step":"counter_fuse_evidence","configured":false,"evidence":"x"}'
run python3 "$CHK" "$TMP_ROOT/evid-false.jsonl"
check "evidence that the fuses are not configured fails" 1 "needs \"configured\": true"

vec evid-then-write "$evid" "$fuse"
run python3 "$CHK" "$TMP_ROOT/evid-then-write.jsonl"
check "a fuse write after evidence of configured fuses fails" 1 "FAIL 2 counter_fuse_config" "already configured"

vec write-then-evid "$fuse" "$evid"
run python3 "$CHK" "$TMP_ROOT/write-then-evid.jsonl"
check "evidence after a fuse write in the same run fails" 1 "FAIL 2 counter_fuse_evidence" "no prior state to evidence"

vec import-first "$imp" "$kx"
run python3 "$CHK" "$TMP_ROOT/import-first.jsonl"
check "an import before the key exchange fails" 1 "FAIL 1 key_import" "no successful key exchange before the import"

vec failed-kx '{"step":"key_exchange","status":"error"}' "$imp"
run python3 "$CHK" "$TMP_ROOT/failed-kx.jsonl"
check "a failed key exchange does not admit the import" 1 \
	"FAIL 1 key_exchange: refused" "FAIL 2 key_import" "no successful key exchange"

# An exchange that carried a warning does not admit the import that follows it,
# however well that import is committed.
vec kx-warning-then-import '{"step":"key_exchange","status":"ok","warnings":["HSM_KEY_STORE_COUNTER"]}' "$imp"
run python3 "$CHK" "$TMP_ROOT/kx-warning-then-import.jsonl"
check "an exchange with a warning does not admit a committed import" 1 \
	"FAIL 1 key_exchange: refused" "enclave warning HSM_KEY_STORE_COUNTER" \
	"FAIL 2 key_import" "no successful key exchange before the import" "FAIL end of trace"

vec kx-warning '{"step":"key_exchange","status":"ok","warnings":["HSM_KEY_STORE_COUNTER"]}'
run python3 "$CHK" "$TMP_ROOT/kx-warning.jsonl"
check "an exchange with a warning is refused" 1 \
	"FAIL 1 key_exchange: refused" "enclave warning HSM_KEY_STORE_COUNTER"

# A trace that passed before this check, with no "warnings" on its exchange, now fails.
for w in absent null string; do
	case $w in
	absent) field= ;;
	null) field=',"warnings":null' ;;
	string) field=',"warnings":"none"' ;;
	esac
	vec "kx-warnings-$w" "{\"step\":\"key_exchange\",\"status\":\"ok\"$field}" "$imp" "$fuse" "$close"
	run python3 "$CHK" "$TMP_ROOT/kx-warnings-$w.jsonl"
	check "an exchange with warnings $w is refused and admits no import" 1 \
		"FAIL 1 key_exchange: refused" "warnings absent or not a list" \
		"FAIL 2 key_import" "no successful key exchange before the import"
done

vec fuse-warning "$kx" "$imp" \
	'{"step":"counter_fuse_config","status":"ok","owner_approval":"OD-test","already_configured":false,"warnings":["HSM_FUSE_WARN"]}' "$close"
run python3 "$CHK" "$TMP_ROOT/fuse-warning.jsonl"
check "a fuse write with a warning does not complete the run" 1 \
	"FAIL 3 counter_fuse_config: refused" "enclave warning HSM_FUSE_WARN" \
	"FAIL end of trace: the counter fuses are not shown configured"

vec close-warning "$kx" "$imp" "$fuse" \
	'{"step":"lifecycle_close","status":"ok","from":"oem_open","to":"oem_closed","via":"enclave","owner_approval":"OD-test","warnings":["HSM_CLOSE_WARN"]}'
run python3 "$CHK" "$TMP_ROOT/close-warning.jsonl"
check "a close with a warning does not complete the run" 1 \
	"FAIL 4 lifecycle_close: refused" "enclave warning HSM_CLOSE_WARN" \
	"FAIL end of trace: no life-cycle close"

vec unwrapped "$kx" "{\"step\":\"key_import\",\"wrapped\":false,$both}"
run python3 "$CHK" "$TMP_ROOT/unwrapped.jsonl"
check "an import of a key that is not wrapped fails" 1 "the imported key is not wrapped"

for flag in strict monotonic; do
	vec "import-$flag-only" "$kx" "{\"step\":\"key_import\",\"status\":\"ok\",\"wrapped\":true,\"request_flags\":[\"$flag\"],\"ack_flags\":[\"$flag\"],\"warnings\":[],\"counter_split\":true}"
	run python3 "$CHK" "$TMP_ROOT/import-$flag-only.jsonl"
	check "an import acknowledged with $flag alone is not committed" 1 "FAIL 2 key_import: not committed"
done

vec half-acked "$kx" '{"step":"key_import","status":"ok","wrapped":true,"request_flags":["strict","monotonic"],"ack_flags":["strict"],"warnings":[],"counter_split":true}'
run python3 "$CHK" "$TMP_ROOT/half-acked.jsonl"
check "both flags sent, one acknowledged: not committed" 1 "monotonic flag not acknowledged"

vec warning "$kx" '{"step":"key_import","status":"ok","wrapped":true,"request_flags":["strict","monotonic"],"ack_flags":["strict","monotonic"],"warnings":["HSM_KEY_STORE_COUNTER"],"counter_split":true}'
run python3 "$CHK" "$TMP_ROOT/warning.jsonl"
check "a counter warning makes the import not committed" 1 "enclave warning HSM_KEY_STORE_COUNTER"

vec no-split "$kx" '{"step":"key_import","status":"ok","wrapped":true,"request_flags":["strict","monotonic"],"ack_flags":["strict","monotonic"],"warnings":[]}'
run python3 "$CHK" "$TMP_ROOT/no-split.jsonl"
check "no counter split: the import is not committed" 1 "counter split not configured"

vec fuse-unapproved '{"step":"counter_fuse_config"}'
run python3 "$CHK" "$TMP_ROOT/fuse-unapproved.jsonl"
check "a fuse write without the owner's approval fails" 1 "FAIL 1 counter_fuse_config: refused" "no owner_approval recorded"

vec fuse-blank '{"step":"counter_fuse_config","owner_approval":"  "}'
run python3 "$CHK" "$TMP_ROOT/fuse-blank.jsonl"
check "a blank approval is no approval" 1 "no owner_approval recorded"

vec fuse-twice "$fuse" "$fuse"
run python3 "$CHK" "$TMP_ROOT/fuse-twice.jsonl"
check "the counter fuses are configured once" 1 "ok 1 counter_fuse_config: ok" "FAIL 2 counter_fuse_config" "runs at most once"

vec fuse-again '{"step":"counter_fuse_config","owner_approval":"OD-test","already_configured":true}'
run python3 "$CHK" "$TMP_ROOT/fuse-again.jsonl"
check "fuses already configured are not configured again" 1 "already configured"

vec close-unapproved '{"step":"lifecycle_close","from":"oem_open","to":"oem_closed","via":"enclave"}'
run python3 "$CHK" "$TMP_ROOT/close-unapproved.jsonl"
check "a life-cycle close without the owner's approval fails" 1 "FAIL 1 lifecycle_close: refused" "no owner_approval recorded"

vec close-twice "$close" "$close"
run python3 "$CHK" "$TMP_ROOT/close-twice.jsonl"
check "the life cycle closes once" 1 "FAIL 2 lifecycle_close" "runs at most once"

vec close-wrong '{"step":"lifecycle_close","from":"oem_open","to":"oem_closed","via":"fuse_tool","owner_approval":"OD-test"}'
run python3 "$CHK" "$TMP_ROOT/close-wrong.jsonl"
check "a close not through the enclave fails" 1 "via 'fuse_tool', want 'enclave'"

vec close-state '{"step":"lifecycle_close","from":"oem_closed","to":"oem_closed","via":"enclave","owner_approval":"OD-test"}'
run python3 "$CHK" "$TMP_ROOT/close-state.jsonl"
check "a close that does not start from OEM open fails" 1 "from 'oem_closed', want 'oem_open'"

vec close-target '{"step":"lifecycle_close","from":"oem_open","to":"oem_open","via":"enclave","owner_approval":"OD-test"}'
run python3 "$CHK" "$TMP_ROOT/close-target.jsonl"
check "a close that does not move to OEM closed fails" 1 "to 'oem_open', want 'oem_closed'"

vec clear-key "$kx" "{\"step\":\"key_import\",\"wrapped\":true,\"plaintext_key\":\"00\",$both}"
run python3 "$CHK" "$TMP_ROOT/clear-key.jsonl"
check "a key in the clear fails" 1 "key material in the clear"

vec unknown '{"step":"key_export"}'
run python3 "$CHK" "$TMP_ROOT/unknown.jsonl"
check "a step the flow does not have fails closed" 1 "step 'key_export' is not a step of the vendor's flow"

vec bad-json '{"step":'
run python3 "$CHK" "$TMP_ROOT/bad-json.jsonl"
check "a record that is not JSON stops the check" 2 "bad-json.jsonl:1:"

# out_lacks <substring...>: the last run's output holds none of them.
out_lacks() {
	local s
	for s in "$@"; do [[ "$OUT" != *"$s"* ]] || return 1; done
}

# A trace that is not UTF-8 is unreadable (2), not a broken rule (1).
printf '\377\n' >"$TMP_ROOT/not-utf8.jsonl"
run python3 "$CHK" "$TMP_ROOT/not-utf8.jsonl"
check "a trace that is not UTF-8 stops the check" 2 "okp-policy-check: $TMP_ROOT/not-utf8.jsonl: "
expect "a trace that is not UTF-8 gives one line and no traceback" out_lacks Traceback $'\n'
run bash -c 'python3 "$1" "$2" 2>/dev/null' _ "$CHK" "$TMP_ROOT/not-utf8.jsonl"
check "a trace that is not UTF-8 stops the check with standard error dropped" 2
expect "the message for a trace that is not UTF-8 goes to standard error" test -z "$OUT"

# The bad byte comes after records that keep the row: none of them is judged.
vec late-not-utf8 "$kx" "$imp" "$fuse" "$gate" "$close"
printf '{"step":"\377"}\n' >>"$TMP_ROOT/late-not-utf8.jsonl"
run python3 "$CHK" "$TMP_ROOT/late-not-utf8.jsonl"
check "a bad byte after valid records stops the check" 2 "okp-policy-check: $TMP_ROOT/late-not-utf8.jsonl: "
expect "a bad byte after valid records leaves no record judged" out_lacks Traceback "ok " "FAIL "

vec utf8 "${kx%\}}"',"note":"é"}' "$imp" "$fuse" "$gate" "$close"
run python3 "$CHK" "$TMP_ROOT/utf8.jsonl"
check "a trace with a non-ASCII UTF-8 character is read" 0 "ok 1 key_exchange: ok"

vec bad-flags "$kx" '{"step":"key_import","status":"ok","wrapped":true,"request_flags":"strict"}'
run python3 "$CHK" "$TMP_ROOT/bad-flags.jsonl"
check "flags that are not a list stop the check" 2 "request_flags must be a list of strings"

vec not-object '[1]'
run python3 "$CHK" "$TMP_ROOT/not-object.jsonl"
check "a record that is not an object stops the check" 2 "a record must be a JSON object"

: >"$TMP_ROOT/empty.jsonl"
run python3 "$CHK" "$TMP_ROOT/empty.jsonl"
check "an empty trace stops the check" 2 "no record"

run python3 "$CHK" "$TMP_ROOT/missing.jsonl"
check "a missing trace stops the check" 2 "okp-policy-check:"

run python3 "$CHK"
check "no argument prints the usage" 2 "usage: okp-policy-check.py"

finish

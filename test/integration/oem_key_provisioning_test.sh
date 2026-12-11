#!/usr/bin/env bash
# The oem-key-provisioning row end to end through make: make okp-policy-check
# on a provisioning run that keeps the row (key exchange, then the import of
# the wrapped key committed with both rollback flags, the counter fuses
# configured once and the life cycle closed through the enclave, each
# irreversible step with the owner's approval) and on runs that break it.
# Runs offline on a read-only root (make integration-test, make
# integration-test-oem-key-provisioning); writes only under $TMP_ROOT.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

both='"status":"ok","request_flags":["strict","monotonic"],"ack_flags":["strict","monotonic"],"warnings":[],"counter_split":true'
kx='{"step":"key_exchange","status":"ok","warnings":[]}'
imp="{\"step\":\"key_import\",\"wrapped\":true,$both}"
fuse='{"step":"counter_fuse_config","status":"ok","owner_approval":"OD-test","already_configured":false,"warnings":[]}'
close='{"step":"lifecycle_close","status":"ok","from":"oem_open","to":"oem_closed","via":"enclave","owner_approval":"OD-test","warnings":[]}'
# The pre-close gate (architecture.md, "Pre-close gate and the close"): the
# seven checklist items, in the same boot as the close, with nothing between.
items='"lifecycle_oem_open":"pass","srk_hash_range":"pass","zero_enclave_events":"pass","keys_persist":"pass","counter_agrees":"pass","fuse_decisions":"pass","boot_image_digest":"pass"'
# The gate and the close name the same device and boot image digest value.
bind='"device_uid":"uid-0001","boot_image_digest":"abababababababababababababababababababababababababababababababab"'
gate="{\"step\":\"pre_close_gate\",\"status\":\"ok\",\"boot\":\"boot-1\",$bind,\"items\":{$items}}"
failed_gate="{\"step\":\"pre_close_gate\",\"status\":\"ok\",\"boot\":\"boot-0\",$bind,\"items\":{${items/\"keys_persist\":\"pass\"/\"keys_persist\":\"fail\"}}}"
close_b1='{"step":"lifecycle_close","status":"ok","from":"oem_open","to":"oem_closed","via":"enclave","owner_approval":"OD-test","warnings":[],"boot":"boot-1","device_uid":"uid-0001","boot_image_digest":"abababababababababababababababababababababababababababababababab"}'

good="$TMP_ROOT/good.jsonl"
printf '%s\n' "$kx" "$imp" "$fuse" "$gate" "$close_b1" >"$good"
run make -s -C "$ROOT" okp-policy-check OKP_TRACE="$good"
check "make okp-policy-check: a run that keeps the row passes" 0 \
	"ok 2 key_import: committed" "ok 4 pre_close_gate: passed" "ok 5 lifecycle_close: ok" \
	"okp-policy-check: OK (5 records"

t="$TMP_ROOT/no-gate.jsonl"
printf '%s\n' "$kx" "$imp" "$fuse" "$close_b1" >"$t"
run make -s -C "$ROOT" okp-policy-check OKP_TRACE="$t"
check "make okp-policy-check: a close with no pre-close gate fails" nonzero \
	"FAIL 4 lifecycle_close: refused" "no passing pre-close gate in the same boot, with nothing in between"

t="$TMP_ROOT/gate-other-image.jsonl"
printf '%s\n' "$kx" "$imp" "$fuse" "$gate" "${close_b1/\"boot_image_digest\":\"ab/\"boot_image_digest\":\"cd}" >"$t"
run make -s -C "$ROOT" okp-policy-check OKP_TRACE="$t"
check "make okp-policy-check: a close on another boot image than the gate's fails" nonzero \
	"FAIL 5 lifecycle_close: refused" "boot_image_digest differs from the pre-close gate's"

t="$TMP_ROOT/gate-fresh-boot.jsonl"
printf '%s\n' "$kx" "$imp" "$fuse" "$failed_gate" "$gate" "$close_b1" >"$t"
run make -s -C "$ROOT" okp-policy-check OKP_TRACE="$t"
check "make okp-policy-check: a failed gate, then a passing gate on a fresh boot, then the close passes" 0 \
	"FAIL 4 pre_close_gate: not passed: item keys_persist 'fail'" \
	"ok 5 pre_close_gate: passed on a fresh boot" "ok 6 lifecycle_close: ok" "okp-policy-check: OK (6 records"

t="$TMP_ROOT/kx-only.jsonl"
printf '%s\n' "$kx" >"$t"
run make -s -C "$ROOT" okp-policy-check OKP_TRACE="$t"
check "make okp-policy-check: a run that stops after the key exchange fails" nonzero \
	"FAIL end of trace: no key import committed"

t="$TMP_ROOT/order.jsonl"
printf '%s\n' "$imp" "$kx" >"$t"
run make -s -C "$ROOT" okp-policy-check OKP_TRACE="$t"
check "make okp-policy-check: the import before the key exchange fails" nonzero \
	"no successful key exchange before the import"

# Every device step's enclave warnings are checked: an exchange with a warning
# admits no import, and a close with a warning does not complete the run.
t="$TMP_ROOT/kx-warning.jsonl"
printf '%s\n' '{"step":"key_exchange","status":"ok","warnings":["HSM_KEY_STORE_COUNTER"]}' "$imp" "$fuse" "$close" >"$t"
run make -s -C "$ROOT" okp-policy-check OKP_TRACE="$t"
check "make okp-policy-check: an exchange with a warning admits no import" nonzero \
	"FAIL 1 key_exchange: refused" "enclave warning HSM_KEY_STORE_COUNTER" \
	"FAIL 2 key_import" "no successful key exchange before the import"

t="$TMP_ROOT/close-warning.jsonl"
printf '%s\n' "$kx" "$imp" "$fuse" \
	'{"step":"lifecycle_close","status":"ok","from":"oem_open","to":"oem_closed","via":"enclave","owner_approval":"OD-test","warnings":["HSM_CLOSE_WARN"]}' >"$t"
run make -s -C "$ROOT" okp-policy-check OKP_TRACE="$t"
check "make okp-policy-check: a close with a warning does not complete the run" nonzero \
	"FAIL 4 lifecycle_close: refused" "enclave warning HSM_CLOSE_WARN" "FAIL end of trace: no life-cycle close"

for flag in strict monotonic; do
	t="$TMP_ROOT/import-$flag.jsonl"
	printf '%s\n' "$kx" "{\"step\":\"key_import\",\"status\":\"ok\",\"wrapped\":true,\"request_flags\":[\"$flag\"],\"ack_flags\":[\"$flag\"],\"warnings\":[],\"counter_split\":true}" >"$t"
	run make -s -C "$ROOT" okp-policy-check OKP_TRACE="$t"
	check "make okp-policy-check: an import acknowledged with $flag alone is not committed" nonzero \
		"FAIL 2 key_import: not committed"
done

t="$TMP_ROOT/fuse-twice.jsonl"
printf '%s\n' "$fuse" "$fuse" >"$t"
run make -s -C "$ROOT" okp-policy-check OKP_TRACE="$t"
check "make okp-policy-check: the counter fuses are configured once" nonzero "runs at most once"

for step in counter_fuse_config lifecycle_close; do
	t="$TMP_ROOT/$step-unapproved.jsonl"
	printf '%s\n' "{\"step\":\"$step\",\"from\":\"oem_open\",\"to\":\"oem_closed\",\"via\":\"enclave\"}" >"$t"
	run make -s -C "$ROOT" okp-policy-check OKP_TRACE="$t"
	check "make okp-policy-check: $step without the owner's approval fails" nonzero "no owner_approval recorded"
done

t="$TMP_ROOT/close-via.jsonl"
printf '%s\n' '{"step":"lifecycle_close","status":"ok","from":"oem_open","to":"oem_closed","via":"fuse_tool","owner_approval":"OD-test"}' >"$t"
run make -s -C "$ROOT" okp-policy-check OKP_TRACE="$t"
check "make okp-policy-check: a close not through the enclave fails" nonzero "want 'enclave'"

run make -s -C "$ROOT" okp-policy-check
check "make okp-policy-check: no OKP_TRACE names the variable" nonzero "set OKP_TRACE="

# A trace path with a quote, a space and ;touch is one argument, never shell
# source: no command runs, and the checker reports the path it cannot read.
inj="$TMP_ROOT/pwn"
evil="$TMP_ROOT/a\"b c;touch $inj;x.jsonl"
run make -s -C "$ROOT" okp-policy-check OKP_TRACE="$evil"
check "make okp-policy-check: a trace path with a quote, a space and ;touch is one argument" 2 "okp-policy-check:"
run test ! -e "$inj"
check "make okp-policy-check: the ;touch in the path ran no command" 0
run make -s -C "$ROOT" okp-policy-check OKP_TRACE="\$\$(touch $inj)"
check "make okp-policy-check: a \$(...) in the path ran no command" 2 "okp-policy-check:"
run test ! -e "$inj"
check "make okp-policy-check: the \$(touch) in the path ran no command" 0

finish

#!/usr/bin/env bash
# test/srk_denylist_test.sh: the public test SRKs of scripts/ahab/okp-fixed-keys.py
# are deny-listed (scripts/ahab/srk-denylist.txt). The list is rebuilt from the
# label and compared; the signing entry point (scripts/ahab/boot-image.sh)
# refuses them before signing, on an SPSDK shim that stubs only the export;
# the provisioning check (scripts/okp-policy-check.py) refuses their SRK table
# hash. The derived private keys stay in this test's temp directory. No board,
# no fuse.
set -euo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

AHAB=$ROOT/scripts/ahab
venv=$("$AHAB/spsdk-venv.sh")

# --- 1. The committed list is the one okp-fixed-keys.py derives. ---
run "$AHAB/srk-denylist-regen.sh" --check
check "the committed deny-list equals the list derived from okp-fixed-keys.py" 0 "srk-denylist-regen: OK"

# A copy of scripts/ahab rebuilds the list from the label (the derived values
# below come from it, not from the committed file), and --check catches a
# committed list that differs.
fx=$TMP_ROOT/fx/scripts/ahab
mkdir -p "$fx"
for f in "$AHAB"/*; do [ ! -f "$f" ] || cp -p "$f" "$fx/"; done
rm "$fx/srk-denylist.txt"
run "$fx/srk-denylist-regen.sh"
check "the deny-list is rebuilt from okp-fixed-keys.py" 0 "srk-denylist-regen: wrote"
derived_hash=
while read -r kind value _; do
	[ "$kind" != srk-table-hash ] || derived_hash=$value
done <"$fx/srk-denylist.txt"
[ ${#derived_hash} -eq 128 ] || fail "the rebuilt list holds no SRK table hash"
cp "$fx/srk-denylist.txt" "$TMP_ROOT/rebuilt.txt"
while IFS= read -r l; do
	[[ "$l" == srk-table-hash* ]] || printf '%s\n' "$l"
done <"$TMP_ROOT/rebuilt.txt" >"$fx/srk-denylist.txt"
run "$fx/srk-denylist-regen.sh" --check
check "a list missing the SRK table hash fails --check" 1 "differs from the list okp-fixed-keys.py derives"
{
	cat "$TMP_ROOT/rebuilt.txt"
	echo "pubkey-sha256 $(printf '0%.0s' {1..64}) extra"
} >"$fx/srk-denylist.txt"
run "$fx/srk-denylist-regen.sh" --check
check "a list with an extra line fails --check" 1 "differs from the list okp-fixed-keys.py derives"

# The derived keys, in this test's temp directory only.
keys=$TMP_ROOT/keys
mkdir "$keys"
"$venv/bin/python" -I "$AHAB/okp-fixed-keys.py" "$keys" >/dev/null || fail "okp-fixed-keys.py failed"
"$venv/bin/nxpcrypto" key generate -k secp384r1 -o "$TMP_ROOT/fresh.pem" >/dev/null 2>&1 ||
	fail "nxpcrypto key generate failed"

# --- 2. The deny-list tool itself. ---
for i in 0 1 2 3; do
	run "$venv/bin/python" -I "$AHAB/srk-denylist.py" check "$keys/srk$i.pub"
	check "srk-denylist.py refuses the derived srk$i" 1 "srk-denylist: REFUSED" "okp-fixed-keys.py srk$i"
done
run "$venv/bin/python" -I "$AHAB/srk-denylist.py" check --srk-hash "$derived_hash"
check "srk-denylist.py refuses the derived SRK table hash" 1 "srk-denylist: REFUSED SRK table hash"
run "$venv/bin/python" -I "$AHAB/srk-denylist.py" check "$TMP_ROOT/fresh.pub"
check "srk-denylist.py passes a fresh random key" 0 "srk-denylist: OK"
run "$venv/bin/python" -I "$AHAB/srk-denylist.py" check "$keys/srk0.pem"
check "srk-denylist.py refuses a private key as input" 2 "a private key"

# --- 3. The signing entry point refuses them before it signs. ---
# The shim runs the real python and nxpimage, but its "ahab export" (the
# signing step) only records that it was reached and fails, and its nxpcrypto
# key generate writes the derived keys when SHIM_KEYS is set.
shim=$TMP_ROOT/spsdk-shim
mkdir -p "$shim/bin"
printf '#!/usr/bin/env bash\nexec %q "$@"\n' "$venv/bin/python" >"$shim/bin/python"
{
	printf '#!/usr/bin/env bash\nset -euo pipefail\nreal=%q\nmark=%q\n' "$venv/bin/nxpimage" "$TMP_ROOT/export-reached"
	cat <<'EOF'
if [ "${1:-} ${2:-}" = "ahab export" ]; then
	echo reached >>"$mark"
	echo "shim: ahab export stubbed" >&2
	exit 1
fi
exec "$real" "$@"
EOF
} >"$shim/bin/nxpimage"
{
	printf '#!/usr/bin/env bash\nset -euo pipefail\nreal=%q\n' "$venv/bin/nxpcrypto"
	cat <<'EOF'
if [ -n "${SHIM_KEYS:-}" ] && [ "${1:-} ${2:-}" = "key generate" ]; then
	out='' prev=''
	for a in "$@"; do
		[ "$prev" != -o ] || out=$a
		prev=$a
	done
	name=$(basename "$out" .pem)
	# A key with no derived copy (boot-image.sh's vendor set vnd0-3) is generated for real.
	if [ -e "$SHIM_KEYS/$name.pem" ]; then
		cp "$SHIM_KEYS/$name.pem" "$out"
		cp "$SHIM_KEYS/$name.pub" "${out%.pem}.pub"
		exit 0
	fi
fi
exec "$real" "$@"
EOF
} >"$shim/bin/nxpcrypto"
chmod +x "$shim/bin/python" "$shim/bin/nxpimage" "$shim/bin/nxpcrypto"
: >"$shim/.spsdk-venv-complete"

inputs=$TMP_ROOT/inputs
"$ROOT/scripts/boot-image-inputs.sh" --collect "$inputs" >/dev/null || fail "boot-image-inputs.sh --collect failed"

run env SPSDK_VENV="$shim" SHIM_KEYS="$keys" "$AHAB/boot-image.sh" --inputs "$inputs" --out "$TMP_ROOT/out-derived"
check "boot-image.sh refuses the derived test SRKs before signing" nonzero \
	"srk-denylist: REFUSED" "deny-listed public test SRK: nothing signed"
if [ -e "$TMP_ROOT/export-reached" ]; then
	fail "boot-image.sh reached the signing step with the derived test SRKs"
else
	pass "boot-image.sh never reached the signing step with the derived test SRKs"
fi

run env SPSDK_VENV="$shim" "$AHAB/boot-image.sh" --inputs "$inputs" --out "$TMP_ROOT/out-fresh"
check "boot-image.sh with fresh random test SRKs reaches the stubbed signing step" nonzero "nxpimage ahab export failed"
if [[ "$OUT" == *REFUSED* ]] || [ ! -e "$TMP_ROOT/export-reached" ]; then
	fail "boot-image.sh did not pass fresh random test SRKs to the signing step"
else
	pass "boot-image.sh passes the deny-list check with fresh random test SRKs"
fi

# --- 3b. The other signing entry points refuse them before they sign too. ---
# sign-test.sh (both containers) and hsm-sign-test.sh (with and without the
# test HSM) run nxpimage ahab export as well; on the same shim, with the
# derived keys, none of them may reach it.
for args in "sign-test.sh" "sign-test.sh m7" "hsm-sign-test.sh" "hsm-sign-test.sh --no-hsm"; do
	rm -f "$TMP_ROOT/export-reached"
	# shellcheck disable=SC2086 # args is a script name and its arguments
	run env SPSDK_VENV="$shim" SHIM_KEYS="$keys" AHAB_OUT_DIR="$TMP_ROOT/out-signers" "$AHAB"/$args
	check "$args refuses the derived test SRKs before signing" nonzero \
		"srk-denylist: REFUSED" "deny-listed public test SRK: nothing signed"
	if [[ "$OUT" != *"REFUSED SRK table hash"* ]]; then
		fail "$args did not check the SRK table hash"
	else
		pass "$args checks the SRK table hash"
	fi
	if [ -e "$TMP_ROOT/export-reached" ]; then
		fail "$args reached the signing step with the derived test SRKs"
	else
		pass "$args never reached the signing step with the derived test SRKs"
	fi
done

# srk-denylist.py check: a hash in another form is checked or refused, never passed.
oxhash=0x$derived_hash
splithash=
for ((o = 0; o < 128; o += 8)); do splithash+=${splithash:+:}${derived_hash:o:8}; done
shorthash=${derived_hash:1}
badhash=${derived_hash:1}G
for form in "$oxhash" "$splithash" "$shorthash" "$badhash" "$derived_hash:"; do
	run "$venv/bin/python" -I "$AHAB/srk-denylist.py" check --srk-hash "$form"
	check "srk-denylist.py refuses the SRK table hash form ${form:0:12}... (${#form} chars)" 1 "srk-denylist: REFUSED SRK table hash"
done

# --- 4. The provisioning check refuses the derived SRK table hash. ---
CHK=$ROOT/scripts/okp-policy-check.py
both='"status":"ok","request_flags":["strict","monotonic"],"ack_flags":["strict","monotonic"],"warnings":[],"counter_split":true'
kx='{"step":"key_exchange","status":"ok","warnings":[]}'
imp="{\"step\":\"key_import\",\"wrapped\":true,$both}"
close='{"step":"lifecycle_close","status":"ok","from":"oem_open","to":"oem_closed","via":"enclave","owner_approval":"OD-test","warnings":[],"boot":"boot-1","device_uid":"uid-0001","boot_image_digest":"abababababababababababababababababababababababababababababababab"}'
# The passing pre-close gate in the close's boot, right before it (architecture.md, "Pre-close gate and the close").
gate='{"step":"pre_close_gate","status":"ok","boot":"boot-1","device_uid":"uid-0001","boot_image_digest":"abababababababababababababababababababababababababababababababab","items":{"lifecycle_oem_open":"pass","srk_hash_range":"pass","zero_enclave_events":"pass","keys_persist":"pass","counter_agrees":"pass","fuse_decisions":"pass","boot_image_digest":"pass"}}'
# fuse <srk_hash JSON value>: a counter fuse record carrying that srk_hash.
fuse() {
	printf '{"step":"counter_fuse_config","status":"ok","owner_approval":"OD-test","already_configured":false,"warnings":[],"srk_hash":%s}' "$1"
}
random_hash=$(od -An -tx1 -N 64 /dev/urandom | tr -d ' \n')

printf '%s\n' "$kx" "$imp" "$(fuse "\"$random_hash\"")" "$gate" "$close" >"$TMP_ROOT/good.jsonl"
run python3 "$CHK" "$TMP_ROOT/good.jsonl"
check "okp-policy-check: a run with a fresh SRK table hash passes" 0 "ok 3 counter_fuse_config: ok" "okp-policy-check: OK (5 records"

printf '%s\n' "$kx" "$imp" '{"step":"counter_fuse_config","status":"ok","owner_approval":"OD-test","already_configured":false,"warnings":[]}' "$gate" "$close" >"$TMP_ROOT/plain.jsonl"
run python3 "$CHK" "$TMP_ROOT/plain.jsonl"
check "okp-policy-check: an existing passing run still passes" 0 "okp-policy-check: OK (5 records"

for form in "$derived_hash" "$(printf '%s' "$derived_hash" | tr 'A-F' 'a-f')"; do
	printf '%s\n' "$kx" "$imp" "$(fuse "\"$form\"")" "$gate" "$close" >"$TMP_ROOT/denied.jsonl"
	run python3 "$CHK" "$TMP_ROOT/denied.jsonl"
	check "okp-policy-check: the derived SRK table hash is refused" 1 \
		"FAIL 3 counter_fuse_config: refused" "srk_hash is a deny-listed public test SRK table" "okp-policy-check: 1 of 5 records"
done
printf '%s\n' "$kx" "$imp" "$(fuse "\"$derived_hash\"")" "$gate" "$close" >"$TMP_ROOT/denied.jsonl"
printf '%s\n' "$kx" "$imp" "$(fuse 1)" "$gate" "$close" >"$TMP_ROOT/nonstring.jsonl"
run python3 "$CHK" "$TMP_ROOT/nonstring.jsonl"
check "okp-policy-check: an srk_hash that is not a string is refused" 1 "srk_hash must be a hex string"

# No override: an approval or any extra field does not lift the refusal.
printf '%s\n' "$kx" "$imp" \
	"{\"step\":\"counter_fuse_config\",\"status\":\"ok\",\"owner_approval\":\"OD-test\",\"already_configured\":false,\"warnings\":[],\"srk_hash\":\"$derived_hash\",\"allow_test_srk\":true}" \
	"$gate" "$close" >"$TMP_ROOT/override.jsonl"
run python3 "$CHK" "$TMP_ROOT/override.jsonl"
check "okp-policy-check: no field overrides the deny-list" 1 "srk_hash is a deny-listed public test SRK table"

# A deny-list that cannot be read stops the check.
okfx=$TMP_ROOT/okfx/scripts
mkdir -p "$okfx/ahab"
cp "$CHK" "$okfx/"
cp "$AHAB/srk-denylist.py" "$okfx/ahab/"
run python3 "$okfx/okp-policy-check.py" "$TMP_ROOT/denied.jsonl"
check "okp-policy-check: a missing deny-list stops the check" 2 "cannot read the SRK deny-list"
# A deny-list tool that does not load (a syntax error, a failed import) stops
# the check with 2 too, never a traceback and 1.
cp "$AHAB/srk-denylist.txt" "$okfx/ahab/"
for broken in 'def broken(:' 'import srk_denylist_no_such_module'; do
	printf '%s\n' "$broken" >"$okfx/ahab/srk-denylist.py"
	run python3 "$okfx/okp-policy-check.py" "$TMP_ROOT/denied.jsonl"
	check "okp-policy-check: a deny-list tool that fails to load ($broken) stops the check" 2 "cannot read the SRK deny-list"
done

# A 0x prefix is stripped and the hash still checked; a ':'-split, short,
# non-hex or trailing-junk srk_hash is refused, not looked up and passed.
printf '%s\n' "$kx" "$imp" "$(fuse "\"$oxhash\"")" "$gate" "$close" >"$TMP_ROOT/ox.jsonl"
run python3 "$CHK" "$TMP_ROOT/ox.jsonl"
check "okp-policy-check: a 0x-prefixed derived SRK table hash is refused" 1 "srk_hash is a deny-listed public test SRK table"
printf '%s\n' "$kx" "$imp" "$(fuse "\"0x$random_hash\"")" "$gate" "$close" >"$TMP_ROOT/oxgood.jsonl"
run python3 "$CHK" "$TMP_ROOT/oxgood.jsonl"
check "okp-policy-check: a 0x-prefixed fresh SRK table hash passes" 0 "okp-policy-check: OK (5 records"
for form in "$splithash" "$shorthash" "$badhash" "$derived_hash:" "$random_hash:"; do
	printf '%s\n' "$kx" "$imp" "$(fuse "\"$form\"")" "$gate" "$close" >"$TMP_ROOT/malformed.jsonl"
	run python3 "$CHK" "$TMP_ROOT/malformed.jsonl"
	check "okp-policy-check: the srk_hash form ${form:0:12}... (${#form} chars) is refused" 1 \
		"FAIL 3 counter_fuse_config: refused" "is malformed"
done

# An SRK-fuse step must carry srk_hash: a step added to STEPS and
# SRK_FUSE_STEPS refuses a record without it, and a step named for the SRK
# but left out of SRK_FUSE_STEPS makes the tables themselves faulty.
run python3 -I - "$CHK" <<'EOF'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("okp_policy_check", sys.argv[1])
okp = importlib.util.module_from_spec(spec)
spec.loader.exec_module(okp)
tool, denylist = okp.load_denylist()
okp.STEPS["srk_fuse"] = "test step"
print("table:", okp.step_table_faults())
okp.SRK_FUSE_STEPS.add("srk_fuse")
print("table after:", okp.step_table_faults())
faults, verdict = okp.Run(tool, denylist).check({"step": "srk_fuse", "status": "ok", "owner_approval": "OD-test"})
print("record:", verdict, faults)
EOF
check "okp-policy-check: an SRK-fuse step without srk_hash is refused" 0 \
	"table: [\"step 'srk_fuse' looks like an SRK step but is not in SRK_FUSE_STEPS\"]" "table after: []" \
	"record: srk_fuse: refused" "the record must carry \"srk_hash\""

finish

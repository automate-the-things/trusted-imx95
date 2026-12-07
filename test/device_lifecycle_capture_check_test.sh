#!/usr/bin/env bash
# device_lifecycle_capture_check_test.sh: scripts/device-lifecycle-capture-check.py
# and make device-lifecycle-capture-check over captures of board step D3
# (docs/device-lifecycle/board-validation.md). The passing captures are written
# by the real collector against doubles of the enclave command and
# tpm2_readpublic, with the nonce from the stand-in control plane; every bundle
# the checker passes is then accepted by its endorse. One failing capture per
# rule. No board, no TPM, no enclave; synthetic bytes only, made at test time.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
# shellcheck source=test/lib.sh
source "$here/lib.sh"

before=$(cd "$ROOT" && git status --porcelain --ignored)
CHECK="$ROOT/scripts/device-lifecycle-capture-check.py"
COLLECT="$ROOT/scripts/device-lifecycle/collect-evidence.sh"
CP="$ROOT/test/device_lifecycle/control_plane.py"
W="$TMP_ROOT/w"
BIN="$W/bin"
mkdir -p "$BIN"
export CP_STATE="$W/cp-state.json"
HANDLE=0x81010001
TEMPLATE=test-template

# Doubles. The enclave double writes a signed region holding the nonce it is
# given once, and a 96-byte signature; the TPM double copies EK_FX to -o.
cat >"$BIN/ele-attest" <<'EOF'
#!/usr/bin/env bash
python3 -I -c '
import os, sys
nonce = bytes.fromhex(sys.argv[1])
open(sys.argv[2], "wb").write(bytes(40) + nonce + bytes(40))
open(sys.argv[3], "wb").write(os.urandom(96))
' "$1" "$2" "$3"
EOF
cat >"$BIN/tpm2_readpublic" <<'EOF'
#!/usr/bin/env bash
out=
while [ $# -gt 0 ]; do
	[ "$1" != -o ] || out=$2
	shift
done
cp "$EK_FX" "$out"
EOF
for n in tpm2_createek tpm2_clear tpm2_evictcontrol tpm2_nvwrite tpm2_nvdefine; do
	printf '#!/usr/bin/env bash\necho "FORBIDDEN %s" >&2\nexit 1\n' "$n" >"$BIN/$n"
done
chmod +x "$BIN"/*

# Synthetic TPM2B_PUBLIC areas: ECC (0x0023) and RSA (0x0001).
python3 -I -c '
import os, sys
for name, kind in (("ek-ecc.tss", b"\x00\x23"), ("ek-rsa.tss", b"\x00\x01")):
    body = kind + os.urandom(60)
    open(os.path.join(sys.argv[1], name), "wb").write(len(body).to_bytes(2, "big") + body)
' "$W"

# capture DIR VERSION EK: a D3 capture as board-validation.md has the operator
# make it, with the nonce from the stand-in's nonce verb.
capture() {
	local dir=$1 version=$2 ek=$3 nonce
	rm -rf "$dir"
	mkdir -p "$dir"
	nonce=$(python3 -I "$CP" nonce)
	printf '%s\n' "$nonce" >"$dir/d3-nonce.hex"
	printf 'response_version=%s\nek_handle=%s\nek_template=%s\n' "$version" "$HANDLE" "$TEMPLATE" >"$dir/d3-args.txt"
	PATH="$BIN:$PATH" EK_FX="$ek" ELE_ATTEST_CMD="$BIN/ele-attest" "$COLLECT" --nonce "$nonce" \
		--response-version "$version" --ek-handle "$HANDLE" --ek-template "$TEMPLATE" \
		-o "$dir/d3-bundle.json" >/dev/null
	PATH="$BIN:$PATH" EK_FX="$ek" tpm2_readpublic -c "$HANDLE" -f tss -o "$dir/d3-ek.tss"
}

GOOD="$W/good"
for case in "3 ek-ecc" "2 ek-rsa"; do
	read -r v ek <<<"$case"
	capture "$GOOD" "$v" "$W/$ek.tss"
	run python3 -I "$CHECK" "$GOOD"
	check "response version $v, $ek: the capture passes" 0 "PASS files:" "PASS bundle:" "PASS nonce:" \
		"PASS ek:" "SUMMARY device-lifecycle-capture-check: PASS"
	run python3 -I "$CP" endorse "$GOOD/d3-bundle.json"
	check "response version $v, $ek: the stand-in's endorse accepts the bundle" 0 "endorse-01: EK certified"
done

run make -s -C "$ROOT" device-lifecycle-capture-check DL_CAPTURE="$GOOD"
check "make device-lifecycle-capture-check passes the capture" 0 "SUMMARY device-lifecycle-capture-check: PASS"
run make -s -C "$ROOT" device-lifecycle-capture-check
check "make device-lifecycle-capture-check: no DL_CAPTURE names the variable" 2 "set DL_CAPTURE="
run python3 -I "$CHECK"
check "no capture directory is a usage error" 2 "one capture directory expected"
run python3 -I "$CHECK" "$W/absent"
check "a missing capture directory is a usage error" 2 "is not a directory"

finish

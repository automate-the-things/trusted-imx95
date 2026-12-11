#!/usr/bin/env bash
# okp_import_kat_test.sh: the HKDF-SHA256, AES key unwrap and AES-CMAC that
# scripts/ahab/key-import-check.py uses, checked against published known-answer
# vectors (RFC 5869 Appendix A.1, RFC 3394 section 4, RFC 4493 section 4) in
# test/fixtures/okp-kat/rfc-vectors.json, independent of SPSDK. Every vector
# must match, and one flipped input byte in each vector must make it fail.
# Python with the `cryptography` package only: KAT_PYTHON, else python3 when it
# has the package, else the pinned venv's interpreter (no SPSDK code runs).
set -u
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

chk="$ROOT/scripts/ahab/key-import-check.py"
vectors="$ROOT/test/fixtures/okp-kat/rfc-vectors.json"

py=${KAT_PYTHON:-}
if [ -z "$py" ]; then
	if python3 -I -c 'import cryptography' 2>/dev/null; then
		py=python3
	else
		venv=$("$ROOT/scripts/ahab/spsdk-venv.sh") || {
			fail "python with cryptography" "no python3 with cryptography and no venv"
			finish
		}
		py=$venv/bin/python
	fi
fi

run "$py" -I "$chk" kat "$vectors"
check "every RFC vector matches" 0 \
	"ok hkdf-sha256-basic (RFC 5869 Appendix A.1)" \
	"ok aes-key-unwrap-128-kek-128-data (RFC 3394 section 4.1)" \
	"ok aes-key-unwrap-256-kek-256-data (RFC 3394 section 4.6)" \
	"ok aes-cmac-example-1-empty (RFC 4493 section 4)" \
	"ok aes-cmac-example-4-64-bytes (RFC 4493 section 4)" \
	"ok ecdh-p256-rfc5903-8-1 (RFC 5903 section 8.1)"
if [[ $OUT == *FAIL* ]]; then fail "no vector fails" "$OUT"; else pass "no vector fails"; fi

# flip INDEX OUT: a copy of the fixture holding only vector INDEX, with the
# first byte of its input flipped (the key for an empty CMAC message). Prints
# the vector's name.
flip() {
	python3 -I -c '
import json, sys
doc = json.load(open(sys.argv[1]))
v = doc["vectors"][int(sys.argv[2])]
field = {"hkdf-sha256": "ikm", "aes-key-unwrap": "wrapped", "aes-cmac": "message", "ecdh-p256": "i"}[v["primitive"]]
if not v[field]:
    field = "key"
b = bytearray.fromhex(v[field])
b[0] ^= 0x01
v[field] = b.hex()
json.dump({"vectors": [v]}, open(sys.argv[3], "w"))
print(v["name"])
' "$vectors" "$1" "$2"
}

n=$(python3 -I -c 'import json, sys; print(len(json.load(open(sys.argv[1]))["vectors"]))' "$vectors")
if [ "$n" -lt 8 ]; then fail "fixture holds the eight vectors" "found $n"; fi
i=0
while [ "$i" -lt "$n" ]; do
	name=$(flip "$i" "$TMP_ROOT/flip$i.json")
	run "$py" -I "$chk" kat "$TMP_ROOT/flip$i.json"
	check "flipped input byte fails $name" 1 "FAIL $name"
	i=$((i + 1))
done

run "$py" -I "$chk" kat "$TMP_ROOT/missing.json"
check "missing vector file is unusable" 2
run "$py" -I "$chk"
check "no arguments prints the usage" 2 "key-import-check.py kat <vectors JSON>"

finish

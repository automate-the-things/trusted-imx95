#!/usr/bin/env bash
# okp_fixed_vectors_test.sh: the committed key_exchange_req signed message and
# key_import TLV blob in test/fixtures/okp-msg (key_exchange_req.msg and
# key_import.tlv: SPSDK's binary output, not named *.bin because no *.bin is
# tracked; built once by the pinned SPSDK,
# scripts/ahab/okp-fixed-vectors-regen.sh) parse and verify offline, and one
# flipped byte in each (signature, wrapped key, CMAC, a length field) fails.
#
# Only public data is committed: the two messages and the signer's public key
# srk0.pub. The blob's test OEM_IMPORT_MK_SK and the raw key it wraps are never
# in the tree: scripts/ahab/okp-fixed-keys.py derives them at run time as
# HKDF-SHA256 (zero salt) of a fixed public label, with the info strings
# "okp-test-mk-sk" and "okp-test-import-key"; the same script derives the test
# SRKs, and the committed srk0.pub must equal the derived one.
#
# No SPSDK code runs: python with the `cryptography` package only (KAT_PYTHON,
# else python3 when it has the package, else the pinned venv's interpreter).
set -u
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

fx="$ROOT/test/fixtures/okp-msg"
ahab="$ROOT/scripts/ahab"

py=${KAT_PYTHON:-}
if [ -z "$py" ]; then
	if python3 -I -c 'import cryptography' 2>/dev/null; then
		py=python3
	else
		venv=$("$ahab/spsdk-venv.sh") || {
			fail "python with cryptography" "no python3 with cryptography and no venv"
			finish
		}
		py=$venv/bin/python
	fi
fi

keys="$TMP_ROOT/keys"
mkdir "$keys"
run "$py" -I "$ahab/okp-fixed-keys.py" "$keys"
check "test inputs derive from the public label" 0
if cmp -s "$keys/srk0.pub" "$fx/srk0.pub"; then pass "committed srk0.pub is the derived SRK 0"; else fail "committed srk0.pub is the derived SRK 0"; fi

sigcheck() { run "$py" -I "$ahab/msg-sig-check.py" "$1" "$fx/srk0.pub"; }
impcheck() { run "$py" -I "$ahab/key-import-check.py" check "$1" "$keys/mksk.hex" "$keys/raw.bin"; }

sigcheck "$fx/key_exchange_req.msg"
check "key_exchange_req signature verifies" 0 "msg-sig-check: valid"
run "$py" -I "$ahab/msg-sig-check.py" "$fx/key_exchange_req.msg" "$keys/srk1.pub"
check "key_exchange_req does not verify under SRK 1" 1 "invalid signature"
impcheck "$fx/key_import.tlv"
check "key_import CMAC valid and the wrapped key unwraps" 0 "CMAC valid, wrapped key unwraps to the raw key"

# u8 <file> <offset> / u16 <file> <offset>: unsigned byte, little-endian 16-bit.
u8() { od -An -tu1 -j "$2" -N 1 "$1" | tr -d ' '; }
u16() { echo $(($(u8 "$1" "$2") + $(u8 "$1" $(($2 + 1))) * 256)); }
# flip <src> <offset> <dst>: a copy of src with the byte at offset inverted.
flip() {
	cp "$1" "$3"
	printf '%b' "\\0$(printf '%03o' $((255 - $(u8 "$1" "$2"))))" | dd of="$3" bs=1 seek="$2" conv=notrunc 2>/dev/null
}

# key_exchange_req: offsets from its own headers (container header byte 12 is
# the signature block; block +8 is the signature, an 8-byte header then r || s).
msg="$fx/key_exchange_req.msg"
msize=$(wc -c <"$msg")
block=$(u16 "$msg" 12)
sig=$((block + $(u16 "$msg" $((block + 8)))))
if [ "$(u16 "$msg" 1)" -eq "$msize" ] && [ $((sig + 8 + 96)) -le "$msize" ]; then
	pass "key_exchange_req length field and signature offset fit ($msize bytes, signature at $sig)"
else
	fail "key_exchange_req layout" "size $msize, header length $(u16 "$msg" 1), signature at $sig"
fi
flip "$msg" $((sig + 8 + 10)) "$TMP_ROOT/m-sig.bin"
sigcheck "$TMP_ROOT/m-sig.bin"
check "key_exchange_req: flipped signature byte (r) fails" 1 "invalid signature"
flip "$msg" $((sig + 8 + 48 + 10)) "$TMP_ROOT/m-sig-s.bin"
sigcheck "$TMP_ROOT/m-sig-s.bin"
check "key_exchange_req: flipped signature byte (s) fails" 1 "invalid signature"
flip "$msg" $((16 + (block - 16) / 2)) "$TMP_ROOT/m-body.bin"
sigcheck "$TMP_ROOT/m-body.bin"
check "key_exchange_req: flipped message body byte fails" 1 "invalid signature"
flip "$msg" 1 "$TMP_ROOT/m-len.bin"
sigcheck "$TMP_ROOT/m-len.bin"
check "key_exchange_req: flipped container length field fails" 1 "invalid signature"
flip "$msg" 12 "$TMP_ROOT/m-blk.bin"
sigcheck "$TMP_ROOT/m-blk.bin"
check "key_exchange_req: flipped signature block offset fails" nonzero

# key_import: the wrapped-key TLV (40-byte value for a 32-byte key, RFC 3394)
# is followed by the signature TLV (2-byte tag and length, 16-byte CMAC).
blob="$fx/key_import.tlv"
bsize=$(wc -c <"$blob")
wrapped=$((bsize - 18 - 40))
if [ "$(u8 "$blob" $((wrapped - 1)))" -eq 40 ] && [ "$(u8 "$blob" $((bsize - 17)))" -eq 16 ]; then
	pass "key_import length fields: wrapped key 40 bytes at $wrapped, CMAC 16 bytes"
else
	fail "key_import layout" "size $bsize"
fi
flip "$blob" $((bsize - 1)) "$TMP_ROOT/b-cmac.bin"
impcheck "$TMP_ROOT/b-cmac.bin"
check "key_import: flipped CMAC byte fails" 1 "CMAC mismatch"
flip "$blob" $((wrapped + 10)) "$TMP_ROOT/b-wrapped.bin"
impcheck "$TMP_ROOT/b-wrapped.bin"
check "key_import: flipped wrapped-key byte fails" 1 "CMAC mismatch"
flip "$blob" $((wrapped - 1)) "$TMP_ROOT/b-len.bin"
impcheck "$TMP_ROOT/b-len.bin"
check "key_import: flipped wrapped-key length field fails" nonzero
flip "$blob" 0 "$TMP_ROOT/b-tag.bin"
impcheck "$TMP_ROOT/b-tag.bin"
check "key_import: flipped first TLV tag fails" 1 "CMAC mismatch"
# Another MK_SK (the label's raw-key value) must not check the committed blob.
od -An -tx1 -v "$keys/raw.bin" | tr -d ' \n' >"$TMP_ROOT/other.hex"
run "$py" -I "$ahab/key-import-check.py" check "$blob" "$TMP_ROOT/other.hex" "$keys/raw.bin"
check "key_import under another MK_SK fails" 1 "CMAC mismatch"

finish

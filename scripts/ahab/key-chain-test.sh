#!/usr/bin/env bash
# key-chain-test.sh runs the OEM key chain from key exchange to import on the
# host, with throwaway keys and the pinned SPSDK, against the host-only enclave
# double enclave-double.py: SPSDK builds a key_exchange_req and hands back the
# master key it derived, the message signature is checked, SPSDK wraps a test
# key under that master key, and the double derives the master key on its own
# side and accepts the blob only if the key matches. Four wrong inputs must be
# refused. It matches SPSDK with itself, not the vendor's specification of the
# enclave, and proves nothing about a device; nothing is sent to a device.
# No key, master key or shared secret is printed; they stay in the work
# directory, removed on exit.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
root=$(cd "$here/../.." && pwd -P)
FAMILY=mimx9596
REVISION=b0

die() {
	echo "key-chain-test: $*" >&2
	exit 1
}

venv=$("$here/spsdk-venv.sh")
nxpimage=$venv/bin/nxpimage
nxpcrypto=$venv/bin/nxpcrypto
py=$venv/bin/python

umask 077
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
case "$(cd "$work" && pwd -P)/" in "$root"/*) die "the work directory $work is inside the clone; set TMPDIR outside it" ;; esac

fails=0
ok() { echo "ok: $1"; }
bad() { echo "FAIL: $1" >&2; fails=$((fails + 1)); }

# Step 1: throwaway keys. The SRK set signs the message; oem is the OEM's
# exchange key; enclave is the double's own key (the stand-in for the device
# key); foreign is a key of neither.
keygen() { # keygen <curve> <name>
	"$nxpcrypto" key generate -k "$1" -o "$work/$2.pem" >/dev/null 2>"$work/keygen.log" ||
		{ tail -n 3 "$work/keygen.log" >&2; die "nxpcrypto key generate failed for $2"; }
}
for i in 0 1 2 3; do keygen secp384r1 "srk$i"; done
for k in oem enclave foreign; do keygen secp256r1 "$k"; done
echo "step 1: throwaway keys made"

# Step 2: the key_exchange_req. With oem_private_key and nxp_prod_ka_pub in the
# configuration SPSDK derives the master key while loading it; salt flag bit 0
# salts the derivation with the peer public key digest SPSDK writes into the
# message. The fields are the template's (nxpimage signed-msg get-template -m
# key_exchange_req) with test values only.
cat >"$work/msg.yaml" <<'EOF'
family: @FAMILY@
revision: @REVISION@
output: msg.bin
container_version: 2
srk_set: oem
used_srk_id: 0
srk_revoke_mask: 0
fuse_version: 0
sw_version: 0
check_all_signatures: default
signer: type=file;file_path=srk0.pem
srk_table:
  flag_ca: false
  hash_algorithm: default
  srk_array:
    - srk0.pem
    - srk1.pem
    - srk2.pem
    - srk3.pem
message:
  issue_date: 2026-11
  uuid: '00000000000000000000000000000000'
  flags: 0
  command:
    KEY_EXCHANGE_REQ:
      key_store_id: 0
      key_exchange_algorithm: ECDH HKDF SHA256 KEY IMPORT
      salt_flags: 1
      derived_key_grp: 0
      derived_key_size_bits: 256
      derived_key_type: OEM_IMPORT_MK_SK
      derived_key_lifetime: VOLATILE
      derived_key_usage:
        - Cache
        - Derive
      derived_key_permitted_algorithm: HKDF SHA256
      derived_key_lifecycle: CURRENT
      derived_key_id: 0
      private_key_id: 0
      oem_private_key: oem.pem
      nxp_prod_ka_pub: enclave.pub
EOF
cfg=$(<"$work/msg.yaml")
cfg=${cfg//@FAMILY@/$FAMILY}
cfg=${cfg//@REVISION@/$REVISION}
printf '%s\n' "$cfg" >"$work/msg.yaml"
# No -v: SPSDK logs the derived secrets at INFO.
(cd "$work" && "$nxpimage" signed-msg export -c msg.yaml) >"$work/export.log" 2>&1 ||
	{ tail -n 5 "$work/export.log" >&2; die "nxpimage signed-msg export failed"; }
[ -s "$work/msg.bin" ] || die "nxpimage signed-msg export wrote no msg.bin"
# SPSDK hands the master key back as the message object's oem_import_mk_sk
# attribute; the CLI export writes no key file. Read it by name so a rename in
# another SPSDK release fails here rather than silently.
(cd "$work" && "$py" -I -c '
import sys
from spsdk.image.ahab.signed_msg import SignedMessage
from spsdk.utils.config import Config
m = SignedMessage.load_from_config(Config.create_from_file(sys.argv[1])).signed_msg_container.message
mk = bytes(m.oem_import_mk_sk)
if len(mk) != 32 or not any(mk):
    sys.exit("no master key derived")
open(sys.argv[2], "w").write(mk.hex() + "\n")
' msg.yaml mk.hex) >"$work/mk.log" 2>&1 || { tail -n 3 "$work/mk.log" >&2; die "SPSDK handed back no master key"; }
echo "step 2: key exchange message built; SPSDK handed back the master key"

# Step 3: the message signature, checked independently of SPSDK.
sigcheck() { "$py" -I "$here/msg-sig-check.py" "$1" "$work/srk0.pub" >"$work/sigcheck.log" 2>&1; }
sigcheck "$work/msg.bin" || { tail -n 3 "$work/sigcheck.log" >&2; die "the message signature is not valid"; }
echo "step 3: message signature valid"

# Step 4: the key_import blob, the test key wrapped under a master key.
head -c 32 /dev/urandom >"$work/raw.bin"
sha256sum "$work/raw.bin" | cut -d ' ' -f 1 >"$work/want.hex"
blob() { # blob <master key hex file> <output name>
	cat >"$work/$2.yaml" <<'EOF'
family: @FAMILY@
revision: @REVISION@
output: @OUT@.bin
command:
  KEY_IMPORT:
    key_id: 0
    permitted_algorithm: CMAC
    key_usage:
      - Cache
      - Sign message
    key_type: AES
    key_size_bits: 256
    key_lifetime: ELE_KEY_IMPORT_PERSISTENT
    key_lifecycle: CURRENT
    oem_mk_sk_key_id: 0
    key_wrapping_algorithm: RFC3394
    signing_algorithm: CMAC
    import_key: raw.bin
    oem_import_mk_sk_key: '0x@MK@'
EOF
	local c
	c=$(<"$work/$2.yaml")
	c=${c//@FAMILY@/$FAMILY}
	c=${c//@REVISION@/$REVISION}
	c=${c//@OUT@/$2}
	c=${c//@MK@/$(tr -d '[:space:]' <"$1")}
	printf '%s\n' "$c" >"$work/$2.yaml"
	(cd "$work" && "$nxpimage" signed-msg tlv export -c "$2.yaml") >"$work/tlv.log" 2>&1 ||
		{ tail -n 5 "$work/tlv.log" >&2; die "nxpimage signed-msg tlv export failed for $2"; }
	[ -s "$work/$2.bin" ] || die "nxpimage signed-msg tlv export wrote no $2.bin"
}
blob "$work/mk.hex" import
# The made-up master key of key-import-test.sh (HKDF over the same ECDH with
# its own info string): a blob under it must not pass.
"$py" -I "$here/key-import-check.py" derive "$work/oem.pem" "$work/enclave.pub" >"$work/madeup.hex" 2>"$work/derive.log" ||
	{ tail -n 3 "$work/derive.log" >&2; die "key-import-check.py derive failed"; }
blob "$work/madeup.hex" madeup
echo "step 4: key_import blobs built"

# Step 5: the double. double <own key> <message> <OEM public key> <blob>
double() {
	rc=0
	"$py" -I "$here/enclave-double.py" "$work/$1" "$work/$2" "$work/$3" "$work/$4" "$work/want.hex" >"$work/double.log" 2>&1 || rc=$?
}
# refused <step> <what> [<note>]: the last double run refused at <step>.
refused() {
	if [ "$rc" -eq 1 ] && [[ $(<"$work/double.log") == *"refused at $1"* ]]; then
		ok "$2 refused at $1${3:-}"
	else
		tail -n 3 "$work/double.log" >&2
		bad "$2: double exit $rc, want a refusal at $1"
	fi
}
double enclave.pem msg.bin oem.pub import.bin
if [ "$rc" -eq 0 ]; then ok "the double recovers the test key"; else tail -n 3 "$work/double.log" >&2; bad "the double refused the chain (exit $rc)"; fi
double foreign.pem msg.bin oem.pub import.bin
refused cmac "foreign enclave key in the double's place"
double enclave.pem msg.bin foreign.pub import.bin
# The double compares the digest before it computes any shared secret.
refused digest "mismatched OEM public key" ", before any derivation"
double enclave.pem msg.bin oem.pub madeup.bin
refused cmac "blob under the made-up master key"
# The good blob with the signature item's tag octet changed (it ends with the
# signature TLV: tag, length 16, 16 bytes). The CMAC covers that octet, so a
# double without the tag check would refuse at cmac instead.
bsize=$(wc -c <"$work/import.bin")
cp "$work/import.bin" "$work/badtag.bin"
printf '%b' '\0135' | dd of="$work/badtag.bin" bs=1 seek=$((bsize - 18)) conv=notrunc 2>/dev/null
double enclave.pem msg.bin oem.pub badtag.bin
refused tlv "blob with a wrong signature tag"

# A flipped byte inside the signed payload: step 3 refuses it before the
# double runs.
u16() {
	local lo hi
	read -r lo hi < <(od -An -tu1 -j "$2" -N 2 "$1")
	echo $((lo + hi * 256))
}
size=$(wc -c <"$work/msg.bin")
block=$(u16 "$work/msg.bin" 12)
[ "$block" -gt 16 ] && [ "$block" -lt "$size" ] || die "implausible signature block offset $block (size $size)"
body_off=$((16 + (block - 16) / 2))
cp "$work/msg.bin" "$work/flipped.bin"
cur=$(od -An -tu1 -j "$body_off" -N 1 "$work/msg.bin" | tr -d ' ')
if [ "$cur" = 255 ]; then new='\000'; else new='\377'; fi
printf '%b' "$new" | dd of="$work/flipped.bin" bs=1 seek="$body_off" conv=notrunc 2>/dev/null
if sigcheck "$work/flipped.bin"; then bad "flipped signed byte accepted at step 3"; else ok "flipped signed byte refused at step 3"; fi
# A non-zero user fixed info digest (the payload's last 32 bytes, right before
# the signature block): SPSDK derives with the plaintext fixed info, which the
# message does not carry, so the double refuses the message.
cp "$work/msg.bin" "$work/fixedinfo.bin"
printf '%b' '\001' | dd of="$work/fixedinfo.bin" bs=1 seek=$((block - 1)) conv=notrunc 2>/dev/null
double enclave.pem fixedinfo.bin oem.pub import.bin
refused message "message with a non-zero user fixed info digest"

[ "$fails" -eq 0 ] || die "$fails FAILED"
echo "okp-chain-test: OK"

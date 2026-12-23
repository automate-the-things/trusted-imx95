#!/usr/bin/env bash
# okp-fixed-vectors-regen.sh [--check]: rebuild the fixed oem-key-provisioning
# vectors in test/fixtures/okp-msg with the pinned SPSDK (scripts/ahab/spsdk-venv.sh)
# from the deterministic test inputs of scripts/ahab/okp-fixed-keys.py.
#
#   (no argument)  write SPSDK's key_exchange_req.bin and key_import.bin as
#                  key_exchange_req.msg and key_import.tlv (no *.bin is tracked),
#                  and srk0.pub, into test/fixtures/okp-msg.
#   --check        rebuild into a temporary directory and compare with the
#                  committed fixtures; exit 1 when they differ. key_import.tlv and
#                  srk0.pub must be byte-identical (RFC 3394 wrapping and AES-CMAC
#                  are deterministic). key_exchange_req.msg must be identical
#                  outside the ECDSA r || s of its signature, which a random nonce
#                  makes differ on every build, and the rebuilt signature must
#                  verify (scripts/ahab/msg-sig-check.py).
#
# A pin bump that changes either layout makes --check fail. Needs SPSDK, so it
# stays out of the offline test (test/okp_fixed_vectors_test.sh);
# test/key_exchange_test.sh runs --check. Nothing is sent to a device.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
root=$(cd "$here/../.." && pwd -P)
fixtures=$root/test/fixtures/okp-msg
FAMILY=mimx9596
REVISION=b0

die() {
	echo "okp-fixed-vectors-regen: $*" >&2
	exit 1
}

mode="write"
case "${1:-}" in
"") ;;
--check) mode=check ;;
*) die "usage: okp-fixed-vectors-regen.sh [--check]" ;;
esac

venv=$("$here/spsdk-venv.sh")
nxpimage=$venv/bin/nxpimage
py=$venv/bin/python

umask 077
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
case "$(cd "$work" && pwd -P)/" in "$root"/*) die "the work directory $work is inside the clone; set TMPDIR outside it" ;; esac

"$py" -I "$here/okp-fixed-keys.py" "$work" || die "okp-fixed-keys.py failed"
mksk=$(<"$work/mksk.hex")

# The key_exchange_req configuration of scripts/ahab/key-exchange-test.sh.
cat >"$work/msg.yaml" <<EOF
family: $FAMILY
revision: $REVISION
output: key_exchange_req.bin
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
      salt_flags: 0
      derived_key_grp: 0
      derived_key_size_bits: 256
      derived_key_type: AES
      derived_key_lifetime: PERSISTENT
      derived_key_usage:
        - Cache
        - Derive
      derived_key_permitted_algorithm: HKDF SHA256
      derived_key_lifecycle: CURRENT
      derived_key_id: 0
      private_key_id: 0
      input_peer_public_key_digest: '0x0000000000000000000000000000000000000000000000000000000000000000'
      input_user_fixed_info: '0x00000000000000000000000000000000'
EOF

# The key_import configuration of scripts/ahab/key-import-test.sh.
cat >"$work/tlv.yaml" <<EOF
family: $FAMILY
revision: $REVISION
output: key_import.bin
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
    oem_import_mk_sk_key: '0x$mksk'
EOF

(cd "$work" && "$nxpimage" signed-msg export -c msg.yaml) >"$work/export.log" 2>&1 ||
	{ tail -n 5 "$work/export.log" >&2; die "nxpimage signed-msg export failed"; }
(cd "$work" && "$nxpimage" signed-msg tlv export -c tlv.yaml) >"$work/tlv-export.log" 2>&1 ||
	{ tail -n 5 "$work/tlv-export.log" >&2; die "nxpimage signed-msg tlv export failed"; }
[ -s "$work/key_exchange_req.bin" ] && [ -s "$work/key_import.bin" ] || die "SPSDK wrote no output"
"$py" -I "$here/msg-sig-check.py" "$work/key_exchange_req.bin" "$work/srk0.pub" >/dev/null ||
	die "the rebuilt key_exchange_req.bin does not verify"
"$py" -I "$here/key-import-check.py" check "$work/key_import.bin" "$work/mksk.hex" "$work/raw.bin" >/dev/null ||
	die "the rebuilt key_import.bin does not check"

if [ "$mode" = write ]; then
	mkdir -p "$fixtures"
	cp "$work/key_exchange_req.bin" "$fixtures/key_exchange_req.msg"
	cp "$work/key_import.bin" "$fixtures/key_import.tlv"
	cp "$work/srk0.pub" "$fixtures/srk0.pub"
	chmod 0644 "$fixtures/key_exchange_req.msg" "$fixtures/key_import.tlv" "$fixtures/srk0.pub"
	echo "okp-fixed-vectors-regen: wrote $fixtures"
	exit 0
fi

fails=0
for pair in key_import.bin:key_import.tlv srk0.pub:srk0.pub; do
	f=${pair#*:}
	if cmp -s "$work/${pair%%:*}" "$fixtures/$f"; then echo "ok: $f byte-identical"; else echo "FAIL: $f differs" >&2; fails=$((fails + 1)); fi
done
# u16 <file> <offset>: little-endian 16-bit value.
u16() {
	local lo hi
	read -r lo hi < <(od -An -tu1 -j "$2" -N 2 "$1")
	echo $((lo + hi * 256))
}
msg=$work/key_exchange_req.bin
old=$fixtures/key_exchange_req.msg
block=$(u16 "$msg" 12)
sig=$((block + $(u16 "$msg" $((block + 8)))))
rs=$((sig + 8)) # r || s, 96 bytes for P-384
size=$(wc -c <"$msg")
if [ "$size" -ne "$(wc -c <"$old")" ]; then
	echo "FAIL: key_exchange_req.msg size $size, committed $(wc -c <"$old")" >&2
	fails=$((fails + 1))
elif cmp -s <(head -c "$rs" "$msg") <(head -c "$rs" "$old") &&
	cmp -s <(tail -c +$((rs + 97)) "$msg") <(tail -c +$((rs + 97)) "$old"); then
	echo "ok: key_exchange_req.msg identical outside the signature r || s (bytes $rs..$((rs + 95)))"
else
	echo "FAIL: key_exchange_req.msg differs outside the signature" >&2
	fails=$((fails + 1))
fi
[ "$fails" -eq 0 ] || die "$fails differ: rerun without --check and review the new fixtures"
echo "okp-fixed-vectors-regen: OK"

# shellcheck shell=bash
# okp-msg-config.sh: sourced by key-exchange-test.sh, key-import-test.sh and
# okp-fixed-vectors-regen.sh, so the exercises and the fixed vectors of
# test/fixtures/okp-msg are built from one configuration of each message, and
# by key-chain-test.sh for its key_import configuration (its key_exchange_req
# is another one). Also sourced by srk-denylist-regen.sh and srk-hash-check.sh
# for the configuration that holds an SRK table only.
# Sets OKP_FAMILY and OKP_REVISION for the messages, SRK_TABLE_FAMILY and
# SRK_TABLE_REVISION for the SRK table, and defines okp_key_exchange_req_config(),
# okp_key_import_config() and srk_table_config(), and the byte helpers u16()
# and flip_byte() that the four message scripts read and tamper their messages
# with; runs nothing. Test values only.

# shellcheck disable=SC2034 # read by the scripts that source this file
OKP_FAMILY=mimx9596
# shellcheck disable=SC2034
OKP_REVISION=b0
# The values of srk_table_config() alone.
SRK_TABLE_FAMILY=mimx9596
SRK_TABLE_REVISION=b0

# u16 <file> <offset>: print the little-endian 16-bit value at <offset>.
u16() {
	local lo hi
	read -r lo hi < <(od -An -tu1 -j "$2" -N 2 "$1")
	echo $((lo + hi * 256))
}

# flip_byte <source> <offset> <target>: copy <source> to <target> with the byte
# at <offset> set to 0xff, or to 0x00 when it already is 0xff.
flip_byte() {
	local cur new='\377'
	cur=$(od -An -tu1 -j "$2" -N 1 "$1" | tr -d ' ')
	if [ "$cur" = 255 ]; then new='\000'; fi
	cp "$1" "$3"
	printf '%b' "$new" | dd of="$3" bs=1 seek="$2" conv=notrunc 2>/dev/null
}

# okp_key_exchange_req_config <signer pem> <output name>: print the
# key_exchange_req configuration (nxpimage signed-msg export -c). The fields
# are the template's (nxpimage signed-msg get-template -m key_exchange_req)
# with test values only; the SRK table is srk0.pem..srk3.pem of the work
# directory.
okp_key_exchange_req_config() {
	cat <<EOF
family: $OKP_FAMILY
revision: $OKP_REVISION
output: $2
container_version: 2
srk_set: oem
used_srk_id: 0
srk_revoke_mask: 0
fuse_version: 0
sw_version: 0
check_all_signatures: default
signer: type=file;file_path=$1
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
}

# okp_key_import_config <output name> <MK_SK hex>: print the key_import
# configuration (nxpimage signed-msg tlv export -c). The key to import is
# raw.bin of the work directory; <MK_SK hex> has no 0x prefix.
okp_key_import_config() {
	cat <<EOF
family: $OKP_FAMILY
revision: $OKP_REVISION
output: $1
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
    oem_import_mk_sk_key: '0x$2'
EOF
}

# srk_table_config <signer file> <pub|pem>: print an AHAB configuration
# without images, whose SRK table is srk0..srk3 with that suffix, for
# srk-hash.py. All files are in the work directory.
srk_table_config() {
	cat <<EOF
family: $SRK_TABLE_FAMILY
revision: $SRK_TABLE_REVISION
target_memory: standard
output: unused.bin
containers:
  - container:
      srk_set: oem
      used_srk_id: 0
      srk_revoke_mask: '0x00'
      fuse_version: 0
      sw_version: 0
      signer: type=file;file_path=$1
      images: []
      srk_table:
        srk_array:
          - srk0.$2
          - srk1.$2
          - srk2.$2
          - srk3.$2
EOF
}

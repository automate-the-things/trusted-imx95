#!/usr/bin/env bash
# Offline checks of the image's OP-TEE production set (#315): both OP-TEE
# bbappends take the shared inc, its hardening set carries every production
# flag (the mbedTLS self-test and the enclave ECC and RSA drivers off included)
# and no CFG_INSECURE, and its conf.mk gate refuses a generated conf.mk with the
# self-test or one of the drivers on or unset.
set -u
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

odir=$ROOT/platform-image/recipes-security/optee
flags=$odir/optee-ftpm-flags.inc

# incval NAME: the quoted value of an inc assignment NAME = "...".
incval() {
	local l
	while IFS= read -r l || [ -n "$l" ]; do
		case $l in "$1 = \""*\") l=${l#*\"}; printf '%s\n' "${l%\"}"; return 0 ;; esac
	done <"$flags"
	return 1
}
# has_word LIST WORD: WORD is one of the space-separated words of LIST.
has_word() { case " $1 " in *" $2 "*) return 0 ;; esac; return 1; }
not_has_prefix() { case " $1 " in *" $2"*) return 1 ;; esac; return 0; }
requires_inc() {
	local l
	while IFS= read -r l || [ -n "$l" ]; do
		[ "$l" = 'require recipes-security/optee/optee-ftpm-flags.inc' ] && return 0
	done <"$1"
	return 1
}

for b in optee-os_%.bbappend optee-os-tadevkit_%.bbappend; do
	expect "$b requires the shared OP-TEE flags inc" requires_inc "$odir/$b"
done

hard=$(incval TRUSTED_IMX95_OPTEE_HARDENING || true)
gate=$(incval TRUSTED_IMX95_OPTEE_CONF_REQUIRED || true)
for f in CFG_TEE_CORE_DEBUG=n CFG_CORE_ASLR=y CFG_CORE_STACK_PROTECTOR_STRONG=y \
	CFG_TA_STACK_PROTECTOR_STRONG=y CFG_ENABLE_EMBEDDED_TESTS=n \
	CFG_TA_MBEDTLS_SELF_TEST=n CFG_WITH_SOFTWARE_PRNG=y \
	CFG_IMX_ELE_ECC_DRV=n CFG_IMX_ELE_RSA_DRV=n; do
	expect "the hardening set carries $f" has_word "$hard" "$f"
done
expect "the hardening set carries no CFG_INSECURE" not_has_prefix "$hard" CFG_INSECURE=
for f in CFG_ENABLE_EMBEDDED_TESTS=n CFG_TEE_CORE_EMBED_INTERNAL_TESTS=n CFG_TA_MBEDTLS_SELF_TEST=n \
	CFG_IMX_ELE_ECC_DRV=n CFG_IMX_ELE_RSA_DRV=n; do
	expect "the conf.mk gate requires $f" has_word "$gate" "$f"
done
expect "the conf.mk gate carries no CFG_INSECURE" not_has_prefix "$gate" CFG_INSECURE=

# conf_check DIR: run the inc's conf.mk check on DIR/conf.mk, reefs selection.
conf_check() {
	local l body='' on=0
	while IFS= read -r l || [ -n "$l" ]; do
		[ "$l" = 'trusted_imx95_optee_conf_check() {' ] && on=1
		[ "$on" = 1 ] && body+="$l"$'\n'
		[ "$on" = 1 ] && [ "$l" = '}' ] && break
	done <"$flags"
	[ -n "$body" ] || return 2
	(
		# The body reads these through eval, and calls bbfatal.
		# shellcheck disable=SC2329
		bbfatal() { echo "bbfatal: $*"; exit 1; }
		# shellcheck disable=SC2034
		B=$1 TRUSTED_IMX95_OPTEE_CONF_REQUIRED=$gate TRUSTED_IMX95_FTPM_NV=reefs
		# shellcheck disable=SC2034
		TRUSTED_IMX95_OPTEE_NV_CONF=$(incval 'TRUSTED_IMX95_FTPM_NV_CONF[reefs]' || true)
		eval "$body"
		trusted_imx95_optee_conf_check
	)
}
# mkconf NAME LINE...: a conf.mk fixture in $TMP_ROOT/NAME.
mkconf() {
	local d=$TMP_ROOT/$1
	shift
	mkdir -p "$d"
	printf '%s\n' "$@" >"$d/conf.mk"
}
base=(CFG_ENABLE_EMBEDDED_TESTS=n CFG_TEE_CORE_EMBED_INTERNAL_TESTS=n
	CFG_REE_FS=y CFG_RPMB_FS=n CFG_REE_FS_INTEGRITY_RPMB=n CFG_INSECURE=y)
base_ele=("${base[@]}" CFG_TA_MBEDTLS_SELF_TEST=n)
base+=(CFG_IMX_ELE_ECC_DRV=n CFG_IMX_ELE_RSA_DRV=n)
conf_passes() { conf_check "$TMP_ROOT/$1" >/dev/null; }
conf_refused() {
	local out
	out=$(conf_check "$TMP_ROOT/$1") && return 1
	case $out in *"$2"*) return 0 ;; esac
	echo "$out"
	return 1
}
mkconf good "${base[@]}" CFG_TA_MBEDTLS_SELF_TEST=n
expect "a production conf.mk passes the gate" conf_passes good
mkconf selftest-on "${base[@]}" CFG_TA_MBEDTLS_SELF_TEST=y
expect "a conf.mk with the mbedTLS self-test on is refused" conf_refused selftest-on \
	"CFG_TA_MBEDTLS_SELF_TEST=y, a production OP-TEE needs CFG_TA_MBEDTLS_SELF_TEST=n"
mkconf selftest-unset "${base[@]}"
expect "a conf.mk without CFG_TA_MBEDTLS_SELF_TEST is refused" conf_refused selftest-unset \
	"CFG_TA_MBEDTLS_SELF_TEST=<unset>, a production OP-TEE needs CFG_TA_MBEDTLS_SELF_TEST=n"
mkconf selftest-last "${base[@]}" CFG_TA_MBEDTLS_SELF_TEST=n CFG_TA_MBEDTLS_SELF_TEST=y
expect "a conf.mk whose last self-test line is y is refused" conf_refused selftest-last \
	"CFG_TA_MBEDTLS_SELF_TEST=y, a production OP-TEE needs"
# The enclave ECC and RSA drivers: each one on, or missing, with the other off.
for p in "ECC RSA" "RSA ECC"; do
	d=CFG_IMX_ELE_${p% *}_DRV o=CFG_IMX_ELE_${p#* }_DRV
	mkconf "$d-on" "${base_ele[@]}" "$o=n" "$d=y"
	expect "a conf.mk with $d on is refused" conf_refused "$d-on" \
		"$d=y, a production OP-TEE needs $d=n"
	mkconf "$d-unset" "${base_ele[@]}" "$o=n"
	expect "a conf.mk without $d is refused" conf_refused "$d-unset" \
		"$d=<unset>, a production OP-TEE needs $d=n"
done

finish

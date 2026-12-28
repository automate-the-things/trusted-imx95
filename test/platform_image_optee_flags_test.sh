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

# The measured-boot event log at a build-time address: off as committed, set in
# one place, and any value but off and on refused.
ev=TRUSTED_IMX95_OPTEE_EVENT_LOG
# lines_with TEXT: how many lines of the inc start with TEXT.
lines_with() {
	local l n=0
	while IFS= read -r l || [ -n "$l" ]; do
		case $l in "$1"*) n=$((n + 1)) ;; esac
	done <"$flags"
	echo "$n"
}
# ev_eval VALUE: what the inc's EXTRA_OEMAKE line of the event log adds for a
# selection of VALUE, evaluated with stand-ins for BitBake's d and bb.
ev_eval() {
	python3 -I - "$flags" "$1" <<'EOF'
import re
import sys

text = open(sys.argv[1], encoding="utf-8").read()
name = "TRUSTED_IMX95_OPTEE_EVENT_LOG"
line = re.findall(r'^EXTRA_OEMAKE \+= "\$\{@(.*%s.*)\}"$' % name, text, re.M)
if len(line) != 1:
    sys.exit("%d event-log lines on EXTRA_OEMAKE" % len(line))


class D:
    flags = dict(re.findall(r'^%s_FLAGS\[(\w+)\] = "(.*)"$' % name, text, re.M))

    def getVar(self, var):
        return sys.argv[2] if var == name else None

    def getVarFlag(self, var, flag):
        return self.flags.get(flag) if var == name + "_FLAGS" else None


class BB:
    def fatal(self, *args):
        sys.exit("bb.fatal: " + "".join(args))


print(eval(line[0], {"d": D(), "bb": BB()}))
EOF
}
ev_adds() { [ "$(ev_eval "$1" 2>&1)" = "$2" ]; }
ev_words="CFG_DT=n CFG_CORE_TPM_EVENT_LOG=y CFG_TPM_LOG_BASE_ADDR=0x8A300000 CFG_TPM_MAX_LOG_SIZE=0x1000"
expect "the event log is off" [ "$(incval "$ev" || echo unset)" = off ]
expect "the event log is selected on one line only, with =" [ "$(lines_with "$ev ") $(lines_with "$ev = ") $(lines_with "$ev:")" = "1 1 0" ]
expect "the event log has two sets, off and on" [ "$(lines_with "${ev}_FLAGS")" = 2 ]
expect "event log off: OP-TEE's make call takes no further word" ev_adds off ""
expect "event log on: OP-TEE's make call takes its four words" ev_adds on "$ev_words"
for v in yes ON 1 ""; do
	expect "an event-log selection of '$v' stops the build" ev_adds "$v" "bb.fatal: $ev must be off or on, not $v"
done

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

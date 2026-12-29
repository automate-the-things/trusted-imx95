#!/usr/bin/env bash
# Offline checks of the image's OP-TEE production set (#315): both OP-TEE
# bbappends take the shared inc, its hardening set carries every production
# flag (the mbedTLS self-test and the enclave ECC and RSA drivers off included)
# and no CFG_INSECURE, and its conf.mk gate refuses a generated conf.mk with the
# self-test or one of the drivers on or unset, or without a setting of the event
# log. The fTPM TA takes the same event-log selection, with a buffer that holds
# the whole log.
set -u
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

odir=$ROOT/platform-image/recipes-security/optee
flags=$odir/optee-ftpm-flags.inc
ftpm_bb=$odir/optee-ftpm_4.10.0.bb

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

# The measured-boot event log at a build-time address: on as committed, set in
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
# ev_eval FILE VAR SET VALUE: what the line VAR = "${@...}" of FILE gives for a
# selection of VALUE, with the inc's flag sets SET[...], evaluated with
# stand-ins for BitBake's d and bb.
ev_eval() {
	python3 -I - "$flags" "$@" <<'EOF'
import re
import sys

inc, path, var, flag_set, value = sys.argv[1:]
name = "TRUSTED_IMX95_OPTEE_EVENT_LOG"
line = re.findall(r'^%s = "\$\{@(.*)\}"$' % var, open(path, encoding="utf-8").read(), re.M)
if len(line) != 1:
    sys.exit("%d lines set %s" % (len(line), var))


class D:
    flags = dict(re.findall(r'^%s\[(\w+)\] = "(.*)"$' % flag_set, open(inc, encoding="utf-8").read(), re.M))

    def getVar(self, wanted):
        return value if wanted == name else None

    def getVarFlag(self, wanted, flag):
        return self.flags.get(flag) if wanted == flag_set else None


class BB:
    def fatal(self, *args):
        sys.exit("bb.fatal: " + "".join(args))


print(eval(line[0], {"d": D(), "bb": BB()}))
EOF
}
core_adds() { [ "$(ev_eval "$flags" "${ev}_CONF" "${ev}_FLAGS" "$1" 2>&1)" = "$2" ]; }
ta_adds() { [ "$(ev_eval "$ftpm_bb" FTPM_TA_EVENT_LOG_FLAGS TRUSTED_IMX95_FTPM_EVENT_LOG_FLAGS "$1" 2>&1)" = "$2" ]; }
# line_of FILE LINE: the number of the one line of FILE that is LINE.
line_of() {
	local l n=0 at=
	while IFS= read -r l || [ -n "$l" ]; do
		n=$((n + 1))
		[ "$l" != "$2" ] || at+="$n"
	done <"$1"
	echo "${at:-0}"
}
# word_value LIST NAME: the value of the word NAME=value of LIST.
word_value() {
	local w
	for w in $1; do
		case $w in "$2="*) printf '%s\n' "${w#*=}"; return 0 ;; esac
	done
	return 1
}
ev_words="CFG_DT=n CFG_CORE_TPM_EVENT_LOG=y CFG_TPM_LOG_BASE_ADDR=0x8A300000 CFG_TPM_MAX_LOG_SIZE=0x1000"
ta_words="CFG_TA_MEASURED_BOOT=y CFG_TA_EVENT_LOG_SIZE=4096"
expect "the event log is on" [ "$(incval "$ev" || echo unset)" = on ]
expect "the event log is selected on one line only, with =" [ "$(lines_with "$ev ") $(lines_with "$ev = ") $(lines_with "$ev:")" = "1 1 0" ]
expect "the event log has two sets, off and on" [ "$(lines_with "${ev}_FLAGS")" = 2 ]
expect "the fTPM TA has two event-log sets, off and on" [ "$(lines_with TRUSTED_IMX95_FTPM_EVENT_LOG_FLAGS)" = 2 ]
expect "OP-TEE's make call takes the selected event-log set" [ "$(line_of "$flags" "EXTRA_OEMAKE += \"\${${ev}_CONF}\"")" -gt 0 ]
expect "event log off: OP-TEE's make call takes no further word" core_adds off ""
expect "event log on: OP-TEE's make call takes its four words" core_adds on "$ev_words"
expect "event log off: the fTPM TA's make call takes no further word" ta_adds off ""
expect "event log on: the fTPM TA's make call takes measured boot and the buffer size" ta_adds on "$ta_words"
for v in yes ON 1 ""; do
	expect "an event-log selection of '$v' stops the build" core_adds "$v" "bb.fatal: $ev must be off or on, not $v"
	expect "an event-log selection of '$v' stops the fTPM TA's build" ta_adds "$v" "bb.fatal: $ev must be off or on, not $v"
done
# log_fits LOG BUFFER: the TA's buffer holds a log of LOG bytes.
log_fits() { [[ "$1" =~ ^0x[0-9A-Fa-f]+$ && "$2" =~ ^[1-9][0-9]*$ ]] && [ "$2" -ge "$(($1))" ]; }
log_max=$(word_value "$(incval "${ev}_FLAGS[on]" || true)" CFG_TPM_MAX_LOG_SIZE || true)
ta_max=$(word_value "$(incval 'TRUSTED_IMX95_FTPM_EVENT_LOG_FLAGS[on]' || true)" CFG_TA_EVENT_LOG_SIZE || true)
expect "the fTPM TA's log buffer holds the whole event log of OP-TEE" log_fits "$log_max" "$ta_max"
# The TA recipe takes the selection from the inc and sets none itself. The inc's
# own make flags, meant for OP-TEE, end before the TA's. The recipe clears no
# postfunc, so one added by the inc or a class still runs.
ta_req=$(line_of "$ftpm_bb" 'require recipes-security/optee/optee-ftpm-flags.inc')
ta_make=$(line_of "$ftpm_bb" "EXTRA_OEMAKE = \"TA_DEV_KIT_DIR=\${STAGING_INCDIR}/optee/export-user_ta \\")
ta_add=$(line_of "$ftpm_bb" "                \${FTPM_TA_EVENT_LOG_FLAGS} \\")
expect "the fTPM TA's recipe requires the shared OP-TEE flags inc" [ "$ta_req" -gt 0 ]
sets_no_postfuncs() { local l; while IFS= read -r l || [ -n "$l" ]; do case $l in *"[postfuncs]"*) return 1 ;; esac; done <"$1"; }
expect "the fTPM TA's recipe sets no postfuncs of its own" sets_no_postfuncs "$ftpm_bb"
expect "the fTPM TA's recipe sets its own make flags after the inc" [ "$ta_make" -gt "$ta_req" ]
expect "the fTPM TA's make flags take the event-log set" [ "$ta_add" -gt "$ta_make" ]
sets_no_selector() {
	local l
	while IFS= read -r l || [ -n "$l" ]; do
		case $l in "$ev"* | TRUSTED_IMX95_FTPM_EVENT_LOG* | *CFG_TA_MEASURED_BOOT=* | *CFG_TA_EVENT_LOG_SIZE=*) return 1 ;; esac
	done <"$1"
}
expect "the fTPM TA's recipe sets no event-log selection or flag of its own" sets_no_selector "$ftpm_bb"

# conf_check DIR: run the inc's conf.mk check on DIR/conf.mk, reefs selection,
# for the recipe ck_pn, the event-log selection ck_ev and the deploy directory
# ck_deploy.
ck_pn=optee-os-tadevkit ck_ev=on ck_deploy=$TMP_ROOT/deploy-none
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
		B=$1 TRUSTED_IMX95_OPTEE_CONF_REQUIRED=$gate TRUSTED_IMX95_FTPM_NV=reefs \
			PN=$ck_pn DEPLOY_DIR_IMAGE=$ck_deploy TRUSTED_IMX95_OPTEE_EVENT_LOG=$ck_ev \
			TRUSTED_IMX95_OPTEE_EVENT_LOG_CONF=$(incval "${ev}_FLAGS[$ck_ev]" || true) \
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
no_key=("${base[@]}")
base+=(CFG_RPMB_WRITE_KEY=n CFG_RPMB_TESTKEY=n)
read -ra ev_list <<<"$ev_words"
no_log=("${base[@]}" CFG_TA_MBEDTLS_SELF_TEST=n CFG_IMX_ELE_ECC_DRV=n CFG_IMX_ELE_RSA_DRV=n)
base+=("${ev_list[@]}")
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
# The RPMB key settings: each one on, or missing, with the other off.
for p in "WRITE_KEY TESTKEY" "TESTKEY WRITE_KEY"; do
	d=CFG_RPMB_${p% *} o=CFG_RPMB_${p#* }
	key_rest=("${no_key[@]}" "${ev_list[@]}" CFG_TA_MBEDTLS_SELF_TEST=n CFG_IMX_ELE_ECC_DRV=n CFG_IMX_ELE_RSA_DRV=n "$o=n")
	mkconf "$d-on" "${key_rest[@]}" "$d=y"
	expect "a conf.mk with $d on is refused" conf_refused "$d-on" "$d=y, the reefs NV storage needs $d=n"
	mkconf "$d-unset" "${key_rest[@]}"
	expect "a conf.mk without $d is refused" conf_refused "$d-unset" "$d=<unset>, the reefs NV storage needs $d=n"
done
# The event log: every setting of the selected set, in the generated conf.mk.
for w in "${ev_list[@]}"; do
	n=${w%%=*} left=()
	for x in "${ev_list[@]}"; do [ "$x" = "$w" ] || left+=("$x"); done
	mkconf "log-no-$n" "${no_log[@]}" "${left[@]}"
	expect "a conf.mk without $n is refused while the event log is on" conf_refused "log-no-$n" \
		"$n=<unset>, the event log needs $w"
	mkconf "log-bad-$n" "${no_log[@]}" "${ev_list[@]}" "$n=0x2"
	expect "a conf.mk whose last $n line differs is refused while the event log is on" conf_refused "log-bad-$n" \
		"$n=0x2, the event log needs $w"
done
ck_ev=off
mkconf log-off "${no_log[@]}"
expect "event log off: a conf.mk without the event log's settings passes the gate" conf_passes log-off
ck_ev=on
# optee-os links only a TA of its own event-log selection. The TA dev kit is
# built before the TA, so its check reads no statement.
deploy() { # deploy NAME [LINE]: a deploy directory, with the TA's statement LINE
	ck_deploy=$TMP_ROOT/deploy-$1
	mkdir -p "$ck_deploy/optee-ftpm"
	[ $# = 1 ] || printf '%s\n' "$2" >"$ck_deploy/optee-ftpm/ftpm-measured-boot"
}
ck_pn=optee-os
deploy on "ftpm-measured-boot: on"
expect "event log on: optee-os takes a TA built with measured boot" conf_passes good
ck_ev=off
expect "event log off: optee-os refuses a TA built with measured boot" conf_refused log-off \
	"ftpm-measured-boot: on, but OP-TEE is built with $ev=off"
deploy off "ftpm-measured-boot: off"
expect "event log off: optee-os takes a TA built without measured boot" conf_passes log-off
ck_ev=on
expect "event log on: optee-os refuses a TA built without measured boot" conf_refused good \
	"ftpm-measured-boot: off, but OP-TEE is built with $ev=on"
deploy none
expect "optee-os refuses a TA that deployed no measured-boot statement" conf_refused good \
	"optee-ftpm deployed no measured-boot statement"
deploy empty
: >"${ck_deploy:?}/optee-ftpm/ftpm-measured-boot"
expect "optee-os refuses a TA whose measured-boot statement is empty" conf_refused good \
	"<empty>, but OP-TEE is built with $ev=on"
deploy two "ftpm-measured-boot: on"$'\n'"ftpm-measured-boot: off"
expect "optee-os refuses a TA whose statement has a second line" conf_refused good \
	"but OP-TEE is built with $ev=on"
# The TA recipe requires the inc and has no conf.mk of OP-TEE; every other
# recipe without one is refused.
mkdir -p "$TMP_ROOT/no-conf"
ck_pn=optee-ftpm
expect "the check returns at once in the fTPM TA's recipe" conf_passes no-conf
for ck_pn in optee-os optee-os-tadevkit optee-other; do
	expect "$ck_pn without a conf.mk is refused" conf_refused no-conf "OP-TEE wrote no conf.mk"
done

# The normal world cannot write the log before the fTPM replays it: every byte
# is in the secure agent's DDR grant, whose rights are secure-only, and in no DDR
# grant of the normal world's agent or of the M7.
log_base=$(word_value "$(incval "${ev}_FLAGS[on]" || true)" CFG_TPM_LOG_BASE_ADDR || true)
# log_protected BASE SIZE AP_S AP_NS M7: judged on these three grant lists.
log_protected() {
	local first=$(($1)) last=$(($1 + $2 - 1)) f l b e in_s=0 sec=0 n own=1
	for f in "$3" "$4" "$5"; do
		n=0
		while IFS= read -r l || [ -n "$l" ]; do
			[ "$own" = 0 ] || [ "$l" != "EXEC: perm=sec_rwx" ] || sec=1
			[[ "$l" =~ ^DDR[[:space:]] ]] || continue
			[[ "$l" =~ begin=(0x[0-9A-Fa-f]+),\ end=(0x[0-9A-Fa-f]+) ]] || { echo "$f: unread grant: $l"; return 1; }
			b=$((BASH_REMATCH[1])) e=$((BASH_REMATCH[2])) n=$((n + 1))
			if [ "$own" = 1 ]; then
				[[ "$l" =~ ^DDR\ EXEC, ]] && [ "$b" -le "$first" ] && [ "$last" -le "$e" ] && in_s=1
			elif [ "$b" -le "$last" ] && [ "$first" -le "$e" ]; then
				echo "$f: reaches the log: $l"
				return 1
			fi
		done <"$f"
		[ "$n" -gt 0 ] || { echo "$f: no DDR grant"; return 1; }
		own=0
	done
	[ "$in_s$sec" = 11 ] || { echo "the log is not in a secure-only grant"; return 1; }
}
log_open() { ! log_protected "$@" >/dev/null; }
sm=$ROOT/system-manager
ap_s=$sm/ap-s-grants.txt ap_ns=$sm/ap-ns-grants.txt m7=$sm/m7-grants.txt
expect "only the secure world can write the event log" log_protected "$log_base" "$log_max" "$ap_s" "$ap_ns" "$m7"
expect "negative: a log in the normal world's memory" log_open 0x90000000 "$log_max" "$ap_s" "$ap_ns" "$m7"
expect "negative: a log that runs past the secure grant" log_open 0x8DFFF000 0x2000 "$ap_s" "$ap_ns" "$m7"
printf '%s\n' "EXEC: perm=rwx" "DDR EXEC, begin=0x08A000000, end=0x08DFFFFFF" >"$TMP_ROOT/open-s"
expect "negative: a secure grant that is not secure-only" log_open "$log_base" "$log_max" "$TMP_ROOT/open-s" "$ap_ns" "$m7"
printf '%s\n' "DDR EXEC, begin=0x08A300000, end=0x08A300FFF" >"$TMP_ROOT/wide"
expect "negative: a normal-world grant over the log" log_open "$log_base" "$log_max" "$ap_s" "$TMP_ROOT/wide" "$m7"
expect "negative: an M7 grant over the log" log_open "$log_base" "$log_max" "$ap_s" "$ap_ns" "$TMP_ROOT/wide"
printf '%s\n' "DDR ALL" >"$TMP_ROOT/unread"
expect "negative: a grant that cannot be read" log_open "$log_base" "$log_max" "$ap_s" "$TMP_ROOT/unread" "$m7"
: >"$TMP_ROOT/none"
expect "negative: a list without a DDR grant" log_open "$log_base" "$log_max" "$ap_s" "$TMP_ROOT/none" "$m7"

finish

#!/usr/bin/env bash
# Tests for scripts/sm-scmi-check.sh: the M7 agent's SCMI permissions in the
# generated config_scmi.h, with numeric identifiers resolved from the tree's
# #define lines, against system-manager/m7-scmi.txt.
#
# Every header and definition file is written at run time under a mktemp
# directory, in the shape of the pinned imx-sm tree: configs/<config>/,
# devices/<device>/sm/dev_sm_*.h, devices/<device>/drivers/fsl_*.h and
# boards/<board>/sm/brd_sm_*.h. No vendor file is read or committed.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
chk=$root/scripts/sm-scmi-check.sh
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

pass=0 fail=0
ok() {
	pass=$((pass + 1))
	echo "ok   $1"
}
bad() {
	fail=$((fail + 1))
	echo "FAIL $1" >&2
}

# The M7 record of a generated header. Lines are given as arguments, one
# permission each, without the trailing ", \".
# shellcheck disable=SC1003 # the trailing backslashes are the header's own

scmi_h() {
	local f=$1
	shift
	{
		printf '%s\n' '#ifndef CONFIG_SCMI_H' '#define CONFIG_SCMI_H' ''
		printf '%s\n' '/*--------------------------------------------------------------------------*/'
		printf '%s\n' '/* SCMI AGENT0 Config (M7)                                                  */'
		printf '%s\n' '/*--------------------------------------------------------------------------*/'
		printf '%s\n' '' '/*! Config for SCMI agent 0 */' '#define SM_SCMI_AGNT0_CONFIG \' '    { \'
		printf '%s\n' '        .name = "M7", \' '        .scmiInst = 0U, \' '        .domId = 4U, \'
		local l
		for l in "$@"; do
			printf '        %s, \\\n' "$l"
		done
		printf '%s\n' '    }' ''
		printf '%s\n' '/*--------------------------------------------------------------------------*/'
		printf '%s\n' '/* SCMI AGENT1 Config (AP-S)                                                */'
		printf '%s\n' '/*--------------------------------------------------------------------------*/'
		printf '%s\n' '' '#define SM_SCMI_AGNT1_CONFIG \' '    { \' '        .name = "AP-S", \'
		printf '%s\n' '        .clkPerms[DEV_SM_CLK_LPUART7] = SM_SCMI_PERM_ALL, \'
		printf '%s\n' '        .pdPerms[DEV_SM_PD_WAKEUP] = SM_SCMI_PERM_ALL, \'
		printf '%s\n' '        .sysPerms = SM_SCMI_PERM_ALL, \' '    }' '' '#endif'
	} >"$f"
}

m7_lines=(
	'.clkPerms[DEV_SM_CLK_CAN1] = SM_SCMI_PERM_ALL'
	'.clkPerms[DEV_SM_CLK_LPUART3] = SM_SCMI_PERM_ALL'
	'.ctrlPerms[BRD_SM_CTRL_BUTTON] = SM_SCMI_PERM_NOTIFY'
	'.faultPerms[DEV_SM_FAULT_SW0] = SM_SCMI_PERM_NONE'
	'.fusaPerms = SM_SCMI_PERM_ALL'
	'.lmmPerms[2] = SM_SCMI_PERM_ALL'
	'.pdPerms[DEV_SM_PD_M7] = SM_SCMI_PERM_ALL'
	'.perfPerms[DEV_SM_PERF_M7] = SM_SCMI_PERM_ALL'
	'.sysPerms = SM_SCMI_PERM_ALL'
)

# mk_tree <dir>: a fake tree whose config "fake" builds the M7 record above.
mk_tree() {
	local t=$1
	mkdir -p "$t/configs/fake" "$t/devices/MIMX95/sm" "$t/devices/MIMX95/drivers" "$t/boards/fakeboard/sm"
	# shellcheck disable=SC2016 # make's $(...), not the shell's
	printf '%s\n' 'GEN_CONFIG_VER ?= 3U' 'BOARD ?= fakeboard' '' \
		'include ./devices/MIMX95/sm/Makefile' 'include ./boards/$(BOARD)/sm/Makefile' >"$t/configs/fake/config.mak"
	printf '%s\n' '#define CLOCK_NUM_SRC                       41UL' \
		'#define CLOCK_ROOT_CAN1                     3U' \
		'#define CLOCK_ROOT_LPUART3                  17U' \
		'#define CLOCK_ROOT_LPUART7                  21U' >"$t/devices/MIMX95/drivers/fsl_clock.h"
	printf '%s\n' '#define PWR_MIX_SLICE_IDX_M7            17U' \
		'#define PWR_MIX_SLICE_IDX_WAKEUP        22U' >"$t/devices/MIMX95/drivers/fsl_power.h"
	printf '%s\n' '#define DEV_SM_CLK_CAN1     (CLOCK_ROOT_CAN1 + CLOCK_NUM_SRC)     /*!< 44: CAN1 root */' \
		'#define DEV_SM_CLK_LPUART3  (CLOCK_ROOT_LPUART3 + CLOCK_NUM_SRC)  /*!< 58: LPUART3 root */' \
		'#define DEV_SM_CLK_LPUART7  (CLOCK_ROOT_LPUART7 + CLOCK_NUM_SRC)  /*!< 62: LPUART7 root */' \
		>"$t/devices/MIMX95/sm/dev_sm_clock.h"
	printf '%s\n' '#define DEV_SM_PD_M7      PWR_MIX_SLICE_IDX_M7      /*!< 17: M7 */' \
		'#define DEV_SM_PD_WAKEUP  PWR_MIX_SLICE_IDX_WAKEUP  /*!< 22: WAKEUP */' >"$t/devices/MIMX95/sm/dev_sm_power.h"
	printf '%s\n' '#define DEV_SM_PERF_M7      3U   /*!< M7 domain */' >"$t/devices/MIMX95/sm/dev_sm_perf.h"
	printf '%s\n' '#define DEV_SM_NUM_CTRL  7UL' >"$t/devices/MIMX95/sm/dev_sm_control.h"
	printf '%s\n' '#define DEV_SM_FAULT_SW0            22U' >"$t/devices/MIMX95/sm/dev_sm_fault.h"
	printf '%s\n' '#define BRD_SM_CTRL_BUTTON      (DEV_SM_NUM_CTRL + 4U)  /*!< button */' \
		>"$t/boards/fakeboard/sm/brd_sm_control.h"
	scmi_h "$t/configs/fake/config_scmi.h" "${m7_lines[@]}"
}

want_print='clock DEV_SM_CLK_CAN1 44 ALL
clock DEV_SM_CLK_LPUART3 58 ALL
misc BRD_SM_CTRL_BUTTON 11 NOTIFY
fusa - - ALL
lmm 2 2 ALL
power DEV_SM_PD_M7 17 ALL
perf DEV_SM_PERF_M7 3 ALL
system - - ALL'

# run <name> <want rc> <want text> <args...>: rc and a fixed string in the output.
run() {
	local name=$1 want_rc=$2 want_txt=$3 rc=0
	shift 3
	bash "$chk" "$@" >"$work/out" 2>&1 || rc=$?
	if [ "$rc" != "$want_rc" ]; then
		bad "$name: rc=$rc, want $want_rc"
		sed -n '1,5p' "$work/out" >&2
		return
	fi
	if [ -n "$want_txt" ] && ! LC_ALL=C grep -F -q -- "$want_txt" "$work/out"; then
		bad "$name: output lacks '$want_txt'"
		sed -n '1,5p' "$work/out" >&2
		return
	fi
	ok "$name"
}

[ -f "$chk" ] || {
	echo "FAIL scripts/sm-scmi-check.sh does not exist" >&2
	exit 1
}

# 1. A pass: --print lists the M7's permissions with resolved numbers, the
#    NONE line and the other agent's lines left out; the check accepts it.
t=$work/t1
mk_tree "$t"
rc=0
bash "$chk" --print "$t" fake >"$work/print" 2>"$work/err" || rc=$?
body=$(LC_ALL=C grep -F -v '#' "$work/print" | LC_ALL=C grep -F -v -x '' || true)
if [ "$rc" = 0 ] && [ "$body" = "$want_print" ]; then
	ok "--print lists the M7 record with numeric identifiers"
else
	bad "--print: rc=$rc"
	diff <(printf '%s\n' "$want_print") <(printf '%s\n' "$body") >&2 || true
fi
cp "$work/print" "$work/m7-scmi.txt"
run "a matching manifest passes" 0 "sm-scmi-check: OK" "$t" fake "$work/m7-scmi.txt"

# Comments, blank lines and order do not matter in the manifest.
{
	echo '# reordered'
	echo
	printf '%s\n' "$want_print" | sort -r
} >"$work/reordered.txt"
run "order, comments and blank lines are ignored" 0 "sm-scmi-check: OK" "$t" fake "$work/reordered.txt"

# 2. An added clock permission is an unlisted line.
t=$work/t2
mk_tree "$t"
scmi_h "$t/configs/fake/config_scmi.h" "${m7_lines[@]}" '.clkPerms[DEV_SM_CLK_LPUART7] = SM_SCMI_PERM_ALL'
run "an added clock permission fails" 1 "unlisted: clock DEV_SM_CLK_LPUART7 62 ALL" "$t" fake "$work/m7-scmi.txt"

# 3. A dropped power-domain permission is a missing line.
t=$work/t3
mk_tree "$t"
lines=()
for l in "${m7_lines[@]}"; do
	case $l in .pdPerms*) ;; *) lines+=("$l") ;; esac
done
scmi_h "$t/configs/fake/config_scmi.h" "${lines[@]}"
run "a dropped power-domain permission fails" 1 "missing: power DEV_SM_PD_M7 17 ALL" "$t" fake "$work/m7-scmi.txt"

# 4. A changed number: the slice index under DEV_SM_PD_M7 moves.
t=$work/t4
mk_tree "$t"
printf '%s\n' '#define PWR_MIX_SLICE_IDX_M7            18U' \
	'#define PWR_MIX_SLICE_IDX_WAKEUP        22U' >"$t/devices/MIMX95/drivers/fsl_power.h"
run "a changed number fails" 1 "number of power DEV_SM_PD_M7 is 18, manifest 17" "$t" fake "$work/m7-scmi.txt"

# A changed permission fails too.
t=$work/t4b
mk_tree "$t"
lines=()
for l in "${m7_lines[@]}"; do
	case $l in .perfPerms*) lines+=('.perfPerms[DEV_SM_PERF_M7] = SM_SCMI_PERM_PRIV') ;; *) lines+=("$l") ;; esac
done
scmi_h "$t/configs/fake/config_scmi.h" "${lines[@]}"
run "a changed permission fails" 1 "permission of perf DEV_SM_PERF_M7 is PRIV, manifest ALL" "$t" fake "$work/m7-scmi.txt"

# 5. An unreadable header fails closed, in both modes.
t=$work/t5
mk_tree "$t"
rm "$t/configs/fake/config_scmi.h"
run "a missing header fails" 1 "cannot read config_scmi.h" "$t" fake "$work/m7-scmi.txt"
run "a missing header fails --print" 1 "cannot read config_scmi.h" --print "$t" fake
mkdir "$t/configs/fake/config_scmi.h"
run "a directory in place of the header fails" 1 "cannot read config_scmi.h" "$t" fake "$work/m7-scmi.txt"

# Fail closed on what cannot be resolved or read.
t=$work/t6
mk_tree "$t"
scmi_h "$t/configs/fake/config_scmi.h" "${m7_lines[@]}" '.clkPerms[DEV_SM_CLK_NOWHERE] = SM_SCMI_PERM_ALL'
run "an undefined identifier fails" 1 "cannot resolve DEV_SM_CLK_NOWHERE" --print "$t" fake

t=$work/t7
mk_tree "$t"
printf '%s\n' '#define DEV_SM_PERF_M7      4U' >>"$t/devices/MIMX95/sm/dev_sm_perf.h"
run "two definitions of one identifier fail" 1 "DEV_SM_PERF_M7 is defined twice" --print "$t" fake

t=$work/t8
mk_tree "$t"
scmi_h "$t/configs/fake/config_scmi.h" "${m7_lines[@]}" '.widgetPerms[DEV_SM_PERF_M7] = SM_SCMI_PERM_ALL'
run "an unknown permission field fails" 1 "unknown permission field widgetPerms" --print "$t" fake

# m7-scmi.txt has one line per protocol and identifier, so one protocol and
# identifier comes from one grant only: two fields of one protocol, or one
# field twice, granting the same key fail in every mode.
twice_lines=()
for l in "${m7_lines[@]}"; do
	[ "$l" = '.faultPerms[DEV_SM_FAULT_SW0] = SM_SCMI_PERM_NONE' ] && l='.faultPerms[DEV_SM_FAULT_SW0] = SM_SCMI_PERM_ALL'
	twice_lines+=("$l")
done
t=$work/t12
mk_tree "$t"
scmi_h "$t/configs/fake/config_scmi.h" "${twice_lines[@]}" '.fusaPerms[DEV_SM_FAULT_SW0] = SM_SCMI_PERM_ALL'
want="the M7 record grants fusa DEV_SM_FAULT_SW0 twice (faultPerms and fusaPerms); m7-scmi.txt has one line per protocol and identifier"
run "one identifier under two fields of one protocol fails" 1 "$want" "$t" fake "$work/m7-scmi.txt"
run "one identifier under two fields of one protocol fails --print" 1 "$want" --print "$t" fake
run "one identifier under two fields of one protocol fails --sources" 1 "$want" --sources "$t" fake

t=$work/t13
mk_tree "$t"
scmi_h "$t/configs/fake/config_scmi.h" "${m7_lines[@]}" '.faultPerms = SM_SCMI_PERM_ALL'
want="the M7 record grants fusa - twice (fusaPerms and faultPerms)"
run "two scalar grants of one protocol fail" 1 "$want" "$t" fake "$work/m7-scmi.txt"
run "two scalar grants of one protocol fail --print" 1 "$want" --print "$t" fake

t=$work/t14
mk_tree "$t"
scmi_h "$t/configs/fake/config_scmi.h" "${m7_lines[@]}" '.clkPerms[DEV_SM_CLK_CAN1] = SM_SCMI_PERM_ALL'
want="the M7 record grants clock DEV_SM_CLK_CAN1 twice (clkPerms and clkPerms)"
run "one field granting one identifier twice fails" 1 "$want" "$t" fake "$work/m7-scmi.txt"
run "one field granting one identifier twice fails --print" 1 "$want" --print "$t" fake

t=$work/t15
mk_tree "$t"
scmi_h "$t/configs/fake/config_scmi.h" "${m7_lines[@]}" '.gprPerms[1] = SM_SCMI_PERM_ALL' '.rtcPerms[1] = SM_SCMI_PERM_ALL'
want="the M7 record grants bbm 1 twice (gprPerms and rtcPerms)"
run "two literal indexes of one protocol fail" 1 "$want" "$t" fake "$work/m7-scmi.txt"
run "two literal indexes of one protocol fail --print" 1 "$want" --print "$t" fake

# A NONE grant makes no manifest line, so the same identifier under a second
# field of the protocol passes.
t=$work/t16
mk_tree "$t"
scmi_h "$t/configs/fake/config_scmi.h" "${m7_lines[@]}" '.fusaPerms[DEV_SM_FAULT_SW0] = SM_SCMI_PERM_ALL'
run "one identifier granted once next to a NONE grant passes --print" 0 "fusa DEV_SM_FAULT_SW0 22 ALL" --print "$t" fake
cp "$work/out" "$work/m7-scmi-t16.txt"
run "one identifier granted once next to a NONE grant passes" 0 "sm-scmi-check: OK" "$t" fake "$work/m7-scmi-t16.txt"

# A field indexes one object space: two identifier names of one field that
# resolve to one number grant one wire object twice, and fail in every mode.
t=$work/t17
mk_tree "$t"
printf '%s\n' '#define DEV_SM_CLK_CAN1_ALIAS  DEV_SM_CLK_CAN1' >>"$t/devices/MIMX95/sm/dev_sm_clock.h"
scmi_h "$t/configs/fake/config_scmi.h" "${m7_lines[@]}" '.clkPerms[DEV_SM_CLK_CAN1_ALIAS] = SM_SCMI_PERM_ALL'
want="the M7 record grants clkPerms number 44 twice (DEV_SM_CLK_CAN1 and DEV_SM_CLK_CAN1_ALIAS)"
run "an alias of a granted identifier under one field fails" 1 "$want" "$t" fake "$work/m7-scmi.txt"
run "an alias of a granted identifier under one field fails --print" 1 "$want" --print "$t" fake
run "an alias of a granted identifier under one field fails --sources" 1 "$want" --sources "$t" fake

# A literal index and a name of the same number, in either order.
t=$work/t18
mk_tree "$t"
printf '%s\n' '#define DEV_SM_LMM_TWO  2U' >"$t/devices/MIMX95/sm/dev_sm_lmm.h"
scmi_h "$t/configs/fake/config_scmi.h" "${m7_lines[@]}" '.lmmPerms[DEV_SM_LMM_TWO] = SM_SCMI_PERM_ALL'
want="the M7 record grants lmmPerms number 2 twice (2 and DEV_SM_LMM_TWO)"
run "a literal index and a name of one number fail" 1 "$want" "$t" fake "$work/m7-scmi.txt"
run "a literal index and a name of one number fail --print" 1 "$want" --print "$t" fake
scmi_h "$t/configs/fake/config_scmi.h" "${m7_lines[@]}" '.clkPerms[044] = SM_SCMI_PERM_ALL'
want="the M7 record grants clkPerms number 44 twice (DEV_SM_CLK_CAN1 and 044)"
run "a name and a literal index of one number fail" 1 "$want" "$t" fake "$work/m7-scmi.txt"

# Fields that share a protocol index different object spaces: one number
# under rtcPerms and buttonPerms (both bbm, as in the real manifest) passes.
t=$work/t19
mk_tree "$t"
printf '%s\n' '#define DEV_SM_RTC_BBNSM  0U' '#define DEV_SM_BUTTON_0   0U' >"$t/devices/MIMX95/sm/dev_sm_bbm.h"
scmi_h "$t/configs/fake/config_scmi.h" "${m7_lines[@]}" \
	'.rtcPerms[DEV_SM_RTC_BBNSM] = SM_SCMI_PERM_PRIV' '.buttonPerms[DEV_SM_BUTTON_0] = SM_SCMI_PERM_NOTIFY'
run "one number under two fields of one protocol passes --print" 0 "bbm DEV_SM_BUTTON_0 0 NOTIFY" --print "$t" fake
cp "$work/out" "$work/m7-scmi-t19.txt"
run "one number under two fields of one protocol passes" 0 "sm-scmi-check: OK" "$t" fake "$work/m7-scmi-t19.txt"

# An alias #define that no grant uses changes nothing.
t=$work/t20
mk_tree "$t"
printf '%s\n' '#define DEV_SM_CLK_CAN1_ALIAS  DEV_SM_CLK_CAN1' >>"$t/devices/MIMX95/sm/dev_sm_clock.h"
run "an unused alias passes --print" 0 "clock DEV_SM_CLK_CAN1 44 ALL" --print "$t" fake
run "an unused alias passes" 0 "sm-scmi-check: OK" "$t" fake "$work/m7-scmi.txt"

t=$work/t9
mk_tree "$t"
scmi_h "$t/configs/fake/config_scmi.h"
no_m7=$(LC_ALL=C grep -F -v 'SCMI AGENT0' "$t/configs/fake/config_scmi.h")
printf '%s\n' "$no_m7" >"$t/configs/fake/config_scmi.h"
run "a header without the M7 record fails" 1 "no M7 agent record" --print "$t" fake

t=$work/t10
mk_tree "$t"
run "a missing manifest fails" 1 "cannot read nothere.txt" "$t" fake "$work/nothere.txt"
run "no manifest in check mode is a usage error" 1 "usage:" "$t" fake

# --sources names the file and line of every definition a number rests on.
run "--sources cites each definition" 0 \
	"clock DEV_SM_CLK_CAN1 DEV_SM_CLK_CAN1=devices/MIMX95/sm/dev_sm_clock.h:1 CLOCK_ROOT_CAN1=devices/MIMX95/drivers/fsl_clock.h:2 CLOCK_NUM_SRC=devices/MIMX95/drivers/fsl_clock.h:1" \
	--sources "$work/t1" fake

# Every --sources line names every definition its number rests on, also when an
# earlier identifier already resolved one of them: the second clock shares
# CLOCK_NUM_SRC with the first, DEV_SM_PD_M7 is listed in two fields, and
# DEV_SM_PERF_X reaches PERF_BASE twice but names it once.
t=$work/t11
mk_tree "$t"
printf '%s\n' '#define PERF_BASE           1U' \
	'#define PERF_A              (PERF_BASE + 1U)' \
	'#define PERF_B              (PERF_BASE + 2U)' \
	'#define DEV_SM_PERF_X       (PERF_A + PERF_B)' >>"$t/devices/MIMX95/sm/dev_sm_perf.h"
scmi_h "$t/configs/fake/config_scmi.h" "${m7_lines[@]}" \
	'.perfPerms[DEV_SM_PD_M7] = SM_SCMI_PERM_ALL' \
	'.perfPerms[DEV_SM_PERF_X] = SM_SCMI_PERM_ALL'
rc=0
bash "$chk" --sources "$t" fake >"$work/sources" 2>&1 || rc=$?
d=devices/MIMX95
missing=""
for want in \
	"clock DEV_SM_CLK_CAN1 DEV_SM_CLK_CAN1=$d/sm/dev_sm_clock.h:1 CLOCK_ROOT_CAN1=$d/drivers/fsl_clock.h:2 CLOCK_NUM_SRC=$d/drivers/fsl_clock.h:1" \
	"clock DEV_SM_CLK_LPUART3 DEV_SM_CLK_LPUART3=$d/sm/dev_sm_clock.h:2 CLOCK_ROOT_LPUART3=$d/drivers/fsl_clock.h:3 CLOCK_NUM_SRC=$d/drivers/fsl_clock.h:1" \
	"power DEV_SM_PD_M7 DEV_SM_PD_M7=$d/sm/dev_sm_power.h:1 PWR_MIX_SLICE_IDX_M7=$d/drivers/fsl_power.h:1" \
	"perf DEV_SM_PD_M7 DEV_SM_PD_M7=$d/sm/dev_sm_power.h:1 PWR_MIX_SLICE_IDX_M7=$d/drivers/fsl_power.h:1" \
	"perf DEV_SM_PERF_X DEV_SM_PERF_X=$d/sm/dev_sm_perf.h:5 PERF_A=$d/sm/dev_sm_perf.h:3 PERF_BASE=$d/sm/dev_sm_perf.h:2 PERF_B=$d/sm/dev_sm_perf.h:4"; do
	LC_ALL=C grep -F -x -q -- "$want" "$work/sources" || missing+="
  $want"
done
if [ "$rc" = 0 ] && [ -z "$missing" ]; then
	ok "--sources cites shared and cached definitions on every line"
else
	bad "--sources with shared definitions: rc=$rc, lines missing:$missing"
	sed -n '1,12p' "$work/sources" >&2
fi

# The committed manifest is well formed: four fields a line, numbers decimal.
n=0
while IFS= read -r l || [ -n "$l" ]; do
	case $l in '' | '#'*) continue ;; esac
	n=$((n + 1))
	read -r _ name num perm extra <<<"$l"
	if [ -n "${extra:-}" ] || [ -z "${perm:-}" ] || ! [[ $num =~ ^([0-9]+|-)$ ]] || ! [[ $perm =~ ^[A-Z_]+$ ]]; then
		bad "system-manager/m7-scmi.txt: malformed line: $l"
	fi
done <"$root/system-manager/m7-scmi.txt"
if [ "$n" -gt 0 ]; then ok "system-manager/m7-scmi.txt has $n well-formed lines"; else bad "system-manager/m7-scmi.txt is empty"; fi

echo "sm_scmi_check_test: $pass passed, $fail failed"
[ "$fail" = 0 ]

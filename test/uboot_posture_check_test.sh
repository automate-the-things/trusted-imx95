#!/usr/bin/env bash
# scripts/uboot-posture-check.py: the closed-device posture of a U-Boot build
# (docs/boot-container/architecture.md, Product U-Boot), reported from its
# configuration and default environment. Every fixture is written here, into
# the suite's temp dir; none is committed. U-Boot's ${var} references are
# fixture text, kept unexpanded in single quotes.
# shellcheck disable=SC2016
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

CHK="$ROOT/scripts/uboot-posture-check.py"
T=$TMP_ROOT

# fx <name> <line...>: write the lines, one per line, to $T/<name>.
fx() {
	local name=$1
	shift
	printf '%s\n' "$@" >"$T/$name"
}

# An EVK-like resolved .config: stored environment in MMC, ENV_OVERWRITE,
# default bootdelay, CMD_FUSE and fastboot on, bootflow scan in the boot command.
fx evk.config \
	'#' '# Automatically generated file; DO NOT EDIT.' '#' '' \
	'CONFIG_ENV_IS_NOWHERE=y' 'CONFIG_ENV_IS_IN_MMC=y' 'CONFIG_ENV_OVERWRITE=y' \
	'# CONFIG_ENV_APPEND is not set' 'CONFIG_CMDLINE=y' 'CONFIG_BOOTDELAY=2' \
	'CONFIG_BOOTCOMMAND="bootflow scan -lb; run bsp_bootcmd"' \
	'CONFIG_CMD_FUSE=y' 'CONFIG_CMD_FASTBOOT=y' 'CONFIG_BOOTMETH_EXTLINUX=y'

# Every item at its closing value; absent bools are off in a resolved .config.
CLOSED_LINES=(
	'CONFIG_ENV_IS_NOWHERE=y' 'CONFIG_ENV_WRITEABLE_LIST=y' \
	'CONFIG_ENV_FLAGS_LIST_STATIC="bootcount:dw"' 'CONFIG_ENV_APPEND=y' \
	'CONFIG_ENV_ACCESS_IGNORE_FORCE=y' '# CONFIG_ENV_OVERWRITE is not set' \
	'# CONFIG_CMDLINE is not set' 'CONFIG_BOOTDELAY=-2' 'CONFIG_AUTOBOOT_KEYED=y' \
	'CONFIG_AUTOBOOT_ENCRYPTION=y' 'CONFIG_SILENT_CONSOLE=y' \
	'CONFIG_AHAB_BOOT=y')
fx closed.config "${CLOSED_LINES[@]}" 'CONFIG_BOOTCOMMAND="auth_cntr ${cntr_addr}"'
# The same, with a boot command that runs an environment variable.
fx run_bsp.config "${CLOSED_LINES[@]}" 'CONFIG_BOOTCOMMAND="run bsp_bootcmd"'

run python3 "$CHK" "$T/evk.config"
check "EVK-like config: the open items are OPEN, report mode exits 0" 0 \
	"OPEN ENV_IS_IN_* got=ENV_IS_IN_MMC want=none(ENV_IS_NOWHERE-only) (§5.1, owner Q2)" \
	"OPEN ENV_OVERWRITE got=y want=n (§5.1, owner Q2)" \
	"OPEN BOOTDELAY got=2 want=-2 (§5.2, owner Q3)" \
	"OPEN CMD_FUSE got=y want=n (§5.3, owner Q4)" \
	"OPEN CMD_FASTBOOT got=y want=n (§5.3, owner Q4)" \
	'OPEN BOOTCOMMAND got="bootflow scan -lb; run bsp_bootcmd"' \
	"OPEN BOOTMETH_EXTLINUX got=y" \
	"CLOSED CMD_GO got=n want=n (§5.3, owner Q4)" \
	"SUMMARY uboot-posture: "
run python3 "$CHK" --strict "$T/evk.config"
check "EVK-like config: --strict exits 1" 1 "SUMMARY uboot-posture: "

run python3 "$CHK" "$T/closed.config"
check "closing config: every item CLOSED" 0 \
	"CLOSED ENV_IS_IN_* got=none" "CLOSED ENV_FLAGS_LIST_STATIC got=bootcount:dw" \
	"CLOSED AUTOBOOT_KEYED+AUTOBOOT_ENCRYPTION got=y+y" \
	"CLOSED SILENT_CONSOLE|DISABLE_CONSOLE got=y+n" \
	"SUMMARY uboot-posture: 23 closed, 0 open, 0 unknown"
run python3 "$CHK" --strict "$T/closed.config"
check "closing config: --strict exits 0" 0 "SUMMARY uboot-posture: 23 closed, 0 open, 0 unknown"

fx evk_defconfig 'CONFIG_ENV_IS_IN_MMC=y' 'CONFIG_CMD_FUSE=y' '# CONFIG_CMD_GO is not set'
run python3 "$CHK" --defconfig "$T/evk_defconfig"
check "--defconfig: WARN line, absent symbols UNKNOWN, explicit values kept" 0 \
	"WARN unresolved: Kconfig defaults not applied" \
	"UNKNOWN CMD_MEMORY got=absent want=n" "UNKNOWN BOOTDELAY got=unset" \
	"UNKNOWN ENV_WRITEABLE_LIST got=absent" "OPEN CMD_FUSE got=y" \
	"CLOSED CMD_GO got=n" "OPEN ENV_IS_IN_* got=ENV_IS_IN_MMC"
fx empty_defconfig '# nothing set'
run python3 "$CHK" --defconfig "$T/empty_defconfig"
check "--defconfig: no ENV_IS_IN_* listed is UNKNOWN, not CLOSED" 0 \
	"UNKNOWN ENV_IS_IN_* got=none" "SUMMARY uboot-posture: 0 closed, 0 open, 23 unknown"
run python3 "$CHK" "$T/empty_defconfig"
check "the same file as a resolved .config: absent bools are off" 0 \
	"CLOSED CMDLINE got=n" "OPEN ENV_APPEND got=n" "UNKNOWN BOOTDELAY got=unset"

# Default environments, with the sec_boot default under #ifdef CONFIG_AHAB_BOOT
# as the NXP boards write it.
fx bootflow_first.env \
	'#ifdef CONFIG_AHAB_BOOT' 'sec_boot=yes' '#else' 'sec_boot=no' '#endif' \
	'bootcmd=bootflow scan -lb; run bsp_bootcmd' \
	'bsp_bootcmd=if test ${sec_boot} = yes; then' \
	$'\tbooti ${cntr_addr};' $'\telse' $'\tbooti ${loadaddr} - ${fdt_addr};' $'\tfi'
fx ahab_first.env \
	'/* a comment */' '#ifdef CONFIG_AHAB_BOOT' 'sec_boot=yes' '#else' 'sec_boot=no' '#endif' \
	'bootcmd=run bsp_bootcmd' \
	'bsp_bootcmd=if test ${sec_boot} = yes; then' \
	$'\trun auth_os;' $'\telse' $'\treset;' $'\tfi' 'auth_os=booti ${cntr_addr}'

run python3 "$CHK" --env "$T/bootflow_first.env" "$T/evk.config"
check "env: bootflow scan before bsp_bootcmd is OPEN; sec_boot=no without AHAB_BOOT" 0 \
	"OPEN env:sec_boot got=no want=yes (§5.1, owner Q2)" \
	"OPEN env:bootcmd-order got=bootflow-first(bootcmd) want=AHAB-path-first (§5.3, owner Q4)" \
	"OPEN env:raw-boot got=bsp_bootcmd want=none (§5.3, owner Q4)"
run python3 "$CHK" --env "$T/ahab_first.env" "$T/closed.config"
check "env: AHAB path first, sec_boot=yes, no raw boot is CLOSED" 0 \
	"CLOSED env:sec_boot got=yes" \
	"CLOSED env:bootcmd-order got=ahab-first(bootcmd>bsp_bootcmd>auth_os)" \
	"CLOSED env:raw-boot got=none" \
	"SUMMARY uboot-posture: 26 closed, 0 open, 0 unknown"

# A script sourced before the sec_boot test is an unauthenticated path too.
fx script_first.env 'sec_boot=yes' 'bsp_bootcmd=if run loadbootscript; then run bootscript; fi;' \
	$'\tif test ${sec_boot} = yes; then run auth_os; fi' \
	'loadbootscript=fatload mmc 0:1 ${loadaddr} ${script}' 'bootscript=echo Running; source' \
	'auth_os=booti ${cntr_addr}'
run python3 "$CHK" --env "$T/script_first.env" "$T/run_bsp.config"
check "env: bootcmd from CONFIG_BOOTCOMMAND, a sourced script first is OPEN" 0 \
	"OPEN env:bootcmd-order got=source-first(CONFIG_BOOTCOMMAND>bsp_bootcmd>bootscript)"

# A condition naming sec_boot authenticates nothing: the script it sources
# is the first boot path, and --strict refuses it.
fx sec_boot_cond.env 'sec_boot=yes' \
	'bootcmd=if test ${sec_boot} = yes; then source ${loadaddr}; fi'
run python3 "$CHK" --strict --env "$T/sec_boot_cond.env" "$T/closed.config"
check "env: a sec_boot test before source is source-first, --strict exits 1" 1 \
	"OPEN env:bootcmd-order got=source-first(bootcmd) want=AHAB-path-first" \
	"SUMMARY uboot-posture: 25 closed, 1 open, 0 unknown"
# Loading to ${cntr_addr} or setting a variable from it authenticates nothing either.
fx cntr_mention.env 'sec_boot=yes' \
	'bootcmd=setenv img ${cntr_addr}; fatload mmc 0:1 ${cntr_addr} os.cntr; bootflow scan -lb; run auth_os' \
	'auth_os=auth_cntr ${cntr_addr}'
run python3 "$CHK" --env "$T/cntr_mention.env" "$T/closed.config"
check "env: a load or setenv naming cntr_addr is walked past" 0 \
	"OPEN env:bootcmd-order got=bootflow-first(bootcmd)"
# auth_cntr is the AHAB path.
fx auth_cntr.env 'sec_boot=yes' \
	'bootcmd=if test ${sec_boot} = yes; then run auth_os; else reset; fi' \
	'auth_os=auth_cntr ${cntr_addr}'
run python3 "$CHK" --strict --env "$T/auth_cntr.env" "$T/closed.config"
check "env: auth_cntr after a sec_boot test, else reset, is ahab-first" 0 \
	"CLOSED env:bootcmd-order got=ahab-first(bootcmd>auth_os)" \
	"SUMMARY uboot-posture: 26 closed, 0 open, 0 unknown"

# Every branch of an if is walked: authentication in one branch closes
# nothing for the others, and an if without else may run past it.
fx then_auth.env 'sec_boot=yes' \
	'bootcmd=if test ${mode} = safe; then auth_cntr ${cntr_addr}; else source ${loadaddr}; fi'
run python3 "$CHK" --strict --env "$T/then_auth.env" "$T/closed.config"
check "env: auth_cntr in then, source in else is source-first, --strict exits 1" 1 \
	"OPEN env:bootcmd-order got=source-first(bootcmd)" "SUMMARY uboot-posture: 25 closed, 1 open, 0 unknown"
fx elif_auth.env 'sec_boot=yes' \
	'bootcmd=if test ${mode} = a; then auth_cntr ${cntr_addr}; elif test ${mode} = b; then source ${loadaddr}; else reset; fi'
run python3 "$CHK" --strict --env "$T/elif_auth.env" "$T/closed.config"
check "env: source in an elif branch is source-first, --strict exits 1" 1 \
	"OPEN env:bootcmd-order got=source-first(bootcmd)"
fx no_else.env 'sec_boot=yes' 'bootcmd=if test ${sec_boot} = yes; then auth_cntr ${cntr_addr}; fi'
run python3 "$CHK" --strict --env "$T/no_else.env" "$T/closed.config"
check "env: auth_cntr under an if without else is UNKNOWN, --strict exits 1" 1 \
	"UNKNOWN env:bootcmd-order got=ahab-first(bootcmd)" "SUMMARY uboot-posture: 25 closed, 0 open, 1 unknown"
fx both_auth.env 'sec_boot=yes' \
	'bootcmd=if test ${mode} = a; then auth_cntr ${cntr_addr}; else run auth_os; fi' \
	'auth_os=booti ${cntr_addr}'
run python3 "$CHK" --strict --env "$T/both_auth.env" "$T/closed.config"
check "env: the AHAB path in both branches is CLOSED" 0 \
	"CLOSED env:bootcmd-order got=ahab-first(bootcmd)" "SUMMARY uboot-posture: 26 closed, 0 open, 0 unknown"
fx loop_auth.env 'sec_boot=yes' \
	'bootcmd=while test ${n} -lt 3; do auth_cntr ${cntr_addr}; done; source ${loadaddr}'
run python3 "$CHK" --strict --env "$T/loop_auth.env" "$T/closed.config"
check "env: auth_cntr in a loop body may not run, the source after it is reached" 1 \
	"OPEN env:bootcmd-order got=source-first(bootcmd)"
fx for_auth.env 'sec_boot=yes' \
	'bootcmd=for target in ${boot_targets}; do auth_cntr ${cntr_addr}; done; source ${loadaddr}'
run python3 "$CHK" --strict --env "$T/for_auth.env" "$T/closed.config"
check "env: a for list may be empty, the source after an auth_cntr in its body is reached" 1 \
	"OPEN env:bootcmd-order got=source-first(bootcmd)"
fx for_var.env 'sec_boot=yes' \
	'bootcmd=for c in echo source; do ${c} ${loadaddr}; done; auth_cntr ${cntr_addr}'
run python3 "$CHK" --strict --env "$T/for_var.env" "$T/closed.config"
check "env: a for variable takes each word of its list as a command name" 1 \
	"OPEN env:bootcmd-order got=source-first(bootcmd)"
fx loop_unsure.env 'sec_boot=yes' \
	'bootcmd=while test ${n} -lt 3; do run ${next}; done; auth_cntr ${cntr_addr}'
run python3 "$CHK" --strict --env "$T/loop_unsure.env" "$T/closed.config"
check "env: a command a loop body may not follow makes the walk past the loop uncertain" 1 \
	"UNKNOWN env:bootcmd-order got=ahab-first(bootcmd)"
fx loop_again.env 'sec_boot=yes' 'step=echo' \
	'bootcmd=while test ${n} -lt 3; do run step; setenv step source 0x90000000; done; auth_cntr ${cntr_addr}'
run python3 "$CHK" --strict --env "$T/loop_again.env" "$T/closed.config"
check "env: a loop body runs again with the values its last pass set" 1 \
	"OPEN env:bootcmd-order got=source-first(bootcmd>step)"
fx group.env 'sec_boot=yes' 'bootcmd={ source ${loadaddr}; }; auth_cntr ${cntr_addr}'
run python3 "$CHK" --strict --env "$T/group.env" "$T/closed.config"
check "env: a command in a { } group runs" 1 "OPEN env:bootcmd-order got=source-first(bootcmd)"
fx subshell.env 'sec_boot=yes' 'bootcmd=(source ${loadaddr}); auth_cntr ${cntr_addr}'
run python3 "$CHK" --strict --env "$T/subshell.env" "$T/closed.config"
check "env: a command in a ( ) group runs" 1 "OPEN env:bootcmd-order got=source-first(bootcmd)"
fx negated.env 'sec_boot=yes' 'bootcmd=! source ${loadaddr}; auth_cntr ${cntr_addr}'
run python3 "$CHK" --strict --env "$T/negated.env" "$T/closed.config"
check "env: a command after ! runs" 1 "OPEN env:bootcmd-order got=source-first(bootcmd)"
fx esc_quote.env 'sec_boot=yes' 'bootcmd=echo \"; source ${loadaddr}; echo \"; auth_cntr ${cntr_addr}'
run python3 "$CHK" --strict --env "$T/esc_quote.env" "$T/closed.config"
check "env: a backslash-escaped quote opens no quoted string" 1 \
	"OPEN env:bootcmd-order got=source-first(bootcmd)"
fx esc_dquote.env 'sec_boot=yes' \
	'bootcmd=echo "x\""; source ${loadaddr}; echo "y\""; auth_cntr ${cntr_addr}'
run python3 "$CHK" --strict --env "$T/esc_dquote.env" "$T/closed.config"
check "env: a backslash-escaped quote in a quoted string does not close it" 1 \
	"OPEN env:bootcmd-order got=source-first(bootcmd)"
fx pipe.env 'sec_boot=yes' 'bootcmd=echo x | source ${loadaddr}; auth_cntr ${cntr_addr}'
run python3 "$CHK" --strict --env "$T/pipe.env" "$T/closed.config"
check "env: a command after | runs" 1 "OPEN env:bootcmd-order got=source-first(bootcmd)"
fx background.env 'sec_boot=yes' 'bootcmd=echo x & auth_cntr ${cntr_addr}'
run python3 "$CHK" --strict --env "$T/background.env" "$T/closed.config"
check "env: a single & is not followed, the walk past it is uncertain" 1 \
	"UNKNOWN env:bootcmd-order got=ahab-first(bootcmd)"
fx case.env 'sec_boot=yes' 'bootcmd=case ${t} in a) source ${loadaddr};; esac; auth_cntr ${cntr_addr}'
run python3 "$CHK" --strict --env "$T/case.env" "$T/closed.config"
check "env: case is not followed, the walk past it is uncertain" 1 \
	"UNKNOWN env:bootcmd-order got=ahab-first(bootcmd)"
fx func.env 'sec_boot=yes' 'bootcmd=f() { source ${loadaddr}; }; auth_cntr ${cntr_addr}'
run python3 "$CHK" --strict --env "$T/func.env" "$T/closed.config"
check "env: a function definition is not followed, the walk past it is uncertain" 1 \
	"UNKNOWN env:bootcmd-order got=ahab-first(bootcmd)"
fx backtick.env 'sec_boot=yes' 'bootcmd=echo `source ${loadaddr}`; auth_cntr ${cntr_addr}'
run python3 "$CHK" --strict --env "$T/backtick.env" "$T/closed.config"
check "env: a backtick substitution is not followed, the walk past it is uncertain" 1 \
	"UNKNOWN env:bootcmd-order got=ahab-first(bootcmd)"
fx break.env 'sec_boot=yes' \
	'bootcmd=for t in a; do setenv next source 0x90000000; break; setenv next echo; done; run next; auth_cntr ${cntr_addr}'
run python3 "$CHK" --strict --env "$T/break.env" "$T/closed.config"
check "env: break is not followed, a value set before it is kept and reached" 1 \
	"OPEN env:bootcmd-order got=source-first(bootcmd>next)"
fx until_auth.env 'sec_boot=yes' \
	'bootcmd=until test -e mmc 0 /ok; do auth_cntr ${cntr_addr}; done; source ${loadaddr}'
run python3 "$CHK" --strict --env "$T/until_auth.env" "$T/closed.config"
check "env: an until body may not run, the source after it is reached" 1 \
	"OPEN env:bootcmd-order got=source-first(bootcmd)"
fx select.env 'sec_boot=yes' 'bootcmd=select t in a b; do echo ${t}; done; auth_cntr ${cntr_addr}'
run python3 "$CHK" --strict --env "$T/select.env" "$T/closed.config"
check "env: select is not followed, the walk past it is uncertain" 1 \
	"UNKNOWN env:bootcmd-order got=ahab-first(bootcmd)"
fx continue.env 'sec_boot=yes' 'bootcmd=for t in a; do continue; done; auth_cntr ${cntr_addr}'
run python3 "$CHK" --strict --env "$T/continue.env" "$T/closed.config"
check "env: continue is not followed, the walk past it is uncertain" 1 \
	"UNKNOWN env:bootcmd-order got=ahab-first(bootcmd)"
fx dbracket.env 'sec_boot=yes' 'bootcmd=[[ -n ${t} ]]; auth_cntr ${cntr_addr}'
run python3 "$CHK" --strict --env "$T/dbracket.env" "$T/closed.config"
check "env: [[ is not followed, the walk past it is uncertain" 1 \
	"UNKNOWN env:bootcmd-order got=ahab-first(bootcmd)"
fx function.env 'sec_boot=yes' 'bootcmd=function f { source ${loadaddr}; }; auth_cntr ${cntr_addr}'
run python3 "$CHK" --strict --env "$T/function.env" "$T/closed.config"
check "env: the function keyword is not followed, the walk past it is uncertain" 1 \
	"UNKNOWN env:bootcmd-order got=ahab-first(bootcmd)"
fx esac.env 'sec_boot=yes' 'bootcmd=esac; auth_cntr ${cntr_addr}'
run python3 "$CHK" --strict --env "$T/esac.env" "$T/closed.config"
check "env: a lone esac is not followed, the walk past it is uncertain" 1 \
	"UNKNOWN env:bootcmd-order got=ahab-first(bootcmd)"
fx raw_unsup.env 'sec_boot=yes' 'bootcmd=auth_cntr ${cntr_addr}' \
	'other=case ${t} in a) echo;; esac'
run python3 "$CHK" --strict --env "$T/raw_unsup.env" "$T/closed.config"
check "env: a value with syntax not followed is UNKNOWN for env:raw-boot" 1 \
	"UNKNOWN env:raw-boot got=other want=none" "CLOSED env:bootcmd-order"

# && and || separate commands too: a command after either is reached.
fx and_first.env 'sec_boot=yes' 'bootcmd=echo ready && source ${loadaddr}; auth_cntr ${cntr_addr}'
run python3 "$CHK" --strict --env "$T/and_first.env" "$T/closed.config"
check "env: source after && is source-first, --strict exits 1" 1 \
	"OPEN env:bootcmd-order got=source-first(bootcmd)" "SUMMARY uboot-posture: 25 closed, 1 open, 0 unknown"
fx or_first.env 'sec_boot=yes' 'bootcmd=run probe || source ${loadaddr}; auth_cntr ${cntr_addr}' \
	'probe=test -e mmc 0:1 os.cntr'
run python3 "$CHK" --strict --env "$T/or_first.env" "$T/closed.config"
check "env: source after || is source-first, --strict exits 1" 1 \
	"OPEN env:bootcmd-order got=source-first(bootcmd)" "SUMMARY uboot-posture: 25 closed, 1 open, 0 unknown"
for op in '&&' '||'; do
	fx andor.config 'CONFIG_ENV_IS_NOWHERE=y' \
		"CONFIG_BOOTCOMMAND=\"echo ready $op source \${loadaddr}; auth_cntr \${cntr_addr}\""
	run python3 "$CHK" --strict "$T/andor.config"
	check "BOOTCOMMAND: source after $op is OPEN, --strict exits 1" 1 'OPEN BOOTCOMMAND got="echo ready'
done

# BOOTCOMMAND from the configuration alone: a raw boot is OPEN; a run or a
# ${var} command name, or an if that may skip the AHAB path, is UNKNOWN.
for cmd in 'booti ${loadaddr} - ${fdt_addr}' 'bootz ${loadaddr}' 'bootm ${loadaddr}'; do
	fx raw.config "${CLOSED_LINES[@]}" "CONFIG_BOOTCOMMAND=\"$cmd\""
	run python3 "$CHK" --strict "$T/raw.config"
	check "BOOTCOMMAND: a raw ${cmd%% *} is OPEN, --strict exits 1" 1 \
		"OPEN BOOTCOMMAND got=\"$cmd\"" "SUMMARY uboot-posture: 22 closed, 1 open, 0 unknown"
done
run python3 "$CHK" --strict "$T/run_bsp.config"
check "BOOTCOMMAND: a run target unread is UNKNOWN, --strict exits 1" 1 \
	'UNKNOWN BOOTCOMMAND got="run bsp_bootcmd"' "SUMMARY uboot-posture: 22 closed, 0 open, 1 unknown"
for cmd in '${bootfn} ${cntr_addr}' 'if test ${sec_boot} = yes; then auth_cntr ${cntr_addr}; fi'; do
	fx unsure.config "${CLOSED_LINES[@]}" "CONFIG_BOOTCOMMAND=\"$cmd\""
	run python3 "$CHK" --strict "$T/unsure.config"
	check "BOOTCOMMAND: '$cmd' is UNKNOWN, --strict exits 1" 1 "UNKNOWN BOOTCOMMAND got=\"$cmd\""
done
fx cond_raw.config "${CLOSED_LINES[@]}" \
	'CONFIG_BOOTCOMMAND="if test ${sec_boot} = yes; then auth_cntr ${cntr_addr}; else booti ${loadaddr}; fi"'
run python3 "$CHK" --strict "$T/cond_raw.config"
check "BOOTCOMMAND: a raw boot in the else branch is OPEN" 1 'OPEN BOOTCOMMAND got="if test'

# Both branches of an unresolved #if (#if 1 is outside eval_cond's grammar) are
# kept: a variable bootcmd runs, or a ${var} command name, that is source in one
# branch is source-first; one defined only there is uncertain, never CLOSED.
fx alt_run.env 'sec_boot=yes' 'bootcmd=run next' \
	'#if 1' 'next=source ${loadaddr}' '#else' 'next=auth_cntr ${cntr_addr}' '#endif'
run python3 "$CHK" --strict --env "$T/alt_run.env" "$T/closed.config"
check "env: run of a variable that is source in one #if branch is source-first, --strict exits 1" 1 \
	"WARN env: $T/alt_run.env:3: '#if 1' unresolved, both branches read" \
	"OPEN env:bootcmd-order got=source-first(bootcmd>next)"
fx alt_alias.env 'sec_boot=yes' 'bootcmd=${bootfn} ${cntr_addr}' \
	'#if 1' 'bootfn=source' '#else' 'bootfn=auth_cntr' '#endif'
run python3 "$CHK" --strict --env "$T/alt_alias.env" "$T/closed.config"
check "env: a \${var} command name that is source in one #if branch is source-first, --strict exits 1" 1 \
	"OPEN env:bootcmd-order got=source-first(bootcmd)"
fx unsure_run.env 'sec_boot=yes' 'bootcmd=run next' '#if 1' 'next=auth_cntr ${cntr_addr}' '#endif'
run python3 "$CHK" --strict --env "$T/unsure_run.env" "$T/closed.config"
check "env: run of a variable set only under an unresolved #if is UNKNOWN, --strict exits 1" 1 \
	"UNKNOWN env:bootcmd-order got=ahab-first(bootcmd>next)" "SUMMARY uboot-posture: 25 closed, 0 open, 1 unknown"
fx unsure_alias.env 'sec_boot=yes' 'bootcmd=${bootfn} ${cntr_addr}' '#if 1' 'bootfn=auth_cntr' '#endif'
run python3 "$CHK" --strict --env "$T/unsure_alias.env" "$T/closed.config"
check "env: a \${var} command name set only under an unresolved #if is UNKNOWN, --strict exits 1" 1 \
	"UNKNOWN env:bootcmd-order got=ahab-first(bootcmd)" "SUMMARY uboot-posture: 25 closed, 0 open, 1 unknown"
fx alt_raw.env 'sec_boot=yes' 'bootcmd=auth_cntr ${cntr_addr}' \
	'#if 1' 'os=booti ${loadaddr}' '#else' 'os=booti ${cntr_addr}' '#endif'
run python3 "$CHK" --env "$T/alt_raw.env" "$T/closed.config"
check "env: a raw boot in either #if branch is listed" 0 "OPEN env:raw-boot got=os want=none"

# Run-time assignments: a setenv or env set in the command string is followed,
# so the ${var} command name it sets is walked with that value. A ${var}
# command name nothing resolves may run anything: never CLOSED.
fx runtime_set.env 'sec_boot=yes' \
	'bootcmd=setenv next source; ${next} ${loadaddr}; auth_cntr ${cntr_addr}'
run python3 "$CHK" --strict --env "$T/runtime_set.env" "$T/closed.config"
check "env: setenv next source, then \${next}, is source-first, --strict exits 1" 1 \
	"OPEN env:bootcmd-order got=source-first(bootcmd)" "SUMMARY uboot-posture: 25 closed, 1 open, 0 unknown"
fx runtime_envset.env 'sec_boot=yes' 'next=auth_cntr' \
	"bootcmd=env set -f next 'source'; \${next} \${loadaddr}; auth_cntr \${cntr_addr}"
run python3 "$CHK" --strict --env "$T/runtime_envset.env" "$T/closed.config"
check "env: env set -f overrides the default value, --strict exits 1" 1 \
	"OPEN env:bootcmd-order got=source-first(bootcmd)"
fx runtime_unset.env 'sec_boot=yes' 'bootcmd=${next} ${loadaddr}; auth_cntr ${cntr_addr}'
run python3 "$CHK" --strict --env "$T/runtime_unset.env" "$T/closed.config"
check "env: a \${var} command name nothing sets is UNKNOWN, --strict exits 1" 1 \
	"UNKNOWN env:bootcmd-order got=ahab-first(bootcmd)" "SUMMARY uboot-posture: 25 closed, 0 open, 1 unknown"
fx runtime_auth.env 'sec_boot=yes' 'bootcmd=setenv next auth_cntr; ${next} ${cntr_addr}'
run python3 "$CHK" --strict --env "$T/runtime_auth.env" "$T/closed.config"
check "env: setenv next auth_cntr, then \${next} \${cntr_addr}, is CLOSED" 0 \
	"CLOSED env:bootcmd-order got=ahab-first(bootcmd)" "SUMMARY uboot-posture: 26 closed, 0 open, 0 unknown"
fx runtime_delete.env 'sec_boot=yes' 'next=auth_cntr' \
	'bootcmd=env delete next; ${next} ${cntr_addr}; auth_cntr ${cntr_addr}'
run python3 "$CHK" --strict --env "$T/runtime_delete.env" "$T/closed.config"
check "env: \${var} after env delete is UNKNOWN, --strict exits 1" 1 \
	"UNKNOWN env:bootcmd-order got=ahab-first(bootcmd)"
fx runtime_cond.env 'sec_boot=yes' 'next=source' \
	'bootcmd=test -e mmc 0:1 os.cntr && setenv next auth_cntr; ${next} ${cntr_addr}'
run python3 "$CHK" --strict --env "$T/runtime_cond.env" "$T/closed.config"
check "env: a setenv after && may be skipped, the default source is reached" 1 \
	"OPEN env:bootcmd-order got=source-first(bootcmd)"
for w in 'setexpr next sub x y ${next}' 'askenv next' 'env import -t ${loadaddr}' 'env default -a'; do
	fx runtime_writer.env 'sec_boot=yes' \
		"bootcmd=setenv next auth_cntr; $w; \${next} \${cntr_addr}"
	run python3 "$CHK" --strict --env "$T/runtime_writer.env" "$T/closed.config"
	check "env: after '$w' the \${var} value is not followed, UNKNOWN" 1 \
		"UNKNOWN env:bootcmd-order got=" "UNKNOWN env:raw-boot got=bootcmd want=none" \
		"SUMMARY uboot-posture: 24 closed, 0 open, 2 unknown"
done

# Every hand-off to code with no AHAB check is classified on the walk,
# whether named directly or through a ${var} command name set at run time.
fx handoff_alias.env 'sec_boot=yes' \
	'bootcmd=setenv next booti; ${next} ${loadaddr}; auth_cntr ${cntr_addr}'
run python3 "$CHK" --strict --env "$T/handoff_alias.env" "$T/closed.config"
check "env: setenv next booti, then \${next} \${loadaddr}, is booti-first, --strict exits 1" 1 \
	"OPEN env:bootcmd-order got=booti-first(bootcmd)" "OPEN env:raw-boot got=bootcmd want=none"
fx handoff_local.env 'sec_boot=yes' \
	'bootcmd=next=bootz; ${next} ${loadaddr}; auth_cntr ${cntr_addr}'
run python3 "$CHK" --strict --env "$T/handoff_local.env" "$T/closed.config"
check "env: a hush next=bootz, then \${next}, is bootz-first, --strict exits 1" 1 \
	"OPEN env:bootcmd-order got=bootz-first(bootcmd)" "OPEN env:raw-boot got=bootcmd want=none"
fx handoff_runset.env 'sec_boot=yes' \
	"bootcmd=setenv b 'bootm \${loadaddr}'; run b; auth_cntr \${cntr_addr}"
run python3 "$CHK" --strict --env "$T/handoff_runset.env" "$T/closed.config"
check "env: run of a variable setenv gave a bootm is bootm-first, --strict exits 1" 1 \
	"OPEN env:bootcmd-order got=bootm-first(bootcmd>b)" "OPEN env:raw-boot got=b want=none"
for w in 'go ${loadaddr}' 'bootelf ${loadaddr}' 'bootvx ${loadaddr}' 'zboot ${loadaddr}' \
	'boota mmc0' 'bootaux ${loadaddr}' 'fastboot usb 0' 'sdp 0' 'cpu 1 release ${loadaddr}' \
	'rproc start 0' 'bootefi ${loadaddr}' 'bootz ${loadaddr}'; do
	fx handoff_cmd.env 'sec_boot=yes' "bootcmd=$w; auth_cntr \${cntr_addr}"
	run python3 "$CHK" --strict --env "$T/handoff_cmd.env" "$T/closed.config"
	check "env: '$w' before auth_cntr is OPEN, --strict exits 1" 1 \
		"OPEN env:bootcmd-order got=${w%% *}-first(bootcmd)"
	fx handoff_cmd.env 'sec_boot=yes' "bootcmd=setenv next ${w%% *}; \${next} ${w#* }; auth_cntr \${cntr_addr}"
	run python3 "$CHK" --strict --env "$T/handoff_cmd.env" "$T/closed.config"
	check "env: '$w' through a \${var} set at run time is OPEN, --strict exits 1" 1 \
		"OPEN env:bootcmd-order got=${w%% *}-first(bootcmd)"
done
fx handoff_auto.env 'sec_boot=yes' 'autostart=yes' 'bootcmd=dhcp; auth_cntr ${cntr_addr}'
run python3 "$CHK" --strict --env "$T/handoff_auto.env" "$T/closed.config"
check "env: dhcp with autostart=yes boots what it loads, OPEN" 1 \
	"OPEN env:bootcmd-order got=dhcp-first(bootcmd)" "OPEN env:raw-boot got=bootcmd want=none"
fx handoff_noauto.env 'sec_boot=yes' 'bootcmd=dhcp; usb start; auth_cntr ${cntr_addr}'
run python3 "$CHK" --strict --env "$T/handoff_noauto.env" "$T/closed.config"
check "env: dhcp and usb start without autostart boot nothing, CLOSED" 0 \
	"CLOSED env:bootcmd-order got=ahab-first(bootcmd)" "CLOSED env:raw-boot got=none"
fx handoff_autox.env 'sec_boot=yes' 'autostart=no' \
	'bootcmd=setexpr autostart sub n y ${autostart}; tftpboot; auth_cntr ${cntr_addr}'
run python3 "$CHK" --strict --env "$T/handoff_autox.env" "$T/closed.config"
check "env: tftpboot after setexpr autostart is UNKNOWN, --strict exits 1" 1 \
	"UNKNOWN env:bootcmd-order got=ahab-first(bootcmd)" "UNKNOWN env:raw-boot got=bootcmd want=none"
for w in 'sourc ${loadaddr}' 'bootmenu' 'boot' 'fdt get value next /chosen cmd; ${next} ${cntr_addr}'; do
	fx handoff_unsure.env 'sec_boot=yes' 'next=auth_cntr' "bootcmd=$w; auth_cntr \${cntr_addr}"
	run python3 "$CHK" --strict --env "$T/handoff_unsure.env" "$T/closed.config"
	check "env: '$w' may run anything, never CLOSED, --strict exits 1" 1 \
		"UNKNOWN env:bootcmd-order got=ahab-first(bootcmd)"
done
# An authentication may fail and return: what runs after its failure is
# walked, so a fallback to an unauthenticated boot is OPEN.
for w in 'auth_cntr ${cntr_addr} || source ${loadaddr}' \
	'auth_cntr ${cntr_addr}; source ${loadaddr}' \
	'auth_cntr ${cntr_addr} && booti ${cntr_addr} || source ${loadaddr}' \
	'booti ${cntr_addr} || source ${loadaddr}' \
	'bootm ${cntr_addr}; source ${loadaddr}' \
	'if auth_cntr ${cntr_addr}; then echo ok; else source ${loadaddr}; fi' \
	'if auth_cntr ${cntr_addr}; then echo ok; fi; source ${loadaddr}' \
	'until auth_cntr ${cntr_addr}; do source ${loadaddr}; done' \
	'while auth_cntr ${cntr_addr}; do echo ok; done; source ${loadaddr}' \
	'run a; source ${loadaddr}' 'run a fb' 'run a; run fb'; do
	fx authfail.env 'sec_boot=yes' 'a=auth_cntr ${cntr_addr}' 'fb=source ${loadaddr}' \
		"bootcmd=$w"
	run python3 "$CHK" --strict --env "$T/authfail.env" "$T/closed.config"
	check "env: '$w' falls back past a failed authentication, OPEN" 1 \
		"OPEN env:bootcmd-order got=source-first(bootcmd"
done
fx authfail_raw.env 'sec_boot=yes' 'bootcmd=auth_cntr ${cntr_addr} || booti ${loadaddr}'
run python3 "$CHK" --strict --env "$T/authfail_raw.env" "$T/closed.config"
check "env: a raw booti after a failed auth_cntr is OPEN" 1 \
	"OPEN env:bootcmd-order got=booti-first(bootcmd)" "OPEN env:raw-boot got=bootcmd want=none"
fx authfail_unsure.env 'sec_boot=yes' 'bootcmd=auth_cntr ${cntr_addr} || run ${x}'
run python3 "$CHK" --strict --env "$T/authfail_unsure.env" "$T/closed.config"
check "env: a value not followed after a failed auth_cntr is UNKNOWN" 1 \
	"UNKNOWN env:bootcmd-order got=ahab-first(bootcmd)"
for w in 'auth_cntr ${cntr_addr} || echo failed' 'auth_cntr ${cntr_addr} && booti ${cntr_addr}' \
	'run a b' 'if auth_cntr ${cntr_addr}; then booti ${cntr_addr}; else echo failed; fi'; do
	fx authfail_safe.env 'sec_boot=yes' 'a=auth_cntr ${cntr_addr}' 'b=echo failed' "bootcmd=$w"
	run python3 "$CHK" --strict --env "$T/authfail_safe.env" "$T/closed.config"
	check "env: '$w' boots nothing unauthenticated after a failed auth, CLOSED" 0 \
		"CLOSED env:bootcmd-order got=ahab-first(bootcmd"
done
fx authfail.config "${CLOSED_LINES[@]}" 'CONFIG_BOOTCOMMAND="auth_cntr ${cntr_addr} || run fb"'
fx authfail_cfg.env 'sec_boot=yes' 'fb=source ${loadaddr}'
run python3 "$CHK" --strict --env "$T/authfail_cfg.env" "$T/authfail.config"
check "env: CONFIG_BOOTCOMMAND falling back to a run of source after auth_cntr is OPEN" 1 \
	"OPEN env:bootcmd-order got=source-first(CONFIG_BOOTCOMMAND>fb)"
# env:raw-boot reads every value with each run-time assignment any variable
# makes; a command name whose value is not followed is UNKNOWN.
fx raw_runtime.env 'sec_boot=yes' 'bootcmd=auth_cntr ${cntr_addr}' 'kboot=booti' \
	'setk=setenv kboot go' 'other=${kboot} ${cntr_addr}'
run python3 "$CHK" --strict --env "$T/raw_runtime.env" "$T/closed.config"
check "env: an alias another variable sets to go at run time is a raw boot" 1 \
	"OPEN env:raw-boot got=other want=none" "CLOSED env:bootcmd-order"
fx raw_unknown.env 'sec_boot=yes' 'bootcmd=auth_cntr ${cntr_addr}' 'kboot=booti' \
	'setk=setexpr kboot sub i z ${kboot}' 'other=${kboot} ${cntr_addr}'
run python3 "$CHK" --strict --env "$T/raw_unknown.env" "$T/closed.config"
check "env: an alias setexpr may change is UNKNOWN for env:raw-boot" 1 \
	"UNKNOWN env:raw-boot got=other want=none"
fx handoff.config "${CLOSED_LINES[@]}" 'CONFIG_BOOTCOMMAND="go ${loadaddr}; auth_cntr ${cntr_addr}"'
run python3 "$CHK" --strict "$T/handoff.config"
check "BOOTCOMMAND: go before auth_cntr is OPEN, --strict exits 1" 1 'OPEN BOOTCOMMAND got="go'
fx runtime_runvar.env 'sec_boot=yes' 'target=auth_cntr ${cntr_addr}' \
	'bootcmd=run ${target}; source ${loadaddr}'
run python3 "$CHK" --strict --env "$T/runtime_runvar.env" "$T/closed.config"
check "env: run of an expanded name is not walked as that name, source reached" 1 \
	"OPEN env:bootcmd-order got=source-first(bootcmd)"
# A command after && or || may be skipped: the path continues past it.
fx cond_auth.env 'sec_boot=yes' \
	'bootcmd=test -e mmc 0:1 os.cntr && auth_cntr ${cntr_addr}; source ${loadaddr}'
run python3 "$CHK" --strict --env "$T/cond_auth.env" "$T/closed.config"
check "env: auth_cntr after && may be skipped, the source after it is reached" 1 \
	"OPEN env:bootcmd-order got=source-first(bootcmd)"
fx cond_auth_end.env 'sec_boot=yes' 'bootcmd=test -e mmc 0:1 os.cntr && auth_cntr ${cntr_addr}'
run python3 "$CHK" --strict --env "$T/cond_auth_end.env" "$T/closed.config"
check "env: auth_cntr after && alone is UNKNOWN, --strict exits 1" 1 \
	"UNKNOWN env:bootcmd-order got=ahab-first(bootcmd)"
fx runtime_set.config "${CLOSED_LINES[@]}" \
	'CONFIG_BOOTCOMMAND="setenv next source; ${next} ${loadaddr}; auth_cntr ${cntr_addr}"'
run python3 "$CHK" --strict "$T/runtime_set.config"
check "BOOTCOMMAND: setenv next source, then \${next}, is OPEN, --strict exits 1" 1 \
	'OPEN BOOTCOMMAND got="setenv next source;'

# #include read from --include-dir; without it, a WARN line.
mkdir -p "$T/inc/env"
fx inc/env/common.env 'kboot=booti' 'bootcmd_mfg=${kboot} ${loadaddr} - ${fdt_addr}'
fx with_include.env '#include <env/common.env>' 'sec_boot=yes' 'bootcmd=run auth_os' \
	'auth_os=booti ${cntr_addr}'
run python3 "$CHK" --env "$T/with_include.env" --include-dir "$T/inc" "$T/closed.config"
check "env: #include read from --include-dir, an aliased booti found" 0 \
	"OPEN env:raw-boot got=bootcmd_mfg want=none"
run python3 "$CHK" --env "$T/with_include.env" "$T/closed.config"
check "env: #include without --include-dir is a WARN line, no env item CLOSED" 0 \
	"WARN env: $T/with_include.env:1: #include <env/common.env> not read" \
	"UNKNOWN env:raw-boot got=none" "UNKNOWN env:sec_boot got=yes" \
	"UNKNOWN env:bootcmd-order got=ahab-first(bootcmd>auth_os)" \
	"SUMMARY uboot-posture: 23 closed, 0 open, 3 unknown"
run python3 "$CHK" --strict --env "$T/with_include.env" "$T/closed.config"
check "env: an unread #include fails --strict" 1 "SUMMARY uboot-posture: 23 closed, 0 open, 3 unknown"
# The preprocessor replaces a #defined name in a value; the scan does not
# follow it, so no env item is CLOSED.
fx define.env '#define START source' 'sec_boot=yes' 'bootcmd=START ${loadaddr}; auth_cntr ${cntr_addr}'
run python3 "$CHK" --strict --env "$T/define.env" "$T/closed.config"
check "env: a #defined name in bootcmd, no env item CLOSED, --strict exits 1" 1 \
	"WARN env: $T/define.env:1: macro START is used in bootcmd, its expansion not followed" \
	"UNKNOWN env:bootcmd-order" "SUMMARY uboot-posture: 23 closed, 0 open, 3 unknown"
fx define_fn.env '#define S(a) source a' 'sec_boot=yes' 'bootcmd=S(${loadaddr}); auth_cntr ${cntr_addr}'
run python3 "$CHK" --strict --env "$T/define_fn.env" "$T/closed.config"
check "env: a function-like macro in bootcmd, --strict exits 1" 1 \
	"macro S is used in bootcmd" "SUMMARY uboot-posture: 23 closed, 0 open, 3 unknown"
fx define_name.env '#define NAME bootcmd' 'sec_boot=yes' 'NAME=source ${loadaddr}' 'bootcmd=auth_cntr ${cntr_addr}'
run python3 "$CHK" --strict --env "$T/define_name.env" "$T/closed.config"
check "env: a #defined variable name, --strict exits 1" 1 \
	"macro NAME is used in NAME" "SUMMARY uboot-posture: 23 closed, 0 open, 3 unknown"
fx inc/env/macro.env '#define START source'
fx define_inc.env '#include <env/macro.env>' 'sec_boot=yes' 'bootcmd=START ${loadaddr}; auth_cntr ${cntr_addr}'
run python3 "$CHK" --strict --env "$T/define_inc.env" --include-dir "$T/inc" "$T/closed.config"
check "env: a name #defined in an included file, --strict exits 1" 1 \
	"macro START is used in bootcmd" "SUMMARY uboot-posture: 23 closed, 0 open, 3 unknown"
fx define_cfg.env 'sec_boot=yes' 'bootcmd=CONFIG_BOOTCOMMAND; auth_cntr ${cntr_addr}'
run python3 "$CHK" --strict --env "$T/define_cfg.env" "$T/closed.config"
check "env: a CONFIG_ symbol in a value, --strict exits 1" 1 \
	"WARN env: CONFIG_BOOTCOMMAND is used in bootcmd" "SUMMARY uboot-posture: 23 closed, 0 open, 3 unknown"
fx define_unused.env '#define START source' 'sec_boot=yes' 'bootcmd=auth_cntr ${cntr_addr}'
run python3 "$CHK" --strict --env "$T/define_unused.env" "$T/closed.config"
check "env: a #define no value uses leaves the env items CLOSED" 0 \
	"SUMMARY uboot-posture: 26 closed, 0 open, 0 unknown"
fx define_off.env '#ifdef CONFIG_NOT_SET' '#define START source' '#endif' 'sec_boot=yes' \
	'bootcmd=START ${loadaddr}; auth_cntr ${cntr_addr}'
run python3 "$CHK" --strict --env "$T/define_off.env" "$T/closed.config"
check "env: a #define in an inactive #ifdef is not a macro" 0 \
	"SUMMARY uboot-posture: 26 closed, 0 open, 0 unknown"
# A condition on a symbol other than CONFIG_, or on one the environment
# #defines, is not resolved: both branches are read.
fx ifdef_local.env '#define UNSAFE 1' 'sec_boot=yes' '#ifdef UNSAFE' 'bootcmd=source ${loadaddr}' \
	'#else' 'bootcmd=auth_cntr ${cntr_addr}' '#endif'
run python3 "$CHK" --strict --env "$T/ifdef_local.env" "$T/closed.config"
check "env: #ifdef on a symbol the env #defines reads both branches, source-first, --strict exits 1" 1 \
	"WARN env: $T/ifdef_local.env:3: '#ifdef UNSAFE' unresolved, both branches read" \
	"OPEN env:bootcmd-order got=source-first(bootcmd)"
fx ifdef_header.env 'sec_boot=yes' '#ifdef UNSAFE' 'bootcmd=source ${loadaddr}' \
	'#else' 'bootcmd=auth_cntr ${cntr_addr}' '#endif'
run python3 "$CHK" --strict --env "$T/ifdef_header.env" "$T/closed.config"
check "env: #ifdef on a non-CONFIG symbol a header may define reads both branches, --strict exits 1" 1 \
	"'#ifdef UNSAFE' unresolved, both branches read" "OPEN env:bootcmd-order got=source-first(bootcmd)"
fx ifndef_header.env 'sec_boot=yes' '#ifndef SAFE' 'bootcmd=source ${loadaddr}' \
	'#else' 'bootcmd=auth_cntr ${cntr_addr}' '#endif'
run python3 "$CHK" --strict --env "$T/ifndef_header.env" "$T/closed.config"
check "env: #ifndef on a non-CONFIG symbol reads both branches, --strict exits 1" 1 \
	"'#ifndef SAFE' unresolved, both branches read" "OPEN env:bootcmd-order got=source-first(bootcmd)"
fx if_local_cfg.env '#define CONFIG_UNSAFE 1' 'sec_boot=yes' '#if defined(CONFIG_UNSAFE)' \
	'bootcmd=source ${loadaddr}' '#else' 'bootcmd=auth_cntr ${cntr_addr}' '#endif'
run python3 "$CHK" --strict --env "$T/if_local_cfg.env" "$T/closed.config"
check "env: #if on a CONFIG_ symbol the env #defines reads both branches, --strict exits 1" 1 \
	"'#if defined(CONFIG_UNSAFE)' unresolved, both branches read" \
	"OPEN env:bootcmd-order got=source-first(bootcmd)"
fx ifdef_local_cfg.env '#undef CONFIG_AHAB_BOOT' 'sec_boot=yes' '#ifdef CONFIG_AHAB_BOOT' \
	'bootcmd=auth_cntr ${cntr_addr}' '#else' 'bootcmd=source ${loadaddr}' '#endif'
run python3 "$CHK" --strict --env "$T/ifdef_local_cfg.env" "$T/closed.config"
check "env: #ifdef on a CONFIG_ symbol the env #undefs reads both branches, --strict exits 1" 1 \
	"'#ifdef CONFIG_AHAB_BOOT' unresolved, both branches read" \
	"OPEN env:bootcmd-order got=source-first(bootcmd)"
fx ifdef_cfg_off.env 'sec_boot=yes' '#ifdef CONFIG_NOT_SET' 'bootcmd=source ${loadaddr}' \
	'#else' 'bootcmd=auth_cntr ${cntr_addr}' '#endif'
run python3 "$CHK" --strict --env "$T/ifdef_cfg_off.env" "$T/closed.config"
check "env: #ifdef on a CONFIG_ symbol the config leaves unset is resolved, CLOSED" 0 \
	"SUMMARY uboot-posture: 26 closed, 0 open, 0 unknown"
# auth_cntr returns on failure: the else branch is reached after it.
fx auth_reset.env 'sec_boot=yes' 'bootcmd=if auth_cntr ${cntr_addr}; then reset; else source ${loadaddr}; fi'
run python3 "$CHK" --strict --env "$T/auth_reset.env" "$T/closed.config"
check "env: if auth_cntr then reset else source: source-first, --strict exits 1" 1 \
	"OPEN env:bootcmd-order got=source-first(bootcmd)"
# An included += appends to the value set before the #include.
fx inc/env/append.env 'bootcmd+=auth_cntr ${cntr_addr}'
fx include_append.env 'sec_boot=yes' 'bootcmd=source ${loadaddr};' '#include <env/append.env>'
run python3 "$CHK" --strict --env "$T/include_append.env" --include-dir "$T/inc" "$T/closed.config"
check "env: an included bootcmd+= keeps the source before it, --strict exits 1" 1 \
	"OPEN env:bootcmd-order got=source-first(bootcmd)" "SUMMARY uboot-posture: 25 closed, 1 open, 0 unknown"
# Under an unresolved #if the included assignments are uncertain.
fx inc/env/set.env 'bootcmd=auth_cntr ${cntr_addr}'
fx include_unsure.env 'sec_boot=yes' '#if 1' '#include <env/set.env>' '#endif'
run python3 "$CHK" --strict --env "$T/include_unsure.env" --include-dir "$T/inc" "$T/closed.config"
check "env: an #include under an unresolved #if is uncertain, --strict exits 1" 1 \
	"UNKNOWN env:bootcmd-order got=ahab-first(bootcmd)"

# An unresolved #ifdef (a defconfig) leaves sec_boot UNKNOWN.
run python3 "$CHK" --defconfig --env "$T/bootflow_first.env" "$T/evk_defconfig"
check "env with --defconfig: #ifdef unresolved, sec_boot UNKNOWN" 0 \
	"WARN env: $T/bootflow_first.env:1: '#ifdef CONFIG_AHAB_BOOT' unresolved, both branches read" \
	"UNKNOWN env:sec_boot got=no"

run python3 "$CHK" "$T/no-such.config"
check "a missing file exits 2" 2 "uboot-posture-check: "
fx bad.config 'CONFIG_A=y' 'this is not a config line'
run python3 "$CHK" "$T/bad.config"
check "a malformed line exits 2" 2 "bad.config:2: not a config line"
run python3 "$CHK" --env "$T/no-such.env" "$T/closed.config"
check "a missing env file exits 2" 2 "uboot-posture-check: "
run python3 "$CHK"
check "no config argument exits 2" 2 "usage:"
run python3 "$CHK" --help
check "--help exits 0" 0 "usage:" "--strict" "--defconfig" "--env"

# U-Boot looks a command name up to its first dot (go.l runs go): every name
# is cut there before it is classified.
for w in 'go.l 0x90000000; auth_cntr ${cntr_addr}' 'source.x ${loadaddr}; auth_cntr ${cntr_addr}' \
	'booti.x ${loadaddr}; auth_cntr ${cntr_addr}' 'cpu.x 1 release.y 0x90000000; auth_cntr ${cntr_addr}' \
	'cpu 1 rel 0x90000000; auth_cntr ${cntr_addr}' 'rproc sta.x 0; auth_cntr ${cntr_addr}' \
	'run.x fb; auth_cntr ${cntr_addr}' 'setenv.x k go; ${k} 0x90000000; auth_cntr ${cntr_addr}'; do
	fx dotcmd.env 'sec_boot=yes' 'fb=go 0x90000000' "bootcmd=$w"
	run python3 "$CHK" --strict --env "$T/dotcmd.env" "$T/closed.config"
	check "env: '$w' is an unauthenticated path first, OPEN" 1 "OPEN env:bootcmd-order"
done
fx dotauth.env 'sec_boot=yes' 'bootcmd=auth_cntr.x ${cntr_addr}'
run python3 "$CHK" --env "$T/dotauth.env" "$T/closed.config"
check "env: auth_cntr.x authenticates, CLOSED" 0 "CLOSED env:bootcmd-order got=ahab-first(bootcmd)"
fx dotraw.env 'sec_boot=yes' 'bootcmd=auth_cntr ${cntr_addr}' 'kboot=go.l' 'x=${kboot} 0x90000000'
run python3 "$CHK" --strict --env "$T/dotraw.env" "$T/closed.config"
check "env: an alias to go.l is a raw boot, OPEN" 1 "OPEN env:raw-boot got=x"
fx dotenvim.env 'sec_boot=yes' 'k=echo' 'bootcmd=env im.x ${loadaddr}; ${k}; auth_cntr ${cntr_addr}'
run python3 "$CHK" --strict --env "$T/dotenvim.env" "$T/closed.config"
check "env: env im.x (env import) may change any variable, UNKNOWN" 1 "UNKNOWN env:bootcmd-order"
# Only a value that is one command word is an alias: a dotted raw boot
# command with arguments in a helper variable is a raw boot itself.
fx dotbooti.env 'sec_boot=yes' 'bootcmd=auth_cntr ${cntr_addr}' 'rescue=booti.x ${loadaddr}'
run python3 "$CHK" --strict --env "$T/dotbooti.env" "$T/closed.config"
check "env: a helper variable rescue=booti.x \${loadaddr} is a raw boot, OPEN" 1 \
	"OPEN env:raw-boot got=rescue want=none" "CLOSED env:bootcmd-order"
fx dotgo.env 'sec_boot=yes' 'bootcmd=auth_cntr ${cntr_addr}' 'rescue=go.l 0x90000000'
run python3 "$CHK" --strict --env "$T/dotgo.env" "$T/closed.config"
check "env: a helper variable rescue=go.l 0x90000000 is a raw boot, OPEN" 1 \
	"OPEN env:raw-boot got=rescue want=none"
fx dotalias.env 'sec_boot=yes' 'bootcmd=auth_cntr ${cntr_addr}' 'kboot=booti.x' 'x=${kboot} ${cntr_addr}'
run python3 "$CHK" --strict --env "$T/dotalias.env" "$T/closed.config"
check "env: a bare dotted alias kboot=booti.x used on \${cntr_addr} boots nothing raw" 0 \
	"CLOSED env:raw-boot"
fx dotunsup.env 'sec_boot=yes' 'bootcmd=auth_cntr ${cntr_addr}' 'rescue=booti.x | echo'
run python3 "$CHK" --strict --env "$T/dotunsup.env" "$T/closed.config"
check "env: a dotted raw boot command in a pipeline is never CLOSED, OPEN" 1 \
	"OPEN env:raw-boot got=rescue want=none"
fx dotsetexpr.env 'sec_boot=yes' 'bootcmd=auth_cntr ${cntr_addr}' 'setk=setexpr k fmt booti' \
	'rescue=${k}.x ${loadaddr}'
run python3 "$CHK" --strict --env "$T/dotsetexpr.env" "$T/closed.config"
check "env: a dotted command name whose value is not followed is UNKNOWN, never CLOSED" 1 \
	"UNKNOWN env:raw-boot got=rescue want=none"

# preboot runs before bootcmd when CONFIG_USE_PREBOOT is on: it is walked
# first and its environment carries into bootcmd.
fx preboot.config "${CLOSED_LINES[@]}" 'CONFIG_BOOTCOMMAND="auth_cntr ${cntr_addr}"' 'CONFIG_USE_PREBOOT=y'
fx preboot_src.env 'preboot=source ${loadaddr}' 'sec_boot=yes' 'bootcmd=auth_cntr ${cntr_addr}'
run python3 "$CHK" --strict --env "$T/preboot_src.env" "$T/preboot.config"
check "env: preboot sources a script before authentication, OPEN" 1 \
	"OPEN env:bootcmd-order got=source-first(preboot)" "UNKNOWN env:sec_boot" "UNKNOWN env:raw-boot"
run python3 "$CHK" --env "$T/preboot_src.env" "$T/closed.config"
check "env: preboot is not run without CONFIG_USE_PREBOOT" 0 \
	"CLOSED env:bootcmd-order got=ahab-first(bootcmd)"
fx preboot_go.env 'preboot=go.l 0x90000000' 'sec_boot=yes' 'bootcmd=auth_cntr ${cntr_addr}'
run python3 "$CHK" --strict --env "$T/preboot_go.env" "$T/preboot.config"
check "env: preboot jumps before authentication, OPEN" 1 "OPEN env:bootcmd-order got=go-first(preboot)"
fx preboot_cfg.config "${CLOSED_LINES[@]}" 'CONFIG_BOOTCOMMAND="auth_cntr ${cntr_addr}"' \
	'CONFIG_USE_PREBOOT=y' 'CONFIG_PREBOOT="bootefi bootmgr"'
fx preboot_cfg.env 'sec_boot=yes' 'bootcmd=auth_cntr ${cntr_addr}'
run python3 "$CHK" --strict --env "$T/preboot_cfg.env" "$T/preboot_cfg.config"
check "env: CONFIG_PREBOOT boots before authentication, OPEN" 1 \
	"OPEN env:bootcmd-order got=bootefi-first(CONFIG_PREBOOT)"
fx preboot_set.env 'preboot=setenv sec_boot no; setenv bootcmd go 0x90000000' 'sec_boot=yes' \
	'bootcmd=auth_cntr ${cntr_addr}'
run python3 "$CHK" --strict --env "$T/preboot_set.env" "$T/preboot.config"
check "env: preboot's setenv carries into bootcmd, OPEN" 1 \
	"OPEN env:bootcmd-order got=go-first(bootcmd)" "UNKNOWN env:sec_boot"
fx preboot_auth.env 'preboot=auth_cntr ${cntr_addr}' 'sec_boot=yes' 'bootcmd=go 0x90000000'
run python3 "$CHK" --strict --env "$T/preboot_auth.env" "$T/preboot.config"
check "env: a failed preboot authentication still runs bootcmd, OPEN" 1 \
	"OPEN env:bootcmd-order got=go-first(bootcmd)"
fx preboot_ok.env 'preboot=echo hello' 'sec_boot=yes' 'bootcmd=auth_cntr ${cntr_addr}'
run python3 "$CHK" --env "$T/preboot_ok.env" "$T/preboot.config"
check "env: a preboot that boots nothing leaves bootcmd CLOSED" 0 \
	"CLOSED env:bootcmd-order got=ahab-first(bootcmd)" "CLOSED env:sec_boot" "CLOSED env:raw-boot"
fx preboot_def.env 'preboot=source ${loadaddr}' 'sec_boot=yes' 'bootcmd=auth_cntr ${cntr_addr}'
run python3 "$CHK" --strict --defconfig --env "$T/preboot_def.env" "$T/closed.config"
check "env with --defconfig: CONFIG_USE_PREBOOT unknown, preboot may run, OPEN" 1 \
	"OPEN env:bootcmd-order got=source-first(preboot)"
# env import in preboot may set a bootcmd the .env file does not: the
# CONFIG_BOOTCOMMAND default is then not the only value.
fx preboot_imp.env 'preboot=env import -t ${loadaddr}' 'sec_boot=yes'
run python3 "$CHK" --strict --env "$T/preboot_imp.env" "$T/preboot.config"
check "env: preboot env import may replace the CONFIG_BOOTCOMMAND bootcmd, UNKNOWN" 1 \
	"UNKNOWN env:bootcmd-order got=ahab-first(CONFIG_BOOTCOMMAND)"
fx preboot_imp_src.config "${CLOSED_LINES[@]}" 'CONFIG_BOOTCOMMAND="source ${loadaddr}"' 'CONFIG_USE_PREBOOT=y'
run python3 "$CHK" --strict --env "$T/preboot_imp.env" "$T/preboot_imp_src.config"
check "env: preboot env import, a CONFIG_BOOTCOMMAND that sources a script, OPEN" 1 \
	"OPEN env:bootcmd-order got=source-first(CONFIG_BOOTCOMMAND)"
fx preboot_imp_alt.config "${CLOSED_LINES[@]}" 'CONFIG_BOOTCOMMAND="auth_cntr ${cntr_addr}"' \
	'CONFIG_USE_PREBOOT=y' 'CONFIG_BOOTCOUNT_LIMIT=y'
run python3 "$CHK" --strict --env "$T/preboot_imp.env" "$T/preboot_imp_alt.config"
check "env: preboot env import with CONFIG_BOOTCOUNT_LIMIT may set altbootcmd, UNKNOWN" 1 \
	"UNKNOWN env:bootcmd-order got=ahab-first(CONFIG_BOOTCOMMAND)"
fx altboot.config "${CLOSED_LINES[@]}" 'CONFIG_BOOTCOMMAND="auth_cntr ${cntr_addr}"' 'CONFIG_BOOTCOUNT_LIMIT=y'
fx altboot.env 'sec_boot=yes' 'bootcmd=auth_cntr ${cntr_addr}' 'altbootcmd=go 0x90000000'
run python3 "$CHK" --strict --env "$T/altboot.env" "$T/altboot.config"
check "env: altbootcmd runs in place of bootcmd past the boot limit, OPEN" 1 \
	"OPEN env:bootcmd-order got=go-first(altbootcmd)"

# The docstring names the owner questions the script leaves open, by number in
# docs/owner-questions.md (70: a stored environment, 71: a prompt on a closed
# device, as docs/boot-container/uboot-posture.md cites them); the survey the
# questions came from is no longer in the public tree, so nothing cites it.
OQ="$ROOT/docs/owner-questions.md"
if grep -qi 'survey' "$CHK"; then
	fail "script: cites no survey" "$(grep -ni 'survey' "$CHK")"
else
	pass "script: cites no survey"
fi
DOC=$(python3 -c 'import ast, sys
with open(sys.argv[1], encoding="utf-8") as f:
    d = ast.get_docstring(ast.parse(f.read())) or ""
print(" ".join(d.split()))' "$CHK")
for want in "docs/owner-questions.md" \
	"decides neither owner question 70 nor 71 (docs/owner-questions.md)"; do
	case "$DOC" in
	*"$want"*) pass "docstring: names $want" ;;
	*) fail "docstring: names $want" "docstring lacks: $want" ;;
	esac
done
if grep -q '^70\. \*\*Is there a stored U-Boot environment on a closed device?\*\*' "$OQ"; then
	pass "owner-questions.md: 70 is the stored U-Boot environment"
else
	fail "owner-questions.md: 70 is the stored U-Boot environment" "no entry '70. **Is there a stored U-Boot environment...' in $OQ"
fi
if grep -q '^71\. \*\*Is there a U-Boot prompt on a closed device?\*\*' "$OQ"; then
	pass "owner-questions.md: 71 is the U-Boot prompt"
else
	fail "owner-questions.md: 71 is the U-Boot prompt" "no entry '71. **Is there a U-Boot prompt...' in $OQ"
fi

finish

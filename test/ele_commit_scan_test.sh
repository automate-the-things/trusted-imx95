#!/usr/bin/env bash
# test/ele_commit_scan_test.sh: scripts/ele-commit-scan.py (#359) on small
# synthetic U-Boot trees, environment files and repositories built at run time
# in the shape of the pinned U-Boot (docs/boot-container/ele-commit-path.md).
# No U-Boot source is committed; no network.
# The fixtures hold U-Boot ${var} text that the shell must not expand:
# shellcheck disable=SC2016
set -uo pipefail

# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SCAN="$ROOT/scripts/ele-commit-scan.py"
T="$TMP_ROOT"

# put <file> <line...>: writes the lines to the file, making its directory.
put() {
	local f=$1
	shift
	mkdir -p "$(dirname "$f")"
	printf '%s\n' "$@" >"$f"
}

scan() { run timeout 60 python3 "$SCAN" "$@"; }

# An empty repository keeps the repository scan out of the U-Boot cases.
EMPTY="$T/empty"
mkdir -p "$EMPTY"
git -C "$EMPTY" init -q

# The base tree: the command handler is the only caller of ele_commit.
base_tree() {
	put "$1/arch/arm/include/asm/mach-imx/ele_api.h" \
		'#define ELE_COMMIT_REQ 0xA8' \
		'int ele_commit(u16 fuse_id, u32 *response, u32 *info_type);'
	put "$1/drivers/misc/imx_ele/ele_api.c" \
		'int ele_commit(u16 fuse_id, u32 *response, u32 *info_type)' \
		'{' \
		'	msg.command = ELE_COMMIT_REQ;' \
		'	return 0;' \
		'}'
	put "$1/arch/arm/mach-imx/ele_ahab.c" \
		'/* ahab_commit: ele_commit() runs from the handler only, {not here} */' \
		'static int do_ahab_commit(struct cmd_tbl *cmdtp, int flag, int argc,' \
		'			  char *const argv[])' \
		'{' \
		'	// ele_commit(index) burns fuses' \
		'	ret = ele_commit(index, &resp, NULL);' \
		'	return ret;' \
		'}' \
		'' \
		'U_BOOT_CMD(ahab_commit, CONFIG_SYS_MAXARGS, 1, do_ahab_commit,' \
		'	   "Commit into the fuses",' \
		'	   "ahab_commit <index>\n");'
}

UB1="$T/ub1"
base_tree "$UB1"
scan --uboot "$UB1" --repo "$EMPTY"
check "handler only caller: MANUAL" 0 \
	"MANUAL ele_commit arch/arm/mach-imx/ele_ahab.c:6 in do_ahab_commit" \
	"DEFINE ele_commit drivers/misc/imx_ele/ele_api.c:1" \
	"DEFINE ELE_COMMIT_REQ drivers/misc/imx_ele/ele_api.c:3 in ele_commit" \
	"DEFINE ELE_COMMIT_REQ arch/arm/include/asm/mach-imx/ele_api.h:1" \
	"DEFINE ahab_commit arch/arm/mach-imx/ele_ahab.c:10" \
	"DEFINE do_ahab_commit arch/arm/mach-imx/ele_ahab.c:2"
# Lines 1 and 5 mention ele_commit in a /* */ and a // comment: no CALL.
check "C comments are not calls (both forms)" 0 \
	"SUMMARY ele-commit: 8 defines, 1 manual, 0 automatic, 0 unknown, 0 repo, 0 info"
scan --uboot "$UB1" --repo "$EMPTY" --strict
check "handler only caller: --strict exits 0" 0 "1 manual, 0 automatic"

UB2="$T/ub2"
base_tree "$UB2"
put "$UB2/board/nxp/frdm/spl.c" \
	'void spl_board_init(void)' \
	'{' \
	'	if (fuse_ok())' \
	'		ele_commit(1, NULL, NULL);' \
	'}' \
	'static int other_send(void)' \
	'{' \
	'	return send_msg(ELE_COMMIT_REQ);' \
	'}'
scan --uboot "$UB2" --repo "$EMPTY"
check "second C caller in board/SPL code: AUTO" 0 \
	"AUTO ele_commit board/nxp/frdm/spl.c:4 in spl_board_init" \
	"AUTO ELE_COMMIT_REQ board/nxp/frdm/spl.c:8 in other_send" \
	"1 manual, 2 automatic, 0 unknown"
scan --uboot "$UB2" --repo "$EMPTY" --strict
check "second C caller: --strict exits 1" 1 "2 automatic"

UB3="$T/ub3"
base_tree "$UB3"
put "$UB3/drivers/misc/commit_all.h" \
	"#define COMMIT_ALL() \\" \
	'	ele_commit(0, NULL, NULL)' \
	'static const struct ops ele_ops = {' \
	'	.commit = ele_commit,' \
	'};'
scan --uboot "$UB3" --repo "$EMPTY"
check "call in a macro body: UNKNOWN" 0 \
	"UNKNOWN ele_commit drivers/misc/commit_all.h:2 in macro COMMIT_ALL" \
	"UNKNOWN ele_commit drivers/misc/commit_all.h:4 outside a function" \
	"0 automatic, 2 unknown"
scan --uboot "$UB3" --repo "$EMPTY" --strict
check "UNKNOWN: --strict exits 1" 1 "2 unknown"

# A pointer to the sender, set at file scope or inside a function, is called
# later through the pointer: the call site does not name ele_commit.
UB5="$T/ub5"
base_tree "$UB5"
put "$UB5/board/nxp/frdm/ptr.c" \
	'static int (*commit_fn)(u16, u32 *, u32 *) = ele_commit;' \
	'void board_late_init(void)' \
	'{' \
	'	commit_fn(1, NULL, NULL);' \
	'}' \
	'static void late(void)' \
	'{' \
	'	int (*fn)(u16, u32 *, u32 *);' \
	'' \
	'	fn = ele_commit;' \
	'	fn(0, NULL, NULL);' \
	'	defer_call(&ele_commit);' \
	'}'
scan --uboot "$UB5" --repo "$EMPTY"
check "function pointer to the sender: UNKNOWN" 0 \
	"UNKNOWN ele_commit board/nxp/frdm/ptr.c:1 address taken outside a function" \
	"UNKNOWN ele_commit board/nxp/frdm/ptr.c:10 address taken in late" \
	"UNKNOWN ele_commit board/nxp/frdm/ptr.c:12 address taken in late" \
	"0 automatic, 3 unknown"
check "prototype, definition and U_BOOT_CMD registration stay DEFINE" 0 \
	"DEFINE ele_commit arch/arm/include/asm/mach-imx/ele_api.h:2" \
	"DEFINE ele_commit drivers/misc/imx_ele/ele_api.c:1" \
	"DEFINE ahab_commit arch/arm/mach-imx/ele_ahab.c:10" \
	"DEFINE do_ahab_commit arch/arm/mach-imx/ele_ahab.c:10" \
	"8 defines, 1 manual"
scan --uboot "$UB5" --repo "$EMPTY" --strict
check "function pointer: --strict exits 1" 1 "3 unknown"

# A file-scope alias of the message id, sent by a boot function that never
# names it: the use outside a function is not a definition.
UB8="$T/ub8"
base_tree "$UB8"
put "$UB8/board/nxp/frdm/req.c" \
	'static const unsigned boot_request = ELE_COMMIT_REQ;' \
	'void board_late_init(void)' \
	'{' \
	'	send_msg(boot_request);' \
	'}'
scan --uboot "$UB8" --repo "$EMPTY" --strict
check "file-scope alias of ELE_COMMIT_REQ: UNKNOWN, --strict exits 1" 1 \
	"UNKNOWN ELE_COMMIT_REQ board/nxp/frdm/req.c:1 outside a function" \
	"0 automatic, 1 unknown"
# The same class: a file-scope string holding the command, run later by
# name; a declaration of the name itself stays DEFINE.
UB9="$T/ub9"
base_tree "$UB9"
put "$UB9/board/nxp/frdm/req.c" \
	'extern const u8 ELE_COMMIT_REQ;' \
	'static const char boot_cmd[] = "ahab_commit 1";' \
	'void board_late_init(void)' \
	'{' \
	'	run_command(boot_cmd, 0);' \
	'}'
scan --uboot "$UB9" --repo "$EMPTY" --strict
check "file-scope command string: UNKNOWN; a declaration of the name: DEFINE" 1 \
	"UNKNOWN ahab_commit board/nxp/frdm/req.c:2 outside a function" \
	"DEFINE ELE_COMMIT_REQ board/nxp/frdm/req.c:1" \
	"0 automatic, 1 unknown"

# Environment files.
E="$T/env"
put "$E/chain.env" \
	'# the default environment' \
	'bootcmd=echo boot; run a' \
	'a=if test ${x} = y; then run b; fi' \
	'b=ahab_commit 0x10' \
	'c=ahab_commit 0x20'
scan --env "$E/chain.env" --repo "$EMPTY"
check "bootcmd reaches ahab_commit through run: AUTO with the chain" 0 \
	"AUTO ahab_commit $E/chain.env:4 via bootcmd>a>b"
check "ahab_commit in a variable nothing runs: MANUAL" 0 \
	"MANUAL ahab_commit $E/chain.env:5 via c" "1 manual, 1 automatic, 0 unknown"

put "$E/expand.env" \
	'bootcmd=setenv step commit_it; run ${step}' \
	'commit_it=echo now;' \
	'	ahab_commit 0x10'
scan --env "$E/expand.env" --repo "$EMPTY"
check "run \${var} of a value setenv gives: AUTO" 0 \
	"AUTO ahab_commit $E/expand.env:3 via bootcmd>commit_it"

put "$E/unknown.env" \
	'bootcmd=run ${unknown}' \
	'manual=ahab_commit 1'
scan --env "$E/unknown.env" --repo "$EMPTY"
check "run \${unknown} on the path: UNKNOWN" 0 \
	"UNKNOWN ahab_commit $E/unknown.env:1 via bootcmd>\${unknown}(value not known)" \
	"MANUAL ahab_commit $E/unknown.env:2 via manual"

put "$E/script.env" \
	'bootcmd=bootflow scan -l; run loadscr' \
	'loadscr=fatload mmc 0 ${scriptaddr} boot.scr; source ${scriptaddr}'
scan --env "$E/script.env" --repo "$EMPTY"
check "a boot script the environment does not hold: UNKNOWN" 0 \
	"UNKNOWN ahab_commit $E/script.env:2 via bootcmd>loadscr>source(script not held)" \
	"0 automatic, 1 unknown"

put "$E/cont.env" \
	"bootcmd=echo start; \\" \
	'run x' \
	'x=ahab_commit 1'
scan --env "$E/cont.env" --repo "$EMPTY"
check "backslash-continued value read as one" 0 \
	"AUTO ahab_commit $E/cont.env:3 via bootcmd>x"

# After an environment import every lookup is not known.
put "$E/import.env" \
	'bootcmd=env import -t ${loadaddr}; run next' \
	'next=echo safe'
scan --strict --env "$E/import.env" --repo "$EMPTY"
check "env import then run: UNKNOWN, --strict exits 1" 1 \
	"UNKNOWN ahab_commit $E/import.env:1 via bootcmd>env import(environment reloaded)" \
	"UNKNOWN ahab_commit $E/import.env:1 via bootcmd>next(value not known after env import)"
put "$E/import2.env" \
	'bootcmd=run importbootenv; run next' \
	'importbootenv=env import -t ${loadaddr} ${filesize}' \
	'next=echo safe'
scan --strict --env "$E/import2.env" --repo "$EMPTY"
check "env import inside a called helper: UNKNOWN, --strict exits 1" 1 \
	"UNKNOWN ahab_commit $E/import2.env:2 via bootcmd>importbootenv>env import(environment reloaded)" \
	"UNKNOWN ahab_commit $E/import2.env:1 via bootcmd>next(value not known after env import)"
for w in 'env default -a' 'env load' 'env select mmc' 'setenv -e next x' 'env set -e next x' 'setenv ${v} x'; do
	put "$E/reload.env" "bootcmd=$w; run next" 'next=echo safe'
	scan --strict --env "$E/reload.env" --repo "$EMPTY"
	check "'$w' then run: UNKNOWN, --strict exits 1" 1 "(environment reloaded)" "(value not known after"
done
for w in 'setexpr next sub x y ${next}' 'setexpr.l next 1' 'askenv next' 'editenv next' \
	'env ask next' 'fdt get value next /chosen cmd'; do
	put "$E/setter.env" "bootcmd=$w; run next" 'next=echo safe'
	scan --strict --env "$E/setter.env" --repo "$EMPTY"
	check "'$w' then run next: UNKNOWN, --strict exits 1" 1 \
		"UNKNOWN ahab_commit $E/setter.env:1 via bootcmd>next(value not followed)"
done
for w in 'ru x' 'r${a}n x' 'sourc ${loadaddr}'; do
	put "$E/cmdq.env" "bootcmd=$w" 'x=echo safe'
	scan --strict --env "$E/cmdq.env" --repo "$EMPTY"
	check "'$w': command not known, --strict exits 1" 1 "(command not known)"
done
# U-Boot looks a command name up to its first dot: ahab_commit.x runs
# ahab_commit, run.x runs run, and so on for every name the scan follows.
put "$E/dotcmd.env" 'bootcmd=ahab_commit.x 1'
scan --strict --env "$E/dotcmd.env" --repo "$EMPTY"
check "'ahab_commit.x 1': AUTO, --strict exits 1" 1 "AUTO ahab_commit $E/dotcmd.env:1 via bootcmd"
for w in 'run.x next' 'r.x next' 'ahab_com.x 1' 'env.x set.y next ahab_commit 1; run next'; do
	put "$E/dotrun.env" "bootcmd=$w" 'next=ahab_commit 1'
	scan --strict --env "$E/dotrun.env" --repo "$EMPTY"
	check "'$w': a dot-suffixed name is followed, --strict exits 1" 1 "ahab_commit $E/dotrun.env"
done
for w in 'source.x ${loadaddr}' 'bootflow.x boot' 'bootflow boot.x' 'bootflow b'; do
	put "$E/dotload.env" "bootcmd=$w"
	scan --strict --env "$E/dotload.env" --repo "$EMPTY"
	check "'$w': a script loader, --strict exits 1" 1 "(script not held)"
done
put "$E/local.env" 'bootcmd=next=commit_it; run ${next}' 'commit_it=ahab_commit 1'
scan --env "$E/local.env" --repo "$EMPTY"
check "hush local name=value gives a run target: AUTO" 0 \
	"AUTO ahab_commit $E/local.env:2 via bootcmd>commit_it"
put "$E/setf.env" 'bootcmd=setenv -f step commit_it; run ${step}' 'commit_it=ahab_commit 1'
scan --env "$E/setf.env" --repo "$EMPTY"
check "setenv -f value is followed: AUTO" 0 \
	"AUTO ahab_commit $E/setf.env:2 via bootcmd>commit_it"
put "$E/nested.env" 'bootcmd=run setup; run next; run final' \
	"setup=setenv next 'setenv final ahab_commit 1'" 'next=echo safe' 'final=echo safe'
scan --strict --env "$E/nested.env" --repo "$EMPTY"
check "a setenv inside a value setenv gives is followed: AUTO, --strict exits 1" 1 \
	"AUTO ahab_commit $E/nested.env:2 via bootcmd>final"
put "$E/nested3.env" 'bootcmd=run setup; run a; run b; run c' \
	"setup=setenv a \"setenv b 'c=ahab_commit; env set c ahab_commit 2'\"" \
	'a=echo safe' 'b=echo safe' 'c=echo safe'
scan --strict --env "$E/nested3.env" --repo "$EMPTY"
check "setenv, hush local and env set nested three deep: AUTO" 1 \
	"AUTO ahab_commit $E/nested3.env:2 via bootcmd>c"
for w in 'setenv.x' 'env.x set'; do
	put "$E/dotset.env" "bootcmd=$w next ahab_commit 1; run next" 'next=echo safe'
	scan --strict --env "$E/dotset.env" --repo "$EMPTY"
	check "'$w' sets a value that is followed: AUTO" 1 \
		"AUTO ahab_commit $E/dotset.env:1 via bootcmd>next"
done
# A command named by a whole expansion runs the expanded words followed by
# the rest of the command: an empty prefix leaves ahab_commit as the name.
put "$E/prefix.env" 'prefix=' 'bootcmd=${prefix} ahab_commit 1'
scan --strict --env "$E/prefix.env" --repo "$EMPTY"
check "'\${prefix} ahab_commit 1' with prefix empty: AUTO, --strict exits 1" 1 \
	"AUTO ahab_commit $E/prefix.env:2 via bootcmd"
put "$E/prefix_safe.env" 'prefix=echo' 'bootcmd=${prefix} ahab_commit 1'
scan --strict --env "$E/prefix_safe.env" --repo "$EMPTY"
check "'\${prefix} ahab_commit 1' with prefix=echo: no finding" 0 \
	"0 manual, 0 automatic, 0 unknown"
for w in 'prefix=|${prefix} run next|next=ahab_commit 1' \
	'prefix=|${prefix} setenv next ahab_commit 1; run next|next=echo safe' \
	'prefix=echo|setenv prefix; ${prefix} run next|next=ahab_commit 1' \
	'prefix=echo|env delete -f prefix; ${prefix} run next|next=ahab_commit 1'; do
	IFS='|' read -r v1 v2 v3 <<<"$w"
	put "$E/prefix_run.env" "$v1" "bootcmd=$v2" "$v3"
	scan --strict --env "$E/prefix_run.env" --repo "$EMPTY"
	check "'$v2' ($v1): the words after the expansion are followed, AUTO" 1 \
		"AUTO ahab_commit $E/prefix_run.env:"
done
put "$E/prefix_del.env" 'prefix=echo' 'bootcmd=env delete ${v}; ${prefix} ahab_commit 1'
scan --strict --env "$E/prefix_del.env" --repo "$EMPTY"
check "env delete of a variable the scan cannot name: UNKNOWN" 1 \
	"(environment reloaded)"
put "$E/prefix_self.env" 'x=${x} a' 'bootcmd=${x} b'
scan --strict --env "$E/prefix_self.env" --repo "$EMPTY"
check "a value that expands into itself ends: UNKNOWN" 1 \
	"UNKNOWN ahab_commit -:0 via setenv(expansion limit)" "(command not known)"
# A for loop sets its variable to each listed word.
put "$E/for_var.env" 'bootcmd=c=echo; for c in ahab_commit; do ${c} 1; done'
scan --strict --env "$E/for_var.env" --repo "$EMPTY"
check "'c=echo; for c in ahab_commit; do \${c} 1; done': UNKNOWN, --strict exits 1" 1 \
	"UNKNOWN ahab_commit $E/for_var.env:1 via bootcmd>\${c}(value not followed)"
put "$E/for_env.env" 'c=echo' 'bootcmd=for c in ahab_commit; do ${c} 1; done'
scan --strict --env "$E/for_env.env" --repo "$EMPTY"
check "a for variable over an environment variable: UNKNOWN" 1 \
	"UNKNOWN ahab_commit $E/for_env.env:2 via bootcmd>\${c}(value not followed)"
put "$E/for_run.env" 'c=echo' 'bootcmd=for c in ahab_commit; do run ${c}; done'
scan --strict --env "$E/for_run.env" --repo "$EMPTY"
check "a for variable as a run target: UNKNOWN" 1 "UNKNOWN ahab_commit $E/for_run.env:2"
put "$E/for_echo.env" 'bootcmd=for c in a b; do echo ${c}; done'
scan --strict --env "$E/for_echo.env" --repo "$EMPTY"
check "a for variable only echoed: no finding" 0 "0 manual, 0 automatic, 0 unknown"

# Shell forms the scan does not model are UNKNOWN, whatever else the
# command holds: a { } group, a ( ) subshell, a function definition, a
# command substitution, a pipe, a background job, a case statement.
for w in '{ ahab_commit 1; }' '{ahab_commit 1;}' '( ahab_commit 1 )' \
	'f() { ahab_commit 1; }; f' 'f () { ahab_commit 1; }; f' \
	'echo $(ahab_commit 1)' 'echo "$(ahab_commit 1)"' 'echo `ahab_commit 1`' \
	'echo "`ahab_commit 1`"' 'echo x | ahab_commit 1' 'ahab_commit 1 &' \
	'case x in x) ahab_commit 1;; esac' 'case x in' 'function f' 'echo ${x'; do
	put "$E/syntax.env" "bootcmd=$w"
	scan --strict --env "$E/syntax.env" --repo "$EMPTY"
	check "'$w': shell syntax not modelled, --strict exits 1" 1 \
		"(shell syntax not modelled)"
done
put "$E/group.env" 'bootcmd=run next' 'next={ ahab_commit 1; }'
scan --strict --env "$E/group.env" --repo "$EMPTY"
check "a { } group reached through run: UNKNOWN and the command inside: AUTO" 1 \
	"UNKNOWN ahab_commit $E/group.env:2 via bootcmd>next>{(shell syntax not modelled)" \
	"AUTO ahab_commit $E/group.env:2 via bootcmd>next"
# Quotes and backslashes in a command name are removed as hush removes them,
# and a backslash inside single quotes is not an escape.
for w in 'ahab_\commit 1' '\ahab_commit 1' 'ahab_"commit" 1' '"ahab"_commit 1' \
	"'ahab'_commit 1" "ahab_'c'ommit.x 1" 'ahab_c""ommit 1' "if true; \"then\" ahab_commit 1; fi" \
	"echo 'a\\'; ahab_commit 1" 'echo "a\\"; ahab_commit 1'; do
	put "$E/escape.env" "bootcmd=$w"
	scan --strict --env "$E/escape.env" --repo "$EMPTY"
	check "'$w': AUTO, --strict exits 1" 1 "AUTO ahab_commit $E/escape.env:1 via bootcmd"
done
for w in 'ru\n next' 'r"u"n next' "'run' next" 'run "next"' 'run ne\xt' \
	"s'etenv' nx ahab_commit 1; run nx" 'env s\et nx ahab_commit 1; run nx' \
	'setenv nx "ahab_"commit; run nx' 'nx=ahab\_commit; run ${nx}'; do
	put "$E/escrun.env" "bootcmd=$w" 'next=ahab_commit 1'
	scan --strict --env "$E/escrun.env" --repo "$EMPTY"
	check "'$w': quoted or escaped names followed, --strict exits 1" 1 \
		"AUTO ahab_commit $E/escrun.env:"
done
for w in 'ahab_\c 1' 'r\u 1'; do
	put "$E/escabbr.env" "bootcmd=$w"
	scan --strict --env "$E/escabbr.env" --repo "$EMPTY"
	check "'$w': an escaped abbreviation is not known, --strict exits 1" 1 "(command not known)"
done
put "$E/plain.env" 'bootcmd=echo "a (b) {c}" '"'d | e & f'"'; run next' 'next=echo safe'
scan --strict --env "$E/plain.env" --repo "$EMPTY"
check "quoted ( ) { } | & are text: no finding, --strict exits 0" 0 \
	"0 manual, 0 automatic, 0 unknown"
put "$E/macro.env" '#define COMMIT ahab_commit 1' 'bootcmd=COMMIT' 'bootcmd ahab_commit 1'
scan --strict --env "$E/macro.env" --repo "$EMPTY"
check "an environment line the reader cannot parse names the command: UNKNOWN" 1 \
	"UNKNOWN ahab_commit $E/macro.env:1 (in a preprocessor directive)" \
	"UNKNOWN ahab_commit $E/macro.env:3 (line not parsed)"
# A #defined name used in a value is replaced by the preprocessor.
put "$E/macro_run.env" '#define R run' 'bootcmd=R next' 'next=ahab_commit 1'
scan --strict --env "$E/macro_run.env" --repo "$EMPTY"
check "a #defined name in a value: UNKNOWN, --strict exits 1" 1 \
	"UNKNOWN ahab_commit $E/macro_run.env:1 via bootcmd(macro R not followed)"
put "$E/macro_inc.h" '#define R run'
put "$E/macro_inc.env" '#include "macro_inc.h"' 'bootcmd=R next' 'next=ahab_commit 1'
scan --strict --env "$E/macro_inc.env" --repo "$EMPTY"
check "a name #defined in an included file: UNKNOWN" 1 \
	"UNKNOWN ahab_commit $E/macro_inc.h:1 via bootcmd(macro R not followed)"
put "$E/macro_name.env" '#define B bootcmd' 'B=run next' 'next=ahab_commit 1'
scan --strict --env "$E/macro_name.env" --repo "$EMPTY"
check "a #defined variable name: UNKNOWN" 1 \
	"UNKNOWN ahab_commit $E/macro_name.env:1 via B(macro B not followed)"
put "$E/macro_cfg.env" 'bootcmd=CONFIG_X next' 'next=ahab_commit 1'
scan --strict --env "$E/macro_cfg.env" --repo "$EMPTY"
check "a CONFIG_ symbol in a value: UNKNOWN" 1 \
	"UNKNOWN ahab_commit $E/macro_cfg.env:1 via bootcmd(macro CONFIG_X not followed)"
put "$E/macro_unused.env" '#define R run' 'bootcmd=echo safe' 'next=ahab_commit 1'
scan --strict --env "$E/macro_unused.env" --repo "$EMPTY"
check "a #define no value uses: no UNKNOWN" 0 "1 manual, 0 automatic, 0 unknown"
UB6="$T/ub6"
put "$UB6/configs/x_defconfig" 'CONFIG_BOOTCOMMAND=run z' 'CONFIG_PREBOOT="run z'
put "$UB6/x.env" 'bootcmd=echo safe'
scan --strict --uboot "$UB6" --env "$UB6/x.env" --defconfig "$UB6/configs/x_defconfig" --repo "$EMPTY"
check "a defconfig bootcmd or preboot that is not a quoted string: UNKNOWN" 1 \
	"UNKNOWN ahab_commit configs/x_defconfig:1 via bootcmd(value not parsed)" \
	"UNKNOWN ahab_commit configs/x_defconfig:2 via preboot(value not parsed)"

put "$E/loop.env" \
	'bootcmd=run p' \
	'p=run q' \
	'q=run p'
scan --env "$E/loop.env" --repo "$EMPTY"
check "run loop between two variables ends" 0 \
	"0 manual, 0 automatic, 0 unknown"

lines=('bootcmd=run v0')
for i in $(seq 0 39); do lines+=("v$i=run v$((i + 1))"); done
lines+=('v40=ahab_commit 1')
put "$E/deep.env" "${lines[@]}"
scan --env "$E/deep.env" --repo "$EMPTY"
check "a chain past the depth limit: UNKNOWN, not MANUAL" 0 "(depth limit)" \
	"UNKNOWN ahab_commit $E/deep.env:42 via v40(not reached, depth limit hit)" \
	"0 manual, 0 automatic, 2 unknown"

UB4="$T/ub4"
put "$UB4/include/env/common.env" 'z=ahab_commit 1'
put "$UB4/board/x/x.env" '#include <env/common.env>' '#include <env/absent.env>'
put "$UB4/configs/x_defconfig" 'CONFIG_BOOTCOMMAND="echo \"go\"; run z"'
scan --uboot "$UB4" --env "$UB4/board/x/x.env" \
	--defconfig "$UB4/configs/x_defconfig" --repo "$EMPTY"
check "defconfig bootcmd and an include: AUTO" 0 \
	"AUTO ahab_commit include/env/common.env:1 via bootcmd>z" \
	"UNKNOWN ahab_commit board/x/x.env:2 via #include<env/absent.env>(not read)"

put "$E/nobootcmd.env" 'other=echo hi'
scan --env "$E/nobootcmd.env" --repo "$EMPTY"
check "no bootcmd: UNKNOWN" 0 "UNKNOWN ahab_commit -:0 via bootcmd(not defined)"

# += appends to every value a variable can hold, and a conditional += leaves
# the value without the append possible too.
put "$E/append_alt.env" 'bootcmd=run next' '#ifdef A' 'next=run' '#else' 'next=echo' '#endif' \
	'next+= commit_it' 'commit_it=ahab_commit 1'
scan --strict --env "$E/append_alt.env" --repo "$EMPTY"
check "+= after conditional values appends to each: AUTO, --strict exits 1" 1 \
	"AUTO ahab_commit $E/append_alt.env:8 via bootcmd>next>commit_it"
put "$E/append_cond.env" 'bootcmd=run next' 'next=echo; ahab_commit' '#ifdef A' 'next+=_status' '#endif'
scan --strict --env "$E/append_cond.env" --repo "$EMPTY"
check "a conditional += keeps the value without it: AUTO, --strict exits 1" 1 \
	"AUTO ahab_commit $E/append_cond.env:2 via bootcmd>next"
put "$E/append_inc.h" 'next+=_status'
put "$E/append_inc.env" 'bootcmd=run next' 'next=echo; ahab_commit' '#ifdef A' \
	'#include "append_inc.h"' '#endif'
scan --strict --env "$E/append_inc.env" --repo "$EMPTY"
check "a += in a file included under a conditional keeps the value without it: AUTO" 1 \
	"AUTO ahab_commit $E/append_inc.env:2 via bootcmd>next"
put "$E/append_cont.env" 'bootcmd=run next' '#ifdef A' 'next=run' '#else' 'next=echo' '#endif' \
	'next+= commit_it;' '  echo done' 'commit_it=ahab_commit 1'
scan --strict --env "$E/append_cont.env" --repo "$EMPTY"
check "a continued += line appends to each value: AUTO" 1 \
	"AUTO ahab_commit $E/append_cont.env:9 via bootcmd>next>commit_it"
put "$E/append_plain.env" 'bootcmd=run next' 'next=echo; ahab_commit' 'next+=_status'
scan --strict --env "$E/append_plain.env" --repo "$EMPTY"
check "an unconditional += replaces the value: no finding, --strict exits 0" 0 \
	"0 manual, 0 automatic, 0 unknown"
lines=('bootcmd=run v' 'v=echo')
for i in $(seq 1 7); do lines+=('#ifdef A' "v+=$i" '#endif'); done
put "$E/append_many.env" "${lines[@]}"
scan --strict --env "$E/append_many.env" --repo "$EMPTY"
check "conditional += past the value limit: UNKNOWN, --strict exits 1" 1 \
	"UNKNOWN ahab_commit $E/append_many.env:22 via v(too many values)"

# A fixture repository.
R="$T/repo"
put "$R/scripts/fuse.sh" \
	'#!/bin/sh' \
	'# ahab_commit stays a manual step' \
	'echo run ahab_commit 0x10 by hand'
put "$R/secure-key-handling/client/c.h" 'enum ele_commit state; /* ele_commit */'
put "$R/docs/notes.md" 'ahab_commit is documented here'
put "$R/test/x_test.sh" 'ahab_commit 1'
put "$R/other/x.sh" 'ahab_commit 1'
git -C "$R" init -q
git -C "$R" add -A
scan --repo "$R"
check "repository script: REPO, comment: INFO" 0 \
	"REPO ahab_commit scripts/fuse.sh:3" \
	"INFO ahab_commit scripts/fuse.sh:2" \
	"REPO ele_commit secure-key-handling/client/c.h:1 as enum tag" \
	"INFO ele_commit secure-key-handling/client/c.h:1" \
	"0 automatic, 0 unknown, 2 repo, 2 info"
not_scanned() {
	[[ "$OUT" != *docs/notes.md* && "$OUT" != *x_test.sh* && "$OUT" != *other/x.sh* ]]
}
expect "docs/, test/ and other dirs not scanned" not_scanned
scan --repo "$R" --strict
check "REPO only: --strict exits 0" 0 "2 repo"

# Usage errors.
scan --uboot "$T/absent" --repo "$EMPTY"
check "missing tree exits 2" 2 "no such directory"
scan --env "$T/absent.env" --repo "$EMPTY"
check "missing env file exits 2" 2 "no such file"
scan --bogus
check "unknown option exits 2" 2 "unrecognized arguments"
scan --repo "$T/env"
check "a repository that is not git exits 2" 2 "git ls-files failed"
scan --help
check "--help exits 0" 0 "usage: ele-commit-scan.py" "--strict"

finish

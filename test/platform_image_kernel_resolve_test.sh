#!/usr/bin/env bash
# Offline checks of scripts/platform-image-kernel-resolve.sh (#314): --check on
# fixture .config files, the Kconfig locator on a stub source tree, --resolve
# against a stub Makefile and merge_config.sh, DRIFT and usage errors. Every
# fixture is written here, at run time.
set -euo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
export LC_ALL=C

script=$ROOT/scripts/platform-image-kernel-resolve.sh
tmp=$(cd "$TMP_ROOT" && pwd -P)

# A layer: the table, a bbappend that lists two.cfg before one.cfg, the fragments.
layer=$tmp/layer
mkdir -p "$layer/linux/files"
printf '%s\n' '# fixture table' 'A=y' 'B=n' 'C=0xb0' 'D=y' >"$layer/kernel-required.txt"
# shellcheck disable=SC2016 # bitbake syntax, written literally
printf '%s\n' 'FILESEXTRAPATHS:prepend := "${THISDIR}/files:"' \
	'SRC_URI += "file://two.cfg file://one.cfg"' \
	'SRC_URI += "file://fix.patch"' >"$layer/linux/x.bbappend"
printf '%s\n' '# one' 'CONFIG_A=y' '# CONFIG_B is not set' 'CONFIG_C=0xb0' >"$layer/linux/files/one.cfg"
printf '%s\n' 'CONFIG_D=y' >"$layer/linux/files/two.cfg"
fx=(--table "$layer/kernel-required.txt" --bbappend "$layer/linux/x.bbappend")

printf '%s\n' '# Automatically generated file; DO NOT EDIT.' 'CONFIG_A=y' '# CONFIG_B is not set' \
	'CONFIG_C=0xb0' 'CONFIG_D=y' >"$tmp/good.config"

expect "the script is executable in git (mode 100755), so direct invocation works" \
	test "$(git -C "$ROOT" ls-files -s -- scripts/platform-image-kernel-resolve.sh | cut -c1-6)" = 100755
expect "the script is executable on disk" test -x "$script"

run bash "$script" --help
check "--help exits 0 and names both modes" 0 "--check CONFIG" "--resolve --src DIR"

run bash "$script" --check "$tmp/good.config" "${fx[@]}"
check "a .config with every wanted value: all KEPT, exit 0" 0 \
	"KEPT     required A: want y, got y" "KEPT     required C: want 0xb0, got 0xb0" \
	"SUMMARY kernel-resolve: 4 kept, 0 dropped, 0 changed, 0 unknown"

# A unset, C another value, B missing (missing counts as n), D missing.
printf '%s\n' '# CONFIG_A is not set' 'CONFIG_C=176' >"$tmp/bad.config"
run bash "$script" --check "$tmp/bad.config" "${fx[@]}"
check "an unset y symbol is DROPPED, another value CHANGED, a missing n symbol KEPT" 1 \
	"DROPPED  required A: want y, got n" "CHANGED  required C: want 0xb0, got 176" \
	"KEPT     required B: want n, got missing" "DROPPED  required D: want y, got missing" \
	"SUMMARY kernel-resolve: 1 kept, 2 dropped, 1 changed, 0 unknown"
printf '%s\n' 'CONFIG_A=y' 'CONFIG_B=y' 'CONFIG_C=0xb0' 'CONFIG_D=y' >"$tmp/bset.config"
run bash "$script" --check "$tmp/bset.config" "${fx[@]}"
check "a wanted-n symbol set to y is CHANGED" 1 "CHANGED  required B: want n, got y"

# A stub source tree: A (in a subdirectory, with a continued depends on line and
# a help text that names other keywords), C inside an if, D inside a menu with
# a depends on, E selecting A; B has no entry.
srcd=$tmp/src
mkdir -p "$srcd/sub"
printf '%s\n' 'source "sub/Kconfig"' '' 'if G' 'config C' '	hex "c"' 'endif' '' \
	'menu "m"' '	depends on H' 'config D' '	bool "d"' 'endmenu' '' \
	'config E' '	bool' '	select A if F' >"$srcd/Kconfig"
# shellcheck disable=SC1003 # a Kconfig line continuation, written literally
printf '%s\n' '# sub' 'menuconfig A' '	bool "a"' '	depends on E && \' '		F' '	help' \
	'	  config NOT_A_SYMBOL appears in help text.' '	  depends on NOT_THIS' '' \
	'	  if NOT_THIS_EITHER' 'config E2' '	bool' >"$srcd/sub/Kconfig"
run bash "$script" --check "$tmp/bad.config" --src "$srcd" "${fx[@]}"
check "--src: a symbol with no Kconfig entry is UNKNOWN" 1 "UNKNOWN  required B: want n, got missing" \
	"SUMMARY kernel-resolve: 0 kept, 2 dropped, 1 changed, 1 unknown"
check "--src: a DROPPED symbol cites its definition, depends on (joined) and selecter" 1 \
	"defined at sub/Kconfig:2" "sub/Kconfig:4: depends on E && F" "selected at Kconfig:16 (config E)"
check "--src: enclosing if and menu conditions are cited" 1 "Kconfig:9: menu depends on H"
expect "--src: help text is not read as Kconfig" test "${OUT##*NOT_THIS*}" = "$OUT"
expect "--src: a CHANGED symbol gets no citation" test "${OUT##*defined at Kconfig:4*}" = "$OUT"
printf '%s\n' 'CONFIG_A=y' '# CONFIG_C is not set' >"$tmp/c.config"
run bash "$script" --check "$tmp/c.config" --src "$srcd" "${fx[@]}"
check "--src: an if block's condition is cited for a DROPPED symbol inside it" 1 \
	"defined at Kconfig:4" "Kconfig:3: if G"

# DRIFT: a fragment line the table lacks, and a table line no fragment sets.
cp -R "$layer" "$tmp/drift"
printf '%s\n' 'CONFIG_X=y' >>"$tmp/drift/linux/files/one.cfg"
dx=(--table "$tmp/drift/kernel-required.txt" --bbappend "$tmp/drift/linux/x.bbappend")
printf '%s\n' 'CONFIG_X=y' >>"$tmp/good.config"
run bash "$script" --check "$tmp/good.config" "${dx[@]}"
check "a fragment line the table lacks is DRIFT, exit 1" 1 \
	"DRIFT    X: one.cfg:5 sets y, kernel-required.txt lacks it" "KEPT     fragment X: want y, got y" \
	"SUMMARY kernel-resolve: 5 kept, 0 dropped, 0 changed, 0 unknown" "1 drift"
run bash "$script" --check "$tmp/good.config" --required-only "${dx[@]}"
check "--required-only: the table's symbols alone, no DRIFT" 0 \
	"SUMMARY kernel-resolve: 4 kept, 0 dropped, 0 changed, 0 unknown"
expect "--required-only: no DRIFT line" test "${OUT##*DRIFT*}" = "$OUT"
printf '%s\n' 'E=y' >>"$tmp/drift/kernel-required.txt"
printf '%s\n' 'CONFIG_D=m' >"$tmp/drift/linux/files/two.cfg"
run bash "$script" --check "$tmp/good.config" "${dx[@]}"
check "a table line no fragment sets, and a value the fragment disagrees with, are DRIFT" 1 \
	"DRIFT    E: kernel-required.txt has y, no fragment sets it" \
	"DRIFT    D: two.cfg:1 sets m, kernel-required.txt has y"

# --resolve against a stub tree: the Makefile and merge_config.sh log their
# arguments; the defconfig target writes the fixture .config.
stub=$tmp/stub
mkdir -p "$stub/scripts/kconfig"
cp "$srcd/Kconfig" "$stub/Kconfig"
printf '%s\n' 'config A' 'config B' 'config D' >"$stub/Kconfig.more"
# shellcheck disable=SC2016 # make and sh syntax, written literally
printf 'imx_test_defconfig olddefconfig:\n\t@echo "make ARCH=$(ARCH) O=$(O) CROSS=$(CROSS_COMPILE) $@" >>"$(STUB_LOG)"\n\t@cp "$(STUB_CONFIG)" "$(O)/.config"\n' >"$stub/Makefile"
# shellcheck disable=SC2016
printf '%s\n' '#!/bin/sh' 'echo "merge ARCH=$ARCH $*" >>"$STUB_LOG"' >"$stub/scripts/kconfig/merge_config.sh"
chmod +x "$stub/scripts/kconfig/merge_config.sh"
printf '%s\n' 'CONFIG_A=y' '# CONFIG_B is not set' 'CONFIG_C=0xb0' 'CONFIG_D=y' >"$tmp/stub.config"
out=$tmp/out
runr() { # runr ARGS...: --resolve against the stub, a fresh log
	rm -f "$tmp/stub.log"
	run env STUB_LOG="$tmp/stub.log" STUB_CONFIG="$tmp/stub.config" bash "$script" --resolve --src "$stub" \
		--defconfig imx_test_defconfig --out "$out" "${fx[@]}" "$@"
}
runr --cross xx-
check "--resolve: the stub tree resolves, then --check --src passes" 0 \
	"SUMMARY kernel-resolve: 4 kept, 0 dropped, 0 changed, 0 unknown"
expect "--resolve: defconfig, merge (bbappend order) and olddefconfig, with ARCH, O= and CROSS_COMPILE" \
	test "$(<"$tmp/stub.log")" = "make ARCH=arm64 O=$out CROSS=xx- imx_test_defconfig
merge ARCH=arm64 -m -O $out $out/.config $layer/linux/files/two.cfg $layer/linux/files/one.cfg
make ARCH=arm64 O=$out CROSS=xx- olddefconfig"
expect "--resolve: with --cross there is no host-compiler warning" test "${OUT##*WARN host compiler*}" = "$OUT"
runr
check "--resolve without --cross warns and goes on" 0 "WARN host compiler: toolchain-dependent symbols unreliable"
read -r first <"$tmp/stub.log"
expect "--resolve without --cross: no CROSS_COMPILE" test "$first" = "make ARCH=arm64 O=$out CROSS= imx_test_defconfig"
printf '%s\n' 'CONFIG_A=y' >"$tmp/stub.config"
runr --cross xx-
check "--resolve: a symbol the resolved .config drops fails" 1 "DROPPED  required D: want y, got missing"

# Usage and input errors exit 2.
run bash "$script"
check "no mode: exit 2" 2 "give --check CONFIG or --resolve"
run bash "$script" --check
check "--check without CONFIG: exit 2" 2 "--check needs an argument"
run bash "$script" --check "$tmp/good.config" --bogus
check "an unknown argument: exit 2" 2 "unknown argument: --bogus"
run bash "$script" --check "$tmp/no-such.config" "${fx[@]}"
check "a missing .config: exit 2" 2 "no config file"
run bash "$script" --resolve --defconfig x --out "$out" "${fx[@]}"
check "--resolve without --src: exit 2" 2 "--resolve needs --src DIR"
run bash "$script" --resolve --src "$stub" --out "$out" "${fx[@]}"
check "--resolve without --defconfig: exit 2" 2 "--resolve needs --defconfig NAME"
run bash "$script" --check "$tmp/good.config" --check "$tmp/good.config"
check "two modes: exit 2" 2 "exclusive"
printf '%s\n' 'SRC_URI += "file://fix.patch"' >"$tmp/nocfg.bbappend"
run bash "$script" --check "$tmp/good.config" --bbappend "$tmp/nocfg.bbappend"
check "a bbappend with no .cfg fragment: exit 2" 2 "lists no .cfg fragment"

# BitBake backslash continuations: a SRC_URI assignment may span physical lines.
printf '%s\n' 'CONFIG_X=y' >"$layer/linux/files/cont.cfg"
# shellcheck disable=SC1003 # a BitBake line continuation, written literally
printf '%s\n' 'SRC_URI += "file://one.cfg \' '    file://cont.cfg \' '    file://fix.patch"' >"$layer/linux/m1.bbappend"
run bash "$script" --check "$tmp/good.config" --table "$layer/kernel-required.txt" --bbappend "$layer/linux/m1.bbappend"
check "a SRC_URI over three lines: first-line and continued fragments are both checked" 1 \
	"KEPT     required A: want y, got y" "DRIFT    X: cont.cfg:1 sets y, kernel-required.txt lacks it"
runr --cross xx- --bbappend "$layer/linux/m1.bbappend"
expect "--resolve: a continued fragment is merged after the first-line fragment" \
	test "$(<"$tmp/stub.log")" = "make ARCH=arm64 O=$out CROSS=xx- imx_test_defconfig
merge ARCH=arm64 -m -O $out $out/.config $layer/linux/files/one.cfg $layer/linux/files/cont.cfg
make ARCH=arm64 O=$out CROSS=xx- olddefconfig"
# shellcheck disable=SC1003
printf '%s\n' 'SRC_URI += "file://fix.patch \' '    file://cont.cfg"' >"$layer/linux/m2.bbappend"
run bash "$script" --check "$tmp/good.config" --table "$layer/kernel-required.txt" --bbappend "$layer/linux/m2.bbappend"
check "a fragment listed only on a continuation line is found" 1 "DRIFT    X: cont.cfg:1 sets y"
# shellcheck disable=SC1003
printf '%s\n' 'FOO = "a \' '    file://nope.cfg"' 'SRC_URI += "file://one.cfg"' >"$layer/linux/m3.bbappend"
run bash "$script" --check "$tmp/good.config" --required-only --table "$layer/kernel-required.txt" --bbappend "$layer/linux/m3.bbappend"
check "a .cfg on the continuation of another variable is not collected" 0 \
	"SUMMARY kernel-resolve: 4 kept, 0 dropped, 0 changed, 0 unknown"
# shellcheck disable=SC1003
printf '%s\n' 'SRC_URI += "file://one.cfg" \' >"$layer/linux/m4.bbappend"
run bash "$script" --check "$tmp/good.config" --required-only --table "$layer/kernel-required.txt" --bbappend "$layer/linux/m4.bbappend"
check "a trailing backslash on the last line keeps the words before it" 0 \
	"SUMMARY kernel-resolve: 4 kept, 0 dropped, 0 changed, 0 unknown"
# shellcheck disable=SC1003
printf '%s' 'SRC_URI += "file://one.cfg" \' >"$layer/linux/m5.bbappend"
run bash "$script" --check "$tmp/good.config" --required-only --table "$layer/kernel-required.txt" --bbappend "$layer/linux/m5.bbappend"
check "a trailing backslash with no final newline exits cleanly" 0 \
	"SUMMARY kernel-resolve: 4 kept, 0 dropped, 0 changed, 0 unknown"

# The defaults read the repository's table and bbappend.
while IFS= read -r l || [ -n "$l" ]; do
	case $l in '' | '#'*) continue ;; esac
	if [ "${l#*=}" = n ]; then echo "# CONFIG_${l%%=*} is not set"; else echo "CONFIG_$l"; fi
done <"$ROOT/platform-image/kernel-required.txt" >"$tmp/repo.config"
run bash "$script" --check "$tmp/repo.config" --required-only
check "the defaults: the repository's table, every symbol KEPT" 0 "SUMMARY kernel-resolve:" " 0 dropped, 0 changed, 0 unknown"

finish

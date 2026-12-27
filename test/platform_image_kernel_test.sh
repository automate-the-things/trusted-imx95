#!/usr/bin/env bash
# Offline checks of the kernel hardening fragment (issue #14).
set -euo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

kdir=$ROOT/platform-image/recipes-kernel/linux
bbappend=$kdir/linux-imx_%.bbappend
frag=$kdir/files/hardening.cfg
layer=$ROOT/platform-image/conf/layer.conf

# Symbols the fragment must not name: modules, module signing, lockdown,
# compat, toolchain-dependent and removed options.
out_re='^(MODULES|MODULE_SIG[A-Z0-9_]*|SECURITY_LOCKDOWN_LSM[A-Z0-9_]*|LOCK_DOWN_KERNEL_FORCE_[A-Z0-9_]*|COMPAT|SHADOW_CALL_STACK|CFI_CLANG|ARM64_BTI_KERNEL|ARM64_MTE|KASAN_HW_TAGS|UNWIND_PATCH_PAC_INTO_SCS|DEBUG_RODATA|DEBUG_CREDENTIALS|REFCOUNT_FULL|RANDOM_TRUST_CPU|RANDOM_TRUST_BOOTLOADER|DEBUG_SET_MODULE_RONX|PAGE_POISONING_ZERO)$'
val_re='^(y|n|-?[0-9]+|0x[0-9a-fA-F]+)$'

# The complete required symbol=value set: every assignment the fragment makes,
# read from the table scripts/platform-image-kernel-config.sh checks the
# generated .config against, so the two cannot drift apart.
reqfile=$ROOT/platform-image/kernel-required.txt
REQUIRED=()
FTPM_REQ=()
ftpmfrag=$kdir/files/ftpm.cfg
IMA_REQ=()
imafrag=$kdir/files/ima.cfg
# The xkmsd node's section (issue #24): every line between its two marker
# comments belongs to xkmsd-node.cfg.
XKMSD_REQ=()
xkmsdfrag=$kdir/files/xkmsd-node.cfg
xkmsd_begin='# xkmsd node (issue #24), set by xkmsd-node.cfg.'
xkmsd_end='# End of the xkmsd node section.'
xsec=0 xbegins=0 xends=0
# The watchdog section (issue #204): every line between its two marker
# comments belongs to watchdog.cfg.
WDOG_REQ=()
wdogfrag=$kdir/files/watchdog.cfg
wdog_begin='# watchdog (issue #204), set by watchdog.cfg.'
wdog_end='# End of the watchdog section.'
wsec=0 wbegins=0 wends=0
while IFS= read -r l || [ -n "$l" ]; do
	case $l in
	"$xkmsd_begin") xsec=1 xbegins=$((xbegins + 1)) && continue ;;
	"$xkmsd_end") xsec=0 xends=$((xends + 1)) && continue ;;
	"$wdog_begin") wsec=1 wbegins=$((wbegins + 1)) && continue ;;
	"$wdog_end") wsec=0 wends=$((wends + 1)) && continue ;;
	esac
	case $l in '' | '#'*) continue ;; esac
	if [ "$xsec" -eq 1 ]; then
		XKMSD_REQ+=("$l")
		continue
	fi
	if [ "$wsec" -eq 1 ]; then
		WDOG_REQ+=("$l")
		continue
	fi
	# The firmware TPM symbols belong to ftpm.cfg, the IMA ones (issue #284) to
	# ima.cfg, the xkmsd node's (issue #24) to xkmsd-node.cfg, the rest to
	# hardening.cfg.
	case $l in
	TCG_TPM=* | TCG_FTPM_TEE=*) FTPM_REQ+=("$l") ;;
	INTEGRITY=* | IMA=* | IMA_*=* | EVM=* | CRYPTO_SHA256=*) IMA_REQ+=("$l") ;;
	*) REQUIRED+=("$l") ;;
	esac
done <"$reqfile"
expect "the shared required table has entries" test "${#REQUIRED[@]}" -gt 20
expect "the required table names both firmware TPM symbols" test "${#FTPM_REQ[@]}" -eq 2
expect "the required table names the IMA symbols" test "${#IMA_REQ[@]}" -ge 8

# symbols FILE: prints "SYMBOL VALUE" per non-comment, non-blank line (VALUE n
# for "# CONFIG_X is not set"), or "BAD <line>" for a malformed one.
symbols() {
	local l sym val
	while IFS= read -r l || [ -n "$l" ]; do
		if [[ $l =~ ^#\ CONFIG_([A-Z0-9_]+)\ is\ not\ set$ ]]; then
			echo "${BASH_REMATCH[1]} n"
		elif [[ $l =~ ^CONFIG_([A-Z0-9_]+)=(.+)$ ]]; then
			sym=${BASH_REMATCH[1]} val=${BASH_REMATCH[2]}
			if [[ $val =~ $val_re ]]; then echo "$sym $val"; else echo "BAD $l"; fi
		elif [[ -z $l || $l == '#'* && ! $l =~ ^#\ CONFIG_ ]]; then
			continue
		else
			echo "BAD $l"
		fi
	done <"$1"
}

# value_of FILE SYM: the value the fragment gives SYM.
value_of() {
	local s v
	while read -r s v; do
		[ "$s" = "$2" ] && { echo "$v"; return 0; }
	done < <(symbols "$1")
	return 1
}

# checker FILE: the whole fragment check; prints the reasons and fails on any.
checker() {
	local f=$1 s v rc=0 n=0
	local -A seen=()
	while read -r s v; do
		if [ "$s" = BAD ]; then echo "malformed line: $v"; rc=1; continue; fi
		n=$((n + 1))
		if [ -n "${seen[$s]+x}" ]; then echo "duplicate symbol: $s"; rc=1; fi
		seen[$s]=$v
		if ! named "$s"; then echo "not on the reviewed list: $s"; rc=1; fi
		if [[ $s =~ $out_re ]]; then echo "out-of-scope symbol: $s"; rc=1; fi
	done < <(symbols "$f")
	[ "$n" -gt 0 ] || { echo "no symbols"; rc=1; }
	local kv got
	for kv in "${REQUIRED[@]}"; do
		got=$(value_of "$f" "${kv%%=*}" || true)
		[ "$got" = "${kv#*=}" ] || { echo "required ${kv%%=*}: want ${kv#*=}, got ${got:-missing}"; rc=1; }
	done
	return "$rc"
}

# The reviewed hardening symbols (without the CONFIG_ prefix). A symbol added
# to the fragment must be added here too, so every change gets a review.
REVIEWED=(
	HARDENED_USERCOPY SLAB_FREELIST_RANDOM SLAB_FREELIST_HARDENED SLAB_BUCKETS
	RANDOM_KMALLOC_CACHES SLAB_MERGE_DEFAULT SHUFFLE_PAGE_ALLOCATOR LIST_HARDENED
	BUG_ON_DATA_CORRUPTION SCHED_STACK_END_CHECK FORTIFY_SOURCE
	SECURITY_DMESG_RESTRICT RANDOMIZE_KSTACK_OFFSET_DEFAULT INIT_ON_ALLOC_DEFAULT_ON
	SYN_COOKIES LDISC_AUTOLOAD LEGACY_PTYS LEGACY_TIOCSTI PROC_MEM_NO_FORCE
	DEBUG_WX DEFAULT_MMAP_MIN_ADDR ARM64_SW_TTBR0_PAN ZERO_CALL_USED_REGS DEVMEM
	DEVPORT KEXEC KEXEC_FILE CRASH_DUMP PANIC_ON_OOPS PANIC_TIMEOUT
	MAGIC_SYSRQ_DEFAULT_ENABLE
)
# named SYM: SYM is on the reviewed list (exact match).
named() {
	local r
	for r in "${REVIEWED[@]}"; do [ "$r" = "$1" ] && return 0; done
	return 1
}

# live FILE ERE: true when a non-comment line matches.
live() {
	local l
	while IFS= read -r l || [ -n "$l" ]; do
		case $l in '#'*) continue ;; esac
		[[ $l =~ $2 ]] && return 0
	done <"$1"
	return 1
}

expect "the bbappend exists" test -f "$bbappend"
expect "the bbappend names hardening.cfg" live "$bbappend" 'SRC_URI[[:space:]]*\+=.*file://hardening\.cfg'
expect "the bbappend prepends the files directory" live "$bbappend" 'FILESEXTRAPATHS:prepend'
# Reproducibility (#160): the IKCONFIG blob is gzipped by the first `gzip` on
# PATH; without gzip-native in DEPENDS a first build uses the host's gzip and a
# rebuild the pinned pigz, so the two Images differ.
gzip_dep='^DEPENDS[[:space:]]*\+=[[:space:]]*"([^"]*[[:space:]])?gzip-native([[:space:]][^"]*)?"[[:space:]]*$'
expect "the bbappend stages gzip-native for do_compile (reproducible IKCONFIG)" live "$bbappend" "$gzip_dep"
while IFS= read -r l || [ -n "$l" ]; do
	[[ $l == DEPENDS*gzip-native* ]] || printf '%s\n' "$l"
done <"$bbappend" >"$TMP_ROOT/nogzip.bbappend"
run live "$TMP_ROOT/nogzip.bbappend" "$gzip_dep"
check "negative: a bbappend without the gzip-native DEPENDS fails" nonzero
echo '# DEPENDS += "gzip-native"' >>"$TMP_ROOT/nogzip.bbappend"
run live "$TMP_ROOT/nogzip.bbappend" "$gzip_dep"
check "negative: a commented-out gzip-native DEPENDS fails" nonzero
# The GPU driver's Kbuild bakes `$(shell hostname)` into HOST unless make is
# given HOST; the bbappend must pass the fixed KBUILD_BUILD_HOST.
host_arg='^EXTRA_OEMAKE[[:space:]]*\+=[[:space:]]*'\''([^'\'']*[[:space:]])?HOST="\$\{KBUILD_BUILD_HOST\}"([[:space:]][^'\'']*)?'\''[[:space:]]*$'
expect "the bbappend passes HOST=\${KBUILD_BUILD_HOST} to make (GPU driver build host)" live "$bbappend" "$host_arg"
while IFS= read -r l || [ -n "$l" ]; do
	[[ $l == EXTRA_OEMAKE*HOST=* ]] || printf '%s\n' "$l"
done <"$bbappend" >"$TMP_ROOT/nohost.bbappend"
run live "$TMP_ROOT/nohost.bbappend" "$host_arg"
check "negative: a bbappend without the HOST make argument fails" nonzero
expect "the fragment exists" test -f "$frag"
expect "the fragment is non-empty" test -s "$frag"

run symbols "$frag"
expect "every non-comment line is a valid Kconfig assignment" test "${OUT##*BAD *}" = "$OUT" -a -n "$OUT"

dups=$(symbols "$frag" | while read -r s _; do echo "$s"; done | sort | uniq -d)
expect "no symbol appears twice or with two values" test -z "$dups"

unnamed=
while read -r s _; do
	[ "$s" = BAD ] || named "$s" || unnamed="$unnamed $s"
done < <(symbols "$frag")
expect "every symbol is on the reviewed list" test -z "$unnamed"

banned=
while read -r s _; do
	if [[ $s =~ $out_re ]]; then banned="$banned $s"; fi
done < <(symbols "$frag")
expect "no out-of-scope symbol (modules, signing, lockdown, compat, toolchain, removed)" test -z "$banned"

q5ok=1
for kv in "${REQUIRED[@]}"; do
	[ "$(value_of "$frag" "${kv%%=*}" || true)" = "${kv#*=}" ] || { q5ok=0; echo "wrong: $kv"; }
done
expect "every required hardening symbol has its required value (SysRq mask is hex 0xb0)" test "$q5ok" -eq 1

ftok=1
for kv in "${FTPM_REQ[@]}"; do
	[ "$(value_of "$ftpmfrag" "${kv%%=*}" || true)" = "${kv#*=}" ] || { ftok=0; echo "wrong: $kv"; }
done
expect "ftpm.cfg sets the firmware TPM symbols the required table names" test "$ftok" -eq 1
expect "the bbappend names ftpm.cfg" live "$bbappend" 'SRC_URI[[:space:]]*\+=.*file://ftpm\.cfg'
expect "layer.conf BBFILES line covers the bbappend" live "$layer" 'BBFILES[[:space:]]*\+=.*recipes-\*/\*/\*\.bbappend'

# The checker passes the real fragment and fails on a copy with an out-of-scope symbol.
run checker "$frag"
check "checker passes the fragment" 0
tmp=$TMP_ROOT
cp "$frag" "$tmp/bad.cfg"
echo 'CONFIG_MODULE_SIG_FORCE=y' >>"$tmp/bad.cfg"
run checker "$tmp/bad.cfg"
check "negative: checker rejects an added out-of-scope symbol" nonzero "out-of-scope symbol: MODULE_SIG_FORCE"
cp "$frag" "$tmp/unreviewed.cfg"
echo 'CONFIG_KEXEC_SIG=y' >>"$tmp/unreviewed.cfg"
run checker "$tmp/unreviewed.cfg"
check "negative: checker rejects a symbol not on the reviewed list (no prefix match)" nonzero "not on the reviewed list: KEXEC_SIG"

# Each case edits a copy: a missing, flipped or wrong-base value must fail.
run checker "$frag"
check "positive: the unmodified fragment passes the full set" 0
mut() { # mut NAME SED-FREE-FILTER: copy frag lines through a bash filter
	local l
	while IFS= read -r l || [ -n "$l" ]; do "$2" "$l"; done <"$frag" >"$tmp/$1.cfg"
}
del_fortify() { [ "$1" = CONFIG_FORTIFY_SOURCE=y ] || printf '%s\n' "$1"; }
flip_usercopy() { if [ "$1" = CONFIG_HARDENED_USERCOPY=y ]; then echo '# CONFIG_HARDENED_USERCOPY is not set'; else printf '%s\n' "$1"; fi; }
flip_freelist() { if [ "$1" = CONFIG_SLAB_FREELIST_HARDENED=y ]; then echo 'CONFIG_SLAB_FREELIST_HARDENED=n'; else printf '%s\n' "$1"; fi; }
dec_sysrq() { if [[ $1 == CONFIG_MAGIC_SYSRQ_DEFAULT_ENABLE=* ]]; then echo 'CONFIG_MAGIC_SYSRQ_DEFAULT_ENABLE=176'; else printf '%s\n' "$1"; fi; }
mut del del_fortify
run checker "$tmp/del.cfg"
check "negative: a deleted required protection fails" nonzero "required FORTIFY_SOURCE: want y, got missing"
mut flip flip_usercopy
run checker "$tmp/flip.cfg"
check "negative: a required protection set to not-set fails" nonzero "required HARDENED_USERCOPY: want y, got n"
mut flipn flip_freelist
run checker "$tmp/flipn.cfg"
check "negative: a required protection set to n fails" nonzero "required SLAB_FREELIST_HARDENED: want y, got n"
mut dec dec_sysrq
run checker "$tmp/dec.cfg"
check "negative: the SysRq mask as decimal 176 fails" nonzero "required MAGIC_SYSRQ_DEFAULT_ENABLE: want 0xb0, got 176"

# IMA, measurement only (issue #284, docs/hsm-self-defence/ima.md): ima.cfg
# sets every IMA symbol of the required table, and no appraisal, EVM, signature
# keyring or writable-policy option is set to anything but "not set".
imacheck() {
	local f=$1 kv s v rc=0
	[ -f "$f" ] || { echo "missing: $f"; return 1; }
	for kv in "${IMA_REQ[@]}"; do
		v=$(value_of "$f" "${kv%%=*}" || echo missing)
		[ "$v" = "${kv#*=}" ] || { echo "required ${kv%%=*}: want ${kv#*=}, got $v"; rc=1; }
	done
	while read -r s v; do
		[ "$s" = BAD ] && { echo "malformed: $v"; rc=1; continue; }
		case $s in
		IMA_APPRAISE* | IMA_ARCH_POLICY | IMA_SECURE_AND_OR_TRUSTED_BOOT | IMA_WRITE_POLICY | \
			IMA_SIG_TEMPLATE | IMA_*KEYRING* | IMA_LOAD_X509* | EVM | EVM_* | \
			INTEGRITY_SIGNATURE | INTEGRITY_ASYMMETRIC_KEYS | INTEGRITY_*KEYRING*)
			[ "$v" = n ] || { echo "appraisal or EVM option set: $s=$v"; rc=1; } ;;
		esac
	done < <(symbols "$f")
	return "$rc"
}
expect "ima.cfg exists" test -f "$imafrag"
expect "the bbappend names ima.cfg" live "$bbappend" 'SRC_URI[[:space:]]*\+=.*file://ima\.cfg'
expect "the required table keeps IMA appraisal out" live "$reqfile" '^IMA_APPRAISE=n$'
expect "the required table keeps EVM out" live "$reqfile" '^EVM=n$'
expect "the required table puts IMA in PCR 10" live "$reqfile" '^IMA_MEASURE_PCR_IDX=10$'
run imacheck "$imafrag"
check "positive: ima.cfg sets the IMA symbols and no appraisal or EVM" 0
cp "$imafrag" "$tmp/ima-appraise.cfg"
echo 'CONFIG_IMA_APPRAISE=y' >>"$tmp/ima-appraise.cfg"
run imacheck "$tmp/ima-appraise.cfg"
check "negative: ima.cfg with IMA appraisal fails" nonzero "appraisal or EVM option set: IMA_APPRAISE=y"
cp "$imafrag" "$tmp/ima-evm.cfg"
echo 'CONFIG_EVM=y' >>"$tmp/ima-evm.cfg"
run imacheck "$tmp/ima-evm.cfg"
check "negative: ima.cfg with EVM fails" nonzero "appraisal or EVM option set: EVM=y"
ima_pcr() { if [ "$1" = CONFIG_IMA_MEASURE_PCR_IDX=10 ]; then echo 'CONFIG_IMA_MEASURE_PCR_IDX=11'; else printf '%s\n' "$1"; fi; }
while IFS= read -r l || [ -n "$l" ]; do ima_pcr "$l"; done <"$imafrag" >"$tmp/ima-pcr.cfg"
run imacheck "$tmp/ima-pcr.cfg"
check "negative: ima.cfg with another PCR fails" nonzero "required IMA_MEASURE_PCR_IDX: want 10, got 11"
# No ima_appraise= boot argument anywhere in the image layer.
appraise_arg=0
while IFS= read -r -d '' f; do
	live "$f" 'ima_appraise' && { appraise_arg=1; echo "ima_appraise in $f"; }
done < <(find "$ROOT/platform-image" -type f -print0)
expect "no ima_appraise boot argument in the image layer" test "$appraise_arg" -eq 0

# The xkmsd node (issue #24, docs/plans/24.md S1): xkmsd-node.cfg builds in the
# driver that registers hsm0_ch0 and the drivers the two 1 GbE ports need. Its
# section of the required table and the fragment must agree both ways, and
# every symbol is built in (=y), not a module, so no driver depends on a module
# being loaded.
expect "the required table has one xkmsd node section" test "$xbegins" -eq 1 -a "$xends" -eq 1 -a "$xsec" -eq 0
expect "the xkmsd node section names the enclave and the port symbols" test "${#XKMSD_REQ[@]}" -ge 5
# The symbols the node needs by name (the per-symbol negatives below only cover
# what the section lists): the enclave driver, the ENETC port, the NETC block
# control, the EMDIO bus and the fitted Motorcomm YT8521 PHY of both ports.
XKMSD_NAMED=(IMX_SEC_ENCLAVE NXP_ENETC4 NXP_NETC_BLK_CTRL FSL_ENETC_MDIO MOTORCOMM_PHY)
xkmsdnamed() {
	local s kv ok rc=0
	for s in "${XKMSD_NAMED[@]}"; do
		ok=0
		for kv in "$@"; do [ "$kv" = "$s=y" ] && ok=1; done
		[ "$ok" = 1 ] || { echo "the xkmsd node section lacks $s=y"; rc=1; }
	done
	return "$rc"
}
run xkmsdnamed "${XKMSD_REQ[@]}"
check "positive: the xkmsd node section names every enclave and port symbol" 0
nophy=()
for kv in "${XKMSD_REQ[@]}"; do [ "$kv" = MOTORCOMM_PHY=y ] || nophy+=("$kv"); done
run xkmsdnamed "${nophy[@]}"
check "negative: an xkmsd node section without MOTORCOMM_PHY=y fails" nonzero "the xkmsd node section lacks MOTORCOMM_PHY=y"
xkmsdcheck() {
	local f=$1 kv s v rc=0 n=0
	local -A want=()
	[ -f "$f" ] || { echo "missing: $f"; return 1; }
	for kv in "${XKMSD_REQ[@]}"; do
		want[${kv%%=*}]=${kv#*=}
		[ "${kv#*=}" = y ] || { echo "not built in: $kv"; rc=1; }
		v=$(value_of "$f" "${kv%%=*}" || echo missing)
		[ "$v" = "${kv#*=}" ] || { echo "required ${kv%%=*}: want ${kv#*=}, got $v"; rc=1; }
	done
	while read -r s v; do
		[ "$s" = BAD ] && { echo "malformed: $v"; rc=1; continue; }
		n=$((n + 1))
		[ -n "${want[$s]+x}" ] || { echo "not in the xkmsd node section: $s=$v"; rc=1; }
	done < <(symbols "$f")
	[ "$n" -eq "${#XKMSD_REQ[@]}" ] || { echo "symbol count: fragment $n, section ${#XKMSD_REQ[@]}"; rc=1; }
	return "$rc"
}
expect "xkmsd-node.cfg exists" test -f "$xkmsdfrag"
expect "the bbappend names xkmsd-node.cfg" live "$bbappend" 'SRC_URI[[:space:]]*\+=.*file://xkmsd-node\.cfg'
run xkmsdcheck "$xkmsdfrag"
check "positive: xkmsd-node.cfg agrees with the xkmsd node section" 0
if [ -f "$xkmsdfrag" ]; then
	cp "$xkmsdfrag" "$tmp/xkmsd-extra.cfg"
	echo 'CONFIG_XKMSD_TEST_EXTRA=y' >>"$tmp/xkmsd-extra.cfg"
	run xkmsdcheck "$tmp/xkmsd-extra.cfg"
	check "negative: a symbol not in the xkmsd node section fails" nonzero "not in the xkmsd node section: XKMSD_TEST_EXTRA=y"
	# One negative per symbol: a copy of the fragment without it fails.
	for kv in "${XKMSD_REQ[@]}"; do
		s=${kv%%=*}
		while IFS= read -r l || [ -n "$l" ]; do
			[ "$l" = "CONFIG_$s=y" ] || printf '%s\n' "$l"
		done <"$xkmsdfrag" >"$tmp/xkmsd-no-$s.cfg"
		run xkmsdcheck "$tmp/xkmsd-no-$s.cfg"
		check "negative: xkmsd-node.cfg without $s fails" nonzero "required $s: want y, got missing"
	done
fi

# The hardware watchdog (issue #204): watchdog.cfg builds in the watchdog core
# and the wdog3 driver, and keeps the kernel pinging a watchdog that runs at
# probe until systemd opens it. Its section of the required table and the
# fragment must agree both ways, every symbol built in.
expect "the required table has one watchdog section" test "$wbegins" -eq 1 -a "$wends" -eq 1 -a "$wsec" -eq 0
WDOG_NAMED=(WATCHDOG IMX7ULP_WDT WATCHDOG_HANDLE_BOOT_ENABLED)
wdognamed() {
	local s kv ok rc=0
	for s in "${WDOG_NAMED[@]}"; do
		ok=0
		for kv in "$@"; do [ "$kv" = "$s=y" ] && ok=1; done
		[ "$ok" = 1 ] || { echo "the watchdog section lacks $s=y"; rc=1; }
	done
	return "$rc"
}
run wdognamed "${WDOG_REQ[@]}"
check "positive: the watchdog section names the core, the driver and the boot hand-over" 0
nodrv=()
for kv in "${WDOG_REQ[@]}"; do [ "$kv" = IMX7ULP_WDT=y ] || nodrv+=("$kv"); done
run wdognamed "${nodrv[@]}"
check "negative: a watchdog section without IMX7ULP_WDT=y fails" nonzero "the watchdog section lacks IMX7ULP_WDT=y"
wdogcheck() {
	local f=$1 kv s v rc=0 n=0
	local -A want=()
	[ -f "$f" ] || { echo "missing: $f"; return 1; }
	for kv in "${WDOG_REQ[@]}"; do
		want[${kv%%=*}]=${kv#*=}
		[ "${kv#*=}" = y ] || { echo "not built in: $kv"; rc=1; }
		v=$(value_of "$f" "${kv%%=*}" || echo missing)
		[ "$v" = "${kv#*=}" ] || { echo "required ${kv%%=*}: want ${kv#*=}, got $v"; rc=1; }
	done
	while read -r s v; do
		[ "$s" = BAD ] && { echo "malformed: $v"; rc=1; continue; }
		n=$((n + 1))
		[ -n "${want[$s]+x}" ] || { echo "not in the watchdog section: $s=$v"; rc=1; }
	done < <(symbols "$f")
	[ "$n" -eq "${#WDOG_REQ[@]}" ] || { echo "symbol count: fragment $n, section ${#WDOG_REQ[@]}"; rc=1; }
	return "$rc"
}
expect "watchdog.cfg exists" test -f "$wdogfrag"
expect "the bbappend names watchdog.cfg" live "$bbappend" 'SRC_URI[[:space:]]*\+=.*file://watchdog\.cfg'
run wdogcheck "$wdogfrag"
check "positive: watchdog.cfg agrees with the watchdog section" 0
if [ -f "$wdogfrag" ]; then
	cp "$wdogfrag" "$tmp/wdog-extra.cfg"
	echo 'CONFIG_WATCHDOG_NOWAYOUT=y' >>"$tmp/wdog-extra.cfg"
	run wdogcheck "$tmp/wdog-extra.cfg"
	check "negative: a symbol not in the watchdog section fails" nonzero "not in the watchdog section: WATCHDOG_NOWAYOUT=y"
	# One negative per symbol: a copy of the fragment without it fails.
	for kv in "${WDOG_REQ[@]}"; do
		s=${kv%%=*}
		while IFS= read -r l || [ -n "$l" ]; do
			[ "$l" = "CONFIG_$s=y" ] || printf '%s\n' "$l"
		done <"$wdogfrag" >"$tmp/wdog-no-$s.cfg"
		run wdogcheck "$tmp/wdog-no-$s.cfg"
		check "negative: watchdog.cfg without $s fails" nonzero "required $s: want y, got missing"
	done
	# A fragment that turns the watchdog off fails.
	while IFS= read -r l || [ -n "$l" ]; do
		[ "$l" = CONFIG_IMX7ULP_WDT=y ] && l='# CONFIG_IMX7ULP_WDT is not set'
		printf '%s\n' "$l"
	done <"$wdogfrag" >"$tmp/wdog-off.cfg"
	run wdogcheck "$tmp/wdog-off.cfg"
	check "negative: watchdog.cfg with IMX7ULP_WDT not set fails" nonzero "required IMX7ULP_WDT: want y, got n"
fi

finish

#!/usr/bin/env bash
# test/integration/system_manager_config_test.sh: the system-manager-config row
# of docs/SPEC.md end to end (make integration-test-system-manager-config).
#
# 1. `make system-manager` in a fixture copy of the repository, on a fake
#    imx-sm whose M7 LM block, after the fake patch, is the committed
#    allowlist system-manager/m7-grants.txt: the build passes, reproducible,
#    with the grants and power-domain map checks OK, and fails on a widened
#    grant, a test grant, a map whose owners disagree with the grants or an
#    image that does not carry the lock's monitor mode.
# 2. The committed allowlist gives the M7 its SCMI agent, channels and mailbox,
#    its core and its power domain, and no test grant.
# 3. The row's documents say, in any words, what the configuration rests on:
#    the System Manager stays NXP's code, what the M7 gets through SCMI, the
#    shutdown path and the grants the M7 does not hold, the documentation that
#    is missing, and what switching NETC off does and does not cut.
#
# Offline. The integration image has neither curl nor perl: the fake imx-sm
# needs no perl, and its toolchain is a file:// URL, so a shim stands in for
# each one that is missing (the curl shim copies file:// URLs only).
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"
unset FAKE_NONDET FAKE_FAIL FAKE_MONITOR SM_OUT

GRANTS="$ROOT/system-manager/m7-grants.txt"
SPEC="$ROOT/docs/SPEC.md"
ARCH="$ROOT/docs/system-manager-config/architecture.md"
REFS="$ROOT/docs/references/README.md"

# --- shims for the tools sm-build.sh checks and the fake build never runs ---
shim="$TMP_ROOT/shim"
mkdir -p "$shim"
if ! command -v perl >/dev/null 2>&1; then
	printf '%s\n' '#!/bin/sh' 'echo "perl shim: the fake imx-sm runs no perl" >&2' 'exit 1' >"$shim/perl"
	chmod +x "$shim/perl"
fi
if ! command -v curl >/dev/null 2>&1; then
	# shellcheck disable=SC2016 # the shim's own variables
	printf '%s\n' '#!/bin/sh' 'o=; u=' \
		'while [ $# -gt 0 ]; do case $1 in -o) o=$2; shift 2 ;; file://*) u=${1#file://}; shift ;; *) shift ;; esac; done' \
		'[ -n "$o" ] && [ -n "$u" ] || { echo "curl shim: file:// URLs with -o only" >&2; exit 1; }' \
		'cp "$u" "$o"' >"$shim/curl"
	chmod +x "$shim/curl"
fi
export PATH="$shim:$PATH"

# allowlist: the committed grants, comments and blank lines dropped.
allowlist() {
	local l
	while IFS= read -r l || [ -n "$l" ]; do
		l=${l%%#*}
		[ -z "${l// /}" ] || printf '%s\n' "$l"
	done <"$GRANTS"
}

# --- 1. make system-manager on a fake imx-sm ---

# A fake toolchain: a tarball with one top directory holding bin/arm-none-eabi-gcc.
tc="$TMP_ROOT/tc/arm-gnu-toolchain-9.9.rel1-x86_64-arm-none-eabi/bin"
mkdir -p "$tc"
printf '#!/bin/sh\necho fake-gcc\n' >"$tc/arm-none-eabi-gcc"
chmod +x "$tc/arm-none-eabi-gcc"
tar -C "$TMP_ROOT/tc" -cJf "$TMP_ROOT/tc.tar.xz" .
tc_sha=$(sha256sum "$TMP_ROOT/tc.tar.xz" | cut -d' ' -f1)

# The fake AP-NS block; a case adds a line to it.
NS_LINES=('LMM_1 NOTIFY' 'GPIO2 OWNER')

# cfg <file> <extra M7 line...>: a fake board configuration, an AP LM, then
# the M7 LM holding the committed allowlist and the extra lines.
cfg() {
	local f=$1
	shift
	mkdir -p "$(dirname "$f")"
	{
		echo '# fake mx95frdm-pro'
		# The define that makes "X OWNER" a grant, before any agent uses it.
		echo 'OWNER: perm=rw, api=all'
		echo 'LM0 name="AP"'
		# The fault posture (fault-posture.md), every item closed: the
		# system faults on sys_reset and the A55 watchdog faults on the AP
		# LM's reset, before the AP-S agent so its allowlist holds none of
		# them; the M7's faults are in the committed allowlist.
		printf '%s\n' 'FAULT_DRAM OWNER, reaction=sys_reset' 'FAULT_MAIN_NOC OWNER, reaction=sys_reset' \
			'FAULT_MEGA_NOC OWNER, reaction=sys_reset' 'FAULT_CENTRAL_NOC OWNER, reaction=sys_reset' \
			'FAULT_WDOG3 OWNER, reaction=lm_reset' 'FAULT_WDOG4 OWNER, reaction=lm_reset'
		echo 'SCMI_AGENT1 name="AP-S"'
		echo 'SYS ALL'
		echo 'PD_HSIO_TOP OWNER'
		echo 'SCMI_AGENT2 name="AP-NS"'
		printf '%s\n' "${NS_LINES[@]}"
		# The one S-EENV LM.
		echo 'LM1 name="M7", safe=seenv'
		allowlist
		[ $# -eq 0 ] || printf '%s\n' "$@"
	} >"$f"
}

# The fake imx-sm ships the M7 block with two test grants; patch 0001 takes
# them out, so the patched block is the allowlist.
repo="$TMP_ROOT/imx-sm"
cfg "$repo/configs/other/fakepro.cfg" 'BRD_SM_CTRL_TEST ALL' 'PD_M7 test'
# `make all` writes an m33_image.elf too, which scripts/sm-build.sh requires:
# an ELF32 with one .symtab (test/sm_monitor_check_test.sh, mkelf), defining
# MONITOR_Cmd when the monitor is in.
python3 -I - "$repo/configs/other" <<'EOF'
import struct
import sys

def elf(out, syms):
    strtab, ents = b"\0", [b"\0" * 16]
    for s in syms:
        ents.append(struct.pack("<IIIBBH", len(strtab), 0x1FFC1000, 4, 0x12, 0, 1))
        strtab += s.encode() + b"\0"
    symtab = b"".join(ents)
    sym_off = 52 + len(strtab)
    sym_off += (-sym_off) % 4
    shoff = sym_off + len(symtab)
    heads = [(0,) * 10, (0, 2, 0, 0, sym_off, len(symtab), 2, 1, 4, 16),
             (0, 3, 0, 0, 52, len(strtab), 0, 0, 1, 0)]
    body = b"\x7fELF\x01\x01\x01" + b"\0" * 9
    body += struct.pack("<HHIIIIIHHHHHH", 2, 40, 1, 0, 0, shoff, 0, 52, 0, 0, 40, 3, 0) + strtab
    body += b"\0" * (sym_off - len(body)) + symtab
    body += b"".join(struct.pack("<10I", *h) for h in heads)
    with open(out, "wb") as fh:
        fh.write(body)

elf(sys.argv[1] + "/fake-mon.elf", ["main", "MONITOR_Cmd"])
elf(sys.argv[1] + "/fake-clean.elf", ["main", "BRD_SM_Init"])
EOF
# shellcheck disable=SC2016 # make's $(...), not the shell's
printf '%s\n' 'cfg:' \
	'	mkdir -p configs/$(config) && cp configs/other/$(config).cfg configs/$(config)/config.h && cp configs/other/scmi.h configs/$(config)/config_scmi.h && cp configs/other/config.mak configs/$(config)/config.mak' \
	'all:' \
	'	mkdir -p build/$(config)' \
	'	[ "$(V)" != 1 ] || echo "$(SM_CROSS_COMPILE)gcc -mcpu=cortex-m33 -DMONITOR_MODE=$(MON)$(if $(filter 0,$(MON)),, -DMONITOR -DTEST_MODE) -O3 -c sm/boot/sm.c -o build/$(config)/sm.o"' \
	'	{ $(SM_CROSS_COMPILE)gcc; echo $(M) $(SOURCE_DATE_EPOCH); cat configs/$(config)/config.h; [ "$(MON)" = 0 ] || echo "*** SM Debug Monitor ***"; } >build/$(config)/m33_image.bin' \
	'	{ printf "Linker script and memory map\n\n.text 0x1ffc0800 0x2000\n .text.main 0x1ffc0800 0x40 build/$(config)/board.o\n"; [ "$(MON)" = 0 ] || printf " .text.mon 0x1ffc0900 0x1c build/$(config)/monitor.o\n"; } >build/$(config)/m33_image.map' \
	'	cp configs/other/fake-$(if $(filter 0,$(MON)),clean,mon).elf build/$(config)/m33_image.elf' \
	'MON = $(or $(FAKE_MONITOR),$(M))' \
	>"$repo/Makefile"
# What `make cfg` generates for scripts/sm-perf-check.sh: the M7 agent's record
# holds the one PERF_M7 line, ALL, and no other agent holds that domain.
# shellcheck disable=SC1003 # the trailing backslashes are the header's own
printf '%s\n' \
	'/* SCMI AGENT0 Config (M7) */' \
	'#define SM_SCMI_AGNT0_CONFIG \' \
	'    { \' \
	'        .name = "M7", \' \
	'        .perfPerms[DEV_SM_PERF_M7] = SM_SCMI_PERM_ALL, \' \
	'    }' \
	'/* SCMI AGENT1 Config (AP) */' \
	'	.perfPerms[DEV_SM_PERF_A55] = SM_SCMI_PERM_ALL,' \
	>"$repo/configs/other/scmi.h"
# What scripts/sm-scmi-check.sh resolves PERF_M7's number from (3).
mkdir -p "$repo/devices/FAKE/sm" "$repo/devices/FAKE/drivers" "$repo/boards/fakeboard/sm"
printf 'BOARD ?= fakeboard\ninclude ./devices/FAKE/sm/Makefile\n' >"$repo/configs/other/config.mak"
printf '#define DEV_SM_PERF_M7  PERF_IDX_M7\n' >"$repo/devices/FAKE/sm/dev_sm_perf.h"
printf '#define PERF_IDX_M7  3U\n' >"$repo/devices/FAKE/drivers/fsl_perf.h"
printf '#define BRD_SM_NONE  0U\n' >"$repo/boards/fakeboard/sm/brd_sm_fake.h"
g() { git -C "$repo" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -c tag.gpgsign=false "$@"; }
git -C "$repo" init -q
g add -A
GIT_COMMITTER_DATE=@1700000000 g commit -q -m fake
g tag -a v1 -m v1
commit=$(git -C "$repo" rev-parse HEAD)
cfg_sha=$(sha256sum "$repo/configs/other/fakepro.cfg" | cut -d' ' -f1)

# fixture <dir> <patched cfg>: a fixture repository whose system-manager/
# holds the allowlist, one patch from the fake configuration to <patched cfg>
# and a lock pinning all of it.
fixture() {
	local d=$1 patched=$2 sm
	fixture_repo "$d"
	sm="$d/system-manager"
	mkdir -p "$sm/patches" "$TMP_ROOT/pa/configs/other" "$d/secure-world"
	cp "$GRANTS" "$sm/m7-grants.txt"
	# The A55 secure window sm-build.sh refuses other DDR grants in.
	cp "$ROOT/secure-world/bsp.lock" "$d/secure-world/bsp.lock"
	# The fake AP-S block's two lines (see cfg): the allowlist sm-build.sh checks it against.
	printf '# fake\nSYS ALL\nPD_HSIO_TOP OWNER\n' >"$sm/ap-s-grants.txt"
	# The fake AP-NS block's lines.
	printf '# fake\nLMM_1 NOTIFY\nGPIO2 OWNER\n' >"$sm/ap-ns-grants.txt"
	# The M7's SCMI manifest: the fake table's one grant, PERF_IDX_M7 = 3.
	printf '# fake\nperf DEV_SM_PERF_M7 3 ALL\n' >"$sm/m7-scmi.txt"
	# The committed power-domain map, its owners moved to fit the fake cfg,
	# which gives HSIO_TOP to AP-S, PD_M7 to the M7 and no other slice to
	# any agent: those are the System Manager's.
	awk '/^[0-9]/ { $8 = "SM"; if ($3 == "PD_M7") $8 = "M7"; if ($3 == "PD_HSIO_TOP") $8 = "AP-S" } { print }' \
		"$ROOT/system-manager/power-domains.txt" >"$sm/power-domains.txt"
	cp "$repo/configs/other/fakepro.cfg" "$TMP_ROOT/pa/configs/other/fakepro.cfg"
	mkdir -p "$TMP_ROOT/pb/configs/other"
	cp "$patched" "$TMP_ROOT/pb/configs/other/fakepro.cfg"
	(cd "$TMP_ROOT" && diff -u pa/configs/other/fakepro.cfg pb/configs/other/fakepro.cfg |
		{ read -r _; read -r _; echo "--- a/configs/other/fakepro.cfg"; echo "+++ b/configs/other/fakepro.cfg"; cat; }) \
		>"$sm/patches/0001-fake.patch" || true
	{
		echo "# fake"
		echo "sm_repo=file://$repo"
		echo "sm_tag=v1"
		echo "sm_commit=$commit"
		echo "sm_config=fakepro"
		echo "sm_config_file=configs/other/fakepro.cfg"
		echo "sm_config_sha256=$cfg_sha"
		echo "sm_patch_sha256=$(sha256sum "$sm/patches/0001-fake.patch" | cut -d' ' -f1)"
		echo "sm_patched_config_sha256=$(sha256sum "$patched" | cut -d' ' -f1)"
		echo "sm_monitor_mode=2"
		echo "toolchain_version=9.9.rel1"
		echo "toolchain_url=file://$TMP_ROOT/tc.tar.xz"
		echo "toolchain_sha256=$tc_sha"
	} >"$sm/sm.lock"
}

n=$(allowlist | wc -l | tr -d ' ')
cfg "$TMP_ROOT/good.cfg"
fixture "$TMP_ROOT/good" "$TMP_ROOT/good.cfg"
run make -s -C "$TMP_ROOT/good" system-manager
check "make system-manager: the patched M7 block equals the committed allowlist" 0 \
	"grants: OK ($n lines)" "pd-map: OK (23 slices, owners checked against fakepro.cfg and 2 grants files)" "reproducible, m33_image.bin" \
	"sm-scmi-check: OK, 1 SCMI permissions of the M7 agent match m7-scmi.txt" \
	"SUMMARY sm-fault-posture: 11 closed, 0 open, 0 unknown"
expect "make system-manager: the image is in out/system-manager" \
	test -s "$TMP_ROOT/good/out/system-manager/m33_image.bin"
expect "make system-manager: the build proved the lock's monitor mode" \
	grep -qx 'monitor_check=PASS' "$TMP_ROOT/good/out/system-manager/sm-manifest.txt"
expect "make system-manager: the manifest names the monitor mode" \
	grep -qx 'monitor_mode=2' "$TMP_ROOT/good/out/system-manager/sm-manifest.txt"
expect "make system-manager: the build keeps its make V=1 log" \
	grep -q -e ' -DMONITOR_MODE=2 .* -c sm/boot/sm.c ' "$TMP_ROOT/good/out/system-manager/build-1.log"

# A build that links the monitor under a lock at mode 0 stops the build.
fixture "$TMP_ROOT/sm-tree" "$TMP_ROOT/good.cfg"
lockfile="$TMP_ROOT/sm-tree/system-manager/sm.lock"
body=$(<"$lockfile")
printf '%s\n' "${body//sm_monitor_mode=2/sm_monitor_mode=0}" >"$lockfile"
run env FAKE_MONITOR=1 make -s -C "$TMP_ROOT/sm-tree" system-manager
check "make system-manager: a lock at mode 0 over a build that links the monitor stops the build" nonzero \
	"FAIL map-objects: monitor objects linked: monitor.o (mode 0 carries none)" \
	"FAIL compile-lines: monitor defines or objects compiled: -DMONITOR (mode 0 carries none)" \
	"fails scripts/sm-monitor-check.py"

cfg "$TMP_ROOT/wide.cfg" 'PD_HSIO_TOP OWNER'
fixture "$TMP_ROOT/wide" "$TMP_ROOT/wide.cfg"
run make -s -C "$TMP_ROOT/wide" system-manager
check "make system-manager: a grant the allowlist lacks stops the build" nonzero \
	"grants: UNLISTED PD_HSIO_TOP OWNER" "differ from system-manager/m7-grants.txt"

# The same for AP-NS: an unlisted grant, and a right over the M7 that is listed.
NS_LINES+=('LPUART9 OWNER')
cfg "$TMP_ROOT/nsw.cfg"
fixture "$TMP_ROOT/nsw" "$TMP_ROOT/nsw.cfg"
run make -s -C "$TMP_ROOT/nsw" system-manager
check "make system-manager: an AP-NS grant the allowlist lacks stops the build" nonzero \
	"grants: UNLISTED LPUART9 OWNER" "differ from system-manager/ap-ns-grants.txt"
NS_LINES=('LMM_1 NOTIFY' 'GPIO2 OWNER' 'M7P OWNER')
cfg "$TMP_ROOT/nsr.cfg"
fixture "$TMP_ROOT/nsr" "$TMP_ROOT/nsr.cfg"
printf 'M7P OWNER\n' >>"$TMP_ROOT/nsr/system-manager/ap-ns-grants.txt"
run make -s -C "$TMP_ROOT/nsr" system-manager
check "make system-manager: a right of AP-NS over the M7 stops the build, listed or not" nonzero \
	"grants: REFUSED AP-NS: M7P OWNER" "an A55 agent holds a right over the Cortex-M7"
expect "make system-manager: the refused build never ran make" \
	test ! -e "$TMP_ROOT/nsr/out/system-manager/build-1.log"
NS_LINES=('LMM_1 NOTIFY' 'GPIO2 OWNER')

cfg "$TMP_ROOT/test.cfg" 'PD_M7 test'
fixture "$TMP_ROOT/test" "$TMP_ROOT/test.cfg"
run make -s -C "$TMP_ROOT/test" system-manager
check "make system-manager: a test grant left in the M7 block stops the build" nonzero \
	"still holds a test grant"

# Another LM's DDR grant reaching into the A55 secure window stops the build.
cfg "$TMP_ROOT/ns.cfg" 'LM2 name="NS"' 'DDR EXEC, begin=0x08D000000, end=0x08FFFFFFF'
fixture "$TMP_ROOT/ns" "$TMP_ROOT/ns.cfg"
run make -s -C "$TMP_ROOT/ns" system-manager
check "make system-manager: a non-secure DDR grant overlapping the secure window stops the build" nonzero \
	"window: OVERLAP" "overlaps the secure window"

# A power-domain map whose M7 slice is not the M7's, against the committed
# m7-grants.txt (which powers PD_M7 with the M7 LM), stops the build.
fixture "$TMP_ROOT/pdm" "$TMP_ROOT/good.cfg"
awk '$3 == "PD_M7" { $8 = "SM" } { print }' "$TMP_ROOT/pdm/system-manager/power-domains.txt" >"$TMP_ROOT/pdm.txt"
mv "$TMP_ROOT/pdm.txt" "$TMP_ROOT/pdm/system-manager/power-domains.txt"
run make -s -C "$TMP_ROOT/pdm" system-manager
check "make system-manager: a power-domain map that disagrees with the grants stops the build" nonzero \
	"pd-map: OWNER PD_M7 is SM in the map, but m7-grants.txt grants it to M7" "power-domains.txt does not hold for the patched"

# --- 2. what the committed allowlist gives the Cortex-M7 ---

ALLOW=$(allowlist)
# has <line>: the allowlist holds the line.
has() { [[ $'\n'"$ALLOW"$'\n' == *$'\n'"$1"$'\n'* ]]; }
# has_prefix <prefix>: an allowlist line starts with the prefix.
has_prefix() { [[ $'\n'"$ALLOW" == *$'\n'"$1"* ]]; }

expect "grants: the M7 is an SCMI agent of its own" has 'SCMI_AGENT0 name="M7"'
expect "grants: the M7's agent-to-platform SCMI channel" has_prefix 'CHANNEL db=0, xport=smt, check=crc32, rpc=scmi, type=a2p'
expect "grants: the M7's SCMI notification channel" has_prefix 'CHANNEL db=1, xport=smt, check=crc32, rpc=scmi, type=p2a_notify'
expect "grants: the M7's messaging unit" has 'MAILBOX type=mu, mu=9, priority=high'
expect "grants: the M7 owns its resources with the full API" has 'OWNER: perm=rw, api=all'
expect "grants: the M7 owns its core" has 'M7P OWNER'
expect "grants: the M7's core starts and stops" has 'CPU_M7P start=2, stop=1'
expect "grants: the M7's power domain" has 'PD_M7 start=1, stop=2'
expect "grants: the M7 keeps its UART" has 'LPUART3 OWNER'
no_test_grant() {
	local l
	while IFS= read -r l; do
		[[ $l == CHANNEL* ]] && continue
		[[ $l == *test* || $l == *TEST* ]] && return 1
	done <<<"$ALLOW"
	return 0
}
expect "grants: no test key or test grant but the default test channel" no_test_grant

# The grants the hsm-self-defence response acts through (docs/plans/379.md,
# slice 6; owner questions Q4 and Q5): the M7 shuts the AP LM down through
# LMM, with a system shutdown as the fallback, and holds no grant on the
# network's power domain, which stays with the AP's non-secure agent.
PDS="$ROOT/system-manager/power-domains.txt"
# grants_has <grants file> <line>: that file's allowlist holds the line.
grants_has() {
	local a
	a=$(GRANTS=$1 allowlist)
	[[ $'\n'"$a"$'\n' == *$'\n'"$2"$'\n'* ]]
}
# no_netc_grant <grants file>: no allowlist line of that file names PD_NETC.
no_netc_grant() {
	local l
	while IFS= read -r l; do
		[[ $l == *PD_NETC* ]] && return 1
	done < <(GRANTS=$1 allowlist)
	return 0
}
# pd_owner <power-domains file> <sm_pd>: prints the domain's owner. The
# sm_pd and owner columns are found by name in the header comment line that
# names the columns.
pd_owner() {
	local l pd=-1 own=-1 i
	local -a f
	while IFS= read -r l; do
		[[ $l == \#* ]] || continue
		read -ra f <<<"${l#\#}"
		pd=-1 own=-1
		for i in "${!f[@]}"; do
			[ "${f[i]}" = sm_pd ] && pd=$i
			[ "${f[i]}" = owner ] && own=$i
		done
		[ "$pd" -ge 0 ] && [ "$own" -ge 0 ] && break
	done <"$1"
	[ "$pd" -ge 0 ] && [ "$own" -ge 0 ] || return 1
	while IFS= read -r l; do
		[[ $l == \#* ]] && continue
		read -ra f <<<"$l"
		if [ "${f[pd]:-}" = "$2" ]; then
			printf '%s\n' "${f[own]:-}"
			return 0
		fi
	done <"$1"
	return 1
}
# pd_owned_by <power-domains file> <sm_pd> <owner>
pd_owned_by() { [ "$(pd_owner "$1" "$2")" = "$3" ]; }
expect "grants: the M7 shuts the AP LM down through LMM" grants_has "$GRANTS" 'LMM_2 ALL'
expect "grants: the M7 may shut the system down" grants_has "$GRANTS" 'SYS ALL'
expect "grants: the M7 holds no grant on the network's power domain" no_netc_grant "$GRANTS"
expect "power-domains.txt: PD_NETC is the AP's non-secure agent's" pd_owned_by "$PDS" PD_NETC AP-NS

# drop_line <line>: the committed allowlist without that line.
drop_line() {
	local l
	while IFS= read -r l; do
		[ "$l" = "$1" ] || printf '%s\n' "$l"
	done <<<"$ALLOW"
}
# Negative: an allowlist without LMM_2 ALL fails the check.
drop_line 'LMM_2 ALL' >"$TMP_ROOT/no-lmm.txt"
run grants_has "$TMP_ROOT/no-lmm.txt" 'LMM_2 ALL'
check "negative: an allowlist without LMM_2 ALL fails the check" 1
# Negative: an allowlist without SYS ALL fails the check.
drop_line 'SYS ALL' >"$TMP_ROOT/no-sys.txt"
run grants_has "$TMP_ROOT/no-sys.txt" 'SYS ALL'
check "negative: an allowlist without SYS ALL fails the check" 1
# Negative: an allowlist with a PD_NETC line fails the check.
printf '%s\n' "$ALLOW" 'PD_NETC start=1, stop=2' >"$TMP_ROOT/netc.txt"
run no_netc_grant "$TMP_ROOT/netc.txt"
check "negative: an allowlist with a PD_NETC line fails the check" 1
# Negative: a power-domains.txt that gives PD_NETC to the M7 fails the check.
while IFS= read -r l; do
	[[ $l != \#* && $l == *" PD_NETC "* ]] && l=${l// AP-NS / M7 }
	printf '%s\n' "$l"
done <"$PDS" >"$TMP_ROOT/pds.txt"
run pd_owned_by "$TMP_ROOT/pds.txt" PD_NETC AP-NS
check "negative: a power-domains.txt whose PD_NETC owner is not AP-NS fails the check" 1

# --- 3. the row's documents ---

# says FILE TERM...: one sentence or table row of FILE holds every TERM, a
# Python regex. Emphasis, code marks and line wraps do not count.
says() {
	python3 - "$@" <<'EOF'
import re, sys
text = re.sub(r"[*`]", "", open(sys.argv[1], encoding="utf-8").read())
units = []
for block in re.split(r"\n\s*\n|\n(?=\s*(?:[-|#>]|[0-9]+\. |[A-Z]+ = ))", text):
    flat = " ".join(block.split())
    units += [flat] if flat.startswith("|") else re.split(r"(?:(?<=[.!?])|(?<=[.!?]\)))\s+(?=[A-Z(\[])", flat)
sys.exit(not any(all(re.search(t, u) for t in sys.argv[2:]) for u in units))
EOF
}

# reversed FILE MARK WORD: a scratch copy of FILE with every MARK now WORD.
reversed() {
	local out
	out=$(mktemp "$TMP_ROOT/page.XXXXXX")
	python3 - "$1" "$2" "$3" >"$out" <<'EOF'
import re, sys
sys.stdout.write(re.sub(sys.argv[2], sys.argv[3], open(sys.argv[1], encoding="utf-8").read()))
EOF
	echo "$out"
}

# mark NAME FILE MARK WORD TERM...: FILE says TERM... with MARK in the same
# sentence, and the copy that says WORD for MARK does not.
mark() {
	local name=$1 file=$2 mark=$3 word=$4 copy
	shift 4
	expect "$name" says "$file" "$mark" "$@"
	copy=$(reversed "$file" "$mark" "$word")
	expect "negative: $name: the copy still has the sentence" says "$copy" "$word" "$@"
	run says "$copy" "$mark" "$@"
	check "negative: $name: '$word' instead is noticed" 1
}

# The Requirements cell of the SPEC row, one sentence per unit.
ROW="$TMP_ROOT/spec-row.md"
python3 - "$SPEC" >"$ROW" <<'EOF'
import sys
for line in open(sys.argv[1], encoding="utf-8"):
    cells = [c.strip() for c in line.strip().strip("|").split("|")]
    if cells[0] == "system-manager-config":
        print(cells[2] + "\n\n" + cells[3])
EOF
expect "SPEC.md: the row is there" test -s "$ROW"
mark "SPEC.md: the System Manager stays NXP's code" "$ROW" "\bNXP's code" "this project's code" 'Cortex-M33'
mark "SPEC.md: the M7 gets its clocks, power and resources through SCMI" "$ROW" '\bSCMI\b' registers \
	'Cortex-M7' 'clocks' 'power' 'resources'
mark "SPEC.md: the M7 gets the power domains and PHYs hsm-self-defence acts on" "$ROW" '\bpower domains and PHYs' fuses \
	'Cortex-M7' 'hsm-self-defence'
mark "SPEC.md: the System Manager's documentation is missing" "$ROW" '\bmissing\b' held "System Manager('s)? documentation"
mark "SPEC.md: the row links its document" "$ROW" 'system-manager-config/architecture\.md' none.md '\]\('

mark "architecture.md: the System Manager stays NXP's code" "$ARCH" "\bNXP's code" "this project's code" 'Cortex-M33'
mark "architecture.md: the configuration has the four patches applied" "$ARCH" '\bapplied\b' dropped \
	'0001 to 0004' '[Cc]onfiguration'
mark "architecture.md: the M7's clocks, power and resources through SCMI" "$ARCH" 'through\s+SCMI\b' 'through registers' \
	'Cortex-M7' 'clocks' 'power' 'resources'
mark "architecture.md: hsm-self-defence acts on power domains and PHYs through the System Manager" "$ARCH" \
	'through\s+the\s+System\s+Manager\b' directly 'hsm-self-defence' 'power domains' 'PHYs'
mark "architecture.md: the grants are the committed allowlist" "$ARCH" '\(\.\./\.\./system-manager/m7-grants\.txt\)' '(none.txt)' 'M7'
mark "architecture.md: IMX95RM is held" "$ARCH" '(?<!not )\bheld\b' 'not held' 'IMX95RM'
mark "architecture.md: the power-domain facts are in the power-domain map" "$ARCH" '\(power-domain-map\.md\)' '(none.md)' '[Pp]ower-domain facts'
mark "architecture.md: on tamper the M7 shuts the AP LM down through LMM, a system shutdown is the fallback" "$ARCH" \
	'\bfallback\b' 'first step' 'hsm-self-defence' 'LMM' 'SYS ALL'
mark "architecture.md: the M7 holds no grant on the network's power domain or a PHY" "$ARCH" \
	'\bno\s+(?:M7\s+)?grant\b' 'a grant' 'hsm-self-defence' 'PD_NETC' 'PHY'

# The Missing section alone.
MISSING="$TMP_ROOT/missing.md"
python3 - "$ARCH" >"$MISSING" <<'EOF'
import re, sys
found = re.search(r"^## Missing\n(.*?)(?=^## |\Z)", open(sys.argv[1], encoding="utf-8").read(), re.M | re.S)
print(found.group(1) if found else "")
EOF
mark "architecture.md: the System Manager documentation is under Missing" "$MISSING" 'System\s+Manager\s+documentation' 'other notes' '^- '

mark "references/README.md: IMX95RM is listed" "$REFS" '\bIMX95RM\b' IMX95XX '^\| IMX95(RM|XX)\b'
mark "references/README.md: the System Manager documentation is listed" "$REFS" 'System Manager documentation' 'other notes' \
	'^\| (System Manager documentation|other notes)'

# The power-domain map's page: what switching NETC off cuts and what it does not.
PDMAP="$ROOT/docs/system-manager-config/power-domain-map.md"
mark "power-domain-map.md: NETC is the domain switched off" "$PDMAP" '\boff\b' on '18 NETC' 'PD_NETC'
mark "power-domain-map.md: the SerDes PHY has its own rail" "$PDMAP" '\bVDD_ETH\b' PD_NETC '\bSerDes PHY\b' '\brail\b'
mark "power-domain-map.md: switching NETC off does not remove the SerDes PHY's supply" "$PDMAP" \
	'does\s+not\s+remove' removes 'SerDes PHY' 'supply'
mark "power-domain-map.md: the PHY/PCS reset belongs to the NETC slice" "$PDMAP" '\bIRST_0\b' IRST_9 'NETC'

finish

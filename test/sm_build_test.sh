#!/usr/bin/env bash
# test/sm_build_test.sh: scripts/sm-build.sh, `make system-manager`
# (docs/system-manager-config/build.md). Offline: a fake imx-sm repository and
# a fake Arm toolchain tarball stand in for NXP's and Arm's.
set -euo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
sm="$ROOT/scripts/sm-build.sh"
unset FAKE_NONDET FAKE_FAIL FAKE_PERF FAKE_MONITOR FAKE_NOCC FAKE_CCMODE SM_OUT

run bash "$sm" --check "$ROOT/system-manager/sm.lock"
check "the committed lock validates" 0 "lf-6.18.37-2.1.0" "mx95frdm-pro" "15.2.rel1"

# A fake toolchain: a tarball with one top directory holding bin/arm-none-eabi-gcc.
tc="$TMP_ROOT/tc/arm-gnu-toolchain-9.9.rel1-x86_64-arm-none-eabi/bin"
mkdir -p "$tc"
printf '#!/bin/sh\necho fake-gcc\n' >"$tc/arm-none-eabi-gcc"
chmod +x "$tc/arm-none-eabi-gcc"
tar -C "$TMP_ROOT/tc" -cJf "$TMP_ROOT/tc.tar.xz" .
tc_sha=$(sha256sum "$TMP_ROOT/tc.tar.xz" | cut -d' ' -f1)

# A fake imx-sm: `make cfg` copies the .cfg, `make all` writes an image from
# the compiler, M and SOURCE_DATE_EPOCH; FAKE_NONDET adds the tree's path,
# FAKE_FAIL fails the build. `make all` also writes an m33_image.map that
# links monitor.o, and puts the monitor's banner in the image, when M is not
# 0; FAKE_MONITOR=0 or 1 overrides M for that. It writes an m33_image.elf whose
# symbol table defines MONITOR_Cmd in the same case; FAKE_NOMAP=1 and
# FAKE_NOELF=1 leave out the map and the ELF. With V=1 `make all` prints a
# compiler command line with -DMONITOR_MODE=<M> (FAKE_CCMODE overrides the
# value), and -DMONITOR -DTEST_MODE when M is not 0; FAKE_NOCC=1 leaves it
# out. `make cfg` also writes a synthetic
# config_scmi.h (written here, not NXP's): FAKE_PERF picks the fixture
# configs/other/perf-<FAKE_PERF>.h (default "good"); FAKE_PERF=missing writes none.
repo="$TMP_ROOT/imx-sm"
mkdir -p "$repo/configs/other"
# The fault posture (fault-posture.md), every item closed: LM0 "SM" holds the
# system faults and the A55 watchdog faults on sys_reset, the M7 LM is the one
# S-EENV LM and holds its four faults on sys_reset (listed in the fake
# m7-grants.txt below).
sm_faults='LM0 name="SM", safe=feenv
FAULT_DRAM OWNER, reaction=sys_reset
FAULT_MAIN_NOC OWNER, reaction=sys_reset
FAULT_MEGA_NOC OWNER, reaction=sys_reset
FAULT_CENTRAL_NOC OWNER, reaction=sys_reset
FAULT_WDOG3 OWNER, reaction=sys_reset
FAULT_WDOG4 OWNER, reaction=sys_reset'
m7_faults='FAULT_M7_LOCKUP OWNER, reaction=sys_reset
FAULT_M7_RESET OWNER, reaction=sys_reset
FAULT_SW1 OWNER, reaction=sys_reset
FAULT_WDOG5 OWNER, reaction=sys_reset'
# fake_cfg <file> <board= value> [LM0 block] [M7 faults] [AP LM line suffix]:
# the fake board file.
fake_cfg() {
	printf '%s\nLM1 name="M7", safe=seenv\nboard=%s\n%s\nLM2 name="AP"%s\nSCMI_AGENT1 name="AP-S"\nSYS ALL\nSCMI_AGENT2 name="AP-NS"\nDDR EXEC, begin=0x090000000, end=0x0FFFFFFFF\n' \
		"${3-$sm_faults}" "$2" "${4-$m7_faults}" "${5-}" >"$1"
}
fake_cfg "$repo/configs/other/fakepro.cfg" fake
perf_fixture() { # <name> <M7 record's perf line> [other record's perf line]
	{
		printf '/* SCMI AGENT0 Config (M7) */\n#define SM_SCMI_AGNT0_CONFIG \\\n    { \\\n        .name = "M7", \\\n%s\n    }\n' "$2"
		printf '/* SCMI Instance 0 Config (M7) */\n#define I0 \\\n    { \\\n    }\n'
		printf '/* SCMI AGENT1 Config (AP-NS) */\n#define A1 \\\n    { \\\n        .name = "AP-NS", \\\n%s\n    }\n' "${3:-        .sysPerms = SM_SCMI_PERM_ALL, \\}"
	} >"$repo/configs/other/perf-$1.h"
}
bs=$'\\'
perf_all="        .perfPerms[DEV_SM_PERF_M7] = SM_SCMI_PERM_ALL, $bs"
perf_fixture good "$perf_all"
perf_fixture priv "        .perfPerms[DEV_SM_PERF_M7] = SM_SCMI_PERM_PRIV, $bs"
perf_fixture second "$perf_all" "$perf_all"
perf_fixture none "        .sysPerms = SM_SCMI_PERM_ALL, $bs"
printf '/* SCMI AGENT1 Config (AP-NS) */\n#define A1 \\\n    { \\\n        .name = "AP-NS", \\\n        .perfPerms[DEV_SM_PERF_M7] = SM_SCMI_PERM_ALL, \\\n    }\n' >"$repo/configs/other/perf-norec.h"
# What scripts/sm-scmi-check.sh resolves numbers from: the config.mak `make cfg`
# writes, and one definition file each for the device and the board.
mkdir -p "$repo/devices/FAKE/sm" "$repo/devices/FAKE/drivers" "$repo/boards/fakeboard/sm"
printf 'BOARD ?= fakeboard\ninclude ./devices/FAKE/sm/Makefile\n' >"$repo/configs/other/config.mak"
printf '#define DEV_SM_PERF_M7  PERF_IDX_M7\n' >"$repo/devices/FAKE/sm/dev_sm_perf.h"
printf '#define PERF_IDX_M7  3U\n' >"$repo/devices/FAKE/drivers/fsl_perf.h"
printf '#define BRD_SM_NONE  0U\n' >"$repo/boards/fakeboard/sm/brd_sm_fake.h"
# The two ELFs `make all` copies: an ELF32 with one .symtab, as
# scripts/sm-monitor-check.py reads it (test/sm_monitor_check_test.sh, mkelf).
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
	'	mkdir -p configs/$(config) && cp configs/other/$(config).cfg configs/$(config)/config.h' \
	'	[ "$(FAKE_PERF)" = missing ] || cp configs/other/perf-$(or $(FAKE_PERF),good).h configs/$(config)/config_scmi.h' \
	'	cp configs/other/config.mak configs/$(config)/config.mak' \
	'all:' \
	'	[ -z "$(FAKE_FAIL)" ]' \
	'	mkdir -p build/$(config)' \
	'	[ "$(V)" != 1 ] || [ -n "$(FAKE_NOCC)" ] || echo "$(SM_CROSS_COMPILE)gcc -mcpu=cortex-m33 -DMONITOR_MODE=$(or $(FAKE_CCMODE),$(MON))$(if $(filter 0,$(MON)),, -DMONITOR -DTEST_MODE) -O3 -c sm/boot/sm.c -o build/$(config)/sm.o"' \
	'	{ $(SM_CROSS_COMPILE)gcc; echo $(M) $(SOURCE_DATE_EPOCH); date +%FT%T; [ -z "$(FAKE_NONDET)" ] || pwd; [ "$(MON)" = 0 ] || echo "*** SM Debug Monitor ***"; } >build/$(config)/m33_image.bin' \
	'	[ -n "$(FAKE_NOMAP)" ] || { printf "Linker script and memory map\n\n.text 0x1ffc0800 0x2000\n .text.main 0x1ffc0800 0x40 build/$(config)/board.o\n"; [ "$(MON)" = 0 ] || printf " .text.mon 0x1ffc0900 0x1c build/$(config)/monitor.o\n"; } >build/$(config)/m33_image.map' \
	'	[ -n "$(FAKE_NOELF)" ] || cp configs/other/fake-$(if $(filter 0,$(MON)),clean,mon).elf build/$(config)/m33_image.elf' \
	'MON = $(or $(FAKE_MONITOR),$(M))' \
	>"$repo/Makefile"
g() { git -C "$repo" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -c tag.gpgsign=false "$@"; }
git -C "$repo" init -q
g add -A
GIT_COMMITTER_DATE=@1700000000 g commit -q -m fake
g tag -a v1 -m v1
commit=$(git -C "$repo" rev-parse HEAD)
cfg_sha=$(sha256sum "$repo/configs/other/fakepro.cfg" | cut -d' ' -f1)

# The repository's patch, faked: one patch beside the lock, changing the fake
# configuration. patched_sha is the configuration after it applies.
mkdir -p "$TMP_ROOT/patches" "$TMP_ROOT/pa/configs/other" "$TMP_ROOT/pb/configs/other"
fake_cfg "$TMP_ROOT/pa/configs/other/fakepro.cfg" fake
fake_cfg "$TMP_ROOT/pb/configs/other/fakepro.cfg" fake-closed
# mkpatch <dir>: the patch from pa to <dir>'s fakepro.cfg, a/ and b/ prefixes.
mkpatch() {
	(cd "$TMP_ROOT" && diff -u pa/configs/other/fakepro.cfg "$1/configs/other/fakepro.cfg" |
		{ read -r _; read -r _; echo "--- a/configs/other/fakepro.cfg"; echo "+++ b/configs/other/fakepro.cfg"; cat; }) || true
}
mkpatch pb >"$TMP_ROOT/patches/0001-fake.patch"
patch_sha=$(sha256sum "$TMP_ROOT/patches/0001-fake.patch" | cut -d' ' -f1)
patched_sha=$(sha256sum "$TMP_ROOT/pb/configs/other/fakepro.cfg" | cut -d' ' -f1)

# lock [key=value...]: a good lock in $TMP_ROOT/lock, with the overrides.
lock() {
	local f="$TMP_ROOT/lock"
	{
		echo "# fake"
		echo "sm_repo=file://$repo"
		echo "sm_tag=v1"
		echo "sm_commit=$commit"
		echo "sm_config=fakepro"
		echo "sm_config_file=configs/other/fakepro.cfg"
		echo "sm_config_sha256=$cfg_sha"
		echo "sm_patch_sha256=$patch_sha"
		echo "sm_patched_config_sha256=$patched_sha"
		echo "sm_monitor_mode=2"
		echo "toolchain_version=9.9.rel1"
		echo "toolchain_url=file://$TMP_ROOT/tc.tar.xz"
		echo "toolchain_sha256=$tc_sha"
	} >"$f"
	local kv
	for kv in "$@"; do
		python3 -I -c 'import sys; f, kv = sys.argv[1:]; k = kv.split("=")[0]
lines = [l for l in open(f) if not l.startswith(k + "=")]
open(f, "w").write("".join(lines) + (kv + "\n" if "=" in kv else ""))' "$f" "$kv"
	done
}

# has_line <line> <file>: the file holds the line.
has_line() {
	local l
	while IFS= read -r l; do [ "$l" != "$1" ] || return 0; done <"$2"
	return 1
}

# The M7 grants allowlist sits beside the lock: the fake patched block, its
# board line and its four faults.
printf '# fake\nboard=fake-closed\n%s\n' "$m7_faults" >"$TMP_ROOT/m7-grants.txt"
printf '# fake\nSYS ALL\n' >"$TMP_ROOT/ap-s-grants.txt"
printf '# fake\nDDR EXEC, begin=0x090000000, end=0x0FFFFFFFF\n' >"$TMP_ROOT/ap-ns-grants.txt"
# The M7's SCMI manifest: the fake table's one grant, PERF_IDX_M7 = 3.
printf '# fake\nperf DEV_SM_PERF_M7 3 ALL\n' >"$TMP_ROOT/m7-scmi.txt"
# The power-domain map sits there too: the committed map with every owner SM,
# which the fake grants (they name no slice) agree with.
awk '/^[0-9]/ { $8 = "SM" } { print }' "$ROOT/system-manager/power-domains.txt" >"$TMP_ROOT/power-domains.txt"
lock
out="$TMP_ROOT/out"
run env SM_OUT="$out" bash "$sm" "$TMP_ROOT/lock"
check "two identical builds pass" 0 "fetching" "reproducible, m33_image.bin" "pd-map: OK (23 slices, owners checked against fakepro.cfg and 2 grants files)" \
	"SUMMARY sm-fault-posture: 11 closed, 0 open, 0 unknown"
expect "the manifest says reproducible" has_line "reproducible=yes" "$out/sm-manifest.txt"
expect "the image's date stamp is the commit's" has_line "2023-11-14T22:13:20" "$out/m33_image.bin"
expect "the manifest has the commit's time" has_line "source_date_epoch=1700000000" "$out/sm-manifest.txt"
# shellcheck disable=SC2016 # expands in the child shell
expect "SHA256SUMS checks the image" bash -c 'cd "$1" && sha256sum -c --quiet SHA256SUMS' _ "$out"
run env SM_OUT="$out" bash "$sm" "$TMP_ROOT/lock"
check "a second run uses the cache" 0 "reproducible"
if [[ $OUT == *fetching* ]]; then fail "a second run fetches nothing" "$OUT"; else pass "a second run fetches nothing"; fi

run env SM_OUT="$out" FAKE_NONDET=1 bash "$sm" "$TMP_ROOT/lock"
check "differing builds fail" nonzero "not reproducible"
expect "the manifest says not reproducible" has_line "reproducible=no" "$out/sm-manifest.txt"

run env SM_OUT="$out" FAKE_FAIL=1 bash "$sm" "$TMP_ROOT/lock"
check "a failing build fails by name" nonzero "build 1 failed"

lock sm_commit=0123456789abcdef0123456789abcdef01234567
run env SM_OUT="$out" bash "$sm" "$TMP_ROOT/lock"
check "a tag on another commit fails" nonzero "v1 is commit $commit"

# A patched file that widens the M7 block (the allowlist lacks its line) stops the build.
printf 'board=fake\n' >"$TMP_ROOT/m7-grants.txt"
lock
run env SM_OUT="$TMP_ROOT/out4" bash "$sm" "$TMP_ROOT/lock"
check "sm-build.sh stops a build whose patched file widens the M7 block" nonzero "grants: UNLISTED board=fake-closed" "differ from system-manager/m7-grants.txt"
printf '# fake\nboard=fake-closed\n%s\n' "$m7_faults" >"$TMP_ROOT/m7-grants.txt"
# The same for the AP-S agent: an allowlist that lacks a granted line stops the build.
printf '# fake\nPERF_A55 ALL\n' >"$TMP_ROOT/ap-s-grants.txt"
lock
run env SM_OUT="$TMP_ROOT/out4b" bash "$sm" "$TMP_ROOT/lock"
check "sm-build.sh stops a build whose AP-S block is not on the allowlist" nonzero "grants: UNLISTED SYS ALL" "the AP-S grants differ from system-manager/ap-s-grants.txt"
printf '# fake\nSYS ALL\n' >"$TMP_ROOT/ap-s-grants.txt"
# The same for the AP-NS agent, before make runs.
cp "$TMP_ROOT/ap-ns-grants.txt" "$TMP_ROOT/apns.keep"
printf '# fake\nDDR EXEC, begin=0x090000000, end=0x0EFFFFFFF\n' >"$TMP_ROOT/ap-ns-grants.txt"
lock
run env SM_OUT="$TMP_ROOT/out4d" bash "$sm" "$TMP_ROOT/lock"
check "sm-build.sh stops a build whose AP-NS block is not on the allowlist" nonzero \
	"grants: UNLISTED DDR EXEC, begin=0x090000000, end=0x0FFFFFFFF" "the AP-NS grants differ from system-manager/ap-ns-grants.txt"
expect "the unlisted AP-NS build never ran make" [ ! -e "$TMP_ROOT/out4d/build-1.log" ]
expect "the unlisted AP-NS build writes no manifest" [ ! -e "$TMP_ROOT/out4d/sm-manifest.txt" ]
cp "$TMP_ROOT/apns.keep" "$TMP_ROOT/ap-ns-grants.txt"
# The power-domain map: an M7 slice the M7 grants do not name stops the build.
cp "$TMP_ROOT/power-domains.txt" "$TMP_ROOT/pd.keep"
awk '$3 == "PD_M7" { $8 = "M7" } { print }' "$TMP_ROOT/pd.keep" >"$TMP_ROOT/power-domains.txt"
lock
run env SM_OUT="$TMP_ROOT/out4c" bash "$sm" "$TMP_ROOT/lock"
check "sm-build.sh stops a build whose power-domain map disagrees with the grants" nonzero "pd-map: OWNER PD_M7 is M7 in the map, but m7-grants.txt does not name it" "power-domains.txt does not hold for the patched"
cp "$TMP_ROOT/pd.keep" "$TMP_ROOT/power-domains.txt"

# The fault posture gate (fault-posture.md): a patched file that reopens an
# item stops the build before `make`, with no build log and no manifest.
# posture_build <out>: the build over a patch from pa to the variant in pv.
mkdir -p "$TMP_ROOT/pv/configs/other"
posture_build() {
	mkpatch pv >"$TMP_ROOT/patches/0001-fake.patch"
	lock "sm_patch_sha256=$(sha256sum "$TMP_ROOT/patches/0001-fake.patch" | cut -d' ' -f1)" \
		"sm_patched_config_sha256=$(sha256sum "$TMP_ROOT/pv/configs/other/fakepro.cfg" | cut -d' ' -f1)"
	run env SM_OUT="$TMP_ROOT/$1" bash "$sm" "$TMP_ROOT/lock"
}
# A right over the M7 for AP-NS, with the AP-NS allowlist agreeing.
fake_cfg "$TMP_ROOT/pv/configs/other/fakepro.cfg" fake-closed
printf 'CPU_M7P ALL\n' >>"$TMP_ROOT/pv/configs/other/fakepro.cfg"
printf 'CPU_M7P ALL\n' >>"$TMP_ROOT/ap-ns-grants.txt"
posture_build out-m7r
check "sm-build.sh stops a build that gives AP-NS a right over the M7, listed or not" nonzero \
	"grants: REFUSED AP-NS: CPU_M7P ALL" "an A55 agent holds a right over the Cortex-M7"
expect "the refused AP-NS build never ran make" [ ! -e "$TMP_ROOT/out-m7r/build-1.log" ]
expect "the refused AP-NS build writes no manifest" [ ! -e "$TMP_ROOT/out-m7r/sm-manifest.txt" ]
cp "$TMP_ROOT/apns.keep" "$TMP_ROOT/ap-ns-grants.txt"
# An M7 fault back on lm_reset, with the M7 allowlist agreeing, so only the
# posture gate can stop it.
m7_lm=${m7_faults/FAULT_M7_LOCKUP OWNER, reaction=sys_reset/FAULT_M7_LOCKUP OWNER, reaction=lm_reset}
printf '# fake\nboard=fake-closed\n%s\n' "$m7_lm" >"$TMP_ROOT/m7-grants.txt"
fake_cfg "$TMP_ROOT/pv/configs/other/fakepro.cfg" fake-closed "$sm_faults" "$m7_lm"
posture_build out-fp1
check "posture: an M7 fault back on lm_reset stops the build" nonzero \
	"OPEN FAULT_M7_LOCKUP got=lm_reset" "fails scripts/sm-fault-posture-check.py"
expect "posture: the M7 lm_reset build never ran make" [ ! -e "$TMP_ROOT/out-fp1/build-1.log" ]
expect "posture: the M7 lm_reset build writes no manifest" [ ! -e "$TMP_ROOT/out-fp1/sm-manifest.txt" ]
printf '# fake\nboard=fake-closed\n%s\n' "$m7_faults" >"$TMP_ROOT/m7-grants.txt"
# A NoC fault line removed.
fake_cfg "$TMP_ROOT/pv/configs/other/fakepro.cfg" fake-closed "${sm_faults/$'\n'FAULT_MEGA_NOC OWNER, reaction=sys_reset/}"
posture_build out-fp2
check "posture: a missing NoC fault line stops the build" nonzero \
	"OPEN FAULT_MEGA_NOC got=absent" "fails scripts/sm-fault-posture-check.py"
expect "posture: the missing NoC build never ran make" [ ! -e "$TMP_ROOT/out-fp2/build-1.log" ]
expect "posture: the missing NoC build writes no manifest" [ ! -e "$TMP_ROOT/out-fp2/sm-manifest.txt" ]
# A second S-EENV LM.
fake_cfg "$TMP_ROOT/pv/configs/other/fakepro.cfg" fake-closed "$sm_faults" "$m7_faults" ", safe=seenv"
posture_build out-fp3
check "posture: a second S-EENV LM stops the build" nonzero \
	"OPEN S-EENV got=LM1:M7,LM2:AP" "fails scripts/sm-fault-posture-check.py"
expect "posture: the second S-EENV build never ran make" [ ! -e "$TMP_ROOT/out-fp3/build-1.log" ]
expect "posture: the second S-EENV build writes no manifest" [ ! -e "$TMP_ROOT/out-fp3/sm-manifest.txt" ]
mkpatch pb >"$TMP_ROOT/patches/0001-fake.patch"

# The generated SCMI table: the M7 agent holds PERF_M7 at ALL, no other agent.
lock
run env SM_OUT="$TMP_ROOT/out5" bash "$sm" "$TMP_ROOT/lock"
check "perf: the good table passes in the build" 0 "sm-perf-check: M7 PERF_M7=ALL, no other agent" "reproducible, m33_image.bin"
expect "perf: the manifest names the checked grant" has_line "m7_perf_m7=ALL" "$TMP_ROOT/out5/sm-manifest.txt"
run env SM_OUT="$TMP_ROOT/out5" FAKE_PERF=priv bash "$sm" "$TMP_ROOT/lock"
check "perf: the M7 grant at PRIV fails the build" nonzero "the M7 agent's PERF_M7 grant is not ALL: .perfPerms[DEV_SM_PERF_M7] = SM_SCMI_PERM_PRIV," "fails scripts/sm-perf-check.sh"
run env SM_OUT="$TMP_ROOT/out5" FAKE_PERF=second bash "$sm" "$TMP_ROOT/lock"
check "perf: a second agent holding PERF_M7 fails the build" nonzero "2 perfPerms[DEV_SM_PERF_M7] lines" "want exactly 1"
run env SM_OUT="$TMP_ROOT/out5" FAKE_PERF=none bash "$sm" "$TMP_ROOT/lock"
check "perf: a table with no PERF_M7 line fails the build" nonzero "no perfPerms[DEV_SM_PERF_M7] line"
run env SM_OUT="$TMP_ROOT/out5" FAKE_PERF=norec bash "$sm" "$TMP_ROOT/lock"
check "perf: a table with no M7 record fails the build" nonzero "no M7 agent record"
run env SM_OUT="$TMP_ROOT/out5" FAKE_PERF=missing bash "$sm" "$TMP_ROOT/lock"
check "perf: a missing config_scmi.h fails the build" nonzero "cannot read config_scmi.h"
# The M7's SCMI manifest: the good table matches it; a changed number stops the build.
lock
run env SM_OUT="$TMP_ROOT/out5" bash "$sm" "$TMP_ROOT/lock"
check "scmi: the good table matches the manifest in the build" 0 "sm-scmi-check: OK, 1 SCMI permissions of the M7 agent match"
expect "scmi: the build manifest names the checked m7-scmi.txt" \
	has_line "m7_scmi_sha256=$(sha256sum "$TMP_ROOT/m7-scmi.txt" | cut -d' ' -f1)" "$TMP_ROOT/out5/sm-manifest.txt"
printf '# fake\nperf DEV_SM_PERF_M7 4 ALL\n' >"$TMP_ROOT/m7-scmi.txt"
run env SM_OUT="$TMP_ROOT/out5" bash "$sm" "$TMP_ROOT/lock"
check "scmi: a changed number fails the build" nonzero "the number of perf DEV_SM_PERF_M7 is 3, manifest 4" "differ from system-manager/m7-scmi.txt"
printf '# fake\nperf DEV_SM_PERF_M7 3 ALL\n' >"$TMP_ROOT/m7-scmi.txt"

# The monitor check (monitor-check.md): every build proves the lock's monitor
# mode from each tree's map and image.
lock
run env SM_OUT="$TMP_ROOT/out6" bash "$sm" "$TMP_ROOT/lock"
check "monitor: a mode 2 build that links the monitor passes" 0 "PASS mode-agreement: mode 2 and the monitor is linked" "SUMMARY sm-monitor: PASS"
expect "monitor: the manifest names the mode" has_line "monitor_mode=2" "$TMP_ROOT/out6/sm-manifest.txt"
expect "monitor: the manifest says the check passed" has_line "monitor_check=PASS" "$TMP_ROOT/out6/sm-manifest.txt"
lock sm_monitor_mode=0
run env SM_OUT="$TMP_ROOT/out6" bash "$sm" "$TMP_ROOT/lock"
check "monitor: a mode 0 build without the monitor passes" 0 "PASS mode-agreement: mode 0 and no monitor or test code" "SUMMARY sm-monitor: PASS"
check "monitor: the build log's compile lines carry mode 0 and no monitor define" 0 \
	"PASS compile-lines: no monitor, gcov or test code (1 compiler command lines read)" \
	"PASS compile-mode: every one of 1 compiler command lines has -DMONITOR_MODE=0"
expect "monitor: the manifest names mode 0" has_line "monitor_mode=0" "$TMP_ROOT/out6/sm-manifest.txt"
expect "monitor: the build keeps its V=1 log" grep -q -e ' -DMONITOR_MODE=0 .* -c sm/boot/sm.c ' "$TMP_ROOT/out6/build-1.log"
rm -f "$TMP_ROOT/out6/sm-manifest.txt"
run env SM_OUT="$TMP_ROOT/out6" FAKE_MONITOR=1 bash "$sm" "$TMP_ROOT/lock"
check "monitor: a lock at mode 0 over a build that links the monitor fails" nonzero "FAIL map-objects: monitor objects linked: monitor.o (mode 0 carries none)" \
	"FAIL compile-lines: monitor defines or objects compiled: -DMONITOR (mode 0 carries none)" \
	"FAIL compile-mode: mode 0 but compiler command lines differ: 1 with -DMONITOR_MODE=1" \
	"build 1 fails scripts/sm-monitor-check.py"
expect "monitor: a failed check writes no manifest" [ ! -e "$TMP_ROOT/out6/sm-manifest.txt" ]
# A log with no compiler command line (a build without V=1) proves nothing:
# at mode 0 it would read as clean, so the check stops with exit 2.
run env SM_OUT="$TMP_ROOT/out6" FAKE_NOCC=1 bash "$sm" "$TMP_ROOT/lock"
check "monitor: a build log without compiler command lines fails" nonzero "not a make V=1 build log" "build 1 fails scripts/sm-monitor-check.py"
expect "monitor: a log without command lines writes no manifest" [ ! -e "$TMP_ROOT/out6/sm-manifest.txt" ]
lock
run env SM_OUT="$TMP_ROOT/out6" FAKE_MONITOR=0 bash "$sm" "$TMP_ROOT/lock"
check "monitor: a lock at mode 2 over a build without the monitor fails" nonzero "FAIL mode-agreement: mode 2 but no input shows the monitor" "build 1 fails scripts/sm-monitor-check.py"
# Mode 1 and mode 2 link the same objects; only the compile lines tell them apart.
run env SM_OUT="$TMP_ROOT/out6" FAKE_CCMODE=1 bash "$sm" "$TMP_ROOT/lock"
check "monitor: a lock at mode 2 over a build compiled at mode 1 fails" nonzero "FAIL compile-mode: mode 2 but compiler command lines differ: 1 with -DMONITOR_MODE=1" "build 1 fails scripts/sm-monitor-check.py"
# The map and the ELF are required: without them the monitor check would rest
# on the image's strings alone.
run env SM_OUT="$TMP_ROOT/out-nomap" FAKE_NOMAP=1 bash "$sm" "$TMP_ROOT/lock"
check "monitor: a build that writes no m33_image.map fails" nonzero "build 1 made no build/fakepro/m33_image.map"
expect "monitor: a build without a map writes no manifest" [ ! -e "$TMP_ROOT/out-nomap/sm-manifest.txt" ]
run env SM_OUT="$TMP_ROOT/out-noelf" FAKE_NOELF=1 bash "$sm" "$TMP_ROOT/lock"
check "monitor: a build that writes no m33_image.elf fails" nonzero "build 1 made no build/fakepro/m33_image.elf"
expect "monitor: a build without an ELF writes no manifest" [ ! -e "$TMP_ROOT/out-noelf/sm-manifest.txt" ]
# The line outside the M7 record (header present, line only in the other agent).
printf '/* SCMI AGENT0 Config (M7) */\n#define A0 \\\n    { \\\n    }\n/* SCMI AGENT1 Config (AP-NS) */\n    .perfPerms[DEV_SM_PERF_M7] = SM_SCMI_PERM_ALL, \\\n' >"$TMP_ROOT/outside.h"
run "$ROOT/scripts/sm-perf-check.sh" "$TMP_ROOT/outside.h"
check "perf: the only PERF_M7 line in another agent's record fails" 1 "is not in the M7 agent's record"
run "$ROOT/scripts/sm-perf-check.sh"
check "perf: no argument fails with usage" 1 "usage: sm-perf-check.sh"

# sm-perf-placement-check.sh: a PERF_M7 PRIV line in the M7 API list, or right
# after `M7P OWNER`, on scratch copies of a built tree. The fake tree's `make
# cfg` writes the M7 record's PERF_M7 line from the .cfg: the last PERF_M7 or
# M7P line wins, as the survey says the real tool does.
pt="$TMP_ROOT/pt"
mkdir -p "$pt/tree/configs/other"
printf 'LM0 name="SM"\nM7P OWNER\nLM1 name="M7"\n# API\n\nSYS ALL\n\n# Resources\n\nM7P                 OWNER  # CPUs first\nLPIT1 OWNER\nLM2 name="AP"\n' >"$pt/tree/configs/other/fakepro.cfg"
# shellcheck disable=SC2016 # make's $(...) and the shell's, in the fake
printf '%s\n' 'cfg:' \
	'	mkdir -p configs/$(config) && p=ALL; while read -r a b _; do [ "$$a" != PERF_M7 ] || p=$$b; [ "$$a" != M7P ] || p=ALL; done < configs/other/$(config).cfg; printf "/* SCMI AGENT0 Config (M7) */\n    .perfPerms[DEV_SM_PERF_M7] = SM_SCMI_PERM_$$p,\n" > configs/$(config)/config_scmi.h' \
	>"$pt/tree/Makefile"
printf 'sm_config=fakepro\nsm_config_file=configs/other/fakepro.cfg\n' >"$pt/lock"
pc="$ROOT/scripts/sm-perf-placement-check.sh"
cfg_before=$(sha256sum "$pt/tree/configs/other/fakepro.cfg" | cut -d' ' -f1)
run env SM_LOCK="$pt/lock" bash "$pc" "$pt/tree"
check "placement: the API line leaves ALL, the line after M7P OWNER gives PRIV" 0 "api variant: M7 PERF_M7=ALL" "res variant: M7 PERF_M7=PRIV" "sm-perf-placement-check: OK"
expect "placement: the input tree's .cfg is unchanged" has_line "$cfg_before  $pt/tree/configs/other/fakepro.cfg" <(sha256sum "$pt/tree/configs/other/fakepro.cfg")
expect "placement: the input tree has no config_scmi.h" [ ! -e "$pt/tree/configs/fakepro/config_scmi.h" ]
expect "placement: the scratch copies are removed" [ -z "$(find "$pt" -maxdepth 1 -name 'placement-*')" ]
printf 'LM1 name="M7"\n# API\nSYS ALL\n\n# Resources\n\nLPIT1 OWNER\n' >"$pt/tree/configs/other/fakepro.cfg"
run env SM_LOCK="$pt/lock" bash "$pc" "$pt/tree"
check "placement: a missing M7P OWNER anchor fails closed" nonzero "anchor for the res variant missing"
printf 'LM1 name="M7"\nSYS ALL\nM7P OWNER\n' >"$pt/tree/configs/other/fakepro.cfg"
run env SM_LOCK="$pt/lock" bash "$pc" "$pt/tree"
check "placement: a missing Resources header fails closed" nonzero "no API header in the M7 block"
printf 'LM2 name="AP"\n' >"$pt/tree/configs/other/fakepro.cfg"
run env SM_LOCK="$pt/lock" bash "$pc" "$pt/tree"
check "placement: no M7 block fails closed" nonzero "no M7 LM block"
run bash "$pc"
check "placement: no argument fails with usage" 1 "usage: sm-perf-placement-check.sh"
run "$ROOT/scripts/sm-perf-check.sh" --want PRIV "$repo/configs/other/perf-good.h"
check "placement: sm-perf-check.sh --want PRIV rejects an ALL table" 1 "is not PRIV"
run "$ROOT/scripts/sm-perf-check.sh" --want ALL "$repo/configs/other/perf-good.h"
check "placement: sm-perf-check.sh --want ALL is the default" 0 "M7 PERF_M7=ALL"

lock sm_config_sha256=0000000000000000000000000000000000000000000000000000000000000000
run env SM_OUT="$out" bash "$sm" "$TMP_ROOT/lock"
check "a changed configuration fails" nonzero "configs/other/fakepro.cfg SHA-256 is $cfg_sha"

lock sm_patch_sha256=0000000000000000000000000000000000000000000000000000000000000000
run env SM_OUT="$TMP_ROOT/out3" bash "$sm" "$TMP_ROOT/lock"
check "a patch of another digest fails" nonzero "patches SHA-256 is $patch_sha"
lock sm_patched_config_sha256=0000000000000000000000000000000000000000000000000000000000000000
run env SM_OUT="$out" bash "$sm" "$TMP_ROOT/lock"
check "a patched configuration of another digest fails" nonzero "patched configs/other/fakepro.cfg SHA-256 is $patched_sha"
expect "the patch reached the fake build" has_line "board=fake-closed" "$out/tree-1/configs/other/fakepro.cfg"
lock
printf '+x\n' >>"$TMP_ROOT/patches/0001-fake.patch"
run env SM_OUT="$out" bash "$sm" "$TMP_ROOT/lock"
check "an edited patch fails" nonzero "patches SHA-256 is"
head -n -1 "$TMP_ROOT/patches/0001-fake.patch" >"$TMP_ROOT/patches/x" && mv "$TMP_ROOT/patches/x" "$TMP_ROOT/patches/0001-fake.patch"

# The committed patch, offline: it changes only the M7 LM's fault reactions
# (build.md section 5), each lm_reset to sys_reset or sys_shutdown, and
# matches the lock.
patch_file="$ROOT/system-manager/patches/0001-m7-faults-fail-closed.patch"
expect "the committed patch matches the lock's patch digest" \
	has_line "sm_patch_sha256=$(cat "$ROOT"/system-manager/patches/*.patch | sha256sum | cut -d' ' -f1)" "$ROOT/system-manager/sm.lock"
run python3 -I -c '
import re, sys
want = {"FAULT_M7_LOCKUP", "FAULT_M7_RESET", "FAULT_SW1", "FAULT_WDOG5"}
old, new = {}, {}
lines = open(sys.argv[1]).read().split("\n")
# The description and Upstream-Status header above the first "--- " is not the diff.
for l in lines[[x.startswith("--- ") for x in lines].index(True):]:
    if l.startswith(("---", "+++", "@@", " ")) or not l:
        continue
    m = re.match(r"^([-+])(FAULT_[A-Z0-9_]+) +OWNER, reaction=([a-z_]+)$", l)
    if not m:
        sys.exit("changed line is not a fault reaction: " + l)
    (old if m[1] == "-" else new)[m[2]] = m[3]
if set(old) != want or set(new) != want:
    sys.exit("changed faults %s, want %s" % (sorted(old), sorted(want)))
if any(v != "lm_reset" for v in old.values()):
    sys.exit("a changed reaction was not lm_reset")
if any(v not in ("sys_reset", "sys_shutdown") for v in new.values()):
    sys.exit("a new reaction is not sys_reset or sys_shutdown")
print("patch touches only M7 faults")
' "$patch_file"
check "the committed patch changes only the M7 LM's fault reactions" 0 "patch touches only M7 faults"

# 0002: only test keys and BRD_SM_CTRL_TEST* grants of the M7 LM leave.
patch2="$ROOT/system-manager/patches/0002-m7-no-test-grants.patch"
run python3 -I -c '
import re, sys
def norm(s):
    return re.sub(r"\s+", " ", s.replace("\\", " ")).strip().rstrip(",")
def untest(s):
    return re.sub(r",? ?\btest(=\w+)?\b,?", lambda m: "," if m[0].startswith(",") and m[0].endswith(",") else "", s)
rem, add = [], []
lines = open(sys.argv[1]).read().split("\n")
# The description and Upstream-Status header above the first "--- " is not the diff.
for l in lines[[x.startswith("--- ") for x in lines].index(True):]:
    if l.startswith(("---", "+++", "@@", " ")) or not l:
        continue
    (rem if l[0] == "-" else add).append(l[1:])
for l in rem + add:
    if re.match(r"(FAULT_|SYS\b|LMM_2\b)", l):
        sys.exit("touches a Faults, SYS or LMM_2 line: " + l)
for l in rem:
    if not re.search(r"\btest\b|BRD_SM_CTRL_TEST", l) and not l.rstrip().endswith("\\"):
        sys.exit("removed line carries no test grant: " + l)
want = norm(" ".join(untest(l) for l in rem if "BRD_SM_CTRL_TEST" not in l and not re.match(r"PD_M7\s", l)))
got = norm(" ".join(add))
if not any(re.fullmatch(r"LPUART3\s+OWNER", l) for l in add) or not any(re.fullmatch(r"LPUART3\s+OWNER, test", l) for l in rem):
    sys.exit("LPUART3 must keep OWNER and lose only its test key")
if norm(untest(want)) != norm(got):
    sys.exit("added lines are not the removed lines without the test key: %r vs %r" % (want, got))
hunks = [l for l in open(sys.argv[1]).read().split("\n") if l.startswith("@@")]
for h in hunks:
    s = int(re.match(r"@@ -(\d+)", h)[1])
    if s < 366 or s > 410:
        sys.exit("hunk outside the M7 LM block: " + h)
print("patch 0002 touches only M7 test grants")
' "$patch2"
check "0002 takes only test keys and test grants out of the M7 LM" 0 "patch 0002 touches only M7 test grants"

# The M7 block check of sm-build.sh, on a fake patched configuration.
mkdir -p "$TMP_ROOT/m7"
printf 'LM0 name="SM"\ntest\nLM1 name="M7"\nX OWNER\n# test\nLM2 name="AP"\nY OWNER, test\n' >"$TMP_ROOT/m7/ok.cfg"
printf 'LM1 name="M7"\nX OWNER, test\n' >"$TMP_ROOT/m7/bad1.cfg"
printf 'LM1 name="M7"\nBRD_SM_CTRL_TEST_A ALL\n' >"$TMP_ROOT/m7/bad2.cfg"
printf 'LM1 name="M7"\nMAILBOX type=mu, test=8\n' >"$TMP_ROOT/m7/bad3.cfg"
printf 'LM1 name="M7"\nCHANNEL a, \\\n   test=default\n' >"$TMP_ROOT/m7/ok2.cfg"
printf 'LM2 name="AP"\n' >"$TMP_ROOT/m7/none.cfg"
python3 -I -c '
import re, sys
s = open(sys.argv[1]).read()
sys.stdout.write(re.search(r"^m7_clean\(\) \{.*?^\}\n", s, re.S | re.M)[0])
' "$sm" >"$TMP_ROOT/m7/fn.sh"
m7run() { bash -c 'die() { echo "$*" >&2; exit 1; }; . "$1"; m7_clean "$2"' _ "$TMP_ROOT/m7/fn.sh" "$TMP_ROOT/m7/$1.cfg"; }
run m7run ok
check "sm-build.sh accepts an M7 block without a test grant" 0 ""
run m7run ok2
check "sm-build.sh keeps the default test channel key the tool needs" 0 ""
for c in bad1 bad2 bad3; do
	run m7run "$c"
	check "sm-build.sh refuses an M7 block with a test grant ($c)" nonzero "still holds a test grant"
done
run m7run none
check "sm-build.sh refuses a configuration with no M7 block" nonzero "no M7 LM block"

# sm-grants-check.sh: the M7 block's grants equal the reviewed list.
gc="$ROOT/scripts/sm-grants-check.sh"
g="$TMP_ROOT/g"
mkdir -p "$g"
printf 'LM0 name="SM"\nSYS ALL\nLM1 name="M7"\n# c\nB OWNER\n\nA ALL, \\\n   x=1\nC  READONLY # t\nLM2 name="AP"\nZ ALL\n' >"$g/cfg"
printf '# list\nA ALL, x=1\nB OWNER\nC READONLY\n' >"$g/ok.txt"
printf 'C READONLY\nB OWNER\nA ALL, x=1\n' >"$g/reorder.txt"
printf 'A ALL, x=1\nB OWNER\nC READONLY\nD ALL\n' >"$g/stale.txt"
printf 'A ALL, x=1\nB OWNER\n' >"$g/unlisted.txt"
printf '# only a comment\n\n' >"$g/empty.txt"
printf 'LM2 name="AP"\nZ ALL\n' >"$g/nom7.cfg"
run "$gc" "$g/cfg" "$g/ok.txt"
check "grants: a block matching the allowlist passes" 0 "grants: OK (3 lines)"
run "$gc" "$g/cfg" "$g/reorder.txt"
check "grants: a reordered list passes" 0 "grants: OK (3 lines)"
run "$gc" "$g/cfg" "$g/unlisted.txt"
check "grants: an extra grant line fails with UNLISTED" 1 "grants: UNLISTED C READONLY" "grants: FAILED"
run "$gc" "$g/cfg" "$g/stale.txt"
check "grants: a missing line fails with STALE" 1 "grants: STALE D ALL" "grants: FAILED"
run "$gc" "$g/nom7.cfg" "$g/ok.txt"
check "grants: a missing M7 block fails" 1 "no M7 LM block"
run "$gc" "$g/cfg" "$g/empty.txt"
check "grants: an empty allowlist fails" 1 "is empty"
run "$gc" "$g/cfg" "$g/none.txt"
check "grants: a missing allowlist fails" 1 "no allowlist"
run "$gc" "$g/none.cfg" "$g/ok.txt"
check "grants: an unreadable cfg fails" 1 "cannot read"
run "$gc" --print "$g/cfg"
check "grants: --print shows the normalised sorted grants" 0 "A ALL, x=1"
# shellcheck disable=SC2016 # expands in the child shell
expect "grants: --print output is the allowlist's lines" \
	bash -c '[ "$("$1" --print "$2")" = "$(tail -n 3 "$3")" ]' _ "$gc" "$g/cfg" "$g/ok.txt"
expect "grants: the committed allowlist is non-empty" \
	[ -s "$ROOT/system-manager/m7-grants.txt" ]

# --ap-s: the AP-S agent's section of LM "AP" equals the reviewed list.
printf 'LM1 name="M7"\nSCMI_AGENT0 name="M7"\nLMM_2 ALL\nLM2 name="AP"\nSCMI_AGENT1 name="AP-S", secure\n# c\nSYS ALL\nPERF_A55 ALL, \\\n  x=1\nSCMI_AGENT2 name="AP-NS"\nLMM_1 NOTIFY\n' >"$g/aps.cfg"
printf '# list\nSYS ALL\nPERF_A55 ALL, x=1\n' >"$g/aps-ok.txt"
printf 'SYS ALL\n' >"$g/aps-stale.txt"
printf 'SYS ALL\nPERF_A55 ALL, x=1\nCPU_M7P ALL\n' >"$g/aps-stale2.txt"
printf 'LM2 name="AP"\nSCMI_AGENT1 name="AP-S", secure\nSYS ALL\nPERF_A55 ALL, x=1\nLMM_M7 ALL\n' >"$g/aps-lmm.cfg"
printf 'LM2 name="AP"\nSCMI_AGENT1 name="AP-S", secure\nSYS ALL\nPERF_A55 ALL, x=1\nCPU_M7P ALL\nPD_M7 ALL\n' >"$g/aps-cpu.cfg"
printf 'LM2 name="AP"\nSCMI_AGENT2 name="AP-NS"\nSYS ALL\n' >"$g/aps-none.cfg"
printf 'LM1 name="M7"\nSCMI_AGENT1 name="AP-S"\nSYS ALL\nLM2 name="AP"\nSCMI_AGENT2 name="AP-NS"\n' >"$g/aps-wronglm.cfg"
run "$gc" --ap-s "$g/aps.cfg" "$g/aps-ok.txt"
check "grants --ap-s: a block matching the allowlist passes (other agents and LMs ignored)" 0 "grants: OK (2 lines)"
run "$gc" --ap-s "$g/aps-lmm.cfg" "$g/aps-ok.txt"
check "grants --ap-s: an extra LMM_M7 line is UNLISTED" 1 "grants: UNLISTED LMM_M7 ALL" "grants: FAILED"
run "$gc" --ap-s "$g/aps-cpu.cfg" "$g/aps-ok.txt"
check "grants --ap-s: extra CPU_M7P and PD_M7 lines are UNLISTED" 1 "grants: UNLISTED CPU_M7P ALL" "grants: UNLISTED PD_M7 ALL"
run "$gc" --ap-s "$g/aps.cfg" "$g/aps-stale2.txt"
check "grants --ap-s: a listed line the file lacks is STALE" 1 "grants: STALE CPU_M7P ALL" "grants: FAILED"
run "$gc" --ap-s "$g/aps.cfg" "$g/aps-stale.txt"
check "grants --ap-s: a removed listed line is UNLISTED the other way" 1 "grants: UNLISTED PERF_A55 ALL, x=1"
# Define lines (DFMT0:, OWNER: ...): the AP-S agent's own sit before its header and
# are grants; the ones that end its section belong to the next agent (AP-NS).
printf 'LM2 name="AP"\nDFMT0: sa=bypass\nOWNER: perm=sec_rw, api=all\nSCMI_AGENT1 name="AP-S", secure\nSYS ALL\nDFMT0: sa=nonsecure\nOWNER: perm=rw, api=all\nSCMI_AGENT2 name="AP-NS"\nLMM_1 NOTIFY\n' >"$g/aps-def.cfg"
printf 'SYS ALL\nDFMT0: sa=bypass\nOWNER: perm=sec_rw, api=all\n' >"$g/aps-def-ok.txt"
run "$gc" --ap-s "$g/aps-def.cfg" "$g/aps-def-ok.txt"
check "grants --ap-s: the AP-S defines before its header are grants, the next agent's are not" 0 "grants: OK (3 lines)"
run "$gc" --ap-s "$g/aps-def.cfg" "$g/aps-ok.txt"
check "grants --ap-s: a define before the AP-S header that the list lacks is UNLISTED" 1 "grants: UNLISTED DFMT0: sa=bypass" "grants: UNLISTED OWNER: perm=sec_rw, api=all"
printf 'LM2 name="AP"\nSCMI_AGENT1 name="AP-S", secure\nSYS ALL\nOWNER: perm=rw, api=all\nPERF_A55 ALL\nSCMI_AGENT2 name="AP-NS"\n' >"$g/aps-mid.cfg"
printf 'SYS ALL\n' >"$g/aps-mid-no.txt"
run "$gc" --ap-s "$g/aps-mid.cfg" "$g/aps-mid-no.txt"
check "grants --ap-s: a define in the middle of the section is a grant and hides no line after it" 1 "grants: UNLISTED OWNER: perm=rw, api=all" "grants: UNLISTED PERF_A55 ALL"
run "$gc" --ap-s "$g/aps-none.cfg" "$g/aps-ok.txt"
check "grants --ap-s: an absent AP-S block fails by name" 1 "no AP-S agent block in LM AP"
run "$gc" --ap-s "$g/aps-wronglm.cfg" "$g/aps-ok.txt"
check "grants --ap-s: an AP-S agent outside LM AP is not taken" 1 "no AP-S agent block in LM AP"
printf 'SCMI_AGENT0 name="M7"\nLMM_2 ALL\n' >"$g/aps-m7.txt"
run "$gc" "$g/aps.cfg" "$g/aps-m7.txt"
check "grants: the M7 mode ignores the AP-S block" 0 "grants: OK (2 lines)"
run "$gc" --ap-s --print "$g/aps.cfg"
check "grants --ap-s --print shows the AP-S grants" 0 "PERF_A55 ALL, x=1"
# shellcheck disable=SC2016 # expands in the child shell
expect "grants: the committed AP-S allowlist is non-empty and lists no M7 right" \
	bash -c '[ -s "$1" ] && ! grep -Eq "^(LMM_|CPU_M7P|PD_M7)" "$1"' _ "$ROOT/system-manager/ap-s-grants.txt"

# --ap-ns: the AP-NS agent's section, with the same parser.
# apns_cfg <name> <AP-S lines> <AP-NS lines>: a configuration with both A55 agents.
apns_cfg() {
	printf 'LM1 name="M7"\nSCMI_AGENT0 name="M7"\nM7P OWNER\nLM2 name="AP"\nOWNER: perm=sec_rw, api=all\nSCMI_AGENT1 name="AP-S", secure\nSYS ALL\n%sOWNER: perm=rw, api=all\nSCMI_AGENT2 name="AP-NS"\nLMM_1 NOTIFY\nGPIO2 OWNER\n%s' "$2" "$3" >"$g/$1.cfg"
}
ns_ddr='DDR EXEC, begin=0x08E000000, end=0x87FFFFFFF'
ns_ocram='OCRAM EXEC, begin=0x0204C0000, size=96K'
apns_cfg apns "" "$ns_ddr"$'\n'"$ns_ocram"$'\n'
printf '%s\n' '# list' 'OWNER: perm=rw, api=all' 'LMM_1 NOTIFY' 'GPIO2 OWNER' "$ns_ddr" "$ns_ocram" >"$g/apns-ok.txt"
printf '%s\n' 'SYS ALL' 'OWNER: perm=sec_rw, api=all' >"$g/apns-s-ok.txt"
run "$gc" --ap-ns "$g/apns.cfg" "$g/apns-ok.txt"
check "grants --ap-ns: a block matching the allowlist passes (AP-S and the M7 LM ignored)" 0 "grants: OK (5 lines)"
run "$gc" --ap-s "$g/apns.cfg" "$g/apns-s-ok.txt"
check "grants --ap-s: the same file passes for AP-S" 0 "grants: OK (2 lines)"
run "$gc" --ap-ns --print "$g/apns.cfg"
check "grants --ap-ns --print shows the AP-NS grants" 0 "GPIO2 OWNER" "$ns_ocram" "OWNER: perm=rw, api=all"
apns_cfg apns-new "" "$ns_ddr"$'\n'"$ns_ocram"$'\nLPUART9 OWNER\n'
run "$gc" --ap-ns "$g/apns-new.cfg" "$g/apns-ok.txt"
check "grants --ap-ns: a new OWNER line is UNLISTED" 1 "grants: UNLISTED LPUART9 OWNER" "grants: FAILED"
apns_cfg apns-wide "" 'DDR EXEC, begin=0x086000000, end=0x87FFFFFFF'$'\n'"$ns_ocram"$'\n'
run "$gc" --ap-ns "$g/apns-wide.cfg" "$g/apns-ok.txt"
check "grants --ap-ns: a widened memory range is UNLISTED, and the listed one STALE" 1 \
	"grants: UNLISTED DDR EXEC, begin=0x086000000, end=0x87FFFFFFF" "grants: STALE $ns_ddr"
printf 'LM2 name="AP"\nSCMI_AGENT1 name="AP-S", secure\nSYS ALL\n' >"$g/apns-none.cfg"
run "$gc" --ap-ns "$g/apns-none.cfg" "$g/apns-ok.txt"
check "grants --ap-ns: an absent AP-NS block fails by name" 1 "no AP-NS agent block in LM AP"
# A domain header does not end the section: the tool keeps the agent after it.
apns_cfg apns-dom "" "$ns_ddr"$'\n'"$ns_ocram"$'\nDOM9 did=9\nLPUART9 OWNER\n'
run "$gc" --ap-ns "$g/apns-dom.cfg" "$g/apns-ok.txt"
check "grants --ap-ns: a domain header hides no line after it" 1 "grants: UNLISTED DOM9 did=9" "grants: UNLISTED LPUART9 OWNER"

# A right over the M7 is REFUSED for both A55 agents, also when the list holds it.
# m7_refused <agent> <line>: the line added to that agent's section and list.
nr=0
m7_refused() {
	local flag list
	nr=$((nr + 1))
	if [ "$1" = AP-S ]; then
		flag=--ap-s list="$g/apns-s-ok.txt"
		apns_cfg "ref$nr" "$2"$'\n' "$ns_ddr"$'\n'"$ns_ocram"$'\n'
	else
		flag=--ap-ns list="$g/apns-ok.txt"
		apns_cfg "ref$nr" "" "$ns_ddr"$'\n'"$ns_ocram"$'\n'"$2"$'\n'
	fi
	run "$gc" "$flag" "$g/ref$nr.cfg" "$list"
	check "grants $flag: '$2' is REFUSED" 1 "grants: REFUSED $1: $2" "grants: FAILED"
	{ cat "$list"; printf '%s\n' "$2"; } >"$g/ref$nr.txt"
	run "$gc" "$flag" "$g/ref$nr.cfg" "$g/ref$nr.txt"
	check "grants $flag: '$2' is REFUSED when the list holds it too" 1 "grants: REFUSED $1: $2" "grants: FAILED"
	if [[ $OUT == *UNLISTED* || $OUT == *STALE* ]]; then
		fail "grants $flag: only the refusal stops '$2' when it is listed" "$OUT"
	else
		pass "grants $flag: only the refusal stops '$2' when it is listed"
	fi
}
for a in AP-S AP-NS; do
	for l in 'M7MIX DATA, begin=0x020400000, end=0x02043FFFF' 'M7MIX READONLY' 'M7P OWNER' 'CPU_M7P ALL' 'PD_M7 GET' \
		'LMM_1 ALL' 'WDOG5 OWNER' 'MU5_A OWNER' 'MU_ELE5 OWNER' 'OCRAM EXEC, begin=0x020380000, end=0x02047FFFF' \
		'OCRAM DATA, begin=0x02047FFFF, size=4K' 'OCRAM DATA, begin=0x020300000, end=0x020380000' \
		'OCRAM EXEC, begin=0x020480000' 'OCRAM EXEC, begin=0x020480000, size=4K, begin=0x020400000' \
		'DEV_SM_CPU_M7P ALL'; do
		m7_refused "$a" "$l"
	done
done
m7_refused AP-S 'LMM_1 NOTIFY'
m7_refused AP-NS 'LMM_1 SET'
m7_refused AP-NS 'LMM_1 PRIV'
m7_refused AP-NS 'LMM_01 ALL'
m7_refused AP-NS 'X: M7P OWNER'
# A right over the M7 before the first agent of the LM belongs to the A55 too.
printf 'LM2 name="AP"\nPD_M7 start=1\nSCMI_AGENT2 name="AP-NS"\nGPIO2 OWNER\n' >"$g/ref-lm.cfg"
printf 'GPIO2 OWNER\n' >"$g/ref-lm.txt"
run "$gc" --ap-ns "$g/ref-lm.cfg" "$g/ref-lm.txt"
check "grants --ap-ns: a right over the M7 before the first agent is REFUSED" 1 "grants: REFUSED LM AP: PD_M7 start=1"
# A name and its permission on two lines, joined by a backslash, are one line.
apns_cfg ref-cont "" "$ns_ddr"$'\n'"$ns_ocram"$'\nM7P \\\n  OWNER\n'
{ cat "$g/apns-ok.txt"; printf 'M7P OWNER\n'; } >"$g/ref-cont.txt"
run "$gc" --ap-ns "$g/ref-cont.cfg" "$g/ref-cont.txt"
check "grants --ap-ns: a continued line with a right over the M7 is REFUSED" 1 "grants: REFUSED AP-NS: M7P OWNER"
# The memory on either side of the M7's is not refused.
apns_cfg apns-edge "" 'OCRAM EXEC, begin=0x020480000, size=256K'$'\nOCRAM DATA, begin=0x020300000, end=0x02037FFFF\nLMM_1 GET\n'
"$gc" --ap-ns --print "$g/apns-edge.cfg" >"$g/apns-edge.txt"
run "$gc" --ap-ns "$g/apns-edge.cfg" "$g/apns-edge.txt"
check "grants --ap-ns: OCRAM beside the M7's memory and LMM_1 GET are not refused" 0 "grants: OK (6 lines)"
# lmm_notify_only <list>: its one machine grant is LMM_1 at notify.
lmm_notify_only() {
	[ "$(grep -E '^LMM_' "$1")" = "LMM_1 NOTIFY" ]
}
expect "grants: the committed AP-NS allowlist is non-empty and gives LMM_1 at notify only" \
	lmm_notify_only "$ROOT/system-manager/ap-ns-grants.txt"

# --secure-window: no DDR grant but AP-S's may overlap [base, end] (end inclusive).
# win_cfg <name> <AP-NS DDR line>: a configuration whose AP-S agent holds the
# window and whose AP-NS agent holds the given line.
win_cfg() {
	printf 'LM1 name="M7"\nDDR EXEC, begin=0x080000000, end=0x087FFFFFF\nLM2 name="AP"\nSCMI_AGENT1 name="AP-S", secure\nDDR EXEC, begin=0x08A000000, end=0x08DFFFFFF\nSCMI_AGENT2 name="AP-NS"\n%s\n' "$2" >"$g/win-$1.cfg"
}
win_cfg below 'DDR EXEC, begin=0x088000000, end=0x089FFFFFF'
win_cfg above 'DDR EXEC, begin=0x08E000000, end=0x0FFFFFFFF'
win_cfg abovesize 'DDR EXEC, begin=0x08E000000, size=32M'
win_cfg start 'DDR EXEC, begin=0x088000000, end=0x08A000000'
win_cfg end 'DDR EXEC, begin=0x08DFFFFFF, end=0x08FFFFFFF'
win_cfg contains 'DDR EXEC, begin=0x080000000, end=0x0FFFFFFFF'
win_cfg sizeover 'DDR EXEC, begin=0x089000000, size=0x1000001'
win_cfg unparsable 'DDR EXEC, begin=0x08E000000, end=top'
win_cfg nobegin 'DDR EXEC, end=0x08FFFFFFF'
win_cfg cont 'DDR EXEC, \
  begin=0x08C000000, end=0x08C0FFFFF'
printf 'DDR EXEC, begin=0x08B000000, end=0x08BFFFFFF\nLM2 name="AP"\nSCMI_AGENT1 name="AP-S", secure\n' >"$g/win-prelm.cfg"
printf 'LM1 name="M7"\nSCMI_AGENT1 name="AP-S", secure\nDDR EXEC, begin=0x08A000000, end=0x08DFFFFFF\n' >"$g/win-wronglm.cfg"
for c in below above abovesize; do
	run "$gc" --secure-window "$g/win-$c.cfg" 0x8A000000 0x8DFFFFFF
	check "secure-window: an AP-NS grant adjacent to the window ($c) passes" 0 "window: OK"
done
for c in start end contains sizeover cont prelm wronglm; do
	run "$gc" --secure-window "$g/win-$c.cfg" 0x8A000000 0x8DFFFFFF
	check "secure-window: a non-AP-S grant overlapping the window ($c) fails" 1 "window: OVERLAP" "window: FAILED"
done
run "$gc" --secure-window "$g/win-start.cfg" 0x8A000000 0x8DFFFFFF
check "secure-window: the overlap message names the agent and the grant" 1 'SCMI_AGENT2 name="AP-NS" grants DDR EXEC, begin=0x088000000, end=0x08A000000'
for c in unparsable nobegin; do
	run "$gc" --secure-window "$g/win-$c.cfg" 0x8A000000 0x8DFFFFFF
	check "secure-window: an unparsable DDR grant ($c) fails closed" 1 "window: UNPARSABLE" "window: FAILED"
done
run "$gc" --secure-window "$g/win-below.cfg" 0x8A000000 nope
check "secure-window: an unparsable window fails" 1 "bad secure window"
run "$gc" --secure-window "$g/none.cfg" 0x8A000000 0x8DFFFFFF
check "secure-window: an unreadable cfg fails" 1 "cannot read"
run "$gc" --secure-window "$g/win-below.cfg" 0x8A000000 0x8DFFFFFF
check "secure-window: the OK line names the cfg, the window and the count" 0 "secure-window: OK $g/win-below.cfg 0x8A000000..0x8DFFFFFF (2 non-AP-S DDR grants checked)"
# An empty match is never OK: a configuration whose only DDR grant is AP-S's,
# or with no DDR line at all, fails.
printf 'LM2 name="AP"\nSCMI_AGENT1 name="AP-S", secure\nDDR EXEC, begin=0x08A000000, end=0x08DFFFFFF\nSCMI_AGENT2 name="AP-NS"\nPERIPH lpuart1\n' >"$g/win-apsonly.cfg"
printf 'LM2 name="AP"\nSCMI_AGENT2 name="AP-NS"\nMEM EXEC, begin=0x090000000, end=0x0FFFFFFFF\n' >"$g/win-noddr.cfg"
for c in apsonly noddr; do
	run "$gc" --secure-window "$g/win-$c.cfg" 0x8A000000 0x8DFFFFFF
	check "secure-window: a cfg with no non-AP-S DDR line ($c) fails" 1 "window: NO GRANTS win-$c.cfg" "window: FAILED"
	case $OUT in *"window: OK"*) fail "secure-window: no OK line for $c" "it printed one" ;; *) pass "secure-window: no OK line for $c" ;; esac
done
# The pinned file's ELE and V2X domain grants (mx95frdm-pro.cfg:82, 107-109,
# under DOM0 and DOM12) overlap the window; patch 0003 splits them around it.
# The fixture is 0003's pre-image with the two domain headers before its hunks.
patch3="$ROOT/system-manager/patches/0003-no-ddr-grant-over-secure-window.patch"
mkdir -p "$g/dom/configs/other"
awk 'BEGIN { h = 0 }
	/^@@/ { h++; print (h == 1 ? "DOM0                name=\"ELE\", did=0" : "DOM12               name=\"V2X\", did=12"); next }
	h && (/^[ -]/ || /^$/) { print substr($0, 2) }' "$patch3" >"$g/dom/configs/other/mx95frdm-pro.cfg"
dom_cfg="$g/dom/configs/other/mx95frdm-pro.cfg"
for want in 'DDR                 DATA, begin=0x080000000, end=0x87FFFFFFF, nodbg' \
	'DDR                 READONLY, begin=0x080000000, end=0x08AFFFFFF, nodbg' \
	'DDR                 DATA, begin=0x08B000000, end=0x08BFFFFFF, nodbg' \
	'DDR                 READONLY, begin=0x08C000000, end=0x87FFFFFFF, nodbg'; do
	expect "the ELE and V2X fixture holds the pinned line $(printf '%s' "$want" | tr -s ' ')" has_line "$want" "$dom_cfg"
done
run "$gc" --secure-window "$dom_cfg" 0x8A000000 0x8DFFFFFF
check "secure-window: the pinned ELE and V2X DDR grants fail" 1 "window: FAILED" \
	'DOM0 name="ELE", did=0 grants DDR DATA, begin=0x080000000, end=0x87FFFFFFF, nodbg, inside' \
	'DOM12 name="V2X", did=12 grants DDR READONLY, begin=0x080000000, end=0x08AFFFFFF, nodbg, inside' \
	'DOM12 name="V2X", did=12 grants DDR DATA, begin=0x08B000000, end=0x08BFFFFFF, nodbg, inside' \
	'DOM12 name="V2X", did=12 grants DDR READONLY, begin=0x08C000000, end=0x87FFFFFFF, nodbg, inside'
n_over=$(printf '%s\n' "$OUT" | awk '/^window: OVERLAP/ { n++ } END { print n + 0 }')
if [ "$n_over" = 4 ]; then pass "secure-window: all four ELE and V2X lines overlap"; else fail "secure-window: all four ELE and V2X lines overlap" "$n_over OVERLAP lines"; fi
run git -C "$g/dom" apply "$patch3"
check "0003 applies to the ELE and V2X fixture" 0
run "$gc" --secure-window "$dom_cfg" 0x8A000000 0x8DFFFFFF
check "secure-window: the ELE and V2X grants pass after 0003" 0 "secure-window: OK $dom_cfg 0x8A000000..0x8DFFFFFF (4 non-AP-S DDR grants checked)"
run awk '/^[-+][^-+]/ && !/^[-+]DDR / { print "not a DDR line: " $0; bad = 1 } END { exit bad }' "$patch3"
check "0003 changes only DDR lines" 0

# 0004: the three NoC faults of the LM0 "SM" list, on sys_reset, added and
# nothing else (docs/plans/379.md slice 1; build.md section 5).
patch4="$ROOT/system-manager/patches/0004-noc-faults-sys-reset.patch"
expect "0004 exists" test -f "$patch4"
run python3 -I -c '
import re, sys
want = ["FAULT_MAIN_NOC", "FAULT_MEGA_NOC", "FAULT_CENTRAL_NOC"]
try:
    text = open(sys.argv[1]).read()
except OSError as e:
    sys.exit("cannot read the patch: %s" % e)
added = []
lines = text.split("\n")
# The description and Upstream-Status header above the first "--- " is not the diff.
for l in lines[[x.startswith("--- ") for x in lines].index(True):]:
    if l.startswith(("---", "+++", "@@", " ")) or not l:
        continue
    if l[0] != "+":
        sys.exit("the patch removes a line: " + l)
    m = re.match(r"^\+(FAULT_[A-Z0-9_]+) +OWNER, reaction=([a-z_]+)$", l)
    if not m:
        sys.exit("added line is not a fault reaction: " + l)
    if m[2] != "sys_reset":
        sys.exit("%s is on %s, not sys_reset" % (m[1], m[2]))
    added.append(m[1])
if added != want:
    sys.exit("added faults %s, want %s" % (added, want))
print("0004 adds only the three NoC faults on sys_reset")
' "$patch4"
check "0004 only adds FAULT_MAIN_NOC, FAULT_MEGA_NOC and FAULT_CENTRAL_NOC on sys_reset" 0 \
	"0004 adds only the three NoC faults on sys_reset"
run python3 -I -c '
import sys
c = " ".join(l[1:].strip() for l in open(sys.argv[1]) if l.startswith("#"))
sys.exit(0 if "0004" in c else "the lock comment does not name 0004")
' "$ROOT/system-manager/sm.lock"
check "the lock's comment names 0004" 0

lock toolchain_sha256=0000000000000000000000000000000000000000000000000000000000000000
run env SM_OUT="$TMP_ROOT/out2" bash "$sm" "$TMP_ROOT/lock"
check "a toolchain of another digest fails" nonzero "toolchain SHA-256 is $tc_sha"
run env SM_OUT="$TMP_ROOT/out2" SM_SECURE_LOCK="$TMP_ROOT/no-sw.lock" bash "$sm" "$TMP_ROOT/lock"
check "sm-build: a missing secure window lock fails before any build" nonzero "cannot read the secure window lock"
printf 'SM_SECURE_BASE=0x8A000000\n' >"$TMP_ROOT/sw-noend.lock"
run env SM_OUT="$TMP_ROOT/out2" SM_SECURE_LOCK="$TMP_ROOT/sw-noend.lock" bash "$sm" "$TMP_ROOT/lock"
check "sm-build: a secure window lock without SM_SECURE_END fails" nonzero "SM_SECURE_END must be hex"

# The lock's form, offline.
lock
echo "sm_extra=1" >>"$TMP_ROOT/lock"
run bash "$sm" --check "$TMP_ROOT/lock"
check "an unknown key fails" nonzero "unknown key sm_extra"
lock
echo "sm_tag=v2" >>"$TMP_ROOT/lock"
run bash "$sm" --check "$TMP_ROOT/lock"
check "a key set twice fails" nonzero "sm_tag set twice"
lock sm_tag
run bash "$sm" --check "$TMP_ROOT/lock"
check "a missing key fails" nonzero "sm_tag is missing"
lock
echo "sm_tag v1" >>"$TMP_ROOT/lock"
run bash "$sm" --check "$TMP_ROOT/lock"
check "a line not key=value fails" nonzero "not key=value"
lock sm_commit=eec2328
run bash "$sm" --check "$TMP_ROOT/lock"
check "a short commit fails" nonzero "sm_commit must be a full 40-hex commit"
lock sm_monitor_mode=3
run bash "$sm" --check "$TMP_ROOT/lock"
check "a bad monitor mode fails" nonzero "sm_monitor_mode must be 0, 1 or 2"
lock sm_config=other
run bash "$sm" --check "$TMP_ROOT/lock"
check "a config file of another name fails" nonzero "is not other.cfg"
lock sm_repo=http://example.invalid/imx-sm
run bash "$sm" --check "$TMP_ROOT/lock"
check "a plain-http repository fails" nonzero "sm_repo must be an https:// or file:// URL"
run bash "$sm" --check "$TMP_ROOT/no-such.lock"
check "a missing lock fails" nonzero "no lock file"

# The pinned Arm toolchain is glibc-hosted, and the devcontainer image is musl:
# the toolchain stage must add a glibc loader (gcompat), or the real compiler
# cannot start there. The fake compiler above cannot see this; `make
# sm-toolchain-check` runs the real one in the image.
run bash -c "awk '/^FROM base AS toolchain/{t=1;next} /^FROM /{t=0} t' '$ROOT/build/docker/devcontainer/Dockerfile' | grep -E '^RUN apk add .*[[:space:]]gcompat([[:space:]]|\$)'"
check "the toolchain image provides a glibc loader (gcompat)" 0 "gcompat"

# make sm-toolchain-check must hand the image one script, with no shell `$`
# crossing Make twice (the inline find/$g form expanded to an empty check).
run bash -c "make -n -C '$ROOT' sm-toolchain-check 2>&1 | grep -F 'bash -c '"
check "sm-toolchain-check: the image runs scripts/sm-toolchain-check.sh" 0 "bash -c 'scripts/sm-toolchain-check.sh'"
run bash -c "make -n -C '$ROOT' sm-toolchain-check 2>&1 | grep -c -F 'find out/system-manager' || true"
expect "sm-toolchain-check: no inline find passes through Make" [ "$OUT" = 0 ]
mkdir -p "$TMP_ROOT/fakebin" "$TMP_ROOT/smout"
printf '#!/bin/sh\nexit 0\n' >"$TMP_ROOT/fakebin/make"
chmod +x "$TMP_ROOT/fakebin/make"
run env PATH="$TMP_ROOT/fakebin:$PATH" SM_OUT="$TMP_ROOT/smout" "$ROOT/scripts/sm-toolchain-check.sh"
check "sm-toolchain-check.sh: a build with no compiler fails" 1 "no arm-none-eabi-gcc"
expect "sm-toolchain-check.sh is executable" [ -x "$ROOT/scripts/sm-toolchain-check.sh" ]

# The CI job must not bind-mount the checkout (the daemon may not see it): it
# runs the script through in-toolchain-image.sh, which copies the checkout in.
job=$(awk '/^  system-manager-build:/{f=1;next} f&&/^  [a-z][a-z-]*:/{exit} f&&!/^ *#/' "$ROOT/.github/workflows/ci.yml")
expect "ci: system-manager-build job exists" [ -n "$job" ]
expect "ci: system-manager-build runs sm-toolchain-check.sh through in-toolchain-image.sh" \
	grep -Eq 'scripts/in-toolchain-image\.sh .*scripts/sm-toolchain-check\.sh' <<<"$job"
expect "ci: system-manager-build uses IN_IMAGE_NETWORK=bridge" \
	grep -Eq 'IN_IMAGE_NETWORK: bridge' <<<"$job"
# shellcheck disable=SC2016 # expands in the child shell
expect "ci: system-manager-build does not call make sm-toolchain-check" \
	bash -c '! grep -Eq "make +sm-toolchain-check" <<<"$1"' _ "$job"
# shellcheck disable=SC2016 # expands in the child shell
expect "ci: system-manager-build does not call docker-run" \
	bash -c '! grep -Eq "docker-run" <<<"$1"' _ "$job"
# The container's /src is root-owned (only the copied files are the image
# user's), so the job must point SM_OUT under the container's $TMPDIR, and the
# container's shell, not the runner's, must expand it. Behavioural: take the
# arguments the step hands in-toolchain-image.sh, compose them as the wrapper
# does (`sh -c "$guard; $*"`), and run them where sm-toolchain-check.sh is a
# stub that records SM_OUT and fails. The old `sh -c 'SM_OUT=...' script` form
# ran only the assignment, exited 0 and never ran the script.
step_line=$(grep -F 'scripts/in-toolchain-image.sh' <<<"$job")
step_line=${step_line%%$'\n'*}
expect "ci: system-manager-build has one in-toolchain-image.sh call" [ -n "$step_line" ]
wrapper_guard=$(awk '/^guard=/' "$ROOT/scripts/in-toolchain-image.sh")
# shellcheck disable=SC2016 # the literal text of the wrapper
expect "in-toolchain-image.sh composes sh -c \"\$guard; \$*\"" \
	grep -Fq 'sh -c "$guard; $*"' "$ROOT/scripts/in-toolchain-image.sh"
cap="$TMP_ROOT/cap"
croot="$TMP_ROOT/croot"
mkdir -p "$cap/scripts" "$croot/scripts" "$TMP_ROOT/ctmp"
# shellcheck disable=SC2016 # the stub's own text
printf '#!/bin/bash\nprintf "%%s\\0" "$@" >"$ARGS_OUT"\n' >"$cap/scripts/in-toolchain-image.sh"
# shellcheck disable=SC2016 # the stub's own text
printf '#!/bin/sh\necho "stub sm-toolchain-check ran SM_OUT=$SM_OUT"\nexit 1\n' >"$croot/scripts/sm-toolchain-check.sh"
chmod +x "$cap/scripts/in-toolchain-image.sh" "$croot/scripts/sm-toolchain-check.sh"
# shellcheck disable=SC2016 # expands in the child shell
run bash -c 'cd "$1" && ARGS_OUT="$2" TOOLCHAIN_IMAGE=img bash -c "$3"' _ "$cap" "$TMP_ROOT/args" "$step_line"
check "ci: the system-manager-build step line runs" 0 ""
# shellcheck disable=SC2016 # expands in the child shell
run bash -c '
	mapfile -d "" -t a <"$1"
	eval "$2"
	shift_args=("${a[@]:1}")
	cd "$3" && TMPDIR="$4" sh -c "$guard; ${shift_args[*]}"
' _ "$TMP_ROOT/args" "$wrapper_guard" "$croot" "$TMP_ROOT/ctmp"
check "ci: system-manager-build runs sm-toolchain-check.sh and its failure reaches the step" nonzero "stub sm-toolchain-check ran SM_OUT=$TMP_ROOT/ctmp/system-manager"

finish

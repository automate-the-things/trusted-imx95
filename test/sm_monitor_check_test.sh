#!/usr/bin/env bash
# Tests scripts/sm-monitor-check.py: the System Manager debug-monitor check
# (docs/system-manager-config/monitor-check.md). Every map, ELF and image is
# built here at run time; none is committed.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

CHECK="$ROOT/scripts/sm-monitor-check.py"
T=$TMP_ROOT
INFO_LINE='INFO mode-agreement: monitor present (M=2); the product image takes M=0 (docs/plans/379.md Q2); a build with the monitor is a development build'

# mkelf <out> <class 32|64> [symbol...]: an ELF with one .symtab and its
# .strtab, each symbol defined (section 1) as a global function.
mkelf() {
	python3 -I - "$@" <<'EOF'
import struct
import sys

out, cls, syms = sys.argv[1], sys.argv[2], sys.argv[3:]
strtab = b"\0"
ents = [b"\0" * 16]
for s in syms:
    ents.append(struct.pack("<IIIBBH", len(strtab), 0x1FFC1000, 4, 0x12, 0, 1))
    strtab += s.encode() + b"\0"
symtab = b"".join(ents)
str_off = 52
sym_off = str_off + len(strtab)
sym_off += (-sym_off) % 4
shoff = sym_off + len(symtab)
headers = [
    (0,) * 10,
    (0, 2, 0, 0, sym_off, len(symtab), 2, 1, 4, 16),
    (0, 3, 0, 0, str_off, len(strtab), 0, 0, 1, 0),
]
ident = b"\x7fELF" + bytes([1 if cls == "32" else 2, 1, 1]) + b"\0" * 9
body = ident + struct.pack("<HHIIIIIHHHHHH", 2, 40, 1, 0, 0, shoff, 0, 52, 0, 0, 40, 3, 0)
body += strtab
body += b"\0" * (sym_off - len(body))
body += symtab + b"".join(struct.pack("<10I", *h) for h in headers)
with open(out, "wb") as fh:
    fh.write(body)
EOF
}

# mkmap <out> [object...]: a GNU ld map in the shape ld writes with -Map and
# --gc-sections, each named object linked with one non-empty .text section.
# DISCARDED objects appear only under "Discarded input sections" and as LOAD
# lines; DEBUGONLY objects only in the unloaded .debug_info output section.
mkmap() {
	local out=$1 o
	shift
	{
		printf 'Archive member included to satisfy reference by file (symbol)\n\n'
		printf 'Discarded input sections\n\n'
		for o in ${DISCARDED:-}; do
			printf ' .text.%s_fn\n                0x00000000       0x24 ././build/cfg/%s\n' "${o%.o}" "$o"
		done
		printf '\nMemory Configuration\n\nName             Origin             Length             Attributes\n'
		printf 'm_text           0x1ffc0800         0x00059800         xr\n\n'
		printf 'Linker script and memory map\n\n'
		for o in board.o ${DISCARDED:-} "$@"; do printf 'LOAD ././build/cfg/%s\n' "$o"; done
		printf '\n.text           0x1ffc0800     0x2000\n'
		printf ' *(.text*)\n'
		printf ' .text.main     0x1ffc0800       0x40 ././build/cfg/board.o\n'
		printf '                0x1ffc0800                main\n'
		printf ' .text          0x1ffc0840        0x0 ././build/cfg/empty.o\n'
		for o in "$@"; do
			printf ' .text.%s_long_function_name\n                0x1ffc0900       0x1c ././build/cfg/%s\n' "${o%.o}" "$o"
		done
		printf ' *fill*         0x1ffc0a00        0x4 \n'
		printf '\n.debug_info     0x00000000      0x100\n'
		for o in ${DEBUGONLY:-}; do
			printf ' .debug_info    0x00000000       0x80 ././build/cfg/%s\n' "$o"
		done
	} >"$out"
}

mkmap "$T/mon.map" monitor.o monitor_cmds.o monitor_trdc.o wrap_lmm_cpu.o
mkmap "$T/clean.map"
mkmap "$T/obj.map" monitor_cmds.o
mkmap "$T/test.map" wrap_lmm_cpu.o test_dev_sm.o
DISCARDED="monitor.o monitor_cmds.o" DEBUGONLY="monitor.o gcov_dump.o" mkmap "$T/discarded.map"
many=()
for i in $(seq 1 22); do many+=("wrap_obj$i.o"); done
mkmap "$T/many.map" "${many[@]}"
printf 'no map here\n' >"$T/notamap.map"
printf 'Linker script and memory map\n' >"$T/headeronly.map"
printf 'Linker script and memory map\n\nLOAD ././build/cfg/board.o\n\n.text           0x1ffc0800     0x2000\n *(.text*)\n' >"$T/truncated.map"

mkelf "$T/mon.elf" 32 main MONITOR_Cmd MONITOR_Dispatch __wrap_LMM_CpuStart
mkelf "$T/clean.elf" 32 main BRD_SM_Init LMM_Boot
mkelf "$T/sym.elf" 32 main MONITOR_Cmd
mkelf "$T/elf64.elf" 64 main
head -c 60 "$T/mon.elf" >"$T/trunc.elf"

printf 'Hello from SM\0\n*** SM Debug Monitor ***\n\0md.b\0fuse.w\0\n>$ \0' >"$T/mon.bin"
printf 'Hello from SM\0reset\0help\0power.read\0xfuse.w\0' >"$T/clean.bin"
printf 'Hello from SM\0fuse.w\0' >"$T/str.bin"

printf '# fixture\nsm_config=cfg\nsm_monitor_mode=0\n' >"$T/lock0"
printf '# fixture\nsm_config=cfg\nsm_monitor_mode=2\n' >"$T/lock2"
mkdir -p "$T/tree/build/cfg" "$T/empty-tree/build/cfg"
cp "$T/mon.map" "$T/tree/build/cfg/m33_image.map"
cp "$T/mon.elf" "$T/tree/build/cfg/m33_image.elf"
cp "$T/mon.bin" "$T/tree/build/cfg/m33_image.bin"

chk() { python3 "$CHECK" "$@"; }

run chk --mode 2 --map "$T/mon.map" --elf "$T/mon.elf" --bin "$T/mon.bin"
check "mode 2, monitor in all three inputs: PASS with the INFO line" 0 \
	"PASS map-objects: monitor objects linked: monitor.o, monitor_cmds.o, monitor_trdc.o" \
	"INFO map-objects: test objects linked: wrap_lmm_cpu.o" \
	"PASS elf-symbols: monitor symbols defined: MONITOR_Cmd, MONITOR_Dispatch" \
	"PASS image-strings: monitor strings in the image: *** SM Debug Monitor ***, >\$, fuse.w, md.b" \
	"PASS mode-agreement: mode 2 and the monitor is linked (map-objects, elf-symbols, image-strings)" \
	"$INFO_LINE" "SUMMARY sm-monitor: PASS"

run chk --mode 0 --map "$T/clean.map" --elf "$T/clean.elf" --bin "$T/clean.bin"
check "mode 0, clean map, ELF and image: PASS" 0 \
	"PASS map-objects: no monitor, gcov or test code" \
	"PASS elf-symbols: no monitor, gcov or test code" \
	"PASS image-strings: no monitor, gcov or test code" \
	"PASS mode-agreement: mode 0 and no monitor or test code" "SUMMARY sm-monitor: PASS"

run chk --mode 0 --map "$T/obj.map"
check "mode 0, a monitor object in the map: FAIL naming it" 1 \
	"FAIL map-objects: monitor objects linked: monitor_cmds.o (mode 0 carries none)" \
	"FAIL mode-agreement: mode 0 but map-objects show monitor or test code" \
	"SUMMARY sm-monitor: FAIL"

run chk --mode 0 --elf "$T/sym.elf"
check "mode 0, a monitor symbol only: FAIL naming it" 1 \
	"FAIL elf-symbols: monitor symbols defined: MONITOR_Cmd (mode 0 carries none)" \
	"SUMMARY sm-monitor: FAIL"

run chk --mode 0 --bin "$T/str.bin"
check "mode 0, a command string only: FAIL naming it" 1 \
	"FAIL image-strings: monitor strings in the image: fuse.w (mode 0 carries none)" \
	"SUMMARY sm-monitor: FAIL"

run chk --mode 0 --map "$T/test.map"
check "mode 0, test-directory objects: FAIL naming them" 1 \
	"FAIL map-objects: test objects linked: test_dev_sm.o, wrap_lmm_cpu.o (mode 0 carries none)" \
	"SUMMARY sm-monitor: FAIL"

run chk --mode 0 --map "$T/many.map"
check "mode 0, more than 20 objects: 20 named, then a count" 1 \
	"wrap_obj6.o, wrap_obj7.o, and 2 more (mode 0 carries none)"

run chk --mode 2 --map "$T/clean.map" --elf "$T/clean.elf" --bin "$T/clean.bin"
check "mode 2, no monitor evidence: FAIL" 1 \
	"INFO map-objects: no monitor object linked" \
	"FAIL mode-agreement: mode 2 but no input shows the monitor (map-objects, elf-symbols, image-strings)" \
	"SUMMARY sm-monitor: FAIL"

run chk --mode 2 --map "$T/mon.map" --elf "$T/clean.elf"
check "map and ELF disagree: FAIL naming both" 1 \
	"FAIL mode-agreement: the inputs disagree: map-objects finds the monitor (monitor.o, monitor_cmds.o, monitor_trdc.o); elf-symbols finds none" \
	"SUMMARY sm-monitor: FAIL"

run chk --mode 0 --map "$T/discarded.map"
check "objects only discarded, loaded or in debug sections are not counted" 0 \
	"PASS map-objects: no monitor, gcov or test code (1 linked input sections read)" \
	"SUMMARY sm-monitor: PASS"

run chk --lock "$T/lock0" --elf "$T/mon.elf"
check "default mode from a lock with sm_monitor_mode=0" 1 \
	"FAIL elf-symbols: monitor symbols defined: MONITOR_Cmd, MONITOR_Dispatch (mode 0 carries none)"

run chk --lock "$T/lock2" --elf "$T/mon.elf"
check "default mode from a lock with sm_monitor_mode=2" 0 \
	"monitor present (M=2)" "SUMMARY sm-monitor: PASS"

run chk --lock "$T/lock2" --tree "$T/tree"
check "--tree reads the three files under build/<sm_config>" 0 \
	"PASS map-objects: monitor objects linked" "PASS elf-symbols: monitor symbols defined" \
	"PASS image-strings: monitor strings in the image" "$INFO_LINE"

run chk --lock "$T/lock2" --tree "$T/tree" --config other
check "--tree with --config naming no build: exit 2" 2 "no m33_image.map, .elf or .bin under build/other"

run chk --mode 2 --elf "$T/trunc.elf"
check "truncated ELF: exit 2" 2 "truncated ELF"

run chk --mode 2 --elf "$T/elf64.elf"
check "ELF64 file: exit 2" 2 "not ELF32"

run chk --mode 2 --elf "$T/notthere.elf"
check "missing file: exit 2" 2 "notthere.elf"

run chk --mode 2 --map "$T/notamap.map"
check "a map without the memory-map section: exit 2" 2 "not a GNU ld map"

run chk --mode 0 --map "$T/headeronly.map"
check "mode 0, a map with only the memory-map header: exit 2, not PASS" 2 "truncated or empty map"

run chk --mode 0 --map "$T/truncated.map"
check "mode 0, a map cut off before any input section: exit 2, not PASS" 2 "truncated or empty map"

# A zero-byte image holds no strings either way: exit 2, never a PASS.
: >"$T/empty.bin"
mkdir -p "$T/zero-tree/build/cfg"
cp "$T/clean.map" "$T/zero-tree/build/cfg/m33_image.map"
cp "$T/clean.elf" "$T/zero-tree/build/cfg/m33_image.elf"
: >"$T/zero-tree/build/cfg/m33_image.bin"
# no_pass <name>: fails the test if the last output holds a PASS line.
no_pass() {
	if [[ "$OUT" == *"PASS"* ]]; then fail "$1" "$OUT"; else pass "$1"; fi
}
run chk --mode 0 --bin "$T/empty.bin"
check "mode 0, a zero-byte --bin: exit 2" 2 "empty.bin: empty file (0 bytes), not a build output"
no_pass "mode 0, a zero-byte --bin: no PASS line"
run chk --mode 0 --tree "$T/zero-tree" --config cfg
check "mode 0, a zero-byte m33_image.bin under --tree: exit 2" 2 \
	"m33_image.bin: empty file (0 bytes), not a build output"
no_pass "mode 0, a zero-byte m33_image.bin under --tree: no PASS line"

run chk --lock "$T/lock2" --tree "$T/empty-tree"
check "--tree with none of the three files: exit 2" 2 "no m33_image.map, .elf or .bin"

run chk --mode 2 --tree "$T/tree" --elf "$T/mon.elf"
check "--tree with --elf: exit 2" 2 "--tree excludes"

# Build logs of make V=1: the compiler command lines name the defines and objects.
cc='arm-none-eabi-gcc -mcpu=cortex-m33 -mthumb'
printf '%s\n' 'Compiling sm/boot/sm.c' "$cc -DMONITOR_MODE=0 -O3 -c sm/boot/sm.c -o build/cfg/sm.o" \
	"$cc -DMONITOR_MODE=0 -O3 -c sm/lmm/lmm.c -o build/cfg/lmm.o" >"$T/clean.log"
printf '%s\n' "$cc -DMONITOR -DMONITOR_MODE=2 -DTEST_MODE -O3 -c sm/boot/sm.c -o build/cfg/sm.o" \
	"$cc -DMONITOR -DMONITOR_MODE=2 -DTEST_MODE -O3 -c sm/utilities/monitor/monitor.c -o build/cfg/monitor.o" >"$T/mon.log"
printf '%s\n' "$cc -DMONITOR -DMONITOR_MODE=0 -O3 -c sm/boot/sm.c -o build/cfg/sm.o" >"$T/define.log"
printf '%s\n' "$cc -DMONITOR_MODE=0 -O3 -c sm/boot/sm.c -o build/cfg/sm.o" \
	"$cc -DMONITOR_MODE=2 -O3 -c sm/lmm/lmm.c -o build/cfg/lmm.o" \
	"$cc -O3 -c sm/lmm/lmm_cpu.c -o build/cfg/lmm_cpu.o" >"$T/mixed.log"
printf '%s\n' 'Compiling sm/boot/sm.c' 'Linking build/cfg/m33_image.elf ....' >"$T/quiet.log"

run chk --mode 0 --log "$T/clean.log"
check "mode 0, a clean build log: PASS" 0 \
	"PASS compile-lines: no monitor, gcov or test code (2 compiler command lines read)" \
	"PASS compile-mode: every one of 2 compiler command lines has -DMONITOR_MODE=0" \
	"SUMMARY sm-monitor: PASS"
run chk --mode 0 --log "$T/define.log"
check "mode 0, a log compiling with -DMONITOR: FAIL naming it" 1 \
	"FAIL compile-lines: monitor defines or objects compiled: -DMONITOR (mode 0 carries none)" \
	"SUMMARY sm-monitor: FAIL"
run chk --mode 0 --log "$T/mon.log"
check "mode 0, a log compiling the monitor object: FAIL" 1 \
	"FAIL compile-lines: monitor defines or objects compiled:" "monitor.o" \
	"FAIL compile-mode: mode 0 but compiler command lines differ: 2 with -DMONITOR_MODE=2"
run chk --mode 0 --log "$T/mixed.log"
check "compile lines at mixed modes: FAIL compile-mode counting each" 1 \
	"FAIL compile-mode: mode 0 but compiler command lines differ: 1 with -DMONITOR_MODE=2; 1 with no -DMONITOR_MODE"
run chk --mode 1 --log "$T/mon.log"
check "mode 1 and mode 2 link alike; the compile lines tell them apart" 1 \
	"FAIL compile-mode: mode 1 but compiler command lines differ: 2 with -DMONITOR_MODE=2"
run chk --mode 0 --log "$T/quiet.log"
check "a log without compiler command lines (no V=1): exit 2, not PASS" 2 "not a make V=1 build log"
run chk --lock "$T/lock2" --tree "$T/tree" --log "$T/mon.log"
check "--tree with --log reads all four" 0 \
	"PASS map-objects: monitor objects linked" "PASS compile-lines:" \
	"PASS compile-mode: every one of 2 compiler command lines has -DMONITOR_MODE=2" "SUMMARY sm-monitor: PASS"
run chk --mode 0 --map "$T/clean.map"
check "without --log the compile-line check is skipped and said so" 0 \
	"INFO compile-lines: no build log given (--log), its check skipped"
run chk --mode 0 --log "$T/notthere.log"
check "missing log: exit 2" 2 "notthere.log"

# A compile line that shlex cannot split must not escape both log checks.
printf '%s\n' "$cc -DMONITOR_MODE=0 -O3 -c sm/boot/sm.c -o build/cfg/sm.o" \
	"$cc -DMONITOR -DMONITOR_MODE=0 '-DNAME=\"x -c sm/lmm/lmm.c -o build/cfg/lmm.o" >"$T/unparsable.log"
run chk --mode 0 --log "$T/unparsable.log"
check "a compile line that does not parse (unbalanced quote): exit 2 naming the line" 2 \
	"unparsable.log: line 2: compiler command line does not parse"
no_pass "a compile line that does not parse: no PASS"
# The same with -c or -o after a tab or at a line edge: still a compile line.
tab=$'\t'
unparsable_cases=(
	"tab|$cc -DMONITOR -DMONITOR_MODE=0 '-DNAME=\\\"x${tab}-c sm/lmm/lmm.c${tab}-o build/cfg/lmm.o"
	"o-first|-o build/cfg/lmm.o $cc -DMONITOR -DMONITOR_MODE=0 '-DNAME=\\\"x -c sm/lmm/lmm.c"
	"c-last|$cc -DMONITOR -DMONITOR_MODE=0 '-DNAME=\\\"x -o build/cfg/lmm.o sm/lmm/lmm.c -c"
)
for case in "${unparsable_cases[@]}"; do
	name=${case%%|*}
	printf '%s\n' "$cc -DMONITOR_MODE=0 -O3 -c sm/boot/sm.c -o build/cfg/sm.o" \
		"${case#*|}" >"$T/unparsable-$name.log"
	run chk --mode 0 --log "$T/unparsable-$name.log"
	check "a compile line that does not parse ($name): exit 2 naming the line" 2 \
		"unparsable-$name.log: line 2: compiler command line does not parse"
	no_pass "a compile line that does not parse ($name): no PASS"
done
# The separate-word define form (-D NAME) counts as -DNAME does.
printf '%s\n' "$cc -D MONITOR -DMONITOR_MODE=0 -O3 -c sm/boot/sm.c -o build/cfg/sm.o" >"$T/define-split.log"
run chk --mode 0 --log "$T/define-split.log"
check "mode 0, a log compiling with -D MONITOR (two words): FAIL naming it" 1 \
	"FAIL compile-lines: monitor defines or objects compiled: -DMONITOR (mode 0 carries none)" \
	"SUMMARY sm-monitor: FAIL"
printf '%s\n' "$cc -D MONITOR_MODE=2 -O3 -c sm/boot/sm.c -o build/cfg/sm.o" >"$T/mode-split2.log"
run chk --lock "$T/lock0" --log "$T/mode-split2.log"
check "mode-0 lock, a log with -D MONITOR_MODE=2 (two words): FAIL compile-mode" 1 \
	"FAIL compile-mode: mode 0 but compiler command lines differ: 1 with -DMONITOR_MODE=2" \
	"SUMMARY sm-monitor: FAIL"
printf '%s\n' "$cc -D MONITOR_MODE=0 -O3 -c sm/boot/sm.c -o build/cfg/sm.o" >"$T/mode-split0.log"
run chk --lock "$T/lock0" --log "$T/mode-split0.log"
check "mode-0 lock, a log with -D MONITOR_MODE=0 (two words): PASS" 0 \
	"PASS compile-mode: every one of 1 compiler command lines has -DMONITOR_MODE=0" \
	"SUMMARY sm-monitor: PASS"

run chk --mode 2
check "no input: exit 2" 2 "give --tree DIR"

run chk --mode 2 --frobnicate --elf "$T/mon.elf"
check "unknown option: exit 2" 2 "unrecognized arguments: --frobnicate"

run chk --mode 3 --elf "$T/mon.elf"
check "mode outside 0..2: exit 2" 2 "invalid choice"

run chk --help
check "--help exits 0" 0 "--tree DIR" "--mode {0,1,2}"

finish

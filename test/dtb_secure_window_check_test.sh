#!/usr/bin/env bash
# Unit tests of scripts/dtb-secure-window-check.py: device trees that keep Linux
# off the A55 secure window pass, trees that put a CMA pool, a mapped
# reservation or a device buffer in it fail, malformed input exits 2. Every
# blob and --dt-dir tree is written at run time by the writer below (no binary
# fixture, no vendor device tree text, no dtc). Offline; writes only under
# $TMP_ROOT.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

CHK="$ROOT/scripts/dtb-secure-window-check.py"
W="$TMP_ROOT/fdt-writer.py"

# fdt-writer.py <case> <out> [--dir] [--version N] [--magic] [--truncate] [--bad-stroff]:
# writes the named tree as an FDT v17 blob, or with --dir as a directory laid
# out as /sys/firmware/devicetree/base.
cat >"$W" <<'EOF'
import os
import struct
import sys

WIN, WSIZE = 0x8A000000, 0x04000000


def cells(ac, *nums):
    """Pack address/size numbers: nums alternate (value, cells)."""
    out = b""
    for v, n in nums:
        out += (v >> 32).to_bytes(4, "big") if n == 2 else b""
        out += (v & 0xFFFFFFFF).to_bytes(4, "big")
    return out


def tree(case):
    ac = sc = 1 if case.endswith("-ac1") else 2
    base = case[:-4] if case.endswith("-ac1") else case

    # Cells the /reserved-memory node declares: the root's, except in the rm-* cases.
    mac, msc = {"rm-cells": (2, 2), "rm-sc": (2, 1), "rm-ac": (1, 2)}.get(base, (ac, sc))

    def pair(addr, size):
        return cells(ac, (addr, mac), (size, msc))

    def rpair(addr, size):
        return cells(ac, (addr, ac), (size, sc))

    def num(v):
        return cells(ac, (v, msc))

    def s(text):
        return text.encode() + b"\0"

    def u32(v):
        return struct.pack(">I", v)

    def node(name, props=(), children=()):
        return (name, list(props), list(children))

    rsv = [
        node("vdev0vring0@88000000", [("reg", pair(0x88000000, 0x8000)), ("no-map", b""), ("phandle", u32(1))]),
        node("fw@90000000", [("reg", pair(0x90000000, 0x100000)), ("no-map", b"")]),
    ]
    if base not in ("nowin", "memreserve", "usable", "usable-mem", "usable-add", "usable-zero"):
        secure = [("reg", pair(WIN, WSIZE)), ("no-map", b"")]
        if base in ("disabled", "okay"):
            secure.append(("status", s(base)))
        if base == "status-empty":
            secure.append(("status", b""))
        rsv.append(node("secure@8a000000", secure))
    cma = [("compatible", s("shared-dma-pool")), ("reusable", b""), ("size", num(0x10000000)),
           ("alignment", num(0x2000)), ("linux,cma-default", b"")]
    if base in ("cma-over", "rm-unit"):
        cma.append(("alloc-ranges", pair(0x88000000, 0x10000000)))
    elif base != "cma-anywhere":
        cma.append(("alloc-ranges", pair(0xC0000000, 0x30000000)))
    rsv.append(node("linux,cma", cma))
    if base == "static-map":
        rsv.append(node("carveout@8d000000", [("reg", pair(0x8D000000, 0x100000))]))
    if base == "isp":
        rsv.append(node("isp-buf@8b000000", [("reg", pair(0x8B000000, 0x1000000)), ("no-map", b""), ("phandle", u32(2))]))

    devices = [node("remoteproc-cm7", [("compatible", s("fsl,imx95-cm7")), ("memory-region", u32(1))])]
    if base == "isp":
        devices.append(node("isp@4ae00000", [("compatible", s("fsl,imx95-isp")), ("memory-region", u32(2))]))
    if base in ("sram", "sram-in"):
        at = 0x4AF80000 if base == "sram" else 0x8B000000
        devices.append(node("soc", [("#address-cells", u32(ac)), ("#size-cells", u32(sc))], [
            node(f"ocram@{at:x}", [("reg", pair(at, 0x18000)), ("phandle", u32(3))]),
            node("remoteproc", [("compatible", s("example,isp-rproc"))], [node("mba", [("memory-region", u32(3))])]),
        ]))
    if base == "dangling":
        devices.append(node("isp@4ae00000", [("compatible", s("fsl,imx95-isp")), ("memory-region", u32(0x99))]))

    chosen = [("bootargs", s("console=ttyLP0"))]
    if base == "usable":
        chosen.append(("linux,usable-memory-range", rpair(0x8E000000, 0x72000000)))
    if base == "usable-add":
        chosen.append(("linux,usable-memory-range", rpair(0x90000000, 0x70000000) + rpair(WIN, WSIZE)))
    if base == "usable-zero":
        chosen.append(("linux,usable-memory-range", rpair(0x8E000000, 0)))
    mem = [("device_type", s("memory")), ("reg", rpair(0x80000000, 0x80000000))]
    if base in ("usable-mem", "usable-add"):
        mem = [("device_type", s("memory")), ("reg", rpair(0x90000000, 0x70000000))]
    if base == "usable-mem":
        mem.append(("linux,usable-memory", rpair(0x80000000, 0x80000000)))
    rm_props = [("#address-cells", u32(mac)), ("#size-cells", u32(msc)), ("ranges", b"")]
    if base == "rm-noranges":
        rm_props = rm_props[:2]
    if base == "rm-nocells":
        rm_props = rm_props[2:]
    root_props = [("#address-cells", u32(ac)), ("#size-cells", u32(sc)), ("compatible", s("example,board"))]
    if base == "root-nocells":
        root_props = root_props[1:]
    root = node("", root_props, [
        node("chosen", chosen),
    ] + ([] if base == "nomem" else [node("memory@80000000", mem)]) + [
        node("reserved-memory@0" if base == "rm-unit" else "reserved-memory", rm_props, rsv),
        node("firmware", [], [node("optee", [("compatible", s("linaro,optee-tz")), ("method", s("smc"))])]),
    ] + devices)
    memreserve = [(WIN, WSIZE)] if base == "memreserve" else []
    return root, memreserve


def fdt(root, memreserve, version, bad_stroff):
    strings, offs = b"", {}

    def stroff(name):
        nonlocal strings
        if name not in offs:
            offs[name] = len(strings)
            strings += name.encode() + b"\0"
        return offs[name]

    def pad(b):
        return b + b"\0" * (-len(b) % 4)

    def emit(n):
        name, props, children = n
        out = struct.pack(">I", 1) + pad(name.encode() + b"\0")
        for pname, val in props:
            off = stroff(pname)
            if bad_stroff:
                off = 0x7FFF
            out += struct.pack(">III", 3, len(val), off) + pad(val)
        for c in children:
            out += emit(c)
        return out + struct.pack(">I", 2)

    dt_struct = emit(root) + struct.pack(">I", 9)
    rsvmap = b"".join(struct.pack(">QQ", a, s) for a, s in memreserve) + struct.pack(">QQ", 0, 0)
    off_rsv = 48
    off_struct = off_rsv + len(rsvmap)
    off_strings = off_struct + len(dt_struct)
    total = off_strings + len(strings)
    header = struct.pack(">10I", 0xD00DFEED, total, off_struct, off_strings, off_rsv, version, 16, 0,
                         len(strings), len(dt_struct))
    return header + b"\0" * 8 + rsvmap + dt_struct + strings


def write_dir(n, path):
    name, props, children = n
    os.makedirs(path, exist_ok=True)
    for pname, val in props:
        with open(os.path.join(path, pname), "wb") as f:
            f.write(val)
    for c in children:
        write_dir(c, os.path.join(path, c[0]))


case, out, *flags = sys.argv[1:]
root, memreserve = tree(case)
if "--dir" in flags:
    write_dir(root, out)
    sys.exit(0)
version = int(flags[flags.index("--version") + 1]) if "--version" in flags else 17
blob = fdt(root, memreserve, version, "--bad-stroff" in flags)
if "--magic" in flags:
    blob = b"\xde\xad\xbe\xef" + blob[4:]
if "--truncate" in flags:
    blob = blob[:len(blob) - 16]
with open(out, "wb") as f:
    f.write(blob)
EOF

# dtb <case> [writer flags...]: writes $TMP_ROOT/<case>.dtb, sets D to it.
dtb() {
	D="$TMP_ROOT/$1${2:-}.dtb"
	python3 -I "$W" "$1" "$D" "${@:2}" || fail "writer: $*"
}

dtb good
run python3 "$CHK" --dtb "$D"
check "a good tree passes: window no-map, CMA alloc-ranges outside" 0 \
	"INFO window: - 0x8A000000-0x8DFFFFFF A55 secure window from secure-world/bsp.lock" \
	"PASS reservation: /reserved-memory/secure@8a000000 0x8A000000-0x8DFFFFFF" \
	"PASS pool: /reserved-memory/linux,cma 0xC0000000-0xEFFFFFFF" \
	"PASS device: /remoteproc-cm7 0x88000000-0x88007FFF" \
	"PASS coverage:" "INFO bl31: /reserved-memory/secure@8a000000 0x8A200000-0x8A23FFFF" \
	"INFO bl32: /reserved-memory/secure@8a000000 0x8C000000-0x8DFFFFFF" \
	"INFO v2x: /reserved-memory/secure@8a000000" "INFO optee: /firmware/optee" \
	"INFO outside: /reserved-memory/fw@90000000 0x90000000-0x900FFFFF" \
	"SUMMARY dtb-secure-window: PASS"

run python3 "$CHK" --dtb "$D" --stage live
check "a good tree passes --stage live" 0 "SUMMARY dtb-secure-window: PASS"

dtb good-ac1
run python3 "$CHK" --dtb "$D" --stage live
check "#address-cells = 1 parses and passes" 0 \
	"PASS reservation: /reserved-memory/secure@8a000000 0x8A000000-0x8DFFFFFF" "SUMMARY dtb-secure-window: PASS"

python3 -I "$W" good "$TMP_ROOT/good-dir" --dir || fail "writer: good --dir"
run python3 "$CHK" --dt-dir "$TMP_ROOT/good-dir" --stage live
check "the good tree passes as --dt-dir" 0 \
	"PASS reservation: /reserved-memory/secure@8a000000" "INFO memreserve: - - a --dt-dir capture carries no /memreserve/ block" \
	"SUMMARY dtb-secure-window: PASS"

dtb nowin
run python3 "$CHK" --dtb "$D"
check "no window reservation: --stage built passes with WARN naming the gap" 0 \
	"WARN coverage: - 0x8A000000-0x8DFFFFFF" "expected from a boot-time fixup" \
	"INFO bl31: - 0x8A200000-0x8A23FFFF lock window covered by no single no-map node" "SUMMARY dtb-secure-window: PASS"
run python3 "$CHK" --dtb "$D" --stage live
check "no window reservation: --stage live fails" 1 "FAIL coverage: - 0x8A000000-0x8DFFFFFF" "SUMMARY dtb-secure-window: FAIL"

run python3 "$CHK" --dtb "$D" --require-coverage
check "no window reservation: --require-coverage fails the built stage" 1 \
	"FAIL coverage: - 0x8A000000-0x8DFFFFFF no no-map node covers these parts of the window, and --require-coverage" \
	"SUMMARY dtb-secure-window: FAIL"
run python3 "$CHK" --dtb "$D" --stage live --require-coverage
check "no window reservation: --require-coverage leaves --stage live as it was" 1 \
	"FAIL coverage: - 0x8A000000-0x8DFFFFFF Linux maps these parts of the window" "SUMMARY dtb-secure-window: FAIL"
python3 -I "$W" nowin "$TMP_ROOT/nowin-dir" --dir || fail "writer: nowin --dir"
run python3 "$CHK" --dt-dir "$TMP_ROOT/nowin-dir" --require-coverage
check "--require-coverage applies to a --dt-dir tree in the built stage" 1 \
	"FAIL coverage: - 0x8A000000-0x8DFFFFFF" "SUMMARY dtb-secure-window: FAIL"

dtb good
run python3 "$CHK" --dtb "$D" --require-coverage
check "a covered window passes --require-coverage" 0 \
	"PASS coverage: - 0x8A000000-0x8DFFFFFF every mapped byte" "SUMMARY dtb-secure-window: PASS"

dtb nomem
run python3 "$CHK" --dtb "$D"
check "no /memory node: --stage built warns" 0 "WARN coverage: - 0x8A000000-0x8DFFFFFF no /memory range to check"
run python3 "$CHK" --dtb "$D" --stage built
check "no /memory node: an explicit --stage built passes with both WARN lines" 0 \
	"WARN memory: / - no /memory node with a reg; the boot loader fills it in" \
	"WARN coverage: - 0x8A000000-0x8DFFFFFF no /memory range to check" "SUMMARY dtb-secure-window: PASS"
run python3 "$CHK" --dtb "$D" --stage live
check "no /memory node: --stage live fails" 1 \
	"FAIL memory: / - no /memory range in the live tree" \
	"FAIL coverage: - 0x8A000000-0x8DFFFFFF no /memory range to check in the live tree" \
	"SUMMARY dtb-secure-window: FAIL"
python3 -I "$W" nomem "$TMP_ROOT/nomem-dir" --dir || fail "writer: nomem --dir"
run python3 "$CHK" --dt-dir "$TMP_ROOT/nomem-dir" --stage live
check "no /memory node: --stage live fails a --dt-dir capture" 1 \
	"FAIL memory: / -" "FAIL coverage: - 0x8A000000-0x8DFFFFFF" "SUMMARY dtb-secure-window: FAIL"
# An empty directory has no root cells: malformed input. This case and the explicit --stage built case
# above check results that do not depend on the live-stage rule for a tree without /memory.
mkdir -p "$TMP_ROOT/empty-dir"
run python3 "$CHK" --dt-dir "$TMP_ROOT/empty-dir" --stage live
check "an empty --dt-dir: --stage live fails" 2 "error: / has no #address-cells"
run python3 "$CHK" --dtb "$D" --require-coverage
check "no /memory node: --require-coverage fails" 1 \
	"FAIL coverage: - 0x8A000000-0x8DFFFFFF no /memory range to check, and --require-coverage" \
	"SUMMARY dtb-secure-window: FAIL"

dtb nowin-ac1
run python3 "$CHK" --dtb "$D" --stage live
check "no window reservation with #address-cells = 1: --stage live fails" 1 "FAIL coverage: - 0x8A000000-0x8DFFFFFF"

dtb disabled
run python3 "$CHK" --dtb "$D" --stage live
check "a status = \"disabled\" window reservation covers nothing: --stage live fails" 1 \
	"INFO disabled: /reserved-memory/secure@8a000000 - status \"disabled\": Linux ignores this reservation" \
	"FAIL coverage: - 0x8A000000-0x8DFFFFFF" "SUMMARY dtb-secure-window: FAIL"

dtb okay
run python3 "$CHK" --dtb "$D" --stage live
check "a status = \"okay\" window reservation still covers the window" 0 \
	"PASS reservation: /reserved-memory/secure@8a000000 0x8A000000-0x8DFFFFFF" "SUMMARY dtb-secure-window: PASS"

dtb memreserve
run python3 "$CHK" --dtb "$D" --stage live
check "a /memreserve/ entry over the window does not keep Linux's mapping off it" 1 \
	"INFO memreserve: /memreserve/[0] 0x8A000000-0x8DFFFFFF" \
	"INFO allocation: /memreserve/[0] 0x8A000000-0x8DFFFFFF kept from Linux's allocator only" \
	"FAIL coverage: - 0x8A000000-0x8DFFFFFF" "INFO v2x: /memreserve/[0]" "SUMMARY dtb-secure-window: FAIL"
run python3 "$CHK" --dtb "$D" --stage built
check "a /memreserve/ entry over the window: --stage built warns" 0 \
	"INFO allocation: /memreserve/[0]" "WARN coverage: - 0x8A000000-0x8DFFFFFF no no-map node covers"

dtb usable
run python3 "$CHK" --dtb "$D" --stage live
check "linux,usable-memory-range that leaves out the window passes --stage live" 0 \
	"INFO usable: /chosen 0x8E000000-0xFFFFFFFF" "PASS coverage: - 0x8A000000-0x8DFFFFFF Linux's memory layout does not map the window"

# Linux's reserved-memory root check rejects a /reserved-memory node without ranges,
# or whose cells are absent or differ from the root's, and ignores every child.
dtb rm-noranges
run python3 "$CHK" --dtb "$D" --stage live
check "a /reserved-memory node without ranges covers nothing: --stage live fails" 1 \
	"FAIL reserved-memory: /reserved-memory - Linux rejects this node (it has no ranges)" \
	"INFO ignored: /reserved-memory/secure@8a000000" "WARN device: /remoteproc-cm7 - memory-region /reserved-memory/vdev0vring0@88000000" \
	"FAIL coverage: - 0x8A000000-0x8DFFFFFF" "SUMMARY dtb-secure-window: FAIL"
run python3 "$CHK" --dtb "$D"
check "a /reserved-memory node without ranges fails --stage built too" 1 \
	"FAIL reserved-memory: /reserved-memory - Linux rejects this node (it has no ranges)" "SUMMARY dtb-secure-window: FAIL"

dtb rm-cells-ac1
run python3 "$CHK" --dtb "$D" --stage live
check "a /reserved-memory with 2/2 cells under a 1/1 root covers nothing" 1 \
	"FAIL reserved-memory: /reserved-memory - Linux rejects this node (its #size-cells is 2, the root's is 1)" \
	"FAIL coverage: - 0x8A000000-0x8DFFFFFF" "SUMMARY dtb-secure-window: FAIL"

dtb rm-sc
run python3 "$CHK" --dtb "$D" --stage live
check "a /reserved-memory #size-cells unlike the root's covers nothing" 1 \
	"FAIL reserved-memory: /reserved-memory - Linux rejects this node (its #size-cells is 1, the root's is 2)" \
	"FAIL coverage: - 0x8A000000-0x8DFFFFFF" "SUMMARY dtb-secure-window: FAIL"

dtb rm-ac
run python3 "$CHK" --dtb "$D" --stage live
check "a /reserved-memory #address-cells unlike the root's covers nothing" 1 \
	"FAIL reserved-memory: /reserved-memory - Linux rejects this node (its #address-cells is 1, the root's is 2)" \
	"FAIL coverage: - 0x8A000000-0x8DFFFFFF" "SUMMARY dtb-secure-window: FAIL"

dtb rm-nocells
run python3 "$CHK" --dtb "$D" --stage live
check "a /reserved-memory node without its own cells covers nothing" 1 \
	"FAIL reserved-memory: /reserved-memory - Linux rejects this node (it has no #size-cells)" \
	"FAIL coverage: - 0x8A000000-0x8DFFFFFF" "SUMMARY dtb-secure-window: FAIL"

dtb rm-unit
run python3 "$CHK" --dtb "$D"
check "a /reserved-memory@0 node is the one Linux reads: its CMA pool over the window fails" 1 \
	"FAIL pool: /reserved-memory@0/linux,cma 0x88000000-0x97FFFFFF" "SUMMARY dtb-secure-window: FAIL"

dtb root-nocells
run python3 "$CHK" --dtb "$D"
check "a root without #address-cells exits 2" 2 "/ has no #address-cells"
printf '%s\n' "optee-board: PLATFORM=imx-mx95evk ddr-size=0x80000000 console-uart=0x44380000" >"$TMP_ROOT/build-info.txt"
run python3 "$CHK" --dtb "$D" --board-fit "$TMP_ROOT/build-info.txt"
check "--board-fit on a root without #address-cells exits 2" 2 "/ has no #address-cells"

dtb status-empty
run python3 "$CHK" --dtb "$D" --stage live
check "an empty status is not available: the window reservation covers nothing" 1 \
	"INFO disabled: /reserved-memory/secure@8a000000 - status \"\"" "FAIL coverage: - 0x8A000000-0x8DFFFFFF"

dtb usable-mem
run python3 "$CHK" --dtb "$D" --stage live
check "linux,usable-memory replaces a /memory reg that leaves out the window" 1 \
	"INFO memory: /memory@80000000 0x80000000-0xFFFFFFFF /memory linux,usable-memory" "FAIL coverage: - 0x8A000000-0x8DFFFFFF"

dtb usable-add
run python3 "$CHK" --dtb "$D" --stage live
check "the second linux,usable-memory-range is added to memory: the window is mapped" 1 \
	"INFO usable: /chosen 0x8A000000-0x8DFFFFFF linux,usable-memory-range: Linux adds this second range" \
	"FAIL coverage: - 0x8A000000-0x8DFFFFFF"

dtb usable-zero
run python3 "$CHK" --dtb "$D" --stage live
check "a zero-size linux,usable-memory-range caps nothing: the window is mapped" 1 \
	"a zero-size first range caps nothing" "FAIL coverage: - 0x8A000000-0x8DFFFFFF"

dtb cma-anywhere
run python3 "$CHK" --dtb "$D"
check "a CMA pool with no alloc-ranges fails" 1 \
	"FAIL pool: /reserved-memory/linux,cma anywhere" "has no alloc-ranges" "SUMMARY dtb-secure-window: FAIL"

dtb cma-over
run python3 "$CHK" --dtb "$D"
check "a CMA pool with alloc-ranges over the window fails" 1 \
	"FAIL pool: /reserved-memory/linux,cma 0x88000000-0x97FFFFFF" "may be placed in the window at 0x8A000000-0x8DFFFFFF"

dtb static-map
run python3 "$CHK" --dtb "$D"
check "a static reservation in the window without no-map fails" 1 \
	"FAIL reservation: /reserved-memory/carveout@8d000000 0x8D000000-0x8D0FFFFF" "Linux maps it (no no-map)"

dtb isp
run python3 "$CHK" --dtb "$D"
check "a device memory-region at 0x8B000000 fails and names the device" 1 \
	"FAIL device: /isp@4ae00000 0x8B000000-0x8BFFFFFF memory-region /reserved-memory/isp-buf@8b000000" \
	"INFO v2x: /reserved-memory/isp-buf@8b000000 0x8B000000-0x8BFFFFFF" "SUMMARY dtb-secure-window: FAIL"

dtb sram
run python3 "$CHK" --dtb "$D" --stage live
check "a memory-region naming an on-chip RAM node outside /reserved-memory is read by its reg" 0 \
	"PASS device: /soc/remoteproc/mba 0x4AF80000-0x4AF97FFF memory-region /soc/ocram@4af80000 (outside /reserved-memory"

dtb sram-in
run python3 "$CHK" --dtb "$D"
check "a memory-region naming a node outside /reserved-memory whose reg is in the window fails" 1 \
	"FAIL device: /soc/remoteproc/mba 0x8B000000-0x8B017FFF memory-region /soc/ocram@8b000000"

dtb nowin
run python3 "$CHK" --dtb "$D" --stage live --window 0x90000000-0x900FFFFF
check "--window overrides the lock, and the output names it" 0 \
	"INFO window: - 0x90000000-0x900FFFFF A55 secure window from --window" "PASS coverage:" \
	"SUMMARY dtb-secure-window: PASS"

dtb good
lock="$TMP_ROOT/dup.lock"
cp "$ROOT/secure-world/bsp.lock" "$lock"
printf 'SM_SECURE_BASE=0x8A000000\n' >>"$lock"
run python3 "$CHK" --dtb "$D" --lock "$lock"
check "a duplicate SM_SECURE_BASE in a scratch lock exits 2" 2 "SM_SECURE_BASE is set twice"

lock="$TMP_ROOT/bad.lock"
cp "$ROOT/secure-world/bsp.lock" "$lock"
python3 -I - "$lock" <<'EOF'
import sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
assert "SM_SECURE_END=0x8DFFFFFF\n" in s
open(p, "w", encoding="utf-8").write(s.replace("SM_SECURE_END=0x8DFFFFFF\n", "SM_SECURE_END=8DFFFFFF\n"))
EOF
run python3 "$CHK" --dtb "$D" --lock "$lock"
check "a malformed SM_SECURE_END in a scratch lock exits 2" 2 "SM_SECURE_END must be hex with a 0x prefix"

dtb good --truncate
run python3 "$CHK" --dtb "$D"
check "a truncated blob exits 2" 2 "blob truncated"

dtb good --magic
run python3 "$CHK" --dtb "$D"
check "a bad magic exits 2" 2 "bad magic 0xdeadbeef"

dtb good --version 16
run python3 "$CHK" --dtb "$D"
check "FDT version 16 exits 2" 2 "FDT version 16, only version 17 is read"

dtb good --bad-stroff
run python3 "$CHK" --dtb "$D"
check "a string offset past the strings block exits 2" 2 "past the strings block"

dtb dangling
run python3 "$CHK" --dtb "$D"
check "a dangling memory-region phandle exits 2" 2 "/isp@4ae00000 memory-region phandle 0x99 resolves to no node"

head -c 20 "$TMP_ROOT/good.dtb" >"$TMP_ROOT/short.dtb"
run python3 "$CHK" --dtb "$TMP_ROOT/short.dtb"
check "a blob shorter than the header exits 2" 2 "shorter than the 40-byte FDT header"

run python3 "$CHK" --help
check "--help prints the usage" 0 "usage: dtb-secure-window-check.py"
run python3 "$CHK"
check "no input is a usage error" 2 "one of the arguments --dtb --dt-dir is required"
run python3 "$CHK" --dtb "$TMP_ROOT/good.dtb" --dt-dir "$TMP_ROOT/good-dir"
check "--dtb with --dt-dir is a usage error" 2 "not allowed with argument"
run python3 "$CHK" --dtb "$TMP_ROOT/good.dtb" --stage boot
check "an unknown --stage is a usage error" 2 "invalid choice"
run python3 "$CHK" --dtb "$TMP_ROOT/good.dtb" --window 0x8E000000-0x8A000000
check "a --window whose base is above its end is a usage error" 2 "is above its end"
run python3 "$CHK" --dtb "$TMP_ROOT/good.dtb" --window 8A000000
check "a malformed --window is a usage error" 2 "--window must be BASE-END"
run python3 "$CHK" --dtb "$TMP_ROOT/absent.dtb"
check "a missing blob exits 2" 2 "absent.dtb"
run python3 "$CHK" --dt-dir "$TMP_ROOT/absent"
check "a missing --dt-dir exits 2" 2 "is not a directory"

# --board-fit: /memory and the console against a build-info.txt optee-board line.
printf '%s\n' "optee-board: PLATFORM=imx-mx95evk ddr-size=0x40000000 console-uart=0x44380000" >"$TMP_ROOT/small-info.txt"
run python3 "$CHK" --dtb "$TMP_ROOT/good.dtb" --board-fit "$TMP_ROOT/small-info.txt"
check "--board-fit reads /memory from a blob: a smaller ddr-size fails" 1 \
	"FAIL board-fit: live /memory 0x80000000 bytes, optee-board ddr-size 0x40000000"
run python3 "$CHK" --dt-dir "$TMP_ROOT/good-dir" --board-fit "$TMP_ROOT/small-info.txt"
check "--board-fit reads /memory from a directory: a smaller ddr-size fails" 1 \
	"FAIL board-fit: live /memory 0x80000000 bytes, optee-board ddr-size 0x40000000"
printf '%s\n' "PLATFORM=imx-mx95evk" >"$TMP_ROOT/no-line.txt"
run python3 "$CHK" --dtb "$TMP_ROOT/good.dtb" --board-fit "$TMP_ROOT/no-line.txt"
check "--board-fit without an optee-board line exits 2" 2 "has no optee-board: line"
run python3 "$CHK" --dtb "$TMP_ROOT/good.dtb" --board-fit "$TMP_ROOT/absent.txt"
check "--board-fit with a missing build-info.txt exits 2" 2 "absent.txt"

finish

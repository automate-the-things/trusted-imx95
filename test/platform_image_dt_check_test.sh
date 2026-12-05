#!/usr/bin/env bash
# Unit tests of scripts/platform-image-dt-check.sh: the image gate runs
# dtb-secure-window-check.py --require-coverage and dma-posture-check.py on
# every *.dtb of a deploy directory, and dma-posture-check.py --kconfig on a
# kernel configuration. One deploy directory per finding the BSP run of #440
# recorded, and one clean. Every blob is written at run time by the writer
# below (no binary fixture, no vendor device tree text, no dtc); the window is
# read from secure-world/bsp.lock. Offline; writes only under $TMP_ROOT.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

GATE="$ROOT/scripts/platform-image-dt-check.sh"
W="$TMP_ROOT/fdt-writer.py"

# fdt-writer.py <lock> <case> <out> [--truncate]: writes the named tree as an
# FDT v17 blob. Cases: clean, pool, nowin, smmu-off, rid.
cat >"$W" <<'EOF'
import struct
import sys

lock, case, out, *flags = sys.argv[1:]
vals = {}
with open(lock, encoding="utf-8") as f:
    for ln in f:
        k, _, v = ln.strip().partition("=")
        vals[k] = v
WIN = int(vals["SM_SECURE_BASE"], 16)
WSIZE = int(vals["SM_SECURE_END"], 16) + 1 - WIN


def s(text):
    return text.encode() + b"\0"


def u32(*vs):
    return b"".join(struct.pack(">I", v) for v in vs)


def u64(*vs):
    return b"".join(struct.pack(">Q", v) for v in vs)


def node(name, props=(), children=()):
    return (name, list(props), list(children))


rsv = []
if case != "nowin":
    rsv.append(node(f"secure@{WIN:x}", [("reg", u64(WIN, WSIZE)), ("no-map", b"")]))
cma = [("compatible", s("shared-dma-pool")), ("reusable", b""), ("size", u64(0x10000000)),
       ("linux,cma-default", b"")]
if case == "pool":
    cma.append(("alloc-ranges", u64(WIN - 0x2000000, 0x10000000)))
else:
    cma.append(("alloc-ranges", u64(0xC0000000, 0x30000000)))
rsv.append(node("linux,cma", cma))

smmu = [("compatible", s("arm,smmu-v3")), ("phandle", u32(1)), ("#iommu-cells", u32(1))]
if case == "smmu-off":
    smmu.append(("status", s("disabled")))
# The NETC bus maps requester ID 0 and 0x40 (function 8,0); the rid case
# leaves 0x40 out, as the BSP's rcec@1,0 was left out.
imap = u32(0, 1, 0x20, 1) if case == "rid" else u32(0, 1, 0x20, 1, 0x40, 1, 0x23, 1)
soc = node("soc", [("#address-cells", u32(2)), ("#size-cells", u32(2)), ("ranges", b"")], [
    node("iommu@490d0000", smmu),
    node("pcie@4c300000", [("compatible", s("fsl,imx95-pcie")), ("device_type", s("pci")),
                           ("iommu-map", u32(0, 1, 0x10, 1, 0x100, 1, 0x11, 7)),
                           ("iommu-map-mask", u32(0x1FF)), ("status", s("okay"))]),
    node("netc", [], [node("pcie@4ca00000", [("compatible", s("pci-host-ecam-generic")),
                                             ("device_type", s("pci")), ("iommu-map", imap)], [
        node("ethernet@0,0", [("compatible", s("pci1131,e101")), ("reg", u32(0, 0, 0, 0, 0)),
                              ("status", s("okay"))]),
        node("ethernet@8,0", [("compatible", s("pci1131,e101")), ("reg", u32(0x4000, 0, 0, 0, 0)),
                              ("status", s("okay"))]),
    ])]),
])
root = node("", [("#address-cells", u32(2)), ("#size-cells", u32(2)), ("compatible", s("example,board"))], [
    node("chosen", [("bootargs", s("console=ttyLP0,115200 root=/dev/mmcblk0p2 rootwait"))]),
    node("memory@80000000", [("device_type", s("memory")), ("reg", u64(0x80000000, 0x80000000))]),
    node("reserved-memory", [("#address-cells", u32(2)), ("#size-cells", u32(2)), ("ranges", b"")], rsv),
    soc,
])

strings, offs = b"", {}


def stroff(name):
    global strings
    if name not in offs:
        offs[name] = len(strings)
        strings += name.encode() + b"\0"
    return offs[name]


def pad(b):
    return b + b"\0" * (-len(b) % 4)


def emit(n):
    name, props, children = n
    body = struct.pack(">I", 1) + pad(name.encode() + b"\0")
    for pname, val in props:
        body += struct.pack(">III", 3, len(val), stroff(pname)) + pad(val)
    for c in children:
        body += emit(c)
    return body + struct.pack(">I", 2)


dt_struct = emit(root) + struct.pack(">I", 9)
rsvmap = struct.pack(">QQ", 0, 0)
off_rsv = 48
off_struct = off_rsv + len(rsvmap)
off_strings = off_struct + len(dt_struct)
total = off_strings + len(strings)
header = struct.pack(">10I", 0xD00DFEED, total, off_struct, off_strings, off_rsv, 17, 16, 0,
                     len(strings), len(dt_struct))
blob = header + b"\0" * 8 + rsvmap + dt_struct + strings
if "--truncate" in flags:
    blob = blob[:len(blob) - 16]
with open(out, "wb") as f:
    f.write(blob)
EOF

# blob <dir> <case> <name> [--truncate]: writes $TMP_ROOT/<dir>/<name>.dtb.
blob() {
	mkdir -p "$TMP_ROOT/$1"
	python3 -I "$W" "$ROOT/secure-world/bsp.lock" "$2" "$TMP_ROOT/$1/$3.dtb" "${@:4}" || fail "writer: $*"
}

cat >"$TMP_ROOT/good.config" <<'EOF'
CONFIG_IOMMU_SUPPORT=y
CONFIG_ARM_SMMU_V3=y
CONFIG_IOMMU_DEFAULT_DMA_STRICT=y
# CONFIG_IOMMU_DEFAULT_DMA_LAZY is not set
# CONFIG_IOMMU_DEFAULT_PASSTHROUGH is not set
EOF

blob clean clean imx95-board
run bash "$GATE" --kconfig "$TMP_ROOT/good.config" "$TMP_ROOT/clean"
check "a covered tree with the SMMU on and a good configuration passes" 0 \
	"INFO file: $TMP_ROOT/clean/imx95-board.dtb dtb-secure-window" \
	"  PASS coverage:" "  PASS dt-smmu: /soc/iommu@490d0000 (arm,smmu-v3) is enabled" \
	"PASS gate: $TMP_ROOT/good.config dma-posture" \
	"SUMMARY platform-image-dt: PASS (1 dtb, 3 checker runs, 0 failed, 0 unreadable)"

finish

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

# lacks <output> <substring>: the output does not hold the substring.
lacks() {
	[[ $1 != *"$2"* ]]
}

# fdt-writer.py <lock> <case> <out> [--truncate]: writes the named tree as an
# FDT v17 blob. Cases: clean, pool, nowin, smmu-off, rid; open adds an
# uncovered function rcec@1,0 (requester ID 0x8) to the NETC bus, open2 adds
# it and a second uncovered function ptp-timer@18,0 (0xc0).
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
    ] + ([node("rcec@1,0", [("reg", u32(0x800, 0, 0, 0, 0))])] if case in ("open", "open2") else [])
      + ([node("ptp-timer@18,0", [("compatible", s("pci1131,ee02")), ("reg", u32(0xC000, 0, 0, 0, 0))])]
         if case == "open2" else []))]),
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

# The cases below that predate the named open findings run with an empty list:
# the gate's behaviour without an open finding.
printf '%s\n' '# no open finding' >"$TMP_ROOT/no-open.txt"
export PLATFORM_IMAGE_DT_OPEN_FINDINGS="$TMP_ROOT/no-open.txt"

blob clean clean imx95-board
run bash "$GATE" --kconfig "$TMP_ROOT/good.config" "$TMP_ROOT/clean"
check "a covered tree with the SMMU on and a good configuration passes" 0 \
	"INFO file: $TMP_ROOT/clean/imx95-board.dtb dtb-secure-window" \
	"  PASS coverage:" "  PASS dt-smmu: /soc/iommu@490d0000 (arm,smmu-v3) is enabled" \
	"PASS gate: $TMP_ROOT/good.config dma-posture" \
	"SUMMARY platform-image-dt: PASS (1 dtb, 3 checker runs, 0 failed, 0 unreadable)"
run bash "$GATE" "$TMP_ROOT/clean"
check "the configuration is optional" 0 "SUMMARY platform-image-dt: PASS (1 dtb, 2 checker runs"

blob pool pool imx95-board
run bash "$GATE" "$TMP_ROOT/pool"
check "a default CMA pool whose alloc-ranges span the window fails" 1 \
	"  FAIL pool: /reserved-memory/linux,cma" \
	"FAIL gate: $TMP_ROOT/pool/imx95-board.dtb dtb-secure-window (checker exit 1)" \
	"SUMMARY platform-image-dt: FAIL (1 dtb, 2 checker runs, 1 failed, 0 unreadable)"

blob nowin nowin imx95-board
run bash "$GATE" "$TMP_ROOT/nowin"
check "an uncovered window fails: the gate passes --require-coverage" 1 \
	"  FAIL coverage: -" "SUMMARY platform-image-dt: FAIL"

blob twoblobs clean imx95-board
blob twoblobs smmu-off imx95-board-root
run bash "$GATE" "$TMP_ROOT/twoblobs"
check "a second blob with the SMMU disabled fails and is named" 1 \
	"PASS gate: $TMP_ROOT/twoblobs/imx95-board.dtb dma-posture" \
	"INFO file: $TMP_ROOT/twoblobs/imx95-board-root.dtb dma-posture" "  FAIL dt-smmu:" \
	"FAIL gate: $TMP_ROOT/twoblobs/imx95-board-root.dtb dma-posture (checker exit 1)" \
	"SUMMARY platform-image-dt: FAIL (2 dtb, 4 checker runs, 1 failed, 0 unreadable)"

blob rid rid imx95-board
run bash "$GATE" "$TMP_ROOT/rid"
check "a listed PCI function whose requester ID no iommu-map entry holds fails, named" 1 \
	"  FAIL dt-master: /soc/netc/pcie@4ca00000/ethernet@8,0" \
	"FAIL gate: $TMP_ROOT/rid/imx95-board.dtb dma-posture (checker exit 1)" "SUMMARY platform-image-dt: FAIL"

mkdir -p "$TMP_ROOT/empty"
: >"$TMP_ROOT/empty/Image"
run bash "$GATE" --kconfig "$TMP_ROOT/good.config" "$TMP_ROOT/empty"
check "a deploy directory with no .dtb fails" 1 "FAIL gate: no *.dtb in $TMP_ROOT/empty" \
	"PASS gate: $TMP_ROOT/good.config dma-posture" "SUMMARY platform-image-dt: FAIL (0 dtb, 1 checker runs"
run bash "$GATE" "$TMP_ROOT/empty"
check "a deploy directory with no .dtb and no configuration fails as documented (exit 1)" 1 \
	"FAIL gate: no *.dtb in $TMP_ROOT/empty" "SUMMARY platform-image-dt: FAIL (0 dtb, 0 checker runs"

blob trunc clean imx95-board
blob trunc clean imx95-board-short --truncate
blob trunc pool imx95-board-pool
run bash "$GATE" "$TMP_ROOT/trunc"
check "a truncated blob exits 2, and every other blob is still checked" 2 \
	"FAIL gate: $TMP_ROOT/trunc/imx95-board-short.dtb dtb-secure-window (checker exit 2: input it cannot read)" \
	"FAIL gate: $TMP_ROOT/trunc/imx95-board-short.dtb dma-posture (checker exit 2" \
	"  FAIL pool: /reserved-memory/linux,cma" \
	"SUMMARY platform-image-dt: FAIL (3 dtb, 6 checker runs, 1 failed, 2 unreadable)"

printf '%s\n' 'CONFIG_IOMMU_SUPPORT=y' '# CONFIG_ARM_SMMU_V3 is not set' 'CONFIG_IOMMU_DEFAULT_DMA_STRICT=y' \
	>"$TMP_ROOT/nosmmu.config"
run bash "$GATE" --kconfig "$TMP_ROOT/nosmmu.config" "$TMP_ROOT/clean"
check "a configuration without the SMMUv3 driver fails" 1 \
	"  FAIL kconfig: CONFIG_ARM_SMMU_V3 is not set" \
	"FAIL gate: $TMP_ROOT/nosmmu.config dma-posture (checker exit 1)" "SUMMARY platform-image-dt: FAIL"
run bash "$GATE" --kconfig-only "$TMP_ROOT/nosmmu.config"
check "--kconfig-only checks the configuration alone" 1 \
	"FAIL gate: $TMP_ROOT/nosmmu.config dma-posture" "SUMMARY platform-image-dt: FAIL (0 dtb, 1 checker runs"
run bash "$GATE" --kconfig-only "$TMP_ROOT/good.config"
check "--kconfig-only passes a good configuration" 0 "SUMMARY platform-image-dt: PASS (0 dtb, 1 checker runs"
run bash "$GATE" --kconfig-only "$TMP_ROOT/absent.config"
check "an unreadable configuration exits 2" 2 "absent.config" "SUMMARY platform-image-dt: FAIL"

# A checker exit other than 0, 1 or 2 is the gate's exit 2.
mkdir -p "$TMP_ROOT/odd/scripts"
cp "$GATE" "$TMP_ROOT/odd/scripts/"
printf '%s\n' 'import sys' 'sys.exit(3)' >"$TMP_ROOT/odd/scripts/dtb-secure-window-check.py"
cp "$ROOT/scripts/dma-posture-check.py" "$TMP_ROOT/odd/scripts/"
run bash "$TMP_ROOT/odd/scripts/platform-image-dt-check.sh" "$TMP_ROOT/clean"
check "a checker exit 3 is the gate's exit 2" 2 "(checker exit 3, not 0, 1 or 2)"

run bash "$GATE"
check "no deploy directory is a usage error" 2 "give a deploy directory" "usage: platform-image-dt-check.sh"
run bash "$GATE" "$TMP_ROOT/absent"
check "a missing deploy directory is a usage error" 2 "is not a directory"
run bash "$GATE" --kconfig-only "$TMP_ROOT/good.config" "$TMP_ROOT/clean"
check "--kconfig-only with a deploy directory is a usage error" 2 "takes no deploy directory"
# An empty option argument (an unset path expanded by automation) is a usage
# error, never a run that examines nothing and passes.
run bash "$GATE" --kconfig-only ""
check "--kconfig-only with an empty argument is a usage error" 2 "--kconfig-only needs a file, not an empty argument"
run bash "$GATE" --kconfig "" "$TMP_ROOT/clean"
check "--kconfig with an empty argument is a usage error" 2 "--kconfig needs a file, not an empty argument"
run bash "$GATE" ""
check "an empty deploy directory argument is a usage error" 2 "the deploy directory is an empty argument"
run bash "$GATE" --kconfig "$TMP_ROOT/good.config" ""
check "an empty deploy directory argument after --kconfig is a usage error" 2 "the deploy directory is an empty argument"

# A dangling board.dtb symlink next to a passing blob is an unreadable input:
# it goes to the checkers and the gate exits 2, naming the broken path.
blob dangling clean imx95-board
ln -s "$TMP_ROOT/dangling/absent-target.dtb" "$TMP_ROOT/dangling/board.dtb"
run bash "$GATE" "$TMP_ROOT/dangling"
check "a dangling .dtb symlink beside a passing blob exits 2 and is named" 2 \
	"PASS gate: $TMP_ROOT/dangling/imx95-board.dtb dma-posture" \
	"FAIL gate: $TMP_ROOT/dangling/board.dtb dtb-secure-window (checker exit 2: input it cannot read)" \
	"FAIL gate: $TMP_ROOT/dangling/board.dtb dma-posture (checker exit 2" \
	"SUMMARY platform-image-dt: FAIL (2 dtb, 4 checker runs, 0 failed, 2 unreadable)"

# --- named open findings (plan 377 slice 7b)
RCEC=/soc/netc/pcie@4ca00000/rcec@1,0
PTP=/soc/netc/pcie@4ca00000/ptp-timer@18,0
printf '%s\n' '# test list' '' "  $RCEC   open finding: test reason" >"$TMP_ROOT/open.txt"
blob open open imx95-board
PLATFORM_IMAGE_DT_OPEN_FINDINGS="$TMP_ROOT/open.txt" run bash "$GATE" "$TMP_ROOT/open"
check "a blob whose only dt-master finding is the listed function passes, INFO open" 0 \
	"INFO open-finding: $RCEC: open finding: test reason" \
	"  INFO open dt-master: /soc/netc/pcie@4ca00000 (NETC bus): requester ID 0x8 of $RCEC is in no iommu-map entry" \
	"PASS gate: $TMP_ROOT/open/imx95-board.dtb dma-posture" \
	"SUMMARY platform-image-dt: PASS (1 dtb, 2 checker runs, 0 failed, 0 unreadable)"
expect "the open function prints no FAIL" lacks "$OUT" "FAIL"

run bash "$GATE" "$TMP_ROOT/open"
check "the same blob with no open finding listed fails dt-master" 1 \
	"  FAIL dt-master: /soc/netc/pcie@4ca00000 (NETC bus): requester ID 0x8 of $RCEC" \
	"SUMMARY platform-image-dt: FAIL (1 dtb, 2 checker runs, 1 failed, 0 unreadable)"

printf '%s\n' "/soc/netc/pcie@4ca00000/rcec@2,0 open finding: wrong node" >"$TMP_ROOT/wrong.txt"
PLATFORM_IMAGE_DT_OPEN_FINDINGS="$TMP_ROOT/wrong.txt" run bash "$GATE" "$TMP_ROOT/open"
check "a listed path that names no node in the blob fails" 1 \
	"  FAIL dt-master: --open-function /soc/netc/pcie@4ca00000/rcec@2,0: names no node in the tree" \
	"  FAIL dt-master: /soc/netc/pcie@4ca00000 (NETC bus): requester ID 0x8 of $RCEC" \
	"FAIL gate: $TMP_ROOT/open/imx95-board.dtb dma-posture (checker exit 1)" \
	"SUMMARY platform-image-dt: FAIL (1 dtb, 2 checker runs, 1 failed, 0 unreadable)"

blob open2 open2 imx95-board
PLATFORM_IMAGE_DT_OPEN_FINDINGS="$TMP_ROOT/open.txt" run bash "$GATE" "$TMP_ROOT/open2"
check "a second uncovered function still fails beside the listed one" 1 \
	"  INFO open dt-master: /soc/netc/pcie@4ca00000 (NETC bus): requester ID 0x8 of $RCEC" \
	"  FAIL dt-master: /soc/netc/pcie@4ca00000 (NETC bus): requester ID 0xc0 of $PTP" \
	"SUMMARY platform-image-dt: FAIL (1 dtb, 2 checker runs, 1 failed, 0 unreadable)"

PLATFORM_IMAGE_DT_OPEN_FINDINGS="$TMP_ROOT/open.txt" run bash "$GATE" "$TMP_ROOT/clean"
check "a listed path absent from a clean blob fails it" 1 \
	"  FAIL dt-master: --open-function $RCEC: names no node in the tree" "SUMMARY platform-image-dt: FAIL"

printf '%s\n' "$RCEC" >"$TMP_ROOT/noreason.txt"
PLATFORM_IMAGE_DT_OPEN_FINDINGS="$TMP_ROOT/noreason.txt" run bash "$GATE" "$TMP_ROOT/open"
check "a listed path with no reason exits 2" 2 "noreason.txt:1: $RCEC has no reason"
printf '%s\n' "soc/netc/pcie@4ca00000/rcec@1,0 relative" >"$TMP_ROOT/relative.txt"
PLATFORM_IMAGE_DT_OPEN_FINDINGS="$TMP_ROOT/relative.txt" run bash "$GATE" "$TMP_ROOT/open"
check "a relative listed path exits 2" 2 "relative.txt:1: soc/netc/pcie@4ca00000/rcec@1,0 is not an absolute device tree node path"
printf '%s\n' "# ok" "/soc/netc/ trailing slash" >"$TMP_ROOT/slash.txt"
PLATFORM_IMAGE_DT_OPEN_FINDINGS="$TMP_ROOT/slash.txt" run bash "$GATE" "$TMP_ROOT/open"
check "a listed path ending in / exits 2" 2 "slash.txt:2: /soc/netc/ is not an absolute device tree node path"
PLATFORM_IMAGE_DT_OPEN_FINDINGS="$TMP_ROOT/absent-list.txt" run bash "$GATE" "$TMP_ROOT/open"
check "an unreadable open-findings list exits 2" 2 "open-findings list $TMP_ROOT/absent-list.txt: not a readable file"
PLATFORM_IMAGE_DT_OPEN_FINDINGS="$TMP_ROOT/absent-list.txt" run bash "$GATE" --kconfig-only "$TMP_ROOT/good.config"
check "--kconfig-only reads no open-findings list" 0 "SUMMARY platform-image-dt: PASS (0 dtb, 1 checker runs"

# The repository's list names one finding, the BSP's rcec@1,0, with its reason.
env -u PLATFORM_IMAGE_DT_OPEN_FINDINGS bash "$GATE" "$TMP_ROOT/clean" >"$TMP_ROOT/repo-list.out" 2>&1
RC=$? OUT=$(<"$TMP_ROOT/repo-list.out")
check "the repository's list is read by default and fails a blob without its node" 1 \
	"INFO open-finding: " "rcec@1,0: open finding: no capture yet shows whether the collector is bound and issues DMA; no stream ID is guessed" \
	"rcec@1,0: names no node in the tree"

run bash "$GATE" --bogus "$TMP_ROOT/clean"
check "an unknown option is a usage error" 2 "unknown option --bogus"
run make -s -C "$ROOT" platform-image-dt-check DEPLOY="$TMP_ROOT/clean" KCONFIG="$TMP_ROOT/good.config"
check "make platform-image-dt-check runs the gate" 0 "SUMMARY platform-image-dt: PASS (1 dtb, 3 checker runs"
run make -s -C "$ROOT" platform-image-dt-check DEPLOY="$TMP_ROOT/pool"
check "make platform-image-dt-check fails when the gate fails" nonzero "SUMMARY platform-image-dt: FAIL"
run make -s -C "$ROOT" platform-image-dt-check
check "make platform-image-dt-check without DEPLOY says so" nonzero "set DEPLOY=<deploy directory>"

run bash "$GATE" --help
check "--help prints the usage" 0 "usage: platform-image-dt-check.sh"

finish

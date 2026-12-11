#!/usr/bin/env bash
# test/dma_posture_check_test.sh: scripts/dma-posture-check.py on device
# trees, kernel command lines and kernel configs built here at run time. No
# fixture is captured from a board or copied from a vendor tree; no network,
# no dtc.
set -euo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "$0")/lib.sh"

CHECK=$ROOT/scripts/dma-posture-check.py
T=$TMP_ROOT

# mktree.py <dir>: builds a /sys/firmware/devicetree/base layout from a spec
# on stdin, one node per line: PATH;prop=TYPE:VALUE;... with TYPE s (strings,
# '|' between list items), c (32-bit big-endian cells, ',' between), x (raw
# hex bytes) or e (empty). prop=- removes a property. A later line for the
# same node overrides earlier properties.
cat >"$T/mktree.py" <<'EOF'
import os
import struct
import sys

root = sys.argv[1]
for line in sys.stdin.read().splitlines():
    if not line.strip():
        continue
    path, *props = line.split(";")
    d = os.path.join(root, path.strip("/"))
    os.makedirs(d, exist_ok=True)
    for prop in props:
        name, _, spec = prop.partition("=")
        f = os.path.join(d, name)
        if spec == "-":
            if os.path.exists(f):
                os.remove(f)
            continue
        kind, _, value = spec.partition(":")
        if kind == "s":
            data = b"".join(s.encode() + b"\0" for s in value.split("|"))
        elif kind == "c":
            data = b"".join(struct.pack(">I", int(c, 0)) for c in value.split(","))
        elif kind == "x":
            data = bytes.fromhex(value)
        elif kind == "e":
            data = b""
        else:
            sys.exit(f"mktree: bad type in {prop!r}")
        with open(f, "wb") as out:
            out.write(data)
EOF

# A good tree: one SMMUv3, two PCIe hosts and a NETC bus with iommu-map (two
# ENETC functions under it), a USB controller with iommus, and a clean
# /chosen/bootargs.
GOOD='/;compatible=s:test,board
/chosen;bootargs=s:console=ttyLP0,115200 root=/dev/mmcblk0p2 rootwait
/soc/iommu@490d0000;compatible=s:arm,smmu-v3;phandle=c:1;#iommu-cells=c:1
/soc/pcie@4c300000;compatible=s:fsl,imx95-pcie;device_type=s:pci;iommu-map=c:0,1,0x10,1,0x100,1,0x11,7;iommu-map-mask=c:0x1ff;status=s:okay
/soc/pcie@4c380000;compatible=s:fsl,imx95-pcie;device_type=s:pci;iommu-map=c:0,1,0x18,1,0x100,1,0x19,7;iommu-map-mask=c:0x1ff;status=s:okay
/soc/netc/pcie@4ca00000;compatible=s:pci-host-ecam-generic;device_type=s:pci;iommu-map=c:0,1,0x20,1,0x40,1,0x23,1
/soc/netc/pcie@4ca00000/ethernet@0,0;compatible=s:pci1131,e101;reg=c:0,0,0,0,0;status=s:okay
/soc/netc/pcie@4ca00000/ethernet@8,0;compatible=s:pci1131,e101;reg=c:0x4000,0,0,0,0;status=s:okay
/soc/usb@4c200000;compatible=s:fsl,imx95-usb|fsl,imx7d-usb;iommus=c:1,0xf;dma-ranges=c:0,0,0,0,0x10,0'

# tree <name> [extra spec lines]: the good tree plus the extra lines, in $T/<name>.
tree() {
	local name=$1
	shift
	printf '%s\n%s\n' "$GOOD" "${1:-}" | python3 -I "$T/mktree.py" "$T/$name"
}

cat >"$T/good.config" <<'EOF'
#
# Automatically generated file; DO NOT EDIT.
#
CONFIG_LOCALVERSION="-test"
CONFIG_NR_CPUS=512
CONFIG_IOMMU_SUPPORT=y
CONFIG_ARM_SMMU_V3=y
CONFIG_IOMMU_DEFAULT_DMA_STRICT=y
# CONFIG_IOMMU_DEFAULT_DMA_LAZY is not set
# CONFIG_IOMMU_DEFAULT_PASSTHROUGH is not set
EOF

# kconf <name> <from> <to>: good.config with line <from> replaced by <to>.
kconf() {
	local line
	while IFS= read -r line; do
		if [ "$line" = "$2" ]; then printf '%s\n' "$3"; else printf '%s\n' "$line"; fi
	done <"$T/good.config" >"$T/$1.config"
}

# --- device tree, command line and config together
tree good
run python3 "$CHECK" --dt-dir "$T/good" --kconfig "$T/good.config"
check "good tree, bootargs and config pass" 0 \
	"PASS dt-smmu: /soc/iommu@490d0000 (arm,smmu-v3) is enabled" \
	"PASS dt-master: /soc/pcie@4c300000 (PCIe host controller)" \
	"PASS dt-master: /soc/pcie@4c380000 (PCIe host controller)" \
	"PASS dt-master: /soc/netc/pcie@4ca00000 (NETC bus)" \
	"PASS dt-master: /soc/netc/pcie@4ca00000/ethernet@8,0 (ENETC function): behind an enabled arm,smmu-v3 by its requester ID" \
	"PASS dt-master: /soc/usb@4c200000 (USB controller): behind an enabled arm,smmu-v3 by iommus" \
	"INFO dt-master: /soc/usb@4c200000 (USB controller): has dma-ranges" \
	"PASS kconfig: CONFIG_ARM_SMMU_V3=y" \
	"INFO kconfig: CONFIG_IOMMU_DEFAULT_DMA_STRICT=y" \
	"SUMMARY dma-posture: PASS"
check "/chosen/bootargs is the command line without --cmdline" 0 \
	"INFO cmdline-source: /chosen/bootargs of --dt-dir" "PASS cmdline:"

run python3 "$CHECK" --dt-dir "$T/good" --cmdline-string "root=/dev/sda iommu.passthrough=1"
check "--cmdline-string wins over /chosen/bootargs" 1 \
	"INFO cmdline-source: --cmdline-string" "FAIL cmdline: iommu.passthrough=1"

# --- device tree failures
tree smmu-off '/soc/iommu@490d0000;status=s:disabled'
run python3 "$CHECK" --dt-dir "$T/smmu-off"
check "a disabled SMMU fails and names each master" 1 \
	"FAIL dt-smmu: /soc/iommu@490d0000 (arm,smmu-v3) is disabled" \
	"FAIL dt-master: /soc/pcie@4c300000 (PCIe host controller): iommu-map entry at rid 0x0: /soc/iommu@490d0000 (arm,smmu-v3) is disabled" \
	"FAIL dt-master: /soc/pcie@4c380000 (PCIe host controller)" \
	"FAIL dt-master: /soc/netc/pcie@4ca00000 (NETC bus)" \
	"FAIL dt-master: /soc/netc/pcie@4ca00000/ethernet@0,0 (ENETC function)" \
	"FAIL dt-master: /soc/usb@4c200000 (USB controller): iommus: /soc/iommu@490d0000 (arm,smmu-v3) is disabled" \
	"SUMMARY dma-posture: FAIL"

tree soc-off '/soc;status=s:disabled'
run python3 "$CHECK" --dt-dir "$T/soc-off"
check "a disabled parent disables the SMMU too" 1 "FAIL dt-smmu: /soc/iommu@490d0000"

tree no-smmu '/soc/iommu@490d0000;compatible=s:arm,smmu-v3-pmcg'
run python3 "$CHECK" --dt-dir "$T/no-smmu"
check "a master routed to a node that is not an SMMUv3 fails" 1 \
	"FAIL dt-smmu: no node is compatible with arm,smmu-v3" \
	"FAIL dt-master: /soc/usb@4c200000 (USB controller): iommus: /soc/iommu@490d0000 is not an arm,smmu-v3"

tree pcie-nomap '/soc/pcie@4c380000;iommu-map=-'
run python3 "$CHECK" --dt-dir "$T/pcie-nomap"
check "a PCIe host without iommu-map fails" 1 \
	"FAIL dt-master: /soc/pcie@4c380000 (PCIe host controller): no iommu-map: the requester IDs"

tree pcie-iommus-only '/soc/pcie@4c380000;iommu-map=-;iommus=c:1,0x18'
run python3 "$CHECK" --dt-dir "$T/pcie-iommus-only"
check "a PCIe host with only iommus to an enabled SMMUv3 fails" 1 \
	"FAIL dt-master: /soc/pcie@4c380000 (PCIe host controller): no iommu-map: the requester IDs" \
	"PASS dt-master: /soc/pcie@4c300000 (PCIe host controller): behind an enabled arm,smmu-v3 by iommu-map" \
	"SUMMARY dma-posture: FAIL"

tree pcie-map-and-iommus '/soc/pcie@4c380000;iommus=c:1,0x18'
run python3 "$CHECK" --dt-dir "$T/pcie-map-and-iommus"
check "a PCIe host with a valid iommu-map passes" 0 \
	"PASS dt-master: /soc/pcie@4c380000 (PCIe host controller): behind an enabled arm,smmu-v3 by iommu-map" \
	"SUMMARY dma-posture: PASS"

tree pcie-map-off '/soc/iommu@49000000;compatible=s:arm,smmu-v3;phandle=c:2;#iommu-cells=c:1;status=s:disabled
/soc/pcie@4c380000;iommu-map=c:0,2,0x18,1,0x100,2,0x19,7'
run python3 "$CHECK" --dt-dir "$T/pcie-map-off"
check "a PCIe host whose iommu-map goes to a disabled SMMU fails" 1 \
	"FAIL dt-master: /soc/pcie@4c380000 (PCIe host controller): iommu-map entry at rid 0x0: /soc/iommu@49000000 (arm,smmu-v3) is disabled" \
	"SUMMARY dma-posture: FAIL"

tree netc-iommus-only '/soc/netc/pcie@4ca00000;iommu-map=-;iommus=c:1,0x20
/soc/netc/pcie@4ca00000/ethernet@0,0;iommus=c:1,0x20'
run python3 "$CHECK" --dt-dir "$T/netc-iommus-only"
check "a PCI function with its own iommus under a host without iommu-map fails" 1 \
	"FAIL dt-master: /soc/netc/pcie@4ca00000 (NETC bus): no iommu-map" \
	"FAIL dt-master: /soc/netc/pcie@4ca00000/ethernet@0,0 (ENETC function): its PCI host /soc/netc/pcie@4ca00000 has no iommu-map" \
	"SUMMARY dma-posture: FAIL"

tree pcie-off '/soc/pcie@4c380000;iommu-map=-;status=s:disabled'
run python3 "$CHECK" --dt-dir "$T/pcie-off"
check "a disabled master without iommu-map passes" 0 \
	"INFO dt-master: /soc/pcie@4c380000 (PCIe host controller): disabled, not checked" \
	"SUMMARY dma-posture: PASS"

tree usb-none '/soc/usb@4c200000;iommus=-'
run python3 "$CHECK" --dt-dir "$T/usb-none"
check "a USB controller without iommus fails" 1 \
	"FAIL dt-master: /soc/usb@4c200000 (USB controller): no iommus: its DMA is not routed to the SMMU"

# iommu-map is the PCI requester-ID map: on a platform USB controller it
# routes none of its DMA, so iommus replaced by an iommu-map to the enabled
# SMMU still fails.
tree usb-map-only '/soc/usb@4c200000;iommus=-;iommu-map=c:0,1,0xf,0x10000'
run python3 "$CHECK" --dt-dir "$T/usb-map-only"
check "a platform USB controller with only an iommu-map fails" 1 \
	"FAIL dt-master: /soc/usb@4c200000 (USB controller): no iommus: iommu-map maps the requester IDs of PCI functions" \
	"SUMMARY dma-posture: FAIL"

# A parent with an iommu-map but no device_type "pci" is no PCI bus: a USB
# controller under it is a platform device and needs iommus of its own.
tree usb-under-map '/soc/bus@4c000000;compatible=s:simple-bus;iommu-map=c:0,1,0xf,0x10000
/soc/bus@4c000000/usb@4c210000;compatible=s:snps,dwc3;reg=c:0,0,0,0,0'
run python3 "$CHECK" --dt-dir "$T/usb-under-map"
check "a USB controller under a non-PCI node with an iommu-map fails" 1 \
	"FAIL dt-master: /soc/bus@4c000000/usb@4c210000 (USB controller): no iommus: its DMA is not routed to the SMMU"

tree map-dangling '/soc/pcie@4c300000;iommu-map=c:0,9,0x10,1'
run python3 "$CHECK" --dt-dir "$T/map-dangling"
check "an iommu-map phandle to nothing fails" 1 \
	"FAIL dt-master: /soc/pcie@4c300000 (PCIe host controller): iommu-map entry at rid 0x0: phandle 0x9 resolves to no node"

tree map-zero '/soc/pcie@4c300000;iommu-map=c:0,1,0x10,0'
run python3 "$CHECK" --dt-dir "$T/map-zero"
check "an iommu-map entry of length 0 fails" 1 \
	"FAIL dt-master: /soc/pcie@4c300000 (PCIe host controller): iommu-map entry at rid 0x0: length 0 maps no requester ID"

tree enetc-unmapped '/soc/netc/pcie@4ca00000/ethernet@10,0;compatible=s:pci1131,e101;reg=c:0x8000,0,0,0,0'
run python3 "$CHECK" --dt-dir "$T/enetc-unmapped"
check "an ENETC function whose requester ID is in no iommu-map entry fails" 1 \
	"FAIL dt-master: /soc/netc/pcie@4ca00000/ethernet@10,0 (ENETC function): requester ID 0x80 is in no /soc/netc/pcie@4ca00000 iommu-map entry"

# Coverage: a host's map must reach the requester IDs the board puts behind it,
# not only pass the entries it has.
run python3 "$CHECK" --dt-dir "$T/good"
check "a host's INFO line names the requester IDs its map covers" 0 \
	"INFO dt-master: /soc/pcie@4c300000 (PCIe host controller): iommu-map maps requester IDs 0x0, 0x100-0x106 (after iommu-map-mask 0x1ff); a function enumerated at another requester ID is not translated" \
	"INFO dt-master: /soc/netc/pcie@4ca00000 (NETC bus): iommu-map maps requester IDs 0x0, 0x40;"

tree pcie-host-only '/soc/pcie@4c300000;iommu-map=c:0,1,0x10,1'
run python3 "$CHECK" --dt-dir "$T/pcie-host-only"
check "a PCIe map covering only the root port fails" 1 \
	"FAIL dt-master: /soc/pcie@4c300000 (PCIe host controller): requester ID 0x100 of function 0 of the device on the root port's link (bus 0x1 device 0) is in no iommu-map entry" \
	"PASS dt-master: /soc/pcie@4c380000 (PCIe host controller)" \
	"SUMMARY dma-posture: FAIL"

tree pcie-no-root-port '/soc/pcie@4c300000;iommu-map=c:0x100,1,0x11,7'
run python3 "$CHECK" --dt-dir "$T/pcie-no-root-port"
check "a PCIe map without the root port's requester ID fails" 1 \
	"FAIL dt-master: /soc/pcie@4c300000 (PCIe host controller): requester ID 0x0 of the root port (bus 0x0 device 0 function 0) is in no iommu-map entry"

tree pcie-bus-range '/soc/pcie@4c300000;bus-range=c:0x10,0x1f;iommu-map-mask=-'
run python3 "$CHECK" --dt-dir "$T/pcie-bus-range"
check "a bus-range past the map's buses fails both requester IDs" 1 \
	"requester ID 0x1000 of the root port (bus 0x10 device 0 function 0) is in no iommu-map entry" \
	"requester ID 0x1100 of function 0 of the device on the root port's link (bus 0x11 device 0) is in no iommu-map entry"

tree pcie-bus-range-mask '/soc/pcie@4c300000;bus-range=c:0x10,0x1f'
run python3 "$CHECK" --dt-dir "$T/pcie-bus-range-mask"
check "a bus-range the mask folds onto the map passes" 0 \
	"PASS dt-master: /soc/pcie@4c300000 (PCIe host controller)" "SUMMARY dma-posture: PASS"

tree pcie-bad-bus-range '/soc/pcie@4c300000;bus-range=c:0x20,0x10'
run python3 "$CHECK" --dt-dir "$T/pcie-bad-bus-range"
check "a bus-range whose first bus is past its last exits 2" 2 "/soc/pcie@4c300000/bus-range: want two cells"

tree netc-other-unmapped '/soc/netc/pcie@4ca00000/ptp-timer@18,0;compatible=s:pci1131,ee02;reg=c:0xc000,0,0,0,0'
run python3 "$CHECK" --dt-dir "$T/netc-other-unmapped"
check "a listed PCI function outside the master classes, unmapped, fails its host" 1 \
	"FAIL dt-master: /soc/netc/pcie@4ca00000 (NETC bus): requester ID 0xc0 of /soc/netc/pcie@4ca00000/ptp-timer@18,0 is in no iommu-map entry"

tree netc-other-off '/soc/netc/pcie@4ca00000/ptp-timer@18,0;compatible=s:pci1131,ee02;reg=c:0xc000,0,0,0,0;status=s:disabled'
run python3 "$CHECK" --dt-dir "$T/netc-other-off"
check "a disabled listed function is not expected" 0 "PASS dt-master: /soc/netc/pcie@4ca00000 (NETC bus)"

tree netc-other-noreg '/soc/netc/pcie@4ca00000/ptp-timer@18,0;compatible=s:pci1131,ee02'
run python3 "$CHECK" --dt-dir "$T/netc-other-noreg"
check "a listed function without reg fails its host" 1 \
	"FAIL dt-master: /soc/netc/pcie@4ca00000 (NETC bus): no reg on /soc/netc/pcie@4ca00000/ptp-timer@18,0: its requester ID is unknown"

# --- named open findings (--open-function, plan 377 slice 7b)
# lacks <output> <substring>: the output does not hold the substring.
lacks() {
	[[ $1 != *"$2"* ]]
}
PTP=/soc/netc/pcie@4ca00000/ptp-timer@18,0
RCEC=/soc/netc/pcie@4ca00000/rcec@1,0
run python3 "$CHECK" --dt-dir "$T/netc-other-unmapped" --open-function "$PTP"
check "an open function's uncovered requester ID is INFO open, not FAIL" 0 \
	"INFO open dt-master: /soc/netc/pcie@4ca00000 (NETC bus): requester ID 0xc0 of $PTP is in no iommu-map entry" \
	"SUMMARY dma-posture: PASS"
expect "an open function prints no FAIL" lacks "$OUT" "FAIL"

run python3 "$CHECK" --dt-dir "$T/netc-other-noreg" --open-function "$PTP"
check "an open function without reg still fails: only an unmapped requester ID is open" 1 \
	"FAIL dt-master: /soc/netc/pcie@4ca00000 (NETC bus): no reg on $PTP: its requester ID is unknown" \
	"SUMMARY dma-posture: FAIL"
expect "an open function without reg prints no INFO open" lacks "$OUT" "INFO open"

run python3 "$CHECK" --dt-dir "$T/netc-other-unmapped" --open-function "$RCEC"
check "an --open-function path that names no node fails and names the path" 1 \
	"FAIL dt-master: --open-function $RCEC: names no node in the tree" \
	"FAIL dt-master: /soc/netc/pcie@4ca00000 (NETC bus): requester ID 0xc0 of $PTP is in no iommu-map entry" \
	"SUMMARY dma-posture: FAIL"

run python3 "$CHECK" --dt-dir "$T/netc-other-unmapped" --open-function /soc/netc/ptp-timer@18,0
check "a wrong path names the nodes of the same name" 1 \
	"FAIL dt-master: --open-function /soc/netc/ptp-timer@18,0: names no node in the tree; nodes named ptp-timer@18,0: $PTP"

tree netc-two-unmapped "$PTP;compatible=s:pci1131,ee02;reg=c:0xc000,0,0,0,0
$RCEC;reg=c:0x800,0,0,0,0;interrupts=c:0,1,4"
run python3 "$CHECK" --dt-dir "$T/netc-two-unmapped" --open-function "$RCEC"
check "a second uncovered function still fails beside the open one" 1 \
	"INFO open dt-master: /soc/netc/pcie@4ca00000 (NETC bus): requester ID 0x8 of $RCEC is in no iommu-map entry" \
	"FAIL dt-master: /soc/netc/pcie@4ca00000 (NETC bus): requester ID 0xc0 of $PTP is in no iommu-map entry" \
	"SUMMARY dma-posture: FAIL"
expect "the open function prints no FAIL beside the other" lacks "$OUT" "FAIL dt-master: /soc/netc/pcie@4ca00000 (NETC bus): requester ID 0x8"

run python3 "$CHECK" --dt-dir "$T/netc-two-unmapped" --open-function "$RCEC" --open-function "$PTP"
check "--open-function repeats" 0 \
	"INFO open dt-master: /soc/netc/pcie@4ca00000 (NETC bus): requester ID 0x8 of $RCEC" \
	"INFO open dt-master: /soc/netc/pcie@4ca00000 (NETC bus): requester ID 0xc0 of $PTP" \
	"SUMMARY dma-posture: PASS"

run python3 "$CHECK" --dt-dir "$T/netc-other-unmapped" --open-function /soc/netc/pcie@4ca00000
check "naming the host opens none of its functions" 1 \
	"FAIL dt-master: /soc/netc/pcie@4ca00000 (NETC bus): requester ID 0xc0 of $PTP is in no iommu-map entry"

run python3 "$CHECK" --dt-dir "$T/enetc-unmapped" --open-function /soc/netc/pcie@4ca00000/ethernet@10,0
check "an open ENETC function's own line is INFO open" 0 \
	"INFO open dt-master: /soc/netc/pcie@4ca00000/ethernet@10,0 (ENETC function): requester ID 0x80 is in no /soc/netc/pcie@4ca00000 iommu-map entry" \
	"SUMMARY dma-posture: PASS"

run python3 "$CHECK" --dt-dir "$T/smmu-off" --open-function /soc/netc/pcie@4ca00000/ethernet@0,0
check "an open function whose map entry goes to a disabled SMMU still fails" 1 \
	"FAIL dt-master: /soc/netc/pcie@4ca00000/ethernet@0,0 (ENETC function)" \
	"FAIL dt-smmu: /soc/iommu@490d0000 (arm,smmu-v3) is disabled" \
	"FAIL dt-master: /soc/netc/pcie@4ca00000 (NETC bus)" \
	"SUMMARY dma-posture: FAIL"
expect "a disabled SMMU prints no INFO open" lacks "$OUT" "INFO open"

tree netc-nomap-open '/soc/netc/pcie@4ca00000;iommu-map=-'
run python3 "$CHECK" --dt-dir "$T/netc-nomap-open" --open-function /soc/netc/pcie@4ca00000/ethernet@0,0
check "an open ENETC function under a host with no iommu-map still fails" 1 \
	"FAIL dt-master: /soc/netc/pcie@4ca00000/ethernet@0,0 (ENETC function): its PCI host /soc/netc/pcie@4ca00000 has no iommu-map" \
	"SUMMARY dma-posture: FAIL"
expect "a host with no iommu-map prints no INFO open" lacks "$OUT" "INFO open"

tree netc-dangling-open '/soc/netc/pcie@4ca00000;iommu-map=c:0,9,0x20,1,0x40,1,0x23,1'
run python3 "$CHECK" --dt-dir "$T/netc-dangling-open" --open-function /soc/netc/pcie@4ca00000/ethernet@0,0
check "an open function whose map entry resolves to no node still fails" 1 \
	"FAIL dt-master: /soc/netc/pcie@4ca00000/ethernet@0,0 (ENETC function): requester ID 0x0: /soc/netc/pcie@4ca00000 iommu-map phandle 0x9 resolves to no node" \
	"SUMMARY dma-posture: FAIL"
expect "a map entry to no node prints no INFO open" lacks "$OUT" "INFO open"

run python3 "$CHECK" --cmdline-string 'root=/dev/sda' --open-function "$RCEC"
check "--open-function without a tree exits 2" 2 "--open-function needs --dt-dir or --dtb"

run python3 "$CHECK" --dt-dir "$T/netc-two-unmapped" --open-function soc/netc/pcie@4ca00000/rcec@1,0
check "a relative --open-function path exits 2" 2 "not an absolute device tree node path"

tree restricted '/reserved-memory/restricted@a0000000;compatible=s:restricted-dma-pool;phandle=c:5
/soc/usb@4c200000;memory-region=c:5'
run python3 "$CHECK" --dt-dir "$T/restricted"
check "a restricted-dma-pool on a master is INFO" 0 \
	"INFO dt-master: /soc/usb@4c200000 (USB controller): memory-region /reserved-memory/restricted@a0000000 is a restricted-dma-pool"

# --- device tree input errors
tree iommus-dangling '/soc/usb@4c200000;iommus=c:7,0xf'
run python3 "$CHECK" --dt-dir "$T/iommus-dangling"
check "a dangling iommus phandle exits 2" 2 "/soc/usb@4c200000/iommus: phandle 0x7 resolves to no node"

tree no-cells '/soc/iommu@490d0000;#iommu-cells=-'
run python3 "$CHECK" --dt-dir "$T/no-cells"
check "a missing #iommu-cells exits 2" 2 "has no #iommu-cells"

tree bad-len '/soc/usb@4c200000;iommus=x:000000010000'
run python3 "$CHECK" --dt-dir "$T/bad-len"
check "a property of the wrong length for its cells exits 2" 2 "is not a whole number of 32-bit cells"

tree short-map '/soc/pcie@4c300000;iommu-map=c:0,1,0x10'
run python3 "$CHECK" --dt-dir "$T/short-map"
check "a short iommu-map entry exits 2" 2 "/soc/pcie@4c300000/iommu-map"

run python3 "$CHECK" --dt-dir "$T/absent"
check "a missing --dt-dir exits 2" 2 "not a directory"

# --- command line
for arg in iommu.passthrough=1 iommu.passthrough=on iommu.passthrough=y iommu.passthrough=Y \
	iommu=pt iommu=off iommu.strict=0 iommu.strict=off \
	arm-smmu-v3.disable_bypass=0 arm_smmu_v3.disable_bypass=0 arm-smmu-v3.disable-bypass=0 \
	arm_smmu_v3.disable-bypass=n; do
	run python3 "$CHECK" --cmdline-string "console=ttyLP0,115200 $arg rootwait"
	check "command line $arg fails" 1 "FAIL cmdline: $arg:" "SUMMARY dma-posture: FAIL"
done

run python3 "$CHECK" --cmdline-string 'iommu.passthrough=0 iommu.strict=1 swiotlb=force cma=64M dma_debug=off arm-smmu-v3.disable_bypass=1'
check "other iommu, swiotlb and dma arguments are INFO" 0 \
	"INFO cmdline: iommu.passthrough=0" "INFO cmdline: iommu.strict=1" "INFO cmdline: swiotlb=force" \
	"INFO cmdline: dma_debug=off" "INFO cmdline: arm-smmu-v3.disable_bypass=1" "PASS cmdline:"

run python3 "$CHECK" --cmdline-string 'root=/dev/sda -- iommu=pt'
check "arguments after -- go to init and are not checked" 0 "PASS cmdline:"

printf 'console=ttyLP0 "iommu=pt"\n' >"$T/cmdline"
run python3 "$CHECK" --cmdline "$T/cmdline"
check "--cmdline reads a file, quotes removed as the kernel does" 1 \
	"INFO cmdline-source: --cmdline $T/cmdline" "FAIL cmdline: iommu=pt:"

run python3 "$CHECK" --cmdline "$T/nonexistent"
check "an unreadable --cmdline exits 2" 2 "--cmdline"

# --- kernel config
run python3 "$CHECK" --kconfig "$T/good.config"
check "a good config passes" 0 "PASS kconfig: CONFIG_IOMMU_SUPPORT=y" \
	"PASS kconfig: CONFIG_IOMMU_DEFAULT_PASSTHROUGH is not set" \
	"INFO kconfig: CONFIG_DMA_RESTRICTED_POOL is not set" "SUMMARY dma-posture: PASS"

kconf passthrough '# CONFIG_IOMMU_DEFAULT_PASSTHROUGH is not set' 'CONFIG_IOMMU_DEFAULT_PASSTHROUGH=y'
run python3 "$CHECK" --kconfig "$T/passthrough.config"
check "CONFIG_IOMMU_DEFAULT_PASSTHROUGH=y fails" 1 "FAIL kconfig: CONFIG_IOMMU_DEFAULT_PASSTHROUGH=y"

kconf nosmmu 'CONFIG_ARM_SMMU_V3=y' '# CONFIG_ARM_SMMU_V3 is not set'
run python3 "$CHECK" --kconfig "$T/nosmmu.config"
check "# CONFIG_ARM_SMMU_V3 is not set fails" 1 "FAIL kconfig: CONFIG_ARM_SMMU_V3 is not set"

kconf smmu-m 'CONFIG_ARM_SMMU_V3=y' 'CONFIG_ARM_SMMU_V3=m'
run python3 "$CHECK" --kconfig "$T/smmu-m.config"
check "CONFIG_ARM_SMMU_V3=m fails" 1 "FAIL kconfig: CONFIG_ARM_SMMU_V3=m"

kconf noiommu 'CONFIG_IOMMU_SUPPORT=y' ''
run python3 "$CHECK" --kconfig "$T/noiommu.config"
check "an absent CONFIG_IOMMU_SUPPORT fails" 1 "FAIL kconfig: CONFIG_IOMMU_SUPPORT is not set"

# Lazy invalidation as the config's default (#309): it fails unless the
# command line overrides it with iommu.strict=1, the last one counting.
cat >"$T/lazy.config" <<'EOF'
CONFIG_IOMMU_SUPPORT=y
CONFIG_ARM_SMMU_V3=y
# CONFIG_IOMMU_DEFAULT_DMA_STRICT is not set
CONFIG_IOMMU_DEFAULT_DMA_LAZY=y
# CONFIG_IOMMU_DEFAULT_PASSTHROUGH is not set
EOF
run python3 "$CHECK" --kconfig "$T/lazy.config"
check "CONFIG_IOMMU_DEFAULT_DMA_LAZY=y with no command line fails" 1 \
	"FAIL dma-strict: lazy invalidation is the effective default: CONFIG_IOMMU_DEFAULT_DMA_STRICT is not set, CONFIG_IOMMU_DEFAULT_DMA_LAZY=y, no command line checked" \
	"SUMMARY dma-posture: FAIL"
run python3 "$CHECK" --kconfig "$T/lazy.config" --cmdline-string 'console=ttyLP0,115200 iommu.passthrough=0'
check "CONFIG_IOMMU_DEFAULT_DMA_LAZY=y with a command line not setting iommu.strict fails" 1 \
	"PASS cmdline:" "FAIL dma-strict: lazy invalidation is the effective default:" \
	"no iommu.strict on the command line"
run python3 "$CHECK" --kconfig "$T/lazy.config" --cmdline-string 'iommu.strict=0 iommu.strict=1'
check "CONFIG_IOMMU_DEFAULT_DMA_LAZY=y overridden by a last iommu.strict=1 is strict" 1 \
	"PASS dma-strict: strict invalidation: iommu.strict=1 on the command line" "FAIL cmdline: iommu.strict=0"
run python3 "$CHECK" --kconfig "$T/lazy.config" --cmdline-string 'iommu.strict=on'
check "CONFIG_IOMMU_DEFAULT_DMA_LAZY=y with iommu.strict=on passes" 0 \
	"PASS dma-strict: strict invalidation: iommu.strict=1 on the command line" "SUMMARY dma-posture: PASS"
run python3 "$CHECK" --kconfig "$T/lazy.config" --cmdline-string 'iommu.strict=1 iommu.strict=0'
check "CONFIG_IOMMU_DEFAULT_DMA_LAZY=y with a last iommu.strict=0 fails" 1 \
	"FAIL dma-strict: lazy invalidation is the effective default: iommu.strict=0 on the command line"
run python3 "$CHECK" --kconfig "$T/good.config" --cmdline-string 'iommu.strict=0'
check "CONFIG_IOMMU_DEFAULT_DMA_STRICT=y with iommu.strict=0 fails" 1 \
	"FAIL dma-strict: lazy invalidation is the effective default: iommu.strict=0 on the command line"
kconf nostrict 'CONFIG_IOMMU_DEFAULT_DMA_STRICT=y' '# CONFIG_IOMMU_DEFAULT_DMA_STRICT is not set'
run python3 "$CHECK" --kconfig "$T/nostrict.config"
check "neither DMA_STRICT nor DMA_LAZY set is lazy and fails" 1 "FAIL dma-strict: lazy invalidation"
run python3 "$CHECK" --kconfig "$T/good.config"
check "CONFIG_IOMMU_DEFAULT_DMA_STRICT=y is strict" 0 \
	"PASS dma-strict: strict invalidation: CONFIG_IOMMU_DEFAULT_DMA_STRICT=y, CONFIG_IOMMU_DEFAULT_DMA_LAZY is not set, no command line checked"

# Parameter names are case-sensitive in the kernel (parameq); only "-" and
# "_" are equivalent. IOMMU.STRICT=1 sets nothing, so the lazy default stands.
run python3 "$CHECK" --kconfig "$T/lazy.config" --cmdline-string 'IOMMU.STRICT=1'
check "CONFIG_IOMMU_DEFAULT_DMA_LAZY=y with IOMMU.STRICT=1 fails" 1 \
	"FAIL dma-strict: lazy invalidation is the effective default" "no iommu.strict on the command line"
run python3 "$CHECK" --kconfig "$T/lazy.config" --cmdline-string 'iommu.strict=1'
check "CONFIG_IOMMU_DEFAULT_DMA_LAZY=y with iommu.strict=1 passes" 0 \
	"PASS dma-strict: strict invalidation: iommu.strict=1 on the command line" "SUMMARY dma-posture: PASS"
run python3 "$CHECK" --cmdline-string 'IOMMU.PASSTHROUGH=1 Iommu.Strict=0 iommu=pt'
check "upper-case parameter names are not the kernel's parameters" 1 \
	"INFO cmdline: IOMMU.PASSTHROUGH=1" "INFO cmdline: Iommu.Strict=0" "FAIL cmdline: iommu=pt"
kconf lazy-hyphen 'CONFIG_IOMMU_DEFAULT_DMA_STRICT=y' '# CONFIG_IOMMU_DEFAULT_DMA_STRICT is not set'
run python3 "$CHECK" --kconfig "$T/lazy-hyphen.config" --cmdline-string 'arm-smmu-v3.disable-bypass=0 iommu.strict=1'
check "hyphen and underscore are one in a parameter name" 1 \
	"FAIL cmdline: arm-smmu-v3.disable-bypass=0" "PASS dma-strict: strict invalidation: iommu.strict=1 on the command line"

# The built-in command line (CONFIG_CMDLINE) is part of the kernel's command line.
printf '%s\n' 'CONFIG_CMDLINE="console=ttyLP0 iommu.strict=0"' >"$T/builtin-lazy.config"
while IFS= read -r line; do printf '%s\n' "$line"; done <"$T/good.config" >>"$T/builtin-lazy.config"
run python3 "$CHECK" --kconfig "$T/builtin-lazy.config" --cmdline-string 'iommu.strict=1'
check "a built-in iommu.strict=0 fails" 1 \
	"INFO cmdline-source: CONFIG_CMDLINE of --kconfig" "FAIL cmdline: iommu.strict=0" \
	"FAIL dma-strict: lazy invalidation is the effective default: iommu.strict=0 on the command line"
printf '%s\n' 'CONFIG_CMDLINE="iommu.strict=1"' 'CONFIG_CMDLINE_FROM_BOOTLOADER=y' >"$T/builtin-strict.config"
while IFS= read -r line; do printf '%s\n' "$line"; done <"$T/lazy.config" >>"$T/builtin-strict.config"
run python3 "$CHECK" --kconfig "$T/builtin-strict.config" --cmdline-string 'console=ttyLP0'
check "a built-in iommu.strict=1 the boot loader's command line replaces fails" 1 \
	"FAIL dma-strict: lazy invalidation is the effective default"
printf '%s\n' 'CONFIG_CMDLINE="iommu.strict=1"' 'CONFIG_CMDLINE_FORCE=y' >"$T/builtin-force.config"
while IFS= read -r line; do printf '%s\n' "$line"; done <"$T/lazy.config" >>"$T/builtin-force.config"
run python3 "$CHECK" --kconfig "$T/builtin-force.config" --cmdline-string 'console=ttyLP0'
check "a forced built-in iommu.strict=1 is strict" 0 \
	"PASS dma-strict: strict invalidation: iommu.strict=1 on the command line"
# CONFIG_CMDLINE_EXTEND appends the built-in line to the boot loader's: the joined line decides.
printf '%s\n' 'CONFIG_CMDLINE="iommu.strict=1"' 'CONFIG_CMDLINE_EXTEND=y' >"$T/builtin-extend.config"
while IFS= read -r line; do printf '%s\n' "$line"; done <"$T/lazy.config" >>"$T/builtin-extend.config"
run python3 "$CHECK" --kconfig "$T/builtin-extend.config" --cmdline-string 'console=ttyLP0'
check "an appended built-in iommu.strict=1 is strict" 0 \
	"PASS dma-strict: strict invalidation: iommu.strict=1 on the command line"
run python3 "$CHECK" --kconfig "$T/builtin-extend.config" --cmdline-string 'console=ttyLP0 -- iommu.strict=1'
check "an appended built-in iommu.strict=1 after the boot loader's -- goes to init and fails" 1 \
	"INFO cmdline-extend: CONFIG_CMDLINE's iommu.strict does not reach the kernel" \
	"FAIL dma-strict: lazy invalidation is the effective default"
run python3 "$CHECK" --kconfig "$T/builtin-extend.config" --cmdline-string 'console=ttyLP0 dyndbg="file'
check "an appended built-in iommu.strict=1 after the boot loader's open quote exits 2" 2 \
	"kernel command line: unterminated double quote"
pad=
while [ ${#pad} -lt 2040 ]; do pad=${pad}0123456789; done
run python3 "$CHECK" --kconfig "$T/builtin-extend.config" --cmdline-string "console=ttyLP0 pad=$pad"
check "an appended built-in iommu.strict=1 past the 2048-byte buffer fails" 1 \
	"INFO cmdline-extend: CONFIG_CMDLINE's iommu.strict does not reach the kernel" \
	"FAIL dma-strict: lazy invalidation is the effective default"
run python3 "$CHECK" --kconfig "$T/builtin-extend.config"
check "an appended built-in iommu.strict=1 with no boot loader line checked fails" 1 \
	"INFO cmdline-extend: CONFIG_CMDLINE's iommu.strict is not counted" \
	"FAIL dma-strict: lazy invalidation is the effective default"

kconf garbled 'CONFIG_NR_CPUS=512' 'CONFIG_NR_CPUS 512'
run python3 "$CHECK" --kconfig "$T/garbled.config"
check "a garbled kconfig line exits 2" 2 "garbled.config:5: not a kernel config line"

run python3 "$CHECK" --kconfig "$T/nonexistent.config"
check "an unreadable --kconfig exits 2" 2 "--kconfig"

# --- flattened device tree (--dtb)
# mkdtb.py <dir> <out>: writes the tree under <dir> as an FDT version 17 blob.
cat >"$T/mkdtb.py" <<'EOF'
import os
import struct
import sys

src, out = sys.argv[1], sys.argv[2]
strings = bytearray()
offsets = {}


def name_off(name):
    if name not in offsets:
        offsets[name] = len(strings)
        strings.extend(name.encode() + b"\0")
    return offsets[name]


def pad(b):
    return b + b"\0" * (-len(b) % 4)


def node(path, name):
    body = struct.pack(">I", 1) + pad(name.encode() + b"\0")
    entries = sorted(os.listdir(path))
    for e in entries:
        full = os.path.join(path, e)
        if os.path.isfile(full):
            data = open(full, "rb").read()
            body += struct.pack(">III", 3, len(data), name_off(e)) + pad(data)
    for e in entries:
        full = os.path.join(path, e)
        if os.path.isdir(full):
            body += node(full, e)
    return body + struct.pack(">I", 2)


struct_block = node(src, "") + struct.pack(">I", 9)
rsv = b"\0" * 16
off_rsv = 40
off_struct = off_rsv + len(rsv)
off_strings = off_struct + len(struct_block)
total = off_strings + len(strings)
header = struct.pack(">10I", 0xD00DFEED, total, off_struct, off_strings, off_rsv, 17, 16, 0, len(strings), len(struct_block))
with open(out, "wb") as f:
    f.write(header + rsv + struct_block + bytes(strings))
EOF

python3 -I "$T/mkdtb.py" "$T/good" "$T/good.dtb"
run python3 "$CHECK" --dtb "$T/good.dtb" --kconfig "$T/good.config"
check "a good blob and config pass as the same tree does as a directory" 0 \
	"PASS dt-smmu: /soc/iommu@490d0000 (arm,smmu-v3) is enabled" \
	"PASS dt-master: /soc/pcie@4c300000 (PCIe host controller)" \
	"PASS dt-master: /soc/netc/pcie@4ca00000/ethernet@8,0 (ENETC function): behind an enabled arm,smmu-v3 by its requester ID" \
	"PASS dt-master: /soc/usb@4c200000 (USB controller): behind an enabled arm,smmu-v3 by iommus" \
	"INFO cmdline-source: /chosen/bootargs of --dtb" "SUMMARY dma-posture: PASS"

python3 -I "$T/mkdtb.py" "$T/smmu-off" "$T/smmu-off.dtb"
run python3 "$CHECK" --dtb "$T/smmu-off.dtb"
check "a blob with the SMMU disabled fails the same checks" 1 \
	"FAIL dt-smmu: /soc/iommu@490d0000 (arm,smmu-v3) is disabled" "SUMMARY dma-posture: FAIL"

python3 -I "$T/mkdtb.py" "$T/netc-two-unmapped" "$T/netc-two-unmapped.dtb"
run python3 "$CHECK" --dtb "$T/netc-two-unmapped.dtb" --open-function "$RCEC"
check "--open-function on a blob: INFO open on the listed function, FAIL on the other" 1 \
	"INFO open dt-master: /soc/netc/pcie@4ca00000 (NETC bus): requester ID 0x8 of $RCEC" \
	"FAIL dt-master: /soc/netc/pcie@4ca00000 (NETC bus): requester ID 0xc0 of $PTP"
run python3 "$CHECK" --dtb "$T/netc-two-unmapped.dtb" --open-function "$RCEC" --open-function "$PTP"
check "--open-function on a blob naming both passes" 0 "SUMMARY dma-posture: PASS"

printf 'not a device tree blob, only text that is long enough to hold an FDT header\n' >"$T/bad.dtb"
run python3 "$CHECK" --dtb "$T/bad.dtb"
check "a file that is not a blob exits 2" 2 "--dtb $T/bad.dtb: bad magic"

run python3 "$CHECK" --dtb "$T/missing.dtb"
check "a missing blob exits 2" 2 "--dtb $T/missing.dtb:"

run python3 "$CHECK" --dtb "$T/good.dtb" --dt-dir "$T/good"
check "--dtb with --dt-dir exits 2" 2 "not allowed with argument"

# The FDT parser is loaded from next to the script. A copy of the script in a scratch
# directory finds no parser, or one that raises: both are an input error, not a traceback.
one_line_no_traceback() {
	[[ $1 != *Traceback* && $1 != *$'\n'* ]]
}
mkdir -p "$T/noparser" "$T/badparser"
cp "$CHECK" "$T/noparser/dma-posture-check.py"
cp "$CHECK" "$T/badparser/dma-posture-check.py"
printf 'raise RuntimeError("parser broke on load")\n' >"$T/badparser/dtb-secure-window-check.py"

run python3 "$T/noparser/dma-posture-check.py" --dtb "$T/good.dtb"
check "an unreadable FDT parser exits 2 naming the parser" 2 \
	"cannot load the FDT parser $T/noparser/dtb-secure-window-check.py"
expect "an unreadable FDT parser prints no traceback" one_line_no_traceback "$OUT"

run python3 "$T/badparser/dma-posture-check.py" --dtb "$T/good.dtb"
check "an FDT parser that raises on load exits 2 naming the parser" 2 \
	"cannot load the FDT parser $T/badparser/dtb-secure-window-check.py: parser broke on load"
expect "an FDT parser that raises prints no traceback" one_line_no_traceback "$OUT"

# --- usage
run python3 "$CHECK"
check "no input exits 2" 2 "give at least one of"

run python3 "$CHECK" --frobnicate
check "an unknown option exits 2" 2 "unrecognized arguments: --frobnicate"

run python3 "$CHECK" --cmdline "$T/cmdline" --cmdline-string x
check "--cmdline with --cmdline-string exits 2" 2 "not both"

run python3 "$CHECK" --list-masters
check "--list-masters prints the master table" 0 "PCIe host controller [host]" "NETC bus [host]" \
	"ENETC function [device]" "USB controller [device]"

run python3 "$CHECK" --help
check "--help prints usage" 0 "--dt-dir DIR" "--dtb FILE" "--kconfig FILE"

finish

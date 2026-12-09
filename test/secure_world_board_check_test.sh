#!/usr/bin/env bash
# scripts/secure-world-board-check.sh and scripts/secure-world-board-capture.sh
# (#377 slice 8, docs/secure-world/board-check.md): step (c)'s verdicts from a
# capture directory, and the capture script run on a scratch --root with a stub
# PATH. Every capture, device tree and blob is written here at run time; the
# version tokens and the window come from the lock this test reads. No board,
# no network, no dtc.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

HOST="$ROOT/scripts/secure-world-board-check.sh"
CAP="$ROOT/scripts/secure-world-board-capture.sh"
LOCK="$ROOT/secure-world/bsp.lock"
T=$(cd "$TMP_ROOT" && pwd -P)

declare -A pin
while IFS='=' read -r name value; do
	case "$name" in
	LF_RELEASE | TFA_TAG | TFA_COMMIT | OPTEE_COMMIT | SM_SECURE_BASE | SM_SECURE_END) pin[$name]=$value ;;
	esac
done <"$LOCK"
for name in LF_RELEASE TFA_TAG TFA_COMMIT OPTEE_COMMIT SM_SECURE_BASE SM_SECURE_END; do
	[ -n "${pin[$name]:-}" ] || {
		echo "FAIL the lock names $name"
		exit 1
	}
done
WBASE=$(printf '0x%x' "${pin[SM_SECURE_BASE]}")
WSIZE=$(printf '0x%x' $((pin[SM_SECURE_END] - pin[SM_SECURE_BASE] + 1)))

# mkfdt.py <dir> <dtb>: one tree from a spec on stdin, written both as a
# directory laid out as /sys/firmware/devicetree/base and as an FDT v17 blob.
# One node per line: PATH;prop=TYPE:VALUE;... with TYPE s (strings, '|'
# between), c (32-bit big-endian cells, ',' between) or e (empty); prop=-
# drops a property, a line '!PATH' drops the node. Later lines override.
cat >"$T/mkfdt.py" <<'EOF'
import os
import struct
import sys

root = {"props": {}, "kids": {}}


def find(path, make=True):
    node = root
    for part in [p for p in path.split("/") if p]:
        if part not in node["kids"]:
            if not make:
                return None, None
            node["kids"][part] = {"props": {}, "kids": {}}
        parent, node = node, node["kids"][part]
    return node, None


for line in sys.stdin.read().splitlines():
    if not line.strip():
        continue
    if line.startswith("!"):
        parts = [p for p in line[1:].split("/") if p]
        parent, _ = find("/".join(parts[:-1]), make=False)
        if parent is not None:
            parent["kids"].pop(parts[-1], None)
        continue
    path, *props = line.split(";")
    node, _ = find(path)
    for prop in props:
        name, _, spec = prop.partition("=")
        if spec == "-":
            node["props"].pop(name, None)
            continue
        kind, _, value = spec.partition(":")
        if kind == "s":
            data = b"".join(s.encode() + b"\0" for s in value.split("|"))
        elif kind == "c":
            data = b"".join(struct.pack(">I", int(c, 0)) for c in value.split(","))
        elif kind == "e":
            data = b""
        else:
            sys.exit(f"mkfdt: bad type in {prop!r}")
        node["props"][name] = data


def write_dir(node, d):
    os.makedirs(d, exist_ok=True)
    for name, data in node["props"].items():
        with open(os.path.join(d, name), "wb") as out:
            out.write(data)
    for name, kid in node["kids"].items():
        write_dir(kid, os.path.join(d, name))


strings, offsets, body = bytearray(), {}, bytearray()


def pad():
    while len(body) % 4:
        body.append(0)


def emit(name, node):
    body.extend(struct.pack(">I", 1) + name.encode() + b"\0")
    pad()
    for prop, data in node["props"].items():
        if prop not in offsets:
            offsets[prop] = len(strings)
            strings.extend(prop.encode() + b"\0")
        body.extend(struct.pack(">III", 3, len(data), offsets[prop]) + data)
        pad()
    for kid_name, kid in node["kids"].items():
        emit(kid_name, kid)
    body.extend(struct.pack(">I", 2))


write_dir(root, sys.argv[1])
emit("", root)
body.extend(struct.pack(">I", 9))
off_struct = 40 + 16
off_strings = off_struct + len(body)
total = off_strings + len(strings)
header = struct.pack(">10I", 0xD00DFEED, total, off_struct, off_strings, 40, 17, 16, 0, len(strings), len(body))
with open(sys.argv[2], "wb") as out:
    out.write(header + bytes(16) + bytes(body) + bytes(strings))
EOF

# The board tree: one 2 GiB /memory, the lock's window reserved no-map, the CMA
# pool above it, the console at 0x44380000, an enabled SMMUv3 in front of the
# PCIe, NETC and USB masters, and a clean /chosen/bootargs.
GOOD="/;#address-cells=c:2;#size-cells=c:2;compatible=s:test,board
/chosen;stdout-path=s:serial0:115200n8;bootargs=s:console=ttyLP0,115200 root=/dev/mmcblk0p2 rootwait
/aliases;serial0=s:/soc/serial@44380000
/memory@80000000;device_type=s:memory;reg=c:0,0x80000000,0,0x80000000
/reserved-memory;#address-cells=c:2;#size-cells=c:2;ranges=e
/reserved-memory/secure@${WBASE#0x};reg=c:0,$WBASE,0,$WSIZE;no-map=e
/reserved-memory/linux,cma;compatible=s:shared-dma-pool;reusable=e;size=c:0,0x10000000;alignment=c:0,0x2000;linux,cma-default=e;alloc-ranges=c:0,0xC0000000,0,0x30000000
/firmware/optee;compatible=s:linaro,optee-tz;method=s:smc
/soc;#address-cells=c:1;#size-cells=c:1;ranges=e
/soc/serial@44380000;compatible=s:fsl,imx95-lpuart;reg=c:0x44380000,0x1000;status=s:okay
/soc/iommu@490d0000;compatible=s:arm,smmu-v3;phandle=c:1;#iommu-cells=c:1
/soc/pcie@4c300000;compatible=s:fsl,imx95-pcie;device_type=s:pci;iommu-map=c:0,1,0x10,1,0x100,1,0x11,7;iommu-map-mask=c:0x1ff;status=s:okay
/soc/pcie@4c380000;compatible=s:fsl,imx95-pcie;device_type=s:pci;iommu-map=c:0,1,0x18,1,0x100,1,0x19,7;iommu-map-mask=c:0x1ff;status=s:okay
/soc/netc/pcie@4ca00000;compatible=s:pci-host-ecam-generic;device_type=s:pci;#address-cells=c:3;#size-cells=c:2;iommu-map=c:0,1,0x20,1,0x40,1,0x23,1
/soc/netc/pcie@4ca00000/ethernet@0,0;compatible=s:pci1131,e101;reg=c:0,0,0,0,0;status=s:okay
/soc/netc/pcie@4ca00000/ethernet@8,0;compatible=s:pci1131,e101;reg=c:0x4000,0,0,0,0;status=s:okay
/soc/usb@4c200000;compatible=s:fsl,imx95-usb|fsl,imx7d-usb;iommus=c:1,0xf"

CMDLINE="console=ttyLP0,115200 root=/dev/mmcblk0p2 rootwait"
BL31="NOTICE:  BL31: v2.14.0(release):${pin[TFA_TAG]}"
BOARD_LINE="optee-board: PLATFORM=imx-mx95evk ddr-size=0x80000000 console-uart=0x44380000 nsec-shm=0x8E000000-0x8E1FFFFF (console-uart from UART1_BASE in core/arch/arm/plat-imx/registers/imx95.h)"
DMESG_BOOT="[    0.000000] Booting Linux on physical CPU 0x0000000000 [0x412fd050]"
DMESG_REV="[    1.000100] optee: revision 4.10 (${pin[OPTEE_COMMIT]:0:16})"
DMESG=$(printf '%s\n' "$DMESG_BOOT" "$DMESG_REV" "[    1.000200] optee: initialized driver")

# A BL31 build string naming a commit that is not TFA_COMMIT.
other=deadbee
[[ "${pin[TFA_COMMIT]}" != "$other"* ]] || other=0badc0d

# capture <name> [key=value...]: a capture directory $T/<name> as the capture
# script writes it, plus boot.log and build-info.txt. Keys: tree (extra spec
# lines), cmdline, bl31, board (the optee-board line; - leaves build-info.txt
# out), dmesg (the kernel log; empty writes an empty dmesg.txt), drop (a file to
# leave out).
capture() {
	local name=$1 tree="" cmdline=$CMDLINE bl31=$BL31 board=$BOARD_LINE dmesg=$DMESG drop="" kv
	shift
	for kv in "$@"; do
		case "$kv" in
		tree=*) tree=${kv#tree=} ;;
		dmesg=*) dmesg=${kv#dmesg=} ;;
		cmdline=*) cmdline=${kv#cmdline=} ;;
		bl31=*) bl31=${kv#bl31=} ;;
		board=*) board=${kv#board=} ;;
		drop=*) drop=${kv#drop=} ;;
		esac
	done
	local d="$T/$name"
	mkdir -p "$d"
	printf '%s\n%s\n' "$GOOD" "$tree" | python3 -I "$T/mkfdt.py" "$d/devicetree" "$d/fdt" || fail "mkfdt: $name"
	printf '%s\n' "$cmdline" >"$d/cmdline"
	printf '%s\n' "CONFIG_IOMMU_SUPPORT=y" "CONFIG_ARM_SMMU_V3=y" "CONFIG_IOMMU_DEFAULT_DMA_STRICT=y" \
		"# CONFIG_IOMMU_DEFAULT_DMA_LAZY is not set" "# CONFIG_IOMMU_DEFAULT_PASSTHROUGH is not set" |
		gzip -c >"$d/config.gz"
	if [ -n "$dmesg" ]; then printf '%s\n' "$dmesg"; fi >"$d/dmesg.txt"
	printf '%s\n' "$bl31" "NOTICE:  BL31: Built : 00:00:00, Jan  1 1970" \
		"I/TC: OP-TEE version: ${pin[LF_RELEASE]} (gcc version 15.2.1) #1 aarch64" \
		"I/TC: Primary CPU initializing" \
		"[    0.000000] Booting Linux on physical CPU 0x0000000000 [0x412fd050]" \
		"[    1.000100] optee: revision 4.10 (${pin[OPTEE_COMMIT]:0:16})" \
		"[    1.000200] optee: initialized driver" >"$d/boot.log"
	printf '%s\n' "\$ ls -l /dev/tee0 /dev/teepriv0 /dev/tpmrm0" \
		"crw-rw---- 1 root teeclnt 247,  0 Jan  1 00:00 /dev/tee0" \
		"crw-rw---- 1 root tee     247, 16 Jan  1 00:00 /dev/teepriv0" \
		"crw-rw---- 1 tss  tss     253, 65536 Jan  1 00:00 /dev/tpmrm0" "exit status: 0" \
		"\$ pkcs11-tool --module /usr/lib/libckteec.so.0 --list-slots" "Available slots:" \
		"Slot 0 (0x0): OP-TEE PKCS11 TA - TEE UUID fd02c9da-306c-48c7-a49c-bbd827ae86ee" "exit status: 0" \
		"\$ tpm2_getrandom -T device:/dev/tpmrm0 --hex 16" "0123456789abcdef0123456789abcdef" "exit status: 0" \
		"\$ tpm2_getcap -T device:/dev/tpmrm0 properties-fixed" "TPM2_PT_FAMILY_INDICATOR:" "exit status: 0" \
		>"$d/runtime.txt"
	[ "$board" = - ] || printf '%s\n' "bl31.bin sha256=0" "$board" >"$d/build-info.txt"
	[ -z "$drop" ] || rm -rf "${d:?}/$drop"
}

board() { run bash "$HOST" --lock "$LOCK" "$T/$1"; }

# --- the host check
capture good
board good
check "a good capture passes" 0 "PASS bl31-version:" "PASS ftpm-device:" "PASS board-fit:" \
	"--- dmesg" "PASS optee-driver-revision:" \
	"bootlog=PASS dmesg=PASS window-tree=PASS window-blob=PASS dma-tree=PASS dma-blob=PASS board-fit=PASS" \
	"SUMMARY secure-world-board: PASS"

capture dmesgnoinit dmesg="$(printf '%s\n' "$DMESG_BOOT" "$DMESG_REV")"
board dmesgnoinit
check "a dmesg.txt without the driver's init line fails" 1 "FAIL optee-driver: no 'optee: initialized driver' line" \
	"bootlog=PASS dmesg=FAIL" "SUMMARY secure-world-board: FAIL"

capture dmesgnorev dmesg="$(printf '%s\n' "$DMESG_BOOT" "[    1.000200] optee: initialized driver")"
board dmesgnorev
check "a dmesg.txt without the driver's revision line fails" 1 "FAIL optee-driver-revision:" "dmesg=FAIL" \
	"SUMMARY secure-world-board: FAIL"

capture dmesgnoid dmesg="$(printf '%s\n' "$DMESG_BOOT" "[    1.000100] optee: revision 4.10" \
	"[    1.000200] optee: initialized driver")"
board dmesgnoid
check "a dmesg.txt revision line without a build id fails" 1 \
	"FAIL optee-driver-revision: driver revision 4.10 names no commit (no build id)" "bootlog=PASS dmesg=FAIL" \
	"SUMMARY secure-world-board: FAIL"

capture nodmesg drop=dmesg.txt
board nodmesg
check "a missing dmesg.txt exits 2" 2 "secure-world-board-check: missing $T/nodmesg/dmesg.txt"

capture emptydmesg dmesg=
board emptydmesg
check "an empty dmesg.txt exits 2" 2 "is empty" "dmesg=ERROR" "SUMMARY secure-world-board: ERROR"

capture nobuildinfo board=-
board nobuildinfo
check "no build-info.txt: board-fit is a SKIP" 0 "SKIP board-fit: no build-info.txt" \
	"board-fit=SKIP" "SUMMARY secure-world-board: PASS"

capture otherbl31 bl31="NOTICE:  BL31: v2.14.0(release):v2.14-1-g$other"
board otherbl31
check "a BL31 banner of another commit fails" 1 "FAIL bl31-version:" "bootlog=FAIL" \
	"SUMMARY secure-world-board: FAIL"

capture uncovered tree="!/reserved-memory/secure@${WBASE#0x}"
board uncovered
check "a live tree with the window uncovered fails" 1 "window-tree=FAIL" "window-blob=FAIL" \
	"SUMMARY secure-world-board: FAIL"

capture nosmmu tree="/soc/iommu@490d0000;status=s:disabled"
board nosmmu
check "a live tree with the SMMU disabled fails" 1 "dma-tree=FAIL" "dma-blob=FAIL" \
	"SUMMARY secure-world-board: FAIL"

capture passthrough cmdline="$CMDLINE iommu.passthrough=1"
board passthrough
check "a command line with iommu.passthrough=1 fails" 1 "dma-tree=FAIL" \
	"SUMMARY secure-world-board: FAIL"

capture smallddr board="${BOARD_LINE/ddr-size=0x80000000/ddr-size=0x40000000}"
board smallddr
check "a /memory size unlike the optee-board line fails" 1 \
	"FAIL board-fit: live /memory 0x80000000 bytes, optee-board ddr-size 0x40000000" "board-fit=FAIL" \
	"SUMMARY secure-world-board: FAIL"

capture otheruart board="${BOARD_LINE/console-uart=0x44380000/console-uart=0x42570000}"
board otheruart
check "a console unlike the optee-board line fails" 1 "FAIL board-fit:" "console 0x44380000" "board-fit=FAIL"

# Linux and the devicetree specification default a missing root #address-cells
# differently, so /memory cannot be read: an error, never a PASS.
capture noaddrcells tree="/;#address-cells=-"
board noaddrcells
check "a root without #address-cells: board-fit is an error" 2 "/ has no #address-cells" "board-fit=ERROR"

# A disabled /memory node is not memory Linux uses.
capture offmemory tree="/memory@100000000;device_type=s:memory;reg=c:1,0,0,0x80000000;status=s:disabled"
board offmemory
check "a disabled /memory node is not counted" 0 "PASS board-fit: live /memory 0x80000000 bytes" \
	"board-fit=PASS" "SUMMARY secure-world-board: PASS"

capture nocmdline drop=cmdline
board nocmdline
check "a missing file exits 2" 2 "secure-world-board-check: missing $T/nocmdline/cmdline"
capture noboot drop=boot.log
board noboot
check "a missing boot.log exits 2" 2 "missing $T/noboot/boot.log"
capture nofdt drop=fdt
board nofdt
check "a missing blob exits 2" 2 "missing $T/nofdt/fdt"
run bash "$HOST"
check "no capture directory is a usage error" 2 "usage: secure-world-board-check.sh"
capture noboardline board="PLATFORM=imx-mx95evk"
board noboardline
check "build-info.txt without an optee-board line exits 2" 2 "no optee-board: line"

# --- the capture script, on a scratch root with a stub PATH
SR="$T/root"
mkdir -p "$SR/proc" "$SR/sys/firmware" "$SR/dev" "$SR/usr/lib" "$T/tmpfs-work" "$T/disk-work" \
	"$T/tee-tmpfs" "$T/tee-disk"
printf '%s\n' "$GOOD" | python3 -I "$T/mkfdt.py" "$SR/sys/firmware/devicetree/base" "$SR/sys/firmware/fdt" ||
	fail "mkfdt: scratch root"
printf '%s\n' "$CMDLINE" >"$SR/proc/cmdline"
printf '%s\n' "CONFIG_ARM_SMMU_V3=y" | gzip -c >"$SR/proc/config.gz"
: >"$SR/dev/tee0"
: >"$SR/dev/teepriv0"
: >"$SR/dev/tpmrm0"
: >"$SR/usr/lib/libckteec.so.0"
printf '%s\n' "/dev/root / ext4 rw,relatime 0 0" "proc /proc proc rw 0 0" \
	"tmpfs $T/tmpfs-work tmpfs rw,nosuid 0 0" "tmpfs $T/tee-tmpfs tmpfs rw 0 0" >"$SR/proc/mounts"
# The booted build's build-info.txt as --build-info reads it under --root: an
# image with the fTPM NV store on the REE FS, one with it on RPMB, and one that
# records no ftpm-nv: line.
mkdir -p "$SR/run"
printf '%s\n' "bl31.bin sha256=0" "ftpm-nv: reefs (TRUSTED_IMX95_FTPM_NV; CFG_REE_FS=y CFG_RPMB_FS=n)" \
	>"$SR/run/bi-reefs.txt"
printf '%s\n' "bl31.bin sha256=0" \
	"ftpm-nv: rpmb (TRUSTED_IMX95_FTPM_NV; CFG_REE_FS=y CFG_RPMB_FS=y CFG_RPMB_WRITE_KEY=n CFG_RPMB_TESTKEY=n)" \
	>"$SR/run/bi-rpmb.txt"
printf '%s\n' "bl31.bin sha256=0" "$BOARD_LINE" >"$SR/run/bi-none.txt"

# The stub PATH: the tools the script may call (logged, then the real tool or
# a canned answer), and traps for the commands it must never call.
STUBS="$T/stubs"
CALLS="$T/calls.log"
mkdir -p "$STUBS"
for tool in mkdir cp ls tar rm; do
	real=$(command -v "$tool") || {
		fail "no $tool on the host"
		continue
	}
	printf '#!%s\necho "%s $*" >>"%s"\nexec "%s" "$@"\n' "$BASH" "$tool" "$CALLS" "$real" >"$STUBS/$tool"
done
canned() { printf '#!%s\necho "%s $*" >>"%s"\nprintf "%%s\\n" %s\n' "$BASH" "$1" "$CALLS" "$2" >"$STUBS/$1"; }
canned dmesg "'[    0.000000] Booting Linux on physical CPU 0x0' '[    1.000200] optee: initialized driver'"
canned pkcs11-tool "'Available slots:' 'Slot 0 (0x0): OP-TEE PKCS11 TA - TEE UUID fd02c9da-306c-48c7-a49c-bbd827ae86ee'"
canned tpm2_getrandom "0123456789abcdef"
canned tpm2_getcap "'TPM2_PT_FAMILY_INDICATOR:'"
for trap_cmd in xtest tee-supplicant tpm2_startup tpm2_clear tpm2_nvdefine tpm2_nvwrite tpm2_createprimary \
	tpm2_evictcontrol cat dd mount umount sync; do
	canned "$trap_cmd" "trap"
done
chmod +x "$STUBS"/*
SH=$(command -v sh)

# capture_run <tar> [args...]: the capture script with PATH set to the stubs.
capture_run() {
	local tarfile=$1
	shift
	: >"$CALLS"
	RC=0
	env -i PATH="$STUBS" "$SH" "$CAP" --root "$SR" "$@" >"$tarfile" 2>"$T/cap.err" || RC=$?
	OUT=$(<"$T/cap.err")
}
# called: the command names the last capture called, one per line.
called() { local c _; while read -r c _; do echo "$c"; done <"$CALLS"; }
only_calls() {
	local c ok
	for c in $(called); do
		ok=
		for allowed in "$@"; do [ "$c" = "$allowed" ] && ok=1; done
		[ -n "$ok" ] || return 1
	done
}
listing() { (cd "$1" && find . | LC_ALL=C sort); }

listing "$SR" >"$T/root.before"
capture_run "$T/plain.tar" --work "$T/tmpfs-work"
check "the capture without --ta exits 0" 0
mkdir -p "$T/x1"
tar -C "$T/x1" -xf "$T/plain.tar" || fail "the capture's tar stream does not unpack"
C="$T/x1/secure-world-capture"
expect "the tar holds the kernel log" grep -q "optee: initialized driver" "$C/dmesg.txt"
expect "the tar holds /proc/cmdline" cmp -s "$SR/proc/cmdline" "$C/cmdline"
expect "the tar holds /proc/config.gz" cmp -s "$SR/proc/config.gz" "$C/config.gz"
expect "the tar holds /sys/firmware/fdt" cmp -s "$SR/sys/firmware/fdt" "$C/fdt"
expect "the tar holds /sys/firmware/devicetree/base" diff -r "$SR/sys/firmware/devicetree/base" "$C/devicetree"
expect "the transcript lists the three device nodes" grep -q "^\\\$ ls -l $SR/dev/tee0 $SR/dev/teepriv0 $SR/dev/tpmrm0\$" \
	"$C/runtime.txt"
expect "the transcript records the listing's exit status" grep -q "^exit status: 0\$" "$C/runtime.txt"
listing "$SR" >"$T/root.after"
expect "nothing is left in the scratch root" cmp -s "$T/root.before" "$T/root.after"
expect "nothing is left in the working directory's parent" test -z "$(ls -A "$T/tmpfs-work")"
expect "no command outside the read list is called" only_calls mkdir cp ls tar rm dmesg
# shellcheck disable=SC2016 # $1 expands in the child shell
expect "no trusted-application command without --ta" \
	bash -c '! grep -q -e "^pkcs11-tool" -e "^tpm2_" -e "^xtest" "$1"' _ "$CALLS"

capture_run "$T/disk.tar" --work "$T/disk-work"
check "a working directory not on tmpfs is refused" 2 "not on tmpfs"
expect "the refusal writes no tar stream" test ! -s "$T/disk.tar"
expect "the refusal leaves nothing behind" test -z "$(ls -A "$T/disk-work")"

capture_run "$T/tadisk.tar" --work "$T/tmpfs-work" --ta --tee-storage "$T/tee-disk" --build-info /run/bi-reefs.txt
check "--ta is refused when the storage directory is not on tmpfs" 2 "--ta" "not on tmpfs"
# shellcheck disable=SC2016 # $1 expands in the child shell
expect "the --ta refusal calls no trusted-application command" \
	bash -c '! grep -q -e "^pkcs11-tool" -e "^tpm2_" "$1"' _ "$CALLS"
expect "the --ta refusal writes no tar stream" test ! -s "$T/tadisk.tar"

# ta_refused <name> <tar> <message...>: the last capture was a --ta refusal with
# the messages, called no trusted-application command and wrote no tar stream.
ta_refused() {
	local name=$1 tarfile=$2
	shift 2
	check "$name" 2 "$@"
	# shellcheck disable=SC2016 # $1 expands in the child shell
	expect "$name: no trusted-application command" \
		bash -c '! grep -q -e "^pkcs11-tool" -e "^tpm2_" -e "^xtest" "$1"' _ "$CALLS"
	expect "$name: no tar stream" test ! -s "$tarfile"
	expect "$name: nothing left behind" test -z "$(ls -A "$T/tmpfs-work")"
}
capture_run "$T/tarpmb.tar" --work "$T/tmpfs-work" --ta --tee-storage "$T/tee-tmpfs" --build-info /run/bi-rpmb.txt
ta_refused "--ta is refused on an image whose fTPM NV store is RPMB" "$T/tarpmb.tar" "--ta" "ftpm-nv: rpmb"
capture_run "$T/tanobi.tar" --work "$T/tmpfs-work" --ta --tee-storage "$T/tee-tmpfs"
ta_refused "--ta without --build-info is refused" "$T/tanobi.tar" "--ta" "build-info"
capture_run "$T/tagone.tar" --work "$T/tmpfs-work" --ta --tee-storage "$T/tee-tmpfs" --build-info /run/absent.txt
ta_refused "--ta with an unreadable build-info.txt is refused" "$T/tagone.tar" "--ta" "cannot read $SR/run/absent.txt"
capture_run "$T/tanoline.tar" --work "$T/tmpfs-work" --ta --tee-storage "$T/tee-tmpfs" --build-info /run/bi-none.txt
ta_refused "--ta on a build-info.txt without an ftpm-nv: line is refused" "$T/tanoline.tar" "--ta" "no ftpm-nv: line"

capture_run "$T/plainrpmb.tar" --work "$T/tmpfs-work" --build-info /run/bi-rpmb.txt
check "without --ta an RPMB image still captures" 0
expect "without --ta an RPMB image calls the read list only" only_calls mkdir cp ls tar rm dmesg
expect "without --ta an RPMB image writes the tar stream" test -s "$T/plainrpmb.tar"

capture_run "$T/ta.tar" --work "$T/tmpfs-work" --ta --tee-storage "$T/tee-tmpfs" --build-info /run/bi-reefs.txt
check "--ta with the storage on tmpfs and ftpm-nv: reefs exits 0" 0
mkdir -p "$T/x2"
tar -C "$T/x2" -xf "$T/ta.tar" || fail "the --ta tar stream does not unpack"
expect "--ta lists the PKCS#11 slots" grep -q "^\\\$ pkcs11-tool .*--list-slots\$" "$T/x2/secure-world-capture/runtime.txt"
expect "--ta reads random bytes and a capability" grep -q "^\\\$ tpm2_getcap " "$T/x2/secure-world-capture/runtime.txt"
expect "--ta calls only the read list" only_calls mkdir cp ls tar rm dmesg pkcs11-tool tpm2_getrandom tpm2_getcap
# shellcheck disable=SC2016 # $1 expands in the child shell
expect "--ta runs pkcs11-tool with --list-slots only" \
	bash -c '! grep "^pkcs11-tool" "$1" | grep -q -v -e "--list-slots\$"' _ "$CALLS"
expect "--ta leaves nothing behind" test -z "$(ls -A "$T/tmpfs-work")"
capture_run "$T/usage.tar" --work "$T/tmpfs-work" --bogus
check "an unknown option is a usage error" 2 "usage:"

finish

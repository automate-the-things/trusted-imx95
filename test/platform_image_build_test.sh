#!/usr/bin/env bash
# Offline checks of scripts/platform-image-build.sh (provisional default,
# issue #14): a stub fetcher and a stub bitbake on
# PATH, in a mktemp dir outside the clone. No network, no Yocto.
set -euo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
export LC_ALL=C

script=$ROOT/scripts/platform-image-build.sh
want=$(sed -n 's/^machine=//p' "$ROOT/platform-image/manifest.lock")
expect "the lock names a machine" test -n "$want"

tmp=$TMP_ROOT
real_bash=$(command -v bash)
BB_INIT=$(sed -n 's/^INIT_MANAGER[[:space:]]*=[[:space:]]*"\(.*\)"[[:space:]]*$/\1/p' "$ROOT/platform-image/conf/distro/trusted-imx95.conf" | sed -n '$p')
export BB_INIT
hosttools="gcc g++ make git python3 tar xz bzip2 patch perl unzip wget diffstat chrpath gawk cpio file socat zstd lz4c"

# A PATH with only the tools the script uses; the host tools are stubs.
tools=$tmp/tools
stub=$tmp/stub
mkdir -p "$tools" "$stub"
for t in env sed cp mkdir dirname basename cat rm rmdir git date dd sha256sum ln sh head od tail wc; do
	ln -s "$(command -v "$t")" "$tools/$t"
done
for t in $hosttools; do
	[ "$t" != git ] || continue # the real git (in $tools) records the checkout
	if [ "$t" = python3 ]; then # the real one: the device-tree gate runs it
		printf '#!/bin/sh\nexec "%s" "$@"\n' "$(command -v python3)" >"$stub/$t"
	else
		printf '#!/bin/sh\nexit 0\n' >"$stub/$t"
	fi
	chmod +x "$stub/$t"
done

cat >"$tmp/fetch" <<'EOF'
#!/bin/sh
echo fetch >>"$BB_LOG"
mkdir -p "$2/sources/openembedded-core" "$2/sources/bitbake"
cat >"$2/sources/openembedded-core/oe-init-build-env" <<'INNER'
mkdir -p "$1"
cd "$1"
INNER
EOF
chmod +x "$tmp/fetch"
# fdt-writer.py <lock> <case> <out> [--truncate]: the stub bitbake's device
# tree, an FDT v17 blob written the way test/platform_image_dt_check_test.sh
# writes its blobs (window from secure-world/bsp.lock). Case pass: the window
# reserved, the SMMU on, the default CMA pool clear of the window, and the
# BSP's rcec@1,0 on the NETC bus (at the node path the list names) in no
# iommu-map entry (the repository's named
# open finding, platform-image/dt-open-findings.txt); case pool: the same with
# the CMA pool's alloc-ranges over the window. --truncate cuts the blob short.
export BB_FDT_WRITER=$tmp/fdt-writer.py BB_LOCK=$ROOT/secure-world/bsp.lock
cat >"$BB_FDT_WRITER" <<'EOF'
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


cma = [("compatible", s("shared-dma-pool")), ("reusable", b""), ("size", u64(0x10000000)),
       ("linux,cma-default", b"")]
if case == "pool":
    cma.append(("alloc-ranges", u64(WIN - 0x2000000, 0x10000000)))
else:
    cma.append(("alloc-ranges", u64(0xC0000000, 0x30000000)))
rsv = [node(f"secure@{WIN:x}", [("reg", u64(WIN, WSIZE)), ("no-map", b"")]), node("linux,cma", cma)]
smmu = [("compatible", s("arm,smmu-v3")), ("phandle", u32(1)), ("#iommu-cells", u32(1))]
soc = node("soc", [("#address-cells", u32(2)), ("#size-cells", u32(2)), ("ranges", b"")], [
    node("iommu@490d0000", smmu),
    node("pcie@4c300000", [("compatible", s("fsl,imx95-pcie")), ("device_type", s("pci")),
                           ("iommu-map", u32(0, 1, 0x10, 1, 0x100, 1, 0x11, 7)),
                           ("iommu-map-mask", u32(0x1FF)), ("status", s("okay"))]),
    node("system-controller@4cde0000", [], [node("pcie@4ca00000", [("compatible", s("pci-host-ecam-generic")),
                                             ("device_type", s("pci")),
                                             ("iommu-map", u32(0, 1, 0x20, 1, 0x40, 1, 0x23, 1))], [
        node("ethernet@0,0", [("compatible", s("pci1131,e101")), ("reg", u32(0, 0, 0, 0, 0)),
                              ("status", s("okay"))]),
        node("ethernet@8,0", [("compatible", s("pci1131,e101")), ("reg", u32(0x4000, 0, 0, 0, 0)),
                              ("status", s("okay"))]),
        node("rcec@1,0", [("reg", u32(0x800, 0, 0, 0, 0))]),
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
# Stub bitbake: `bitbake TARGET...` logs its arguments and writes the deploy
# files a Yocto build leaves (real files, plus the plain-name symlinks);
# `-e` prints SOURCE_DATE_EPOCH; `-m` is the server stop.
cat >"$stub/bitbake" <<'EOF'
#!/bin/sh
case $1 in
-m) exit 0 ;;
-e) # Every metadata query's target, in order, to $BB_LOG.meta.
	[ -z "${BB_LOG:-}" ] || echo "${2:-}" >>"$BB_LOG.meta"
	# TRUSTED_IMX95_FTPM_NV: BB_NV is a conf assignment (it wins); else the
	# environment's, only when the script passes it through to bitbake; else the
	# recipe default, reefs.
	nv=${BB_NV:-}
	if [ -z "$nv" ]; then
		case " ${BB_ENV_PASSTHROUGH_ADDITIONS:-} " in *" TRUSTED_IMX95_FTPM_NV "*) nv=${TRUSTED_IMX95_FTPM_NV:-} ;; esac
	fi
	nv=${nv:-reefs}
	# u-boot-imx: its SRCREV (BB_SRCREV, default 40 digits; BB_NOSRCREV=1
	# prints none), the machine's DDR_FIRMWARE_NAME (BB_DDR) and its
	# TRUSTED_IMX95_FTPM_NV (BB_UB_NV: a value for it alone; BB_NOUBNV=1 prints none).
	if [ "${2:-}" = u-boot-imx ]; then
		printf 'DDR_FIRMWARE_NAME="%s"\n' "${BB_DDR-lpddr5_dmem_v1.bin lpddr5_dmem_qb_v1.bin lpddr5_imem_v1.bin lpddr5_imem_qb_v1.bin}"
		[ -n "${BB_NOSRCREV:-}" ] || printf 'SRCREV="%s"\n' "${BB_SRCREV-$(printf '%040d' 7)}"
		[ -n "${BB_NOUBNV:-}" ] || printf 'TRUSTED_IMX95_FTPM_NV="%s"\n' "${BB_UB_NV-$nv}"
		exit 0
	fi
	# optee-os: BB_OS_FAIL makes its recipe fail to parse.
	if [ "${2:-}" = optee-os ] && [ -n "${BB_OS_FAIL:-}" ]; then
		echo "ERROR: ParseError in optee-os: syntax error" >&2
		exit 1
	fi
	# the effective values (BB_EXTRA_FEATURES: what an auto.conf adds), then SDE.
	# BB_OS_NV: a value set for optee-os alone (:pn-optee-os).
	[ "${2:-}" != optee-os ] || nv=${BB_OS_NV-$nv}
	printf '%s\n' "MACHINE=\"$BB_MACHINE\"" "DISTRO=\"trusted-imx95\"" "INIT_MANAGER=\"$BB_INIT\"" \
		"IMAGE_FEATURES=\"ssh-server-dropbear\"" "EXTRA_IMAGE_FEATURES=\"${BB_EXTRA_FEATURES:-}\"" \
		"TRUSTED_IMX95_FTPM_NV=\"${nv:-reefs}\""
	# KERNEL_DEVICETREE: BB_KDT is the machine's value (default: the dtb the
	# script publishes); BB_NOKDT=1 prints none.
	[ -n "${BB_NOKDT:-}" ] || printf '%s\n' "KERNEL_DEVICETREE=\"${BB_KDT-freescale/imx95-19x19-frdm-pro-trusted.dtb}\""
	printf '%s\n' "${BB_E_OUT-export SOURCE_DATE_EPOCH=\"1700000000\"}"; exit 0 ;;
esac
echo "bitbake $*" >>"$BB_LOG"
# Each argument of a build, NUL-terminated (bbargs): an argument holding a
# newline, or an empty one, stays distinct.
printf '%s\0' "$@" >>"$BB_LOG.args"
n=0
for f in "${SSTATE_DIR:-/nonexistent}"/* "${SSTATE_DIR:-/nonexistent}"/.[!.]*; do [ -e "$f" ] && n=$((n + 1)); done
echo "${SSTATE_DIR-unset} $n" >>"$BB_LOG.sstate"
[ -z "${BB_FAIL:-}" ] || exit 1
# Options before the targets. -R FILE (the --repro build stamp): as in
# bitbake, whose cooker resets DATE and TIME to the wall clock when a build
# starts, only the DATETIME it sets is this build's stamp; without one the
# stub's wall clock, the same for every build. BB_STAMPLEAK: the stamp reaches
# the wic image.
bbstamp=wallclock
while [ $# -gt 0 ]; do
	case $1 in
	-R) bbstamp=$(sed -n 's/^DATETIME = "\([0-9]*\)"$/\1/p' "$2"); bbstamp=${bbstamp:-wallclock}; shift 2 ;;
	-*) shift ;;
	*) break ;;
	esac
done
d=tmp/deploy/images/$BB_MACHINE
mkdir -p "$d"
for t in "$@"; do
	[ -n "${BB_NOART:-}" ] && continue
	# Yocto's real layout: <image>-<machine>.rootfs-<timestamp>.<ext>, plus
	# unsuffixed symlinks. BB_TS sets the timestamp of this build.
	ts=${BB_TS:-20261123000000}
	if [ -n "${BB_TS_SEQ:-}" ]; then # a new timestamp on every target built
		seq=$(cat "$BB_TS_SEQ" 2>/dev/null || echo 0)
		seq=$((seq + 1))
		echo "$seq" >"$BB_TS_SEQ"
		ts=$((20261123000000 + seq))
	fi
	b="$t-$BB_MACHINE.rootfs-$ts"
	# BB_SKIP=<target>: that target leaves nothing. BB_META=<target>: only a
	# bmap, a manifest and an SBOM, no wic or rootfs image.
	[ "${BB_SKIP:-}" != "$t" ] || continue
	if [ "${BB_META:-}" = "$t" ]; then
		echo bmap-$t >"$d/$b.wic.bmap"
		echo mf-$t >"$d/$b.manifest"
		printf '{"name":"spdx-%s"}\n' "$t" >"$d/$b.spdx.json"
		echo td-$t >"$d/$b.testdata.json"
		continue
	fi
	# BB_TARONLY=<target>: the plain rootfs .tar is that target's only image.
	if [ "${BB_TARONLY:-}" = "$t" ]; then
		echo plaintar-$t >"$d/$b.tar"
		ln -sf "$b.tar" "$d/$t-$BB_MACHINE.rootfs.tar"
		echo mf-$t >"$d/$b.manifest"
		printf '{"name":"spdx-%s"}\n' "$t" >"$d/$b.spdx.json"
		continue
	fi
	echo wic-$t >"$d/$b.wic.zst"
	[ -z "${BB_STAMPLEAK:-}" ] || echo "stamp $bbstamp" >>"$d/$b.wic.zst"
	echo tar-$t >"$d/$b.tar.zst"
	# The plain rootfs archive (the image recipe's IMAGE_FSTYPES "tar").
	echo plaintar-$t >"$d/$b.tar"
	echo ext4-$t >"$d/$b.ext4"
	echo bmap-$t >"$d/$b.wic.bmap"
	# BB_NONDET: a run-dependent byte (the process id) in the rootfs tarball.
	[ -z "${BB_NONDET:-}" ] || echo "$$" >>"$d/$b.tar.zst"
	echo mf-$t >"$d/$b.manifest"
	echo tj-$t >"$d/$b.testdata.json"
	# BB_NOSPDX: a build that wrote no SBOM.
	if [ -z "${BB_NOSPDX:-}" ]; then
		printf '{"name":"spdx-%s"}\n' "$t" >"$d/$b.spdx.json"
		ln -sf "$b.spdx.json" "$d/$t-$BB_MACHINE.rootfs.spdx.json"
	fi
	ln -sf "$b.wic.zst" "$d/$t-$BB_MACHINE.rootfs.wic.zst"
	ln -sf "$b.tar.zst" "$d/$t-$BB_MACHINE.rootfs.tar.zst"
	ln -sf "$b.tar" "$d/$t-$BB_MACHINE.rootfs.tar"
	ln -sf "$b.ext4" "$d/$t-$BB_MACHINE.rootfs.ext4"
done
# The machine's boot files, each an undated link to a dated copy, once per
# build. BB_NOBOOT=<name>: that one is not written. The dtb is a real FDT
# blob (fdt-writer.py); BB_DTB_CASE picks it: pass (the default), pool (the
# CMA pool over the secure window), truncated (a blob cut short), none (no
# *.dtb at all), other (the passing blob under another dtb name only).
[ -n "${BB_NOART:-}" ] || {
	ts=${BB_TS:-20261123000000}
	for bf in imx-boot.tagged Image imx95-19x19-frdm-pro-trusted.dtb; do
		[ "${BB_NOBOOT:-}" != "$bf" ] || continue
		case $bf in
		*.dtb)
			dcase=${BB_DTB_CASE:-pass}
			[ "$dcase" != none ] || continue
			[ "$dcase" != other ] || bf=imx95-19x19-frdm-pro.dtb
			case $dcase in
			pool) python3 -I "$BB_FDT_WRITER" "$BB_LOCK" pool "$d/$bf-$ts.dated" ;;
			truncated) python3 -I "$BB_FDT_WRITER" "$BB_LOCK" pass "$d/$bf-$ts.dated" --truncate ;;
			*) python3 -I "$BB_FDT_WRITER" "$BB_LOCK" pass "$d/$bf-$ts.dated" ;;
			esac || exit 1
			;;
		*) echo "boot-$bf" >"$d/$bf-$ts.dated" ;;
		esac
		ln -sf "$bf-$ts.dated" "$d/$bf"
	done
	# The boot container's U-Boot, SPL and OEI under the names imx-boot packs
	# (imx-boot-tools/); BB_NOBOOT=imx-boot-tools/<name>: that one is not written.
	mkdir -p "$d/imx-boot-tools"
	for bf in "u-boot-$BB_MACHINE.bin-sd" "u-boot-spl.bin-$BB_MACHINE-sd"; do
		echo "container-$bf" >"$d/imx-boot-tools/$bf"
	done
	# The plain OEI (11 bytes), the four training files (13, 10, 9 and 14) and
	# the joined file, with 1 byte of padding after the OEI and 6 at the end.
	# BB_OEI breaks the joined file; "altered <file>" changes a deployed part.
	o=$d/imx-boot-tools
	printf 'plain-oei-x' >"$o/oei-m33-ddr.bin"
	printf 'imem-fixture1' >"$o/lpddr5_imem_v1.bin"
	printf 'dmem-fixtu' >"$o/lpddr5_dmem_v1.bin"
	printf 'imemqb-fi' >"$o/lpddr5_imem_qb_v1.bin"
	printf 'dmemqb-fixture' >"$o/lpddr5_dmem_qb_v1.bin"
	{
		cat "$o/oei-m33-ddr.bin"
		if [ "${BB_OEI:-}" = pad4 ]; then printf 'P'; else printf '\000'; fi
		if [ "${BB_OEI:-}" = header1 ]; then printf '\016\000\000\000\012\000\000\000'; else printf '\015\000\000\000\012\000\000\000'; fi
		cat "$o/lpddr5_imem_v1.bin" "$o/lpddr5_dmem_v1.bin"
		if [ "${BB_OEI:-}" = header2 ]; then printf '\011\000\000\000\016\001\000\000'; else printf '\011\000\000\000\016\000\000\000'; fi
		cat "$o/lpddr5_imem_qb_v1.bin" "$o/lpddr5_dmem_qb_v1.bin"
		case ${BB_OEI:-} in
		pad8) printf '\000\000\000\000\000P' ;;
		short) printf '\000\000\000\000\000' ;;
		*) printf '\000\000\000\000\000\000' ;;
		esac
		[ "${BB_OEI:-}" != trailing ] || printf '\000'
	} >"$o/m33-oei-ddrfw.bin"
	case ${BB_OEI:-} in
	plain) cp "$o/oei-m33-ddr.bin" "$o/m33-oei-ddrfw.bin" ;;
	"altered "*) printf 'X' | dd of="$o/${BB_OEI#altered }" bs=1 seek=2 conv=notrunc 2>/dev/null ;;
	esac
	case ${BB_NOBOOT:-} in imx-boot-tools/?*) rm "$d/${BB_NOBOOT:?}" ;; esac
}
EOF
chmod +x "$stub/bitbake"

# brun PATH-dir [args...]: the script into $tmp/d and $tmp/out; sets RC and OUT.
brun() {
	local p=$1
	shift
	rm -f "$tmp/log" "$tmp/log.meta" "$tmp/log.args"
	RC=0
	OUT=$(PATH=$p PLATFORM_IMAGE_FETCH=${FETCH:-$tmp/fetch} FETCH_ST_LOG=$tmp/st.log BB_LOG=$tmp/log BB_MACHINE=$want \
		PLATFORM_IMAGE_OUT=$tmp/out "$real_bash" "$script" "$@" "$tmp/d" 2>&1) || RC=$?
}
bbtargets() { sed -n 's/^bitbake //p' "$tmp/log"; }
# bbargs WANT...: the run's builds passed bitbake exactly the arguments WANT,
# compared byte for byte as NUL-terminated records.
bbargs() {
	printf '%s\0' "$@" >"$tmp/want.args"
	test -e "$tmp/log.args" && cmp -s "$tmp/want.args" "$tmp/log.args"
}
not_bbargs() { ! bbargs "$@"; }
# bbmeta: the targets of the run's `bitbake -e` queries, in order, on one line.
bbmeta() { [ ! -e "$tmp/log.meta" ] || tr '\n' ' ' <"$tmp/log.meta"; }
# no_image_queried: no `bitbake -e` of an image target in the run.
no_image_queried() { [[ "$(bbmeta)" != *trusted-imx95-image* ]]; }
# meta_starts PREFIX: the run's metadata queries begin with PREFIX.
meta_starts() { [[ "$(bbmeta)" == "$1"* ]]; }

# Missing host tools are all named, and nothing is fetched.
brun "$tools"
check "no host tools: fails" nonzero "missing host tools:" gcc make diffstat lz4c
expect "no host tools: nothing fetched" test ! -e "$tmp/log"

# --check and --dry-run build and fetch nothing.
for flag in --check --dry-run; do
	rm -rf "$tmp/d" "$tmp/out"
	brun "$stub:$tools" "$flag"
	check "$flag: passes" 0 "check: OK, nothing fetched or built" "MACHINE=$want" "targets: trusted-imx95-image"
	expect "$flag: nothing fetched or built" test ! -e "$tmp/log"
	expect "$flag: no output directory" test ! -e "$tmp/out"
done
brun "$tools" --check
check "--check names a missing tool" nonzero "missing host tools:"

# A full run with the production image only.
rm -rf "$tmp/d" "$tmp/out"
brun "$stub:$tools"
check "build: passes" 0 "OK, 13 artefacts"
expect "build: bitbake got the production target only" test "$(bbtargets)" = trusted-imx95-image
expect "build: conf written from the templates" cmp -s "$ROOT/platform-image/conf/local.conf.template" "$tmp/d/build/conf/local.conf"
for e in wic.zst tar.zst tar ext4 wic.bmap manifest spdx.json; do
	expect "build: real-layout $e copied" test -f "$tmp/out/trusted-imx95-image-$want.rootfs-20261123000000.$e"
done
for e in rootfs.wic.zst rootfs.tar.zst rootfs.tar rootfs.ext4 rootfs.spdx.json; do
	expect "build: the $e symlink is not copied" test ! -e "$tmp/out/trusted-imx95-image-$want.$e"
done
expect "build: the testdata.json file is not copied" test ! -e "$tmp/out/trusted-imx95-image-$want.rootfs-20261123000000.testdata.json"
for e in manifest spdx.json; do
	expect "build: SHA256SUMS lists the $e" grep -q "trusted-imx95-image-$want.rootfs-20261123000000.$e\$" "$tmp/out/SHA256SUMS"
done
expect "build: SHA256SUMS verifies" bash -c "cd '$tmp/out' && sha256sum -c --quiet SHA256SUMS"
expect "build: SHA256SUMS lists the 13 artefacts" test "$(wc -l <"$tmp/out/SHA256SUMS")" -eq 13
expect "build: SHA256SUMS lists the plain rootfs .tar" \
	grep -q " trusted-imx95-image-$want.rootfs-20261123000000.tar\$" "$tmp/out/SHA256SUMS"
for bf in imx-boot.tagged Image imx95-19x19-frdm-pro-trusted.dtb; do
	expect "build: SHA256SUMS lists the boot file $bf" grep -q " $bf\$" "$tmp/out/SHA256SUMS"
	expect "build: $bf published as a file, not a link" bash -c "test -f '$tmp/out/$bf' && test ! -L '$tmp/out/$bf'"
	expect "build: $bf holds the dated copy's bytes" cmp -s "$tmp/d/build/tmp/deploy/images/$want/$bf-20261123000000.dated" "$tmp/out/$bf"
	expect "build: the dated $bf is not published" test ! -e "$tmp/out/$bf-20261123000000.dated"
done
info=$(cat "$tmp/out/build-info.txt")
for s in "machine=$want" "distro=trusted-imx95" "SOURCE_DATE_EPOCH=1700000000" "manifest_commit=" "layer_bitbake_commit="; do
	expect "build-info.txt holds $s" test "${info##*"$s"*}" != "$info"
done
# The boot container's U-Boot, SPL and OEI: imx-boot's own copies, by content,
# under the names scripts/boot-image-inputs.sh --platform-image reads.
for c in "u-boot.bin:u-boot-$want.bin-sd" "u-boot-spl.bin:u-boot-spl.bin-$want-sd" oei.bin:m33-oei-ddrfw.bin; do
	f=${c%%:*}
	expect "build: SHA256SUMS lists the boot container's $f" grep -q " $f\$" "$tmp/out/SHA256SUMS"
	expect "build: $f holds the bytes of imx-boot-tools/${c#*:}" \
		cmp -s "$tmp/d/build/tmp/deploy/images/$want/imx-boot-tools/${c#*:}" "$tmp/out/$f"
done
expect "build-info.txt records u-boot-imx's SRCREV as uboot_commit" \
	grep -qx "uboot_commit=$(printf '%040d' 7)" "$tmp/out/build-info.txt"
# One line for each part of the joined OEI: the file, its offset, size and digest.
oei_line() { # <part> <file> <offset> <size> <bytes>
	local sum
	sum=$(printf '%s' "$5" | sha256sum)
	grep -qx "oei_part_$1=$2 $3 $4 ${sum%% *}" "$tmp/out/build-info.txt"
}
expect "build-info.txt records the plain OEI" oei_line oei oei-m33-ddr.bin 0 11 plain-oei-x
expect "build-info.txt records the imem part" oei_line imem lpddr5_imem_v1.bin 20 13 imem-fixture1
expect "build-info.txt records the dmem part" oei_line dmem lpddr5_dmem_v1.bin 33 10 dmem-fixtu
expect "build-info.txt records the imem_qb part" oei_line imem_qb lpddr5_imem_qb_v1.bin 51 9 imemqb-fi
expect "build-info.txt records the dmem_qb part" oei_line dmem_qb lpddr5_dmem_qb_v1.bin 60 14 dmemqb-fixture
expect "build-info.txt has five part lines" test "$(grep -c '^oei_part_' "$tmp/out/build-info.txt")" -eq 5

# PI_DEBUG=1 adds the debug image.
rm -rf "$tmp/d" "$tmp/out"
PI_DEBUG=1 brun "$stub:$tools"
check "PI_DEBUG=1: passes" 0 "OK, 20 artefacts"
expect "PI_DEBUG=1: bitbake got both targets" test "$(bbtargets)" = "trusted-imx95-image trusted-imx95-image-debug"
sums=$(cat "$tmp/out/SHA256SUMS")
dbg=trusted-imx95-image-debug-
nodebug=${sums//$dbg/}
expect "PI_DEBUG=1: seven debug files and seven production files are listed" \
	test "$(((${#sums} - ${#nodebug}) / ${#dbg}))" -eq 7

rm -rf "$tmp/d" "$tmp/out"
PLATFORM_IMAGE_BITBAKE_ARGS=-k brun "$stub:$tools"
expect "PLATFORM_IMAGE_BITBAKE_ARGS goes before the targets" test "$(bbtargets)" = "-k trusted-imx95-image"
rm -rf "$tmp/d" "$tmp/out"
PLATFORM_IMAGE_BITBAKE_ARGS="-k -v --no-setscene" brun "$stub:$tools"
check "PLATFORM_IMAGE_BITBAKE_ARGS of allowed options: passes" 0 "OK, 13 artefacts"
expect "PLATFORM_IMAGE_BITBAKE_ARGS of allowed options: each reaches bitbake as its own argument, before the target" \
	bbargs -k -v --no-setscene trusted-imx95-image
# One build got them all: a flags-only build followed by a target-only build
# logs the same argument bytes, so the build count is held to one as well.
expect "PLATFORM_IMAGE_BITBAKE_ARGS of allowed options: bitbake ran exactly one build" \
	test "$(bbtargets | wc -l)" -eq 1
# The stub's recorder keeps an argument list's shape: each edge case goes
# through the stub bitbake (BB_FAIL=1: it records, then stops before the
# deploy files) and its record is compared with bytes written out by hand.
# bbrec ARGS...: one stub build of ARGS, recorded afresh in $tmp/log.args.
bbrec() {
	rm -f "$tmp/log" "$tmp/log.args" "$tmp/log.sstate"
	BB_LOG=$tmp/log BB_FAIL=1 "$stub/bitbake" "$@" || :
}
nl=$'\n'
bbrec "-k$nl-v$nl--no-setscene" trusted-imx95-image
printf -- '-k\n-v\n--no-setscene\000trusted-imx95-image\000' >"$tmp/want.nl"
expect "stub recorder: an argument holding newlines stays one argument" cmp -s "$tmp/want.nl" "$tmp/log.args"
expect "bbargs: one argument holding the three flags is not three arguments" \
	not_bbargs -k -v --no-setscene trusted-imx95-image
bbrec -k -v --no-setscene trusted-imx95-image ''
printf -- '-k\000-v\000--no-setscene\000trusted-imx95-image\000\000' >"$tmp/want.empty"
expect "stub recorder: an empty argument is kept" cmp -s "$tmp/want.empty" "$tmp/log.args"
expect "bbargs: an extra empty argument is a different argument list" \
	not_bbargs -k -v --no-setscene trusted-imx95-image
bbrec -k -v --no-setscene trusted-imx95-image
printf -- '-k\000-v\000--no-setscene\000trusted-imx95-image\000' >"$tmp/want.plain"
expect "stub recorder: the ordinary flags are four NUL-terminated arguments" cmp -s "$tmp/want.plain" "$tmp/log.args"
expect "bbargs: the ordinary flags match through the stub" bbargs -k -v --no-setscene trusted-imx95-image
# Two builds, flags then target, record the same bytes as one: only the build
# count (asserted above) tells them apart.
bbrec -k -v --no-setscene
BB_LOG=$tmp/log BB_FAIL=1 "$stub/bitbake" trusted-imx95-image || :
expect "stub recorder: a flags-only build then a target-only build log the same bytes" \
	cmp -s "$tmp/want.plain" "$tmp/log.args"
expect "stub recorder: those are two builds" test "$(bbtargets | wc -l)" -eq 2
# Options that can change configuration would reach the build but not the
# metadata queries (the reported fTPM NV level): refused before any query.
printf 'TRUSTED_IMX95_FTPM_NV = "rpmb"\n' >"$tmp/post.conf"
for a in "-R $tmp/post.conf" "--postread=$tmp/post.conf" "-r $tmp/post.conf" "-k --read $tmp/post.conf" "-e"; do
	rm -rf "$tmp/d" "$tmp/out"
	PLATFORM_IMAGE_BITBAKE_ARGS=$a brun "$stub:$tools"
	bad=${a#-k }
	check "PLATFORM_IMAGE_BITBAKE_ARGS=$a: refused" nonzero "PLATFORM_IMAGE_BITBAKE_ARGS: '${bad%% *}' is not allowed"
	expect "PLATFORM_IMAGE_BITBAKE_ARGS=$a: no metadata query" test -z "$(bbmeta)"
	expect "PLATFORM_IMAGE_BITBAKE_ARGS=$a: bitbake built nothing" test -z "$(bbtargets)"
	expect "PLATFORM_IMAGE_BITBAKE_ARGS=$a: nothing published" test ! -e "$tmp/out"
done

# Failures.
rm -rf "$tmp/d" "$tmp/out"
BB_FAIL=1 brun "$stub:$tools"
check "a failing bitbake fails the script" nonzero
expect "a failing bitbake leaves no artefacts" test ! -e "$tmp/out"
rm -rf "$tmp/d" "$tmp/out"
BB_NOART=1 brun "$stub:$tools"
# An empty deploy directory stops at the device-tree gate (no *.dtb), before
# the artefacts are looked at; BB_META and BB_SKIP below reach that check.
check "no artefacts: fails" nonzero "FAIL gate: no *.dtb in" "the device-tree gate failed (exit 1)"
expect "no artefacts: nothing published" test ! -e "$tmp/out"

# A deploy directory that lacks a boot file fails the build, naming it. (The
# dtb: a deploy directory whose only blob has another name passes the
# device-tree gate below and still fails here.)
for bf in imx-boot.tagged Image; do
	rm -rf "$tmp/d" "$tmp/out"
	BB_NOBOOT=$bf brun "$stub:$tools"
	check "no $bf in the deploy directory: fails" nonzero "the deploy directory has no $bf"
	expect "no $bf: no SHA256SUMS" test ! -e "$tmp/out/SHA256SUMS"
done
for bf in "u-boot-$want.bin-sd" "u-boot-spl.bin-$want-sd" m33-oei-ddrfw.bin oei-m33-ddr.bin lpddr5_dmem_qb_v1.bin; do
	rm -rf "$tmp/d" "$tmp/out"
	BB_NOBOOT=imx-boot-tools/$bf brun "$stub:$tools"
	check "no imx-boot-tools/$bf in the deploy directory: fails" nonzero "the deploy directory has no imx-boot-tools/$bf"
	expect "no imx-boot-tools/$bf: no SHA256SUMS" test ! -e "$tmp/out/SHA256SUMS"
done
# A joined OEI that is not its parts in the layout fails, naming the part.
oei_fails() { # <what> <BB_OEI> <message>
	rm -rf "${tmp:?}/d" "${tmp:?}/out"
	BB_OEI=$2 brun "$stub:$tools"
	check "oei.bin, $1: fails" nonzero "$3"
	expect "oei.bin, $1: no SHA256SUMS" test ! -e "$tmp/out/SHA256SUMS"
}
oei_fails "the plain file" plain "oei.bin: the padding after the plain OEI is cut short"
oei_fails "a plain OEI altered" "altered oei-m33-ddr.bin" "oei.bin: the oei part at offset 0 differs from imx-boot-tools/oei-m33-ddr.bin"
oei_fails "an imem file altered" "altered lpddr5_imem_v1.bin" "oei.bin: the imem part at offset 20 differs from imx-boot-tools/lpddr5_imem_v1.bin"
oei_fails "a dmem_qb file altered" "altered lpddr5_dmem_qb_v1.bin" "oei.bin: the dmem_qb part at offset 60 differs"
oei_fails "a first header with another imem size" header1 "oei.bin: the header at offset 12 gives imem 14 bytes, lpddr5_imem_v1.bin has 13"
oei_fails "a second header with another dmem_qb size" header2 "oei.bin: the header at offset 43 gives dmem_qb 270 bytes, lpddr5_dmem_qb_v1.bin has 14"
oei_fails "a byte in the padding of the plain OEI" pad4 "oei.bin: the padding after the plain OEI is not zero"
oei_fails "a byte in the last padding" pad8 "oei.bin: the padding after the dmem_qb part is not zero"
oei_fails "the last padding cut short" short "oei.bin: the padding after the dmem_qb part is cut short"
oei_fails "a trailing byte" trailing "oei.bin: 1 bytes after the last part and its padding"
# A range of oei.bin that cannot be read. A tail first on PATH fails, or gives
# only READ_KEEP bytes, for the range at READ_AT; an od first on PATH gives its
# digits and fails.
readbin=$tmp/readbin
mkdir -p "$readbin"
cat >"$readbin/tail" <<'SH'
#!/bin/bash
if [ "${2:-}" = "+$((READ_AT + 1))" ]; then
	case "$READ_CASE" in
	fail) exit 1 ;;
	short) "$REAL_TAIL" "$@" | { head -c "$READ_KEEP"; cat >/dev/null; }; exit 0 ;;
	esac
fi
exec "$REAL_TAIL" "$@"
SH
cat >"$readbin/od" <<'SH'
#!/bin/bash
"$REAL_OD" "$@" || exit 1
[ "$READ_CASE" != od ]
SH
chmod +x "$readbin/tail" "$readbin/od"
# read_refused <what> <READ_CASE> <READ_AT> <READ_KEEP> <message>
read_refused() {
	rm -rf "${tmp:?}/d" "${tmp:?}/out"
	READ_CASE=$2 READ_AT=$3 READ_KEEP=$4 REAL_TAIL=$(command -v tail) REAL_OD=$(command -v od) \
		brun "$readbin:$stub:$tools"
	check "oei.bin, $1: fails" nonzero "oei.bin: $5"
	expect "oei.bin, $1: no SHA256SUMS" test ! -e "$tmp/out/SHA256SUMS"
}
read_refused "a failed read of the padding of the plain OEI" fail 11 0 "the padding after the plain OEI at offset 11 could not be read"
read_refused "a failed read of the first header" fail 12 0 "the header at offset 12 could not be read"
read_refused "a failed read of the last padding" fail 74 0 "the padding after the dmem_qb part at offset 74 could not be read"
read_refused "an empty read of the padding of the plain OEI" short 11 0 "the padding after the plain OEI at offset 11 could not be read"
read_refused "a short read of the first header" short 12 4 "the header at offset 12 could not be read"
read_refused "a short read of the second header" short 43 7 "the header at offset 43 could not be read"
read_refused "a short read of the last padding" short 74 3 "the padding after the dmem_qb part at offset 74 could not be read"
read_refused "an od that fails after its digits" od 0 0 "the padding after the plain OEI at offset 11 could not be read"
# DDR_FIRMWARE_NAME names one file for each part, else nothing is built.
ddr_fails() { # <what> <BB_DDR> <message>
	rm -rf "${tmp:?}/d" "${tmp:?}/out"
	BB_DDR=$2 brun "$stub:$tools"
	check "DDR_FIRMWARE_NAME, $1: fails" nonzero "$3"
	expect "DDR_FIRMWARE_NAME, $1: bitbake built nothing" test -z "$(bbtargets)"
}
ddr_fails "empty" "" "DDR_FIRMWARE_NAME is '', with no imem file"
ddr_fails "no dmem_qb file" "a_imem.bin a_dmem.bin a_imem_qb.bin" "with no dmem_qb file"
ddr_fails "two imem files" "a_imem.bin b_imem.bin a_dmem.bin a_imem_qb.bin a_dmem_qb.bin" "names more than one imem file (a_imem.bin, b_imem.bin)"
# u-boot-imx's SRCREV becomes uboot_commit: none, or anything but 40 lower-case
# hex digits, fails before bitbake builds and publishes nothing.
rm -rf "$tmp/d" "$tmp/out"
BB_NOSRCREV=1 brun "$stub:$tools"
check "no SRCREV in bitbake -e u-boot-imx: fails" nonzero "bitbake -e u-boot-imx: SRCREV is '', not a 40-digit"
expect "no SRCREV: bitbake built nothing" test -z "$(bbtargets)"
expect "no SRCREV: nothing published" test ! -e "$tmp/out"
for v in AUTOINC "$(printf '%039d' 7)" "$(printf '%041d' 7)" "$(printf '%039dA' 7)" "$(printf '%039dg' 7)"; do
	rm -rf "$tmp/d" "$tmp/out"
	BB_SRCREV=$v brun "$stub:$tools"
	check "SRCREV '$v': fails" nonzero "bitbake -e u-boot-imx: SRCREV is '$v', not a 40-digit"
	expect "SRCREV '$v': bitbake built nothing" test -z "$(bbtargets)"
	expect "SRCREV '$v': nothing published" test ! -e "$tmp/out"
done
# The seam: with the stub's SRCREV equal to a lock's uboot_commit (a copy of
# boot-container/inputs.lock, never the tracked file), the OUT this script
# publishes is a --platform-image input scripts/boot-image-inputs.sh accepts.
cp "$ROOT/boot-container/inputs.lock" "$tmp/seam-inputs.lock"
seam_uc=$(sed -n 's/^uboot_commit=//p' "$tmp/seam-inputs.lock")
rm -rf "$tmp/d" "$tmp/out"
BB_SRCREV=$seam_uc brun "$stub:$tools"
check "seam: a build of the lock's U-Boot revision passes" 0 "OK, 13 artefacts"
run env SM_OUT="$tmp/no-sm" SW_OUT="$tmp/no-sw" "$real_bash" "$ROOT/scripts/boot-image-inputs.sh" --check --platform-image "$tmp/out" --lock "$tmp/seam-inputs.lock"
check "seam: boot-image-inputs.sh --check takes U-Boot, SPL and OEI from the published OUT" 0 \
	"u-boot.bin real $tmp/out/u-boot.bin" "spl.bin real $tmp/out/u-boot-spl.bin" "oei.bin real $tmp/out/oei.bin"
rm -rf "$tmp/d" "$tmp/out"
BB_DTB_CASE=other brun "$stub:$tools"
check "no imx95-19x19-frdm-pro-trusted.dtb, another dtb that passes the gate: fails" nonzero \
	"SUMMARY platform-image-dt: PASS (1 dtb" "the deploy directory has no imx95-19x19-frdm-pro-trusted.dtb"
expect "no imx95-19x19-frdm-pro-trusted.dtb: no SHA256SUMS" test ! -e "$tmp/out/SHA256SUMS"

# The device-tree gate: the build runs scripts/platform-image-dt-check.sh on
# its deploy directory before it publishes. A finding (exit 1), no *.dtb
# (exit 1) and a blob the gate cannot read (exit 2) each end the build with the
# gate's SUMMARY line and publish nothing.
rm -rf "$tmp/d" "$tmp/out"
BB_DTB_CASE=pass brun "$stub:$tools"
check "dt gate, a passing blob: published" 0 \
	"INFO open dt-master: /soc/system-controller@4cde0000/pcie@4ca00000 (NETC bus): requester ID 0x8 of /soc/system-controller@4cde0000/pcie@4ca00000/rcec@1,0" \
	"SUMMARY platform-image-dt: PASS (1 dtb, 2 checker runs, 0 failed, 0 unreadable)" "OK, 13 artefacts"
expect "dt gate, a passing blob: the dtb is published" test -f "$tmp/out/imx95-19x19-frdm-pro-trusted.dtb"
cp "$tmp/out/SHA256SUMS" "$tmp/sums.before"
# A failing build after a published one leaves that output as it was.
BB_DTB_CASE=pool brun "$stub:$tools"
check "dt gate, a finding after a published build: fails" nonzero \
	"FAIL pool: /reserved-memory/linux,cma" \
	"platform-image-build: the device-tree gate failed (exit 1) on $tmp/d/build/tmp/deploy/images/$want: SUMMARY platform-image-dt: FAIL (1 dtb, 2 checker runs, 1 failed, 0 unreadable); nothing published"
expect "dt gate, a finding: the earlier output is left as it was" cmp -s "$tmp/sums.before" "$tmp/out/SHA256SUMS"
rm -f "$tmp/sums.before"
for c in pool:1 truncated:2 none:1; do
	rm -rf "$tmp/d" "$tmp/out"
	BB_DTB_CASE=${c%:*} brun "$stub:$tools"
	check "dt gate, ${c%:*}: fails with the gate's summary" nonzero \
		"platform-image-build: the device-tree gate failed (exit ${c#*:}) on $tmp/d/build/tmp/deploy/images/$want: SUMMARY platform-image-dt: FAIL"
	expect "dt gate, ${c%:*}: bitbake ran" test "$(bbtargets)" = trusted-imx95-image
	expect "dt gate, ${c%:*}: nothing published" test ! -e "$tmp/out"
done
rm -rf "$tmp/d" "$tmp/out"
BB_DTB_CASE=none brun "$stub:$tools"
check "dt gate, no *.dtb: the gate names it" nonzero "FAIL gate: no *.dtb in $tmp/d/build/tmp/deploy/images/$want"
rm -rf "$tmp/d" "$tmp/out"
BB_DTB_CASE=truncated brun "$stub:$tools"
check "dt gate, a truncated blob: the gate's exit 2 is named" nonzero \
	"(checker exit 2: input it cannot read)" "SUMMARY platform-image-dt: FAIL (1 dtb, 2 checker runs, 0 failed, 2 unreadable)"
rm -rf "$tmp/d" "$tmp/out"
BB_NOSPDX=1 brun "$stub:$tools"
check "no SBOM: fails and names the target" nonzero "no SPDX SBOM" "trusted-imx95-image"

# A target with only a bmap, manifest and SBOM, or with nothing, is no image.
rm -rf "$tmp/d" "$tmp/out"
BB_META=trusted-imx95-image brun "$stub:$tools"
check "production target with metadata only: fails" nonzero "no wic or rootfs image for trusted-imx95-image"
rm -rf "$tmp/d" "$tmp/out"
PI_DEBUG=1 BB_META=trusted-imx95-image-debug brun "$stub:$tools"
check "debug target with metadata only: fails" nonzero "no wic or rootfs image for trusted-imx95-image-debug"
rm -rf "$tmp/d" "$tmp/out"
PI_DEBUG=1 BB_SKIP=trusted-imx95-image-debug brun "$stub:$tools"
check "debug target missing: fails" nonzero "no wic or rootfs image for trusted-imx95-image-debug"

# A plain rootfs .tar (the image recipe's IMAGE_FSTYPES "tar") is an image on
# its own: published (not its symlink), listed and counted.
rm -rf "$tmp/d" "$tmp/out"
BB_TARONLY=trusted-imx95-image brun "$stub:$tools"
check "production target with a plain .tar only: passes" 0 "OK, 9 artefacts"
expect "plain .tar only: the real-layout .tar is published" \
	test -f "$tmp/out/trusted-imx95-image-$want.rootfs-20261123000000.tar"
expect "plain .tar only: its symlink is not" test ! -e "$tmp/out/trusted-imx95-image-$want.rootfs.tar"
expect "plain .tar only: SHA256SUMS lists it" \
	grep -q " trusted-imx95-image-$want.rootfs-20261123000000.tar\$" "$tmp/out/SHA256SUMS"
rm -rf "$tmp/d" "$tmp/out"
PI_DEBUG=1 BB_TARONLY=trusted-imx95-image-debug brun "$stub:$tools"
check "debug target with a plain .tar only: passes" 0 "OK, 16 artefacts"

# Every IMAGE_FSTYPES type the image recipes add maps to an image suffix of
# platform-image-build.sh (type <t> is suffix .<t>); wic.bmap is metadata.
# fstypes_guard <recipe dir> <script>: prints each unknown type, fails on any.
fstypes_guard() {
	local f line v ty sfx n=0 bad=0
	sfx=" $(sed -n 's/^IMAGE_SUFFIXES="\(.*\)"$/\1/p' "$2") "
	[ "$sfx" != "  " ] || { echo "no IMAGE_SUFFIXES in $2"; return 1; }
	for f in "$1"/*.bb; do
		while IFS= read -r line || [ -n "$line" ]; do
			[[ $line =~ ^IMAGE_FSTYPES(:append[^=[:space:]]*[[:space:]]*=|[[:space:]]*\+=)[[:space:]]*\"([^\"]*)\" ]] || continue
			v=${BASH_REMATCH[2]}
			for ty in $v; do
				n=$((n + 1))
				[ "$ty" != wic.bmap ] || continue
				case $sfx in *" .$ty "*) ;; *)
					echo "unknown IMAGE_FSTYPES type $ty in ${f##*/}"
					bad=1
					;;
				esac
			done
		done <"$f"
	done
	[ "$n" -gt 0 ] || { echo "no IMAGE_FSTYPES in $1"; return 1; }
	echo "$n IMAGE_FSTYPES types"
	return "$bad"
}
run fstypes_guard "$ROOT/platform-image/recipes-core/images" "$script"
check "every recipe IMAGE_FSTYPES type is an image suffix" 0 "IMAGE_FSTYPES types"
mkdir -p "$tmp/fst"
printf '%s\n' 'IMAGE_FSTYPES += "wic wic.bmap tar"' 'IMAGE_FSTYPES:append = " ext4"' >"$tmp/fst/a.bb"
run fstypes_guard "$tmp/fst" "$script"
check "drift guard: wic, wic.bmap, tar and ext4 pass" 0 "4 IMAGE_FSTYPES types"
printf '%s\n' 'IMAGE_FSTYPES:append:mx95 = " squashfs-xz"' >"$tmp/fst/b.bb"
run fstypes_guard "$tmp/fst" "$script"
check "drift guard: an unknown type fails with its name" 1 "unknown IMAGE_FSTYPES type squashfs-xz in b.bb"
rm -f "$tmp/fst/b.bb"
printf '%s\n' 'IMAGE_FSTYPES += "cpio.gz"' >"$tmp/fst/c.bb"
run fstypes_guard "$tmp/fst" "$script"
check "drift guard: a += type outside the list fails" 1 "unknown IMAGE_FSTYPES type cpio.gz in c.bb"
rm -rf "$tmp/fst"

# An existing conf that differs is refused, unless forced.
rm -rf "$tmp/d" "$tmp/out"
brun "$stub:$tools"
printf '# local edit\n' >>"$tmp/d/build/conf/local.conf"
brun "$stub:$tools"
check "a differing local.conf: refused" nonzero "PLATFORM_IMAGE_BUILD_FORCE=1"
expect "a differing local.conf: bitbake did not run" test -z "$(bbtargets)"
PLATFORM_IMAGE_BUILD_FORCE=1 brun "$stub:$tools"
check "forced: passes" 0
expect "forced: local.conf is the template again" cmp -s "$ROOT/platform-image/conf/local.conf.template" "$tmp/d/build/conf/local.conf"

# A directory inside the clone is rejected before anything is created.
inside=$ROOT/.build-test-inside-$$
RC=0
OUT=$(PATH="$stub:$tools" PLATFORM_IMAGE_FETCH=$tmp/fetch BB_LOG=$tmp/log BB_MACHINE=$want \
	PLATFORM_IMAGE_OUT=$tmp/out "$real_bash" "$script" "$inside" 2>&1) || RC=$?
check "a directory inside the clone: refused" nonzero "is inside this clone"
expect "a directory inside the clone: nothing created" test ! -e "$inside"

# The artefacts directory is checked before anything is removed: a full run
# (no stub bitbake is reached) with each bad PLATFORM_IMAGE_OUT is refused.
orun() {
	rm -f "$tmp/log"
	RC=0
	OUT=$(PATH="$stub:$tools" PLATFORM_IMAGE_FETCH=$tmp/fetch BB_LOG=$tmp/log BB_MACHINE=$want \
		PLATFORM_IMAGE_OUT=$1 "$real_bash" "$script" "$tmp/d" 2>&1) || RC=$?
}
rm -rf "$tmp/d" "$tmp/out" "$tmp/un"
mkdir -p "$tmp/d/sub" "$tmp/un"
: >"$tmp/d/sentinel"
: >"$tmp/d/sub/sentinel"
: >"$tmp/un/sentinel"
orun "$ROOT"
check "OUT = the checkout: refused" nonzero "is this clone"
expect "OUT = the checkout: Makefile survives" test -f "$ROOT/Makefile"
# The ancestor case runs on a scratch clone, so it holds wherever the real
# checkout lives (CI checks out directly under /, whose parent is the root).
rm -rf "$tmp/p"
mkdir -p "$tmp/p/clone"
cp -a "$ROOT/scripts" "$ROOT/platform-image" "$ROOT/Makefile" "$tmp/p/clone/"
real_script=$script
script=$tmp/p/clone/scripts/platform-image-build.sh
orun "$tmp/p"
check "OUT = an ancestor of the checkout: refused" nonzero "contains this clone"
expect "OUT = an ancestor: the checkout survives" test -f "$tmp/p/clone/Makefile"
script=$real_script
rm -rf "$tmp/p"
orun "$tmp/d"
check "OUT = PLATFORM_IMAGE_DIR: refused" nonzero "platform-image directory"
expect "OUT = PLATFORM_IMAGE_DIR: sentinel survives" test -f "$tmp/d/sentinel"
orun "$tmp/d/sub"
check "OUT inside PLATFORM_IMAGE_DIR: refused" nonzero "platform-image directory"
expect "OUT inside PLATFORM_IMAGE_DIR: sentinel survives" test -f "$tmp/d/sub/sentinel"
orun "$tmp"
check "OUT containing PLATFORM_IMAGE_DIR: refused" nonzero "contains"
expect "OUT containing PLATFORM_IMAGE_DIR: sentinel survives" test -f "$tmp/d/sentinel"
orun "$tmp/un"
check "an unmarked existing dir: refused" nonzero "not written by this script"
expect "an unmarked existing dir: sentinel survives" test -f "$tmp/un/sentinel"
orun ""
check "an empty OUT: refused" nonzero "PLATFORM_IMAGE_OUT is empty"
orun /
check "OUT = /: refused" nonzero "root directory"
orun "$ROOT/docs"
check "OUT inside the checkout, outside .platform-image: refused" nonzero "outside .platform-image"
expect "OUT inside the checkout: docs survive" test -d "$ROOT/docs"
orun "$tmp/new/../un"
check "OUT with '..' to an unmarked dir: refused" nonzero "'..' component"
expect "'..' case: sentinel survives" test -f "$tmp/un/sentinel"
expect "'..' case: no marker written" test ! -e "$tmp/un/.platform-image-out"
expect "'..' case: nothing fetched" test ! -e "$tmp/log"
orun "relative/out"
check "a relative OUT: refused" nonzero "not an absolute path"
# a/./b and a trailing slash behave like the plain path.
rm -rf "$tmp/d" "$tmp/out"
for v in "$tmp/./out" "$tmp/out/" "$tmp//out"; do
	brun "$stub:$tools" --check
	orun "$v"
	check "OUT $v: accepted like the plain path" 0 "OK, 13 artefacts"
	expect "OUT $v: marker in the plain path" test -f "$tmp/out/.platform-image-out"
	rm -rf "$tmp/d" "$tmp/out"
done
orun "$tmp/un/./"
check "OUT unmarked with ./ and slash: refused" nonzero "not written by this script"
expect "unmarked with ./: sentinel survives" test -f "$tmp/un/sentinel"
# A fresh dir and a marked dir are accepted (check mode, then a full run).
rm -rf "$tmp/d" "$tmp/out"
brun "$stub:$tools" --check
check "a fresh OUT: accepted" 0 "check: OK"
brun "$stub:$tools"
check "build writes the marker" 0 "OK, 13 artefacts"
expect "the output dir carries the ownership marker" test -f "$tmp/out/.platform-image-out"
expect "the marker is not in SHA256SUMS" test "$(wc -l <"$tmp/out/SHA256SUMS")" -eq 13
: >"$tmp/out/stale"
brun "$stub:$tools"
check "a marked OUT: accepted" 0 "OK, 13 artefacts"
expect "a marked OUT is rebuilt: the stale file is gone" test ! -e "$tmp/out/stale"

# The fetch directory is canonical before the overlap guard: a ".." under a
# missing parent is refused, and the marked OUT it names survives.
rm -rf "$tmp/d" "$tmp/out" "$tmp/missing" "$tmp/result"
mkdir -p "$tmp/result"
: >"$tmp/result/.platform-image-out"
: >"$tmp/result/sentinel"
rm -f "$tmp/log"
RC=0
OUT=$(PATH="$stub:$tools" PLATFORM_IMAGE_FETCH=$tmp/fetch BB_LOG=$tmp/log BB_MACHINE=$want \
	PLATFORM_IMAGE_OUT=$tmp/result "$real_bash" "$script" "$tmp/missing/../result" 2>&1) || RC=$?
check "DIR with '..' under a missing parent: refused" nonzero "contains a '..' component"
expect "DIR with '..': nothing fetched or built" test ! -e "$tmp/log"
expect "DIR with '..': the marked OUT sentinel survives" test -f "$tmp/result/sentinel"
rm -rf "$tmp/result"

# bitbake -e prints SOURCE_DATE_EPOCH exported (OE-core) or plain; the last
# value wins; only a decimal integer is accepted.
rm -rf "$tmp/d" "$tmp/out"
BB_E_OUT='export SOURCE_DATE_EPOCH="1700000000"' brun "$stub:$tools"
check "exported SOURCE_DATE_EPOCH: build ok" 0 "OK, 13 artefacts"
expect "exported SOURCE_DATE_EPOCH: in build-info" grep -q '^SOURCE_DATE_EPOCH=1700000000$' "$tmp/out/build-info.txt"
rm -rf "$tmp/d" "$tmp/out"
BB_E_OUT='SOURCE_DATE_EPOCH="1700000001"' brun "$stub:$tools"
check "plain SOURCE_DATE_EPOCH: build ok" 0 "OK, 13 artefacts"
expect "plain SOURCE_DATE_EPOCH: in build-info" grep -q '^SOURCE_DATE_EPOCH=1700000001$' "$tmp/out/build-info.txt"
rm -rf "$tmp/d" "$tmp/out"
BB_E_OUT=$(printf '%s\n' 'SOURCE_DATE_EPOCH="1"' 'export SOURCE_DATE_EPOCH="1700000002"') brun "$stub:$tools"
check "two SOURCE_DATE_EPOCH lines: build ok" 0 "OK, 13 artefacts"
expect "two lines: the last wins" grep -q '^SOURCE_DATE_EPOCH=1700000002$' "$tmp/out/build-info.txt"
rm -rf "$tmp/d" "$tmp/out"
BB_E_OUT='export SOURCE_DATE_EPOCH="12ab"' brun "$stub:$tools"
check "non-numeric SOURCE_DATE_EPOCH: dies" nonzero "no SOURCE_DATE_EPOCH in bitbake -e"
# The plain form passes the old anchored sed, so only the decimal check refuses it.
rm -rf "$tmp/d" "$tmp/out"
BB_E_OUT='SOURCE_DATE_EPOCH="12ab"' brun "$stub:$tools"
check "plain non-numeric SOURCE_DATE_EPOCH: dies" nonzero "no SOURCE_DATE_EPOCH in bitbake -e"
expect "plain non-numeric SOURCE_DATE_EPOCH: no artefacts" test ! -e "$tmp/out"
rm -rf "$tmp/d" "$tmp/out"
BB_E_OUT='' brun "$stub:$tools"
check "no SOURCE_DATE_EPOCH: dies" nonzero "no SOURCE_DATE_EPOCH in bitbake -e"
rm -rf "$tmp/d" "$tmp/out"
brun "$stub:$tools"
check "default stub (exported form): build ok" 0 "OK, 13 artefacts"

# build-info names this checkout's commit and whether platform-image/ is dirty.
info=$(cat "$tmp/out/build-info.txt")
head=$(git -C "$ROOT" rev-parse HEAD)
expect "build-info holds checkout_commit" test "${info##*"checkout_commit=$head"*}" != "$info"
expect "build-info holds the dirty marker" test "${info##*"platform_image_dirty="*}" != "$info"
expect "build-info holds the dirty sha256" test "${info##*"platform_image_dirty_sha256="*}" != "$info"

# A conf/auto.conf the templates do not know sets EXTRA_IMAGE_FEATURES: bitbake -e
# shows it, and the build is refused before bitbake builds anything.
rm -rf "$tmp/d" "$tmp/out"
brun "$stub:$tools"
printf 'EXTRA_IMAGE_FEATURES = "debug-tweaks"\n' >"$tmp/d/build/conf/auto.conf"
rm -rf "$tmp/out"
BB_EXTRA_FEATURES=debug-tweaks brun "$stub:$tools"
check "auto.conf: refused before bitbake" nonzero "holds configuration this script did not write (auto.conf)"
expect "auto.conf: bitbake built nothing" test -z "$(bbtargets)"
# with ALLOW_DIRTY=1 the effective-value check still refuses debug-tweaks
rm -rf "$tmp/out"
ALLOW_DIRTY=1 BB_EXTRA_FEATURES=debug-tweaks brun "$stub:$tools"
check "auto.conf + ALLOW_DIRTY=1: effective EXTRA_IMAGE_FEATURES still refused" nonzero "EXTRA_IMAGE_FEATURES holds debug-tweaks"

# An auto.conf that sets IMAGE_FEATURES (the effective values look fine) is
# refused; so is a site.conf; ALLOW_DIRTY=1 builds, records dirty=yes and a hash.
rm -rf "$tmp/d" "$tmp/out"
brun "$stub:$tools"
printf 'IMAGE_FEATURES = "ssh-server-dropbear"\n' >"$tmp/d/build/conf/auto.conf"
rm -rf "$tmp/out"
brun "$stub:$tools"
check "auto.conf IMAGE_FEATURES: refused" nonzero "auto.conf"
rm -f "$tmp/d/build/conf/auto.conf"
printf 'BB_NUMBER_THREADS = "1"\n' >"$tmp/d/build/conf/site.conf"
rm -rf "$tmp/out"
brun "$stub:$tools"
check "site.conf: refused" nonzero "site.conf"
rm -rf "$tmp/out"
ALLOW_DIRTY=1 brun "$stub:$tools"
check "site.conf + ALLOW_DIRTY=1: builds" 0 "OK, 13 artefacts"
einfo=$(cat "$tmp/out/build-info.txt")
expect "ALLOW_DIRTY=1 records dirty=yes" test "${einfo##*"platform_image_dirty=yes"*}" != "$einfo"
sitesha=$(sha256sum <"$tmp/d/build/conf/site.conf" | sed 's/ .*//')
expect "ALLOW_DIRTY=1 records the site.conf hash" test "${einfo##*"platform_image_extra_conf=site.conf:$sitesha"*}" != "$einfo"
vout=$(bash "$ROOT/scripts/platform-image-verify.sh" "$tmp/out" 2>&1 || true)
expect "the verifier rejects that output without --allow-dirty" test "${vout##*"platform_image_dirty=yes"*}" != "$vout"
rm -rf "$tmp/d" "$tmp/out"
BB_INIT=other brun "$stub:$tools"
check "a different effective INIT_MANAGER: refused" nonzero "INIT_MANAGER is 'other'"
rm -rf "$tmp/d" "$tmp/out"
brun "$stub:$tools"
check "no override: build ok again" 0 "OK, 13 artefacts"

# The dtb BOOT_FILES publishes is a literal; the machine comes from the lock.
# The effective KERNEL_DEVICETREE must list it (by basename), else the build
# dies before bitbake builds anything and before anything is published.
dtb=imx95-19x19-frdm-pro-trusted.dtb
for kdt in freescale/imx95-19x19-frdm-pro.dtb \
	"freescale/imx95-19x19-frdm-pro.dtb freescale/x-$dtb freescale/$dtb.dtbo" ""; do
	rm -rf "$tmp/d" "$tmp/out"
	BB_KDT=$kdt brun "$stub:$tools"
	check "KERNEL_DEVICETREE '$kdt': dies naming the dtb and the value" nonzero \
		"platform-image-build: $dtb is not in the effective KERNEL_DEVICETREE of $want ($kdt)"
	expect "KERNEL_DEVICETREE '$kdt': bitbake built nothing" test -z "$(bbtargets)"
	expect "KERNEL_DEVICETREE '$kdt': nothing published" test ! -e "$tmp/out"
done
rm -rf "$tmp/d" "$tmp/out"
BB_NOKDT=1 brun "$stub:$tools"
check "no KERNEL_DEVICETREE in bitbake -e: dies" nonzero "$dtb is not in the effective KERNEL_DEVICETREE of $want ()"
expect "no KERNEL_DEVICETREE: bitbake built nothing" test -z "$(bbtargets)"
expect "no KERNEL_DEVICETREE: nothing published" test ! -e "$tmp/out"
rm -rf "$tmp/d" "$tmp/out"
PI_DEBUG=1 BB_KDT=freescale/imx95-19x19-frdm-pro.dtb brun "$stub:$tools"
check "PI_DEBUG=1, KERNEL_DEVICETREE without the dtb: dies" nonzero "$dtb is not in the effective KERNEL_DEVICETREE"
expect "PI_DEBUG=1, KERNEL_DEVICETREE without the dtb: bitbake built nothing" test -z "$(bbtargets)"
rm -rf "$tmp/d" "$tmp/out"
BB_KDT="freescale/imx95-19x19-frdm.dtb freescale/$dtb freescale/imx95-19x19-frdm-pro.dtb" brun "$stub:$tools"
check "KERNEL_DEVICETREE with several entries, one the dtb: builds" 0 "OK, 13 artefacts"
expect "several entries: the dtb is published" test -f "$tmp/out/$dtb"
rm -rf "$tmp/d" "$tmp/out"
BB_KDT=$dtb brun "$stub:$tools"
check "KERNEL_DEVICETREE naming the dtb without a directory: builds" 0 "OK, 13 artefacts"

# The fTPM NV backend (docs/ftpm/build.md) is one selection for this build and for
# scripts/secure-world-build.sh. The stub bitbake sees the exported value only
# when the script passes TRUSTED_IMX95_FTPM_NV through BB_ENV_PASSTHROUGH_ADDITIONS,
# so a build that succeeds with rpmb or reefs exported shows the value reached
# bitbake; a bitbake that uses another value fails the build closed.
for nv in reefs rpmb; do
	rm -rf "$tmp/d" "$tmp/out"
	TRUSTED_IMX95_FTPM_NV=$nv brun "$stub:$tools"
	check "TRUSTED_IMX95_FTPM_NV=$nv exported: reaches bitbake, build ok" 0 "OK, 13 artefacts" "fTPM NV backend $nv"
	expect "$nv: build-info.txt records U-Boot's selection as uboot_ftpm_nv" grep -qx "uboot_ftpm_nv=$nv" "$tmp/out/build-info.txt"
done
rm -rf "$tmp/d" "$tmp/out"
brun "$stub:$tools"
check "no TRUSTED_IMX95_FTPM_NV: the recipe default, reefs" 0 "OK, 13 artefacts" "fTPM NV backend reefs"
# An exported value that a conf assignment overrides in bitbake: refused before building.
for pair in rpmb:reefs reefs:rpmb; do
	rm -rf "$tmp/d" "$tmp/out"
	TRUSTED_IMX95_FTPM_NV=${pair%%:*} BB_NV=${pair##*:} brun "$stub:$tools"
	check "exported ${pair%%:*}, bitbake uses ${pair##*:}: fails closed" nonzero "the fTPM NV backends disagree" "'${pair%%:*}' in the environment" "bitbake uses '${pair##*:}'"
	expect "exported ${pair%%:*}, bitbake uses ${pair##*:}: bitbake built nothing" test -z "$(bbtargets)"
	expect "exported ${pair%%:*}, bitbake uses ${pair##*:}: nothing published" test ! -e "$tmp/out"
done
# OP-TEE's selection (bitbake -e optee-os) must be the TA's, the comparison the
# optee-os do_compile pre-function makes; the build reports a disagreement before
# bitbake builds anything, and prints the level line the image carries.
for nv in reefs rpmb; do
	rm -rf "$tmp/d" "$tmp/out"
	case $nv in
	reefs) level="ftpm-nv-level: REE FS, no rollback protection" ;;
	*) level="ftpm-nv-level: RPMB" ;;
	esac
	TRUSTED_IMX95_FTPM_NV=$nv brun "$stub:$tools"
	check "$nv: OP-TEE agrees with the TA: builds and prints the level line" 0 "OK, 13 artefacts" "platform-image-build: fTPM NV protection level '$level' (optee-ftpm)"
	expect "$nv: optee-ftpm, then optee-os, are queried before any image" meta_starts "optee-ftpm optee-os trusted-imx95-image "
done
for pair in reefs:rpmb rpmb:reefs; do
	rm -rf "$tmp/d" "$tmp/out"
	TRUSTED_IMX95_FTPM_NV=${pair%%:*} BB_OS_NV=${pair##*:} brun "$stub:$tools"
	check "TA ${pair%%:*}, optee-os ${pair##*:}: fails closed, naming both values" nonzero "optee-os: TRUSTED_IMX95_FTPM_NV is '${pair##*:}', the TA (bitbake -e optee-ftpm) uses '${pair%%:*}'"
	expect "TA ${pair%%:*}, optee-os ${pair##*:}: bitbake built nothing" test -z "$(bbtargets)"
	expect "TA ${pair%%:*}, optee-os ${pair##*:}: no image target queried" no_image_queried
	expect "TA ${pair%%:*}, optee-os ${pair##*:}: nothing published" test ! -e "$tmp/out"
done
# U-Boot's selection (bitbake -e u-boot-imx) must be the TA's as well.
for pair in reefs:rpmb rpmb:reefs reefs:; do
	rm -rf "${tmp:?}/d" "${tmp:?}/out"
	TRUSTED_IMX95_FTPM_NV=${pair%%:*} BB_UB_NV=${pair##*:} brun "$stub:$tools"
	check "TA ${pair%%:*}, U-Boot '${pair##*:}': fails closed, naming both values" nonzero "bitbake -e u-boot-imx: TRUSTED_IMX95_FTPM_NV is '${pair##*:}', the TA (bitbake -e optee-ftpm) uses '${pair%%:*}'"
	expect "TA ${pair%%:*}, U-Boot '${pair##*:}': bitbake built nothing" test -z "$(bbtargets)"
	expect "TA ${pair%%:*}, U-Boot '${pair##*:}': nothing published" test ! -e "$tmp/out"
done
rm -rf "${tmp:?}/d" "${tmp:?}/out"
BB_NOUBNV=1 brun "$stub:$tools"
check "no TRUSTED_IMX95_FTPM_NV in bitbake -e u-boot-imx: fails" nonzero "bitbake -e u-boot-imx: TRUSTED_IMX95_FTPM_NV is '', the TA"
expect "no TRUSTED_IMX95_FTPM_NV for U-Boot: bitbake built nothing" test -z "$(bbtargets)"
rm -rf "$tmp/d" "$tmp/out"
BB_OS_FAIL=1 brun "$stub:$tools"
check "a failing bitbake -e optee-os: fails closed" nonzero "bitbake -e optee-os failed"
expect "a failing bitbake -e optee-os: bitbake built nothing" test -z "$(bbtargets)"
expect "a failing bitbake -e optee-os: no image target queried" no_image_queried
expect "a failing bitbake -e optee-os: nothing published" test ! -e "$tmp/out"
# A value that is neither backend is refused.
rm -rf "$tmp/d" "$tmp/out"
BB_NV=emmc brun "$stub:$tools"
check "bitbake uses an unknown backend: refused" nonzero "TRUSTED_IMX95_FTPM_NV is 'emmc', not reefs or rpmb"
# The debug image refuses the effective rpmb, set in the environment or in a conf file.
rm -rf "$tmp/d" "$tmp/out"
PI_DEBUG=1 TRUSTED_IMX95_FTPM_NV=rpmb brun "$stub:$tools"
check "debug image, rpmb exported: refused" nonzero "the debug image is for development boards only"
expect "debug image, rpmb exported: bitbake built nothing" test -z "$(bbtargets)"
rm -rf "$tmp/d" "$tmp/out"
PI_DEBUG=1 BB_NV=rpmb brun "$stub:$tools"
check "debug image, rpmb in a conf file: refused" nonzero "the debug image is for development boards only"
rm -rf "$tmp/d" "$tmp/out"
PI_DEBUG=1 TRUSTED_IMX95_FTPM_NV=reefs brun "$stub:$tools"
check "debug image, reefs: builds" 0 "OK, 20 artefacts"
rm -rf "$tmp/d" "$tmp/out"
# Nothing exported (Codex round 4): bitbake's value is still compared with the
# standalone build's. A bitbake that uses rpmb from configuration the standalone
# build does not see is refused; an auto.conf requiring an .inc that sets rpmb is
# seen by both, so the two agree and the image builds.
BB_NV=rpmb brun "$stub:$tools"
check "nothing exported, bitbake uses rpmb, the standalone build reefs: fails closed" nonzero "the fTPM NV backends disagree" "'reefs' in the recipe default" "bitbake uses 'rpmb'"
expect "nothing exported, backends disagree: bitbake built nothing" test -z "$(bbtargets)"
expect "nothing exported, backends disagree: nothing published" test ! -e "$tmp/out"
mkdir -p "$tmp/d/build/conf"
printf 'TRUSTED_IMX95_FTPM_NV = "rpmb"\n' >"$tmp/d/build/conf/nv.inc"
printf 'require nv.inc\n' >"$tmp/d/build/conf/auto.conf"
ALLOW_DIRTY=1 BB_NV=rpmb brun "$stub:$tools"
check "auto.conf requiring an .inc that sets rpmb: both builds use rpmb" 0 "OK, 13 artefacts" "fTPM NV backend rpmb" "$tmp/d/build/conf/auto.conf"
rm -rf "$tmp/out"
ALLOW_DIRTY=1 BB_NV=rpmb TRUSTED_IMX95_FTPM_NV=reefs brun "$stub:$tools"
check "reefs exported against rpmb in an included .inc: fails closed" nonzero "the fTPM NV backends disagree" "'reefs' in the environment"
expect "reefs exported against an included rpmb: bitbake built nothing" test -z "$(bbtargets)"
rm -rf "$tmp/out"
printf "include \${TOPDIR}/conf/nv.inc\\n" >"$tmp/d/build/conf/auto.conf"
ALLOW_DIRTY=1 BB_NV=rpmb brun "$stub:$tools"
check "an include the standalone build cannot resolve: refused" nonzero "cannot be resolved here" "$tmp/d/build/conf/auto.conf"
expect "an unresolvable include: bitbake built nothing" test -z "$(bbtargets)"
rm -rf "$tmp/d" "$tmp/out"

# An ignored input (.git/info/exclude) that BitBake still loads is dirty. The
# build runs from a scratch git copy of the script and platform-image/.
sc=$tmp/scratch-clone
rm -rf "$sc" "$tmp/d" "$tmp/out"
mkdir -p "$sc/scripts" "$sc/secure-world"
cp "$script" "$ROOT/scripts/platform-image-effective.sh" "$ROOT/scripts/platform-image-layers.sh" "$ROOT/scripts/ftpm-nv-select.sh" "$sc/scripts/"
# The device-tree gate and its checkers, which read the window from the lock.
cp "$ROOT/scripts/platform-image-dt-check.sh" "$ROOT/scripts/dtb-secure-window-check.py" "$ROOT/scripts/dma-posture-check.py" "$sc/scripts/"
cp "$ROOT/secure-world/bsp.lock" "$sc/secure-world/"
cp -R "$ROOT/platform-image" "$sc/platform-image"
git -C "$sc" init -q
git -C "$sc" add -A
git -C "$sc" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -q -m scratch
sbrun() {
	RC=0
	OUT=$(PATH=$stub:$tools PLATFORM_IMAGE_FETCH=$tmp/fetch BB_LOG=$tmp/log BB_MACHINE=$want \
		PLATFORM_IMAGE_OUT=$tmp/out "$real_bash" "$sc/scripts/platform-image-build.sh" "$tmp/d" 2>&1) || RC=$?
}
sbrun
check "scratch clone, clean: build ok" 0 "OK, 13 artefacts"
expect "scratch clone, clean: dirty=no" grep -q '^platform_image_dirty=no$' "$tmp/out/build-info.txt"
rm -rf "$tmp/d" "$tmp/out"
echo "platform-image/hidden.bbappend" >>"$sc/.git/info/exclude"
echo "# loaded by BBFILES" >"$sc/platform-image/hidden.bbappend"
sbrun
check "scratch clone, ignored bbappend: build ok" 0 "OK, 13 artefacts"
expect "an ignored input records dirty=yes" grep -q '^platform_image_dirty=yes$' "$tmp/out/build-info.txt"

# --repro: two builds in separate directories, compared, published on a match.
rm -rf "$tmp/d" "$tmp/out" "$tmp"/d.repro-* "$tmp"/out.repro-*
BB_TS_SEQ="$tmp/seq" brun "$stub:$tools" --repro
check "--repro: deterministic stub passes" 0 "OK, 13 artefacts" "two builds identical"
expect "--repro: bitbake ran twice" test "$(wc -l <"$tmp/log")" -eq 4
expect "--repro: SHA256SUMS published and verifies" bash -c "cd '$tmp/out' && sha256sum -c --quiet SHA256SUMS"
expect "--repro: build-info published" test -f "$tmp/out/build-info.txt"
expect "--repro: the marker is published" test -f "$tmp/out/.platform-image-out"
expect "--repro: build 1 had its own directory" test -d "$tmp/d.repro-a/build/conf"
expect "--repro: build 2 had its own directory" test -d "$tmp/d.repro-b/build/conf"
expect "--repro: staged outputs removed" test ! -e "$tmp/out.repro-a" -a ! -e "$tmp/out.repro-b"
# A second run empties the two directories first.
: >"$tmp/d.repro-a/stale"
BB_TS_SEQ="$tmp/seq" brun "$stub:$tools" --repro
check "--repro: a second run passes" 0 "two builds identical"
expect "--repro: the stale file in a build directory is gone" test ! -e "$tmp/d.repro-a/stale"
# Each --repro build has its own SSTATE_DIR, empty when bitbake starts.
rm -f "$tmp/log.sstate"
BB_TS_SEQ="$tmp/seq" brun "$stub:$tools" --repro
expect "--repro: two bitbake runs recorded an SSTATE_DIR" test "$(wc -l <"$tmp/log.sstate")" -eq 2
expect "--repro: build 1 SSTATE_DIR is its own and empty" test "$(sed -n 1p "$tmp/log.sstate")" = "$tmp/d.repro-a/sstate-cache 0"
expect "--repro: build 2 SSTATE_DIR is its own and empty" test "$(sed -n 2p "$tmp/log.sstate")" = "$tmp/d.repro-b/sstate-cache 0"

rm -rf "$tmp/d" "$tmp/out" "$tmp"/d.repro-* "$tmp"/out.repro-*
BB_NONDET=1 BB_TS_SEQ="$tmp/seq" brun "$stub:$tools" --repro
check "--repro: a nondeterministic artefact fails" nonzero "tar.zst differs" "not reproducible" "nothing published"
expect "--repro: nothing published" test ! -e "$tmp/out"

# Build 2 of --repro has a fixed build stamp, not build 1's wall clock (#160).
rm -rf "$tmp/d" "$tmp/out" "$tmp"/d.repro-* "$tmp"/out.repro-*
BB_TS_SEQ="$tmp/seq" brun "$stub:$tools" --repro
check "--repro: build 2's stamp is reported" 0 "build stamp 20380119031407 (not the wall clock)" "two builds identical"
# logline LINE: LINE is a whole line of the stub's bitbake log.
logline() { local l; while IFS= read -r l; do [ "$l" != "$1" ] || return 0; done <"$tmp/log"; return 1; }
expect "--repro: build 1 runs on the wall clock (no -R)" logline "bitbake trusted-imx95-image"
expect "--repro: build 2 reads its stamp file (-R)" logline "bitbake -R $tmp/d.repro-b/repro-stamp.conf trusted-imx95-image"
expect "--repro: the stamp file sets DATE, TIME and DATETIME" test "$(cat "$tmp/d.repro-b/repro-stamp.conf")" = "$(printf 'DATE = "20380119"\nTIME = "031407"\nDATETIME = "20380119031407"')"
expect "--repro: build 1 has no stamp file" test ! -e "$tmp/d.repro-a/repro-stamp.conf"
# A stamp that reaches the wic image is caught: the two builds differ.
rm -rf "$tmp/d" "$tmp/out" "$tmp"/d.repro-* "$tmp"/out.repro-*
BB_STAMPLEAK=1 BB_TS_SEQ="$tmp/seq" brun "$stub:$tools" --repro
check "--repro: a build stamp in the wic image fails" nonzero "wic.zst differs" "not reproducible" "nothing published"
expect "--repro: a stamp leak publishes nothing" test ! -e "$tmp/out"
# A malformed stamp is refused before bitbake builds.
rm -rf "$tmp/d" "$tmp/out" "$tmp"/d.repro-* "$tmp"/out.repro-*
PLATFORM_IMAGE_REPRO_STAMP=2038-01-19 brun "$stub:$tools"
check "a malformed PLATFORM_IMAGE_REPRO_STAMP is refused" nonzero "must be 14 digits"
expect "a malformed stamp builds nothing" test ! -e "$tmp/out"

# An existing, unmarked directory is never emptied.
rm -rf "$tmp/d" "$tmp/out" "$tmp"/d.repro-* "$tmp"/out.repro-*
mkdir -p "$tmp/d.repro-a"
: >"$tmp/d.repro-a/sentinel"
BB_TS_SEQ="$tmp/seq" brun "$stub:$tools" --repro
check "--repro: an unmarked directory is refused" nonzero "was not written by --repro"
expect "--repro: the unmarked directory survives" test -f "$tmp/d.repro-a/sentinel"
rm -rf "$tmp/d.repro-a"

# --check with --repro builds and fetches nothing.
rm -rf "$tmp/d" "$tmp/out" "$tmp"/d.repro-* "$tmp"/out.repro-*
brun "$stub:$tools" --repro --check
check "--repro --check: passes" 0 "check: --repro:" "check: OK, nothing fetched or built"
expect "--repro --check: no bitbake, no fetch" test ! -e "$tmp/log"
expect "--repro --check: no directories" test ! -e "$tmp/d.repro-a" -a ! -e "$tmp/out"

# Python byte-code caches in the fetched layer checkouts: a file under a __pycache__
# directory is removed before the fetch only when git reports it as ignored and
# untracked; a tracked or not-ignored one fails closed and nothing is removed.
cat >"$tmp/fetch-st" <<'EOF'
#!/bin/sh
# Records what platform-image-fetch.sh would see, then lays out the stub layers.
for l in bitbake openembedded-core; do
	git -C "$2/sources/$l" status --porcelain --untracked-files=all --ignored
done >"$FETCH_ST_LOG" 2>&1
exec "${0%-st}" "$@"
EOF
chmod +x "$tmp/fetch-st"
pyc_bb=$tmp/d/sources/bitbake/lib/bb/__pycache__/a.cpython-312.pyc
pyc_oe=$tmp/d/sources/openembedded-core/meta/lib/oe/__pycache__/b.cpython-312.pyc
mklayers() { # bitbake and openembedded-core checkouts whose __pycache__ files are git-ignored
	rm -rf "$tmp/d" "$tmp/out" "$tmp/st.log"
	for l in bitbake openembedded-core; do
		git init -q "$tmp/d/sources/$l"
		printf '__pycache__/\n*.pyc\n' >"$tmp/d/sources/$l/.git/info/exclude"
	done
	mkdir -p "${pyc_bb%/*}" "${pyc_oe%/*}"
	printf 'bb\n' >"$pyc_bb"
	printf 'oe\n' >"$pyc_oe"
}
mklayers
FETCH=$tmp/fetch-st brun "$stub:$tools"
check "ignored __pycache__ files: build ok" 0 "OK, 13 artefacts"
expect "ignored __pycache__ files: bitbake's is removed" test ! -e "$pyc_bb"
expect "ignored __pycache__ files: openembedded-core's is removed" test ! -e "$pyc_oe"
expect "ignored __pycache__ files: the emptied __pycache__ directories are removed" test ! -e "${pyc_bb%/*}" -a ! -e "${pyc_oe%/*}"
expect "ignored __pycache__ files: they are gone before the fetcher is called" test -e "$tmp/st.log" -a ! -s "$tmp/st.log"
mklayers
printf 'stray\n' >"$tmp/d/sources/bitbake/lib/bb/stray.pyc"
FETCH=$tmp/fetch-st brun "$stub:$tools"
check "an ignored file outside __pycache__: build ok" 0 "OK, 13 artefacts"
expect "an ignored file outside __pycache__: it is kept" test "$(cat "$tmp/d/sources/bitbake/lib/bb/stray.pyc")" = stray
expect "an ignored file outside __pycache__: the __pycache__ file beside it is removed" test ! -e "$pyc_bb"
mklayers
git -C "$tmp/d/sources/openembedded-core" add -f meta/lib/oe/__pycache__/b.cpython-312.pyc
FETCH=$tmp/fetch-st brun "$stub:$tools"
check "a tracked __pycache__ file: fails closed and names it" nonzero "not removing it" "meta/lib/oe/__pycache__/b.cpython-312.pyc"
expect "a tracked __pycache__ file: it is kept" test "$(cat "$pyc_oe")" = oe
expect "a tracked __pycache__ file: nothing is removed" test "$(cat "$pyc_bb")" = bb
expect "a tracked __pycache__ file: nothing fetched or built" test ! -e "$tmp/st.log" -a ! -e "$tmp/log"
mklayers
printf '*.pyc\n!b.cpython-312.pyc\n' >"$tmp/d/sources/openembedded-core/.git/info/exclude"
FETCH=$tmp/fetch-st brun "$stub:$tools"
check "an untracked, not ignored __pycache__ file: fails closed and names it" nonzero "not removing it" "meta/lib/oe/__pycache__/b.cpython-312.pyc"
expect "an untracked, not ignored __pycache__ file: it is kept" test "$(cat "$pyc_oe")" = oe
expect "an untracked, not ignored __pycache__ file: nothing is removed" test "$(cat "$pyc_bb")" = bb
rm -rf "$tmp/d" "$tmp/out"

# Options.
brun "$stub:$tools" --bogus
check "an unknown option: fails" nonzero "unknown option --bogus"

# The artefacts directory is git-ignored.
expect ".platform-image/ is git-ignored" git -C "$ROOT" check-ignore -q .platform-image/out/SHA256SUMS

finish

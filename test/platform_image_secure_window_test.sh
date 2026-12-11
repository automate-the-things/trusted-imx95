#!/usr/bin/env bash
# The image's board device tree keeps Linux off the System Manager's secure
# window (docs/plans/377.md slice 6, docs/secure-world/linux-reservations.md
# "The image's device tree"). Offline: no dtc, no bitbake.
#
# (a) The source's window equals SM_SECURE_BASE..SM_SECURE_END of
#     secure-world/bsp.lock, the CMA pool starts at SM_SECURE_END + 1, and the
#     pool's size fits below its upper bound; a lock copy with a moved window,
#     and source mutants, fail.
# (b) A blob built here with Python struct, with the reserved-memory layout
#     #440 recorded for the BSP board tree plus the source's two values, passes
#     scripts/dtb-secure-window-check.py --dtb (PASS pool, PASS coverage, no
#     gap); the same blob without them fails.
# (c) KERNEL_DEVICETREE names the one trusted blob; the kernel append stages
#     the source; the build script publishes that blob.
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

CHK="$ROOT/scripts/dtb-secure-window-check.py"
LOCK="$ROOT/secure-world/bsp.lock"
PI="$ROOT/platform-image"
DTS_REL=recipes-kernel/linux/files/imx95-19x19-frdm-pro-trusted.dts
DTS="$PI/$DTS_REL"
DTB_NAME=imx95-19x19-frdm-pro-trusted.dtb
KDT_WANT="KERNEL_DEVICETREE = \"freescale/$DTB_NAME\""
# The ten BSP blobs meta-imx-bsp's machine conf (lf-6.18.37-2.1.0) appends under
# use-nxp-bsp: an :append outlives KDT_WANT, so the distro conf removes each.
KDT_BSP="imx95-19x19-frdm-pro imx95-19x19-frdm-pro-aqr113c imx95-19x19-frdm-pro-aud-hat
imx95-19x19-frdm-pro-dual-os08a20-isp imx95-19x19-frdm-pro-inmate imx95-19x19-frdm-pro-neutron
imx95-19x19-frdm-pro-os08a20-isp imx95-19x19-frdm-pro-os08a20-combo-isp imx95-19x19-frdm-pro-root
imx95-19x19-frdm-pro-waveshare-7inch-c-panel"
W="$TMP_ROOT/fdt-writer.py"

# The default CMA pool's size in the BSP board tree, as #440 recorded it
# (docs/secure-world/linux-reservations.md, "Real read of linux-imx").
POOL_SIZE=0x3C000000

# The exact cell lists of the source: the node's size and the pool's first
# address are derived from the two window values, never typed again.
REG_LINE='reg = <0 TRUSTED_SM_SECURE_BASE 0 (TRUSTED_SM_SECURE_END - TRUSTED_SM_SECURE_BASE + 1)>;'
RANGES_LINE='alloc-ranges = <0 (TRUSTED_SM_SECURE_END + 1) 0 (TRUSTED_CMA_LIMIT - TRUSTED_SM_SECURE_END - 1)>;'

# trim TEXT: TEXT without leading and trailing white space, in T.
trim() {
	T=${1#"${1%%[![:space:]]*}"}
	T=${T%"${T##*[![:space:]]}"}
}

# lock_val NAME FILE: the value of the one NAME=0x... line of FILE; empty when
# there is none or more than one.
lock_val() {
	local line v="" n=0
	while IFS= read -r line; do
		if [[ $line =~ ^$1=(0x[0-9A-Fa-f]+)$ ]]; then
			v=${BASH_REMATCH[1]}
			n=$((n + 1))
		fi
	done <"$2"
	[ "$n" -eq 1 ] && echo "$v"
}

# source_check DTS LOCK: one line per way the source departs from the lock or
# from its shape; nothing when it holds. Sets SRC_BASE, SRC_END, SRC_LIMIT.
source_check() {
	local dts=$1 lock=$2 line name inc=0 reg=0 rng=0 nomap=0 node="" lbase lend
	SRC_BASE="" SRC_END="" SRC_LIMIT=""
	while IFS= read -r line; do
		trim "$line"
		if [[ $T =~ ^#define[[:space:]]+(TRUSTED_[A-Z_]+)[[:space:]]+(0x[0-9a-fA-F]+)$ ]]; then
			name=${BASH_REMATCH[1]}
			case $name in
			TRUSTED_SM_SECURE_BASE) SRC_BASE=${BASH_REMATCH[2]} ;;
			TRUSTED_SM_SECURE_END) SRC_END=${BASH_REMATCH[2]} ;;
			TRUSTED_CMA_LIMIT) SRC_LIMIT=${BASH_REMATCH[2]} ;;
			esac
		fi
		[ "$T" = '#include "imx95-19x19-frdm-pro.dts"' ] && inc=$((inc + 1))
		[ "$T" = "$REG_LINE" ] && reg=$((reg + 1))
		[ "$T" = "$RANGES_LINE" ] && rng=$((rng + 1))
		[ "$T" = "no-map;" ] && nomap=$((nomap + 1))
		[[ $T =~ ^sm-secure@([0-9a-f]+)[[:space:]]*\{$ ]] && node=${BASH_REMATCH[1]}
		[[ $T == *"/plugin/"* ]] && echo "the source is an overlay (/plugin/); it must be a board source"
		[[ $T == *rcec* ]] && echo "the source names rcec (row 377 slice 7b): $T"
	done <"$dts"
	[ "$inc" -eq 1 ] || echo "the source does not include the BSP's imx95-19x19-frdm-pro.dts once"
	[ "$reg" -eq 1 ] || echo "the window node's reg is not, once: $REG_LINE"
	[ "$rng" -eq 1 ] || echo "the CMA pool's alloc-ranges is not, once: $RANGES_LINE"
	[ "$nomap" -eq 1 ] || echo "the window node is not no-map, once"
	if [ -z "$SRC_BASE" ] || [ -z "$SRC_END" ] || [ -z "$SRC_LIMIT" ]; then
		echo "the source does not define TRUSTED_SM_SECURE_BASE, TRUSTED_SM_SECURE_END and TRUSTED_CMA_LIMIT"
		return
	fi
	lbase=$(lock_val SM_SECURE_BASE "$lock")
	lend=$(lock_val SM_SECURE_END "$lock")
	if [ -z "$lbase" ] || [ -z "$lend" ]; then
		echo "the lock has no single SM_SECURE_BASE and SM_SECURE_END"
		return
	fi
	[ $((SRC_BASE)) -eq $((lbase)) ] || echo "TRUSTED_SM_SECURE_BASE $SRC_BASE is not the lock's SM_SECURE_BASE $lbase"
	[ $((SRC_END)) -eq $((lend)) ] || echo "TRUSTED_SM_SECURE_END $SRC_END is not the lock's SM_SECURE_END $lend"
	[ -n "$node" ] && [ $((0x$node)) -eq $((SRC_BASE)) ] ||
		echo "the window node's unit address ${node:-none} is not TRUSTED_SM_SECURE_BASE $SRC_BASE"
	[ $((SRC_END)) -gt $((SRC_BASE)) ] || echo "the window ends before it starts"
	[ $((SRC_LIMIT - SRC_END - 1)) -ge $((POOL_SIZE)) ] ||
		echo "the CMA pool ($POOL_SIZE bytes) does not fit between the window's end $SRC_END and its upper bound $SRC_LIMIT"
}

# kdt_check PIROOT: one line per way the layer departs from building and
# publishing the one trusted blob; nothing when it holds.
kdt_check() {
	local piroot=$1 f rel line n=0 dist=0 src=0 mk=0 task=0 rm=0 w b
	local kapp=recipes-kernel/linux/linux-imx_%.bbappend
	local -A removed=()
	while IFS= read -r -d '' f; do
		rel=${f#"$piroot"/}
		while IFS= read -r line; do
			trim "$line"
			[[ $T == KERNEL_DEVICETREE* ]] || continue
			n=$((n + 1))
			if [ "$rel" = conf/distro/trusted-imx95.conf ] && [ "$T" = "$KDT_WANT" ]; then
				dist=$((dist + 1))
			elif [ "$rel" = conf/distro/trusted-imx95.conf ] && [[ $T =~ ^KERNEL_DEVICETREE:remove\ =\ \"([^\"]*)\"$ ]]; then
				rm=$((rm + 1))
				for w in ${BASH_REMATCH[1]}; do removed[$w]=1; done
			elif [ "$rel" = "$kapp" ] && [[ $T == "KERNEL_DEVICETREE:append = \"\${@oe.utils.conditional('TRUSTED_IMX95_CASE_SWITCH', '1', "* ]]; then
				:
			else
				echo "$rel sets KERNEL_DEVICETREE other than to the one trusted blob: $T"
			fi
		done <"$f"
	done < <(find "$piroot" -type f -print0)
	[ "$dist" -eq 1 ] || echo "the distro conf does not set, once: $KDT_WANT"
	[ "$rm" -eq 1 ] || echo "the distro conf does not remove the machine's BSP blobs with one KERNEL_DEVICETREE:remove line"
	for b in $KDT_BSP; do
		[ -n "${removed[freescale/$b.dtb]:-}" ] || echo "the distro conf does not remove freescale/$b.dtb"
		unset "removed[freescale/$b.dtb]"
	done
	for w in "${!removed[@]}"; do
		echo "the distro conf removes $w, which is not a BSP blob of the machine"
	done
	while IFS= read -r line; do
		trim "$line"
		[ "$T" = "SRC_URI += \"file://${DTS_REL##*/}\"" ] && src=$((src + 1))
		[[ $T == *"'dtb-\$(CONFIG_ARCH_MXC) += $DTB_NAME'"* ]] && mk=$((mk + 1))
		[ "$T" = "addtask trusted_dts after do_patch before do_configure" ] && task=$((task + 1))
	done <"$piroot/$kapp"
	[ "$src" -eq 1 ] || echo "the kernel append does not name ${DTS_REL##*/} in SRC_URI once"
	[ "$mk" -ge 1 ] || echo "the kernel append adds no freescale Makefile line for $DTB_NAME"
	[ "$task" -eq 1 ] || echo "the kernel append does not add do_trusted_dts once, after do_patch"
}

cat >"$W" <<'EOF'
# fdt-writer.py OUT [--cma START SIZE] [--secure BASE SIZE]: a flattened
# device tree with the reserved-memory layout recorded for the BSP board tree
# (docs/secure-world/linux-reservations.md, "Real read of linux-imx"). Without
# --cma the pool keeps the BSP's alloc-ranges 0x80000000-0xFEFFFFFF; --secure
# adds a no-map sm-secure node.
import struct
import sys

args = sys.argv[1:]
out = args.pop(0)
cma = (0x80000000, 0x7F000000)
secure = None
while args:
    opt = args.pop(0)
    a, b = int(args.pop(0), 0), int(args.pop(0), 0)
    if opt == "--cma":
        cma = (a, b)
    elif opt == "--secure":
        secure = (a, b)
    else:
        sys.exit("fdt-writer: unknown option " + opt)

strings = bytearray()
offsets = {}
struct_blk = bytearray()


def u32(v):
    return struct.pack(">I", v)


def cells(*vals):
    return b"".join(u32(v) for v in vals)


def reg64(base, size):
    return cells(base >> 32, base & 0xFFFFFFFF, size >> 32, size & 0xFFFFFFFF)


def pad():
    while len(struct_blk) % 4:
        struct_blk.append(0)


def begin(name):
    struct_blk.extend(u32(1) + name.encode() + b"\0")
    pad()


def end():
    struct_blk.extend(u32(2))


def prop(name, value=b""):
    if isinstance(value, str):
        value = value.encode() + b"\0"
    if name not in offsets:
        offsets[name] = len(strings)
        strings.extend(name.encode() + b"\0")
    struct_blk.extend(u32(3) + u32(len(value)) + u32(offsets[name]) + value)
    pad()


def static(name, base, size, nomap=True, compatible=None):
    begin(name)
    if compatible:
        prop("compatible", compatible)
    prop("reg", reg64(base, size))
    if nomap:
        prop("no-map")
    end()


begin("")
prop("#address-cells", cells(2))
prop("#size-cells", cells(2))
prop("compatible", "fsl,imx95-19x19-frdm-pro")
begin("memory@80000000")
prop("device_type", "memory")
prop("reg", reg64(0x80000000, 0x80000000))
end()
begin("reserved-memory")
prop("#address-cells", cells(2))
prop("#size-cells", cells(2))
prop("ranges")
begin("linux,cma")
prop("compatible", "shared-dma-pool")
prop("reusable")
prop("size", cells(0, 0x3C000000))
prop("alloc-ranges", reg64(*cma))
prop("linux,cma-default")
end()
static("vpu_boot@a0000000", 0xA0000000, 0x100000)
static("vdev0vring0@88000000", 0x88000000, 0x8000)
static("vdev0vring1@88008000", 0x88008000, 0x8000)
static("vdev1vring0@88010000", 0x88010000, 0x8000)
static("vdev1vring1@88018000", 0x88018000, 0x8000)
static("rsc-table@88220000", 0x88220000, 0x1000, nomap=False)
static("vdevbuffer@88020000", 0x88020000, 0x100000, compatible="shared-dma-pool")
static("ele-reserved@a4120000", 0xA4120000, 0x100000)
if secure:
    static("sm-secure@%x" % secure[0], secure[0], secure[1])
end()
end()
struct_blk.extend(u32(9))

rsvmap = bytes(16)
off_rsv = 40
off_struct = off_rsv + len(rsvmap)
off_strings = off_struct + len(struct_blk)
total = off_strings + len(strings)
header = struct.pack(">10I", 0xD00DFEED, total, off_struct, off_strings, off_rsv, 17, 16, 0,
                     len(strings), len(struct_blk))
with open(out, "wb") as f:
    f.write(header + rsvmap + bytes(struct_blk) + bytes(strings))
EOF

# (a) The source against the lock.
run source_check "$DTS" "$LOCK"
check "source: the window equals the lock's, the pool starts above it and fits" 0
expect "source: no departure from the lock or the shape" test -z "$OUT"
source_check "$DTS" "$LOCK" >/dev/null
expect "source: the pool's first address is SM_SECURE_END + 1" \
	test $((SRC_END + 1)) -eq $(($(lock_val SM_SECURE_END "$LOCK") + 1))
src_base=$SRC_BASE src_end=$SRC_END src_limit=$SRC_LIMIT

# lockmut NAME FROM TO: a copy of the lock with FROM replaced by TO.
lockmut() {
	local l="$TMP_ROOT/$1.lock"
	python3 -I - "$LOCK" "$l" "$2" "$3" <<'EOF'
import sys
src, dst, old, new = sys.argv[1:]
s = open(src, encoding="utf-8").read()
assert old in s, old
open(dst, "w", encoding="utf-8").write(s.replace(old, new))
EOF
	echo "$l"
}
moved_end=$(lockmut moved-end SM_SECURE_END=0x8DFFFFFF SM_SECURE_END=0x8FFFFFFF)
moved_base=$(lockmut moved-base SM_SECURE_BASE=0x8A000000 SM_SECURE_BASE=0x89000000)
run source_check "$DTS" "$moved_end"
expect "a lock with the window's end moved: the source fails" \
	test -n "$OUT" -a "${OUT#*is not the lock\'s SM_SECURE_END 0x8FFFFFFF}" != "$OUT"
run source_check "$DTS" "$moved_base"
expect "a lock with the window's base moved: the source fails" \
	test -n "$OUT" -a "${OUT#*is not the lock\'s SM_SECURE_BASE 0x89000000}" != "$OUT"

# dtsmut NAME FROM TO WANT: the source with FROM replaced by TO fails, naming WANT.
dtsmut() {
	local d="$TMP_ROOT/$1.dts"
	python3 -I - "$DTS" "$d" "$2" "$3" <<'EOF'
import sys
src, dst, old, new = sys.argv[1:]
s = open(src, encoding="utf-8").read()
assert old in s, old
open(dst, "w", encoding="utf-8").write(s.replace(old, new, 1))
EOF
	run source_check "$d" "$LOCK"
	expect "source mutant $1: fails naming '$4'" test -n "$OUT" -a "${OUT#*"$4"}" != "$OUT"
}
dtsmut base-typed "TRUSTED_SM_SECURE_BASE	0x8a000000" "TRUSTED_SM_SECURE_BASE	0x8b000000" "is not the lock's SM_SECURE_BASE"
dtsmut end-typed "TRUSTED_SM_SECURE_END	0x8dffffff" "TRUSTED_SM_SECURE_END	0x8cffffff" "is not the lock's SM_SECURE_END"
dtsmut size-literal "(TRUSTED_SM_SECURE_END - TRUSTED_SM_SECURE_BASE + 1)" "0x4000000" "the window node's reg is not"
dtsmut start-literal "(TRUSTED_SM_SECURE_END + 1)" "0x8e000000" "the CMA pool's alloc-ranges is not"
dtsmut pool-no-fit "TRUSTED_CMA_LIMIT	0xff000000" "TRUSTED_CMA_LIMIT	0x9e000000" "does not fit between"
dtsmut no-nomap "no-map;" "" "is not no-map"
dtsmut unit-address "sm-secure@8a000000" "sm-secure@8b000000" "unit address 8b000000"
dtsmut no-include '#include "imx95-19x19-frdm-pro.dts"' "" "does not include the BSP"
dtsmut overlay "/dts-v1/;" "/dts-v1/;
/plugin/;" "is an overlay"
dtsmut rcec "no-map;" "no-map;
	/* rcec@1,0 */" "names rcec"

# (b) Blobs through the checker: the BSP layout plus the source's two values.
win_size=$((src_end - src_base + 1))
pool_start=$((src_end + 1))
pool_len=$((src_limit - src_end - 1))
python3 -I "$W" "$TMP_ROOT/trusted.dtb" --cma "$pool_start" "$pool_len" --secure "$src_base" "$win_size" ||
	fail "writer: trusted blob"
python3 -I "$W" "$TMP_ROOT/bsp.dtb" || fail "writer: BSP blob"
python3 -I "$W" "$TMP_ROOT/nopool.dtb" --secure "$src_base" "$win_size" || fail "writer: no pool values"
python3 -I "$W" "$TMP_ROOT/nonode.dtb" --cma "$pool_start" "$pool_len" || fail "writer: no window node"

run python3 "$CHK" --dtb "$TMP_ROOT/trusted.dtb" --lock "$LOCK" --require-coverage
check "blob with the source's values: passes" 0 \
	"PASS pool: /reserved-memory/linux,cma" "PASS coverage:" "SUMMARY dtb-secure-window: PASS"
expect "blob with the source's values: no FAIL and no coverage gap" \
	test "${OUT#*FAIL }" = "$OUT" -a "${OUT#*WARN coverage}" = "$OUT"
run python3 "$CHK" --dtb "$TMP_ROOT/trusted.dtb" --lock "$LOCK"
check "blob with the source's values, built stage without --require-coverage: passes" 0 "PASS coverage:"

run python3 "$CHK" --dtb "$TMP_ROOT/bsp.dtb" --lock "$LOCK"
check "the same blob without the two values: fails pool, warns coverage" 1 \
	"FAIL pool: /reserved-memory/linux,cma" "WARN coverage:" "SUMMARY dtb-secure-window: FAIL"
run python3 "$CHK" --dtb "$TMP_ROOT/bsp.dtb" --lock "$LOCK" --require-coverage
check "the same blob without the two values, --require-coverage: fails coverage" 1 "FAIL coverage:"
run python3 "$CHK" --dtb "$TMP_ROOT/nopool.dtb" --lock "$LOCK" --require-coverage
check "without the pool's alloc-ranges: fails pool" 1 "FAIL pool: /reserved-memory/linux,cma"
run python3 "$CHK" --dtb "$TMP_ROOT/nonode.dtb" --lock "$LOCK" --require-coverage
check "without the window node: fails coverage" 1 "FAIL coverage:"
run python3 "$CHK" --dtb "$TMP_ROOT/trusted.dtb" --lock "$moved_end" --require-coverage
check "the blob against a lock with a moved window: fails" 1 "SUMMARY dtb-secure-window: FAIL"

# (c) The one device tree the image builds and publishes.
run kdt_check "$PI"
check "KERNEL_DEVICETREE names the one trusted blob; the kernel append stages it" 0
expect "KERNEL_DEVICETREE: no departure" test -z "$OUT"
bootfiles=$(python3 -I - "$ROOT/scripts/platform-image-build.sh" <<'EOF'
import re
import sys
m = re.search(r'^BOOT_FILES="([^"]*)"$', open(sys.argv[1], encoding="utf-8").read(), re.M)
print(m.group(1) if m else "")
EOF
)
expect "the build script publishes $DTB_NAME and no other dtb" \
	test "$bootfiles" = "imx-boot.tagged Image $DTB_NAME"

# pimut NAME FILE FROM TO WANT: a copy of the layer with FROM replaced by TO in
# FILE (FROM empty: TO appended) fails kdt_check naming WANT.
pimut() {
	local p="$TMP_ROOT/pi-$1"
	rm -rf "$p"
	cp -R "$PI" "$p"
	python3 -I - "$p/$2" "$3" "$4" <<'EOF'
import sys
path, old, new = sys.argv[1:]
s = open(path, encoding="utf-8").read()
if old:
    assert old in s, old
    s = s.replace(old, new, 1)
else:
    s += new + "\n"
open(path, "w", encoding="utf-8").write(s)
EOF
	run kdt_check "$p"
	expect "layer mutant $1: fails naming '$5'" test -n "$OUT" -a "${OUT#*"$5"}" != "$OUT"
	rm -rf "$p"
}
DISTRO_REL=conf/distro/trusted-imx95.conf
pimut root-added "$DISTRO_REL" "" 'KERNEL_DEVICETREE:append = " freescale/imx95-19x19-frdm-pro-root.dtb"' \
	"sets KERNEL_DEVICETREE other than"
pimut bsp-value "$DISTRO_REL" "$KDT_WANT" 'KERNEL_DEVICETREE = "freescale/imx95-19x19-frdm-pro.dtb"' \
	"the distro conf does not set, once"
pimut two-blobs "$DISTRO_REL" "freescale/$DTB_NAME\"" "freescale/$DTB_NAME freescale/imx95-19x19-frdm-pro.dtb\"" \
	"the distro conf does not set, once"
pimut other-file recipes-core/images/trusted-imx95-image.bb "" 'KERNEL_DEVICETREE += "freescale/imx95-19x19-frdm-pro.dtb"' \
	"recipes-core/images/trusted-imx95-image.bb sets KERNEL_DEVICETREE"
pimut remove-trusted "$DISTRO_REL" 'KERNEL_DEVICETREE:remove = "' "KERNEL_DEVICETREE:remove = \"freescale/$DTB_NAME " \
	"removes freescale/$DTB_NAME, which is not a BSP blob"
pimut keep-root "$DISTRO_REL" ' freescale/imx95-19x19-frdm-pro-root.dtb' '' \
	"does not remove freescale/imx95-19x19-frdm-pro-root.dtb"
pimut no-remove "$DISTRO_REL" 'KERNEL_DEVICETREE:remove = "' '#KERNEL_DEVICETREE:remove = "' \
	"does not remove the machine's BSP blobs with one KERNEL_DEVICETREE:remove line"
pimut two-removes "$DISTRO_REL" "" 'KERNEL_DEVICETREE:remove = "freescale/imx95-19x19-frdm-pro.dtb"' \
	"does not remove the machine's BSP blobs with one KERNEL_DEVICETREE:remove line"
pimut no-src "recipes-kernel/linux/linux-imx_%.bbappend" "SRC_URI += \"file://${DTS_REL##*/}\"" "" \
	"does not name ${DTS_REL##*/} in SRC_URI"
pimut no-task "recipes-kernel/linux/linux-imx_%.bbappend" "addtask trusted_dts after do_patch before do_configure" "" \
	"does not add do_trusted_dts"

finish

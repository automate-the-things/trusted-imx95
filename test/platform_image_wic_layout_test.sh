#!/usr/bin/env bash
# Tests of scripts/platform-image-wic-layout.py (#319): the eMMC user-area plan
# of the repo's wks, the overlap mutants, and the GPT check on small images the
# test builds at run time (sparse files in its temp dir, no committed binary,
# no root, no loop device, no sfdisk or sgdisk).

set -euo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

script=$ROOT/scripts/platform-image-wic-layout.py
wks=$ROOT/platform-image/files/wic/trusted-imx95.wks.in
seek=IMX_BOOT_SEEK=32 # meta-freescale ca31f33 conf/machine/include/imx95-evk.inc line 56
env=(--env-offset 0x700000 --env-size 0x4000) # uboot-imx bb41975 configs/imx95_19x19_frdm_pro_defconfig lines 12-13

run python3 "$script" --help
check "help" 0 "plan" "check"

# The repo's wks. Expected regions from wic 5974ade (pinned by OE-core 5d1aa5c
# meta/recipes-support/wic/wic_0.3.0.bb): the layout starts after the
# 34-sector GPT overhead (direct.py lines 296, 420-428); u-boot --align 32 puts
# imx-boot.tagged at 32 KiB (lines 439-460); each --align 8192 part starts at
# the next 8 MiB boundary and takes its --fixed-size (lines 477-478, 384;
# partition.py lines 171-177); tee-data has no --align and follows xkms-state;
# the disk ends 34 sectors after the last part (lines 507-512).
run python3 "$script" plan --wks "$wks" --var "$seek" "${env[@]}"
check "plan: repo wks, no overlap" 0 \
	"REGION gpt-primary    start=0 end=17408 " \
	"REGION flash.bin      start=32768 end=7340032 " \
	"bound up to the environment" \
	"REGION u-boot-env     start=7340032 end=7356416 " \
	"REGION p1:boot        start=8388608 end=276824064 start_mib=8.000 end_mib=264.000" \
	"REGION p2:root        start=276824064 end=1350565888 start_mib=264.000 end_mib=1288.000" \
	"REGION p3:xkms-state  start=1350565888 end=1619001344 start_mib=1288.000 end_mib=1544.000" \
	"REGION p4:tee-data    start=1619001344 end=1686110208 start_mib=1544.000 end_mib=1608.000" \
	"REGION gpt-backup     start=1686110720 end=1686127616 " \
	"SUMMARY wic-layout: PASS"
[[ $OUT != *FAIL* ]] || fail "plan: repo wks has a FAIL line" "$OUT"

# A 2 MiB imx-boot.tagged: /boot stays at 8 MiB, no overlap.
run python3 "$script" plan --wks "$wks" --var "$seek" "${env[@]}" --uboot-size 2097152
check "plan: 2 MiB flash.bin" 0 "REGION flash.bin      start=32768 end=2129920 " \
	"REGION p1:boot        start=8388608 " "SUMMARY wic-layout: PASS"

# Mutant: /boot aligned to 1 MiB lands inside flash.bin's bound (and the
# environment).
w=$(<"$wks")
printf '%s\n' "${w/--active --align 8192/--active --align 1024}" >"$TMP_ROOT/align.wks"
run python3 "$script" plan --wks "$TMP_ROOT/align.wks" --var "$seek" "${env[@]}"
check "mutant: /boot --align 1024 over flash.bin" 1 "REGION p1:boot        start=1048576 " \
	"FAIL overlap: flash.bin [32768,7340032) and p1:boot" "FAIL overlap: p1:boot" "SUMMARY wic-layout: FAIL"

# Mutant: an 8 MiB imx-boot.tagged runs into the environment at 7 MiB.
run python3 "$script" plan --wks "$wks" --var "$seek" "${env[@]}" --uboot-size 8388608
check "mutant: --uboot-size into the environment" 1 \
	"FAIL overlap: flash.bin [32768,8421376) and u-boot-env [7340032,7356416)" "SUMMARY wic-layout: FAIL"

# Mutant: the u-boot part not at IMX_BOOT_SEEK.
printf '%s\n' "${w/--no-table --align \$\{IMX_BOOT_SEEK\}/--no-table --align 8}" >"$TMP_ROOT/seek.wks"
run python3 "$script" plan --wks "$TMP_ROOT/seek.wks" --var "$seek"
check "mutant: flash.bin off IMX_BOOT_SEEK" 1 "FAIL flash.bin: wic places it at 24576 bytes"

# Mutant: an option the script does not model is an error, never ignored.
printf '%s\n' "${w/--part-name tee-data/--part-name tee-data --hidden}" >"$TMP_ROOT/hidden.wks"
run python3 "$script" plan --wks "$TMP_ROOT/hidden.wks" --var "$seek"
check "mutant: unmodelled --hidden" 2 "option --hidden is not modelled"

printf '%s\n' "${w/--fixed-size 64 /}" >"$TMP_ROOT/nosize.wks"
run python3 "$script" plan --wks "$TMP_ROOT/nosize.wks" --var "$seek"
check "mutant: a part without --fixed-size" 2 "no --fixed-size"

# --fsoptions sets only the fstab options (wic direct.py update_fstab): the
# repo wks with and without it plans the same extents.
[[ $w == *"--fsoptions ro "* ]] || fail "fsoptions: the repo wks /boot line has no --fsoptions ro" "$w"
run python3 "$script" plan --wks "$wks" --var "$seek" "${env[@]}"
with=$OUT
printf '%s\n' "${w/--fsoptions ro /}" >"$TMP_ROOT/nofsopt.wks"
run python3 "$script" plan --wks "$TMP_ROOT/nofsopt.wks" --var "$seek" "${env[@]}"
check "plan: without --fsoptions" 0 "SUMMARY wic-layout: PASS"
[[ $OUT == "$with" ]] || fail "fsoptions: the plan changed with --fsoptions" "$with"$'\n---\n'"$OUT"

run python3 "$script" plan --wks "$wks"
check "usage: IMX_BOOT_SEEK required" 2 "IMX_BOOT_SEEK"

# check: a scaled-down scratch wks, images built from its plan.
cat >"$TMP_ROOT/small.wks" <<'EOF'
part u-boot --source rawcopy --sourceparams="file=imx-boot.tagged" --ondisk mmcblk --no-table --align ${IMX_BOOT_SEEK} --uuid 3f6c1d52-0a1b-4c2d-8e3f-000000000001
part /boot --source bootimg-partition --ondisk mmcblk --fstype=vfat --label boot --use-uuid --active --align 1024 --fixed-size 2 --uuid 3f6c1d52-0a1b-4c2d-8e3f-000000000002 --fsuuid 0x12345678
part / --source rootfs --ondisk mmcblk --fstype=ext4 --label root --use-uuid --align 1024 --fixed-size 3 --uuid 3f6c1d52-0a1b-4c2d-8e3f-000000000003 --part-name root
part /data --ondisk mmcblk --fstype=ext4 --label tee-data --part-name tee-data --no-fstab-update --fixed-size 1 --uuid 3f6c1d52-0a1b-4c2d-8e3f-000000000004
bootloader --ptable gpt --diskid 3f6c1d52-0a1b-4c2d-8e3f-000000000000
EOF

cat >"$TMP_ROOT/mkgpt.py" <<'PY'
# mkgpt.py SCRIPT WKS OUT MUTATION: a sparse GPT image from the plan.
import argparse, importlib.util, struct, sys, uuid, zlib

script, wks, out, mutation = sys.argv[1:5]
spec = importlib.util.spec_from_file_location("wl", script)
wl = importlib.util.module_from_spec(spec)
spec.loader.exec_module(wl)
ns = argparse.Namespace(wks=wks, var=["IMX_BOOT_SEEK=32"], uboot_size=None,
                        env_offset=None, env_size=None)
if mutation == "bigboot":
    # An 8 MiB imx-boot.tagged with the environment at 7 MiB: the GPT below
    # matches the plan's partitions, the plan itself has the overlap.
    ns.uboot_size, ns.env_offset, ns.env_size = 8 * 1024 * 1024, 0x700000, 0x4000
_r, table, boot, disk_end, _f, _n = wl.plan(ns)
S = 512
total = disk_end // S
last = total - 1
rows = [[t["guid"], t["name"], t["start"], t["sectors"]] for t in table]
if mutation == "guid":
    rows[0][0] = "3f6c1d52-0a1b-4c2d-8e3f-0000000000ff"
if mutation == "shift":
    rows[1][2] += 2048
if mutation == "extra":
    rows.append(["3f6c1d52-0a1b-4c2d-8e3f-0000000000ee", "extra", rows[-1][2] + rows[-1][3], 8])
linux = uuid.UUID("0fc63daf-8483-4772-8e79-3d69d8477de4").bytes_le
# n256: CRC-valid headers declaring 256 entries, the primary array from LBA 2
# into flash.bin at 32 KiB, the backup's 64 sectors into the last partition.
# envarr: the primary array moved to LBA 1024, over a 512 KiB environment.
N = 256 if mutation == "n256" else 128
ents = bytearray(N * 128)
for i, (g, n, s, c) in enumerate(rows):
    struct.pack_into("<16s16sQQQ72s", ents, i * 128, linux, uuid.UUID(g).bytes_le,
                     s, s + c - 1, 0, n.encode("utf-16-le"))
ecrc = zlib.crc32(ents)


# backupdisk: a CRC-valid backup header naming another disk GUID.
def header(my, alt, at, disk=boot["diskid"]):
    h = bytearray(struct.pack("<8sIIIIQQQQ16sQIII", b"EFI PART", 0x10000, 92, 0, 0,
                              my, alt, 34, 4095 if mutation == "usable" else total - 34,
                              uuid.UUID(disk).bytes_le, at, N, 128, ecrc))
    struct.pack_into("<I", h, 16, zlib.crc32(bytes(h)))
    return h


mbr = bytearray(S)
mbr[446 + 4] = 0xEE
struct.pack_into("<II", mbr, 446 + 8, 1, total - 1)
mbr[510:512] = b"\x55\xaa"
parr = 1024 if mutation == "envarr" else 2
barr = last - N // 4
primary = header(1, last, parr)
if mutation == "hdrcrc":
    primary[16] ^= 0xFF
with open(out, "wb") as f:
    f.truncate(total * S)
    f.write(mbr)
    f.seek(S)
    f.write(primary)
    f.seek(parr * S)
    f.write(ents)
    f.seek(barr * S)
    f.write(ents)
    f.seek(last * S)
    f.write(header(last, 1, barr, "3f6c1d52-0a1b-4c2d-8e3f-0000000000dd" if mutation == "backupdisk" else boot["diskid"]))
    if mutation == "truncate":
        f.truncate((total - 1) * S)
PY

mk() { python3 -I -B "$TMP_ROOT/mkgpt.py" "$script" "$TMP_ROOT/small.wks" "$TMP_ROOT/$1.wic" "$1"; }
chk() {
	local name=$1
	shift
	run python3 "$script" check --wic "$TMP_ROOT/$name.wic" --wks "$TMP_ROOT/small.wks" --var "$seek" "$@"
}

mk good && chk good
check "check: good image" 0 "ENTRY 1 boot" "start=2048 sectors=4096" "SUMMARY wic-check: PASS"
[[ $OUT != *FAIL* ]] || fail "check: good image has a FAIL line" "$OUT"
mk hdrcrc && chk hdrcrc
check "check: flipped header CRC" 1 "FAIL primary GPT header: header CRC mismatch" "SUMMARY wic-check: FAIL"
mk guid && chk guid
check "check: changed partition GUID" 1 "FAIL entry 1 (boot): guid 3f6c1d52-0a1b-4c2d-8e3f-0000000000ff"
mk shift && chk shift
check "check: shifted start" 1 "FAIL entry 2 (root): start"
mk extra && chk extra
check "check: extra entry" 1 "FAIL entry 4 (extra): extra"
mk truncate && chk truncate
check "check: truncated image" 1 "FAIL backup GPT header missing at the image end"
mk usable && chk usable
check "check: entry past the last usable LBA" 1 "FAIL entry 1 (boot): LBA 2048..6143 outside the usable LBAs 34..4095" \
	"FAIL primary GPT header: usable LBAs 34..4095; the plan has 34.." "FAIL backup GPT header: usable LBAs 34..4095"
# The GPT matches every computed partition, but the plan has flash.bin over
# the environment: check keeps the plan's failure.
mk bigboot && chk bigboot --uboot-size 8388608 "${env[@]}"
check "check: GPT matches a plan with an overlap" 1 \
	"FAIL overlap: flash.bin [32768,8421376) and u-boot-env [7340032,7356416)" "SUMMARY wic-check: FAIL"
[[ $OUT != *"FAIL entry"* ]] || fail "check: bigboot GPT should match the plan's partitions" "$OUT"
# The entry arrays a CRC-valid header declares are checked by extent, not
# only by CRC: 256 entries from LBA 2 reach flash.bin at 32 KiB, and the
# backup's 64 sectors reach the last partition.
mk n256 && chk n256
check "check: a 256-entry array over flash.bin" 1 \
	"FAIL primary GPT: entry array at LBA 2, 256 x 128 bytes; the plan has 128 x 128 at LBA 2" \
	"FAIL overlap: primary GPT entry array [1024,33792) and flash.bin [32768," \
	"FAIL overlap: backup GPT entry array" "and p3:tee-data" "SUMMARY wic-check: FAIL"
# An environment at 512 KiB, in the gap before /boot: the good image passes,
# and a primary array moved to LBA 1024 lies over it.
envgap=(--env-offset 0x80000 --env-size 0x4000)
chk good "${envgap[@]}"
check "check: good image with an environment in the gap" 0 "SUMMARY wic-check: PASS"
mk envarr && chk envarr "${envgap[@]}"
check "check: a relocated array over the environment" 1 \
	"FAIL primary GPT: entry array at LBA 1024, 128 x 128 bytes; the plan has 128 x 128 at LBA 2" \
	"FAIL overlap: primary GPT entry array [524288,540672) and u-boot-env [524288,540672)" \
	"SUMMARY wic-check: FAIL"

# A zero or negative size is an empty region that overlaps nothing: refused.
run python3 "$script" plan --wks "$wks" --var "$seek" "${env[@]}" --uboot-size -5
check "usage: negative --uboot-size" 2 "--uboot-size -5: want a positive size"
run python3 "$script" plan --wks "$wks" --var "$seek" --env-offset 0x700000 --env-size 0 --uboot-size 8388608
check "usage: zero --env-size" 2 "--env-size 0: want a positive size"
run python3 "$script" plan --wks "$wks" --var "$seek" --env-offset -1 --env-size 0x4000
check "usage: negative --env-offset" 2 "--env-offset -1: want an offset >= 0"

# check reads the image only: a read-only copy gives the same verdict.
chmod a-w "$TMP_ROOT/good.wic"
chk good
check "check: read-only image" 0 "SUMMARY wic-check: PASS"
mk backupdisk && chk backupdisk
check "check: backup header disk GUID differs" 1 "FAIL backup GPT header: entries CRC or disk GUID differ from the primary"

# entries: one line per used GPT entry (name, start, sectors, sector size),
# from the same reader and header checks as check, without a wks.
run python3 "$script" entries --wic "$TMP_ROOT/good.wic"
check "entries: good image" 0 "boot 2048 4096 512" "root 6144 6144 512" "tee-data 12288 2048 512"
[ "$(printf '%s\n' "$OUT" | wc -l)" -eq 3 ] || fail "entries: good image prints one line per used entry" "$OUT"
run python3 "$script" entries --wic "$TMP_ROOT/shift.wic"
check "entries: a moved partition shows its start" 0 "root 8192 6144 512"
run python3 "$script" entries --wic "$TMP_ROOT/hdrcrc.wic"
check "entries: corrupt primary header" 1 "FAIL primary GPT header: header CRC mismatch"
run python3 "$script" entries --wic "$TMP_ROOT/backupdisk.wic"
check "entries: backup header disagrees" 1 "FAIL backup GPT header: entries CRC or disk GUID differ from the primary"
run python3 "$script" entries --wic "$TMP_ROOT/truncate.wic"
check "entries: no backup header" 1 "FAIL"
run python3 "$script" entries --wic "$TMP_ROOT/missing.wic"
check "entries: unreadable image" 2 "ERROR cannot read"

finish

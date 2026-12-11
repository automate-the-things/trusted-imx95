#!/usr/bin/env python3
"""The eMMC user-area layout of the platform image, offline (#319).

plan:  lays out the part lines of a wks the way wic does at the pinned
       commit, adds the regions wic does not place (the U-Boot environment,
       the primary and backup GPT) and FAILs on any two regions that overlap.
check: reads the protective MBR and the primary and backup GPT of a built
       .wic (read only) and compares them with the plan of the same wks.

Every rule below is cited, never copied. Pins: platform-image/manifest.lock
(OE-core 5d1aa5c, meta-freescale ca31f33, meta-imx 2eb758f) and
boot-container/inputs.lock (uboot-imx bb41975). OE-core 5d1aa5c no longer
carries wic: meta/recipes-support/wic/wic_0.3.0.bb (line 7) pins the wic
repository (git.yoctoproject.org/wic) at 5974ade, and every "wic" citation is
to src/wic/ at that commit:
  W1 sector size 512 unless wic is given another, direct.py line 70
  W2 GPT_OVERHEAD 34 sectors, direct.py line 296; the layout starts at sector
     0 (line 312) and skips the overhead before the first part (lines 420-428)
  W3 --align N (KiB, int, ksparser.py line 161): the next free sector is
     rounded up to a multiple of N KiB, direct.py lines 439-460
  W4 --offset (bytes, ksparser.py line 162) after the alignment; wic refuses
     an offset that is not a sector multiple or lies before the next free
     sector, direct.py lines 462-475
  W5 the part starts at the next free sector, which then moves past it; a
     --no-table part takes space but no table entry, direct.py lines 477-484
  W6 size: --fixed-size (default unit MiB, ksparser.py lines 55-87 and 193)
     else the source's size plus --extra-partition-space, partition.py lines
     171-177; converted to sectors at direct.py line 384; rawcopy sizes its
     file with du --apparent-size -k (KiB rounded up), rawcopy.py lines
     105-110
  W7 the disk ends GPT_OVERHEAD sectors after the last part plus wic's
     --extra-space (0 unless given), direct.py lines 507-512
  W8 GPT entry: parted mkpart from start to start+size-1, direct.py line
     518; a vfat /boot with an odd sector count loses one sector, lines
     602-608; name = --part-name, else --label (sfdisk --part-label), lines
     620-625, else parted's name for the part type (primary); partition GUID
     = --uuid (sfdisk --part-uuid), lines 634-638; disk GUID = --diskid,
     lines 545-550 and ksparser.py lines 315-331
  M1 IMX_BOOT_SEEK = 32 (KiB): meta-freescale conf/machine/include/
     imx95-evk.inc line 56, required by meta-imx meta-imx-bsp/conf/machine/
     imx95-19x19-lpddr5-frdm-pro.conf line 9
  U1 environment: configs/imx95_19x19_frdm_pro_defconfig lines 12-13
     (CONFIG_ENV_SIZE 0x4000, CONFIG_ENV_OFFSET 0x700000), 111 (in MMC), 113
     (device index 1, used only when the boot device is not SD/MMC); the
     device is the one the boot ROM booted from, arch/arm/mach-imx/imx9/
     soc.c lines 77-101; hardware partition 0 (the user area): env/Kconfig
     lines 730-733 (default 0, not set in the defconfig) and the weak
     env/mmc.c lines 251-254 (no override in board/nxp/imx95_frdm/); the
     device-tree offset properties of env/mmc.c lines 157-160 are not in
     arch/arm/dts/imx95-19x19-frdm-pro-u-boot.dtsi
"""

import argparse
import re
import shlex
import struct
import sys
import uuid
import zlib

SECTOR = 512  # W1
GPT_OVERHEAD = 34  # W2
BACKUP_SECTORS = 33  # backup entry array (32 sectors) and header
MIB = 1024 * 1024

FLAGS = {"active", "use-uuid", "use-label", "no-table", "no-fstab-update"}
VALUED = {"source", "sourceparams", "ondisk", "ondrive", "fstype", "label",
          "align", "offset", "fixed-size", "uuid", "fsuuid", "part-name"}
# --fsoptions only sets the partition's fstab options (wic direct.py
# update_fstab); it moves no extent and is accepted without effect here.
VALUED.add("fsoptions")
BOOTLOADER = {"ptable", "diskid"}


class UsageError(Exception):
    """Exit 2: usage, an unparsable input or an option not modelled."""


def sizetype(arg, default, in_bytes, what):
    """wic's size syntax (W6): <n>[k|K|M|G], <n>s|S in bytes mode only."""
    m = re.fullmatch(r"(\d+)([sSkKMG]?)", arg)
    if not m:
        raise UsageError("%s: invalid size %r" % (what, arg))
    size, suffix = int(m.group(1)), m.group(2) or default
    if in_bytes and suffix in "sS":
        return size * SECTOR
    if suffix in "sS":
        raise UsageError("%s: invalid size %r" % (what, arg))
    mult = 1024 if in_bytes else 1
    return size * mult * {"k": 1, "K": 1, "M": 1024, "G": 1024 * 1024}[suffix]


def expand(line, var, lineno):
    def sub(m):
        if m.group(1) not in var:
            raise UsageError("wks line %d: ${%s} has no --var" % (lineno, m.group(1)))
        return var[m.group(1)]
    return re.sub(r"\$\{([A-Za-z0-9_]+)\}", sub, line)


def parse_opts(args, lineno, allowed_flags, allowed_valued):
    opts, pos, i = {}, [], 0
    while i < len(args):
        a = args[i]
        if not a.startswith("--"):
            pos.append(a)
            i += 1
            continue
        name, eq, val = a[2:].partition("=")
        if name in allowed_flags and not eq:
            opts[name] = True
        elif name in allowed_valued:
            if not eq:
                i += 1
                if i >= len(args):
                    raise UsageError("wks line %d: --%s needs a value" % (lineno, name))
                val = args[i]
            opts[name] = val
        else:
            raise UsageError("wks line %d: option --%s is not modelled" % (lineno, name))
        i += 1
    return opts, pos


def parse_wks(path, var):
    try:
        with open(path, encoding="utf-8") as f:
            lines = f.read().splitlines()
    except OSError as e:
        raise UsageError("cannot read %s: %s" % (path, e))
    parts, boot = [], None
    for lineno, raw in enumerate(lines, 1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        line = expand(line, var, lineno)
        try:
            args = shlex.split(line)
        except ValueError as e:
            raise UsageError("wks line %d: %s" % (lineno, e))
        kind = args[0]
        if kind == "part":
            opts, pos = parse_opts(args[1:], lineno, FLAGS, VALUED)
            if len(pos) > 1:
                raise UsageError("wks line %d: more than one mount point" % lineno)
            opts["mountpoint"] = pos[0] if pos else None
            opts["line"] = lineno
            parts.append(opts)
        elif kind == "bootloader":
            if boot is not None:
                raise UsageError("wks line %d: second bootloader line" % lineno)
            boot, pos = parse_opts(args[1:], lineno, set(), BOOTLOADER)
            if pos:
                raise UsageError("wks line %d: unexpected %r" % (lineno, pos[0]))
        else:
            raise UsageError("wks line %d: %r lines are not modelled" % (lineno, kind))
    if not parts:
        raise UsageError("%s: no part line" % path)
    if not boot or boot.get("ptable") != "gpt":
        raise UsageError("%s: only bootloader --ptable gpt is modelled" % path)
    try:
        boot["diskid"] = str(uuid.UUID(boot["diskid"])) if "diskid" in boot else None
    except ValueError:
        raise UsageError("%s: --diskid is not a GUID" % path)
    return parts, boot


def plan(args):
    """Returns (regions, table, disk_end, fails, notes)."""
    var = {}
    for v in args.var:
        k, eq, val = v.partition("=")
        if not eq or not k:
            raise UsageError("--var %r: want NAME=VALUE" % v)
        var[k] = val
    if "IMX_BOOT_SEEK" not in var or not var["IMX_BOOT_SEEK"].isdigit():
        raise UsageError("--var IMX_BOOT_SEEK=<KiB> is required")
    seek = int(var["IMX_BOOT_SEEK"]) * 1024
    if (args.env_offset is None) != (args.env_size is None):
        raise UsageError("--env-offset and --env-size go together")
    # A zero or negative size makes an empty region that overlaps nothing, and
    # a negative offset puts a region before the disk: both would let a bad
    # layout pass, so they are refused.
    for opt, val, least in (("--uboot-size", args.uboot_size, 1), ("--env-size", args.env_size, 1),
                            ("--env-offset", args.env_offset, 0)):
        if val is not None and val < least:
            raise UsageError("%s %d: want %s" % (opt, val, "a positive size" if least else "an offset >= 0"))
    parts, boot = parse_wks(args.wks, var)
    disks = {p.get("ondisk", p.get("ondrive", "sda")) for p in parts}
    if len(disks) != 1:
        raise UsageError("parts on more than one disk: %s" % ", ".join(sorted(disks)))

    fails, notes, regions, table = [], [], [], []
    offset, realnum, uboot = 0, 0, None
    for n, p in enumerate(parts):
        ln = p["line"]
        rawcopy = p.get("no-table") and p.get("source") == "rawcopy"
        if p.get("no-table") and not rawcopy:
            raise UsageError("wks line %d: a --no-table part other than rawcopy is not modelled" % ln)
        if rawcopy:
            if uboot is not None:
                raise UsageError("wks line %d: a second rawcopy --no-table part" % ln)
            if "fixed-size" in p:
                raise UsageError("wks line %d: --fixed-size on the rawcopy part is not modelled" % ln)
            size = args.uboot_size or 0
            size_sec = -(-size // 1024) * 1024 // SECTOR  # W6: du -k rounds up
        else:
            if "fixed-size" not in p:
                raise UsageError("wks line %d: no --fixed-size; the size would depend on the build" % ln)
            size_sec = sizetype(p["fixed-size"], "M", False, "wks line %d --fixed-size" % ln) * 1024 // SECTOR
        if n == 0:
            offset += GPT_OVERHEAD  # W2
        rule = ["wks:%d" % ln]
        if "align" in p:  # W3
            if not p["align"].isdigit() or int(p["align"]) == 0:
                raise UsageError("wks line %d: --align %r" % (ln, p["align"]))
            step = int(p["align"]) * 1024 // SECTOR
            offset += (-offset) % step
            rule.append("align %sK (W3)" % p["align"])
        if "offset" in p:  # W4
            want = sizetype(p["offset"], "K", True, "wks line %d --offset" % ln)
            if want % SECTOR or want // SECTOR < offset:
                fails.append("wks line %d: wic refuses --offset %s (next free sector %d)" % (ln, p["offset"], offset))
            else:
                offset = want // SECTOR
            rule.append("offset %s (W4)" % p["offset"])
        start = offset
        offset += size_sec  # W5
        if rawcopy:
            uboot = (start, size_sec, ln)
            continue
        realnum += 1
        gpt_sec = size_sec
        if p.get("mountpoint") == "/boot" and p.get("fstype", "vfat") in ("vfat", "msdos") and gpt_sec % 2:
            gpt_sec -= 1  # W8
        name = p.get("part-name") or p.get("label") or "primary"  # W8
        rule.append("fixed-size %s (W6)" % p["fixed-size"])
        guid = None
        if "uuid" in p:
            try:
                guid = str(uuid.UUID(p["uuid"]))
            except ValueError:
                raise UsageError("wks line %d: --uuid is not a GUID" % ln)
        table.append({"num": realnum, "name": name, "guid": guid, "start": start, "sectors": gpt_sec})
        regions.append(("p%d:%s" % (realnum, name), start * SECTOR, (start + gpt_sec) * SECTOR,
                        ", ".join(rule) + ", wic W5/W8"))
    disk_end = (offset + GPT_OVERHEAD) * SECTOR  # W7
    regions.append(("gpt-primary", 0, GPT_OVERHEAD * SECTOR, "protective MBR, header, 128 entries (W2)"))
    regions.append(("gpt-backup", disk_end - BACKUP_SECTORS * SECTOR, disk_end, "image end (W7)"))
    env = None
    if args.env_offset is not None:
        env = (args.env_offset, args.env_offset + args.env_size)
        regions.append(("u-boot-env", env[0], env[1], "--env-offset/--env-size (U1)"))
    if uboot is not None:
        start, size_sec, ln = uboot
        if start * SECTOR != seek:
            fails.append("flash.bin: wic places it at %d bytes, not at IMX_BOOT_SEEK %d" % (start * SECTOR, seek))
        if args.uboot_size:
            end, src = start * SECTOR + size_sec * SECTOR, "wks:%d, --uboot-size (W6)" % ln
        else:
            # The stated bound: up to the environment when one is given, else
            # up to the next region wic placed.
            later = [r[1] for r in regions if r[1] > start * SECTOR and r[0] != "gpt-backup"]
            if env and env[0] > start * SECTOR:
                end, what = env[0], "the environment"
            else:
                end, what = (min(later) if later else disk_end), "the next region"
            src = "wks:%d, size not given: bound up to %s" % (ln, what)
            notes.append("flash.bin size not given: wic is laid out for an empty imx-boot.tagged "
                         "and flash.bin is taken at its bound, up to %s (%d bytes)" % (what, end - start * SECTOR))
        regions.append(("flash.bin", start * SECTOR, end, src))
    regions.sort(key=lambda r: (r[1], r[2]))
    for i, a in enumerate(regions):
        for b in regions[i + 1:]:
            if a[1] < b[2] and b[1] < a[2]:
                fails.append("overlap: %s [%d,%d) and %s [%d,%d)" % (a[0], a[1], a[2], b[0], b[1], b[2]))
    return regions, table, boot, disk_end, fails, notes


def cmd_plan(args):
    regions, _table, _boot, _end, fails, notes = plan(args)
    for name, s, e, src in regions:
        print("REGION %-14s start=%d end=%d start_mib=%.3f end_mib=%.3f source=%s"
              % (name, s, e, s / MIB, e / MIB, src))
    for n in notes:
        print("NOTE " + n)
    for f in fails:
        print("FAIL " + f)
    print("SUMMARY wic-layout: %s" % ("FAIL" if fails else "PASS"))
    return 1 if fails else 0


HDR = struct.Struct("<8sIIIIQQQQ16sQIII")
ENT = struct.Struct("<16s16sQQQ72s")


def read_header(img, lba, fails, which):
    img.seek(lba * SECTOR)
    raw = img.read(SECTOR)
    if len(raw) < HDR.size or raw[:8] != b"EFI PART":
        fails.append("%s GPT header: no EFI PART signature at LBA %d" % (which, lba))
        return None
    f = HDR.unpack_from(raw)
    hsize = f[2]
    if hsize < HDR.size or hsize > SECTOR:
        fails.append("%s GPT header: header size %d" % (which, hsize))
        return None
    body = bytearray(raw[:hsize])
    body[16:20] = b"\0\0\0\0"
    if zlib.crc32(bytes(body)) != f[3]:
        fails.append("%s GPT header: header CRC mismatch" % which)
    return {"my": f[5], "alt": f[6], "first": f[7], "last": f[8],
            "disk": str(uuid.UUID(bytes_le=f[9])), "ents": f[10], "n": f[11], "esize": f[12], "ecrc": f[13]}


def read_entries(img, h, fails, which):
    if h["esize"] < ENT.size or h["n"] * h["esize"] > 1024 * 1024:
        fails.append("%s GPT: entry array %d x %d not readable" % (which, h["n"], h["esize"]))
        return []
    img.seek(h["ents"] * SECTOR)
    arr = img.read(h["n"] * h["esize"])
    if len(arr) != h["n"] * h["esize"]:
        fails.append("%s GPT: entry array runs past the image end" % which)
        return []
    if zlib.crc32(arr) != h["ecrc"]:
        fails.append("%s GPT: entry array CRC mismatch" % which)
    out = []
    for i in range(h["n"]):
        t, u, first, last, _attr, name = ENT.unpack_from(arr, i * h["esize"])
        if t == bytes(16):
            continue
        out.append({"index": i + 1, "guid": str(uuid.UUID(bytes_le=u)), "start": first,
                    "sectors": last - first + 1,
                    "name": name.decode("utf-16-le", "replace").split("\0", 1)[0]})
    return out


GPT_ENTRIES, GPT_ENTRY_SIZE = 128, 128  # W2: the array wic writes, 32 sectors


def check_array(h, which, want_lba, last, regions, fails):
    """The entry array a header declares, against the plan and the layout.

    A reader takes the array where the header puts it, so a header that is
    CRC-valid but declares a longer or moved array would have it read over
    flash.bin, the environment or a partition: its extent is checked on its
    own, not only its CRC.
    """
    start = h["ents"] * SECTOR
    end = start + -(-h["n"] * h["esize"] // SECTOR) * SECTOR
    if (h["ents"], h["n"], h["esize"]) != (want_lba, GPT_ENTRIES, GPT_ENTRY_SIZE):
        fails.append("%s GPT: entry array at LBA %d, %d x %d bytes; the plan has %d x %d at LBA %d" % (
            which, h["ents"], h["n"], h["esize"], GPT_ENTRIES, GPT_ENTRY_SIZE, want_lba))
    if (h["first"], h["last"]) != (GPT_OVERHEAD, last - BACKUP_SECTORS):
        fails.append("%s GPT header: usable LBAs %d..%d; the plan has %d..%d" % (
            which, h["first"], h["last"], GPT_OVERHEAD, last - BACKUP_SECTORS))
    if start < 2 * SECTOR or end > last * SECTOR:
        fails.append("%s GPT: entry array [%d,%d) reaches the protective MBR or a GPT header" % (which, start, end))
    for name, s, e, _src in regions:
        if name not in ("gpt-primary", "gpt-backup") and start < e and s < end:
            fails.append("overlap: %s GPT entry array [%d,%d) and %s [%d,%d)" % (which, start, end, name, s, e))


def read_gpt(img, regions, fails):
    """The protective MBR, both GPT headers and both entry arrays of an open image.

    Every check here holds without the wks: each header's own LBA and its
    partner's, the entry arrays' extent (check_array, against regions when
    the plan gives them), their CRCs, the backup agreeing with the primary
    on the entries CRC and the disk GUID, and each entry inside the usable
    LBAs. Returns (image size, last LBA, primary header or None, primary
    entries).
    """
    img.seek(0, 2)
    size = img.tell()
    last = size // SECTOR - 1
    img.seek(0)
    mbr = img.read(SECTOR)
    if len(mbr) < SECTOR or mbr[510:512] != b"\x55\xaa" or mbr[446 + 4] != 0xEE \
            or struct.unpack_from("<I", mbr, 446 + 8)[0] != 1:
        fails.append("protective MBR: no 0x55AA signature or no type 0xEE entry at LBA 1")
    h = read_header(img, 1, fails, "primary")
    if h is None:
        return size, last, None, []
    if h["my"] != 1:
        fails.append("primary GPT header: my LBA %d, want 1" % h["my"])
    if h["alt"] != last:
        fails.append("primary GPT header: backup LBA %d, image ends at LBA %d" % (h["alt"], last))
    check_array(h, "primary", 2, last, regions, fails)
    ents = read_entries(img, h, fails, "primary")
    for e in ents:
        if e["sectors"] < 1 or e["start"] < h["first"] or e["start"] + e["sectors"] - 1 > h["last"]:
            fails.append("entry %d (%s): LBA %d..%d outside the usable LBAs %d..%d" % (
                e["index"], e["name"], e["start"], e["start"] + e["sectors"] - 1, h["first"], h["last"]))
    b = read_header(img, last, fails, "backup") if last > 1 else None
    if b is None:
        fails.append("backup GPT header missing at the image end (LBA %d)" % last)
    else:
        if b["my"] != last or b["alt"] != 1:
            fails.append("backup GPT header: my/alternate LBA %d/%d" % (b["my"], b["alt"]))
        if b["ecrc"] != h["ecrc"] or b["disk"] != h["disk"]:
            fails.append("backup GPT header: entries CRC or disk GUID differ from the primary")
        check_array(b, "backup", last - BACKUP_SECTORS + 1, last, regions, fails)
        read_entries(img, b, fails, "backup")
    return size, last, h, ents


def open_image(path):
    try:
        return open(path, "rb")
    except OSError as e:
        raise UsageError("cannot read %s: %s" % (path, e))


def cmd_check(args):
    # The plan's own failures (an overlap, flash.bin off IMX_BOOT_SEEK, a
    # refused --offset) hold whatever the image says: the check starts from
    # them, so a GPT that matches a bad plan still fails.
    regions, table, boot, disk_end, plan_fails, notes = plan(args)
    fails = list(plan_fails)
    with open_image(args.wic) as img:
        size, last, h, ents = read_gpt(img, regions, fails)
    if size % SECTOR or size < disk_end:
        fails.append("image size %d: not a whole number of sectors or smaller than the plan's %d" % (size, disk_end))
    if h is not None:
        if boot["diskid"] and h["disk"] != boot["diskid"]:
            fails.append("disk GUID %s, wks --diskid %s" % (h["disk"], boot["diskid"]))
        byidx = {e["index"]: e for e in ents}
        for t in table:
            e = byidx.pop(t["num"], None)
            if e is None:
                fails.append("entry %d (%s): missing" % (t["num"], t["name"]))
                continue
            for k in ("guid", "name", "start", "sectors"):
                if t[k] is not None and e[k] != t[k]:
                    fails.append("entry %d (%s): %s %s, plan %s" % (t["num"], t["name"], k, e[k], t[k]))
        for e in byidx.values():
            fails.append("entry %d (%s): extra, not in the wks" % (e["index"], e["name"]))
    for t in table:
        print("ENTRY %d %-12s start=%d sectors=%d guid=%s" % (t["num"], t["name"], t["start"], t["sectors"], t["guid"]))
    for n in notes:
        print("NOTE " + n)
    for f in fails:
        print("FAIL " + f)
    print("SUMMARY wic-check: %s" % ("FAIL" if fails else "PASS"))
    return 1 if fails else 0


def cmd_entries(args):
    """One line per used GPT entry: name, start LBA, sectors, sector size.

    The lines are the GPT's, in entry order, for a comparison of two images
    (platform-image-repro-check.sh). Any header or entry array that check
    rejects without the wks fails here: the FAIL lines go to stderr and
    nothing goes to stdout.
    """
    fails = []
    with open_image(args.wic) as img:
        size, _last, h, ents = read_gpt(img, [], fails)
    if size % SECTOR:
        fails.append("image size %d: not a whole number of sectors" % size)
    if h is None and not fails:
        fails.append("no primary GPT header")
    if fails:
        for f in fails:
            print("FAIL " + f, file=sys.stderr)
        return 1
    for e in ents:
        print("%s %d %d %d" % (e["name"], e["start"], e["sectors"], SECTOR))
    return 0


def main(argv):
    ap = argparse.ArgumentParser(
        description="Plan the eMMC user-area layout of a wks with wic's placement rules "
                    "(the pinned wic; see the module docstring for the citations) and check a "
                    ".wic's GPT against it. Offsets are bytes; end is exclusive. "
                    "Exit 0 PASS, 1 FAIL, 2 usage or an unparsable or unmodelled input.")
    sub = ap.add_subparsers(dest="cmd", required=True)
    sp = sub.add_parser("entries", help="print each used GPT entry: name, start LBA, sectors, sector size")
    sp.add_argument("--wic", required=True, help="the built image; read only")
    for name in ("plan", "check"):
        sp = sub.add_parser(name)
        if name == "check":
            sp.add_argument("--wic", required=True, help="the built image; read only")
        sp.add_argument("--wks", required=True)
        sp.add_argument("--var", action="append", default=[], metavar="NAME=VALUE",
                        help="${NAME} in the wks; IMX_BOOT_SEEK (KiB) is required")
        sp.add_argument("--uboot-size", type=lambda s: int(s, 0), metavar="BYTES",
                        help="imx-boot.tagged (flash.bin) size; without it flash.bin is taken "
                             "at its bound, up to the next region")
        sp.add_argument("--env-offset", type=lambda s: int(s, 0), metavar="BYTES")
        sp.add_argument("--env-size", type=lambda s: int(s, 0), metavar="BYTES")
    args = ap.parse_args(argv)
    try:
        return {"plan": cmd_plan, "check": cmd_check, "entries": cmd_entries}[args.cmd](args)
    except UsageError as e:
        print("ERROR %s" % e, file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

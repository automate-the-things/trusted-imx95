"""rm-layout-check.py: check a signed boot image against the AHAB 2.0 container layout.

Run as `python3 -I rm-layout-check.py <image> --profile <file> --srk-hash <hex>`.
Python standard library only, no SPSDK: it reads the bytes itself, so it is a
second checker next to policy-check.sh (which sees the image through SPSDK).
The rules are the container-set, header, image-array, signature-block and SRK
facts of IMX95RM Ch. 13 as docs/boot-container/boot-image.md ("Layout
check") states them with section cites; the profile adds the boot device, its page
size and the named known deviations of the test image.

An OEM container carries one SRK table, or two: a hybrid set, the ECDSA P-384
table first and the ML-DSA table second. `--pqc-srk-hash <hex>` gives the hash of
the second table, and an image is either all hybrid (every OEM container has two
tables and the option is given) or all one-table (the option is not given). A
single ML-DSA table fails: the manual allows one, this project does not. The
vendor container is held to neither shape.

Every check prints `ok <rule> <where>` or `FAIL <rule> <where>: <why>`, where
<where> is `c<k>/-` for container k or `c<k>/e<i>` for its image entry i. The
last line is `rm-layout: OK ...` (exit 0) or `rm-layout: FAIL ...` (exit 1).

With `--reference <file>` (the unsigned container the Yocto build assembled,
read from its headers only) the image must also hold the same number of
containers and, per container, the same set of entries (type, core, load
address, entry point); a difference passes only when the profile names it on a
`reference_difference=c<k> missing|extra <type> <core> <load> <entry> <reason>`
line, one line per occurrence (a difference shown twice needs two identical
lines), and a line naming an occurrence the images do not show fails.
Offline, read-only: it writes nothing and touches no device.
"""

import argparse
import hashlib
import re
import struct
import sys

KB = 1024
MB = 1024 * KB
SLOT = 16 * KB  # ELE and V2X container headers take 16 KB each (IMX95RM §13.5)
OEM_HEADER_MAX = 16 * KB
ENTRY_SIZE = 128
ARRAY_START = 0x10

TAG_CONTAINER = 0x87
TAG_SIGBLK = 0x90
TAG_SRK_ARRAY = 0x5A
TAG_SRK_TABLE = 0xD7
TAG_SRK_RECORD = 0xE1
TAG_SRK_DATA = 0x5D
TAG_SIGNATURE = 0xD8

# word1 (flags): bits 7:6, 14:12, 19, 26:24 and 31:28 are reserved.
FLAGS_RESERVED = 0xC0 | 0x7000 | 0x80000 | 0x07000000 | 0xF0000000
SRK_SETS = {0: "none", 1: "nxp", 2: "oem", 3: "dev", 4: "iccs"}

TYPE_EXEC, TYPE_ELE_FW, TYPE_V2X_DUMMY = 0x3, 0x6, 0xE
TYPES = {0x3, 0x4, 0x5, 0x6, 0x7, 0x8, 0xB, 0xC, 0xD, 0xE}
CORE_M33, CORE_A55, CORE_M7 = 0x1, 0x2, 0xB
CORES = {CORE_M33: "m33", CORE_A55: "a55", CORE_M7: "m7"}
CORE_ELE_SPSDK = 0x6
# hash id -> (hashlib name, digest length); SHAKE (8, 9) has no output length in
# the facts this checker holds, so an image hashed with it fails closed.
HASHES = {
    0: ("sha256", 32),
    1: ("sha384", 48),
    2: ("sha512", 64),
    4: ("sha3_256", 32),
    5: ("sha3_384", 48),
    6: ("sha3_512", 64),
    8: (None, 0),
    9: (None, 0),
}
SRK_ALGS = {0x27: "ecdsa", 0x21: "rsa", 0x22: "rsa", 0xD2: "ml-dsa"}
ECDSA_COORD = {1: 32, 2: 48, 3: 66}  # P-256, P-384, P-521
ECDSA_P384 = 2
# The parameter-set byte of an ML-DSA SRK record -> (name, signature length of FIPS 204).
# The two sets are the ones the pinned SPSDK (3.15.0) writes in an SRK record.
MLDSA_PARAMS = {9: ("ML-DSA-65", 3309), 10: ("ML-DSA-87", 4627)}
SIG_HEADER = 8  # the header of one signature container, before the signature bytes

# M7 TCM (IMX95RM §3.2): 256 KB ITCM and
# 256 KB DTCM by default; the M33 sees the ITCM at 0x303C0000 (secure alias) and the
# DTCM at 0x30400000; the M7 sees its own ITCM at 0x0.
TCM_SIZE = 256 * KB
M33_ITCM = 0x303C0000
M33_DTCM = 0x30400000
M7_ITCM = 0x0

# A deviation's cite: one or more bare section cites, "IMX95RM §<n>[.<n>...]" joined by ", ",
# with no revision, table or page.
CITE = re.compile(r"IMX95RM §\d+(?:\.\d+)*(?:, IMX95RM §\d+(?:\.\d+)*)*\Z")

# Boot offsets (IMX95RM).
BOOT_BASE = {"sd": 32 * KB, "emmc-boot": 0, "emmc-user": 32 * KB}

# The known deviations this checker can accept, when the profile lists them.
# Each one is narrow: it lifts exactly one rule for exactly the shape named.
DEVIATIONS = {
    "ele-core-6": "the ELE firmware entry names core 0x6, which the RM facts held here do not list",
    "m7-load-m7-view": "the M7 entry is loaded at an address in the M7's own ITCM view, its entry in the M33 view",
    "sig-align-4": "the signature starts on a 4-byte, not an 8-byte, boundary in the signature block",
}
CLASSES = {"simplification", "unconfirmed"}


class Report:
    def __init__(self, deviations):
        self.fails = 0
        self.deviations = deviations
        self.used = set()

    def ok(self, rule, where, why=""):
        print("ok %s %s%s" % (rule, where, ": " + why if why else ""))

    def fail(self, rule, where, why):
        print("FAIL %s %s: %s" % (rule, where, why))
        self.fails += 1

    def check(self, cond, rule, where, why):
        if cond:
            self.ok(rule, where)
        else:
            self.fail(rule, where, why)
        return cond

    def deviate(self, name, rule, where, why):
        """A known-deviation shape was found: ok when listed, else FAIL deviation."""
        if name in self.deviations:
            self.used.add(name)
            self.ok(rule, where, "known deviation %s (%s): %s" % (name, self.deviations[name], why))
            return True
        self.fail("deviation", where, "%s (rule %s): %s; not on the known-deviation list" % (name, rule, why))
        return False


def u16(d, o):
    return struct.unpack_from("<H", d, o)[0]


def u32(d, o):
    return struct.unpack_from("<I", d, o)[0]


def read_profile(path, r):
    prof = {"deviations": {}, "ref_diffs": {}}
    try:
        lines = open(path, encoding="utf-8").read().splitlines()
    except OSError as e:
        r.fail("profile", "-", "cannot read %s: %s" % (path, e))
        return None
    for n, line in enumerate(lines, 1):
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        key, sep, val = line.partition("=")
        key, val = key.strip(), val.strip()
        if not sep:
            r.fail("profile", "-", "line %d is not key=value" % n)
        elif key == "deviation":
            parts = val.split(None, 2)
            if len(parts) < 3 or parts[0] not in DEVIATIONS or parts[1] not in CLASSES:
                r.fail("profile", "-", "line %d: want deviation=<known name> <class> <cite>, got %r" % (n, val))
            elif not CITE.match(parts[2]):
                r.fail("profile", "-", "line %d: deviation %s has no bare IMX95RM § cite" % (n, parts[0]))
            elif parts[0] in prof["deviations"]:
                r.fail("profile", "-", "line %d: deviation %s listed twice" % (n, parts[0]))
            else:
                prof["deviations"][parts[0]] = parts[1]
        elif key == "reference_difference":
            diff = parse_ref_diff(val)
            if diff is None:
                r.fail("profile", "-", "line %d: want reference_difference=c<k> missing|extra <type> <core> <load> "
                       "<entry> <reason>, got %r" % (n, val))
            else:
                # One line names one occurrence: identical lines are kept, one per
                # occurrence of the same difference.
                prof["ref_diffs"].setdefault(diff, []).append((n, val))
        elif key in ("boot_device", "boot_offset", "page_size"):
            prof[key] = val
        else:
            r.fail("profile", "-", "line %d: unknown key %s" % (n, key))
    for key in ("boot_device", "boot_offset", "page_size"):
        if key not in prof:
            r.fail("profile", "-", "no %s" % key)
            return None
    try:
        prof["boot_offset"] = int(prof["boot_offset"], 0)
        prof["page_size"] = int(prof["page_size"], 0)
    except ValueError:
        r.fail("profile", "-", "boot_offset and page_size must be integers")
        return None
    return prof


def check_boot_offset(prof, r):
    dev, off = prof["boot_device"], prof["boot_offset"]
    if dev not in BOOT_BASE:
        r.fail("boot-offset", "-", "boot device %s has no boot offset in the facts (sd, emmc-boot, emmc-user)" % dev)
        return
    d = off - BOOT_BASE[dev]
    second = d > 0 and d % MB == 0 and (d // MB) & (d // MB - 1) == 0
    r.check(d == 0 or second, "boot-offset", "-",
            "%s image at %#x: want %#x or the second set at 1 MB x 2^n past it" % (dev, off, BOOT_BASE[dev]))


class Container:
    def __init__(self, k, start):
        self.k = k
        self.start = start
        self.length = 0
        self.srk_set = 0
        self.srk_sel = 0
        self.oem_srk = True  # any set but the vendor's: held to the OEM table shapes
        self.entries = []  # (index, type, core, load, entry, abs offset, size)
        self.kind = "oem"


def check_entries(d, c, n, sigoff, r):
    for i in range(n):
        where = "c%d/e%d" % (c.k, i)
        e = c.start + ARRAY_START + ENTRY_SIZE * i
        if e + ENTRY_SIZE > len(d) or ARRAY_START + ENTRY_SIZE * (i + 1) > sigoff:
            r.fail("image-array", where, "entry %d runs past the image array (signature block at %#x)" % (i, sigoff))
            return
        off, size, load, entry, fl, _meta = struct.unpack_from("<IIQQII", d, e)
        digest, iv = d[e + 32:e + 96], d[e + 96:e + 128]
        typ, core, hid, res = fl & 0xF, (fl >> 4) & 0xF, (fl >> 8) & 0xF, fl >> 12
        r.check(typ in TYPES, "entry-type", where, "image type %#x is not an allowed type" % typ)
        if core in CORES:
            r.ok("entry-core", where)
        elif typ == TYPE_ELE_FW and core == CORE_ELE_SPSDK:
            r.deviate("ele-core-6", "entry-core", where, "ELE firmware entry with core %#x" % core)
        else:
            r.fail("entry-core", where, "core %#x is not M33, A55 or M7" % core)
        r.check(hid in HASHES, "entry-hash-type", where, "hash type %#x is not an allowed hash" % hid)
        r.check(res == 0, "entry-reserved", where, "flags %#x has reserved bits 31:12 set" % fl)
        a = c.start + off
        inside = size > 0 and off >= c.length and a + size <= len(d)
        r.check(inside, "entry-bounds", where,
                "payload %#x+%#x is not after the container header and signature block (%#x) and inside the file (%#x)"
                % (a, size, c.start + c.length, len(d)))
        c.entries.append((i, typ, core, load, entry, a, size))
        if inside and hid in HASHES:
            name, dlen = HASHES[hid]
            if name is None:
                r.fail("image-hash", where, "hash type %#x (SHAKE): no output length in the facts, not checked" % hid)
            else:
                got = hashlib.new(name, d[a:a + size]).digest()
                r.check(digest[:dlen] == got and not any(digest[dlen:]), "image-hash", where,
                        "%s of the payload is %s, the entry holds %s" % (name, got.hex(), digest.hex()))
        r.check(not any(iv), "image-iv", where, "IV is not zero (no encrypted image is expected)")


def part_header(d, o, tag_first):
    """(tag, version, length) of a 4-byte AHAB part header."""
    if tag_first:
        return d[o], d[o + 3], u16(d, o + 1)
    return d[o + 3], d[o], u16(d, o + 1)


def check_table_shape(c, tables, r):
    """The algorithms an OEM container's SRK tables may hold: one table of one algorithm
    that is not ML-DSA, or an ECDSA P-384 table and then an ML-DSA table. The classic key
    before the ML-DSA one is the manual's order (IMX95RM §13.6.1). The manual allows a
    single ML-DSA table; refusing it is this project's rule. This project also asks for
    one algorithm in a table and for P-384 in the first of two. The limit of two tables
    and the ML-DSA parameter sets are those of the pinned SPSDK 3.15.0.
    `tables` holds each table's four (algorithm, curve or parameter set, flags) records."""
    where = "c%d/-" % c.k
    hybrid = len(tables) > 1

    def rule(cond, name, why):
        # A one-table container prints these rules only when it breaks one.
        if hybrid or not cond:
            r.check(cond, name, where, why)
        return cond

    rule(len(tables) <= 2, "srk-table-count", "%d SRK tables, want one or two" % len(tables))
    for t, recs in enumerate(tables[:2]):
        algs = [SRK_ALGS.get(rec[0], "%#x" % rec[0]) for rec in recs]
        if not rule(len(set(algs)) == 1, "srk-table-mixed",
                    "table %d mixes the algorithms %s, want one" % (t, ", ".join(algs))):
            continue
        if t == 0 and not rule(algs[0] != "ml-dsa", "srk-table-order", "table 0 is the ML-DSA table, it must be table 1"):
            continue
        if not hybrid:
            continue
        want = "ecdsa" if t == 0 else "ml-dsa"
        if not rule(algs[0] == want, "srk-table-alg", "table %d of two holds %s records, want %s" % (t, algs[0], want)):
            continue
        params = [rec[1] for rec in recs]
        if t == 0:
            rule(set(params) == {ECDSA_P384}, "srk-table-curve",
                 "table 0 of two has the curves %s, want P-384 (2) in every record" % params)
        else:
            rule(len(set(params)) == 1 and params[0] in MLDSA_PARAMS, "srk-table-param",
                 "table 1 has the parameter sets %s, want one of ML-DSA-65 (9) or ML-DSA-87 (10) in every record" % params)


def check_srk_array(d, c, a, alen, expect_hash, expect_pqc, r):
    """Returns the selected SRK record's (algorithm, curve, flags) of each table read."""
    where = "c%d/-" % c.k
    tag, ver, ln = part_header(d, a, False)
    if not r.check(tag == TAG_SRK_ARRAY and ver == 0x00, "srk-array-tag", where,
                   "SRK table array tag %#x version %#x, want 0x5a 0x00" % (tag, ver)):
        return []
    ntab = d[a + 4]
    r.check(ntab >= 1, "srk-array-tag", where, "SRK table array holds no table")
    p = a + 8
    tables = []
    for t in range(ntab):
        if p + 4 > a + alen:
            r.fail("srk-array-length", where, "SRK table %d starts past the array" % t)
            return []
        ttag, tver, tlen = part_header(d, p, True)
        if not r.check(ttag == TAG_SRK_TABLE and tver == 0x43, "srk-table-tag", where,
                       "SRK table %d tag %#x version %#x, want 0xd7 0x43" % (t, ttag, tver)):
            return []
        q, recs = p + 4, []
        for j in range(4):
            rtag, alg, rlen = part_header(d, q, True)
            recs.append((alg, d[q + 5], d[q + 7]))
            ok = rtag == TAG_SRK_RECORD and rlen >= 12
            r.check(ok, "srk-record-tag", where, "table %d record %d tag %#x length %d, want 0xe1" % (t, j, rtag, rlen))
            if not ok:
                return []
            r.check(alg in SRK_ALGS, "srk-record-alg", where, "table %d record %d algorithm %#x" % (t, j, alg))
            if SRK_ALGS.get(alg) == "ecdsa":
                r.check(d[q + 5] in ECDSA_COORD, "srk-record-curve", where,
                        "table %d record %d curve %d, want 1, 2 or 3" % (t, j, d[q + 5]))
            r.check(d[q + 7] in (0x00, 0x80), "srk-record-flags", where,
                    "table %d record %d flags %#x, want 0x00 or 0x80" % (t, j, d[q + 7]))
            q += rlen
        r.check(q - p == tlen, "srk-table-length", where, "table %d length %d, its records end at %d" % (t, tlen, q - p))
        if t == 0:
            got = hashlib.sha512(d[p:p + tlen]).hexdigest()
            if expect_hash is None:
                r.fail("srk-hash", where, "vendor SRK set, no --nxp-srk-hash to check its table against")
            else:
                r.check(got == expect_hash, "srk-hash", where,
                        "SHA-512 of the SRK table is %s, expected %s" % (got, expect_hash))
        elif t == 1 and c.oem_srk:
            # The PQC SRK hash is the SHA-512 of the whole second SRK table, its header and
            # its records. The SRK data that follows is not part of the table and is not
            # hashed (IMX95RM §13.6.1.1, §13.6.1.3; the hash fuses are in §13.6.1.5). The
            # pinned SPSDK 3.15.0 computes the same value; not confirmed on a board.
            got = hashlib.sha512(d[p:p + tlen]).hexdigest()
            r.check(got == expect_pqc, "pqc-srk-hash", where,
                    "two SRK tables, no --pqc-srk-hash to check the second against" if expect_pqc is None
                    else "SHA-512 of the second SRK table is %s, expected %s" % (got, expect_pqc))
        tables.append(recs)
        p += tlen
        dtag, dver, dlen = part_header(d, p, False)
        r.check(dtag == TAG_SRK_DATA and dver == 0x00 and dlen >= 8, "srk-data-tag", where,
                "SRK data after table %d tag %#x version %#x, want 0x5d 0x00" % (t, dtag, dver))
        r.check(d[p + 4] == c.srk_sel, "srk-data", where,
                "SRK data names key %d, the flags select %d" % (d[p + 4], c.srk_sel))
        p += max(dlen, 8)
    r.check(p - a == alen, "srk-array-length", where, "array length %d, its tables and data end at %d" % (alen, p - a))
    if c.oem_srk:
        check_table_shape(c, tables, r)
        if ntab == 1 and expect_pqc is not None:
            r.fail("pqc-srk-hash", where, "one SRK table, but --pqc-srk-hash names a second")
    return [recs[c.srk_sel] for recs in tables]


def signature_lengths(d, at, end, ntab):
    """The lengths of the signature containers at `at`: the first, and for two SRK tables
    the second when its header is there. The signature block holds one signature offset
    (IMX95RM §13.6), and there are as many signatures as tables, the classic key's first
    (IMX95RM §13.6.1). The manual does not state where the second one starts: that it
    starts where the first ends, with no padding, follows the layout the pinned SPSDK
    3.15.0 writes and reads for this chip."""
    lens = [u16(d, at + 1)]
    second = at + lens[0]
    if ntab >= 2 and lens[0] >= SIG_HEADER and second + SIG_HEADER <= end:
        tag, ver, ln = part_header(d, second, False)
        if tag == TAG_SIGNATURE and ver == 0x00 and ln >= SIG_HEADER:
            lens.append(ln)
    return lens


def want_signature(rec):
    """(length, text) of the signature container the SRK record calls for, or None."""
    alg = SRK_ALGS.get(rec[0])
    if alg == "ecdsa" and rec[1] in ECDSA_COORD:
        return SIG_HEADER + 2 * ECDSA_COORD[rec[1]], "r then s for curve %d" % rec[1]
    if alg == "ml-dsa" and rec[1] in MLDSA_PARAMS:
        return SIG_HEADER + MLDSA_PARAMS[rec[1]][1], MLDSA_PARAMS[rec[1]][0]
    return None


def check_sigblk(d, c, sigoff, expect_hash, expect_pqc, r):
    where = "c%d/-" % c.k
    sb = c.start + sigoff
    if sb + 16 > len(d):
        r.fail("sigblk-tag", where, "signature block at %#x is past the end of the file" % sb)
        return
    tag, ver, sblen = part_header(d, sb, False)
    r.check(tag == TAG_SIGBLK, "sigblk-tag", where, "signature block tag %#x, want 0x90" % tag)
    r.check(ver == 0x01, "sigblk-version", where, "signature block version %#x, want 0x01" % ver)
    r.check(sigoff + sblen == c.length, "sigblk-length", where,
            "signature block offset %#x + length %#x != container length %#x" % (sigoff, sblen, c.length))
    cert, srk, sig, blob = struct.unpack_from("<4H", d, sb + 4)
    if not r.check(srk != 0 and sig != 0, "sigblk-parts", where, "no SRK table array or no signature"):
        return
    # Parts in their required order: SRK table array, signature, certificate, blob.
    parts = [(n, o) for n, o in (("srk-array", srk), ("signature", sig), ("certificate", cert), ("blob", blob)) if o]
    offs = [o for _, o in parts]
    r.check(offs == sorted(offs) and len(set(offs)) == len(offs) and offs[0] >= 16, "sigblk-order", where,
            "parts at %s, want SRK table array, signature, certificate, blob in that order"
            % ", ".join("%s %#x" % p for p in parts))
    for n, o in parts:
        if o % 8 == 0:
            r.ok("sigblk-align", where)
        elif n == "signature" and o % 4 == 0:
            r.deviate("sig-align-4", "sigblk-align", where, "signature at %#x in the signature block" % o)
        else:
            r.fail("sigblk-align", where, "%s at %#x is not on an 8-byte boundary" % (n, o))
    ntab = d[sb + srk + 4] if sb + srk + 4 < len(d) else 0
    siglens = signature_lengths(d, sb + sig, min(sb + sblen, len(d)), ntab)
    # Each part's length, its bounds and the zero padding up to the next part.
    end = 16
    for n, o in parts:
        # A part that starts before the previous one ends shares its bytes.
        if not r.check(o >= end, "sigblk-overlap", where,
                       "%s at %#x starts inside the previous part, which ends at %#x" % (n, o, end)):
            return
        if any(d[sb + end:sb + o]):
            r.fail("sigblk-padding", where, "non-zero bytes between %#x and the %s at %#x" % (end, n, o))
        plen = sum(siglens) if n == "signature" else u16(d, sb + o + 1)
        if not r.check(o + plen <= sblen, "sigblk-bounds", where,
                       "%s %#x+%#x past the signature block (%#x)" % (n, o, plen, sblen)):
            return
        end = o + plen
    if any(d[sb + end:sb + sblen]):
        r.fail("sigblk-padding", where, "non-zero bytes after the last part, %#x..%#x" % (end, sblen))
    selected = check_srk_array(d, c, sb + srk, u16(d, sb + srk + 1), expect_hash, expect_pqc, r)
    stag, sver, slen = part_header(d, sb + sig, False)
    r.check(stag == TAG_SIGNATURE and sver == 0x00, "signature-tag", where,
            "signature tag %#x version %#x, want 0xd8 0x00" % (stag, sver))
    if selected and SRK_ALGS.get(selected[0][0]) == "ecdsa" and selected[0][1] in ECDSA_COORD:
        want, text = want_signature(selected[0])
        r.check(slen == want, "signature-length", where, "ECDSA signature length %d, want %d (%s)" % (slen, want, text))
    if len(selected) == 2 and c.oem_srk:
        # The signature part of a hybrid container is one signature of each table.
        want = want_signature(selected[1])
        if len(siglens) < 2:
            r.fail("signature-length", where, "two SRK tables, but the signature part holds one signature (%d bytes)" % slen)
        elif want is not None:
            r.check(siglens[1] == want[0], "signature-length", where,
                    "second signature length %d, want %d (%s)" % (siglens[1], want[0], want[1]))


def check_container(d, start, k, prof, expect_hash, r):
    c = Container(k, start)
    where = "c%d/-" % k
    w0, flags, w2, w3 = struct.unpack_from("<4I", d, start)
    ver, c.length, tag = w0 & 0xFF, (w0 >> 8) & 0xFFFF, w0 >> 24
    r.check(tag == TAG_CONTAINER, "header-tag", where, "tag %#x, want 0x87" % tag)
    r.check(ver == 0x02, "header-version", where, "version %#x, want 0x02" % ver)
    r.check(c.length > ARRAY_START and start + c.length <= len(d), "header-length", where,
            "length %#x runs past the file or holds no image array" % c.length)
    c.srk_set, c.srk_sel = flags & 0xF, (flags >> 4) & 0x3
    c.oem_srk = c.srk_set != 1
    r.check(c.srk_set in SRK_SETS, "flags-srk-set", where, "SRK set %d is not 0-4" % c.srk_set)
    r.check(flags & FLAGS_RESERVED == 0, "flags-reserved", where,
            "flags %#x set reserved bits %#x" % (flags, flags & FLAGS_RESERVED))
    r.check((flags >> 22) & 3 != 3, "flags-vdet", where, "VDET bits 23:22 are 3, which is not allowed")
    fb = (flags >> 16) & 3
    if fb == 1:
        r.fail("fast-boot", where, "fast-boot bits 17:16 are 01, which is invalid")
    elif fb == 3 and prof["boot_device"] != "nor":
        r.fail("fast-boot", where, "fast-boot bits 17:16 are 11, NOR only, the boot device is %s" % prof["boot_device"])
    else:
        r.ok("fast-boot", where)
    n, sigoff = w2 >> 24, w3 & 0xFFFF
    r.check(w3 >> 16 == 0, "header-reserved", where, "word3 bits 31:16 are %#x, want 0" % (w3 >> 16))
    r.check(n >= 1, "image-array", where, "no image entry")
    r.check(ARRAY_START + ENTRY_SIZE * n <= sigoff < c.length, "image-array", where,
            "%d entries end at %#x, the signature block is at %#x" % (n, ARRAY_START + ENTRY_SIZE * n, sigoff))
    check_entries(d, c, n, sigoff, r)
    if sigoff < c.length:
        # SRK set 1 is the vendor (NXP) set, checked against its own anchor.
        check_sigblk(d, c, sigoff, expect_hash[0] if c.oem_srk else expect_hash[1], expect_hash[2], r)
    types = {e[1] for e in c.entries}
    if types and types <= {TYPE_ELE_FW}:
        c.kind = "ele"
    elif types and types <= {TYPE_V2X_DUMMY}:
        c.kind = "v2x"
    return c


def check_set(cs, prof, r):
    """The container-set rules (IMX95RM §13.5) and the profile's."""
    rank = {"ele": 0, "v2x": 1, "oem": 2}
    seen = {}
    for c in cs:
        where = "c%d/-" % c.k
        # Header size and alignment hold for every container, a second one of a
        # kind (the A55 loader set below) included.
        r.check(c.length <= (SLOT if c.kind != "oem" else OEM_HEADER_MAX), "header-size", where,
                "%s container header %#x is over 16 KB" % (c.kind, c.length))
        if c.kind == "oem":
            align = max(KB, prof["page_size"])
            r.check((c.start - cs[0].start) % align == 0, "oem-align", where,
                    "OEM container at %#x is not aligned to %#x" % (c.start, align))
        if c.kind in seen:
            # The A55 loader set: one more OEM-kind container, right after the
            # OEM container, on the OEM SRK set, Cortex-A55 executables only, and
            # only when the OEM container itself starts the A55 (it carries SPL).
            o1 = seen[c.kind]
            a55_only = bool(c.entries) and all(e[1] == TYPE_EXEC and e[2] == CORE_A55 for e in c.entries)
            o1_a55 = any(e[1] == TYPE_EXEC and e[2] == CORE_A55 for e in o1.entries)
            if (c.kind == "oem" and "loader-set" not in seen and c.k == o1.k + 1
                    and c.srk_set == 2 and a55_only and o1_a55):
                r.ok("loader-set", where)
                seen["loader-set"] = c
            else:
                r.fail("one-per-kind", where, "a second %s container (the first is c%d)" % (c.kind, o1.k))
            continue
        later = [x for x in seen if x in rank and rank[x] > rank[c.kind]]
        r.check(not later, "set-order", where, "the %s container comes after the %s container" % (c.kind, ",".join(later)))
        seen[c.kind] = c
        # SRK set of each kind.
        want = 1 if c.kind in ("ele", "v2x") else 2
        if c.srk_set == want:
            r.ok("srk-set", where)
        else:
            r.fail("srk-set", where, "%s container with SRK set %s, want %s" % (c.kind, SRK_SETS.get(c.srk_set, c.srk_set), SRK_SETS[want]))
    oem = seen.get("oem")
    if not r.check(oem is not None, "oem-present", "-", "no OEM container"):
        return
    r.check(any(e[1] == TYPE_EXEC and e[2] == CORE_M33 for e in oem.entries), "oem-m33", "c%d/-" % oem.k,
            "the OEM container carries no Cortex-M33 executable")


def in_window(lo, size, base):
    return base <= lo and lo + size <= base + TCM_SIZE


def check_m7(cs, r):
    for c in cs:
        for i, typ, core, load, entry, _a, size in c.entries:
            if core != CORE_M7:
                continue
            where = "c%d/e%d" % (c.k, i)
            r.check(in_window(entry, 1, M33_ITCM), "m7-tcm", where,
                    "M7 entry %#x is not in the M33-view ITCM %#x+256 KB" % (entry, M33_ITCM))
            if in_window(load, size, M33_ITCM) or in_window(load, size, M33_DTCM):
                r.ok("m7-tcm", where)
            elif in_window(load, size, M7_ITCM):
                r.deviate("m7-load-m7-view", "m7-tcm", where, "M7 load %#x+%#x in the M7's own ITCM view" % (load, size))
            else:
                r.fail("m7-tcm", where, "M7 load %#x+%#x is not in the M33-view TCM (ITCM %#x, DTCM %#x, 256 KB each)"
                       % (load, size, M33_ITCM, M33_DTCM))


def check_overlap(cs, r):
    spans = [(c.start, c.start + c.length, "c%d/-" % c.k) for c in cs]
    spans += [(a, a + s, "c%d/e%d" % (c.k, i)) for c in cs for i, _t, _c, _l, _e, a, s in c.entries]
    spans.sort()
    for (a0, a1, n0), (b0, _b1, n1) in zip(spans, spans[1:]):
        r.check(b0 >= a1, "entry-overlap", n1, "starts at %#x inside %s (%#x..%#x)" % (b0, n0, a0, a1))


def entry_text(e):
    return "type %#x core %#x load %#x entry %#x" % e


def parse_ref_diff(val):
    """(k, missing|extra, (type, core, load, entry)) of a reference_difference value, or None."""
    parts = val.split(None, 6)
    if len(parts) < 7 or not parts[0].startswith("c") or parts[1] not in ("missing", "extra"):
        return None
    try:
        k = int(parts[0][1:], 10)
        e = tuple(int(x, 0) for x in parts[2:6])
    except ValueError:
        return None
    return (k, parts[1], e)


def read_layout(d, start):
    """The entries (type, core, load, entry) of each container of an image that need
    not be signed, read from the headers alone; ValueError when there is none."""
    out = []
    cur = start
    first_payload = len(d)
    while cur + ARRAY_START <= first_payload:
        w0, _flags, w2, _w3 = struct.unpack_from("<4I", d, cur)
        length = (w0 >> 8) & 0xFFFF
        if w0 >> 24 != TAG_CONTAINER:
            break
        n = w2 >> 24
        ents = []
        for i in range(n):
            e = cur + ARRAY_START + ENTRY_SIZE * i
            if e + ENTRY_SIZE > len(d):
                raise ValueError("container %d entry %d runs past the file" % (len(out), i))
            off, size, load, entry, fl, _meta = struct.unpack_from("<IIQQII", d, e)
            ents.append((fl & 0xF, (fl >> 4) & 0xF, load, entry))
            if size > 0:
                first_payload = min(first_payload, cur + off)
        out.append(ents)
        if length <= ARRAY_START:
            break
        cur += SLOT
    if not out:
        raise ValueError("no container at %#x" % start)
    return out


def check_reference(cs, ref, prof, r):
    """The image's containers against the unsigned reference the Yocto build
    assembled: the same count and, per container, the same entries (type, core,
    load, entry); a difference passes only when the profile names it. Each
    reference_difference line names one occurrence: N identical differences
    need N identical lines, and a line no occurrence uses fails."""
    diffs = prof["ref_diffs"]
    used = {}
    r.check(len(cs) == len(ref), "reference-count", "-",
            "the image holds %d containers, the reference %d" % (len(cs), len(ref)))
    for k in range(max(len(cs), len(ref))):
        where = "c%d/-" % k
        mine = sorted((e[1], e[2], e[3], e[4]) for e in cs[k].entries) if k < len(cs) else []
        theirs = sorted(ref[k]) if k < len(ref) else []
        bad = 0
        for kind, a, b in (("missing", theirs, mine), ("extra", mine, theirs)):
            rest = list(b)
            for e in a:
                if e in rest:
                    rest.remove(e)
                    continue
                key = (k, kind, e)
                if used.get(key, 0) < len(diffs.get(key, ())):
                    used[key] = used.get(key, 0) + 1
                    r.ok("reference-entries", where, "named difference: %s %s" % (kind, entry_text(e)))
                else:
                    bad += 1
                    r.fail("reference-entries", where, "%s an entry %s %s" % (
                        "the image lacks" if kind == "missing" else "the image adds", entry_text(e),
                        "the reference holds" if kind == "missing" else "the reference does not hold"))
        if not bad:
            r.ok("reference-entries", where)
    for key in sorted(diffs):
        for n, val in diffs[key][used.get(key, 0):]:
            r.fail("reference-unused", "-", "profile line %d: reference_difference %s names an occurrence "
                   "the images do not show" % (n, val))


def main():
    ap = argparse.ArgumentParser(description="Check a boot image against the IMX95RM AHAB layout (offline).")
    ap.add_argument("image")
    ap.add_argument("--profile", required=True, help="boot device, page size and the known-deviation list")
    ap.add_argument("--srk-hash", required=True, help="the SRK table hash srk-hash.py prints (hex)")
    ap.add_argument("--nxp-srk-hash", help="the vendor (SRK set 1) table hash, hex; needed when a container is on set 1")
    ap.add_argument("--pqc-srk-hash", help="the hash of the second (ML-DSA) SRK table of the OEM containers, SHA-512 in hex; "
                    "needed when they carry two tables, refused when they carry one")
    ap.add_argument("--offset", default="0", help="file offset of the first container (default 0)")
    ap.add_argument("--reference", help="the unsigned container file the Yocto build assembled; the image must hold "
                    "the same containers and entries (type, core, load, entry) unless the profile names a difference")
    ap.add_argument("--reference-offset", default="0", help="file offset of the first container of --reference (default 0)")
    args = ap.parse_args()
    r = Report({})
    prof = read_profile(args.profile, r)
    expect = args.srk_hash.strip().lower()
    if len(expect) != 128 or any(ch not in "0123456789abcdef" for ch in expect):
        r.fail("srk-hash", "-", "--srk-hash is not a SHA-512 in hex")
    nxp = None
    if args.nxp_srk_hash is not None:
        nxp = args.nxp_srk_hash.strip().lower()
        if len(nxp) != 128 or any(ch not in "0123456789abcdef" for ch in nxp):
            r.fail("nxp-srk-hash", "-", "--nxp-srk-hash is not a SHA-512 in hex")
        elif nxp == expect:
            r.fail("nxp-srk-hash", "-", "--nxp-srk-hash equals --srk-hash: the OEM anchor must never accept a vendor container")
    pqc = None
    if args.pqc_srk_hash is not None:
        pqc = args.pqc_srk_hash.strip().lower()
        if len(pqc) != 128 or any(ch not in "0123456789abcdef" for ch in pqc):
            r.fail("pqc-srk-hash", "-", "--pqc-srk-hash is not a SHA-512 in hex")
        elif pqc in (expect, nxp):
            r.fail("pqc-srk-hash", "-", "--pqc-srk-hash equals another anchor: each SRK table has its own hash")
    try:
        d = open(args.image, "rb").read()
        start = int(args.offset, 0)
    except (OSError, ValueError) as e:
        r.fail("image", "-", str(e))
        d, start = b"", 0
    if prof is None or r.fails:
        print("rm-layout: FAIL (%d)" % max(r.fails, 1))
        return 1
    r.deviations = prof["deviations"]
    check_boot_offset(prof, r)
    cs = []
    cur = start
    # Headers come before payloads: the next slot is a header only while it ends
    # before the earliest payload any container read so far points at, so payload
    # bytes that happen to hold 0x87 at +3 are never read as a container.
    first_payload = len(d)
    while cur + ARRAY_START <= first_payload:
        if cs and d[cur + 3] != TAG_CONTAINER:
            break
        cs.append(check_container(d, cur, len(cs), prof, (expect, nxp, pqc), r))
        first_payload = min([first_payload] + [e[5] for e in cs[-1].entries if e[6] > 0])
        if cs[-1].length <= ARRAY_START:
            break
        cur += SLOT
    if r.check(bool(cs), "header-tag", "c0/-", "no container at %#x" % start):
        check_set(cs, prof, r)
        check_m7(cs, r)
        check_overlap(cs, r)
        if args.reference is not None:
            try:
                ref = read_layout(open(args.reference, "rb").read(), int(args.reference_offset, 0))
            except (OSError, ValueError, struct.error) as e:
                r.fail("reference", "-", "%s: %s" % (args.reference, e))
            else:
                check_reference(cs, ref, prof, r)
    if args.reference is None and prof["ref_diffs"]:
        r.fail("reference-unused", "-", "the profile lists reference_difference lines but no --reference was given")
    for name in sorted(set(prof["deviations"]) - r.used):
        r.fail("deviation-unused", "-", "%s is listed but the image does not show it" % name)
    if r.fails:
        print("rm-layout: FAIL (%d)" % r.fails)
        return 1
    print("rm-layout: OK, containers %d, known deviations: %s"
          % (len(cs), " ".join("%s(%s)" % (n, prof["deviations"][n]) for n in sorted(r.used)) or "none"))
    return 0


if __name__ == "__main__":
    sys.exit(main())

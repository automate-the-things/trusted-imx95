#!/usr/bin/env bash
# test/ahab_rm_layout_test.sh: scripts/ahab/rm-layout-check.py on small byte fixtures
# (docs/boot-container/boot-image.md, "Layout check"). The fixtures are written here by
# python3 -I with struct, in a temp dir; no SPSDK, no key, no board.
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

CHK=$ROOT/scripts/ahab/rm-layout-check.py
FX=$TMP_ROOT/fx
mkdir -p "$FX"

# gen <name> <mutation>: writes $FX/<name>.bin and $FX/<name>.srk (the SHA-512 of its SRK
# table, the value srk-hash.py prints for a real image). The clean fixture is one OEM
# container (SRK set OEM) with an M33, an M7 (in the M33-view ITCM) and an A55 executable,
# its signature block parts on 8-byte boundaries. A mutation of HYBRID gives the OEM
# containers the tables and signatures named there; $FX/<name>.psrk is then the SHA-512 of
# the second table.
gen() {
	python3 -I - "$FX/$1" "$2" <<'PY'
import hashlib
import struct
import sys

out, mut = sys.argv[1], sys.argv[2]
SLOT = 0x4000


def payload(tag, n=0x400):
    body = b"PAYL" + (tag.encode() * n)[: n - 4]
    return body


def srk_parts(seed=b"fake srk"):
    recs = b""
    for i in range(4):
        key = hashlib.sha384(seed + b" %d" % i).digest() * 2
        recs += bytes([0xE1, 0x4C, 0x00, 0x27, 0x01, 0x02, 0x00, 0x00]) + struct.pack("<HH", 48, 48)
        recs += hashlib.sha512(key).digest()
    table = bytes([0xD7]) + struct.pack("<H", 4 + len(recs)) + bytes([0x43]) + recs
    if mut == "srk-tag":
        table = bytes([0xD6]) + table[1:]
    data = bytes([0x00, 0x68, 0x00, 0x5D, 0, 0, 0, 0]) + hashlib.sha384(b"fake srk 0").digest() * 2
    arr_body = bytes([1, 0, 0, 0]) + table + data
    arr = bytes([0x00]) + struct.pack("<H", 4 + len(arr_body)) + bytes([0x5A]) + arr_body
    return arr, table


# The hybrid shapes: the four records of each SRK table, and the signatures, one letter
# each: E ECDSA P-384, e ECDSA P-256, M ML-DSA-65, N ML-DSA-87, x a parameter set no
# ML-DSA record has, s an ML-DSA-65 signature one byte short.
RECORDS = {"E": (0x27, 2, 48, 48), "e": (0x27, 1, 32, 32), "M": (0xD2, 9, 1952, 0), "N": (0xD2, 10, 2592, 0),
           "x": (0xD2, 8, 1952, 0)}
SIGS = {"E": 96, "M": 3309, "N": 4627, "s": 3308}
HYBRID = {
    "hy": ("EEEE MMMM", "EM"),
    "hy-87": ("EEEE NNNN", "EN"),
    "hy-hash": ("EEEE MMMM", "EM"),
    "hy-ec-in-1": ("EEEE MMME", "EM"),
    "hy-pq-in-0": ("EEEM MMMM", "EM"),
    "hy-swap": ("MMMM EEEE", "ME"),
    "hy-two-ec": ("EEEE EEEE", "EE"),
    "hy-p256": ("EEEe MMMM", "EM"),
    "hy-params": ("EEEE MMMN", "EM"),
    "hy-param-x": ("EEEE xxxx", "EM"),
    "hy-three": ("EEEE MMMM MMMM", "EM"),
    "hy-one-sig": ("EEEE MMMM", "E"),
    "hy-short-sig": ("EEEE MMMM", "Es"),
    "hy-pq-only": ("MMMM", "M"),
    "vo-hy": ("EEEE MMMM", "EM"),
    "vo-hy-o1": ("EEEE MMMM", "EM"),
}
# vo-v2: the vendor container has two tables of neither OEM shape, the OEM ones have one.
VENDOR_TWO = ("EEEE MNEe", "EM")


def hybrid_parts(shape, seed):
    """(SRK table array, its tables, the signature part) of a shape."""
    tables, body = [], b""
    for t, letters in enumerate(shape[0].split()):
        recs = b""
        for i, x in enumerate(letters):
            alg, param, l0, l1 = RECORDS[x]
            recs += bytes([0xE1, 0x4C, 0x00, alg, 0x01, param, 0x00, 0x00]) + struct.pack("<HH", l0, l1)
            recs += hashlib.sha512(seed + b" %d %d" % (t, i)).digest()
        table = bytes([0xD7]) + struct.pack("<H", 4 + len(recs)) + bytes([0x43]) + recs
        key = b"K" * sum(RECORDS[letters[0]][2:])
        tables.append(table)
        body += table + bytes([0x00]) + struct.pack("<H", 8 + len(key)) + bytes([0x5D, 0, 0, 0, 0]) + key
    body = bytes([len(tables), 0, 0, 0]) + body
    arr = bytes([0x00]) + struct.pack("<H", 4 + len(body)) + bytes([0x5A]) + body
    sig = b""
    for x in shape[1]:
        sig += bytes([0x00]) + struct.pack("<H", 8 + SIGS[x]) + bytes([0xD8, 0, 0, 0, 0]) + b"S" * SIGS[x]
    return arr, tables, sig


def container(start, entries, srk_set=2, flags_extra=0, seed=b"fake srk", shape=None):
    """entries: (abs payload offset, payload, load, entry, flags); returns the header bytes."""
    n = len(entries)
    sigoff = 0x10 + 128 * n
    if shape:
        arr, tabs, hybrid_sig = hybrid_parts(shape, seed)
        table = tabs[0]
        if srk_set == 2:
            pqc_tables.extend(tabs[1:2])
    else:
        arr, table = srk_parts(seed)
    sig_at = 0x10 + len(arr)
    if mut == "sig-align":
        sig_at += 2
    elif mut != "sig-align-4":
        sig_at = (sig_at + 7) & ~7
    sig = bytes([0x00, 0x68, 0x00, 0xD8, 0, 0, 0, 0]) + hashlib.sha384(b"fake sig").digest() * 2
    if shape:
        sig = hybrid_sig
    # a55-big: the second container's signature block ends in 16 KB of zero padding,
    # so that header is over 16 KB and every other rule still holds.
    pad = 0x4000 if mut == "a55-big" and start == SLOT else 0
    sb_len = sig_at + len(sig) + pad
    if mut == "sig-overlap":
        # The SRK array's length and its SRK data's length run on through the
        # signature: the two parts share bytes, the table and its hash unchanged.
        extra = sb_len - 0x10 - len(arr)
        a2 = bytearray(arr)
        struct.pack_into("<H", a2, 1, len(arr) + extra)
        struct.pack_into("<H", a2, len(arr) - 0x68 + 1, 0x68 + extra)
        arr = bytes(a2)
    sb = bytes([0x01]) + struct.pack("<H", sb_len) + bytes([0x90])
    sb += struct.pack("<HHHHI", 0, 0x10, sig_at, 0, 0)
    sb += arr + bytes(sig_at - 0x10 - len(arr)) + sig + bytes(pad)
    length = sigoff + sb_len
    ver = 0x03 if mut == "version" and start == 0 else 0x02
    tag = 0x88 if mut == "tag" and start == 0 else 0x87
    flags = srk_set | flags_extra
    if start == 0:
        flags |= {"reserved": 1 << 19, "vdet": 3 << 22, "fastboot": 1 << 16}.get(mut, 0)
    h = struct.pack("<4I", ver | (length << 8) | (tag << 24), flags, n << 24, sigoff)
    for i, (a, p, load, entry, fl) in enumerate(entries):
        name = {0: "sha256", 1: "sha384", 2: "sha512"}[(fl >> 8) & 0xF]
        dg = hashlib.new(name, p).digest()
        size = len(p)
        if mut == "past-end" and start == 0 and i == 0:
            size = 0x100000
        if mut == "hash" and start == 0 and i == 0:
            dg = bytes([dg[0] ^ 1]) + dg[1:]
        iv = bytes([1]) + bytes(31) if mut == "iv" and start == 0 and i == 0 else bytes(32)
        h += struct.pack("<IIQQII", a - start, size, load, entry, fl, 0) + dg.ljust(64, b"\0") + iv
    assert len(h) == sigoff
    return h + sb, table


m7_load = {"m7-out": 0x80000000, "unknown-dev": 0x0}.get(mut, 0x303C0000)
specs = [[("m33", 0x1FFC0000, 0x1FFC0000, 0x113), ("m7", m7_load, 0x303C0000, 0x0B3), ("a55", 0x8A200000, 0x8A200000, 0x223)]]
if mut == "dup-kind":
    specs.append([("m33b", 0x1FFC0000, 0x1FFC0000, 0x113)])
if mut == "ele-after":
    specs.append([("ele", 0, 0, 0x166 & ~0xF0 | 0x10)])
if mut in ("a55-extra", "a55-big"):
    specs.append([("a55b", 0x8A400000, 0x8A400000, 0x223)])
# vo*: the V1/O1/O2 layout (docs/plans/376.md slice 2): V1 an ELE firmware entry on the
# vendor (NXP) SRK set with its own table; O1 OEI (type 0x5), M33, M7 and the A55 SPL;
# O2 three A55 executables, the set the SPL loads.
VENDOR = b"fake vendor srk"
if mut.startswith("vo"):
    o1 = [("oei", 0x1FFC0000, 0x1FFC0001, 0x115), ("m33", 0x1FFC0000, 0x1FFC0000, 0x113),
          ("m7", m7_load, 0x303C0000, 0x0B3), ("spl", 0x20480000, 0x20480000, 0x223)]
    if mut == "vo-no-spl":
        o1 = o1[:3]
    o2 = [("atf", 0x8A200000, 0x8A200000, 0x223), ("ubt", 0x90200000, 0x90200000, 0x223),
          ("tee", 0x8C000000, 0x8C000000, 0x223)]
    if mut == "vo-o2-m7":
        o2[2] = ("m7b", 0x303C0000, 0x303C0000, 0x0B3)
    specs = [[("ele", 0, 0, 0x116)], o1, o2]
    if mut == "vo-o3":
        specs.append([("a55c", 0x8A400000, 0x8A400000, 0x223)])
nslots = len(specs)
img = bytearray(SLOT * nslots + (0x8000 if mut == "a55-big" else 0))
pos = len(img)
tables = []
pqc_tables = []
for k, spec in enumerate(specs):
    ents = []
    for tag, load, entry, fl in spec:
        p = payload(tag)
        if mut == "hdr-bytes" and pos == SLOT * nslots:
            # The first payload sits on the next 16 KB boundary and starts like a
            # container header: version 0x02, tag 0x87 at +3.
            p = bytes([0x02, 0x10, 0x00, 0x87]) + p[4:]
        ents.append((pos, p, load, entry, fl))
        img += p
        pos += len(p)
    srk_set = 1 if spec[0][0] == "ele" else 2
    seed = b"fake srk"
    if mut.startswith("vo") and k == 0:
        srk_set = 2 if mut == "vo-ele-oem" else 1
        seed = b"fake srk" if mut in ("vo-ele-oem", "vo-same") else VENDOR
    shape = HYBRID.get(mut) if srk_set == 2 else None
    if mut == "vo-hy-o1" and k == 2:
        shape = ("EEEE", "E")  # the first table alone, so the OEM anchor still matches
    if mut == "vo-v2" and k == 0:
        shape = VENDOR_TWO
        vendor_table = hybrid_parts(shape, seed)[1][0]
    hdr, table = container(SLOT * k, ents, srk_set, seed=seed, shape=shape)
    img[SLOT * k:SLOT * k + len(hdr)] = hdr
    tables.append(table)
open(out + ".bin", "wb").write(img)
vendor_table = vendor_table if mut == "vo-v2" else srk_parts(VENDOR)[1]
open(out + ".nsrk", "w").write(hashlib.sha512(vendor_table).hexdigest() + "\n")
if mut in HYBRID:
    pqc = b"another second table" if mut == "hy-hash" or not pqc_tables else pqc_tables[0]
    open(out + ".psrk", "w").write(hashlib.sha512(pqc).hexdigest() + "\n")
want = hashlib.sha512(tables[1] if mut.startswith("vo") else tables[0]).hexdigest()
if mut == "srk-hash":
    want = hashlib.sha512(b"another table").hexdigest()
open(out + ".srk", "w").write(want + "\n")
PY
}

# profile <file> [deviation names...]: an eMMC-user profile listing the given deviations.
profile() {
	local f=$1 d
	shift
	printf 'boot_device=emmc-user\nboot_offset=0x8000\npage_size=512\n' >"$f"
	for d in "$@"; do printf 'deviation=%s unconfirmed IMX95RM \302\24713.5\n' "$d" >>"$f"; done
}

# rmc <fixture> <profile>: runs the checker with the fixture's SRK hash.
rmc() {
	run python3 -I "$CHK" "$FX/$1.bin" --profile "$2" --srk-hash "$(<"$FX/$1.srk")"
}

P0=$TMP_ROOT/plain.profile
profile "$P0"

gen clean none
rmc clean "$P0"
check "clean: the RM-conformant fixture passes with no deviation" 0 "rm-layout: OK, containers 1, known deviations: none" \
	"ok header-tag c0/-" "ok image-hash c0/e1" "ok srk-hash c0/-" "ok sigblk-align c0/-" "ok m7-tcm c0/e1" "ok oem-m33 c0/-"
if [[ "$OUT" == *FAIL* ]]; then fail "clean: no FAIL line" "$OUT"; else pass "clean: no FAIL line"; fi

# One mutant per rule: each must fail, naming the rule and the container/entry.
while read -r mut rule where; do
	gen "m-$mut" "$mut"
	rmc "m-$mut" "$P0"
	check "mutant $mut fails on $rule" 1 "FAIL $rule $where" "rm-layout: FAIL"
done <<'EOF'
version header-version c0/-
tag header-tag c0/-
reserved flags-reserved c0/-
vdet flags-vdet c0/-
fastboot fast-boot c0/-
past-end entry-bounds c0/e0
hash image-hash c0/e0
iv image-iv c0/e0
sig-align sigblk-align c0/-
srk-tag srk-table-tag c0/-
srk-hash srk-hash c0/-
sig-overlap sigblk-overlap c0/-
dup-kind one-per-kind c1/-
ele-after set-order c1/-
m7-out m7-tcm c0/e1
unknown-dev deviation c0/e1
EOF

# The deviation list: a listed deviation the image shows passes; the same shape outside
# the deviation's window still fails; a listed one the image does not show fails; an
# unknown name and a deviation without an RM cite are refused.
P1=$TMP_ROOT/m7.profile
profile "$P1" m7-load-m7-view
rmc m-unknown-dev "$P1"
check "deviation: M7 load 0x0 passes when m7-load-m7-view is listed" 0 \
	"ok m7-tcm c0/e1: known deviation m7-load-m7-view" "known deviations: m7-load-m7-view(unconfirmed)"
rmc m-m7-out "$P1"
check "deviation: M7 load 0x80000000 fails even with m7-load-m7-view listed" 1 "FAIL m7-tcm c0/e1"
rmc clean "$P1"
check "deviation: a listed deviation the image does not show fails" 1 "FAIL deviation-unused -: m7-load-m7-view"
gen m-sig4 sig-align-4
rmc m-sig4 "$P0"
check "deviation: a 4-byte signature boundary fails unlisted" 1 "FAIL deviation c0/-: sig-align-4 (rule sigblk-align)"
P2=$TMP_ROOT/sig4.profile
profile "$P2" sig-align-4
rmc m-sig4 "$P2"
check "deviation: a 4-byte signature boundary passes when sig-align-4 is listed" 0 "rm-layout: OK"
P3=$TMP_ROOT/bad.profile
profile "$P3" no-such-deviation
rmc clean "$P3"
check "profile: an unknown deviation name is refused" 1 "FAIL profile -: line 4"
printf 'boot_device=emmc-user\nboot_offset=0x8000\npage_size=512\ndeviation=sig-align-4 unconfirmed see the RM\n' >"$P3"
rmc clean "$P3"
check "profile: a deviation without an IMX95RM section cite is refused" 1 "has no bare IMX95RM § cite"
# A cite that adds a revision or a page to the section is refused too (fixture values, not the manual's).
page='p. 1'
rev='Rev. 1'
printf 'boot_device=emmc-user\nboot_offset=0x8000\npage_size=512\ndeviation=sig-align-4 unconfirmed IMX95RM \302\24713.5, %s\n' "$page" >"$P3"
rmc clean "$P3"
check "profile: a deviation cite with a page is refused" 1 "has no bare IMX95RM § cite"
printf 'boot_device=emmc-user\nboot_offset=0x8000\npage_size=512\ndeviation=sig-align-4 unconfirmed IMX95RM %s \302\24713.5\n' "$rev" >"$P3"
rmc clean "$P3"
check "profile: a deviation cite with a revision is refused" 1 "has no bare IMX95RM § cite"
printf 'boot_device=sd\nboot_offset=0x9000\npage_size=512\n' >"$P3"
rmc clean "$P3"
check "profile: an SD image at 36 KB fails the boot offset" 1 "FAIL boot-offset -"
printf 'boot_device=sd\nboot_offset=0x108000\npage_size=512\n' >"$P3"
rmc clean "$P3"
check "profile: an SD image at 32 KB + 1 MB (the second set) passes" 0 "ok boot-offset -"
# The A55 loader set lifts only one-per-kind: the extra A55 container is still held to
# header-size and oem-align.
gen a55-extra a55-extra
rmc a55-extra "$P0"
check "loader-set: an extra A55-only OEM container after one carrying an A55 executable passes" 0 \
	"ok loader-set c1/-" "ok header-size c1/-" "ok oem-align c1/-" "rm-layout: OK, containers 2"
gen m-a55-big a55-big
rmc m-a55-big "$P0"
check "mutant a55-big: the extra A55 container's header over 16 KB fails header-size" 1 \
	"FAIL header-size c1/-" "rm-layout: FAIL"
# Header discovery stops at the earliest payload: payload bytes on the next 16 KB
# boundary that look like a container header are payload, not a second container.
gen hdr-bytes hdr-bytes
rmc hdr-bytes "$P0"
check "payload: header-shaped bytes at the first payload's 16 KB boundary are not read as a container" 0 \
	"rm-layout: OK, containers 1"
if [[ "$OUT" == *c1/* ]]; then fail "payload: no c1 line for header-shaped payload bytes" "$OUT"; else pass "payload: no c1 line for header-shaped payload bytes"; fi
run python3 -I "$CHK" "$FX/clean.bin" --profile "$P0" --srk-hash 00
check "srk-hash: a value that is not a SHA-512 is refused" 1 "FAIL srk-hash -"

# The committed profile of the test boot image names its three deviations with cites.
run python3 -I - "$ROOT/scripts/ahab/boot-image-rm-profile.txt" <<'PY'
import sys
names = [l.split("=", 1)[1].split()[0] for l in open(sys.argv[1]) if l.startswith("deviation=")]
print(" ".join(sorted(names)))
PY
check "profile: boot-image-rm-profile.txt lists the test image's deviations" 0 \
	"ele-core-6 m7-load-m7-view sig-align-4"

# --- V1, O1, O2 (docs/plans/376.md slice 2) ---
# rmcv <fixture> <profile>: the checker with the fixture's OEM and vendor SRK hashes.
rmcv() {
	run python3 -I "$CHK" "$FX/$1.bin" --profile "$2" --srk-hash "$(<"$FX/$1.srk")" --nxp-srk-hash "$(<"$FX/$1.nsrk")"
}
gen vo vo
rmcv vo "$P0"
check "v1o1o2: V1 on the vendor set, O1 and the A55 loader set O2 pass with no deviation" 0 \
	"ok srk-set c0/-" "ok srk-hash c0/-" "ok srk-hash c1/-" "ok loader-set c2/-" \
	"rm-layout: OK, containers 3, known deviations: none"
if [[ "$OUT" == *FAIL* ]]; then fail "v1o1o2: no FAIL line" "$OUT"; else pass "v1o1o2: no FAIL line"; fi
while read -r mut rule where; do
	gen "m-$mut" "$mut"
	rmcv "m-$mut" "$P0"
	check "v1o1o2 mutant $mut fails on $rule" 1 "FAIL $rule $where" "rm-layout: FAIL"
done <<'EOF'
vo-o2-m7 one-per-kind c2/-
vo-no-spl one-per-kind c2/-
vo-o3 one-per-kind c3/-
vo-ele-oem srk-set c0/-
vo-same srk-hash c0/-
EOF
run python3 -I "$CHK" "$FX/vo.bin" --profile "$P0" --srk-hash "$(<"$FX/vo.srk")"
check "v1o1o2: a vendor-set container with no --nxp-srk-hash fails" 1 "FAIL srk-hash c0/-: vendor SRK set, no --nxp-srk-hash" "rm-layout: FAIL"
run python3 -I "$CHK" "$FX/vo.bin" --profile "$P0" --srk-hash "$(<"$FX/vo.srk")" --nxp-srk-hash "$(<"$FX/vo.srk")"
check "v1o1o2: the OEM anchor given as the vendor anchor is refused" 1 "FAIL nxp-srk-hash -" "rm-layout: FAIL"
# The retired deviations: a profile naming either is refused, and an image that shows
# either shape fails.
for dev in ele-oem-srk a55-own-container; do
	profile "$TMP_ROOT/$dev.profile" "$dev"
	rmcv vo "$TMP_ROOT/$dev.profile"
	check "profile: the retired deviation $dev is refused" 1 "FAIL profile -: line 4"
done
rmcv m-vo-ele-oem "$TMP_ROOT/ele-oem-srk.profile"
check "v1o1o2: an ELE container on the OEM set fails with ele-oem-srk listed" 1 "rm-layout: FAIL"
rmcv m-vo-no-spl "$TMP_ROOT/a55-own-container.profile"
check "v1o1o2: an A55 container with no SPL in O1 fails with a55-own-container listed" 1 "rm-layout: FAIL"
run python3 -I - "$ROOT/scripts/ahab/boot-image-rm-profile.txt" <<'PY'
import sys
names = [l.split("=", 1)[1].split()[0] for l in open(sys.argv[1]) if l.startswith("deviation=")]
print("deviations: " + " ".join(sorted(names)) + ";")
PY
check "profile: boot-image-rm-profile.txt lists neither retired deviation" 0 \
	"deviations: ele-core-6 m7-load-m7-view sig-align-4;"

# --- hybrid: an OEM container with an ECDSA P-384 and an ML-DSA SRK table (docs/plans/763.md slice 4) ---
# rmch <fixture> [option...]: the checker with the fixture's OEM and second-table hashes.
rmch() {
	local f=$1
	shift
	run python3 -I "$CHK" "$FX/$f.bin" --profile "$P0" --srk-hash "$(<"$FX/$f.srk")" --pqc-srk-hash "$(<"$FX/$f.psrk")" "$@"
}
for f in hy hy-87; do
	gen "$f" "$f"
	rmch "$f"
	check "hybrid: $f passes with its second-table hash" 0 "ok srk-hash c0/-" "ok pqc-srk-hash c0/-" \
		"ok srk-table-count c0/-" "ok srk-table-mixed c0/-" "ok srk-table-order c0/-" "ok srk-table-alg c0/-" \
		"ok srk-table-curve c0/-" "ok srk-table-param c0/-" "ok signature-length c0/-" \
		"rm-layout: OK, containers 1, known deviations: none"
	if [[ "$OUT" == *FAIL* ]]; then fail "hybrid: $f has no FAIL line" "$OUT"; else pass "hybrid: $f has no FAIL line"; fi
done
# Each mutant breaks one rule and nothing else.
while IFS='|' read -r mut rule why; do
	gen "m-$mut" "$mut"
	rmch "m-$mut"
	check "hybrid mutant $mut fails on $rule alone" 1 "FAIL $rule c0/-: $why" "rm-layout: FAIL (1)"
done <<'EOF'
hy-hash|pqc-srk-hash|SHA-512 of the second SRK table is
hy-ec-in-1|srk-table-mixed|table 1 mixes
hy-pq-in-0|srk-table-mixed|table 0 mixes
hy-two-ec|srk-table-alg|table 1 of two holds ecdsa
hy-p256|srk-table-curve|table 0 of two
hy-params|srk-table-param|table 1 has the parameter sets [9, 9, 9, 10]
hy-param-x|srk-table-param|table 1 has the parameter sets [8, 8, 8, 8]
hy-three|srk-table-count|3 SRK tables
hy-one-sig|signature-length|two SRK tables, but the signature part holds one signature (104 bytes)
hy-short-sig|signature-length|second signature length 3316, want 3317 (ML-DSA-65)
EOF
gen m-hy-swap hy-swap
rmch m-hy-swap
check "hybrid: an ML-DSA table before the ECDSA one fails on srk-table-order" 1 "FAIL srk-table-order c0/-" "rm-layout: FAIL"
gen m-hy-pq-only hy-pq-only
rmc m-hy-pq-only "$P0"
check "hybrid: a single ML-DSA table fails on srk-table-order alone" 1 "FAIL srk-table-order c0/-" "rm-layout: FAIL (1)"
rmc hy "$P0"
check "hybrid: two tables without --pqc-srk-hash fail" 1 \
	"FAIL pqc-srk-hash c0/-: two SRK tables, no --pqc-srk-hash" "rm-layout: FAIL (1)"
run python3 -I "$CHK" "$FX/clean.bin" --profile "$P0" --srk-hash "$(<"$FX/clean.srk")" --pqc-srk-hash "$(<"$FX/hy.psrk")"
check "hybrid: one table with --pqc-srk-hash fails" 1 \
	"FAIL pqc-srk-hash c0/-: one SRK table, but --pqc-srk-hash names a second" "rm-layout: FAIL (1)"
run python3 -I "$CHK" "$FX/hy.bin" --profile "$P0" --srk-hash "$(<"$FX/hy.srk")" --pqc-srk-hash 00
check "hybrid: a --pqc-srk-hash that is not a SHA-512 is refused" 1 "FAIL pqc-srk-hash -: --pqc-srk-hash is not"
run python3 -I "$CHK" "$FX/hy.bin" --profile "$P0" --srk-hash "$(<"$FX/hy.srk")" --pqc-srk-hash "$(<"$FX/hy.srk")"
check "hybrid: the first table's hash given for the second is refused" 1 "FAIL pqc-srk-hash -: --pqc-srk-hash equals another anchor"
# The vendor container is held to neither shape: one table beside hybrid OEM containers, or
# two tables of another shape beside classical ones.
gen vo-hy vo-hy
rmch vo-hy --nxp-srk-hash "$(<"$FX/vo-hy.nsrk")"
check "hybrid: a one-table vendor container beside hybrid O1 and O2 passes" 0 "ok pqc-srk-hash c1/-" "ok pqc-srk-hash c2/-" \
	"rm-layout: OK, containers 3"
if [[ "$OUT" == *"pqc-srk-hash c0/"* ]]; then fail "hybrid: the vendor container is not held to --pqc-srk-hash" "$OUT"; else pass "hybrid: the vendor container is not held to --pqc-srk-hash"; fi
gen vo-v2 vo-v2
rmcv vo-v2 "$P0"
check "hybrid: a two-table vendor container of another shape passes" 0 "ok srk-hash c0/-" "rm-layout: OK, containers 3"
if [[ "$OUT" == *srk-table-mixed* ]]; then fail "hybrid: the vendor container is not held to the table shapes" "$OUT"; else pass "hybrid: the vendor container is not held to the table shapes"; fi
gen m-vo-hy-o1 vo-hy-o1
rmch m-vo-hy-o1 --nxp-srk-hash "$(<"$FX/m-vo-hy-o1.nsrk")"
check "hybrid: a one-table O2 beside a hybrid O1 fails" 1 "FAIL pqc-srk-hash c2/-: one SRK table" "rm-layout: FAIL (1)"

# --- --reference: the unsigned container the Yocto build assembled ---
# The clean fixture is its own matching reference; the reference with its last
# image entry dropped (num_images one less) has an entry missing.
python3 -I - "$FX/clean.bin" "$FX/ref-short.bin" "$FX/ref-last.txt" <<'PY'
import struct
import sys

d = bytearray(open(sys.argv[1], "rb").read())
n = d[11]
e = 0x10 + 128 * (n - 1)
_off, _size, load, entry, fl, _meta = struct.unpack_from("<IIQQII", d, e)
d[11] = n - 1
open(sys.argv[2], "wb").write(bytes(d))
open(sys.argv[3], "w").write("%#x %#x %#x %#x\n" % (fl & 0xF, (fl >> 4) & 0xF, load, entry))
PY
read -r l_type l_core l_load l_entry <"$FX/ref-last.txt"
run python3 -I "$CHK" "$FX/clean.bin" --profile "$P0" --srk-hash "$(<"$FX/clean.srk")" --reference "$FX/clean.bin"
check "reference: an image matching its reference passes" 0 "ok reference-count -" "ok reference-entries c0/-" "rm-layout: OK, containers 1"
run python3 -I "$CHK" "$FX/clean.bin" --profile "$P0" --srk-hash "$(<"$FX/clean.srk")" --reference "$FX/ref-short.bin"
check "reference: a reference with an entry missing fails" 1 \
	"FAIL reference-entries c0/-: the image adds an entry type $l_type core $l_core load $l_load entry $l_entry the reference does not hold" "rm-layout: FAIL (1)"
P1=$TMP_ROOT/refdiff.profile
profile "$P1"
echo "reference_difference=c0 extra $l_type $l_core $l_load $l_entry the test names it" >>"$P1"
run python3 -I "$CHK" "$FX/clean.bin" --profile "$P1" --srk-hash "$(<"$FX/clean.srk")" --reference "$FX/ref-short.bin"
check "reference: a difference the profile names passes" 0 "named difference: extra type $l_type" "rm-layout: OK"
run python3 -I "$CHK" "$FX/clean.bin" --profile "$P1" --srk-hash "$(<"$FX/clean.srk")" --reference "$FX/clean.bin"
check "reference: a named difference the images do not show fails" 1 "FAIL reference-unused -"
run python3 -I "$CHK" "$FX/clean.bin" --profile "$P1" --srk-hash "$(<"$FX/clean.srk")"
check "reference: reference_difference lines without --reference fail" 1 "no --reference was given"
run python3 -I "$CHK" "$FX/clean.bin" --profile "$P0" --srk-hash "$(<"$FX/clean.srk")" --reference "$FX/none.bin"
check "reference: a missing reference file fails" 1 "FAIL reference -"

# One reference_difference line names one occurrence: a reference holding the
# clean fixture's last entry twice more makes the image lack it twice.
python3 -I - "$FX/clean.bin" "$FX/ref-dup.bin" <<'PY'
import sys

d = bytearray(open(sys.argv[1], "rb").read())
n = d[11]
last = d[0x10 + 128 * (n - 1):0x10 + 128 * n]
for i in (n, n + 1):
    d[0x10 + 128 * i:0x10 + 128 * (i + 1)] = last
d[11] = n + 2
open(sys.argv[2], "wb").write(bytes(d))
PY
lacks="the image lacks an entry type $l_type core $l_core load $l_load entry $l_entry the reference holds"
P1=$TMP_ROOT/refdup1.profile
profile "$P1"
echo "reference_difference=c0 missing $l_type $l_core $l_load $l_entry the test names one" >>"$P1"
run python3 -I "$CHK" "$FX/clean.bin" --profile "$P1" --srk-hash "$(<"$FX/clean.srk")" --reference "$FX/ref-dup.bin"
check "reference: one line for an entry lacking twice fails" 1 \
	"named difference: missing type $l_type" "FAIL reference-entries c0/-: $lacks" "rm-layout: FAIL (1)"
P2=$TMP_ROOT/refdup2.profile
profile "$P2"
echo "reference_difference=c0 missing $l_type $l_core $l_load $l_entry the test names one" >>"$P2"
echo "reference_difference=c0 missing $l_type $l_core $l_load $l_entry the test names two" >>"$P2"
run python3 -I "$CHK" "$FX/clean.bin" --profile "$P2" --srk-hash "$(<"$FX/clean.srk")" --reference "$FX/ref-dup.bin"
check "reference: two lines for an entry lacking twice pass" 0 "named difference: missing type $l_type" "rm-layout: OK"
echo "reference_difference=c0 missing $l_type $l_core $l_load $l_entry the test names three" >>"$P2"
run python3 -I "$CHK" "$FX/clean.bin" --profile "$P2" --srk-hash "$(<"$FX/clean.srk")" --reference "$FX/ref-dup.bin"
check "reference: three lines for an entry lacking twice fail" 1 \
	"FAIL reference-unused -: profile line" "the test names three" "rm-layout: FAIL (1)"

finish

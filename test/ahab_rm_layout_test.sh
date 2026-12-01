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
# its signature block parts on 8-byte boundaries.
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


def srk_parts():
    recs = b""
    for i in range(4):
        key = hashlib.sha384(b"fake srk %d" % i).digest() * 2
        recs += bytes([0xE1, 0x4C, 0x00, 0x27, 0x01, 0x02, 0x00, 0x00]) + struct.pack("<HH", 48, 48)
        recs += hashlib.sha512(key).digest()
    table = bytes([0xD7]) + struct.pack("<H", 4 + len(recs)) + bytes([0x43]) + recs
    if mut == "srk-tag":
        table = bytes([0xD6]) + table[1:]
    data = bytes([0x00, 0x68, 0x00, 0x5D, 0, 0, 0, 0]) + hashlib.sha384(b"fake srk 0").digest() * 2
    arr_body = bytes([1, 0, 0, 0]) + table + data
    arr = bytes([0x00]) + struct.pack("<H", 4 + len(arr_body)) + bytes([0x5A]) + arr_body
    return arr, table


def container(start, entries, srk_set=2, flags_extra=0):
    """entries: (abs payload offset, payload, load, entry, flags); returns the header bytes."""
    n = len(entries)
    sigoff = 0x10 + 128 * n
    arr, table = srk_parts()
    sig_at = 0x10 + len(arr)
    if mut == "sig-align":
        sig_at += 2
    elif mut != "sig-align-4":
        sig_at = (sig_at + 7) & ~7
    sig = bytes([0x00, 0x68, 0x00, 0xD8, 0, 0, 0, 0]) + hashlib.sha384(b"fake sig").digest() * 2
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
nslots = len(specs)
img = bytearray(SLOT * nslots + (0x8000 if mut == "a55-big" else 0))
pos = len(img)
tables = []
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
    hdr, table = container(SLOT * k, ents, srk_set)
    img[SLOT * k:SLOT * k + len(hdr)] = hdr
    tables.append(table)
open(out + ".bin", "wb").write(img)
want = hashlib.sha512(tables[0]).hexdigest()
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
	for d in "$@"; do printf 'deviation=%s unconfirmed IMX95RM Rev. 7 \302\24713.5, p. 287\n' "$d" >>"$f"; done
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
check "profile: a deviation without an IMX95RM Rev. 7 cite is refused" 1 "has no IMX95RM Rev. 7"
printf 'boot_device=sd\nboot_offset=0x9000\npage_size=512\n' >"$P3"
rmc clean "$P3"
check "profile: an SD image at 36 KB fails the boot offset" 1 "FAIL boot-offset -"
printf 'boot_device=sd\nboot_offset=0x108000\npage_size=512\n' >"$P3"
rmc clean "$P3"
check "profile: an SD image at 32 KB + 1 MB (the second set) passes" 0 "ok boot-offset -"
# a55-own-container lifts only one-per-kind: the extra A55 container is still held to
# header-size and oem-align.
P4=$TMP_ROOT/a55.profile
profile "$P4" a55-own-container
gen a55-extra a55-extra
rmc a55-extra "$P4"
check "deviation: an extra A55-only OEM container passes when a55-own-container is listed" 0 \
	"known deviation a55-own-container" "ok header-size c1/-" "ok oem-align c1/-" "rm-layout: OK, containers 2"
gen m-a55-big a55-big
rmc m-a55-big "$P4"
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

# The committed profile of the test boot image names its five deviations with cites.
run python3 -I - "$ROOT/scripts/ahab/boot-image-rm-profile.txt" <<'PY'
import sys
names = [l.split("=", 1)[1].split()[0] for l in open(sys.argv[1]) if l.startswith("deviation=")]
print(" ".join(sorted(names)))
PY
check "profile: boot-image-rm-profile.txt lists the test image's deviations" 0 \
	"a55-own-container ele-core-6 ele-oem-srk m7-load-m7-view sig-align-4"

finish

#!/usr/bin/env bash
# Test of scripts/platform-image-ram-bundle.py (row #204, plan slice 10).
#
# Every fixture is built at run time in a temporary directory: a rootfs tar
# archive written by Python's tarfile (owners, device numbers and a setuid bit
# need no root there), an output directory with a stand-in kernel, device tree
# and boot image, and its SHA256SUMS. The script runs for real on them.
#
# Cases: the conversion passes and the bundle's SHA256SUMS holds; the
# initramfs, read back by the test's own newc reader and listed with
# `cpio -t -v`, matches the archive member by member, and the listing refuses
# a cut initramfs and an archive other than the one converted. The listing is
# required where REQUIRE_CPIO=1 (the toolchain image, whose BusyBox has cpio):
# there a missing cpio fails the test; elsewhere it is skipped with a NOTE.
# CPIO names the tool (default cpio). A second conversion gives the same bytes; a
# member type newc cannot hold fails; an Image that does not match SHA256SUMS
# fails; a kernel missing from SHA256SUMS fails; two images need --image; each
# archive the script refuses (an absolute or '..' member path, a name given
# twice, a hard link to a later or non-regular member, a .tar.zst) fails with
# its own message and leaves no bundle; an Image, device tree or rootfs archive
# changed between the SHA256SUMS check and its copy fails; a usage error exits 2.
set -u

ROOT=$(cd "$(dirname "$0")/.." && pwd)
SCRIPT="$ROOT/scripts/platform-image-ram-bundle.py"
CPIO=${CPIO:-cpio}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

fails=0
pass() { echo "ok   $1"; }
fail() { echo "FAIL $1"; fails=$((fails + 1)); }
expect() {
	local what=$1
	shift
	if "$@"; then pass "$what"; else fail "$what"; fi
}

# mkarchive DEST KIND: write a rootfs archive. KIND good, or bad (adds a member of
# tar type 'V', a volume label, which newc cannot hold).
mkarchive() {
	python3 -I - "$1" "$2" <<'EOF'
import io, sys, tarfile
dest, kind = sys.argv[1], sys.argv[2]

def add(t, name, typ, mode, uid=0, gid=0, data=b"", link="", dev=(0, 0), xattr=None):
    i = tarfile.TarInfo(name)
    i.type, i.mode, i.uid, i.gid, i.mtime = typ, mode, uid, gid, 1700000000
    i.linkname = link
    i.devmajor, i.devminor = dev
    if xattr:
        i.pax_headers = {"SCHILY.xattr." + xattr: "v"}
    if typ == tarfile.REGTYPE:
        i.size = len(data)
        t.addfile(i, io.BytesIO(data))
    else:
        t.addfile(i)

with tarfile.open(dest, "w", format=tarfile.PAX_FORMAT) as t:
    # deliberately not in sorted order
    add(t, "./", tarfile.DIRTYPE, 0o755)
    add(t, "./usr/", tarfile.DIRTYPE, 0o755)
    add(t, "./usr/bin/", tarfile.DIRTYPE, 0o755)
    add(t, "./usr/bin/su", tarfile.REGTYPE, 0o4755, data=b"su\n")
    add(t, "./bin/", tarfile.DIRTYPE, 0o755)
    add(t, "./bin/busybox", tarfile.REGTYPE, 0o755, data=b"busybox body, odd length")
    add(t, "./bin/sh", tarfile.SYMTYPE, 0o777, link="busybox")
    add(t, "./bin/ash", tarfile.LNKTYPE, 0o755, link="./bin/busybox")
    add(t, "./aa-first-link", tarfile.LNKTYPE, 0o755, link="./bin/busybox")
    add(t, "./dev/", tarfile.DIRTYPE, 0o755)
    add(t, "./dev/null", tarfile.CHRTYPE, 0o666, dev=(1, 3))
    add(t, "./dev/sda", tarfile.BLKTYPE, 0o660, gid=6, dev=(8, 0))
    add(t, "./run/", tarfile.DIRTYPE, 0o755)
    add(t, "./run/initctl", tarfile.FIFOTYPE, 0o600)
    add(t, "./home/", tarfile.DIRTYPE, 0o755)
    add(t, "./home/user/", tarfile.DIRTYPE, 0o700, uid=1000, gid=1000)
    add(t, "./home/user/notes", tarfile.REGTYPE, 0o600, uid=1000, gid=1000, data=b"x" * 5001)
    add(t, "./etc/", tarfile.DIRTYPE, 0o755)
    add(t, "./etc/empty", tarfile.REGTYPE, 0o644)
    add(t, "./usr/bin/ping", tarfile.REGTYPE, 0o755, data=b"ping\n", xattr="security.capability")
    if kind == "bad":
        add(t, "./label", b"V", 0o644)
EOF
}

# mkout DIR KIND: an output directory with the published files and SHA256SUMS.
mkout() {
	mkdir -p "$1"
	printf 'kernel image %s\n' "$RANDOM" >"$1/Image"
	printf 'device tree\n' >"$1/imx95-19x19-frdm-pro-trusted.dtb"
	printf 'boot container\n' >"$1/imx-boot.tagged"
	mkarchive "$1/trusted-imx95-image-imx95-frdm-pro.rootfs.tar" "$2"
	python3 -I -c 'import gzip, sys; open(sys.argv[2], "wb").write(gzip.compress(open(sys.argv[1], "rb").read(), mtime=0))' \
		"$1/trusted-imx95-image-imx95-frdm-pro.rootfs.tar" "$1/trusted-imx95-image-imx95-frdm-pro.rootfs.tar.gz"
	(cd "$1" && sha256sum -- * >SHA256SUMS)
}

run() { # run OUT BUNDLE [args]: output in $OUT_TXT, exit code in $RC
	local o=$1 b=$2
	shift 2
	OUT_TXT=$(python3 -I "$SCRIPT" --out "$o" --bundle "$b" "$@" 2>&1)
	RC=$?
}

# compare BUNDLE ARCHIVE: the test's own newc reader against the archive.
compare() {
	python3 -I - "$1/initramfs.cpio" "$2" <<'EOF'
import hashlib, stat, sys, tarfile
cpio_path, tar_path = sys.argv[1], sys.argv[2]
data = open(cpio_path, "rb").read()
pos, entries = 0, []
while True:
    h = data[pos:pos + 110]
    assert h[:6] == b"070701", f"bad magic at {pos}"
    f = [int(h[6 + 8 * i:14 + 8 * i], 16) for i in range(13)]
    ino, mode, uid, gid, nlink, mtime, size, _, _, rmaj, rmin, nsz, chk = f
    name = data[pos + 110:pos + 110 + nsz - 1].decode()
    pos = (pos + 110 + nsz + 3) & ~3
    body = data[pos:pos + size]
    pos = (pos + size + 3) & ~3
    if name == "TRAILER!!!":
        break
    assert mtime == 0 and chk == 0, name
    entries.append((name, ino, mode, uid, gid, nlink, body, rmaj, rmin))
assert data[pos:].strip(b"\0") == b"" and len(data) % 4 == 0, "trailing bytes"

def norm(n):
    n = n[2:] if n.startswith("./") else n
    n = n.rstrip("/")
    return n or "."

tar = tarfile.open(tar_path)
members = {norm(m.name): m for m in tar}
got = {e[0]: e for e in entries}
problems = []
if sorted(got) != sorted(members):
    problems.append(f"names differ: {sorted(set(got) ^ set(members))}")
key = lambda n: () if n == "." else tuple(n.split("/"))
if [e[0] for e in entries] != sorted(got, key=key):
    problems.append("not in sorted path order")
seen_ino = {}
for name, m in members.items():
    if name not in got:
        continue
    _, ino, mode, uid, gid, nlink, body, rmaj, rmin = got[name]
    src = members[norm(m.linkname)] if m.islnk() else m
    want_type = {tarfile.REGTYPE: stat.S_IFREG, tarfile.DIRTYPE: stat.S_IFDIR, tarfile.SYMTYPE: stat.S_IFLNK,
                 tarfile.CHRTYPE: stat.S_IFCHR, tarfile.BLKTYPE: stat.S_IFBLK, tarfile.FIFOTYPE: stat.S_IFIFO}[src.type]
    if mode != want_type | src.mode:
        problems.append(f"{name}: mode {oct(mode)} != {oct(want_type | src.mode)}")
    if (uid, gid) != (src.uid, src.gid):
        problems.append(f"{name}: owner {uid}:{gid} != {src.uid}:{src.gid}")
    if src.issym() and body.decode() != src.linkname:
        problems.append(f"{name}: link target {body!r} != {src.linkname!r}")
    if (src.ischr() or src.isblk()) and (rmaj, rmin) != (src.devmajor, src.devminor):
        problems.append(f"{name}: device {rmaj},{rmin} != {src.devmajor},{src.devminor}")
    if src.isreg():
        root = norm(m.linkname) if m.islnk() else name
        seen_ino.setdefault(root, set()).add(ino)
inos = [e[1] for e in entries]
# hard links: one inode per group, the data on the first in output order
for root, s in seen_ino.items():
    if len(s) != 1:
        problems.append(f"{root}: hard links on {len(s)} inodes")
    group = [e for e in entries if e[1] in s]
    want = tar.extractfile(members[root]).read()
    if group[0][6] != want or any(e[6] for e in group[1:]) or any(e[5] != len(group) for e in group):
        problems.append(f"{root}: hard-link data or nlink wrong")
distinct = []
for i in inos:
    if i not in distinct:
        distinct.append(i)
if distinct != list(range(1, len(distinct) + 1)):
    problems.append(f"inode numbers not 1..n in order: {distinct}")
for p in problems:
    print(p)
sys.exit(1 if problems else 0)
EOF
}

# listing BUNDLE ARCHIVE: `cpio -t -v` names each member with its ls-style mode,
# and each symlink with its target.
listing() {
	"$CPIO" -t -v <"$1/initramfs.cpio" >"$tmp/list.txt" 2>/dev/null || return 1
	# GNU cpio lists every newc member. BusyBox cpio holds back a hard link
	# whose newc entry has no data (all but the first of a group, here) and
	# lists it nowhere, so with any cpio but GNU those names may be missing;
	# every other member must still be listed. The newc reader above checks
	# every member, hard links included, on any cpio.
	gnu=no
	if "$CPIO" --version 2>/dev/null | grep -q 'GNU cpio'; then gnu=yes; fi
	python3 -I - "$tmp/list.txt" "$2" "$gnu" <<'EOF'
import stat, sys, tarfile
lines = [l.rstrip("\n") for l in open(sys.argv[1]) if l.strip() and " blocks" not in l]
def norm(n):
    n = n[2:] if n.startswith("./") else n
    return n.rstrip("/") or "."
tar = tarfile.open(sys.argv[2])
members = {norm(m.name): m for m in tar}
kind = {tarfile.REGTYPE: stat.S_IFREG, tarfile.DIRTYPE: stat.S_IFDIR, tarfile.SYMTYPE: stat.S_IFLNK,
        tarfile.CHRTYPE: stat.S_IFCHR, tarfile.BLKTYPE: stat.S_IFBLK, tarfile.FIFOTYPE: stat.S_IFIFO}
groups = {}
for name, m in members.items():
    if m.islnk() or (m.isreg() and any(o.islnk() and norm(o.linkname) == name for o in members.values())):
        groups.setdefault(norm(m.linkname) if m.islnk() else name, []).append(name)
optional = set()
if sys.argv[3] != "yes":
    for names in groups.values():
        optional.update(sorted(names, key=lambda n: tuple(n.split("/")))[1:])
bad = 0
if not len(members) - len(optional) <= len(lines) <= len(members):
    print(f"cpio lists {len(lines)} members, the archive holds {len(members)}"
          f" ({len(optional)} data-less hard links may be unlisted)")
    bad = 1
for name, m in members.items():
    src = members[norm(m.linkname)] if m.islnk() else m
    want_mode = stat.filemode(kind[src.type] | src.mode)
    tail = f" {name} -> {src.linkname}" if src.issym() else f" {name}"
    if not any(l.startswith(want_mode) and l.endswith(tail) for l in lines) and name not in optional:
        print(f"cpio -t -v has no line '{want_mode} ...{tail}'")
        bad = 1
sys.exit(bad)
EOF
}

# --- 1. the conversion of a good output directory ---------------------------
out="$tmp/out"
mkout "$out" good
arch="$out/trusted-imx95-image-imx95-frdm-pro.rootfs.tar"
run "$out" "$tmp/b1"
expect "a good output directory converts (exit 0)" test "$RC" -eq 0
expect "the run ends with PASS" test "${OUT_TXT##*PASS  RAM boot bundle}" != "$OUT_TXT"
expect "the extended attribute is named on a NOTE line" \
	test "${OUT_TXT##*NOTE member usr/bin/ping: extended attributes not carried}" != "$OUT_TXT"
expect "the bundle holds Image, the device tree, initramfs.cpio and SHA256SUMS only" \
	test "$(python3 -I -c 'import os, sys; print(" ".join(sorted(os.listdir(sys.argv[1]))))' "$tmp/b1")" = "Image SHA256SUMS imx95-19x19-frdm-pro-trusted.dtb initramfs.cpio"
sums_hold() { (cd "$1" && sha256sum -c SHA256SUMS >/dev/null 2>&1); }
expect "the bundle's SHA256SUMS holds" sums_hold "$tmp/b1"
expect "the bundle's Image is the published one" cmp -s "$out/Image" "$tmp/b1/Image"
expect "the bundle's device tree is the published one" cmp -s "$out/imx95-19x19-frdm-pro-trusted.dtb" "$tmp/b1/imx95-19x19-frdm-pro-trusted.dtb"
expect "the initramfs matches the archive member by member (newc reader)" compare "$tmp/b1" "$arch"
if command -v "$CPIO" >/dev/null 2>&1; then
	expect "cpio -t -v lists the archive's members, mode, name and link target each" listing "$tmp/b1" "$arch"
	# The listing must bite: a bundle whose initramfs is cut short, and an
	# archive holding a member the bundle lacks, each fail it.
	mkdir "$tmp/bcut"
	head -c 512 "$tmp/b1/initramfs.cpio" >"$tmp/bcut/initramfs.cpio"
	if listing "$tmp/bcut" "$arch" >/dev/null; then
		fail "the cpio -t -v listing refuses an initramfs cut to its first 512 bytes"
	else
		pass "the cpio -t -v listing refuses an initramfs cut to its first 512 bytes"
	fi
	cp "$arch" "$tmp/other.tar"
	python3 -I - "$tmp/other.tar" <<'EOF'
import io, sys, tarfile
i = tarfile.TarInfo("./etc/extra")
i.mode, i.mtime, i.size = 0o644, 1700000000, 6
with tarfile.open(sys.argv[1], "a", format=tarfile.PAX_FORMAT) as t:
    t.addfile(i, io.BytesIO(b"extra\n"))
EOF
	if listing "$tmp/b1" "$tmp/other.tar" >/dev/null; then
		fail "the cpio -t -v listing refuses a bundle that does not match the archive"
	else
		pass "the cpio -t -v listing refuses a bundle that does not match the archive"
	fi
elif [ "${REQUIRE_CPIO:-}" = 1 ]; then
	# The toolchain image sets REQUIRE_CPIO=1: its BusyBox has cpio. There,
	# not finding it is a failure, not a skip.
	fail "cpio is required (REQUIRE_CPIO=1) and is not on PATH: $CPIO"
else
	echo "NOTE cpio not on PATH ($CPIO): the cpio -t -v listing is checked where cpio is installed; the toolchain image requires it (REQUIRE_CPIO=1)"
fi

# --- 2. the same inputs give the same bytes ---------------------------------
run "$out" "$tmp/b2"
expect "a second conversion passes" test "$RC" -eq 0
for f in Image imx95-19x19-frdm-pro-trusted.dtb initramfs.cpio SHA256SUMS; do
	expect "a second conversion gives the same $f" cmp -s "$tmp/b1/$f" "$tmp/b2/$f"
done
# the compressed archive alone gives the same initramfs
mkdir "$tmp/outgz"
cp "$out/Image" "$out/imx95-19x19-frdm-pro-trusted.dtb" "$out/imx-boot.tagged" "$arch.gz" "$tmp/outgz/"
(cd "$tmp/outgz" && sha256sum -- * >SHA256SUMS)
run "$tmp/outgz" "$tmp/b3"
expect "the .tar.gz alone gives the same initramfs" cmp -s "$tmp/b1/initramfs.cpio" "$tmp/b3/initramfs.cpio"

# --- 3. a member type newc cannot hold --------------------------------------
mkout "$tmp/outbad" bad
run "$tmp/outbad" "$tmp/b4"
expect "a member of tar type V fails (exit 1)" test "$RC" -eq 1
expect "the failure names the member and its type" test "${OUT_TXT##*"member label: tar type 'V' has no newc form"}" != "$OUT_TXT"
expect "nothing is left in the bundle directory" test -z "$(ls -A "$tmp/b4")"

# --- 4. an Image that does not match SHA256SUMS -----------------------------
cp -R "$out" "$tmp/outimg"
printf 'another kernel\n' >"$tmp/outimg/Image"
run "$tmp/outimg" "$tmp/b5"
expect "an Image that does not match SHA256SUMS fails (exit 1)" test "$RC" -eq 1
expect "the failure names Image" test "${OUT_TXT##*FAIL  Image: does not match SHA256SUMS}" != "$OUT_TXT"
expect "no bundle is written" test ! -e "$tmp/b5/initramfs.cpio"

# --- 5. a published file missing from SHA256SUMS -----------------------------
cp -R "$out" "$tmp/outnodtb"
rm "$tmp/outnodtb/imx95-19x19-frdm-pro-trusted.dtb"
(cd "$tmp/outnodtb" && rm SHA256SUMS && sha256sum -- * >SHA256SUMS)
run "$tmp/outnodtb" "$tmp/b6"
expect "an output directory without the device tree fails, naming it" \
	test "$RC" -eq 1 -a "${OUT_TXT##*imx95-19x19-frdm-pro-trusted.dtb: missing from SHA256SUMS}" != "$OUT_TXT"

# --- 6. two images: --image picks one ---------------------------------------
cp -R "$out" "$tmp/outtwo"
cp "$arch" "$tmp/outtwo/trusted-imx95-image-debug-imx95-frdm-pro.rootfs.tar"
(cd "$tmp/outtwo" && rm SHA256SUMS && sha256sum -- * >SHA256SUMS)
run "$tmp/outtwo" "$tmp/b7"
expect "two images without --image fail" test "$RC" -eq 1 -a "${OUT_TXT##*name one with --image}" != "$OUT_TXT"
run "$tmp/outtwo" "$tmp/b8" --image trusted-imx95-image-debug-imx95-frdm-pro
expect "--image picks the debug image" test "$RC" -eq 0 -a "${OUT_TXT##*trusted-imx95-image-debug-imx95-frdm-pro.rootfs.tar}" != "$OUT_TXT"

# --- 7. every archive the script refuses -----------------------------------
# mkrefusal DIR CASE: an output directory (Image, device tree, SHA256SUMS) whose
# rootfs archive holds one thing the script must refuse. CASE absolute, dotdot,
# twice, later (a hard link to a later member), linkdir and linksym (a hard link
# to a directory, to a symlink), or zst (a .tar.zst archive alone).
mkrefusal() {
	mkdir -p "$1"
	printf 'kernel image\n' >"$1/Image"
	printf 'device tree\n' >"$1/imx95-19x19-frdm-pro-trusted.dtb"
	python3 -I - "$1" "$2" <<'EOF'
import io, sys, tarfile
out, case = sys.argv[1], sys.argv[2]
base = out + "/trusted-imx95-image-imx95-frdm-pro.rootfs.tar"
if case == "zst":
    # the zstd frame magic only: the script refuses the archive by its name
    with open(base + ".zst", "wb") as f:
        f.write(b"\x28\xb5\x2f\xfd")
    sys.exit(0)

def add(t, name, typ, link=""):
    i = tarfile.TarInfo(name)
    i.type, i.mode, i.mtime, i.linkname = typ, 0o755, 1700000000, link
    if typ == tarfile.REGTYPE:
        i.size = 3
        t.addfile(i, io.BytesIO(b"x\n\n"))
    else:
        t.addfile(i)

R, D, S, L = tarfile.REGTYPE, tarfile.DIRTYPE, tarfile.SYMTYPE, tarfile.LNKTYPE
with tarfile.open(base, "w", format=tarfile.PAX_FORMAT) as t:
    add(t, "./", D)
    add(t, "./bin/", D)
    add(t, "./bin/busybox", R)
    if case == "absolute":
        add(t, "/etc/passwd", R)
    elif case == "dotdot":
        add(t, "./bin/../../escape", R)
    elif case == "twice":
        add(t, "bin/busybox", R)
    elif case == "later":
        add(t, "./bin/ash", L, "./bin/mount")
        add(t, "./bin/mount", R)
    elif case == "linkdir":
        add(t, "./bin-link", L, "./bin")
    elif case == "linksym":
        add(t, "./bin/sh", S, "busybox")
        add(t, "./bin/ash", L, "./bin/sh")
    else:
        sys.exit(f"mkrefusal: unknown case {case}")
EOF
	(cd "$1" && sha256sum -- * >SHA256SUMS)
}

# refused CASE MESSAGE WHAT: the script refuses CASE with exit 1 and its own
# FAIL line, and leaves no bundle.
refused() {
	mkrefusal "$tmp/ref-$1" "$1"
	run "$tmp/ref-$1" "$tmp/bref-$1"
	expect "$3 fails (exit 1)" test "$RC" -eq 1
	expect "$3: the failure says '$2'" test "${OUT_TXT##*"FAIL  $2"}" != "$OUT_TXT"
	expect "$3: no bundle is left" test -z "$(ls -A "$tmp/bref-$1" 2>/dev/null)"
}
refused absolute "member /etc/passwd: absolute path" "a member with an absolute path"
refused dotdot "member ./bin/../../escape: path with an empty, '.' or '..' component" "a member with a '..' component"
refused twice "member bin/busybox: given twice in the archive" "a name given twice"
refused later "member bin/ash: hard link to bin/mount, which is no earlier regular file" "a hard link to a later member"
refused linkdir "member bin-link: hard link to bin, which is no earlier regular file" "a hard link to a directory"
refused linksym "member bin/ash: hard link to bin/sh, which is no earlier regular file" "a hard link to a symlink"
refused zst "rootfs archive: trusted-imx95-image-imx95-frdm-pro.rootfs.tar.zst is zstd" "a .tar.zst rootfs archive"

# --- 8. a file that changes after the SHA256SUMS check ---------------------
# swapped NAME BUNDLE: run the script with its check_sums() wrapped so that,
# once the check passes, NAME in a copy of the output directory gets other
# bytes; the copy must see the change. Output in $OUT_TXT, exit code in $RC.
swapped() {
	rm -rf "$tmp/outswap"
	cp -R "$out" "$tmp/outswap"
	OUT_TXT=$(python3 -I - "$SCRIPT" "$tmp/outswap" "$2" "$1" <<'EOF' 2>&1
import importlib.util, os, sys
script, out, bundle, name = sys.argv[1:5]
spec = importlib.util.spec_from_file_location("ram_bundle", script)
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
checked = mod.check_sums
def check_then_swap(o, sums):
    checked(o, sums)
    path = os.path.join(o, name)
    data = open(path, "rb").read()
    with open(path, "wb") as f:
        f.write(data[:-1] + bytes([data[-1] ^ 1]))
mod.check_sums = check_then_swap
sys.exit(mod.main(["--out", out, "--bundle", bundle]))
EOF
	)
	RC=$?
}
for f in Image imx95-19x19-frdm-pro-trusted.dtb trusted-imx95-image-imx95-frdm-pro.rootfs.tar; do
	swapped "$f" "$tmp/bswap-$f"
	expect "$f changed after the check fails (exit 1)" test "$RC" -eq 1
	expect "$f changed after the check: the failure names it" \
		test "${OUT_TXT##*"FAIL  $f: changed after the SHA256SUMS check"}" != "$OUT_TXT"
	expect "$f changed after the check: no bundle is left" test -z "$(ls -A "$tmp/bswap-$f" 2>/dev/null)"
done

# --- 9. usage --------------------------------------------------------------
python3 -I "$SCRIPT" --out "$out" >/dev/null 2>&1
expect "a missing --bundle is a usage error (exit 2)" test "$?" -eq 2
python3 -I "$SCRIPT" --out "$tmp/none" --bundle "$tmp/b9" >/dev/null 2>&1
expect "a missing output directory is a usage error (exit 2)" test "$?" -eq 2

# The make target passes OUT, BUNDLE and IMAGE as literal arguments, never as
# shell source: a double quote, a space and ;touch ...; in a value run no command
# (the marker would land in the make directory). A command-line value holding a
# dollar sign is refused before anything runs; the same value from the
# environment is passed on as it is.
ROOT_DIR=$(dirname "$(dirname "$SCRIPT")")
bmark=pi-ram-bundle-meta-marker
rm -f "$ROOT_DIR/$bmark"
no_bmark() { expect "$1: no command ran" test ! -e "$ROOT_DIR/$bmark"; rm -f "$ROOT_DIR/$bmark"; }
mrun() { MRC=0; MOUT=$(make -s -C "$ROOT_DIR" platform-image-ram-bundle "$@" 2>&1) || MRC=$?; }
says() { test "${MOUT#*"$1"}" != "$MOUT"; }
mkout "$tmp/mk-out" good
odd="$tmp/o\" ;touch $bmark; \`touch $bmark\` \"x"
mrun OUT="$odd" BUNDLE="$tmp/mk-b0"
expect "make: an OUT with shell syntax exits 2" test "$MRC" -eq 2
expect "make: ... naming the literal path" says "--out $odd: not a directory"
no_bmark "make: an OUT with shell syntax"
bodd="$tmp/b\" ;touch $bmark; \`touch $bmark\` \"y"
mrun OUT="$tmp/mk-out" BUNDLE="$bodd"
expect "make: a BUNDLE with shell syntax converts (exit 0)" test "$MRC" -eq 0
expect "make: ... into the literal path" test -s "$bodd/initramfs.cpio"
no_bmark "make: a BUNDLE with shell syntax"
mrun OUT="$tmp/mk-out" BUNDLE="$tmp/mk-b1" IMAGE="i\" ;touch $bmark; \`touch $bmark\` \"m"
expect "make: an IMAGE with shell syntax fails" test "$MRC" -ne 0
expect "make: ... and writes no bundle" test ! -e "$tmp/mk-b1/initramfs.cpio"
no_bmark "make: an IMAGE with shell syntax"
ds="$tmp/d\$(touch $bmark)x"
for v in OUT BUNDLE IMAGE; do
	case $v in
	OUT) mrun OUT="$ds" BUNDLE="$tmp/mk-b2" ;;
	BUNDLE) mrun OUT="$tmp/mk-out" BUNDLE="$ds" ;;
	IMAGE) mrun OUT="$tmp/mk-out" BUNDLE="$tmp/mk-b2" IMAGE="$ds" ;;
	esac
	expect "make: a command-line $v with a dollar sign exits 2" test "$MRC" -eq 2
	expect "make: ... with the refusal ($v)" says "a command-line $v holding a dollar sign is refused"
	no_bmark "make: a command-line $v with a dollar sign"
done
MRC=0
MOUT=$(OUT="$tmp/mk-out" BUNDLE="$ds" make -s -C "$ROOT_DIR" platform-image-ram-bundle 2>&1) || MRC=$?
expect "make: an environment BUNDLE with a dollar sign converts (exit 0)" test "$MRC" -eq 0
expect "make: ... into the literal path" test -s "$ds/initramfs.cpio"
no_bmark "make: an environment BUNDLE with a dollar sign"

if [ "$fails" -ne 0 ]; then
	echo "platform_image_ram_bundle_test: $fails failed"
	exit 1
fi
echo "platform_image_ram_bundle_test: OK"

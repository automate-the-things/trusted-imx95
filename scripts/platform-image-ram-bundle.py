#!/usr/bin/env python3
"""A RAM boot bundle from a platform-image output directory (row #204, plan slice 10).

Usage: platform-image-ram-bundle.py --out DIR --bundle DIR [--image NAME]

Reads the output directory of `make platform-image` (OUT) and writes into BUNDLE:

  Image                             the published kernel, copied by content
  imx95-19x19-frdm-pro-trusted.dtb  the published device tree, copied by content
  initramfs.cpio                    the image's rootfs archive as a newc cpio archive
  SHA256SUMS                        the three files above

Before it writes anything it checks OUT/SHA256SUMS: every file listed there must
match its hash, and the kernel, the device tree and the chosen rootfs archive must
be listed. The rootfs archive is picked as scripts/platform-image-repro-check.sh
picks it: the files matching *.rootfs*.tar[.gz|.bz2|.xz|.zst] must be formats of
one image (one name once the compression suffix is removed), and the plain .tar
comes first. With more than one image in OUT, --image NAME keeps the archives
whose name before ".rootfs" is NAME (<image>-<machine>).

The conversion reads the archive member by member and never writes a member to
disk, so it needs no root: each member keeps its type, permission bits, numeric
owner, link target and device numbers. Hard links share one inode number; the
first of them in the output order carries the data. Same inputs give the same
bytes: members are written sorted by path components (a directory before what
it holds), inode numbers count up from 1 in that order, and every mtime is 0.
Extended attributes have no place in newc: each member that carries one is named
on a NOTE line (docs/platform-image/board-boot.md). A member type newc cannot
hold, an absolute or ".." path, or a name given twice fails the run.

Exit codes: 0 bundle written, 1 a check failed (nothing is left in BUNDLE but
what it held before), 2 usage error.
"""

import argparse
import hashlib
import os
import stat
import sys
import tarfile
import tempfile

BOOT_FILES = ("Image", "imx95-19x19-frdm-pro-trusted.dtb")
INITRAMFS = "initramfs.cpio"
ARCHIVE_SUFFIXES = (".tar", ".tar.gz", ".tar.bz2", ".tar.xz", ".tar.zst")
COMPRESSION = {".gz": "r:gz", ".bz2": "r:bz2", ".xz": "r:xz"}
CHUNK = 1 << 20


class Fail(Exception):
    """A check failed; the message names what."""


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(CHUNK), b""):
            h.update(block)
    return h.hexdigest()


def read_sums(out):
    """Return {name: hash} from OUT/SHA256SUMS (sha256sum's text or binary form)."""
    path = os.path.join(out, "SHA256SUMS")
    try:
        with open(path, encoding="utf-8") as f:
            lines = f.read().splitlines()
    except OSError as e:
        raise Fail(f"SHA256SUMS: cannot be read in {out}: {e.strerror}") from e
    sums = {}
    for n, line in enumerate(lines, 1):
        if not line.strip():
            continue
        digest, sep, name = line.partition(" ")
        if not sep or len(digest) != 64 or not all(c in "0123456789abcdef" for c in digest):
            raise Fail(f"SHA256SUMS line {n}: not a sha256sum line")
        if name[:1] in (" ", "*"):
            name = name[1:]
        if not name or "/" in name or name in (".", ".."):
            raise Fail(f"SHA256SUMS line {n}: not a file name of the output directory")
        if name in sums:
            raise Fail(f"SHA256SUMS: {name} listed twice")
        sums[name] = digest
    if not sums:
        raise Fail("SHA256SUMS: lists no file")
    return sums


def check_sums(out, sums):
    for name in sorted(sums):
        path = os.path.join(out, name)
        if not os.path.isfile(path):
            raise Fail(f"{name}: listed in SHA256SUMS, missing in {out}")
        if sha256_file(path) != sums[name]:
            raise Fail(f"{name}: does not match SHA256SUMS")


def archive_stem(name):
    for suf in (".gz", ".bz2", ".xz", ".zst"):
        if name.endswith(suf):
            return name[: -len(suf)]
    return name


def pick_archive(out, image):
    found = []
    for name in sorted(os.listdir(out)):
        if ".rootfs" not in name or not any(name.endswith(s) for s in ARCHIVE_SUFFIXES):
            continue
        if image is not None and name.split(".rootfs", 1)[0] != image:
            continue
        found.append(name)
    stems = sorted({archive_stem(n) for n in found})
    if not stems:
        raise Fail(f"rootfs archive: none in {out}" + (f" for image {image}" if image else ""))
    if len(stems) > 1:
        raise Fail(f"rootfs archive: more than one image in {out} ({', '.join(stems)}); name one with --image")
    # the plain .tar first, then gz bz2 xz zst: the order of the repro check's patterns
    for suf in ARCHIVE_SUFFIXES:
        for name in found:
            if name == stems[0][: -len(".tar")] + suf:
                return name
    raise Fail(f"rootfs archive: no usable format of {stems[0]}")


def open_archive(path):
    for suf, mode in COMPRESSION.items():
        if path.endswith(suf):
            return tarfile.open(path, mode)
    if path.endswith(".zst"):
        raise Fail(f"rootfs archive: {os.path.basename(path)} is zstd, which the Python standard library "
                   "cannot read; the build publishes the plain .tar beside it")
    return tarfile.open(path, "r:")


def clean_name(raw):
    name = raw
    while name.startswith("./"):
        name = name[2:]
    name = name.rstrip("/")
    if name in ("", "."):
        return "."
    if raw.startswith("/"):
        raise Fail(f"member {raw}: absolute path")
    parts = name.split("/")
    if any(p in ("", ".", "..") for p in parts):
        raise Fail(f"member {raw}: path with an empty, '.' or '..' component")
    return name


def sort_key(name):
    return () if name == "." else tuple(p.encode("utf-8", "surrogateescape") for p in name.split("/"))


TYPE_BITS = (
    (lambda m: m.isreg(), stat.S_IFREG),
    (lambda m: m.isdir(), stat.S_IFDIR),
    (lambda m: m.issym(), stat.S_IFLNK),
    (lambda m: m.ischr(), stat.S_IFCHR),
    (lambda m: m.isblk(), stat.S_IFBLK),
    (lambda m: m.isfifo(), stat.S_IFIFO),
)


def type_bits(member, name):
    for test, bits in TYPE_BITS:
        if test(member):
            return bits
    kind = member.type.decode("ascii", "backslashreplace")
    raise Fail(f"member {name}: tar type '{kind}' has no newc form")


def plan_members(tar):
    """Return the output entries in order, each a dict, and the NOTE lines."""
    members = {}
    order = []
    notes = []
    for m in tar:
        name = clean_name(m.name)
        if name in members:
            raise Fail(f"member {name}: given twice in the archive")
        if m.islnk():
            target = clean_name(m.linkname)
            if target not in members or not members[target].isreg():
                raise Fail(f"member {name}: hard link to {target}, which is no earlier regular file")
        else:
            type_bits(m, name)
        xattrs = sorted(k[len("SCHILY.xattr."):] for k in m.pax_headers if k.startswith("SCHILY.xattr."))
        if xattrs:
            notes.append(f"NOTE member {name}: extended attributes not carried (newc has none): {' '.join(xattrs)}")
        members[name] = m
        order.append(name)
    # hard-link groups: the regular file and every link to it
    group = {}
    for name in order:
        m = members[name]
        root = clean_name(m.linkname) if m.islnk() else name
        while members[root].islnk():
            root = clean_name(members[root].linkname)
        group.setdefault(root, []).append(name)
    entries = []
    ino = 0
    inode_of = {}
    for name in sorted(order, key=sort_key):
        m = members[name]
        root = name
        while members[root].islnk():
            root = clean_name(members[root].linkname)
        src = members[root]
        links = group.get(root, [root])
        first = root not in inode_of
        if first:
            ino += 1
            inode_of[root] = ino
        mode = type_bits(src, root) | (src.mode & 0o7777)
        entry = {
            "name": name, "ino": inode_of[root], "mode": mode, "uid": src.uid, "gid": src.gid,
            "nlink": len(links) if stat.S_ISREG(mode) else (2 if stat.S_ISDIR(mode) else 1),
            "rmajor": 0, "rminor": 0, "member": None, "size": 0, "data": b"",
        }
        if src.ischr() or src.isblk():
            entry["rmajor"], entry["rminor"] = src.devmajor, src.devminor
        if src.issym():
            entry["data"] = src.linkname.encode("utf-8", "surrogateescape")
            entry["size"] = len(entry["data"])
        elif src.isreg() and first:
            entry["member"] = src
            entry["size"] = src.size
        entries.append(entry)
    return entries, notes


def header(e, name_bytes):
    fields = (e["ino"], e["mode"], e["uid"], e["gid"], e["nlink"], 0, e["size"],
              0, 0, e["rmajor"], e["rminor"], len(name_bytes) + 1, 0)
    for v in fields:
        if v < 0 or v > 0xFFFFFFFF:
            raise Fail(f"member {e['name']}: a value newc cannot hold ({v})")
    return b"070701" + b"".join(b"%08X" % v for v in fields)


def pad(f, n):
    if n % 4:
        f.write(b"\0" * (4 - n % 4))


def write_cpio(tar, entries, dest):
    with open(dest, "wb") as f:
        for e in entries + [{"name": "TRAILER!!!", "ino": 0, "mode": 0, "uid": 0, "gid": 0, "nlink": 1,
                             "size": 0, "rmajor": 0, "rminor": 0, "member": None, "data": b""}]:
            nb = e["name"].encode("utf-8", "surrogateescape")
            head = header(e, nb) + nb + b"\0"
            f.write(head)
            pad(f, len(head))
            if e["member"] is not None:
                src = tar.extractfile(e["member"])
                left = e["size"]
                while left:
                    block = src.read(min(CHUNK, left))
                    if not block:
                        raise Fail(f"member {e['name']}: archive ends inside its data")
                    f.write(block)
                    left -= len(block)
            else:
                f.write(e["data"])
            pad(f, e["size"])
        total = f.tell()
        pad(f, total)


def copy_file(out, name, dest, want):
    """Copy OUT/name to dest and hash the bytes copied: they must be the ones SHA256SUMS lists.

    A file that changed after check_sums() fails here, so the bundle carries
    only what was checked.
    """
    h = hashlib.sha256()
    with open(os.path.join(out, name), "rb") as a, open(dest, "wb") as b:
        for block in iter(lambda: a.read(CHUNK), b""):
            h.update(block)
            b.write(block)
    if h.hexdigest() != want:
        raise Fail(f"{name}: changed after the SHA256SUMS check")


def build(out, bundle, image):
    sums = read_sums(out)
    archive = pick_archive(out, image)
    for name in BOOT_FILES + (archive,):
        if name not in sums:
            raise Fail(f"{name}: missing from SHA256SUMS in {out}")
    check_sums(out, sums)
    print(f"OK    SHA256SUMS of {out}: {len(sums)} files match")
    print(f"OK    rootfs archive {archive}")
    os.makedirs(bundle, exist_ok=True)
    work = tempfile.mkdtemp(prefix=".ram-bundle.", dir=bundle)
    try:
        for name in BOOT_FILES:
            copy_file(out, name, os.path.join(work, name), sums[name])
        # the archive is converted from a private copy hashed as it was made,
        # so the initramfs holds the bytes SHA256SUMS lists
        copy = os.path.join(work, archive)
        copy_file(out, archive, copy, sums[archive])
        with open_archive(copy) as tar:
            entries, notes = plan_members(tar)
            write_cpio(tar, entries, os.path.join(work, INITRAMFS))
        os.unlink(copy)
        for line in notes:
            print(line)
        names = sorted(BOOT_FILES + (INITRAMFS,))
        with open(os.path.join(work, "SHA256SUMS"), "w", encoding="utf-8") as f:
            for name in names:
                f.write(f"{sha256_file(os.path.join(work, name))}  {name}\n")
        for name in names + ["SHA256SUMS"]:
            os.replace(os.path.join(work, name), os.path.join(bundle, name))
    finally:
        for name in os.listdir(work):
            os.unlink(os.path.join(work, name))
        os.rmdir(work)
    print(f"OK    {INITRAMFS}: {len(entries)} members")
    print(f"PASS  RAM boot bundle written to {bundle}")


def main(argv):
    p = argparse.ArgumentParser(description="A RAM boot bundle from a platform-image output directory.")
    p.add_argument("--out", required=True, help="output directory of make platform-image")
    p.add_argument("--bundle", required=True, help="directory the bundle is written to")
    p.add_argument("--image", help="image name, when OUT holds more than one rootfs archive")
    try:
        a = p.parse_args(argv)
    except SystemExit as e:
        return 2 if e.code else 0
    if not os.path.isdir(a.out):
        print(f"usage: --out {a.out}: not a directory", file=sys.stderr)
        return 2
    if os.path.realpath(a.out) == os.path.realpath(a.bundle):
        print("usage: --bundle must not be the output directory", file=sys.stderr)
        return 2
    try:
        build(a.out, a.bundle, a.image)
    except Fail as e:
        print(f"FAIL  {e}")
        return 1
    except (OSError, tarfile.TarError, EOFError) as e:
        print(f"FAIL  {e}")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

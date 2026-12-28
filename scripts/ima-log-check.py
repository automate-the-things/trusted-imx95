#!/usr/bin/env python3
"""Offline checker of an IMA measurement list against a built root file system.

A board-validation aid (issue #284, the IMA note's board validation item 4),
not a verifier service: production attestation of the image is
go-trusted-platform's.

  ima-log-check.py manifest ROOTFS_DIR
      Print `sha256:<hex> <path>` for every regular file under ROOTFS_DIR,
      the path absolute from the root file system, sorted bytewise. Symlinks
      are neither listed nor followed; special files are skipped.

  ima-log-check.py check --log FILE [--format ascii|binary] [--bank ALGO]
                         [--manifest FILE] [--require PATH ...]
                         [--expect-bypass] [--pcr10 HEX] [--strict]
      Parse the list (the ima-ng and ima-sig templates, PCR 10), recompute
      every template digest from its template data, replay the list and
      compare the file hashes with the manifest.

The list layout: each entry is the PCR index (u32), the template digest, the
template name (u32 length, then the name) and the template data (u32 length,
then the data). The data is a run of fields, each a u32 length then the
bytes: ima-ng is d-ng|n-ng, ima-sig is d-ng|n-ng|sig. d-ng is `<algo>:` NUL
then the file digest, n-ng is the path then NUL, sig is the file's IMA
signature, else its portable EVM signature, else empty. The kernel writes a space in a path as `_`,
so a manifest path is compared in that form. The template digest is the bank's hash of the template data. Integers
are little-endian, as on the board. The legacy binary file carries SHA-1
template digests; newer kernels add per-bank files (`..._sha256`), so the
binary digest length is given with --bank (default sha1); the ASCII form
states it by its hex length.

Output: one `fail:` or `note:` line per finding, then a summary line.
Exit 0 every check passed, 1 a check failed, 2 usage or unreadable input.
"""

import argparse
import hashlib
import os
import stat
import struct
import sys

PROG = "ima-log-check"
# Accepted templates and their fields, in order.
TEMPLATES = {"ima-ng": ("d-ng", "n-ng"), "ima-sig": ("d-ng", "n-ng", "sig")}
PCR = 10
BOOT_AGGREGATE = "boot_aggregate"
# Hash algorithms a d-ng field may name, with their digest sizes.
DIGEST_SIZES = {"md5": 16, "sha1": 20, "sha224": 28, "sha256": 32,
                "sha384": 48, "sha512": 64}
# Template digest banks, by digest length (the ASCII form's hex length).
BANKS = {20: "sha1", 32: "sha256", 48: "sha384", 64: "sha512"}
NAME_MAX = 255        # a template name longer than this is not a record
DATA_MAX = 1 << 20    # nor is template data longer than this


class UsageError(Exception):
    """Bad arguments or unreadable input: exit 2."""


class ParseError(Exception):
    """A malformed entry: a check failure naming the entry."""

    def __init__(self, index, why):
        super().__init__(f"entry {index}: {why}")


class Entry:
    def __init__(self, index, pcr, digest, algo, file_digest, path, data):
        self.index = index
        self.pcr = pcr
        self.digest = digest
        self.algo = algo
        self.file_digest = file_digest
        self.path = path
        self.data = data


def out(line):
    sys.stdout.buffer.write(line.encode("utf-8", "surrogateescape") + b"\n")


def fsdecode(b):
    return b.decode("utf-8", "surrogateescape")


# --- manifest ---------------------------------------------------------------

def file_sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 16), b""):
            h.update(chunk)
    return h.hexdigest()


def manifest(rootfs):
    top = os.fsencode(rootfs)
    if not os.path.isdir(top):
        raise UsageError(f"{rootfs}: not a directory")
    rows = []

    def walk_error(err):
        raise UsageError(f"{err.filename!r}: {err.strerror}")

    for d, dirs, files in os.walk(top, onerror=walk_error):
        dirs.sort()
        for name in files:
            p = os.path.join(d, name)
            st = os.lstat(p)
            if not stat.S_ISREG(st.st_mode):
                continue  # symlinks and special files
            rel = b"/" + os.path.relpath(p, top)
            if b"\n" in rel:
                raise UsageError(f"{fsdecode(rel)!r}: a path with a newline cannot be listed")
            try:
                digest = file_sha256(p)
            except OSError as err:
                raise UsageError(f"{fsdecode(rel)}: {err.strerror}") from err
            rows.append((rel, digest))
    rows.sort()
    for rel, digest in rows:
        out(f"sha256:{digest} {fsdecode(rel)}")
    return 0


def read_manifest(path):
    try:
        with open(path, "rb") as fh:
            lines = fh.read().split(b"\n")
    except OSError as err:
        raise UsageError(f"{path}: {err.strerror}") from err
    files = {}
    for n, raw in enumerate(lines, 1):
        if not raw:
            continue
        line = fsdecode(raw)
        head, sep, name = line.partition(" ")
        algo, _, hexd = head.partition(":")
        if not sep or algo != "sha256" or not name.startswith("/") or not is_hex(hexd, 32):
            raise UsageError(f"{path}:{n}: not a manifest line (sha256:<hex> <path>)")
        files[name] = hexd
    return files


# --- the list ---------------------------------------------------------------

def is_hex(s, size):
    return len(s) == 2 * size and all(c in "0123456789abcdef" for c in s)


def kernel_path(path):
    """A path as the kernel writes it in n-ng: every space becomes `_`."""
    return path.replace(" ", "_")


def template_data(algo, file_digest, path_bytes, sig=None):
    """The template data of an ima-ng entry, or of ima-sig when sig is given."""
    fields = [algo.encode() + b":\0" + file_digest, path_bytes + b"\0"]
    if sig is not None:
        fields.append(sig)
    return b"".join(struct.pack("<I", len(x)) + x for x in fields)


def parse_template_data(index, data, names):
    """Split template data with the fields `names` into (algo, file digest, path)."""
    fields = []
    off = 0
    for name in names:
        if len(data) - off < 4:
            raise ParseError(index, f"short record: no {name} length")
        (size,) = struct.unpack_from("<I", data, off)
        off += 4
        if len(data) - off < size:
            raise ParseError(index, f"short record: {name} needs {size} bytes")
        fields.append(data[off:off + size])
        off += size
    if off != len(data):
        raise ParseError(index, f"overlong record: {len(data) - off} bytes after {names[-1]}")
    d, n = fields[:2]
    algo_b, sep, digest = d.partition(b":\0")
    algo = algo_b.decode("ascii", "replace")
    if not sep or algo not in DIGEST_SIZES:
        raise ParseError(index, f"d-ng field has no known '<algo>:' prefix ({algo!r})")
    if len(digest) != DIGEST_SIZES[algo]:
        raise ParseError(index, f"{algo} file digest is {len(digest)} bytes")
    if not n.endswith(b"\0") or b"\0" in n[:-1]:
        raise ParseError(index, "n-ng field is not one NUL-terminated path")
    return algo, digest, fsdecode(n[:-1])


def parse_binary(blob, bank):
    size = hashlib.new(bank).digest_size
    entries = []
    off = 0
    index = 0
    while off < len(blob):
        index += 1
        if len(blob) - off < 4 + size + 4:
            raise ParseError(index, "short record: truncated header")
        (pcr,) = struct.unpack_from("<I", blob, off)
        off += 4
        digest = blob[off:off + size]
        off += size
        (nlen,) = struct.unpack_from("<I", blob, off)
        off += 4
        if nlen > NAME_MAX or len(blob) - off < nlen:
            raise ParseError(index, f"short record: template name of {nlen} bytes")
        name = blob[off:off + nlen].decode("ascii", "replace")
        off += nlen
        if pcr != PCR:
            raise ParseError(index, f"PCR {pcr}, not {PCR}")
        if name not in TEMPLATES:
            raise ParseError(index, f"template {name!r}, only {' and '.join(TEMPLATES)} are accepted")
        if len(blob) - off < 4:
            raise ParseError(index, "short record: no template data length")
        (dlen,) = struct.unpack_from("<I", blob, off)
        off += 4
        if dlen > DATA_MAX or len(blob) - off < dlen:
            raise ParseError(index, f"short record: template data needs {dlen} bytes")
        data = blob[off:off + dlen]
        off += dlen
        algo, fdigest, path = parse_template_data(index, data, TEMPLATES[name])
        entries.append(Entry(index, pcr, digest, algo, fdigest, path, data))
    return entries


def parse_ascii(blob, bank):
    entries = []
    size = hashlib.new(bank).digest_size if bank else None
    lines = blob.split(b"\n")
    if lines and lines[-1] == b"":
        lines.pop()
    for index, raw in enumerate(lines, 1):
        parts = fsdecode(raw).split(" ", 4)
        if len(parts) != 5 or not parts[4]:
            raise ParseError(index, "short record: want 'PCR template-hash template-name file-hash path'")
        pcr_s, thash, name, fhash, path = parts
        if not pcr_s.isdigit() or int(pcr_s) != PCR:
            raise ParseError(index, f"PCR {pcr_s!r}, not {PCR}")
        if size is None:
            size = len(thash) // 2
            if size not in BANKS:
                raise ParseError(index, f"template hash of {len(thash)} hex digits is no known bank")
        if not is_hex(thash, size):
            raise ParseError(index, "bad hex in the template hash")
        if name not in TEMPLATES:
            raise ParseError(index, f"template {name!r}, only {' and '.join(TEMPLATES)} are accepted")
        algo, sep, fhex = fhash.partition(":")
        if not sep or algo not in DIGEST_SIZES:
            raise ParseError(index, f"file hash {fhash!r} has no known '<algo>:' prefix")
        if not is_hex(fhex, DIGEST_SIZES[algo]):
            raise ParseError(index, "bad hex in the file hash")
        fdigest = bytes.fromhex(fhex)
        sig = None
        if name == "ima-sig":
            # The kernel writes a space before every field, the empty sig
            # too, and no path holds a space (it writes `_`): the sig is
            # what follows the last space.
            path, sep, sighex = path.rpartition(" ")
            if not sep or not path:
                raise ParseError(index, "short record: ima-sig has no sig field")
            if len(sighex) % 2 or not is_hex(sighex, len(sighex) // 2):
                raise ParseError(index, "bad hex in the sig field")
            sig = bytes.fromhex(sighex)
        data = template_data(algo, fdigest, os.fsencode(path), sig)
        entries.append(Entry(index, PCR, bytes.fromhex(thash), algo, fdigest, path, data))
    return entries, (BANKS[size] if size else bank)


# --- check ------------------------------------------------------------------

class Findings:
    def __init__(self):
        self.failed = 0

    def fail(self, msg):
        self.failed += 1
        out(f"fail: {msg}")

    @staticmethod
    def note(msg):
        out(f"note: {msg}")


def check(args):
    try:
        with open(args.log, "rb") as fh:
            blob = fh.read()
    except OSError as err:
        raise UsageError(f"{args.log}: {err.strerror}") from err
    if not blob:
        # Before anything that needs the bank: an empty ASCII list has no
        # template hash to infer it from.
        raise UsageError(f"{args.log}: the list is empty")
    files = read_manifest(args.manifest) if args.manifest else None
    if args.require and files is None:
        raise UsageError("--require needs --manifest")
    fmt = args.format
    if fmt is None:
        fmt = "ascii" if blob[:1].isdigit() else "binary"
    pcr10 = None
    if args.pcr10 is not None:
        pcr10 = args.pcr10.lower()
        if len(pcr10) // 2 not in BANKS or not is_hex(pcr10, len(pcr10) // 2):
            raise UsageError(f"--pcr10 {args.pcr10!r} is not a hex digest")

    f = Findings()
    bank = args.bank
    entries = []
    try:
        if fmt == "binary":
            bank = bank or "sha1"
            entries = parse_binary(blob, bank)
        else:
            entries, bank = parse_ascii(blob, bank)
    except ParseError as err:
        f.fail(f"parse: {err}")
        out(f"{PROG}: FAIL (the list does not parse; nothing else checked)")
        return 1
    size = hashlib.new(bank).digest_size
    f.note(f"{fmt} list, {len(entries)} entries, template digests in the {bank} bank")
    if not entries:
        f.fail("the list has no entry")

    # Template digests, and the replay.
    pcr = bytes(size)
    for e in entries:
        if e.digest == bytes(size):
            f.fail(f"entry {e.index}: violation (zero template digest) for {e.path}")
            pcr = hashlib.new(bank, pcr + b"\xff" * size).digest()
            continue
        want = hashlib.new(bank, e.data).digest()
        if e.digest != want:
            f.fail(f"entry {e.index}: template digest {e.digest.hex()} is not the {bank} "
                   f"of its template data ({want.hex()}) for {e.path}")
        pcr = hashlib.new(bank, pcr + e.digest).digest()
    replay = pcr.hex()
    f.note(f"replay of PCR 10 ({bank}): {replay}")

    # boot_aggregate and PCR 10.
    first = entries[0] if entries else None
    if first is None or first.path != BOOT_AGGREGATE:
        f.fail("entry 1 is not boot_aggregate")
    elif args.expect_bypass and any(first.file_digest):
        f.fail("entry 1: boot_aggregate is not zeros, but TPM-bypass is expected")
    elif not any(first.file_digest):
        f.note("entry 1: boot_aggregate is zeros (IMA in TPM-bypass)")
    if pcr10 is not None:
        if len(pcr10) != 2 * size:
            raise UsageError(f"--pcr10 has {len(pcr10) // 2} bytes, the {bank} bank has {size}")
        if args.expect_bypass:
            if pcr10 != "00" * size:
                f.fail(f"PCR 10 is {pcr10}, not zeros: something else extended PCR 10")
            else:
                f.note("PCR 10 is zeros, as in TPM-bypass (the replay is not compared)")
        elif pcr10 != replay:
            f.fail(f"the replay {replay} is not PCR 10 {pcr10}")
        else:
            f.note("the replay equals PCR 10")

    # File hashes against the manifest.
    if files is not None:
        # The kernel writes a space in a path as `_`: compare in that form.
        # Two manifest paths with the same form are ambiguous (None).
        kfiles = {}
        for path, hexd in files.items():
            k = kernel_path(path)
            kfiles[k] = None if k in kfiles else hexd
        seen = {}
        for e in entries[1:] if first is not None and first.path == BOOT_AGGREGATE else entries:
            if e.algo != "sha256":
                f.fail(f"entry {e.index}: {e.path}: file hash is {e.algo}, not sha256")
                continue
            got = e.file_digest.hex()
            k = kernel_path(e.path)
            seen.setdefault(k, []).append(got)
            if k not in kfiles:
                msg = f"entry {e.index}: unknown {e.path} (not in the manifest)"
                f.fail(msg) if args.strict else f.note(msg)
            elif kfiles[k] is None:
                f.fail(f"entry {e.index}: {e.path}: more than one manifest path reads so "
                       "(a space is written as _)")
            elif kfiles[k] != got:
                f.fail(f"entry {e.index}: {e.path}: sha256 {got}, the manifest has {kfiles[k]}")
        for path in args.require:
            k = kernel_path(path)
            if path not in files:
                f.fail(f"required {path} is not in the manifest")
            elif k not in seen:
                f.fail(f"required {path} is not in the list")
            elif files[path] not in seen[k]:
                f.fail(f"required {path} is in the list without the manifest's sha256")
            else:
                f.note(f"required {path}: sha256 matches the manifest")

    if f.failed:
        out(f"{PROG}: FAIL ({f.failed} failed, {len(entries)} entries, replay {replay})")
        return 1
    out(f"{PROG}: OK ({len(entries)} entries, replay {replay})")
    return 0


class Parser(argparse.ArgumentParser):
    def error(self, message):
        raise UsageError(message)


def main(argv):
    p = Parser(prog="ima-log-check.py", description=__doc__.split("\n\n")[0])
    sub = p.add_subparsers(dest="cmd")
    m = sub.add_parser("manifest")
    m.add_argument("rootfs")
    c = sub.add_parser("check")
    c.add_argument("--log", required=True)
    c.add_argument("--format", choices=("ascii", "binary"))
    c.add_argument("--bank", choices=sorted(set(BANKS.values())))
    c.add_argument("--manifest")
    c.add_argument("--require", action="append", default=[])
    c.add_argument("--expect-bypass", action="store_true")
    c.add_argument("--pcr10")
    c.add_argument("--strict", action="store_true")
    for sp in (m, c):
        sp.error = p.error
    try:
        args = p.parse_args(argv)
        if args.cmd == "manifest":
            return manifest(args.rootfs)
        if args.cmd == "check":
            return check(args)
        raise UsageError("a subcommand is required: manifest or check")
    except UsageError as err:
        print(f"usage: ima-log-check.py manifest ROOTFS_DIR | check --log FILE ...\n"
              f"{PROG}: {err}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

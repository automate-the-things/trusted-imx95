#!/usr/bin/env python3
"""Check offline that a built xkmsd is what its manifest.txt says.

Reads a build directory written by scripts/xkms/xkmsd-build.sh
(build/xkms/<commit>/{xkmsd,xkmsctl,manifest.txt}, host/xkmsctl when built)
and ties the manifest to the bytes: the SHA-256s, the ELF header (64-bit,
little-endian, AArch64, ET_EXEC), no PT_INTERP or PT_DYNAMIC program header,
and the Go build information inside each binary (toolchain, -tags, -ldflags
when recorded, the -X commit and version stamp, CGO_ENABLED, GOOS, GOARCH,
GOARM64, -trimpath, no vcs.* key). Writes nothing, runs nothing, fetches
nothing. docs/xkms-board/build-check.md says what it proves and what not.

Formats it relies on (cited, not copied):
- ELF64: /usr/include/elf.h, Elf64_Ehdr (e_ident[EI_CLASS] at 4,
  e_ident[EI_DATA] at 5, e_type at 16, e_machine at 18, e_phoff at 32,
  e_shoff at 40, e_phentsize at 54, e_phnum at 56, e_shentsize at 58,
  e_shnum at 60, e_shstrndx at 62), Elf64_Phdr (p_type at 0, p_flags at 4,
  p_offset at 8, p_vaddr at 16, p_filesz at 32) and Elf64_Shdr (sh_name at 0,
  sh_addr at 16, sh_offset at 24, sh_size at 32).
- Go build information, go1.27.4 (commit 7b2881024c95a11ddb86663a616340aa3a88b67f):
  src/debug/buildinfo/buildinfo.go lines 58-63 (buildInfoMagic,
  buildInfoAlign, buildInfoHeaderSize), 115-271 (readRawBuildInfo: header
  flags byte at 15, the inline varint-prefixed strings since Go 1.18, the
  16-byte framing of the module string), 284-318 (decodeString), 339-412
  (searchMagic: 16-byte aligned magic) and 455-462 (elfExe.DataStart: the
  .go.buildinfo section); src/runtime/debug/mod.go lines 98-105 (quoteKey,
  quoteValue), 108-151 (BuildInfo.String) and 159-297 (ParseBuildInfo);
  src/cmd/go/internal/load/pkg.go lines 2470-2481 (-ldflags is not recorded
  under -trimpath, go.dev/issue/52372) and 2493-2496 (-tags joined by commas,
  -trimpath=true).
"""

import argparse
import hashlib
import os
import re
import shlex
import struct
import sys

PROG = "xkmsd-build-check"

# /usr/include/elf.h
EI_CLASS, EI_DATA = 4, 5
ELFCLASS64, ELFDATA2LSB = 2, 1
ET_EXEC = 2
EM_AARCH64 = 183
PT_LOAD, PT_DYNAMIC, PT_INTERP = 1, 2, 3
PF_W = 0x2

# src/debug/buildinfo/buildinfo.go, go1.27.4
BUILDINFO_MAGIC = b"\xff Go buildinf:"
BUILDINFO_ALIGN = 16
BUILDINFO_HEADER = 32
FLAGS_OFFSET = 15
FLAGS_VERSION_INL = 0x2

REQUIRED_KEYS = ("go-xkms-commit", "version", "go-pinned", "go-version", "env", "flags", "sha256")


class Unusable(Exception):
    """An input the checker cannot judge: exit 2."""


# --- Go string quoting (src/runtime/debug/mod.go quoteKey/quoteValue,
# undone with the rules of strconv.Unquote) ---

_SIMPLE_ESC = {"a": 7, "b": 8, "f": 12, "n": 10, "r": 13, "t": 9, "v": 11, "\\": 92, '"': 34, "'": 39}


def go_quoted_prefix(s):
    """Return (raw, value) for the Go quoted string at the start of s."""
    if not s:
        raise ValueError("empty")
    q = s[0]
    if q == "`":
        end = s.find("`", 1)
        if end < 0:
            raise ValueError("unterminated raw string")
        return s[: end + 1], s[1:end]
    if q != '"':
        raise ValueError("not quoted")
    out = bytearray()
    i = 1
    while i < len(s):
        c = s[i]
        if c == '"':
            return s[: i + 1], out.decode("utf-8", errors="replace")
        if c == "\n":
            break
        if c != "\\":
            out += c.encode("utf-8")
            i += 1
            continue
        i += 1
        if i >= len(s):
            break
        e = s[i]
        if e in _SIMPLE_ESC:
            out.append(_SIMPLE_ESC[e])
            i += 1
        elif e == "x":
            out.append(int(s[i + 1 : i + 3], 16))
            i += 3
        elif e in "01234567":
            out.append(int(s[i : i + 3], 8))
            i += 3
        elif e in "uU":
            n = 4 if e == "u" else 8
            out += chr(int(s[i + 1 : i + 1 + n], 16)).encode("utf-8")
            i += 1 + n
        else:
            raise ValueError("bad escape")
    raise ValueError("unterminated string")


def go_unquote(s):
    raw, value = go_quoted_prefix(s)
    if raw != s:
        raise ValueError("trailing text after quoted string")
    return value


def parse_modinfo(mod):
    """ParseBuildInfo's line rules: path, mod, dep, => and build lines."""
    info = {"path": "", "mod": "", "deps": 0, "settings": []}
    data = mod
    while data:
        line, sep, data = data.partition("\n")
        if not sep:
            break
        if line.startswith("path\t"):
            info["path"] = line[5:]
        elif line.startswith("mod\t"):
            info["mod"] = " ".join(line[4:].split("\t")).strip()
        elif line.startswith("dep\t"):
            info["deps"] += 1
        elif line.startswith("build\t"):
            kv = line[6:]
            try:
                if kv[:1] in ("`", '"'):
                    raw, key = go_quoted_prefix(kv)
                    if kv[len(raw) : len(raw) + 1] != "=":
                        raise ValueError("no = after quoted key")
                    raw_value = kv[len(raw) + 1 :]
                else:
                    key, eq, raw_value = kv.partition("=")
                    if not eq or not key:
                        raise ValueError("no key or =")
                value = go_unquote(raw_value) if raw_value[:1] in ("`", '"') else raw_value
            except (ValueError, IndexError) as exc:
                raise Unusable("unsupported build line %r (%s)" % (line, exc)) from None
            info["settings"].append((key, value))
    return info


# --- ELF64 and the build-information blob ---


class Elf:
    def __init__(self, path):
        self.path = path
        with open(path, "rb") as f:
            self.data = f.read()
        d = self.data
        if d[:4] != b"\x7fELF":
            raise Unusable("%s is not an ELF file" % path)
        self.ei_class = d[EI_CLASS]
        self.ei_data = d[EI_DATA]
        self.ok64le = self.ei_class == ELFCLASS64 and self.ei_data == ELFDATA2LSB and len(d) >= 64
        self.e_type = self.e_machine = None
        self.phdrs = []
        self.sections = {}
        if self.ok64le:
            self._parse()

    def _parse(self):
        d = self.data
        self.e_type, self.e_machine = struct.unpack_from("<HH", d, 16)
        e_phoff, e_shoff = struct.unpack_from("<QQ", d, 32)
        e_phentsize, e_phnum, e_shentsize, e_shnum, e_shstrndx = struct.unpack_from("<HHHHH", d, 54)
        for i in range(e_phnum):
            off = e_phoff + i * e_phentsize
            if off + 56 > len(d):
                raise Unusable("%s: program header %d past end of file" % (self.path, i))
            p_type, p_flags, p_offset, p_vaddr = struct.unpack_from("<IIQQ", d, off)
            (p_filesz,) = struct.unpack_from("<Q", d, off + 32)
            self.phdrs.append((p_type, p_flags, p_offset, p_vaddr, p_filesz))
        if e_shoff == 0 or e_shnum == 0 or e_shstrndx >= e_shnum:
            return
        shdrs = []
        for i in range(e_shnum):
            off = e_shoff + i * e_shentsize
            if off + 64 > len(d):
                raise Unusable("%s: section header %d past end of file" % (self.path, i))
            (sh_name,) = struct.unpack_from("<I", d, off)
            sh_addr, sh_offset, sh_size = struct.unpack_from("<QQQ", d, off + 16)
            shdrs.append((sh_name, sh_addr, sh_offset, sh_size))
        str_off, str_size = shdrs[e_shstrndx][2], shdrs[e_shstrndx][3]
        strtab = d[str_off : str_off + str_size]
        for sh_name, sh_addr, sh_offset, sh_size in shdrs:
            end = strtab.find(b"\0", sh_name)
            name = strtab[sh_name : end if end >= 0 else len(strtab)].decode("ascii", "replace")
            self.sections.setdefault(name, (sh_addr, sh_offset, sh_size))

    def has(self, p_type):
        return any(p[0] == p_type for p in self.phdrs)

    def buildinfo_region(self):
        """(where, vaddr, file offset, size): the .go.buildinfo section (elfExe.DataStart
        in go1.27.4), else the first writable PT_LOAD segment (earlier releases)."""
        if ".go.buildinfo" in self.sections:
            addr, off, size = self.sections[".go.buildinfo"]
            return ".go.buildinfo section", addr, off, size
        for p_type, p_flags, p_offset, p_vaddr, p_filesz in self.phdrs:
            if p_type == PT_LOAD and p_flags & PF_W:
                return "first writable PT_LOAD", p_vaddr, p_offset, p_filesz
        return None

    def buildinfo(self):
        """(go version, module string, where found), as readRawBuildInfo decodes them."""
        region = self.buildinfo_region()
        if region is None:
            raise Unusable("%s: no build information (no .go.buildinfo section, no writable segment)" % self.path)
        where, addr, off, size = region
        blob = self.data[off : off + size]
        # searchMagic: the first instance whose address is 16-byte aligned.
        pos = blob.find(BUILDINFO_MAGIC)
        while pos >= 0 and (addr + pos) % BUILDINFO_ALIGN:
            pos = blob.find(BUILDINFO_MAGIC, pos + 1)
        if pos < 0 or len(blob) - pos < BUILDINFO_HEADER:
            raise Unusable("%s: no build information in the %s" % (self.path, where))
        if not blob[pos + FLAGS_OFFSET] & FLAGS_VERSION_INL:
            raise Unusable("%s: unsupported build information format (pre-Go 1.18 pointer form)" % self.path)
        cur = pos + BUILDINFO_HEADER
        strings = []
        for _ in range(2):
            length, shift, n = 0, 0, 0
            while True:
                if cur + n >= len(blob) or n >= 10:
                    raise Unusable("%s: unsupported build information (bad varint)" % self.path)
                b = blob[cur + n]
                length |= (b & 0x7F) << shift
                shift += 7
                n += 1
                if not b & 0x80:
                    break
            cur += n
            if cur + length > len(blob):
                raise Unusable("%s: unsupported build information (string past the %s)" % (self.path, where))
            strings.append(blob[cur : cur + length].decode("utf-8", "replace"))
            cur += length
        vers, mod = strings
        if not vers:
            raise Unusable("%s: unsupported build information (empty Go version)" % self.path)
        # The module string is framed by 16 bytes either side (readRawBuildInfo).
        if len(mod) >= 33 and mod[-17] == "\n":
            mod = mod[16:-16]
        else:
            raise Unusable("%s: unsupported build information (no module information)" % self.path)
        return vers, mod, where


# --- manifest and build script ---


def read_manifest(path):
    keys, shas = {}, {}
    with open(path, encoding="utf-8", errors="replace") as f:
        for line in f:
            line = line.rstrip("\n")
            key, sep, value = line.partition(": ")
            if not sep:
                continue
            if key == "sha256":
                parts = value.split()
                if len(parts) == 2:
                    shas[parts[1]] = parts[0]
            keys.setdefault(key, value)
    for k in REQUIRED_KEYS:
        if k not in keys:
            raise Unusable("%s: missing manifest key %s" % (path, k))
    if not re.fullmatch(r"[0-9a-f]{40}", keys["go-xkms-commit"]):
        raise Unusable("%s: go-xkms-commit is not 40 hex digits: %r" % (path, keys["go-xkms-commit"]))
    return keys, shas


def flag_values(flags):
    """-tags and -ldflags of the manifest's flags: line (shell-quoted)."""
    try:
        words = shlex.split(flags)
    except ValueError as exc:
        raise Unusable("manifest flags: line does not parse (%s)" % exc) from None
    out = {}
    for i, w in enumerate(words):
        for name in ("-tags", "-ldflags"):
            if w == name and i + 1 < len(words):
                out[name] = words[i + 1]
            elif w.startswith(name + "="):
                out[name] = w[len(name) + 1 :]
    return out


def script_defaults(path):
    """GOARM64 and the default tag list of the build script, read as text."""
    try:
        with open(path, encoding="utf-8") as f:
            text = f.read()
    except OSError as exc:
        raise Unusable("cannot read build script %s: %s" % (path, exc.strerror)) from None
    goarm = re.search(r"\bGOARM64=([^\s\"']+)", text)
    tags = re.search(r"tags=\$\{XKMSD_TAGS:-([^}]*)\}", text)
    return (goarm.group(1) if goarm else None), (tags.group(1).split() if tags else None)


def stamp_of(ldflags):
    """The -X name=value pairs of an -ldflags string."""
    try:
        words = shlex.split(ldflags)
    except ValueError:
        words = ldflags.split()
    out = {}
    for i, w in enumerate(words):
        val = None
        if w in ("-X", "--X") and i + 1 < len(words):
            val = words[i + 1]
        elif w.startswith(("-X=", "--X=")):
            val = w.split("=", 1)[1]
        if val and "=" in val:
            k, v = val.split("=", 1)
            out[k] = v
    return out


# --- checks ---


class Report:
    def __init__(self):
        self.lines = []
        self.counts = {"OK": 0, "FAIL": 0, "INFO": 0}

    def add(self, status, check, binary, got, want):
        self.counts[status] += 1
        self.lines.append("%s %s %s got=%s want=%s" % (status, check, binary, got, want))

    def cmp(self, check, binary, got, want):
        self.add("OK" if got == want else "FAIL", check, binary, got, want)


def sha256_of(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def check_binary(rep, name, elf, info, exp):
    rep.cmp("sha256", name, sha256_of(elf.path), exp["shas"].get(name, "(no sha256 line)"))
    got_elf = "class=%d data=%d machine=%s type=%s" % (elf.ei_class, elf.ei_data, elf.e_machine, elf.e_type)
    want_elf = "class=%d data=%d machine=%d type=%d" % (ELFCLASS64, ELFDATA2LSB, EM_AARCH64, ET_EXEC)
    rep.cmp("elf", name, got_elf, want_elf)
    if not elf.ok64le:
        for check in ("static", "buildinfo"):
            rep.add("FAIL", check, name, "unreadable(not-ELF64-LSB)", "ELF64-LSB")
        return
    found = [n for n, t in (("PT_INTERP", PT_INTERP), ("PT_DYNAMIC", PT_DYNAMIC)) if elf.has(t)]
    rep.cmp("static", name, ",".join(found) or "none", "none")

    vers, settings, where = info["vers"], info["settings"], info["where"]
    s = dict(settings)
    rep.cmp("buildinfo-go", name, vers, exp["go-pinned"])

    got_tags = s["-tags"].split(",") if "-tags" in s else []
    rep.cmp("buildinfo-tags", name, ",".join(got_tags) or "(absent)", ",".join(exp["tags"]))

    if "-ldflags" in s:
        rep.cmp("buildinfo-ldflags", name, repr(s["-ldflags"]), repr(exp["ldflags"]))
        stamp = stamp_of(s["-ldflags"])
        got = "ldflags:GitCommit=%s,Version=%s" % (stamp.get("main.GitCommit", "(absent)"), stamp.get("main.Version", "(absent)"))
    elif s.get("-trimpath") == "true":
        rep.add("INFO", "buildinfo-ldflags", name, "(not-recorded-under-trimpath)", repr(exp["ldflags"]))
        # The -X values are string data in the binary: look for their bytes.
        c = exp["commit"] if exp["commit"].encode() in elf.data else "(absent)"
        v = exp["version"] if exp["version"].encode() in elf.data else "(absent)"
        got = "bytes:GitCommit=%s,Version=%s" % (c, v)
    else:
        rep.add("FAIL", "buildinfo-ldflags", name, "(absent-without-trimpath)", repr(exp["ldflags"]))
        got = "(no-ldflags-setting)"
    want_stamp = "GitCommit=%s,Version=%s" % (exp["commit"], exp["version"])
    manifest_stamp = stamp_of(exp["ldflags"])
    manifest_ok = manifest_stamp.get("main.GitCommit") == exp["commit"] and manifest_stamp.get("main.Version") == exp["version"]
    ok = got.split(":", 1)[-1] == want_stamp and manifest_ok
    rep.add("OK" if ok else "FAIL", "buildinfo-stamp", name,
            got if manifest_ok else got + ";manifest-ldflags-lacks-stamp", want_stamp)

    env_keys = ("CGO_ENABLED", "GOOS", "GOARCH", "GOARM64", "-trimpath")
    want_env = {"CGO_ENABLED": "0", "GOOS": "linux", "GOARCH": "arm64", "GOARM64": exp["goarm64"], "-trimpath": "true"}
    rep.cmp("buildinfo-env", name,
            " ".join("%s=%s" % (k, s.get(k, "(absent)")) for k in env_keys),
            " ".join("%s=%s" % (k, want_env[k]) for k in env_keys))

    vcs = [k for k, _ in settings if k == "vcs" or k.startswith("vcs.")]
    rep.cmp("buildinfo-vcs", name, ",".join(vcs) or "none", "none")

    rep.add("INFO", "buildinfo-path", name, info["path"] or "(absent)", "-")
    rep.add("INFO", "buildinfo-mod", name, (info["mod"] or "(absent)").replace(" ", ","), "-")
    rep.add("INFO", "buildinfo-deps", name, str(info["deps"]), "-")
    rep.add("INFO", "buildinfo-where", name, where.replace(" ", "-"), "-")


def check_ui(rep, elf, keys):
    ui = keys.get("ui")
    if ui is None:
        rep.add("INFO", "ui", "xkmsd", "(no-ui-line)", "-")
        return
    m = re.search(r"<title>[^<]*</title>", ui)
    if not m:
        rep.add("FAIL", "ui", "xkmsd", "(no-<title>-in-ui-line)", "<title>")
        return
    title = m.group(0)
    rep.cmp("ui", "xkmsd", title if title.encode() in elf.data else "(absent)", title)


def main(argv=None):
    here = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    ap = argparse.ArgumentParser(
        prog=PROG,
        description="Check offline that a built xkmsd (build/xkms/<commit>) is what its manifest.txt says: "
        "SHA-256s, static linux/arm64 ELF, Go build information (toolchain, tags, ldflags, commit and "
        "version stamp, CGO_ENABLED=0, GOOS, GOARCH, GOARM64, -trimpath, no vcs.* key). "
        "Exit 0 all OK, 1 a check failed, 2 usage error or an input it cannot judge.",
    )
    ap.add_argument("builddir", help="build directory holding xkmsd, xkmsctl and manifest.txt")
    ap.add_argument("--script", default=os.path.join(here, "scripts", "xkms", "xkmsd-build.sh"),
                    help="build script read as text (never run) for GOARM64 and the tag list when the "
                    "manifest lacks them (default: scripts/xkms/xkmsd-build.sh of this repository)")
    args = ap.parse_args(argv)

    try:
        d = args.builddir
        if not os.path.isdir(d):
            raise Unusable("%s is not a directory" % d)
        for f in ("manifest.txt", "xkmsd", "xkmsctl"):
            if not os.path.isfile(os.path.join(d, f)):
                raise Unusable("missing %s in %s" % (f, d))
        keys, shas = read_manifest(os.path.join(d, "manifest.txt"))
        fv = flag_values(keys["flags"])
        try:
            env = dict(w.split("=", 1) for w in shlex.split(keys["env"]) if "=" in w)
        except ValueError as exc:
            raise Unusable("manifest env: line does not parse (%s)" % exc) from None
        goarm64, tags = env.get("GOARM64"), (fv["-tags"].split() if "-tags" in fv else None)
        if goarm64 is None or tags is None:
            s_goarm, s_tags = script_defaults(args.script)
            goarm64 = goarm64 if goarm64 is not None else s_goarm
            tags = tags if tags is not None else s_tags
            if goarm64 is None or tags is None:
                raise Unusable("no GOARM64 or tag list in the manifest or in %s" % args.script)
        if "-ldflags" not in fv:
            raise Unusable("manifest flags: line has no -ldflags")
        exp = {"commit": keys["go-xkms-commit"], "version": keys["version"], "go-pinned": keys["go-pinned"],
               "tags": tags, "ldflags": fv["-ldflags"], "goarm64": goarm64, "shas": shas}
        host_listed = "host/xkmsctl" in shas or "host-xkmsctl" in keys
        host = os.path.join(d, "host", "xkmsctl")
        if host_listed and not os.path.isfile(host):
            raise Unusable("manifest lists host/xkmsctl, %s is missing" % host)
        loaded = []
        for name in ("xkmsd", "xkmsctl"):
            elf = Elf(os.path.join(d, name))
            info = None
            if elf.ok64le:
                vers, mod, where = elf.buildinfo()
                info = parse_modinfo(mod)
                info.update(vers=vers, where=where)
            loaded.append((name, elf, info))
    except Unusable as exc:
        print("%s: error: %s" % (PROG, exc), file=sys.stderr)
        return 2
    except OSError as exc:
        print("%s: error: %s: %s" % (PROG, exc.filename, exc.strerror), file=sys.stderr)
        return 2

    rep = Report()
    for name, elf, info in loaded:
        check_binary(rep, name, elf, info, exp)
        if name == "xkmsd":
            check_ui(rep, elf, keys)
    if host_listed:
        rep.cmp("sha256", "host/xkmsctl", sha256_of(host), shas.get("host/xkmsctl", "(no sha256 line)"))
    elif os.path.isfile(host):
        rep.add("INFO", "sha256", "host/xkmsctl", "present-not-in-manifest", "-")
    for line in rep.lines:
        print(line)
    c = rep.counts
    print("SUMMARY %s: %d ok, %d failed, %d info" % (PROG, c["OK"], c["FAIL"], c["INFO"]))
    return 1 if c["FAIL"] else 0


if __name__ == "__main__":
    sys.exit(main())

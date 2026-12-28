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
  p_offset at 8, p_vaddr at 16, p_filesz at 32, p_memsz at 40), Elf64_Shdr
  (sh_name at 0, sh_type at 4, sh_addr at 16, sh_offset at 24, sh_size at 32,
  sh_link at 40, sh_entsize at 56; SHT_SYMTAB 2) and Elf64_Sym (st_name at 0,
  st_value at 8, st_size at 16, 24 bytes).
- Go -X stamps, go1.27.4: src/cmd/link/internal/ld/data.go addstrdata (the
  variable's {pointer, length} header pointing at <name>.str).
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
SHT_SYMTAB = 2
SYM_SIZE = 24  # Elf64_Sym: st_name at 0, st_value at 8, st_size at 16

# A Go string variable: {pointer, length}, 8 bytes each on arm64 (addstrdata in
# src/cmd/link/internal/ld/data.go sets it for -X). MAX_STAMP bounds a length read.
STRING_HEADER = 16
MAX_STAMP = 4096

# src/debug/buildinfo/buildinfo.go, go1.27.4
BUILDINFO_MAGIC = b"\xff Go buildinf:"
BUILDINFO_ALIGN = 16
BUILDINFO_HEADER = 32
FLAGS_OFFSET = 15
FLAGS_VERSION_INL = 0x2

REQUIRED_KEYS = ("go-xkms-commit", "version", "go-pinned", "go-version", "env", "flags", "sha256")
# Every key xkmsd-build.sh writes; any other key is a line nothing checks.
MANIFEST_KEYS = REQUIRED_KEYS + ("build-date", "source", "ui", "host-xkmsctl")
# The build tag of the web console; the ui: line is `none` without it.
CONSOLE_TAG = "webui"
# The files whose sha256 lines are verified, relative to the build directory.
SHA_FILES = ("xkmsd", "xkmsctl", "host/xkmsctl")
# Build settings the board requires, in report order; GOARM64's value is the one
# the build script sets (script_goarm64), the others are fixed.
ENV_KEYS = ("CGO_ENABLED", "GOOS", "GOARCH", "GOARM64", "-trimpath")
BOARD_ENV = {"CGO_ENABLED": "0", "GOOS": "linux", "GOARCH": "arm64", "-trimpath": "true"}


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
        self.symtab = None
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
            p_filesz, p_memsz = struct.unpack_from("<QQ", d, off + 32)
            self.phdrs.append((p_type, p_flags, p_offset, p_vaddr, p_filesz, p_memsz))
        if e_shoff == 0 or e_shnum == 0 or e_shstrndx >= e_shnum:
            return
        shdrs = []
        for i in range(e_shnum):
            off = e_shoff + i * e_shentsize
            if off + 64 > len(d):
                raise Unusable("%s: section header %d past end of file" % (self.path, i))
            sh_name, sh_type = struct.unpack_from("<II", d, off)
            sh_addr, sh_offset, sh_size = struct.unpack_from("<QQQ", d, off + 16)
            (sh_link,) = struct.unpack_from("<I", d, off + 40)
            (sh_entsize,) = struct.unpack_from("<Q", d, off + 56)
            shdrs.append((sh_name, sh_type, sh_addr, sh_offset, sh_size, sh_link, sh_entsize))
        str_off, str_size = shdrs[e_shstrndx][3], shdrs[e_shstrndx][4]
        strtab = d[str_off : str_off + str_size]
        for sh_name, sh_type, sh_addr, sh_offset, sh_size, sh_link, sh_entsize in shdrs:
            end = strtab.find(b"\0", sh_name)
            name = strtab[sh_name : end if end >= 0 else len(strtab)].decode("ascii", "replace")
            self.sections.setdefault(name, (sh_addr, sh_offset, sh_size))
            if sh_type == SHT_SYMTAB and self.symtab is None and sh_link < len(shdrs):
                link = shdrs[sh_link]
                self.symtab = (sh_offset, sh_size, sh_entsize or SYM_SIZE, link[3], link[4])

    def symbols(self, name):
        """(st_value, st_size) of every SHT_SYMTAB entry called name; None when the file
        has no symbol table (stripped, -ldflags=-s)."""
        if self.symtab is None:
            return None
        off, size, entsize, str_off, str_size = self.symtab
        d, want, out = self.data, name.encode(), []
        if entsize < SYM_SIZE or off + size > len(d) or str_off + str_size > len(d):
            raise Unusable("%s: unsupported symbol table (bad section bounds)" % self.path)
        for pos in range(off, off + size - SYM_SIZE + 1, entsize):
            (st_name,) = struct.unpack_from("<I", d, pos)
            if st_name >= str_size:
                continue
            start = str_off + st_name
            end = d.find(b"\0", start, str_off + str_size)
            if d[start : end if end >= 0 else str_off + str_size] == want:
                out.append(struct.unpack_from("<QQ", d, pos + 8))
        return out

    def read_vaddr(self, vaddr, size):
        """size bytes at a virtual address, zeros past p_filesz up to p_memsz; None unmapped."""
        for p_type, _flags, p_offset, p_vaddr, p_filesz, p_memsz in self.phdrs:
            if p_type != PT_LOAD or not p_vaddr <= vaddr or vaddr + size > p_vaddr + max(p_filesz, p_memsz):
                continue
            rel = vaddr - p_vaddr
            want = max(0, min(rel + size, p_filesz) - rel)
            got = self.data[p_offset + rel : p_offset + rel + want] if want else b""
            if len(got) != want:
                return None
            return got + bytes(size - want)
        return None

    def go_string(self, name):
        """The initial value of the Go string variable name, bound through the symbol table:
        the linker's -X gives the variable a {pointer, length} header pointing at name.str
        (addstrdata). A marker in parentheses when it is not a readable string."""
        syms = self.symbols(name)
        if not syms:
            return "(absent)"
        if len(syms) > 1:
            return "(ambiguous)"
        value, size = syms[0]
        if size < STRING_HEADER:
            return "(not-a-string)"
        header = self.read_vaddr(value, STRING_HEADER)
        if header is None:
            return "(unmapped)"
        ptr, length = struct.unpack("<QQ", header)
        if length == 0:
            return "(empty)"
        if length > MAX_STAMP:
            return "(bad-length)"
        raw = self.read_vaddr(ptr, length)
        if raw is None:
            return "(unmapped)"
        try:
            return raw.decode("utf-8")
        except UnicodeDecodeError:
            return "(not-utf-8)"

    def has_string_header(self, value):
        """Whether a writable PT_LOAD holds an 8-byte aligned {pointer, length} header
        pointing at exactly value's bytes (not a longer string that contains them)."""
        vb = value.encode()
        if not vb:
            return False
        needles = []
        pos = self.data.find(vb)
        while pos >= 0:
            for p_type, _flags, p_offset, p_vaddr, p_filesz, _memsz in self.phdrs:
                if p_type == PT_LOAD and p_offset <= pos < p_offset + p_filesz:
                    needles.append(struct.pack("<QQ", p_vaddr + pos - p_offset, len(vb)))
            pos = self.data.find(vb, pos + 1)
        for p_type, p_flags, p_offset, p_vaddr, p_filesz, _memsz in self.phdrs:
            if p_type != PT_LOAD or not p_flags & PF_W:
                continue
            seg = self.data[p_offset : p_offset + p_filesz]
            for needle in needles:
                hit = seg.find(needle)
                while hit >= 0:
                    if (p_vaddr + hit) % 8 == 0:
                        return True
                    hit = seg.find(needle, hit + 1)
        return False

    def has(self, p_type):
        return any(p[0] == p_type for p in self.phdrs)

    def buildinfo_region(self):
        """(where, vaddr, file offset, size): the .go.buildinfo section (elfExe.DataStart
        in go1.27.4), else the first writable PT_LOAD segment (earlier releases)."""
        if ".go.buildinfo" in self.sections:
            addr, off, size = self.sections[".go.buildinfo"]
            return ".go.buildinfo section", addr, off, size
        for p_type, p_flags, p_offset, p_vaddr, p_filesz, _memsz in self.phdrs:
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


def inside(builddir, rel):
    """builddir/rel, refused when it resolves (through any symbolic link) outside the
    build directory: a file elsewhere is not the build output the manifest describes."""
    path = os.path.join(builddir, rel)
    root = os.path.realpath(builddir)
    real = os.path.realpath(path)
    if os.path.commonpath([root, real]) != root or real == root:
        raise Unusable("%s resolves outside the build directory %s" % (path, builddir))
    return path


def env_values(env):
    """NAME=value words of the manifest's env: line (shell-quoted). A word that is not
    NAME=value, or a name given twice, leaves no single value to check: unusable."""
    try:
        words = shlex.split(env)
    except ValueError as exc:
        raise Unusable("manifest env: line does not parse (%s)" % exc) from None
    out = {}
    for w in words:
        name, eq, value = w.partition("=")
        if not eq or not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", name):
            raise Unusable("manifest env: word %r is not NAME=value" % w)
        if name in out:
            raise Unusable("manifest env: repeated %s" % name)
        out[name] = value
    return out


def read_manifest(path):
    """The manifest's keys and its sha256 entries ({file: hex digest}). Every line must be
    one the build script writes: 'key: value' with a known key, one line per key, and
    'sha256: <64 hex>  <file>' for a file this checker verifies, one line per file. Any
    other line (blank, malformed, an unknown key, a file name the checker does not
    verify) would be silently unchecked, so the manifest is unusable."""
    keys, shas = {}, {}
    try:
        with open(path, encoding="utf-8", errors="strict", newline="") as f:
            lines = f.read().split("\n")
    except UnicodeDecodeError as exc:
        raise Unusable("%s: not UTF-8 text (%s)" % (path, exc.reason)) from None
    if lines and lines[-1] == "":
        lines.pop()
    for n, line in enumerate(lines, 1):
        if any(ord(c) < 0x20 and c != "\t" or ord(c) == 0x7F for c in line):
            raise Unusable("%s: line %d holds a control character: %r" % (path, n, line))
        key, sep, value = line.partition(": ")
        if not sep or not key:
            raise Unusable("%s: line %d is not 'key: value': %r" % (path, n, line))
        if key not in MANIFEST_KEYS:
            raise Unusable("%s: line %d has unknown manifest key %r" % (path, n, key))
        # One line per key (one sha256 line per file): a second line, equal or
        # contradicting, leaves no single value to check, so the manifest is unusable.
        if key == "sha256":
            m = re.fullmatch(r"([0-9a-f]{64})  (\S+)", value)
            if m is None:
                raise Unusable("%s: line %d is not 'sha256: <64 hex>  <file>': %r" % (path, n, line))
            digest, name = m.groups()
            if name not in SHA_FILES:
                raise Unusable("%s: line %d: unsupported manifest sha256 entry %r (checked files: %s)"
                               % (path, n, name, ", ".join(SHA_FILES)))
            if name in shas:
                raise Unusable("%s: repeated manifest sha256 line for %s" % (path, name))
            shas[name] = digest
            keys.setdefault(key, value)
            continue
        if key in keys:
            raise Unusable("%s: repeated manifest key %s" % (path, key))
        keys[key] = value
    for k in REQUIRED_KEYS:
        if k not in keys:
            raise Unusable("%s: missing manifest key %s" % (path, k))
    if not re.fullmatch(r"[0-9a-f]{40}", keys["go-xkms-commit"]):
        raise Unusable("%s: go-xkms-commit is not 40 hex digits: %r" % (path, keys["go-xkms-commit"]))
    return keys, shas


def flag_values(flags):
    """-tags, -ldflags and -trimpath of the manifest's flags: line (shell-quoted). The go
    command reads -name and --name alike; a flag given twice, or a value flag with no
    value, leaves no single value to check, so the manifest is unusable."""
    try:
        words = shlex.split(flags)
    except ValueError as exc:
        raise Unusable("manifest flags: line does not parse (%s)" % exc) from None
    out = {}
    i = 0
    while i < len(words):
        w = words[i]
        i += 1
        if w.startswith("--"):
            w = w[1:]
        name, eq, value = w.partition("=")
        if name in ("-tags", "-ldflags"):
            if not eq:
                if i >= len(words):
                    raise Unusable("manifest flags: %s has no value" % name)
                value = words[i]
                i += 1
        elif name == "-trimpath":
            if not eq:
                value = "true"
        else:
            continue
        if name in out:
            raise Unusable("manifest flags: repeated %s" % name)
        out[name] = value
    return out


def script_goarm64(path):
    """The GOARM64 the build script sets, read as text: the board's required value."""
    try:
        with open(path, encoding="utf-8") as f:
            text = f.read()
    except OSError as exc:
        raise Unusable("cannot read build script %s: %s" % (path, exc.strerror)) from None
    goarm = re.search(r"\bGOARM64=([^\s\"']+)", text)
    if goarm is None:
        raise Unusable("no GOARM64 in %s" % path)
    return goarm.group(1)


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
        self.counts = {"OK": 0, "FAIL": 0, "INFO": 0, "UNBOUND": 0}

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


def repro_builds(root):
    """{n: build directory or None} for repro-1 and repro-2 of a `xkmsd-build.sh --repro`
    output root. Each repro-<n> holds exactly one <commit> directory (the build script
    empties it before its build); none, or more than one, is no build to compare."""
    out = {}
    for n in ("repro-1", "repro-2"):
        d = os.path.join(root, n)
        found = []
        if os.path.isdir(d) and not os.path.islink(d):
            found = sorted(e for e in os.listdir(d)
                           if os.path.isdir(os.path.join(d, e)) and not os.path.islink(os.path.join(d, e)))
        out[n] = (os.path.join(d, found[0]), "%s/%s" % (n, found[0])) if len(found) == 1 else \
            (None, "(missing)" if not found else "(%d build directories)" % len(found))
    return out


def env_without_caches(env):
    """The env: line's words in order with the GOCACHE and GOPATH words left out, and
    the GOCACHE and GOPATH values (None when the line has none)."""
    env_values(env)  # the same parse rules as a single build: unusable stays unusable
    words, vals = [], {"GOCACHE": None, "GOPATH": None}
    for w in shlex.split(env):
        name = w.split("=", 1)[0]
        if name in vals and "=" in w:
            vals[name] = w[len(name) + 1:]
        else:
            words.append(w)
    return words, vals["GOCACHE"], vals["GOPATH"]


def check_repro(root):
    """Compare the two builds of `xkmsd-build.sh --repro`: both present, manifests equal
    line for line except the GOCACHE and GOPATH values of env: (each build had its own,
    so the two values of each must differ), every binary byte-identical across the two. Exit code as main."""
    rep = Report()
    builds = repro_builds(root)
    for n, (d, label) in builds.items():
        rep.add("OK" if d else "FAIL", "repro-build", n, label, "one build directory")
    if all(d for d, _ in builds.values()):
        (d1, _), (d2, _) = builds["repro-1"], builds["repro-2"]
        try:
            files = []
            for d in (d1, d2):
                for f in ("manifest.txt", "xkmsd", "xkmsctl"):
                    if not os.path.isfile(inside(d, f)):
                        raise Unusable("missing %s in %s" % (f, d))
            (k1, s1), (k2, s2) = read_manifest(inside(d1, "manifest.txt")), read_manifest(inside(d2, "manifest.txt"))
            w1, c1, g1 = env_without_caches(k1["env"])
            w2, c2, g2 = env_without_caches(k2["env"])
            for f in SHA_FILES:
                listed = f in s1 or f in s2
                if listed or os.path.exists(os.path.join(d1, f)) or os.path.exists(os.path.join(d2, f)):
                    p1, p2 = os.path.join(d1, f), os.path.join(d2, f)
                    h1 = sha256_of(inside(d1, f)) if os.path.isfile(p1) else "(missing)"
                    h2 = sha256_of(inside(d2, f)) if os.path.isfile(p2) else "(missing)"
                    files.append((f, h1, h2))
        except Unusable as exc:
            print("%s: error: %s" % (PROG, exc), file=sys.stderr)
            return 2
        except OSError as exc:
            print("%s: error: %s: %s" % (PROG, exc.filename, exc.strerror), file=sys.stderr)
            return 2
        diff = [k for k in sorted(set(k1) | set(k2)) if k not in ("env", "sha256") and k1.get(k) != k2.get(k)]
        if w1 != w2:
            diff.append("env")
        if s1 != s2:
            diff.append("sha256")
        rep.add("OK" if not diff else "FAIL", "repro-manifest", "manifest",
                "identical-but-GOCACHE-GOPATH" if not diff else "differs:" + ",".join(diff),
                "identical-but-GOCACHE-GOPATH")
        rep.add("OK" if c1 and c2 and c1 != c2 else "FAIL", "repro-gocache", "manifest",
                "%s,%s" % (c1 or "(absent)", c2 or "(absent)"), "two-distinct-values")
        rep.add("OK" if g1 and g2 and g1 != g2 else "FAIL", "repro-gopath", "manifest",
                "%s,%s" % (g1 or "(absent)", g2 or "(absent)"), "two-distinct-values")
        for f, h1, h2 in files:
            rep.add("OK" if h1 == h2 and h1 != "(missing)" else "FAIL", "repro-sha256", f, h2, h1)
    for line in rep.lines:
        print(line)
    c = rep.counts
    print("SUMMARY %s: %d ok, %d failed, %d info, %d unbound"
          % (PROG, c["OK"], c["FAIL"], c["INFO"], c["UNBOUND"]))
    return 1 if c["FAIL"] else 0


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
    want_tags = ",".join(exp["tags"]) if exp["tags"] is not None else "(not-in-manifest)"
    rep.cmp("buildinfo-tags", name, ",".join(got_tags) or "(absent)", want_tags)

    if "-ldflags" in s:
        rep.cmp("buildinfo-ldflags", name, repr(s["-ldflags"]), repr(exp["ldflags"]))
        stamp = stamp_of(s["-ldflags"])
        got = "ldflags:GitCommit=%s,Version=%s" % (stamp.get("main.GitCommit", "(absent)"), stamp.get("main.Version", "(absent)"))
    elif s.get("-trimpath") == "true":
        rep.add("INFO", "buildinfo-ldflags", name, "(not-recorded-under-trimpath)", repr(exp["ldflags"]))
        got = None
    else:
        rep.add("FAIL", "buildinfo-ldflags", name, "(absent-without-trimpath)", repr(exp["ldflags"]))
        got = "(no-ldflags-setting)"
    want_stamp = "GitCommit=%s,Version=%s" % (exp["commit"], exp["version"])
    manifest_stamp = stamp_of(exp["ldflags"])
    manifest_ok = manifest_stamp.get("main.GitCommit") == exp["commit"] and manifest_stamp.get("main.Version") == exp["version"]
    status = None
    if got is None and elf.symtab is not None:
        # Bound: the initial value of each variable, read through its symbol, compared exactly.
        got = "symtab:GitCommit=%s,Version=%s" % (elf.go_string("main.GitCommit"), elf.go_string("main.Version"))
    elif got is None:
        # Stripped (-s): no symbol names, so a value cannot be bound to its variable. A
        # string header of exactly the expected bytes is necessary for a match, not proof:
        # any other string variable holding the value makes the same header. UNBOUND is
        # never a pass; there is no option that turns it into one.
        marks = ["exact-header" if elf.has_string_header(exp[k]) else "(no-exact-header)" for k in ("commit", "version")]
        got = "stripped:GitCommit=%s,Version=%s" % tuple(marks)
        status = "UNBOUND" if marks == ["exact-header"] * 2 and manifest_ok else "FAIL"
    if status is None:
        status = "OK" if got.split(":", 1)[-1] == want_stamp and manifest_ok else "FAIL"
    rep.add(status, "buildinfo-stamp", name,
            got if manifest_ok else got + ";manifest-ldflags-lacks-stamp", want_stamp)

    # The binary against the manifest's own values: a value the manifest does not
    # record is never filled in, so it cannot match.
    rep.cmp("buildinfo-env", name,
            " ".join("%s=%s" % (k, s.get(k, "(absent)")) for k in ENV_KEYS),
            " ".join("%s=%s" % (k, exp["env"].get(k) or "(not-in-manifest)") for k in ENV_KEYS))

    vcs = [k for k, _ in settings if k == "vcs" or k.startswith("vcs.")]
    rep.cmp("buildinfo-vcs", name, ",".join(vcs) or "none", "none")

    rep.add("INFO", "buildinfo-path", name, info["path"] or "(absent)", "-")
    rep.add("INFO", "buildinfo-mod", name, (info["mod"] or "(absent)").replace(" ", ","), "-")
    rep.add("INFO", "buildinfo-deps", name, str(info["deps"]), "-")
    rep.add("INFO", "buildinfo-where", name, where.replace(" ", "-"), "-")


def check_ui(rep, elf, keys, tags):
    """The ui: line against the tags of the manifest and, for a console, against the binary."""
    ui = keys.get("ui")
    console = CONSOLE_TAG in (tags or ())
    if ui is None and not console:
        rep.add("INFO", "ui", "xkmsd", "(no-ui-line)", "-")
        return
    if ui is None or ui == "none":
        rep.cmp("ui", "xkmsd", ui or "(no-ui-line)", "<title>(tag-%s)" % CONSOLE_TAG if console else "none")
        return
    if not console:
        rep.add("FAIL", "ui", "xkmsd", ui, "none(no-tag-%s)" % CONSOLE_TAG)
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
        "Exit 0 all OK, 1 a check failed or the stamp is UNBOUND (a stripped binary), 2 usage error or an "
        "input it cannot judge.",
    )
    ap.add_argument("--repro", action="store_true",
                    help="builddir is the output root of xkmsd-build.sh --repro: compare its repro-1 and "
                    "repro-2 builds (manifests equal but for each build's GOCACHE and GOPATH, binaries byte-identical)")
    ap.add_argument("builddir", help="build directory holding xkmsd, xkmsctl and manifest.txt "
                    "(with --repro, the output root holding repro-1/<commit> and repro-2/<commit>)")
    args = ap.parse_args(argv)
    if args.repro:
        if not os.path.isdir(args.builddir):
            print("%s: error: %s is not a directory" % (PROG, args.builddir), file=sys.stderr)
            return 2
        return check_repro(args.builddir)
    # The board's GOARM64 is the one this repository's build script sets; no option replaces it.
    script = os.path.join(here, "scripts", "xkms", "xkmsd-build.sh")

    try:
        d = args.builddir
        if not os.path.isdir(d):
            raise Unusable("%s is not a directory" % d)
        for f in ("manifest.txt", "xkmsd", "xkmsctl"):
            if not os.path.isfile(inside(d, f)):
                raise Unusable("missing %s in %s" % (f, d))
        keys, shas = read_manifest(inside(d, "manifest.txt"))
        fv = flag_values(keys["flags"])
        env = env_values(keys["env"])
        if "-ldflags" not in fv:
            raise Unusable("manifest flags: line has no -ldflags")
        board = dict(BOARD_ENV, GOARM64=script_goarm64(script))
        # What the manifest itself records, absent values left absent.
        recorded = {k: env.get(k) for k in ENV_KEYS if k != "-trimpath"}
        recorded["-trimpath"] = fv.get("-trimpath")
        exp = {"commit": keys["go-xkms-commit"], "version": keys["version"], "go-pinned": keys["go-pinned"],
               "tags": fv["-tags"].split() if "-tags" in fv else None, "ldflags": fv["-ldflags"],
               "env": recorded, "shas": shas}
        host_listed = "host/xkmsctl" in shas or "host-xkmsctl" in keys
        host = inside(d, "host/xkmsctl")
        if host_listed and not os.path.isfile(host):
            raise Unusable("manifest lists host/xkmsctl, %s is missing" % host)
        loaded = []
        for name in ("xkmsd", "xkmsctl"):
            elf = Elf(inside(d, name))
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
    # The manifest's recorded settings against the board's required ones.
    rep.cmp("manifest-env", "manifest",
            " ".join("%s=%s" % (k, recorded[k] if recorded[k] is not None else "(absent)") for k in ENV_KEYS),
            " ".join("%s=%s" % (k, board[k]) for k in ENV_KEYS))
    for name, elf, info in loaded:
        check_binary(rep, name, elf, info, exp)
        if name == "xkmsd":
            check_ui(rep, elf, keys, exp["tags"])
    if host_listed:
        rep.cmp("sha256", "host/xkmsctl", sha256_of(host), shas.get("host/xkmsctl", "(no sha256 line)"))
    elif os.path.isfile(host):
        rep.add("INFO", "sha256", "host/xkmsctl", "present-not-in-manifest", "-")
    for line in rep.lines:
        print(line)
    c = rep.counts
    print("SUMMARY %s: %d ok, %d failed, %d info, %d unbound"
          % (PROG, c["OK"], c["FAIL"], c["INFO"], c["UNBOUND"]))
    # Only a run where every check proved its match exits 0.
    return 1 if c["FAIL"] or c["UNBOUND"] else 0


if __name__ == "__main__":
    sys.exit(main())

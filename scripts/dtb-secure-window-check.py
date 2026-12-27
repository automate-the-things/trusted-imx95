#!/usr/bin/env python3
"""dtb-secure-window-check.py: does a device tree keep Linux off the A55 secure window?

Reads one device tree, a flattened blob (--dtb, FDT version 17) or a directory laid
out as /sys/firmware/devicetree/base (--dt-dir), and checks it against the A55
secure window SM_SECURE_BASE..SM_SECURE_END (inclusive) of secure-world/bsp.lock,
the window System Manager patch 0003 removes from every grant but the A55 secure
one. Linux, a CMA pool or a device buffer in that window is a bus fault on the
first boot (docs/secure-world/linux-reservations.md).

One line per finding, `PASS|FAIL|WARN|INFO <check>: <node path> <range> <detail>`,
then `SUMMARY dtb-secure-window: PASS|FAIL`. Exit 0 on pass, 1 on any FAIL, 2 on
a usage error or input it cannot parse. Offline, python3 standard library only.

The parsers (parse_fdt, load_dt_dir, Node, reg_ranges) take no part in the
checks, so another script can import them.
"""

import argparse
import os
import re
import stat
import struct
import sys

PROG = "dtb-secure-window-check"
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_LOCK = os.path.join(ROOT, "secure-world", "bsp.lock")

# The DDR window System Manager patch 0003 drops from the V2X domain.
V2X_BASE, V2X_END = 0x8B000000, 0x8BFFFFFF

FDT_MAGIC = 0xD00DFEED
FDT_BEGIN_NODE, FDT_END_NODE, FDT_PROP, FDT_NOP, FDT_END = 1, 2, 3, 4, 9
HEADER_LEN = 40


class DtError(Exception):
    """A device tree, lock or argument that cannot be read; exit 2."""


# --- The device tree --------------------------------------------------------


class Node:
    """One device tree node: its name, path, properties (raw bytes) and children."""

    def __init__(self, name, parent=None):
        self.name = name
        self.parent = parent
        self.props = {}
        self.children = []
        if parent is None:
            self.path = "/"
        elif parent.path == "/":
            self.path = "/" + name
        else:
            self.path = parent.path + "/" + name

    def child(self, name):
        for c in self.children:
            if c.name == name:
                return c
        return None

    def walk(self):
        yield self
        for c in self.children:
            yield from c.walk()

    def find(self, path):
        """The node at an absolute path, or None."""
        node = self
        for part in [p for p in path.split("/") if p]:
            node = node.child(part)
            if node is None:
                return None
        return node


def _cstring(buf, off, end, what):
    nul = buf.find(b"\0", off, end)
    if nul < 0:
        raise DtError(f"{what} at offset {off} is not NUL-terminated inside its block")
    try:
        return buf[off:nul].decode("ascii"), nul + 1
    except UnicodeDecodeError:
        raise DtError(f"{what} at offset {off} is not ASCII") from None


def parse_fdt(data):
    """Parse a flattened device tree (version 17). Returns (root Node, memreserve list).

    memreserve is a list of (address, size). Raises DtError on anything malformed:
    a short or truncated blob, a bad magic, another version, an offset outside its
    block, a string offset past the strings block, an unbalanced node structure.
    """
    if len(data) < HEADER_LEN:
        raise DtError(f"blob is {len(data)} bytes, shorter than the {HEADER_LEN}-byte FDT header")
    (magic, totalsize, off_struct, off_strings, off_rsv, version, last_comp, _boot_cpu,
     size_strings, size_struct) = struct.unpack(">10I", data[:HEADER_LEN])
    if magic != FDT_MAGIC:
        raise DtError(f"bad magic 0x{magic:08x}, not an FDT (0x{FDT_MAGIC:08x})")
    if version != 17:
        raise DtError(f"FDT version {version}, only version 17 is read")
    if last_comp > 17:
        raise DtError(f"FDT last compatible version {last_comp} is newer than 17")
    if totalsize > len(data):
        raise DtError(f"blob truncated: header totalsize {totalsize}, file holds {len(data)} bytes")
    for name, off, size in (("structure", off_struct, size_struct), ("strings", off_strings, size_strings)):
        if off < HEADER_LEN or off + size > totalsize:
            raise DtError(f"{name} block {off}+{size} lies outside the blob ({totalsize} bytes)")
    if off_rsv < HEADER_LEN or off_rsv % 8 or off_rsv >= totalsize:
        raise DtError(f"memory reservation block offset {off_rsv} is not valid")

    memreserve = []
    pos = off_rsv
    while True:
        if pos + 16 > totalsize:
            raise DtError("memory reservation block runs past the blob without its terminating entry")
        addr, size = struct.unpack(">QQ", data[pos:pos + 16])
        pos += 16
        if addr == 0 and size == 0:
            break
        memreserve.append((addr, size))

    strings_end = off_strings + size_strings
    struct_end = off_struct + size_struct
    pos = off_struct
    root = None
    node = None
    ended = False

    def u32():
        nonlocal pos
        if pos + 4 > struct_end:
            raise DtError("structure block truncated")
        v = struct.unpack(">I", data[pos:pos + 4])[0]
        pos += 4
        return v

    while not ended:
        tok = u32()
        if tok == FDT_BEGIN_NODE:
            name, nxt = _cstring(data, pos, struct_end, "node name")
            pos = (nxt + 3) & ~3
            if node is None:
                if root is not None:
                    raise DtError("a second root node in the structure block")
                if name:
                    raise DtError(f"root node has the name {name!r}")
                root = node = Node("")
            else:
                if not name or "/" in name:
                    raise DtError(f"node name {name!r} under {node.path} is not valid")
                child = Node(name, node)
                node.children.append(child)
                node = child
        elif tok == FDT_END_NODE:
            if node is None:
                raise DtError("END_NODE with no open node")
            node = node.parent
        elif tok == FDT_PROP:
            if node is None:
                raise DtError("property outside any node")
            length, nameoff = u32(), u32()
            if nameoff >= size_strings:
                raise DtError(f"property string offset {nameoff} is past the strings block ({size_strings} bytes)")
            pname, _ = _cstring(data, off_strings + nameoff, strings_end, "property name")
            if pos + length > struct_end:
                raise DtError(f"property {pname} of {node.path} runs past the structure block")
            if pname in node.props:
                raise DtError(f"property {pname} appears twice in {node.path}")
            node.props[pname] = data[pos:pos + length]
            pos = (pos + length + 3) & ~3
        elif tok == FDT_NOP:
            continue
        elif tok == FDT_END:
            ended = True
        else:
            raise DtError(f"unknown structure token 0x{tok:x} at offset {pos - 4}")
    if root is None:
        raise DtError("structure block holds no root node")
    if node is not None:
        raise DtError(f"node {node.path} is not closed before FDT_END")
    return root, memreserve


def load_dt_dir(path):
    """Read a directory laid out as /sys/firmware/devicetree/base: one directory per
    node, one file per property. Returns the root Node. Refuses symlinks."""
    if not os.path.isdir(path) or os.path.islink(path):
        raise DtError(f"{path} is not a directory")

    def load(dirpath, node):
        try:
            entries = sorted(os.listdir(dirpath))
        except OSError as e:
            raise DtError(f"{dirpath}: {e.strerror}") from None
        for entry in entries:
            full = os.path.join(dirpath, entry)
            st = os.lstat(full)
            if stat.S_ISLNK(st.st_mode):
                raise DtError(f"{full} is a symlink; a device tree capture holds none")
            if stat.S_ISDIR(st.st_mode):
                child = Node(entry, node)
                node.children.append(child)
                load(full, child)
            elif stat.S_ISREG(st.st_mode):
                try:
                    with open(full, "rb") as f:
                        node.props[entry] = f.read()
                except OSError as e:
                    raise DtError(f"{full}: {e.strerror}") from None
            else:
                raise DtError(f"{full} is neither a directory nor a file")

    root = Node("")
    load(path, root)
    return root


def cells_value(node, prop, default):
    """The u32 value of a #address-cells or #size-cells property, or default."""
    raw = node.props.get(prop) if node is not None else None
    if raw is None:
        return default
    if len(raw) != 4:
        raise DtError(f"{node.path} {prop} is {len(raw)} bytes, not one cell")
    return struct.unpack(">I", raw)[0]


def node_cells(node, default=(2, 1)):
    """(#address-cells, #size-cells) a node gives its children; defaults from the
    caller (the devicetree specification's 2 and 1 at the root). Only 1 or 2 is read."""
    ac = cells_value(node, "#address-cells", default[0])
    sc = cells_value(node, "#size-cells", default[1])
    if ac not in (1, 2) or sc not in (1, 2):
        raise DtError(f"{node.path}: #address-cells {ac} / #size-cells {sc}; only 1 or 2 cells are read")
    return ac, sc


def read_number(raw, off, cells):
    v = 0
    for i in range(cells):
        v = (v << 32) | struct.unpack(">I", raw[off + 4 * i:off + 4 * i + 4])[0]
    return v


def reg_ranges(node, prop, ac, sc):
    """The (address, size) pairs of a reg-like property, or [] when it is absent."""
    raw = node.props.get(prop)
    if raw is None:
        return []
    step = 4 * (ac + sc)
    if not raw or len(raw) % step:
        raise DtError(f"{node.path} {prop} is {len(raw)} bytes, not a list of {ac}+{sc}-cell pairs")
    return [(read_number(raw, i, ac), read_number(raw, i + 4 * ac, sc)) for i in range(0, len(raw), step)]


def single_number(node, prop, cells):
    raw = node.props.get(prop)
    if raw is None:
        return None
    if len(raw) != 4 * cells:
        raise DtError(f"{node.path} {prop} is {len(raw)} bytes, not {cells} cell(s)")
    return read_number(raw, 0, cells)


def strings(node, prop):
    raw = node.props.get(prop)
    if not raw:
        return []
    return [s.decode("ascii", "replace") for s in raw.rstrip(b"\0").split(b"\0")]


def available(node):
    """Linux's of_fdt_device_is_available(): no status, or a status whose first string
    is "okay" or "ok". An empty status is not available."""
    raw = node.props.get("status")
    if raw is None:
        return True
    return raw.split(b"\0", 1)[0] in (b"okay", b"ok")


def linux_child(node, name):
    """The child fdt_path_offset() finds for a unit-less name: the first child named
    name, or name@<unit>."""
    for c in node.children:
        if c.name == name or c.name.startswith(name + "@"):
            return c
    return None


def root_cells(root):
    """The root's (#address-cells, #size-cells). Both must be present: Linux defaults a
    missing one to 1, the devicetree specification #address-cells to 2, so the tree's
    reg values cannot be read without them."""
    for prop in ("#address-cells", "#size-cells"):
        if prop not in root.props:
            raise DtError(f"/ has no {prop}; Linux and the devicetree specification default it differently")
    return node_cells(root)


def reserved_memory_rejected(rm, rac, rsc):
    """Why Linux's reserved-memory root check (__reserved_mem_check_root) rejects the
    /reserved-memory node, or None. A rejected node's children reserve nothing."""
    for prop, want in (("#size-cells", rsc), ("#address-cells", rac)):
        if prop not in rm.props:
            return f"it has no {prop}"
        got = cells_value(rm, prop, None)
        if got != want:
            return f"its {prop} is {got}, the root's is {want}"
    if "ranges" not in rm.props:
        return "it has no ranges"
    return None


def phandle_map(root):
    """phandle -> Node, from phandle and linux,phandle; a phandle used twice is refused."""
    out = {}
    for n in root.walk():
        for prop in ("phandle", "linux,phandle"):
            raw = n.props.get(prop)
            if raw is None:
                continue
            if len(raw) != 4:
                raise DtError(f"{n.path} {prop} is {len(raw)} bytes, not one cell")
            ph = struct.unpack(">I", raw)[0]
            if out.get(ph, n) is not n:
                raise DtError(f"phandle 0x{ph:x} names both {out[ph].path} and {n.path}")
            out[ph] = n
    return out


# --- The lock -----------------------------------------------------------------

LOCK_NAMES = ("SM_SECURE_BASE", "SM_SECURE_END", "BL31_BASE", "BL31_SIZE", "BL32_BASE", "BL32_SIZE")
HEX = re.compile(r"0x[0-9A-Fa-f]{1,16}")


def read_lock(path):
    """The six window values of bsp.lock, parsed, never sourced: NAME=value lines,
    each name but PYWHEEL once, the six values 0x-prefixed hex."""
    try:
        with open(path, encoding="utf-8") as f:
            lines = f.read().split("\n")
    except (OSError, UnicodeDecodeError) as e:
        raise DtError(f"{path}: cannot read the lock: {e}") from None
    seen, values = set(), {}
    for n, line in enumerate(lines, 1):
        if not line or line.startswith("#"):
            continue
        m = re.fullmatch(r"([A-Z0-9_]+)=(.+)", line)
        if not m:
            raise DtError(f"{path}:{n}: not NAME=value: {line}")
        name, value = m.groups()
        if name != "PYWHEEL":
            if name in seen:
                raise DtError(f"{path}:{n}: {name} is set twice")
            seen.add(name)
        if name in LOCK_NAMES:
            if not HEX.fullmatch(value):
                raise DtError(f"{path}:{n}: {name} must be hex with a 0x prefix (at most 16 digits), not {value}")
            values[name] = int(value, 16)
    for name in LOCK_NAMES:
        if name not in values:
            raise DtError(f"{path}: {name} is missing")
    return values


def parse_window(text):
    m = re.fullmatch(r"(0x[0-9A-Fa-f]{1,16})-(0x[0-9A-Fa-f]{1,16})", text)
    if not m:
        raise DtError(f"--window must be BASE-END in 0x-prefixed hex, END inclusive, not {text}")
    base, end = int(m.group(1), 16), int(m.group(2), 16)
    if base > end:
        raise DtError(f"--window base {m.group(1)} is above its end {m.group(2)}")
    return base, end


# --- Ranges ---------------------------------------------------------------------
# Internally half-open [start, stop); printed inclusive, as the lock writes them.


def fmt(start, stop):
    return f"0x{start:08X}-0x{stop - 1:08X}"


def fmt_all(ranges):
    return ",".join(fmt(a, b) for a, b in ranges) if ranges else "-"


def overlap(ranges, lo, hi):
    """The parts of ranges inside [lo, hi)."""
    out = []
    for a, b in ranges:
        s, e = max(a, lo), min(b, hi)
        if s < e:
            out.append((s, e))
    return out


def subtract(ranges, holes):
    out = []
    for a, b in ranges:
        pieces = [(a, b)]
        for h0, h1 in holes:
            nxt = []
            for p0, p1 in pieces:
                if h1 <= p0 or h0 >= p1:
                    nxt.append((p0, p1))
                    continue
                if p0 < h0:
                    nxt.append((p0, h0))
                if h1 < p1:
                    nxt.append((h1, p1))
            pieces = nxt
        out.extend(pieces)
    return out


def merge(ranges):
    out = []
    for a, b in sorted(ranges):
        if out and a <= out[-1][1]:
            out[-1] = (out[-1][0], max(out[-1][1], b))
        else:
            out.append((a, b))
    return out


def to_spans(pairs, where):
    spans = []
    for addr, size in pairs:
        if size == 0:
            continue
        if addr + size > 1 << 64:
            raise DtError(f"{where}: range 0x{addr:x}+0x{size:x} wraps past 64 bits")
        spans.append((addr, addr + size))
    return spans


# --- The checks -----------------------------------------------------------------


class Reservation:
    """A child of /reserved-memory, with where it is or may be placed."""

    def __init__(self, node, ac, sc, memory):
        self.node = node
        self.static = to_spans(reg_ranges(node, "reg", ac, sc), node.path)
        self.size = single_number(node, "size", sc)
        self.alignment = single_number(node, "alignment", sc)
        self.alloc = to_spans(reg_ranges(node, "alloc-ranges", ac, sc), node.path)
        if "reg" not in node.props and self.size is None:
            raise DtError(f"{node.path} has neither reg nor size")
        self.dynamic = "reg" not in node.props
        self.no_map = "no-map" in node.props
        self.reusable = "reusable" in node.props
        self.cma_default = "linux,cma-default" in node.props
        self.compatible = strings(node, "compatible")
        self.pool = self.reusable or self.cma_default
        # Where it lies (static) or may be placed (dynamic: alloc-ranges, or any memory).
        if not self.dynamic:
            self.placement = self.static
        elif self.alloc:
            self.placement = self.alloc
        else:
            self.placement = memory

    def kind(self):
        bits = []
        if self.pool:
            bits.append("CMA pool" if self.cma_default or "shared-dma-pool" in self.compatible else "reusable pool")
        bits.append("dynamic" if self.dynamic else "static")
        bits.append("no-map" if self.no_map else "mapped")
        if self.compatible:
            bits.append("compatible " + "/".join(self.compatible))
        return ", ".join(bits)

    def where(self):
        if not self.dynamic:
            return fmt_all(self.static)
        if self.alloc:
            return fmt_all(self.alloc)
        return "anywhere"


def is_optee(node):
    return node.path == "/firmware/optee" or "linaro,optee-tz" in strings(node, "compatible")


def check(root, memreserve, window, window_src, lock, stage, from_dir, emit, require_coverage=False):
    """Run every check, calling emit(level, check, path, range, detail). Returns
    True when nothing failed."""
    wlo, whi = window[0], window[1] + 1
    emit("INFO", "window", "-", fmt(wlo, whi), f"A55 secure window from {window_src}")
    ok = True

    def fail(*a):
        nonlocal ok
        ok = False
        emit("FAIL", *a)

    rac, rsc = root_cells(root)
    memory = []
    for n in root.children:
        if n.name == "memory" or n.name.startswith("memory@") or strings(n, "device_type") == ["memory"]:
            # early_init_dt_scan_memory() reads linux,usable-memory in place of reg.
            prop = "linux,usable-memory" if "linux,usable-memory" in n.props else "reg"
            spans = to_spans(reg_ranges(n, prop, rac, rsc), n.path)
            memory.extend(spans)
            emit("INFO", "memory", n.path, fmt_all(spans), f"/memory {prop}")
    memory = merge(memory)
    if not memory and stage == "live":
        # The running kernel's tree always has its memory ranges, so this capture is incomplete.
        fail("memory", "/", "-", "no /memory range in the live tree: the capture does not hold the memory layout")
    elif not memory:
        emit("WARN", "memory", "/", "-", "no /memory node with a reg; the boot loader fills it in")

    # early_init_dt_check_for_usable_mem_range(): the first range caps memory (a zero
    # size caps nothing), the second is added to it even outside /memory, the rest are
    # ignored.
    chosen = linux_child(root, "chosen")
    mapped = memory
    if chosen is not None and "linux,usable-memory-range" in chosen.props:
        ranges = reg_ranges(chosen, "linux,usable-memory-range", rac, rsc)
        cap, added = to_spans(ranges[:1], chosen.path), to_spans(ranges[1:2], chosen.path)
        if cap:
            mapped = merge(sum((overlap(memory, a, b) for a, b in cap), []))
            emit("INFO", "usable", chosen.path, fmt_all(cap), "linux,usable-memory-range limits Linux to this range")
        else:
            emit("INFO", "usable", chosen.path, "-", "linux,usable-memory-range: a zero-size first range caps nothing")
        if added:
            mapped = merge(mapped + added)
            emit("INFO", "usable", chosen.path, fmt_all(added), "linux,usable-memory-range: Linux adds this second range to memory")
        if ranges[2:]:
            emit("INFO", "usable", chosen.path, fmt_all(to_spans(ranges[2:], chosen.path)),
                 "linux,usable-memory-range: Linux ignores ranges past the second")

    for i, (addr, size) in enumerate(memreserve):
        span = to_spans([(addr, size)], f"/memreserve/ entry {i}")
        emit("INFO", "memreserve", f"/memreserve/[{i}]", fmt_all(span), "FDT header reservation")
    if from_dir:
        emit("INFO", "memreserve", "-", "-", "a --dt-dir capture carries no /memreserve/ block (see /sys/firmware/fdt)")

    reservations = []
    ignored = set()
    rm = linux_child(root, "reserved-memory")
    why = reserved_memory_rejected(rm, rac, rsc) if rm is not None else None
    if why:
        fail("reserved-memory", rm.path, "-", f"Linux rejects this node ({why}) and ignores every reservation under it")
        for n in rm.children:
            ignored.add(n)
            emit("INFO", "ignored", n.path, "-", f"Linux ignores this reservation: {rm.path} is rejected")
    elif rm is not None:
        for n in rm.children:
            # Linux's fdt_scan_reserved_mem() skips a child that is not available
            # (of_fdt_device_is_available: status absent, "okay" or "ok"), so a
            # disabled node reserves nothing and covers none of the window.
            if not available(n):
                status = n.props["status"].split(b"\0", 1)[0].decode("ascii", "replace")
                emit("INFO", "disabled", n.path, "-", f'status "{status}": Linux ignores this reservation')
                continue
            reservations.append(Reservation(n, rac, rsc, mapped))
    by_node = {r.node: r for r in reservations}

    # pool and reservation: what Linux may allocate from or map in the window.
    for r in reservations:
        hit = overlap(r.placement, wlo, whi)
        if r.pool:
            if r.dynamic and not r.alloc and not mapped:
                fail("pool", r.node.path, "anywhere", f"{r.kind()}: no alloc-ranges and no /memory range, so it may be placed in the window")
            elif hit:
                how = "lies in" if not r.dynamic else ("may be placed in" if r.alloc else "has no alloc-ranges, so it may be placed in")
                fail("pool", r.node.path, r.where(), f"{r.kind()}: {how} the window at {fmt_all(hit)}")
            else:
                emit("PASS", "pool", r.node.path, r.where(), f"{r.kind()}: outside the window")
            continue
        if not hit:
            continue
        if not r.no_map:
            how = "overlaps" if not r.dynamic else "may be placed in"
            fail("reservation", r.node.path, r.where(), f"{r.kind()}: {how} the window at {fmt_all(hit)} and Linux maps it (no no-map)")
        elif r.dynamic:
            emit("WARN", "reservation", r.node.path, r.where(), f"{r.kind()}: may be placed in the window; a dynamic node covers none of it")
        else:
            emit("PASS", "reservation", r.node.path, r.where(), f"{r.kind()}: keeps {fmt_all(hit)} of the window out of Linux")

    # device: a driver buffer in the window.
    phandles = phandle_map(root)
    for n in root.walk():
        raw = n.props.get("memory-region")
        if raw is None:
            continue
        if not raw or len(raw) % 4:
            raise DtError(f"{n.path} memory-region is {len(raw)} bytes, not a list of phandles")
        for (ph,) in struct.iter_unpack(">I", raw):
            target = phandles.get(ph)
            if target is None:
                raise DtError(f"{n.path} memory-region phandle 0x{ph:x} resolves to no node")
            r = by_node.get(target)
            if target in ignored:
                emit("WARN", "device", n.path, "-", f"memory-region {target.path}: Linux ignores this reservation, so the "
                     "device gets no region from it")
                continue
            if r is not None:
                hit = overlap(r.placement, wlo, whi)
                if r.dynamic and not r.alloc and not mapped:
                    hit = [(wlo, whi)]
                where, detail = r.where(), f"memory-region {r.node.path} ({r.kind()})"
            else:
                # Not a /reserved-memory child (an on-chip RAM node, say): its own reg,
                # in its parent's cells, as a bus address (no ranges translation).
                if target.parent is None:
                    raise DtError(f"{n.path} memory-region phandle 0x{ph:x} names the root node")
                spans = to_spans(reg_ranges(target, "reg", *node_cells(target.parent)), target.path)
                detail = f"memory-region {target.path} (outside /reserved-memory, reg untranslated)"
                if not spans:
                    emit("WARN", "device", n.path, "-", detail + ": the node has no reg to check")
                    continue
                hit, where = overlap(spans, wlo, whi), fmt_all(spans)
            if not hit:
                emit("PASS", "device", n.path, where, detail + ": outside the window")
            elif is_optee(n):
                emit("INFO", "device", n.path, where, detail + ": OP-TEE's own region in the window")
            else:
                fail("device", n.path, where, detail + f": a device buffer in the window at {fmt_all(hit)}")

    # coverage: is every byte of the window Linux would map kept out of its linear
    # map by a static no-map node? A /memreserve/ entry (memblock_reserve) only keeps
    # the allocator off its range: the range stays in the linear map, so it is
    # reported as an allocation reservation and covers none of the window.
    in_window = overlap(mapped, wlo, whi)
    covered = merge([s for r in reservations if r.no_map and not r.dynamic and not r.pool for s in r.static])
    for i, span in enumerate(memreserve):
        held = overlap(to_spans([span], "/memreserve/"), wlo, whi)
        if held:
            emit("INFO", "allocation", f"/memreserve/[{i}]", fmt_all(held),
                 "kept from Linux's allocator only: still in its linear map, so it covers none of the window")
    # --require-coverage (the image gate, scripts/platform-image-dt-check.sh) makes
    # both built-stage WARN coverage lines below a FAIL, the "no /memory range to
    # check" one included: the gate has no boot-time fixup or boot loader tree to
    # wait for. It changes nothing for --stage live.
    strict = require_coverage and stage == "built"
    if not mapped and stage == "live":
        fail("coverage", "-", fmt(wlo, whi), "no /memory range to check in the live tree: what Linux maps of the window is unknown")
    elif not mapped and strict:
        fail("coverage", "-", fmt(wlo, whi), "no /memory range to check, and --require-coverage wants the window covered in this tree")
    elif not mapped:
        emit("WARN", "coverage", "-", fmt(wlo, whi), "no /memory range to check; coverage is decided by the tree the boot loader passes")
    elif not in_window:
        emit("PASS", "coverage", "-", fmt(wlo, whi), "Linux's memory layout does not map the window")
    else:
        gaps = merge(subtract(in_window, covered))
        if not gaps:
            emit("PASS", "coverage", "-", fmt(wlo, whi), "every mapped byte of the window is under a no-map node")
        elif stage == "live":
            fail("coverage", "-", fmt_all(gaps), "Linux maps these parts of the window and no no-map node covers them")
        elif strict:
            fail("coverage", "-", fmt_all(gaps), "no no-map node covers these parts of the window, "
                 "and --require-coverage wants them covered in this tree")
        else:
            emit("WARN", "coverage", "-", fmt_all(gaps), "no no-map node covers these parts of the window; "
                 "the reservation is expected from a boot-time fixup (check the live tree with --stage live)")

    # INFO: the V2X window, BL31 and BL32, OP-TEE, and every reservation outside the window.
    v2lo, v2hi = V2X_BASE, V2X_END + 1
    v2x = []
    for r in reservations:
        if overlap(r.placement, v2lo, v2hi):
            v2x.append((r.node.path, r.where(), r.kind()))
    for i, span in enumerate(memreserve):
        if overlap(to_spans([span], "/memreserve/"), v2lo, v2hi):
            v2x.append((f"/memreserve/[{i}]", fmt_all(to_spans([span], "/memreserve/")), "FDT header reservation"))
    for path, rng, kind in v2x:
        emit("INFO", "v2x", path, rng, f"{kind}: in or may be placed in the V2X window patch 0003 drops ({fmt(v2lo, v2hi)})")
    if not v2x:
        emit("INFO", "v2x", "-", fmt(v2lo, v2hi), "no reservation in the V2X window patch 0003 drops")

    for label, base, size in (("bl31", lock["BL31_BASE"], lock["BL31_SIZE"]), ("bl32", lock["BL32_BASE"], lock["BL32_SIZE"])):
        lo, hi = base, base + size
        by = [r.node.path for r in reservations if r.no_map and not r.dynamic and not subtract([(lo, hi)], r.static)]
        if by:
            emit("INFO", label, ", ".join(by), fmt(lo, hi), "lock window covered by a no-map node")
        else:
            emit("INFO", label, "-", fmt(lo, hi), "lock window covered by no single no-map node")

    optee = root.find("/firmware/optee")
    if optee is not None:
        emit("INFO", "optee", optee.path, "-", "compatible " + ("/".join(strings(optee, "compatible")) or "none"))
    else:
        emit("INFO", "optee", "-", "-", "no /firmware/optee node; OP-TEE's node is expected from a boot-time fixup")

    for r in reservations:
        if not overlap(r.placement, wlo, whi) and not (r.dynamic and not r.alloc and not mapped):
            emit("INFO", "outside", r.node.path, r.where(), r.kind())
    return ok


def board_fit(root, info_path):
    """--board-fit: the live /memory size and console unit address against the
    optee-board: line of build-info.txt (docs/secure-world/board-check.md). Returns
    (ok, message). /memory is read with the root's cells (root_cells refuses a root
    without them) and a node that is not available() is not counted."""
    try:
        with open(info_path, encoding="utf-8", errors="replace") as f:
            lines = [l for l in f.read().splitlines() if l.startswith("optee-board: ")]
    except OSError as e:
        raise DtError(f"{info_path}: {e.strerror}") from None
    if not lines:
        raise DtError(f"{info_path} has no optee-board: line")
    fields = dict(kv.split("=", 1) for kv in lines[-1].split() if "=" in kv)
    ddr, uart = fields.get("ddr-size", ""), fields.get("console-uart", "")

    rac, rsc = root_cells(root)
    size = 0
    for n in root.children:
        if n.name == "memory" or n.name.startswith("memory@") or strings(n, "device_type") == ["memory"]:
            if available(n):
                size += sum(s for _, s in reg_ranges(n, "reg", rac, rsc))
    live = f"0x{size:x}"
    bad = []
    if not HEX.fullmatch(ddr):
        bad.append(f"optee-board ddr-size is '{ddr}', not a number")
    elif size != int(ddr, 16):
        bad.append(f"live /memory {live} bytes, optee-board ddr-size {ddr}")

    chosen = linux_child(root, "chosen")
    path = (strings(chosen, "stdout-path") or [""])[0] if chosen else ""
    path = path.split(":", 1)[0]
    aliases = linux_child(root, "aliases")
    if path and not path.startswith("/") and aliases is not None and path in aliases.props:
        path = (strings(aliases, path) or [""])[0]
    unit = re.search(r"@([0-9a-fA-F]+)$", path)
    console = f"0x{unit.group(1)}" if unit else ""
    if not console:
        bad.append(f"no console unit address from /chosen/stdout-path '{path}'")
    elif not HEX.fullmatch(uart):
        bad.append(f"optee-board console-uart is '{uart}', not a number")
    elif int(console, 16) != int(uart, 16):
        bad.append(f"console {console} ({path}), optee-board console-uart {uart}")
    if bad:
        return False, "FAIL board-fit: " + "; ".join(bad)
    return True, f"PASS board-fit: live /memory {live} bytes and console {console} ({path}) match the optee-board line"


def main(argv=None):
    ap = argparse.ArgumentParser(
        prog="dtb-secure-window-check.py",
        description="Check offline that a device tree keeps Linux, CMA and device buffers off the A55 secure "
        "window of secure-world/bsp.lock (docs/secure-world/linux-reservations.md). "
        "Exit 0 pass, 1 a FAIL, 2 a usage error or input that cannot be parsed.")
    src = ap.add_mutually_exclusive_group(required=True)
    src.add_argument("--dtb", metavar="FILE", help="a flattened device tree blob, FDT version 17")
    src.add_argument("--dt-dir", metavar="DIR", help="a directory laid out as /sys/firmware/devicetree/base")
    ap.add_argument("--lock", metavar="FILE", default=DEFAULT_LOCK, help="the lock to read (default secure-world/bsp.lock)")
    ap.add_argument("--window", metavar="BASE-END", help="the window, END inclusive, instead of the lock's SM_SECURE_BASE-SM_SECURE_END")
    ap.add_argument("--stage", choices=("built", "live"), default="built",
                    help="built (default): an uncovered window, or a tree with no /memory range, is WARN; live: it is FAIL")
    ap.add_argument("--board-fit", metavar="BUILD_INFO",
                    help="instead of the window check: the tree's /memory size and console unit address against "
                    "the optee-board: line of this build-info.txt (docs/secure-world/board-check.md)")
    ap.add_argument("--require-coverage", action="store_true",
                    help="in the built stage an uncovered window, or a tree with no /memory range, is FAIL "
                    "(the image gate); no effect with --stage live")
    args = ap.parse_args(argv)

    def emit(level, name, path, rng, detail):
        print(f"{level} {name}: {path} {rng} {detail}")

    if args.board_fit is not None:
        try:
            if args.dtb is not None:
                try:
                    with open(args.dtb, "rb") as f:
                        root = parse_fdt(f.read())[0]
                except OSError as e:
                    raise DtError(f"{args.dtb}: {e.strerror}") from None
            else:
                root = load_dt_dir(args.dt_dir)
            ok, message = board_fit(root, args.board_fit)
        except DtError as e:
            print(f"{PROG}: error: {e}", file=sys.stderr)
            return 2
        print(message)
        return 0 if ok else 1

    try:
        lock = read_lock(args.lock)
        if args.window is not None:
            window, window_src = parse_window(args.window), "--window"
        else:
            if lock["SM_SECURE_BASE"] > lock["SM_SECURE_END"]:
                raise DtError(f"{args.lock}: SM_SECURE_BASE is above SM_SECURE_END")
            window = (lock["SM_SECURE_BASE"], lock["SM_SECURE_END"])
            window_src = f"{os.path.relpath(args.lock, ROOT) if args.lock == DEFAULT_LOCK else args.lock} SM_SECURE_BASE-SM_SECURE_END"
        if args.dtb is not None:
            try:
                with open(args.dtb, "rb") as f:
                    data = f.read()
            except OSError as e:
                raise DtError(f"{args.dtb}: {e.strerror}") from None
            root, memreserve = parse_fdt(data)
        else:
            root, memreserve = load_dt_dir(args.dt_dir), []
        lines = []
        ok = check(root, memreserve, window, window_src, lock, args.stage, args.dtb is None,
                   lambda *a: lines.append(a), args.require_coverage)
    except DtError as e:
        print(f"{PROG}: error: {e}", file=sys.stderr)
        return 2
    for line in lines:
        emit(*line)
    print(f"SUMMARY dtb-secure-window: {'PASS' if ok else 'FAIL'}")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())

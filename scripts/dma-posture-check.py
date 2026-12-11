#!/usr/bin/env python3
"""dma-posture-check.py: check offline that the Arm SMMUv3 stays in front of the
DMA masters (PCIe hosts, the NETC bus and its ENETC functions, USB controllers).

Reads up to three inputs, each optional, at least one required:
  --dt-dir DIR            a device tree laid out as /sys/firmware/devicetree/base
                          (a directory per node, a file per property, big-endian
                          cells)
  --cmdline FILE          a kernel command line (as /proc/cmdline)
  --cmdline-string S      a kernel command line given inline
                          (without either, /chosen/bootargs from --dt-dir)
  --kconfig FILE          a kernel .config

Prints one line per check, "PASS|FAIL|INFO <check>: <detail>", then
"SUMMARY dma-posture: PASS|FAIL". Exit 0 on pass, 1 on any FAIL, 2 on a usage
error or an unreadable or malformed input.

A flattened .dtb is not read here: --dtb follows in a later slice, reusing the
FDT parser of the dtb-secure-window row. Documented in
docs/secure-world/dma-posture.md. Python 3 standard library only.
"""

import argparse
import importlib.util
import os
import re
import struct
import sys

SMMU_V3 = "arm,smmu-v3"

# The DMA master classes, matched on any string of a node's compatible.
# kind "host": a PCI host bridge; its iommu-map routes the requester IDs of the
#   functions below it (or of the devices in its slots) to the SMMU.
# kind "device": a master with its own iommus, or, under a PCI host, the host's
#   iommu-map entry for its requester ID.
# child: for a host, the class only applies when a child matches this pattern
#   (a generic ECAM bus is the NETC bus only when it carries ENETC functions).
MASTERS = (
    ("PCIe host controller", "host", r"fsl,imx[0-9a-z]+-pcie", None),
    ("NETC bus", "host", r"pci-host-ecam-generic", r"pci1131,e10[0-9a-f]|pci1131,ef00|pci1957,e100|pci1957,ef00"),
    ("ENETC function", "device", r"pci1131,e10[0-9a-f]|pci1131,ef00|pci1957,e100|pci1957,ef00", None),
    ("USB controller", "device", r"snps,dwc3|fsl,imx[0-9a-z]+-usb|chipidea,usb2", None),
)

# Kernel arguments that turn the SMMU off, into passthrough, or into lazy
# invalidation. Names are compared with '-' read as '_', as the kernel does.
def kbool(value):
    """The kernel's kstrtobool: True, False, or None for a value it refuses."""
    v = (value or "").lower()
    if v[:1] in ("y", "t", "1"):
        return True
    if v[:1] in ("n", "f", "0"):
        return False
    if v[:1] == "o" and v[1:2] in ("n", "f"):
        return v[1] == "n"
    return None


CMDLINE_FAILS = (
    ("iommu.passthrough", lambda v: kbool(v) is True,
     "the default IOMMU domain becomes passthrough: devices reach all of DRAM"),
    ("iommu", lambda v: v in ("pt", "off"),
     "the IOMMU is put in passthrough or switched off"),
    ("iommu.strict", lambda v: kbool(v) is False,
     "lazy invalidation: a device keeps reaching unmapped pages until the next flush"),
    ("arm_smmu_v3.disable_bypass", lambda v: kbool(v) is False,
     "the SMMU lets transactions from unconfigured stream IDs bypass translation"),
)

KCONFIG_LINE = re.compile(r'^CONFIG_([A-Za-z0-9_]+)=(y|m|n|-?[0-9]+|0[xX][0-9a-fA-F]+|"(?:[^"\\]|\\.)*")$')
KCONFIG_UNSET = re.compile(r"^# CONFIG_([A-Za-z0-9_]+) is not set$")


class InputError(Exception):
    """An unreadable or malformed input: exit 2."""


class Report:
    def __init__(self):
        self.failed = False

    def line(self, verdict, check, detail):
        if verdict == "FAIL":
            self.failed = True
        print(f"{verdict} {check}: {detail}")


class OpenFault(str):
    """The one dt-master fault of a PCI function named by --open-function that is a
    named open finding: only its unmapped requester ID (the requester ID is in no
    iommu-map entry). Printed as INFO open in place of FAIL and not counted in the
    exit code. Every other fault of that function still fails."""


# ---------------------------------------------------------------- device tree

class Node:
    def __init__(self, path, parent):
        self.path = path
        self.parent = parent
        self.props = {}
        self.children = []

    def strings(self, name):
        raw = self.props.get(name)
        if raw is None:
            return None
        return [s.decode("utf-8", "replace") for s in raw.rstrip(b"\0").split(b"\0")]

    def string(self, name):
        s = self.strings(name)
        return None if s is None else (s[0] if s else "")

    def cells(self, name):
        raw = self.props.get(name)
        if raw is None:
            return None
        if len(raw) % 4:
            raise InputError(f"{self.path}/{name}: {len(raw)} bytes is not a whole number of 32-bit cells")
        return list(struct.unpack(f">{len(raw) // 4}I", raw))

    def cell(self, name):
        c = self.cells(name)
        if c is None:
            return None
        if len(c) != 1:
            raise InputError(f"{self.path}/{name}: {len(c) * 4} bytes, want one 32-bit cell")
        return c[0]

    def self_enabled(self):
        status = self.string("status")
        return status is None or status in ("okay", "ok")

    def enabled(self):
        node = self
        while node is not None:
            if not node.self_enabled():
                return False
            node = node.parent
        return True

    def compatible_matches(self, pattern):
        return any(re.fullmatch(pattern, c) for c in self.strings("compatible") or [])


def load_tree(root):
    if not os.path.isdir(root):
        raise InputError(f"--dt-dir {root}: not a directory")
    nodes = {}

    def walk(directory, path, parent):
        node = Node(path, parent)
        nodes[path] = node
        try:
            entries = sorted(os.listdir(directory))
        except OSError as err:
            raise InputError(f"{directory}: {err.strerror}") from err
        for entry in entries:
            full = os.path.join(directory, entry)
            if os.path.islink(full):
                continue
            if os.path.isdir(full):
                child = walk(full, (path.rstrip("/") + "/" + entry), node)
                node.children.append(child)
            else:
                try:
                    with open(full, "rb") as f:
                        node.props[entry] = f.read()
                except OSError as err:
                    raise InputError(f"{full}: {err.strerror}") from err
        return node

    walk(root, "/", None)
    phandles = {}
    for node in nodes.values():
        for name in ("phandle", "linux,phandle"):
            value = node.cell(name)
            if value is not None:
                phandles[value] = node
    return nodes, phandles


def load_dtb(path):
    """The tree of a flattened device tree blob, as load_tree returns it.

    The FDT parser is the one scripts/dtb-secure-window-check.py carries; it is loaded from
    next to this script rather than copied.
    """
    here = os.path.dirname(os.path.abspath(__file__))
    parser_path = os.path.join(here, "dtb-secure-window-check.py")
    try:
        spec = importlib.util.spec_from_file_location("dtb_secure_window_check", parser_path)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
    except Exception as err:
        detail = err.strerror if isinstance(err, OSError) and err.strerror else err
        raise InputError(f"cannot load the FDT parser {parser_path}: {detail}") from err
    try:
        with open(path, "rb") as f:
            data = f.read()
        root, _ = module.parse_fdt(data)
    except OSError as err:
        raise InputError(f"--dtb {path}: {err.strerror}") from err
    except module.DtError as err:
        raise InputError(f"--dtb {path}: {err}") from err
    nodes = {}

    def convert(source, parent):
        node = Node(source.path, parent)
        node.props = dict(source.props)
        nodes[node.path] = node
        for child in source.children:
            node.children.append(convert(child, node))
        return node

    convert(root, None)
    phandles = {}
    for node in nodes.values():
        for name in ("phandle", "linux,phandle"):
            value = node.cell(name)
            if value is not None:
                phandles[value] = node
    return nodes, phandles


def iommu_cells(target, referrer, prop):
    n = target.cell("#iommu-cells")
    if n is None:
        raise InputError(f"{referrer.path}/{prop}: target {target.path} has no #iommu-cells")
    return n


def parse_iommus(node, phandles):
    """[(target, specifier)] from iommus; a dangling phandle is an input error."""
    cells = node.cells("iommus")
    out = []
    i = 0
    while i < len(cells):
        target = phandles.get(cells[i])
        if target is None:
            raise InputError(f"{node.path}/iommus: phandle {cells[i]:#x} resolves to no node")
        n = iommu_cells(target, node, "iommus")
        if i + 1 + n > len(cells):
            raise InputError(f"{node.path}/iommus: {len(cells) * 4} bytes, the last entry is short of {target.path}'s #iommu-cells = {n}")
        out.append((target, cells[i + 1:i + 1 + n]))
        i += 1 + n
    if not out:
        raise InputError(f"{node.path}/iommus: empty")
    return out


def parse_iommu_map(node, phandles):
    """[(rid_base, target or None, phandle, out_base, length)] from iommu-map.
    A phandle that resolves to nothing is kept as None (a FAIL, not an input
    error): the SMMUv3 binding's one specifier cell is assumed to step over it."""
    cells = node.cells("iommu-map")
    out = []
    i = 0
    while i < len(cells):
        if i + 2 > len(cells):
            raise InputError(f"{node.path}/iommu-map: {len(cells) * 4} bytes, the last entry is short")
        rid_base, ph = cells[i], cells[i + 1]
        target = phandles.get(ph)
        n = 1 if target is None else iommu_cells(target, node, "iommu-map")
        if i + 2 + n + 1 > len(cells):
            raise InputError(f"{node.path}/iommu-map: {len(cells) * 4} bytes, the last entry is short (want rid-base, phandle, {n} specifier cell(s), length)")
        out.append((rid_base, target, ph, cells[i + 2:i + 2 + n], cells[i + 2 + n]))
        i += 3 + n
    if not out:
        raise InputError(f"{node.path}/iommu-map: empty")
    return out


def classify(node):
    for label, kind, pattern, child in MASTERS:
        if not node.compatible_matches(pattern):
            continue
        if child and not any(c.compatible_matches(child) for c in node.children):
            continue
        return label, kind
    return None


def smmu_verdict(target):
    """None when target is an enabled SMMUv3, else the reason it is not."""
    if not target.compatible_matches(re.escape(SMMU_V3)):
        return f"{target.path} is not an {SMMU_V3}"
    if not target.enabled():
        return f"{target.path} ({SMMU_V3}) is disabled"
    return None


def pci_host_of(node):
    """The nearest ancestor that is a PCI bus node (device_type "pci"), or None.

    Only device_type marks a PCI bus: an ancestor that merely carries an
    iommu-map is not one, and a device under it is a platform device that
    needs iommus of its own."""
    parent = node.parent
    while parent is not None:
        if parent.props.get("device_type", b"").rstrip(b"\0") == b"pci":
            return parent
        parent = parent.parent
    return None


def check_info(node, phandles, report, label):
    if "dma-ranges" in node.props:
        report.line("INFO", "dt-master", f"{node.path} ({label}): has dma-ranges")
    regions = node.cells("memory-region") or []
    for ph in regions:
        target = phandles.get(ph)
        if target is not None and target.compatible_matches("restricted-dma-pool"):
            report.line("INFO", "dt-master", f"{node.path} ({label}): memory-region {target.path} is a restricted-dma-pool")


def check_map(node, phandles):
    """Faults of the iommu-map of node, [] when every entry goes to an enabled SMMUv3."""
    faults = []
    for rid_base, target, ph, _, length in parse_iommu_map(node, phandles):
        if target is None:
            faults.append(f"iommu-map entry at rid {rid_base:#x}: phandle {ph:#x} resolves to no node")
            continue
        why = smmu_verdict(target)
        if why:
            faults.append(f"iommu-map entry at rid {rid_base:#x}: {why}")
        if length == 0:
            faults.append(f"iommu-map entry at rid {rid_base:#x}: length 0 maps no requester ID")
    return faults


def check_function(node, host, phandles):
    """A PCI function under a host with an iommu-map: its requester ID is mapped.

    Returns (faults, unmapped): faults are the faults that always fail; unmapped
    is the fault that its requester ID is in no iommu-map entry, or None. Only
    that fault can be a named open finding (--open-function)."""
    if "iommu-map" not in host.props:
        return [f"its PCI host {host.path} has no iommu-map"], None
    reg = node.cells("reg")
    entries = parse_iommu_map(host, phandles)
    if not reg:
        return [f"no reg: its requester ID under {host.path} is unknown"], None
    mask = host.cell("iommu-map-mask")
    rid = (reg[0] >> 8) & 0xFFFF
    if mask is not None:
        rid &= mask
    for rid_base, target, ph, _, length in entries:
        if rid_base <= rid < rid_base + length:
            if target is None:
                return [f"requester ID {rid:#x}: {host.path} iommu-map phandle {ph:#x} resolves to no node"], None
            why = smmu_verdict(target)
            return ([f"requester ID {rid:#x}: {why}"] if why else []), None
    return [], f"requester ID {rid:#x} is in no {host.path} iommu-map entry"


def bus_range(host):
    """(first, last) bus number of host: bus-range, or the binding's default 0-0xff."""
    cells = host.cells("bus-range")
    if cells is None:
        return 0, 0xFF
    if len(cells) != 2 or cells[0] > cells[1] or cells[1] > 0xFF:
        raise InputError(f"{host.path}/bus-range: want two cells, first <= last <= 0xff")
    return cells[0], cells[1]


def expected_rids(host, label):
    """[(requester ID or None, what, function path or None)] that must be in host's iommu-map.

    A PCIe root complex always has its root port (device 0 function 0 on the
    first bus) and, behind the root port's link, a device 0 whose function 0
    every endpoint has. Every function the tree lists under the host (a child
    with a unit address) is expected too; the master classes among them are
    checked on their own lines. Which other functions enumerate is not known
    offline. The path is the listed function's node, None for the two the
    root complex always has."""
    first, last = bus_range(host)
    out = []
    if label == "PCIe host controller":
        out.append((first << 8, f"the root port (bus {first:#x} device 0 function 0)", None))
        if last > first:
            out.append(((first + 1) << 8, f"function 0 of the device on the root port's link (bus {first + 1:#x} device 0)", None))
    for child in host.children:
        if "@" not in child.path.rsplit("/", 1)[-1] or not child.enabled() or classify(child) is not None:
            continue
        reg = child.cells("reg")
        if not reg:
            out.append((None, f"no reg on {child.path}: its requester ID is unknown", child.path))
        else:
            out.append(((reg[0] >> 8) & 0xFFFF, child.path, child.path))
    return out


def check_coverage(host, label, phandles, open_functions=frozenset()):
    """Faults for each expected requester ID behind host that no iommu-map entry maps,
    and the requester IDs the map does translate (for an INFO line). Only the fault
    that the requester ID of a function named in open_functions is in no iommu-map
    entry is an OpenFault; its no-reg fault (requester ID unknown) still fails."""
    entries = parse_iommu_map(host, phandles)
    mask = host.cell("iommu-map-mask")
    faults = []
    for rid, what, path in expected_rids(host, label):
        if rid is None:
            # No reg: the requester ID is unknown. This fault always fails.
            faults.append(what)
            continue
        if mask is not None:
            rid &= mask
        if any(rid_base <= rid < rid_base + length for rid_base, _, _, _, length in entries):
            continue
        fault = f"requester ID {rid:#x} of {what} is in no iommu-map entry: its DMA is not translated"
        faults.append(OpenFault(fault) if path in open_functions else fault)
    spans = ", ".join(f"{b:#x}" if n == 1 else f"{b:#x}-{b + n - 1:#x}" for b, _, _, _, n in entries if n)
    masked = "" if mask is None else f" (after iommu-map-mask {mask:#x})"
    covered = (f"iommu-map maps requester IDs {spans or 'none'}{masked}; a function enumerated at another requester ID "
               f"is not translated, and which functions the board enumerates is not known offline")
    return faults, covered


def check_tree(root, report, dtb=False, open_functions=()):
    """open_functions: node paths of PCI functions whose unmapped requester ID is a
    named open finding (--open-function): only its unmapped requester ID (in no
    iommu-map entry) prints INFO open, not FAIL. Every other fault of that function
    (no iommu-map on its host, no reg, a map entry to no node or to a disabled or
    non-SMMUv3 node) still fails, as do the faults of every other node; a path that
    names no node is a FAIL."""
    nodes, phandles = load_dtb(root) if dtb else load_tree(root)
    open_set = frozenset(open_functions)
    smmus = [n for n in nodes.values() if n.compatible_matches(re.escape(SMMU_V3))]
    if not smmus:
        report.line("FAIL", "dt-smmu", f"no node is compatible with {SMMU_V3}")
    for smmu in smmus:
        if smmu.enabled():
            report.line("PASS", "dt-smmu", f"{smmu.path} ({SMMU_V3}) is enabled")
        else:
            report.line("FAIL", "dt-smmu", f"{smmu.path} ({SMMU_V3}) is disabled (status {smmu.string('status')!r} on it or a parent)")

    masters = 0
    for path in sorted(nodes):
        node = nodes[path]
        found = classify(node)
        if found is None:
            continue
        label, kind = found
        if not node.enabled():
            report.line("INFO", "dt-master", f"{path} ({label}): disabled, not checked")
            continue
        masters += 1
        check_info(node, phandles, report, label)
        faults = []
        via = None
        host = pci_host_of(node) if kind == "device" else None
        if kind == "host":
            # A host bridge issues its functions' DMA with their requester
            # IDs: only iommu-map routes those to the SMMU. iommus on the
            # host node covers no function behind it.
            # The map must also reach the requester IDs the board puts behind
            # the host, not only those of the entries it has.
            if "iommu-map" in node.props:
                faults.extend(check_map(node, phandles))
                missing, covered = check_coverage(node, label, phandles, open_set)
                faults.extend(missing)
                report.line("INFO", "dt-master", f"{path} ({label}): {covered}")
                via = "iommu-map"
            else:
                faults.append("no iommu-map: the requester IDs of the functions behind this host bridge "
                              "are not routed to the SMMU (iommus on a host bridge does not cover them)")
            if "iommus" in node.props:
                for target, _ in parse_iommus(node, phandles):
                    why = smmu_verdict(target)
                    if why:
                        faults.append(f"iommus: {why}")
        elif host is not None:
            # A function behind a PCI host is translated by its requester ID
            # in the host's iommu-map; its own iommus is not used for it.
            own, unmapped = check_function(node, host, phandles)
            faults.extend(own)
            if unmapped is not None:
                faults.append(OpenFault(unmapped) if path in open_set else unmapped)
            via = f"its requester ID in {host.path} iommu-map"
        else:
            # A platform (non-PCI) device is translated only by its own
            # iommus: the kernel's of_iommu_configure reads iommu-map only
            # for a PCI device (the host bridge's requester-ID map) or an
            # fsl-mc device, so iommu-map on a platform device routes none
            # of its DMA to the SMMU.
            if "iommus" in node.props:
                for target, _ in parse_iommus(node, phandles):
                    why = smmu_verdict(target)
                    if why:
                        faults.append(f"iommus: {why}")
                via = "iommus"
            elif "iommu-map" in node.props:
                faults.append("no iommus: iommu-map maps the requester IDs of PCI functions behind a host bridge "
                              "and translates none of a platform device's DMA")
            else:
                faults.append("no iommus: its DMA is not routed to the SMMU")
        if faults:
            for fault in faults:
                verdict = "INFO open" if isinstance(fault, OpenFault) else "FAIL"
                report.line(verdict, "dt-master", f"{path} ({label}): {fault}")
        else:
            report.line("PASS", "dt-master", f"{path} ({label}): behind an enabled {SMMU_V3} by {via}")
    for path in dict.fromkeys(open_functions):
        if path in nodes:
            continue
        name = path.rsplit("/", 1)[-1]
        alike = sorted(p for p in nodes if p.rsplit("/", 1)[-1] == name)
        hint = f"; nodes named {name}: {', '.join(alike)}" if alike else ""
        report.line("FAIL", "dt-master", f"--open-function {path}: names no node in the tree{hint}")
    if not masters:
        report.line("INFO", "dt-master", "no enabled DMA master of the listed classes (see --list-masters)")
    return nodes


# --------------------------------------------------------------- command line

def split_cmdline(text):
    """The kernel's next_arg: whitespace separates, double quotes group;
    the arguments after a bare "--" go to init and are dropped."""
    args, cur, quoted, have = [], [], False, False
    for ch in text:
        if ch == '"':
            quoted = not quoted
            have = True
            continue
        if ch.isspace() and not quoted:
            if have:
                args.append("".join(cur))
            cur, have = [], False
            continue
        cur.append(ch)
        have = True
    if quoted:
        raise InputError("kernel command line: unterminated double quote")
    if have:
        args.append("".join(cur))
    if "--" in args:
        args = args[:args.index("--")]
    return args


def cmdline_strict(text):
    """The command line's effective iommu.strict (the last one the kernel
    accepts) as True or False, or None when it sets none."""
    strict = None
    for arg in split_cmdline(text):
        name, eq, value = arg.partition("=")
        # The kernel's parameq: names are case-sensitive and only "-" and "_"
        # are equivalent, so IOMMU.STRICT=1 is not iommu.strict and sets
        # nothing (it goes to init).
        if name.replace("-", "_") == "iommu.strict" and kbool(value if eq else None) is not None:
            strict = kbool(value if eq else None)
    return strict


def check_cmdline(text, source, report):
    """Check the command line; return cmdline_strict(text)."""
    report.line("INFO", "cmdline-source", source)
    bad = 0
    for arg in split_cmdline(text):
        name, eq, value = arg.partition("=")
        key = name.replace("-", "_")
        val = value if eq else None
        for param, failing, why in CMDLINE_FAILS:
            if key == param.replace("-", "_") and failing(val):
                report.line("FAIL", "cmdline", f"{arg}: {why}")
                bad += 1
                break
        else:
            if any(word in key.lower() for word in ("iommu", "smmu", "swiotlb", "dma")):
                report.line("INFO", "cmdline", f"{arg}")
    if not bad:
        report.line("PASS", "cmdline", "no argument turns the SMMU off, into passthrough or into lazy invalidation")
    return cmdline_strict(text)


# ------------------------------------------------------------- kernel config

def load_kconfig(path):
    try:
        with open(path, encoding="utf-8") as f:
            lines = f.read().splitlines()
    except (OSError, UnicodeDecodeError) as err:
        raise InputError(f"--kconfig {path}: {err}") from err
    symbols = {}
    for number, raw in enumerate(lines, 1):
        line = raw.strip()
        if not line:
            continue
        m = KCONFIG_LINE.match(line)
        if m:
            symbols[m.group(1)] = m.group(2)
            continue
        m = KCONFIG_UNSET.match(line)
        if m:
            symbols[m.group(1)] = "n"
            continue
        if line.startswith("#"):
            continue
        raise InputError(f"--kconfig {path}:{number}: not a kernel config line: {raw!r}")
    return symbols


def kconfig_string(value):
    """The text of a quoted .config string value, or None when it is not one."""
    if value is None or len(value) < 2 or not value.startswith('"'):
        return None
    return re.sub(r'\\(.)', r'\1', value[1:-1])


COMMAND_LINE_SIZE = 2048  # arch/arm64/include/uapi/asm/setup.h


def check_kconfig(path, report, strict_arg=None, cmdline_checked=False, loader=None):
    """strict_arg: the command line's effective iommu.strict (None: unset).
    loader: the boot loader's command line text, or None when not known."""
    symbols = load_kconfig(path)

    def shown(sym):
        v = symbols.get(sym)
        return f"CONFIG_{sym}={v}" if v not in (None, "n") else f"CONFIG_{sym} is not set"

    for sym, why in (("IOMMU_SUPPORT", "no IOMMU support at all"),
                     ("ARM_SMMU_V3", "no built-in SMMUv3 driver: nothing translates DMA before modules load, if ever")):
        if symbols.get(sym) == "y":
            report.line("PASS", "kconfig", shown(sym))
        else:
            report.line("FAIL", "kconfig", f"{shown(sym)}: {why}")
    if symbols.get("IOMMU_DEFAULT_PASSTHROUGH") == "y":
        report.line("FAIL", "kconfig", "CONFIG_IOMMU_DEFAULT_PASSTHROUGH=y: the default domain is passthrough, devices reach all of DRAM")
    else:
        report.line("PASS", "kconfig", shown("IOMMU_DEFAULT_PASSTHROUGH"))
    for sym in ("IOMMU_DEFAULT_DMA_STRICT", "IOMMU_DEFAULT_DMA_LAZY", "DMA_RESTRICTED_POOL"):
        report.line("INFO", "kconfig", shown(sym))
    # The kernel starts strict only when CONFIG_IOMMU_DEFAULT_DMA_STRICT=y
    # (iommu_dma_strict in drivers/iommu/iommu.c); iommu.strict= on the command
    # line overrides that. Lazy invalidation leaves a device reaching unmapped
    # pages until the next flush, as iommu.strict=0 does (#309).
    # The built-in command line is part of the kernel's command line too.
    # CONFIG_CMDLINE_FORCE replaces the boot loader's with it. CONFIG_CMDLINE_EXTEND
    # appends " " and it to the boot loader's line in a buffer of COMMAND_LINE_SIZE
    # (early_init_dt_scan_chosen, drivers/of/fdt.c), so the joined line decides: a
    # "--" in the boot loader's line hands the built-in arguments to init, and a
    # boot loader's line that fills the buffer cuts them off. (An open quote is
    # already an input error.) With
    # the boot loader's line unknown, a built-in iommu.strict=1 is not counted.
    # Otherwise (CMDLINE_FROM_BOOTLOADER) it is used only when the boot loader
    # passes none, which this check cannot see, so there only its lazy setting
    # counts (fail closed).
    builtin = kconfig_string(symbols.get("CMDLINE"))
    if builtin:
        builtin_strict = check_cmdline(builtin, "CONFIG_CMDLINE of --kconfig", report)
        if symbols.get("CMDLINE_FORCE") == "y":
            strict_arg, cmdline_checked = builtin_strict, True
        elif symbols.get("CMDLINE_EXTEND") == "y" and loader is not None:
            joined = (loader + " " + builtin)[:COMMAND_LINE_SIZE - 1]
            strict_arg, cmdline_checked = cmdline_strict(joined), True
            if builtin_strict is not None and strict_arg is not builtin_strict:
                report.line("INFO", "cmdline-extend",
                            f"CONFIG_CMDLINE's iommu.strict does not reach the kernel: the boot loader's line "
                            f"hands it to init after \"--\", or fills the {COMMAND_LINE_SIZE}-byte buffer")
        elif builtin_strict is False:
            strict_arg, cmdline_checked = builtin_strict, True
        elif builtin_strict and symbols.get("CMDLINE_EXTEND") == "y":
            report.line("INFO", "cmdline-extend",
                        "CONFIG_CMDLINE's iommu.strict is not counted: the boot loader's line it is appended to is not checked")
    if strict_arg is not None:
        effective, why = strict_arg, f"iommu.strict={int(strict_arg)} on the command line"
    else:
        effective = symbols.get("IOMMU_DEFAULT_DMA_STRICT") == "y"
        why = shown("IOMMU_DEFAULT_DMA_STRICT") + ", " + shown("IOMMU_DEFAULT_DMA_LAZY") + (
            ", no iommu.strict on the command line" if cmdline_checked else ", no command line checked")
    if effective:
        report.line("PASS", "dma-strict", f"strict invalidation: {why}")
    else:
        report.line("FAIL", "dma-strict",
                    f"lazy invalidation is the effective default: {why}; "
                    "a device keeps reaching unmapped pages until the next flush")


# ----------------------------------------------------------------------- main

def list_masters():
    print("DMA master classes (compatible patterns, full-string regular expressions):")
    for label, kind, pattern, child in MASTERS:
        extra = f"; only with a child matching {child}" if child else ""
        print(f"  {label} [{kind}]: {pattern}{extra}")
    print(f"IOMMU: {SMMU_V3}")


def parse_args(argv):
    p = argparse.ArgumentParser(
        prog="dma-posture-check.py",
        description="Check offline that the Arm SMMUv3 stays in front of the PCIe, NETC/ENETC and USB DMA masters.",
        epilog="Exit 0 on pass, 1 on any FAIL, 2 on a usage error or unreadable input. See docs/secure-world/dma-posture.md.")
    src = p.add_mutually_exclusive_group()
    src.add_argument("--dt-dir", metavar="DIR", help="device tree laid out as /sys/firmware/devicetree/base")
    src.add_argument("--dtb", metavar="FILE", help="a flattened device tree blob, FDT version 17")
    p.add_argument("--cmdline", metavar="FILE", help="kernel command line file (as /proc/cmdline)")
    p.add_argument("--cmdline-string", metavar="S", help="kernel command line given inline")
    p.add_argument("--kconfig", metavar="FILE", help="kernel .config")
    p.add_argument("--list-masters", action="store_true", help="print the DMA master table and exit")
    p.add_argument("--open-function", metavar="PATH", action="append", default=[],
                   help="node path of a PCI function whose unmapped requester ID is a named open finding: "
                        "only its unmapped requester ID (in no iommu-map entry) prints INFO open in place of "
                        "FAIL, every other fault of it still fails; a PATH that names no node "
                        "fails (repeatable; needs --dt-dir or --dtb)")
    args = p.parse_args(argv)
    if args.list_masters:
        return args
    for path in args.open_function:
        if not path.startswith("/") or path == "/" or path.endswith("/") or "//" in path:
            p.error(f"--open-function {path!r}: not an absolute device tree node path")
    if args.open_function and args.dt_dir is None and args.dtb is None:
        p.error("--open-function needs --dt-dir or --dtb")
    if args.cmdline is not None and args.cmdline_string is not None:
        p.error("give --cmdline or --cmdline-string, not both")
    if not any(v is not None for v in (args.dt_dir, args.dtb, args.cmdline, args.cmdline_string, args.kconfig)):
        p.error("give at least one of --dt-dir, --dtb, --cmdline, --cmdline-string, --kconfig")
    return args


def main(argv):
    args = parse_args(argv)
    if args.list_masters:
        list_masters()
        return 0
    report = Report()
    try:
        if args.dtb is not None:
            nodes = check_tree(args.dtb, report, dtb=True, open_functions=args.open_function)
        elif args.dt_dir is not None:
            nodes = check_tree(args.dt_dir, report, open_functions=args.open_function)
        else:
            nodes = {}
        strict_arg, cmdline_checked, loader = None, True, None
        if args.cmdline_string is not None:
            loader = args.cmdline_string
            strict_arg = check_cmdline(loader, "--cmdline-string", report)
        elif args.cmdline is not None:
            try:
                with open(args.cmdline, encoding="utf-8") as f:
                    text = f.read()
            except (OSError, UnicodeDecodeError) as err:
                raise InputError(f"--cmdline {args.cmdline}: {err}") from err
            loader = text.rstrip("\0\n")
            strict_arg = check_cmdline(loader, f"--cmdline {args.cmdline}", report)
        elif "/chosen" in nodes and nodes["/chosen"].string("bootargs") is not None:
            loader = nodes["/chosen"].string("bootargs")
            strict_arg = check_cmdline(loader, "/chosen/bootargs of " + ("--dtb" if args.dtb is not None else "--dt-dir"), report)
        else:
            cmdline_checked = False
            report.line("INFO", "cmdline-source", "none: no --cmdline, --cmdline-string or /chosen/bootargs; the command line is not checked")
        if args.kconfig is not None:
            check_kconfig(args.kconfig, report, strict_arg, cmdline_checked, loader)
    except InputError as err:
        print(f"dma-posture-check: {err}", file=sys.stderr)
        return 2
    print(f"SUMMARY dma-posture: {'FAIL' if report.failed else 'PASS'}")
    return 1 if report.failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

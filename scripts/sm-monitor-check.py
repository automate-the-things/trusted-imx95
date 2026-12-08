#!/usr/bin/env python3
"""Check offline that a System Manager build carries the debug monitor its lock names.

Reads the build outputs of NXP's System Manager (imx-sm) only: the GNU ld link
map, the ELF32 symbol table, the raw image and the make V=1 build log. It
writes nothing and fetches nothing. docs/system-manager-config/monitor-check.md
describes each check.

Checks, each run only when its input is given:
  map-objects    monitor, gcov-dump and test objects the map shows as linked
  elf-symbols    defined symbols with the monitor, gcov-dump and test prefixes
  image-strings  monitor command names and banners in the binary
  compile-lines  monitor, gcov and test defines and objects on the compiler
                 command lines of the build log
  compile-mode   every compiler command line's -DMONITOR_MODE against the mode
  mode-agreement the evidence against the monitor mode the build is meant to have

Output lines are "PASS|FAIL|INFO <check>: <detail>", then
"SUMMARY sm-monitor: PASS|FAIL". Exit 0 on pass, 1 on any FAIL, 2 on a usage
error or an input that cannot be read.
"""

import argparse
import os
import re
import shlex
import struct
import sys

# All names below were read at imx-sm commit
# eec232878ab7dd460f5a8f3767d39dc7e9412efa (tag lf-6.18.37-2.1.0, the commit
# system-manager/sm.lock pins); docs/system-manager-config/monitor-check.md
# has the same citations.

# Objects. The build writes every object flat into build/<config>/ (Makefile
# 112-113, OUT), so the map names objects by file name, not source directory.
# - sm/utilities/monitor/Makefile 41-46: OBJS monitor.o monitor_cmds.o,
#   HW_OBJS monitor_trdc.o; included for any M other than 0 (Makefile 150-153).
MONITOR_OBJECTS = ("monitor.o", "monitor_cmds.o", "monitor_trdc.o")
# - sm/utilities/gcov_dump/Makefile 41-42: gcov_dump.o; included unless GCOV=0
#   (Makefile 143-148; sm/makefiles/gcc_cross.mak 90 sets GCOV ?= 0).
GCOV_OBJECTS = ("gcov_dump.o",)
# - sm/test/Makefile OBJS: test_*.o, included when T is set (Makefile 155-158);
#   sm/test/wrap/Makefile 40-50 and the boot, lmm, device/<SOC> and
#   boards/<BOARD> Makefiles it includes: wrap_*.o, included when TEST_MODE=1
#   (Makefile 160-164), which any M other than 0 sets (Makefile 72-76).
TEST_OBJECT_RE = re.compile(r"^(?:test|wrap)_[A-Za-z0-9_]*\.o$")

# Symbol prefixes.
# - MONITOR_: every function of sm/utilities/monitor/monitor.c,
#   monitor_cmds.c and monitor_trdc.c.
# - GCOV_: sm/utilities/gcov_dump/gcov_dump.c.
# - __wrap_: the test wrappers of sm/test/wrap (each wrap_*.c defines
#   __wrap_<function>; sm/test/wrap/lmm/Makefile 33-67 passes -Wl,--wrap).
# - TEST_: the test harness sm/boot/sm.c calls under RUN_TEST (TEST_Config).
SYMBOL_PREFIXES = (
    ("monitor", "MONITOR_"),
    ("gcov", "GCOV_"),
    ("test", "__wrap_"),
    ("test", "TEST_"),
)

# Strings. sm/utilities/monitor/monitor_cmds.c 175-242 is the command table
# (cmds[] in MONITOR_Dispatch); only its dotted names are searched, the short
# undotted ones (help, info, reset, md, ...) are words other code prints.
# sm/utilities/monitor/monitor.c 117 prints the prompt ">$ ".
# sm/boot/sm.c 116-118 prints the M=2 hint and 174-177 and 216 pass the
# monitor banner to MONITOR_Cmd.
MONITOR_STRINGS = (
    "*** SM Debug Monitor ***",
    "Press key to enter monitor mode.",
    ">$",
    "trdc.raw",
    "power.r", "power.w",
    "perf.r", "perf.w",
    "clock.reset", "clock.r", "clock.w",
    "sensor.r", "sensor.w",
    "rst.r", "rst.w",
    "volt.r", "volt.w",
    "bb.r", "bb.w",
    "cpu.r", "cpu.w",
    "ctrl.r", "ctrl.w", "ctrl.action", "ctrl.notify",
    "extctrl.r", "extctrl.w",
    "md.b", "md.w",
    "mm.b", "mm.w",
    "fuse.r", "fuse.w",
    "sfuse.r", "sfuse.w",
    "pmic.r", "pmic.w",
)

# Output sections that are not loaded into the image: an input section there
# (debug info of an object) is not linked code or data.
UNLOADED_OUTPUT = (".debug", ".comment", ".ARM.attributes", ".stab", "/DISCARD/")
MAP_HEADER = "Linker script and memory map"
LIST_MAX = 20
BOUNDARY = b"\0 \t\n\r\v\f"
SURVEY_INFO = ("the product image takes M=0 (docs/plans/379.md Q2); a build "
               "with the monitor is a development build")
KINDS = ("monitor", "gcov", "test")

# Compiler defines (make V=1 prints each command; Makefile 40-45 drops the
# @ prefix). Makefile 67-79: an M other than 0 adds -DMONITOR and sets
# TEST_MODE, which adds -DTEST_MODE (160-164); every M adds
# -DMONITOR_MODE=<M>. Makefile 47-59: a T other than NONE adds -DRUN_TEST.
# sm/makefiles/gcc_cross.mak 139-141: a GCOV other than 0 adds -DGCOV.
DEFINE_KINDS = {
    "-DMONITOR": "monitor",
    "-DTEST_MODE": "test",
    "-DRUN_TEST": "test",
    "-DGCOV": "gcov",
}
MODE_DEFINE = "-DMONITOR_MODE="


class InputError(Exception):
    """An input that cannot be read: exit 2."""


class Usage(argparse.ArgumentParser):
    """argparse with this script's exit code 2 and message prefix."""

    def error(self, message):
        self.exit(2, f"sm-monitor-check: {message}\n")


def names(items):
    """At most LIST_MAX names, then a count of the rest."""
    items = list(items)
    text = ", ".join(items[:LIST_MAX])
    if len(items) > LIST_MAX:
        text += f", and {len(items) - LIST_MAX} more"
    return text


def read_lock(path):
    """key=value lines, as scripts/sm-build.sh parses them; never sourced."""
    try:
        with open(path, encoding="utf-8") as fh:
            lines = fh.read().splitlines()
    except (OSError, UnicodeDecodeError) as err:
        raise InputError(f"lock {path}: {err}") from err
    pins = {}
    for n, line in enumerate(lines, 1):
        if line == "" or line.startswith("#"):
            continue
        m = re.match(r"^([a-z0-9_]+)=(.+)$", line)
        if not m:
            raise InputError(f"{path}:{n}: not key=value: {line}")
        pins[m.group(1)] = m.group(2)
    return pins


def object_name(field):
    """The object's file name from a map file column (archive members too)."""
    field = field.strip()
    m = re.match(r"^.*\(([^()]+)\)$", field)
    if m:
        return m.group(1)
    return os.path.basename(field)


def classify_object(name):
    if name in MONITOR_OBJECTS:
        return "monitor"
    if name in GCOV_OBJECTS:
        return "gcov"
    if TEST_OBJECT_RE.match(name):
        return "test"
    return None


def map_objects(text):
    """Objects with a non-empty input section in a loaded output section.

    Only the part after "Linker script and memory map" counts. "Discarded
    input sections" (removed by --gc-sections), the "Archive member
    included" list and the LOAD lines (every object on the command line)
    do not.
    """
    lines = text.splitlines()
    try:
        start = [line.rstrip() for line in lines].index(MAP_HEADER)
    except ValueError as err:
        raise InputError(f"no '{MAP_HEADER}' section: not a GNU ld map") from err
    full = re.compile(r"^ (\S+)\s+0x([0-9a-fA-F]+)\s+0x([0-9a-fA-F]+)\s+(\S.*)$")
    alone = re.compile(r"^ (\S+)$")
    cont = re.compile(r"^\s+0x([0-9a-fA-F]+)\s+0x([0-9a-fA-F]+)\s+(\S.*)$")
    found = {k: set() for k in KINDS}
    seen = 0
    out_sec = ""
    pending = None
    for line in lines[start + 1:]:
        if not line.strip():
            pending = None
            continue
        if not line[0].isspace():
            out_sec = line.split()[0]
            pending = None
            continue
        size = field = None
        m = full.match(line)
        if m and not m.group(1).startswith("*"):
            size, field = m.group(3), m.group(4)
        elif pending is not None and cont.match(line):
            m = cont.match(line)
            size, field = m.group(2), m.group(3)
        pending = None
        if field is None:
            m = alone.match(line)
            if m and not m.group(1).startswith("*"):
                pending = m.group(1)
            continue
        if out_sec.startswith(UNLOADED_OUTPUT) or int(size, 16) == 0:
            continue
        seen += 1
        name = object_name(field)
        kind = classify_object(name)
        if kind:
            found[kind].add(name)
    if seen == 0:
        # A truncated or interrupted map would otherwise read as "no
        # monitor objects linked", which at mode 0 is a PASS.
        raise InputError(f"no linked input sections after '{MAP_HEADER}': "
                         "truncated or empty map")
    return found, seen


def elf_symbols(data):
    """Defined symbols of an ELF32 little-endian file's symbol tables."""
    if len(data) < 52 or data[:4] != b"\x7fELF":
        raise InputError("not an ELF file")
    if data[4] != 1:
        raise InputError(f"not ELF32 (EI_CLASS {data[4]})")
    if data[5] != 1:
        raise InputError(f"not little-endian (EI_DATA {data[5]})")
    (_, _, _, _, _, shoff, _, _, _, _, shentsize, shnum,
     _) = struct.unpack_from("<HHIIIIIHHHHHH", data, 16)
    if shnum == 0 or shentsize != 40 or shoff + shnum * 40 > len(data):
        raise InputError("truncated ELF: section header table out of range")
    sections = [struct.unpack_from("<IIIIIIIIII", data, shoff + i * 40)
                for i in range(shnum)]
    symtabs = [s for s in sections if s[1] == 2]
    if not symtabs:
        raise InputError("no .symtab (stripped ELF); give the unstripped m33_image.elf")
    symbols = []
    for _, _, _, _, off, size, link, _, _, entsize in symtabs:
        if entsize != 16 or link >= shnum or off + size > len(data):
            raise InputError("truncated ELF: symbol table out of range")
        str_off, str_size = sections[link][4], sections[link][5]
        if str_off + str_size > len(data):
            raise InputError("truncated ELF: string table out of range")
        strtab = data[str_off:str_off + str_size]
        for i in range(size // 16):
            st_name, _, _, st_info, _, st_shndx = struct.unpack_from(
                "<IIIBBH", data, off + i * 16)
            if st_shndx == 0 or (st_info & 0xF) in (3, 4):
                continue  # undefined, SECTION and FILE entries
            end = strtab.find(b"\0", st_name)
            if st_name >= len(strtab) or end < 0:
                raise InputError("truncated ELF: symbol name out of range")
            symbols.append(strtab[st_name:end].decode("ascii", "replace"))
    return symbols


def symbol_evidence(symbols):
    found = {k: set() for k in KINDS}
    for sym in symbols:
        for kind, prefix in SYMBOL_PREFIXES:
            if sym.startswith(prefix):
                found[kind].add(sym)
    return found


def bounded(data, needle):
    """needle occurs with a NUL, whitespace or file edge on each side."""
    pos = data.find(needle)
    while pos >= 0:
        before = data[pos - 1] if pos > 0 else 0
        after_at = pos + len(needle)
        after = data[after_at] if after_at < len(data) else 0
        if before in BOUNDARY and after in BOUNDARY:
            return True
        pos = data.find(needle, pos + 1)
    return False


def string_evidence(data):
    found = {k: set() for k in KINDS}
    for s in MONITOR_STRINGS:
        if bounded(data, s.encode("ascii")):
            found["monitor"].add(s)
    return found


def joined_defines(words):
    """The words with each separate-word define (-D NAME) joined to the
    -DNAME form the checks match; a -D at the end of the line stays as is."""
    out = []
    at = 0
    while at < len(words):
        word = words[at]
        if word == "-D" and at + 1 < len(words):
            out.append("-D" + words[at + 1])
            at += 2
            continue
        out.append(word)
        at += 1
    return out


# -c and -o as words of a line shlex cannot split: after any whitespace (a
# tab too) or at the line start; -c also at the line end.
COMPILE_C = re.compile(r"(^|\s)-c(\s|$)")
COMPILE_O = re.compile(r"(^|\s)-o\s")


def compile_lines(text, path="build log"):
    """The compiler command lines of a make V=1 log: a line with -c and
    -o <file>.o. Returns (found, modes, count): found as the other checks
    give it (defines and object names), modes maps each line's last
    -DMONITOR_MODE value (None for none) to its count of lines. A define
    counts in either form, -DNAME or -D NAME."""
    found = {k: set() for k in KINDS}
    modes = {}
    count = 0
    for n, line in enumerate(text.splitlines(), 1):
        try:
            words = shlex.split(line)
        except ValueError as err:
            if COMPILE_C.search(line) and COMPILE_O.search(line):
                # A compile line that does not split would escape both the
                # compile-lines and the compile-mode check: fail closed. -c
                # and -o count after any whitespace and at a line edge.
                raise InputError(f"{path}: line {n}: compiler command line does "
                                 f"not parse ({err})") from err
            continue
        if "-c" not in words or "-o" not in words:
            continue
        at = words.index("-o")
        if at + 1 >= len(words) or not words[at + 1].endswith(".o"):
            continue
        count += 1
        obj = os.path.basename(words[at + 1])
        kind = classify_object(obj)
        if kind:
            found[kind].add(obj)
        value = None
        for word in joined_defines(words):
            if word.startswith(MODE_DEFINE):
                value = word[len(MODE_DEFINE):]
            name = word.split("=", 1)[0]
            if name in DEFINE_KINDS:
                found[DEFINE_KINDS[name]].add(name)
        modes[value] = modes.get(value, 0) + 1
    if count == 0:
        # A log without V=1 has no command lines and would otherwise read
        # as "no monitor define", which at mode 0 is a PASS.
        raise InputError("no compiler command lines (-c ... -o <file>.o): "
                         "not a make V=1 build log")
    return found, modes, count


def report_compile_mode(modes, mode):
    """Every compiler command line carries -DMONITOR_MODE=<mode>."""
    want = str(mode)
    other = {k: n for k, n in modes.items() if k != want}
    if not other:
        print(f"PASS compile-mode: every one of {modes.get(want, 0)} compiler command "
              f"lines has -DMONITOR_MODE={want}")
        return True
    parts = [f"{n} with {'no -DMONITOR_MODE' if k is None else MODE_DEFINE + k}"
             for k, n in sorted(other.items(), key=lambda kv: (kv[0] is None, kv[0] or ""))]
    print(f"FAIL compile-mode: mode {mode} but compiler command lines differ: "
          f"{'; '.join(parts)}")
    return False


def read_file(path, binary):
    """The file's content; a zero-byte file is an InputError, since it holds
    no evidence either way and would read as an image without monitor code."""
    try:
        with open(path, "rb" if binary else "r",
                  **({} if binary else {"encoding": "utf-8", "errors": "replace"})) as fh:
            data = fh.read()
    except OSError as err:
        raise InputError(f"{path}: {err.strerror or err}") from err
    if not data:
        raise InputError(f"{path}: empty file (0 bytes), not a build output")
    return data


def ordered(found):
    return sorted(found)


def collect(inputs):
    """Run each evidence check on its input; returns ([(check, found, note)],
    the build log's -DMONITOR_MODE counts or None without a log)."""
    results = []
    modes = None
    if inputs.get("map"):
        found, seen = map_objects(read_file(inputs["map"], False))
        results.append(("map-objects", found, f"{seen} linked input sections read"))
    if inputs.get("elf"):
        syms = elf_symbols(read_file(inputs["elf"], True))
        results.append(("elf-symbols", symbol_evidence(syms),
                        f"{len(syms)} defined symbols read"))
    if inputs.get("bin"):
        data = read_file(inputs["bin"], True)
        results.append(("image-strings", string_evidence(data), f"{len(data)} bytes read"))
    if inputs.get("log"):
        found, modes, count = compile_lines(read_file(inputs["log"], False), inputs["log"])
        results.append(("compile-lines", found, f"{count} compiler command lines read"))
    return results, modes


WHAT = {
    "map-objects": ("objects linked", "no {} object linked"),
    "elf-symbols": ("symbols defined", "no {} symbol defined"),
    "image-strings": ("strings in the image", "no {} string in the image"),
    "compile-lines": ("defines or objects compiled", "no {} define or object compiled"),
}


def report(results, mode):
    """Prints the check lines; returns True when every check passes."""
    ok = True
    for check, found, note in results:
        label, none = WHAT[check]
        hits = [k for k in KINDS if found[k]]
        if mode == 0:
            for kind in hits:
                print(f"FAIL {check}: {kind} {label}: {names(ordered(found[kind]))} "
                      f"(mode 0 carries none)")
                ok = False
            if not hits:
                print(f"PASS {check}: no monitor, gcov or test code ({note})")
            continue
        if found["monitor"]:
            print(f"PASS {check}: monitor {label}: {names(ordered(found['monitor']))}")
        else:
            print(f"INFO {check}: {none.format('monitor')} ({note})")
        for kind in ("gcov", "test"):
            if found[kind]:
                print(f"INFO {check}: {kind} {label}: {names(ordered(found[kind]))}")
    with_mon = [(c, f) for c, f, _ in results if f["monitor"]]
    without = [c for c, f, _ in results if not f["monitor"]]
    if with_mon and without:
        has = "; ".join(f"{c} finds the monitor ({names(ordered(f['monitor'])[:3])})"
                        for c, f in with_mon)
        print(f"FAIL mode-agreement: the inputs disagree: {has}; "
              f"{', '.join(without)} finds none")
        ok = False
    checks = ", ".join(c for c, _, _ in results)
    if mode == 0:
        carrying = [c for c, f, _ in results if any(f[k] for k in KINDS)]
        if carrying:
            print(f"FAIL mode-agreement: mode 0 but {', '.join(carrying)} "
                  f"show monitor or test code")
            ok = False
        else:
            print(f"PASS mode-agreement: mode 0 and no monitor or test code ({checks})")
    elif not with_mon:
        print(f"FAIL mode-agreement: mode {mode} but no input shows the monitor ({checks})")
        ok = False
    elif not without:
        print(f"PASS mode-agreement: mode {mode} and the monitor is linked ({checks})")
        print(f"INFO mode-agreement: monitor present (M={mode}); {SURVEY_INFO}")
    return ok


def parse_args(argv):
    here = os.path.dirname(os.path.abspath(__file__))
    p = Usage(
        prog="sm-monitor-check.py",
        description=__doc__.splitlines()[0],
        epilog="Give --tree DIR (an imx-sm build tree, such as SM_OUT/tree-1) or "
               "any of --map, --elf and --bin; --log adds the build log to either. "
               "Writes nothing, fetches nothing.")
    p.add_argument("--tree", metavar="DIR",
                   help="imx-sm build tree: reads build/<config>/m33_image.map, "
                        ".elf and .bin")
    p.add_argument("--map", metavar="FILE", help="GNU ld map (m33_image.map)")
    p.add_argument("--elf", metavar="FILE", help="ELF32 little-endian image (m33_image.elf)")
    p.add_argument("--bin", metavar="FILE", help="raw image (m33_image.bin)")
    p.add_argument("--log", metavar="FILE",
                   help="the build's make V=1 log (scripts/sm-build.sh's build-<n>.log); "
                        "may go with --tree")
    p.add_argument("--config", metavar="NAME",
                   help="board configuration under build/ (default: the lock's sm_config)")
    p.add_argument("--mode", type=int, choices=(0, 1, 2),
                   help="monitor mode the build is meant to have "
                        "(default: the lock's sm_monitor_mode)")
    p.add_argument("--lock", metavar="FILE",
                   default=os.path.join(here, "..", "system-manager", "sm.lock"),
                   help="lock file (default: system-manager/sm.lock)")
    args = p.parse_args(argv)
    if args.tree and (args.map or args.elf or args.bin):
        p.error("--tree excludes --map, --elf and --bin")
    if not (args.tree or args.map or args.elf or args.bin or args.log):
        p.error("give --tree DIR or at least one of --map, --elf, --bin, --log")
    return args


def resolve(args):
    """The mode and the inputs; reads the lock only for what it has to default."""
    pins = None
    mode = args.mode
    config = args.config
    if mode is None or (args.tree and config is None):
        pins = read_lock(args.lock)
    if mode is None:
        value = pins.get("sm_monitor_mode", "")
        if not re.match(r"^[0-2]$", value):
            raise InputError(f"{args.lock}: sm_monitor_mode is not 0, 1 or 2: {value!r}")
        mode = int(value)
    inputs = {"map": args.map, "elf": args.elf, "bin": args.bin, "log": args.log}
    notes = []
    if not args.log:
        notes.append("INFO compile-lines: no build log given (--log), its check skipped")
    if args.tree:
        if config is None:
            config = pins.get("sm_config", "")
            if not re.match(r"^[A-Za-z0-9_.-]+$", config):
                raise InputError(f"{args.lock}: sm_config is missing or not a name")
        if not os.path.isdir(args.tree):
            raise InputError(f"--tree {args.tree}: not a directory")
        base = os.path.join(args.tree, "build", config)
        for key in ("map", "elf", "bin"):
            path = os.path.join(base, f"m33_image.{key}")
            if os.path.isfile(path):
                inputs[key] = path
            else:
                notes.append(f"INFO tree: build/{config}/m33_image.{key} not found, "
                             f"its check skipped")
        if not any(inputs.values()):
            raise InputError(f"--tree {args.tree}: no m33_image.map, .elf or .bin "
                             f"under build/{config}")
    return mode, inputs, notes


def main(argv):
    args = parse_args(argv)
    try:
        mode, inputs, notes = resolve(args)
        results, modes = collect(inputs)
    except InputError as err:
        print(f"sm-monitor-check: {err}", file=sys.stderr)
        return 2
    for line in notes:
        print(line)
    ok = report(results, mode)
    if modes is not None:
        ok = report_compile_mode(modes, mode) and ok
    print(f"SUMMARY sm-monitor: {'PASS' if ok else 'FAIL'}")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

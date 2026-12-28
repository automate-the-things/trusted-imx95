#!/usr/bin/env python3
"""Judge a capture of scripts/sm-console-capture.sh for board step B1, B2, B4 or B6.

Usage: python3 -I scripts/sm-console-check.py --step b1|b2|b4-wdog|b4-lockup|b6
           --capture DIR [--image-out DIR] [--proof DIR]
           [--transcript FILE] [--config FILE]

Prints one line per check, "PASS|FAIL|UNKNOWN <check>: <detail>", then
"SUMMARY sm-console <step>: <verdict>". PASS needs evidence that is in the
record: a check that could not be made is UNKNOWN. The summary is FAIL when a
line is FAIL, else UNKNOWN when a line is UNKNOWN, else PASS for a route=ram
capture and OBSERVED for a route=media one.

Exit 0 PASS, 1 FAIL or UNKNOWN, 2 usage error, 3 OBSERVED.

Step b2 also reads the transcript of the monitor commands a person typed. A
damaged command or answer is UNKNOWN: nothing is repaired or guessed.

It reads files on the host only: it opens no device, sends no byte to a
console, reads no fuse and writes no file.
"""

import argparse
import importlib.util
import re
import stat
import subprocess
import sys
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parent
SECURE_WORLD_CHECK = SCRIPTS / "secure-world-bootlog-check.py"
LINUX_CHECK = SCRIPTS / "platform-image-bootlog-check.py"
MONITOR_CHECK = SCRIPTS / "sm-monitor-check.py"
SECURE_WORLD_LOCK = SCRIPTS.parent / "secure-world" / "bsp.lock"
POSTURE_CHECK = SCRIPTS / "sm-fault-posture-check.py"
PD_MAP_CHECK = SCRIPTS / "sm-pd-map-check.sh"
SM_LOCK = SCRIPTS.parent / "system-manager" / "sm.lock"
MONITOR_LIST = SCRIPTS.parent / "system-manager" / "monitor-readonly-commands.txt"
# scripts/sm-build.sh writes tree-<n>/ and the map copy side by side in its output directory.
BUILD_TREE = re.compile(r"tree-[0-9]+")
PD_MAP = Path("pd-map", "power-domains.txt")
CHILD_SECONDS = 120

STEPS = ("b1", "b2", "b4-wdog", "b4-lockup", "b6")
CAPTURE_KEYS = ("step", "route", "sm", "ap", "sm_baud", "ap_baud", "seconds",
                "start", "end", "sm_status", "ap_status")
SM_LOG = "sm-console.log"
AP_LOG = "ap-console.log"

# Step: (reason name, error id or None, cite). The reason name and error id the
# kernel prints after the reset, each with the path and line range it is read
# from at sm_commit and kernel_commit. A step without an entry is UNKNOWN.
B4_EXPECTED = {}

# (word, cite) pairs from the message strings of the image's kernel and boot
# loader at their pinned revisions, each with its path and line range. A line is
# an error line when it holds a name and an error word of the component. A
# component with an empty list is UNKNOWN.
ELE_NAMES = ()
ELE_ERRORS = ()
V2X_NAMES = ()
V2X_ERRORS = ()

ANSI = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]")
LINE = re.compile(r"[^\r\n]+")
UNCLEAN = re.compile(rb"[^\t\n\r\x1b\x20-\x7e]")
# The reset-reason line, described in a55-input-paths.md, "SM reset reason".
REASON_LINE = re.compile(r"(?:^|\s)SYS [Bb]oot reason:")
REASON = re.compile(r"(?:^|\s)SYS [Bb]oot reason: ([A-Za-z0-9_]+), origin: (-?[0-9]+), errid: (-?[0-9]+)\s*$")
CHILD_LINE = re.compile(r"(PASS|FAIL|SKIP|INFO) ([a-z0-9-]+): (.*)")
SECURE_WORLD_NEEDED = ("bl31-version", "optee-version", "optee-driver")
# Names that do not depend on the order in which devices were plugged in.
STABLE_DEVICE = re.compile(r"/dev/serial/by-(?:id|path)/[^/]+")

# What the monitor prints at the start of a line before it reads a command:
# sm/utilities/monitor/monitor.c:103-183 at sm_commit.
PROMPT = ">$ "
# The other whole lines it prints before it reads a command: sm/boot/sm.c:116-118,
# 174-177 and 216 at sm_commit.
BEFORE_PROMPT = ("Press key to enter monitor mode.", "*** SM Debug Monitor ***")
LINE_END = re.compile(r"\r\n|\r|\n")
# Never listed, with every monitor string that ends in ".w". The monitor compares
# the first word with each name of its table without regard to case and only over
# the length of that name, so a longer word that begins with a name runs it too:
# sm/utilities/monitor/monitor.c:209-225 and monitor_cmds.c:250-251 at sm_commit.
NEVER_LISTED = ("clock.reset", "ctrl.action", "ctrl.notify", "md.b", "md.w", "mm.b", "mm.w", "fuse.r", "sfuse.r")
SOURCE = r"[A-Za-z0-9_./-]+:[0-9]+-[0-9]+"
LIST_LINE = re.compile(rf"([!-~]+(?: [!-~]+)*) \| {SOURCE}(?:, {SOURCE})*")
# The answer of LM_COMMAND, in the form the header of the command list gives.
LM_COMMAND = "lm info"
LM_LINE = re.compile(r"([0-9]{3}): ([!-~](?:[ -~]*[!-~])?)( *) = (off|on|suspended|powered)(?:, err = -?[0-9]+)?( \(default\))?")
# A line of that answer whose state may be misread. It holds no prompt and no command, so check_commands accepts it.
ANSWER_LINE = re.compile(r"([0-9]{3}): [!-<>-~](?:[ -<>-~]*[!-<>-~])? * = [0-9a-z]+(?:, err = -?[0-9]+)?(?: \(default\))?")


class Unknown(Exception):
    """A check that could not be made; the text is its detail."""


def printable(text):
    """The text with every character outside 0x20 to 0x7e replaced."""
    return re.sub(r"[^\x20-\x7e]", "?", text)


def quoted(line):
    return f"'{printable(line.strip())[:200]}'"


def load_names(path, *names):
    """Names of another check script, from one load of its file, not retyped."""
    sys.dont_write_bytecode = True
    spec = importlib.util.spec_from_file_location("loaded_check", path)
    mod = importlib.util.module_from_spec(spec)
    try:
        spec.loader.exec_module(mod)
        return [getattr(mod, name) for name in names]
    except (KeyboardInterrupt, GeneratorExit):
        raise
    except BaseException as err:  # an exit at import too must not end this check with its code
        raise Unknown(f"{', '.join(names)} of scripts/{path.name} cannot be loaded: {type(err).__name__}") from None


def load_name(path, name):
    return load_names(path, name)[0]


def bl31_re():
    value = load_name(SECURE_WORLD_CHECK, "BL31_RE")
    if not isinstance(value, re.Pattern):
        raise Unknown(f"BL31_RE of scripts/{SECURE_WORLD_CHECK.name} is not a pattern")
    return value


def monitor_strings():
    value = load_name(MONITOR_CHECK, "MONITOR_STRINGS")
    if not isinstance(value, tuple) or not value or not all(isinstance(s, str) and s for s in value):
        raise Unknown(f"MONITOR_STRINGS of scripts/{MONITOR_CHECK.name} is not a list of strings")
    return value


def read_file(directory, name):
    """The bytes of a regular file of a capture; a device or pipe is not opened."""
    return read_regular(Path(directory) / name, name)


def read_regular(path, name):
    try:
        if not stat.S_ISREG(path.stat().st_mode):
            raise Unknown(f"{name} is not a regular file")
        return path.read_bytes()
    except OSError as err:
        raise Unknown(f"{name}: {err.strerror}") from None


def read_record(directory):
    """capture.txt as a dictionary, complete and with both statuses ok."""
    record = {}
    for line in read_file(directory, "capture.txt").decode("utf-8", "replace").splitlines():
        key, sep, value = line.partition("=")
        if not sep or key not in CAPTURE_KEYS:
            raise Unknown(f"capture.txt holds a line that is not of the record: {quoted(line)}")
        if key in record:
            raise Unknown(f"capture.txt holds {key}= more than once")
        record[key] = value
    for key in CAPTURE_KEYS:
        if not record.get(key, "").strip():
            raise Unknown(f"capture.txt has no {key}=")
    if record["route"] not in ("ram", "media"):
        raise Unknown(f"route={printable(record['route'])} is neither ram nor media")
    for key in ("sm_status", "ap_status"):
        if record[key] != "ok":
            raise Unknown(f"{key}={printable(record[key])}")
    return record


class Log:
    """A console log: is it clean, its text, and the start of each boot in it."""

    def __init__(self, directory, name):
        raw = read_file(directory, name)
        self.clean = not UNCLEAN.search(raw)
        self.raw = raw.decode("utf-8", "replace")
        self.text = ANSI.sub("", self.raw)

    def boots(self):
        banner = bl31_re()
        starts = []
        for line in LINE.finditer(self.text):
            starts += [line.start() + m.start() for m in banner.finditer(line.group())]
        return starts


def check_fuses(capture):
    readings = []
    for name in ("fuses-before.txt", "fuses-after.txt"):
        data = read_file(capture, name)
        if not data.strip():
            raise Unknown(f"{name} is empty")
        readings.append(data)
    if readings[0] != readings[1]:
        return "FAIL", "fuses-before.txt and fuses-after.txt differ"
    return "PASS", "fuses-before.txt and fuses-after.txt are byte-identical"


def boot_reason(boot):
    """(reason, errid, line) of a boot's SYS Boot reason line."""
    lines = [m.group() for m in LINE.finditer(boot) if REASON_LINE.search(m.group())]
    if not lines:
        raise Unknown("the boot holds no 'SYS Boot reason:' line")
    found = {m.groups() if m else None for m in map(REASON.search, lines)}
    if None in found or len(found) != 1:
        raise Unknown(f"the 'SYS Boot reason:' lines are damaged or disagree: {quoted(lines[-1])}")
    reason, _, errid = found.pop()
    return reason, int(errid), lines[-1]


def run_child(script, text, *args):
    """Run a check script on the text; (exit status, its output lines)."""
    try:
        done = subprocess.run([sys.executable, "-I", "-B", str(script), "--log", "/dev/stdin", *args],
                              input=text.encode("utf-8", "replace"), capture_output=True,
                              timeout=CHILD_SECONDS, check=False)
    except (OSError, ValueError, subprocess.TimeoutExpired) as err:
        raise Unknown(f"scripts/{script.name} did not run: {type(err).__name__}") from None
    if done.returncode not in (0, 1):
        why = done.stderr.decode("utf-8", "replace").strip().splitlines()
        raise Unknown(f"scripts/{script.name} exit {done.returncode}: {quoted(why[-1] if why else '')}")
    return done.returncode, done.stdout.decode("utf-8", "replace").splitlines()


def last_boot(ap):
    starts = ap.boots()
    if not starts:
        raise Unknown(f"{AP_LOG} holds no BL31 version banner, so no boot")
    return ap.text[starts[-1]:]


def check_system_manager(ap):
    _, _, line = boot_reason(last_boot(ap))
    return "PASS", f"the System Manager answered the kernel: {quoted(line)}"


def check_secure_world(ap):
    _, lines = run_child(SECURE_WORLD_CHECK, last_boot(ap), "--lock", str(SECURE_WORLD_LOCK))
    found = [m.groups() for m in map(CHILD_LINE.fullmatch, lines) if m]
    skipped = [name for verdict, name, _ in found if verdict == "SKIP"]
    note = f"; not judged: {', '.join(skipped)}" if skipped else ""
    failed = [f"{name}: {printable(detail)}" for verdict, name, detail in found if verdict == "FAIL"]
    if failed:
        return "FAIL", "; ".join(failed) + note
    for needed in SECURE_WORLD_NEEDED:
        verdicts = [verdict for verdict, name, _ in found if name == needed]
        if not verdicts or set(verdicts) != {"PASS"}:
            raise Unknown(f"{needed} is {verdicts[0] if verdicts else 'absent'}{note}")
    if not ap.clean:
        raise Unknown(f"{AP_LOG} is not clean: damaged bytes can hide a warning{note}")
    return "PASS", f"{', '.join(SECURE_WORLD_NEEDED)} pass{note}"


def check_linux(ap, image_out, route):
    boot = last_boot(ap)
    if not image_out:
        raise Unknown("no --image-out, so no build to compare with")
    status, lines = run_child(LINUX_CHECK, boot, f"--out={image_out}", "--route", route)
    summary = next((line for line in lines if line.startswith("SUMMARY ")), "")
    failed = [printable(line[5:]) for line in lines if line.startswith("FAIL ")]
    if status == 1 and failed and ": FAIL" in summary:
        return "FAIL", "; ".join(failed)
    if status != 0 or ": PASS" not in summary:
        raise Unknown(f"scripts/{LINUX_CHECK.name} gave no verdict, exit {status}")
    if not ap.clean:
        raise Unknown(f"{AP_LOG} is not clean: damaged bytes can hide a failure")
    return "PASS", f"scripts/{LINUX_CHECK.name} passes on route {route}"


def has_word(line, words):
    return any(re.search(rf"(?<![A-Za-z0-9]){re.escape(word)}(?![A-Za-z0-9])", line, re.IGNORECASE)
               for word, _ in words)


def check_component(ap, names, errors):
    if not names or not errors:
        raise Unknown("the script has no word list for this component")
    starts = ap.boots()
    named = [(m.start(), m.group()) for m in LINE.finditer(ap.text) if has_word(m.group(), names)]
    bad = [(at, line) for at, line in named if has_word(line, errors)]
    # The first boot loader stage prints before the BL31 banner, so with more
    # than one boot the lines before the last banner can be of either boot.
    if len(starts) > 1:
        # A line starts before the banner it holds.
        unsure = [line for at, line in bad if starts[-2] <= at + len(line) and at + len(line) <= starts[-1]]
        bad = [(at, line) for at, line in bad if at + len(line) > starts[-1]]
    else:
        unsure = []
    if bad:
        return "FAIL", f"{len(bad)} error line(s), the first: {quoted(bad[0][1])}"
    if unsure:
        raise Unknown(f"an error line before the last BL31 banner, its boot is not known: {quoted(unsure[0])}")
    if not starts:
        raise Unknown(f"{AP_LOG} holds no BL31 version banner, so no boot")
    if not ap.clean:
        raise Unknown(f"{AP_LOG} is not clean: damaged bytes can hide an error line")
    return "PASS", f"no error line; {len(named)} line(s) name the component"


def check_system_reset(ap, step):
    starts = ap.boots()
    count = f"{len(starts)} boot(s) in {AP_LOG}"
    if len(starts) < 2:
        raise Unknown(f"{count}, two are needed")
    end = starts[2] if len(starts) > 2 else len(ap.text)
    try:
        reason, errid, line = boot_reason(ap.text[starts[1]:end])
    except Unknown as err:
        raise Unknown(f"{count}; the second: {err}") from None
    if step not in B4_EXPECTED:
        raise Unknown(f"{count}; the script has no expected reason for {step}; the second boot: {quoted(line)}")
    want, want_errid, _ = B4_EXPECTED[step]
    expected = want if want_errid is None else f"{want}, errid {want_errid}"
    if reason != want or want_errid not in (None, errid):
        return "FAIL", f"{count}; the second is not after {expected}: {quoted(line)}"
    return "PASS", f"{count}; the second is after {expected}: {quoted(line)}"


def monitor_string_in(log, strings):
    return next((s for s in strings if s in log.raw or s in log.text), None)


def check_no_monitor(capture, record, proof):
    strings = monitor_strings()
    sm = Log(capture, SM_LOG)
    found = monitor_string_in(sm, strings)
    if found:
        return "FAIL", f"{SM_LOG} holds the monitor string {quoted(found)}"
    if not sm.clean:
        raise Unknown(f"{SM_LOG} is not clean: damaged bytes can hide a monitor string")
    if not Log(capture, AP_LOG).boots():
        raise Unknown(f"{AP_LOG} holds no BL31 version banner, so no boot")
    if not proof:
        raise Unknown("no --proof: a quiet log does not show that this console was the one read")
    try:
        other = read_record(proof)
        if other["step"] != "b2":
            raise Unknown(f"step={printable(other['step'])}, not b2")
        for key in ("sm", "sm_baud"):
            if other[key] != record[key]:
                raise Unknown(f"its {key}= is not the one of this capture")
        if not STABLE_DEVICE.fullmatch(record["sm"]):
            raise Unknown("sm= is not a name under /dev/serial/by-id/ or /dev/serial/by-path/, "
                          "so equal names can be two ports")
        shown = monitor_string_in(Log(proof, SM_LOG), strings)
        if not shown:
            raise Unknown(f"its {SM_LOG} holds no monitor string")
    except Unknown as err:
        raise Unknown(f"the proof does not hold: {err}") from None
    return "PASS", f"no monitor string; the proof shows {quoted(shown)} on the same console"


def check_monitor(capture):
    shown = monitor_string_in(Log(capture, SM_LOG), monitor_strings())
    if not shown:
        raise Unknown(f"{SM_LOG} holds no monitor string")
    return "PASS", f"{SM_LOG} holds the monitor string {quoted(shown)}"


def config_path(config):
    if not config:
        raise Unknown("no --config, so no configuration to compare with")
    path = Path(config).absolute()
    read_regular(path, "--config")
    return path


def run_reference(script, *command):
    try:
        done = subprocess.run(command, stdin=subprocess.DEVNULL, capture_output=True,
                              timeout=CHILD_SECONDS, check=False)
    except (OSError, ValueError, subprocess.TimeoutExpired) as err:
        raise Unknown(f"scripts/{script.name} did not run: {type(err).__name__}") from None
    if done.returncode != 0:
        raise Unknown(f"scripts/{script.name} exit {done.returncode} on --config")


def build_map(path):
    """The power-domain map of the build whose tree holds the file."""
    tree = next((parent for parent in path.resolve().parents if BUILD_TREE.fullmatch(parent.name)), None)
    if not tree:
        raise Unknown("--config is not in a tree-<n> directory of a `make system-manager` build, so no map belongs to it")
    found = tree.parent / PD_MAP
    if not found.is_file():
        raise Unknown(f"the build of --config has no {PD_MAP}: `make system-manager` writes it")
    return found


def check_reference(config):
    path = config_path(config)
    run_reference(POSTURE_CHECK, sys.executable, "-I", "-B", str(POSTURE_CHECK), "--strict",
                  "--lock", str(SM_LOCK), str(path))
    run_reference(PD_MAP_CHECK, str(PD_MAP_CHECK), str(build_map(path)), str(path))
    return "PASS", f"scripts/{POSTURE_CHECK.name} --strict and scripts/{PD_MAP_CHECK.name} pass on --config"


def never_listed():
    return tuple(name.lower() for name in (*NEVER_LISTED, *(s for s in monitor_strings() if s.endswith(".w"))))


def runs_never_listed(word, never):
    """Whether the monitor runs a never-listed command for this first word."""
    return word.lower().startswith(never)


def listed_commands():
    """The commands of the list. A list that breaks its own rules is not used."""
    commands = set()
    never = never_listed()
    text = read_regular(MONITOR_LIST, MONITOR_LIST.name).decode("utf-8", "replace")
    for line in text.split("\n"):
        if not line or line.startswith("#"):
            continue
        match = LIST_LINE.fullmatch(line)
        if not match:
            raise Unknown(f"{MONITOR_LIST.name} holds a line without a command and its source: {quoted(line)}")
        if runs_never_listed(match.group(1).split(" ")[0], never):
            raise Unknown(f"{MONITOR_LIST.name} holds a command that is never listed: {quoted(line)}")
        commands.add(match.group(1))
    if not commands:
        raise Unknown(f"{MONITOR_LIST.name} holds no command")
    return commands


class Transcript:
    """The typed commands, each with the lines of its answer, or None for an answer without a next prompt."""

    def __init__(self, transcript):
        if not transcript:
            raise Unknown("no --transcript, so no command to judge")
        raw = read_regular(Path(transcript), "--transcript")
        self.clean = b"\x1b" not in raw and not UNCLEAN.search(raw)
        self.commands = []
        self.others = []
        self.before = []  # the lines before the first prompt
        for line in LINE_END.split(raw.decode("latin-1")):
            if line.startswith(PROMPT):
                self.commands.append((line[len(PROMPT):], []))
            else:
                self.others.append(line)
                if line:
                    (self.commands[-1][1] if self.commands else self.before).append(line)
        self.answers = [lines for _, lines in self.commands]  # also the lines of an answer that is cut short
        # A prompt with nothing after it ends the last answer and is no command.
        ended = bool(self.commands) and self.commands[-1] == ("", [])
        if ended:
            self.commands.pop()
        elif self.commands:
            self.commands[-1] = (self.commands[-1][0], None)


def check_commands(transcript):
    typed = Transcript(transcript)
    never = never_listed()
    for command, _ in typed.commands:
        if runs_never_listed(next((word for word in command.split(" ") if word), ""), never):
            return "FAIL", f"a command that is never listed: {quoted(command)}"
    listed = listed_commands()
    if not typed.commands:
        raise Unknown("the transcript holds no command line")
    for command, _ in typed.commands:
        if command not in listed:
            raise Unknown(f"a command line that is not on the list: {quoted(command)}")
    # A damaged prompt or damaged bytes can hide a command.
    for line in typed.others:
        if PROMPT.strip() in line or any(runs_never_listed(word, never) for word in line.split()):
            raise Unknown(f"a prompt or a command outside a command line: {quoted(line)}")
    for line in typed.before:
        if line not in BEFORE_PROMPT:
            raise Unknown(f"a line before the first prompt that the monitor does not print: {quoted(line)}")
    if not typed.clean:
        raise Unknown("the transcript is not clean: damaged bytes can hide a command")
    # The listed command answers with rising numbers. Any other line can be a damaged command line.
    for lines in typed.answers:
        last = -1
        for line in lines:
            match = ANSWER_LINE.fullmatch(line)
            if not match or int(match.group(1)) <= last:
                raise Unknown(f"a line that is not of an answer, so a command can be hidden: {quoted(line)}")
            last = int(match.group(1))
    return "PASS", f"{len(typed.commands)} command line(s), each on the list"


def reference_lms(config):
    """The LM names of the configuration, in the order of their numbers."""
    load, expand, parse, error = load_names(POSTURE_CHECK, "load", "expand", "parse", "ConfigError")
    path = str(config_path(config))
    try:
        lms = parse(expand(load(path, path)))[0]
    except error as err:
        raise Unknown(f"--config cannot be read: {printable(str(err))}") from None
    if sorted(lms) != list(range(len(lms))) or any(lm.error or not lm.name for lm in lms.values()):
        raise Unknown("the LM lines of --config cannot be read in full")
    return [lms[index].name for index in sorted(lms)]


def lm_answer(lines):
    """The LM names of one answer of LM_COMMAND, which must parse in full."""
    if lines is None:
        raise Unknown(f"the answer of '{LM_COMMAND}' is cut short: no prompt follows it")
    found = []
    for line in lines:
        match = LM_LINE.fullmatch(line)
        if not match or int(match.group(1)) != len(found):
            raise Unknown(f"a line of the answer of '{LM_COMMAND}' does not parse: {quoted(line)}")
        found.append(match)
    names = [match.group(2) for match in found]
    # Every name is padded to the longest one, and one LM is the monitor's own.
    if len({len(m.group(2) + m.group(3)) for m in found}) != 1 or sum(1 for m in found if m.group(5)) != 1:
        raise Unknown(f"the answer of '{LM_COMMAND}' does not have the form of the list")
    return names


def check_lm_list(transcript, config):
    typed = Transcript(transcript)
    if LM_COMMAND not in listed_commands():
        raise Unknown(f"'{LM_COMMAND}' is not on the list")
    want = reference_lms(config)
    answers = [lines for command, lines in typed.commands if command == LM_COMMAND]
    if not answers:
        raise Unknown(f"the transcript holds no '{LM_COMMAND}'")
    # Each answer is judged on its own: an unreadable one does not hide another that differs.
    unread = None
    for lines in answers:
        try:
            names = lm_answer(lines)
        except Unknown as err:
            unread = unread or err
            continue
        differs = [f"LM{index} is {quoted(name)}" for index, name in enumerate(names)
                   if index >= len(want) or name != want[index]]
        if differs:
            return "FAIL", f"not the LMs of --config: {', '.join(differs)}"
        if len(names) < len(want):
            unread = unread or Unknown(f"an answer of '{LM_COMMAND}' has fewer than the {len(want)} LMs of --config")
    if unread:
        raise unread
    return "PASS", f"{len(want)} LMs with the names of --config"


def no_command_prints(what):
    raise Unknown(f"no command of system-manager/{MONITOR_LIST.name} prints {what}")


def monitor_checks(args):
    reference = []

    def check_reference_first():
        verdict = check_reference(args.config)
        reference.append(True)
        return verdict

    def compared(check, *rest):
        def run():
            if not reference:
                raise Unknown("the b2-reference line is not PASS")
            return check(*rest)
        return run

    return [
        ("b2-monitor", lambda: check_monitor(args.capture)),
        ("b2-reference", check_reference_first),
        ("b2-commands", lambda: check_commands(args.transcript)),
        ("b2-lm-list", compared(check_lm_list, args.transcript, args.config)),
        ("b2-fault-reactions", compared(no_command_prints, "the fault reactions")),
        ("b2-pd-owners", compared(no_command_prints, "the power-domain owners")),
    ]


def step_checks(args, record):
    """(name, function) of each check of the step. The record is None when it is not complete."""
    def on_ap(check, *rest):
        return lambda: check(Log(args.capture, AP_LOG), *rest)

    checks = [("fuses-unchanged", lambda: check_fuses(args.capture))]
    if args.step == "b1":
        checks += [
            ("b1-system-manager", on_ap(check_system_manager)),
            ("b1-secure-world", on_ap(check_secure_world)),
            ("b1-linux", on_ap(check_linux, args.image_out, record["route"] if record else None)),
            ("b1-ele-error", on_ap(check_component, ELE_NAMES, ELE_ERRORS)),
            ("b1-v2x-error", on_ap(check_component, V2X_NAMES, V2X_ERRORS)),
        ]
    elif args.step == "b2":
        checks += monitor_checks(args)
    elif args.step == "b6":
        checks.append(("b6-no-monitor", lambda: check_no_monitor(args.capture, record, args.proof)))
    else:
        checks.append(("b4-system-reset", on_ap(check_system_reset, args.step)))
    return checks


def main(argv):
    parser = argparse.ArgumentParser(
        prog="sm-console-check.py", allow_abbrev=False,
        description="Judge a capture of scripts/sm-console-capture.sh. Offline and read only. "
        "Exit 0 PASS, 1 FAIL or UNKNOWN, 2 usage error, 3 OBSERVED (route=media).")
    parser.add_argument("--step", required=True, choices=STEPS)
    parser.add_argument("--capture", required=True, help="the capture directory")
    parser.add_argument("--image-out", help="step b1: the image build's output directory")
    parser.add_argument("--proof", help="step b6: the capture directory of step b2")
    parser.add_argument("--transcript", help="step b2: the terminal log of the monitor commands a person typed")
    parser.add_argument("--config", help="step b2: the patched board file of a `make system-manager` build")
    args = parser.parse_args(argv)
    if not Path(args.capture).is_dir():
        parser.error("--capture is not a directory")

    verdicts = []

    def out(verdict, name, detail):
        verdicts.append(verdict)
        print(f"{verdict} {name}: {detail}")

    record = None
    try:
        record = read_record(args.capture)
        if record["step"] != args.step and (args.step, record["step"]) != ("b6", "b1"):
            wrong, record = record["step"], None
            raise Unknown(f"step={printable(wrong)}, not {args.step}")
        out("PASS", "capture", f"complete, step={record['step']}, route={record['route']}, both consoles ok")
    except Unknown as err:
        out("UNKNOWN", "capture", str(err))

    for name, check in step_checks(args, record):
        if record is None:
            out("UNKNOWN", name, "the capture line is not PASS")
            continue
        try:
            verdict, detail = check()
        except Unknown as err:
            verdict, detail = "UNKNOWN", str(err)
        out(verdict, name, detail)

    if "FAIL" in verdicts:
        summary, status = "FAIL", 1
    elif record is None or "UNKNOWN" in verdicts:
        summary, status = "UNKNOWN", 1
    elif record["route"] == "ram":
        summary, status = "PASS", 0
    else:
        summary, status = "OBSERVED", 3
    print(f"SUMMARY sm-console {args.step}: {summary}")
    return status


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

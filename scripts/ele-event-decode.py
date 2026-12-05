#!/usr/bin/env python3
"""Decode the EdgeLock enclave (ELE) event words in a captured U-Boot
`ahab_status` console log.

Offline and read only: the tool reads a console capture, it never talks to a
board. See docs/boot-container/ele-event-decode.md.

Exit status: 0 decoded; 1 a check asked for with --expect-none or --strict
failed, or U-Boot reported a get-events error; 2 the input could not be read
or holds no complete `ahab_status` output.
"""

import argparse
import os
import re
import sys

# The code tables below are data, taken from NXP's U-Boot fork at the commit
# boot-container/inputs.lock pins (uboot_commit), file
# arch/arm/mach-imx/ele_ahab.c: ele_ipc_str, ele_cmd_str, ele_ind_str,
# ele_status_str, and the CONFIG_IMX95 branch of display_life_cycle.
TABLE_SOURCE = {
    "repo": "https://github.com/nxp-imx/uboot-imx",
    "branch": "lf_v2026.04",
    "commit": "bb41975aeb4cbd153b49c9fd62da1d64cd65968d",
    "file": "arch/arm/mach-imx/ele_ahab.c",
}

# Bits 31..24: the messaging unit the request came through.
MU = {
    0x01: "MU RTD",
    0x02: "MU APD",
}

# Bits 23..16: the command that produced the event.
COMMANDS = {
    0x01: "ELE_PING_REQ",
    0x02: "ELE_FW_AUTH_REQ",
    0x04: "ELE_RESTART_RST_TIMER_REQ",
    0x21: "ELE_DUMP_DEBUG_BUFFER_REQ",
    0x87: "ELE_OEM_CNTN_AUTH_REQ",
    0x88: "ELE_VERIFY_IMAGE_REQ",
    0x89: "ELE_RELEASE_CONTAINER_REQ",
    0x91: "ELE_WRITE_SECURE_FUSE_REQ",
    0x95: "ELE_FWD_LIFECYCLE_UP_REQ",
    0x97: "ELE_READ_FUSE_REQ",
    0x9D: "ELE_GET_FW_VERSION_REQ",
    0xA0: "ELE_RET_LIFECYCLE_UP_REQ",
    0xA2: "ELE_GET_EVENTS_REQ",
    0xC3: "ELE_ENABLE_PATCH_REQ",
    0xC4: "ELE_RELEASE_RDC_REQ",
    0xC5: "ELE_GET_FW_STATUS_REQ",
    0xC6: "ELE_ENABLE_OTFAD_REQ",
    0xC7: "ELE_RESET_REQ",
    0xD0: "ELE_UPDATE_OTP_CLKDIV_REQ",
    0xD1: "ELE_POWER_DOWN_REQ",
    0xD2: "ELE_ENABLE_APC_REQ",
    0xD3: "ELE_ENABLE_RTC_REQ",
    0xD4: "ELE_DEEP_POWER_DOWN_REQ",
    0xD5: "ELE_STOP_RST_TIMER_REQ",
    0xD6: "ELE_WRITE_FUSE_REQ",
    0xD7: "ELE_RELEASE_CAAM_REQ",
    0xD8: "ELE_RESET_A35_CTX_REQ",
    0xD9: "ELE_MOVE_TO_UNSECURED_REQ",
    0xDA: "ELE_GET_INFO_REQ",
    0xDB: "ELE_ATTEST_REQ",
    0xDC: "ELE_RELEASE_PATCH_REQ",
    0xDD: "ELE_OTP_SEQ_SWITH_REQ",
}

# The boot stage a command stands for (survey §6 item 4).
STAGES = {
    0x02: "enclave firmware",
    0x87: "container header",
    0x88: "image",
    0x89: "release",
}

# Bits 15..8: the indication, why the command failed.
INDICATIONS = {
    0x0A: "ELE_ROM_PING_FAILURE_IND",
    0x1A: "ELE_FW_PING_FAILURE_IND",
    0xF0: "ELE_BAD_SIGNATURE_FAILURE_IND",
    0xF1: "ELE_BAD_HASH_FAILURE_IND",
    0xF2: "ELE_INVALID_LIFECYCLE_IND",
    0xF3: "ELE_PERMISSION_DENIED_FAILURE_IND",
    0xF4: "ELE_INVALID_MESSAGE_FAILURE_IND",
    0xF5: "ELE_BAD_VALUE_FAILURE_IND",
    0xF6: "ELE_BAD_FUSE_ID_FAILURE_IND",
    0xF7: "ELE_BAD_CONTAINER_FAILURE_IND",
    0xF8: "ELE_BAD_VERSION_FAILURE_IND",
    0xF9: "ELE_INVALID_KEY_FAILURE_IND",
    0xFA: "ELE_BAD_KEY_HASH_FAILURE_IND",
    0xFB: "ELE_NO_VALID_CONTAINER_FAILURE_IND",
    0xFC: "ELE_BAD_CERTIFICATE_FAILURE_IND",
    0xFD: "ELE_BAD_UID_FAILURE_IND",
    0xFE: "ELE_BAD_MONOTONIC_COUNTER_FAILURE_IND",
    0xE0: "ELE_MUST_SIGNED_FAILURE_IND",
    0xEE: "ELE_NO_AUTHENTICATION_FAILURE_IND",
    0xEF: "ELE_BAD_SRK_SET_FAILURE_IND",
    0xA6: "ELE_UNALIGNED_PAYLOAD_FAILURE_IND",
    0xA7: "ELE_WRONG_SIZE_FAILURE_IND",
    0xA8: "ELE_ENCRYPTION_FAILURE_IND",
    0xA9: "ELE_DECRYPTION_FAILURE_IND",
    0xAA: "ELE_OTP_PROGFAIL_FAILURE_IND",
    0xAB: "ELE_OTP_LOCKED_FAILURE_IND",
    0xAD: "ELE_OTP_INVALID_IDX_FAILURE_IND",
    0xB0: "ELE_TIME_OUT_FAILURE_IND",
    0xB1: "ELE_BAD_PAYLOAD_FAILURE_IND",
    0xB4: "ELE_WRONG_ADDRESS_FAILURE_IND",
    0xB5: "ELE_DMA_FAILURE_IND",
    0xB6: "ELE_DISABLED_FEATURE_FAILURE_IND",
    0xB7: "ELE_MUST_ATTEST_FAILURE_IND",
    0xB8: "ELE_RNG_NOT_STARTED_FAILURE_IND",
    0xB9: "ELE_CRC_ERROR_IND",
    0xBB: "ELE_AUTH_SKIPPED_OR_FAILED_FAILURE_IND",
    0xBC: "ELE_INCONSISTENT_PAR_FAILURE_IND",
    0xBD: "ELE_RNG_INST_FAILURE_FAILURE_IND",
    0xBE: "ELE_LOCKED_REG_FAILURE_IND",
    0xBF: "ELE_BAD_ID_FAILURE_IND",
    0xC0: "ELE_INVALID_OPERATION_FAILURE_IND",
    0xC1: "ELE_NON_SECURE_STATE_FAILURE_IND",
    0xC2: "ELE_MSG_TRUNCATED_IND",
    0xC3: "ELE_BAD_IMAGE_NUM_FAILURE_IND",
    0xC4: "ELE_BAD_IMAGE_ADDR_FAILURE_IND",
    0xC5: "ELE_BAD_IMAGE_PARAM_FAILURE_IND",
    0xC6: "ELE_BAD_IMAGE_TYPE_FAILURE_IND",
    0xD0: "ELE_CORRUPTED_SRK_FAILURE_IND",
    0xD1: "ELE_OUT_OF_MEMORY_IND",
    0xCF: "ELE_CSTM_FAILURE_IND",
    0xCE: "ELE_OLD_VERSION_FAILURE_IND",
    0xCD: "ELE_WRONG_BOOT_MODE_FAILURE_IND",
    0xCB: "ELE_APC_ALREADY_ENABLED_FAILURE_IND",
    0xCC: "ELE_RTC_ALREADY_ENABLED_FAILURE_IND",
    0xFF: "ELE_ABORT_IND",
}

# Secure boot groups of the indications (survey §6 item 3). A known code in
# none of these groups is "other".
GROUPS = {
    "signature-key": (0xF0, 0xF9, 0xFA, 0xFC, 0xEF, 0xD0),
    "content": (0xF1, 0xF7, 0xFB, 0xC3, 0xC4, 0xC5, 0xC6, 0xE0, 0xB9),
    "rollback": (0xF8, 0xCE, 0xFE),
    "policy": (0xF2, 0xF3, 0xFD, 0xCD, 0xEE, 0xBB),
}

# Bits 7..0: the status.
STATUS = {
    0xD6: "ELE_SUCCESS_IND",
    0x29: "ELE_FAILURE_IND",
}

# The i.MX 95 life-cycle encoding (the CONFIG_IMX95 branch of
# display_life_cycle). U-Boot masks the fuse word with 0x3ff before printing,
# which hides 0x400 (bricked); this tool masks with 0x7ff so that a value
# carrying bit 10 is still decoded.
LIFECYCLE_MASK = 0x7FF
LIFECYCLES = {
    0x001: "BLANK",
    0x002: "FAB Default",
    0x004: "FAB",
    0x008: "NXP Provisioned",
    0x010: "OEM Open",
    0x020: "OEM secure world closed",
    0x040: "OEM closed",
    0x080: "OEM Locked",
    0x100: "Field Return OEM",
    0x200: "Field Return NXP",
    0x400: "BRICKED",
}

# U-Boot asks the enclave for at most this many events (AHAB_MAX_EVENTS).
MAX_EVENTS = 8

ANSI = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]")
LIFECYCLE_RE = re.compile(r"Lifecycle:\s*0x([0-9A-Fa-f]{1,8})\b")
EVENT_RE = re.compile(r"^\s*0x([0-9A-Fa-f]{8})\s*$")
NO_EVENTS_RE = re.compile(r"No Events Found!")
ERROR_RE = re.compile(r"Get ELE EVENTS error\s*(-?\d+)")
PROMPT_RE = re.compile(r"^\s*(=>|u-boot=>)")


class InputError(Exception):
    pass


def read_text(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as fh:
            text = fh.read()
    except OSError as err:
        raise InputError(f"log: {err}") from err
    if not text.strip():
        raise InputError(f"log: {path} is empty")
    return [ANSI.sub("", line).rstrip("\r") for line in text.splitlines()]


def parse_hex(token, what):
    try:
        value = int(token, 16)
    except ValueError:
        raise InputError(f"{what}: '{token}' is not a hex number") from None
    if not 0 <= value <= 0xFFFFFFFF:
        raise InputError(f"{what}: '{token}' is not a 32-bit value")
    return value


def read_words(lifecycle, words, stdin):
    """Build one run from a life-cycle value and event words given directly.

    A word '-' reads whitespace-separated words from standard input. A
    life cycle '-' reads everything from standard input: the first token is
    the life-cycle value, the rest are event words.
    """
    if lifecycle == "-" and "-" in words:
        raise InputError("standard input given twice")
    tokens = []
    if lifecycle == "-":
        tokens = stdin.read().split()
        if not tokens:
            raise InputError("life cycle: standard input is empty")
        lifecycle = tokens.pop(0)
    for word in words:
        if word == "-":
            tokens.extend(stdin.read().split())
        else:
            tokens.append(word)
    events = [parse_hex(token, "event word") for token in tokens]
    return {"lifecycle": parse_hex(lifecycle, "life cycle"), "events": events,
            "empty": not events, "error": None, "closed": True,
            "source": "no event words given"}


def read_lock_commit(path):
    try:
        with open(path, encoding="utf-8") as fh:
            for line in fh:
                if line.startswith("uboot_commit="):
                    return line.split("=", 1)[1].strip()
    except OSError:
        return None
    return None


def parse_runs(lines):
    """Split the log into `ahab_status` runs, each starting at a Lifecycle line."""
    runs = []
    run = None
    for line in lines:
        m = LIFECYCLE_RE.search(line)
        if m:
            run = {"lifecycle": int(m.group(1), 16), "events": [],
                   "empty": False, "error": None, "closed": False}
            runs.append(run)
            continue
        if run is None or run["closed"]:
            continue
        if PROMPT_RE.match(line):
            run["closed"] = True
            continue
        if NO_EVENTS_RE.search(line):
            run["empty"] = True
            continue
        m = ERROR_RE.search(line)
        if m:
            run["error"] = int(m.group(1))
            continue
        m = EVENT_RE.match(line)
        if m:
            run["events"].append(int(m.group(1), 16))
    return runs


def group_of(ind):
    for name, codes in GROUPS.items():
        if ind in codes:
            return name
    return "other" if ind in INDICATIONS else "unknown"


def name_or_raw(table, code):
    name = table.get(code)
    return name if name else f"UNKNOWN(0x{code:02X})"


def decode_event(word):
    mu = (word >> 24) & 0xFF
    cmd = (word >> 16) & 0xFF
    ind = (word >> 8) & 0xFF
    sta = word & 0xFF
    unknown = []
    for field, table, code in (("mu", MU, mu), ("cmd", COMMANDS, cmd),
                               ("ind", INDICATIONS, ind), ("status", STATUS, sta)):
        if code not in table:
            unknown.append(f"{field}=0x{code:02X}")
    cmd_text = name_or_raw(COMMANDS, cmd)
    if cmd in STAGES:
        cmd_text += f" ({STAGES[cmd]})"
    group = group_of(ind)
    text = (f"0x{word:08X} mu=0x{mu:02X} {name_or_raw(MU, mu)}"
            f" | cmd=0x{cmd:02X} {cmd_text}"
            f" | ind=0x{ind:02X} {name_or_raw(INDICATIONS, ind)} [{group}]"
            f" | status=0x{sta:02X} {name_or_raw(STATUS, sta)}")
    return text, group, unknown


def decode_lifecycle(raw):
    value = raw & LIFECYCLE_MASK
    name = LIFECYCLES.get(value)
    if name:
        return value, name, True
    return value, f"UNKNOWN(0x{value:03X})", False


def main(argv):
    here = os.path.dirname(os.path.abspath(__file__))
    parser = argparse.ArgumentParser(
        prog="ele-event-decode.py",
        description="Decode EdgeLock enclave event words and a life-cycle value: "
        "from a captured U-Boot 'ahab_status' console log (--log), or given as "
        "arguments or on standard input (--lifecycle). Offline and read only.")
    parser.add_argument("--log",
                        help="a console capture holding 'ahab_status' output")
    parser.add_argument("--lifecycle", metavar="VALUE",
                        help="the life-cycle value (hex); the event words follow as "
                        "arguments, or '-' reads them from standard input")
    parser.add_argument("words", nargs="*", metavar="WORD",
                        help="event words (hex), with --lifecycle; '-' reads "
                        "whitespace-separated words from standard input")
    parser.add_argument("--lock",
                        default=os.path.join(here, "..", "boot-container", "inputs.lock"),
                        help="lock file whose uboot_commit the tables must match "
                        "(default: boot-container/inputs.lock)")
    parser.add_argument("--expect-none", action="store_true",
                        help="fail unless the last run reports no events")
    parser.add_argument("--strict", action="store_true",
                        help="fail on any event and on any code the tables do not know")
    args = parser.parse_args(argv)

    if (args.log is None) == (args.lifecycle is None):
        print("ele-event-decode: give either --log or --lifecycle", file=sys.stderr)
        return 2
    if args.log is not None and args.words:
        print("ele-event-decode: event words go with --lifecycle, not --log",
              file=sys.stderr)
        return 2

    lines = None
    if args.log is not None:
        try:
            lines = read_text(args.log)
        except InputError as err:
            print(f"ele-event-decode: {err}", file=sys.stderr)
            return 2
    else:
        try:
            given = read_words(args.lifecycle, args.words, sys.stdin)
        except InputError as err:
            print(f"ele-event-decode: {err}", file=sys.stderr)
            return 2

    drift = None
    pinned = read_lock_commit(args.lock)
    if pinned is None:
        print(f"WARN tables: cannot read uboot_commit from {args.lock}")
    elif pinned != TABLE_SOURCE["commit"]:
        drift = (f"tables taken from U-Boot {TABLE_SOURCE['commit'][:12]}, "
                 f"the lock pins {pinned[:12]}")
        print(f"WARN tables: taken from U-Boot {TABLE_SOURCE['commit'][:12]}, "
              f"the lock pins {pinned[:12]}; check the tables against it")

    runs = parse_runs(lines) if lines is not None else [given]
    if not runs:
        print("ele-event-decode: no 'ahab_status' output (no Lifecycle line) in the log",
              file=sys.stderr)
        return 2

    failures = []
    unknown_all = []
    for number, run in enumerate(runs, 1):
        value, name, known = decode_lifecycle(run["lifecycle"])
        print(f"LIFECYCLE run {number}: raw=0x{run['lifecycle']:08X} "
              f"value=0x{value:03X} {name}")
        if not known:
            unknown_all.append(f"run {number} lifecycle=0x{value:03X}")
            if value == 0:
                print(f"NOTE run {number}: U-Boot masks the life cycle with 0x3ff; "
                      "a printed 0 can hide 0x400 (BRICKED)")
        if run["error"] is not None:
            print(f"ERROR run {number}: U-Boot reported get-events error {run['error']}")
        elif run["empty"] and not run["events"]:
            why = (run["source"] if "source" in run
                   else "U-Boot printed 'No Events Found!'")
            print(f"EVENTS run {number}: none ({why})")
        elif run["events"]:
            for index, word in enumerate(run["events"], 1):
                text, _, unknown = decode_event(word)
                print(f"EVENT run {number} #{index}: {text}")
                unknown_all.extend(f"run {number} #{index} {u}" for u in unknown)
            if len(run["events"]) > MAX_EVENTS:
                print(f"NOTE run {number}: {len(run['events'])} event words, more than "
                      f"U-Boot's {MAX_EVENTS}; the capture may mix output")
        else:
            print(f"INCOMPLETE run {number}: no event words, no 'No Events Found!' "
                  "and no error line")

    # The enclave keeps events since the last power cycle, so the last run is
    # the full picture; the verdict is taken from it.
    last = runs[-1]
    if last["error"] is not None:
        failures.append(f"get-events error {last['error']}")
    elif not last["events"] and not last["empty"]:
        print(f"SUMMARY ele-event-decode: INCOMPLETE; run {len(runs)} of {len(runs)} "
              "has no events section", file=sys.stdout)
        return 2
    if args.expect_none and last["events"]:
        failures.append(f"{len(last['events'])} event(s) where none were expected")
    if args.strict and last["events"]:
        failures.append(f"{len(last['events'])} event(s) under --strict")
    if args.strict and drift:
        failures.append(drift)
    if args.strict and unknown_all:
        failures.append("unknown codes: " + ", ".join(unknown_all))

    _, lc_name, _ = decode_lifecycle(last["lifecycle"])
    if last["error"] is not None:
        events = "error"
    elif last["events"]:
        events = str(len(last["events"]))
    else:
        events = "none"
    line = (f"SUMMARY ele-event-decode: {'FAIL' if failures else 'OK'}; "
            f"runs={len(runs)}; lifecycle={lc_name}; events={events}; "
            f"unknown={len(unknown_all)}")
    if failures:
        line += "; " + "; ".join(failures)
    print(line)
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

# hsm-self-defence: the Cortex-A55 tamper detector

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-23
> Conflicts with this document are defects. Fix them here first.

The detector is tested on the host only; nothing here was run on a board. Its parts are:

| Part | Source in `hsm-self-defence/a55/` | Test |
|------|-----------------------------------|------|
| the parser library | `detector.c`, `detector.h` | `test/hsd_a55_detector_test.sh` |
| the input reader | `reader.c`, `reader.h` | `test/hsd_a55_reader_test.sh` |
| the command `hsd-a55-detect` | `detector_main.c` | `test/hsd_a55_detect_test.sh` |
| the snapshot collector | `detector-collect.sh` | `test/hsd_a55_collect_test.sh` |

The flags and exit codes of every command are also in [cli.md](cli.md).

The design is the [A55 self-defence design note](a55-self-defence-design.md): the A55 is
a **witness**, not the root of trust. The detector follows it. It turns the raw text of
each A55 input into one fixed record of **observations**. It holds no verdict, takes no
key action, and nothing in it deletes or zeroises anything. Only the SM reset reason and the
watchdog status may feed a rung of the design's response ladder above "log only".

## What the detector is, and what it is not

- The detector is a portable C99 library with no device access: the caller passes in the
  text it read for each input (or nothing, for an input it does not have; the reader
  then marks a fault `unreadable`, see [The reader](#the-reader)). No
  allocation, bounded buffers, ASCII only, no `<ctype.h>` and no `strtol`, so nothing
  depends on the locale.
- The reader (see [The reader](#the-reader)) reads each input's file under a root
  directory into caller-owned buffers for the detector. It opens files read-only and
  writes nothing.
- The command runs the reader and the detector once and writes the record to one local
  file with one summary line on stderr: rung 1 of the design's response ladder ("log
  only"). The collector writes the three snapshot files the reader reads.
- An opt-in platform-image recipe and a boot unit run the collector and the command once
  at boot (see [The image recipe](#the-image-recipe)); no image installs them by default.
- There is no daemon and no channel to the M7 or go-xkms; which channel to use is an
  [open question of the design](a55-self-defence-design.md#open-questions). No Makefile target builds it into an image (the capture targets of
  [Capturing a board](#capturing-a-board) build it on the host only); build files may
  name the detector's and the reader's sources but no other `hsm-self-defence` source
  (`make hsm-self-defence-check`).
- The M7-facing tamper-event parser and quarantine state machine in the same directory
  ([tamper-response note](a55-tamper-response-design.md)) are separate, and no image
  contains them.

## States and trust levels

Every field has a state:

- `absent`: the caller had no text for the input.
- `present`: the text matches the grammar below; the values are recorded.
- `malformed`: text was given but does not match the grammar. Nothing is guessed: a
  malformed field carries no value.
- `unreadable`: the reader could not read the input (a fault, see
  [The reader](#the-reader)); the field carries no value. Set by the reader's
  `hsd_reader_mark_faults`, never by the parsers.

One rule holds at every layer: an input is absent only when an explicit existence test
says so (`ENOENT` or `ENOTDIR` from the reader's open, `test -e`, `test -d` or
`command -v` on the board, and for the case-open line `gpioget`'s own answer for an
unknown line name); any other failure to read it is a fault and a `FAIL`. The
capture script records it as `fault`, the collector exits 1 and so fails the boot unit,
the reader marks it `unreadable` and the command exits 3, and the capture check prints a
`FAIL` line. The collector leaves no snapshot of an input it could not read, so run
`hsd-a55-detect` only after the collector exits 0, as the boot unit does: after a fault it
would record that input as `absent`.

Every field carries the trust level of its row in the design's inputs table:

- `sm-reported`: the System Manager produced the value and the A55 kernel only relays
  it. A compromised A55 can hide it but not change what the SM recorded.
- `a55-self-reported`: a kernel or process on the A55 produced it; a compromised A55 can
  forge or suppress it.

## Inputs and their grammar

A *line* is the text up to a newline (`\n`), without it. No line longer than
`HSD_LINE_MAX` (512) bytes is accepted. Single-value inputs may end with one newline.

| Input | Caller passes | Trust | Grammar |
|-------|---------------|-------|---------|
| SM reset reason | the kernel log of the current boot | `sm-reported` | see below |
| Watchdog boot status | the watchdog's `bootstatus` sysfs file | `a55-self-reported` | decimal, 0 to 4294967295 |
| ELE `timeout_count` | `ele_stats/timeout_count` | `a55-self-reported` | decimal, 0 to 4294967295 |
| ELE `recovery_count` | `ele_stats/recovery_count` | `a55-self-reported` | decimal, 0 to 4294967295 |
| ELE `circuit_breaker_state` | `ele_stats/circuit_breaker_state` | `a55-self-reported` | `open` or `closed`; a number is malformed |
| dm-verity status | the output of `dmsetup status` | `a55-self-reported` | see below |
| Lockdown mode | `/sys/kernel/security/lockdown` | `a55-self-reported` | see below |
| Case-open switch | the switch GPIO line's value file | `a55-self-reported` | `0` or `1` |

**Input bounds.** Each input has a whole-text bound: `HSD_VALUE_TEXT_MAX` (513 bytes,
one line plus its newline) for the single-value inputs, `HSD_KERNEL_LOG_MAX` (262144
bytes) for the kernel log and `HSD_DMSETUP_MAX` (65536 bytes) for `dmsetup status`.
Text over its bound is malformed (for the kernel log, all four reset-reason slots): it
is never cut and parsed in part, since the cut-off part could hold a line that changes
the answer.

**Decimal values.** One or more ASCII digits and nothing else: no sign, no spaces, no
`0x`, no second newline, no carriage return. A value above the range is malformed. The
watchdog value is recorded raw; the "card reset" flag of the Linux watchdog interface is
a bit in it and is not decoded here.

**SM reset reason.** The SM misc driver prints the boot and the shutdown reason once at
probe. The detector looks for lines containing

    <scope> <kind> reason: <name>, origin: <int>, errid: <int>

Every ` reason: ` of a line is read, from left to right: the two words before it are taken as
`<scope>` and `<kind>`. A timestamp or driver prefix before `<scope>`
is allowed. `<scope>` is `SYS` or `LM` preceded by a space or the line start, `<kind>` is `Boot` or `Shutdown` in any
ASCII case, `<name>` is 1 to 31 of `[A-Za-z0-9_]`, and each `<int>` is a decimal with an
optional minus sign within the 32-bit signed range (`-1` is the driver's "not valid").
The text after `errid` must end the line. This gives four slots: `sm.sys_boot`,
`sm.sys_shutdown`, `sm.lm_boot` and `sm.lm_shutdown`.

- A line whose `<kind> reason: ` is not preceded by a known scope makes both slots of
  that kind malformed: it is not assigned to a scope by guess.
- A slot's line that does not match, or is longer than `HSD_LINE_MAX`, makes the slot
  malformed. A ` reason: ` that does not follow the word `boot` or `shutdown` (any case)
  is skipped, and so is a line without one, whatever its length.
- A repeat of the same slot with equal values is fine; a repeat that disagrees makes it
  malformed, and a malformed slot stays malformed. The caller passes one boot's log.

**dm-verity status.** Each line is `[<name>: ]<start> <length> <type>[ <params>]`, with
`<start>` and `<length>` 64-bit decimals and single spaces. For `<type>` `verity` the
params are `V` (verified) or `C` (corruption seen). One more decimal after the letter is
accepted and not recorded; the pinned kernel prints the letter only. Other target types are listed and
skipped. `No devices found` as the only line means no targets. An empty input, an empty
line or anything else is malformed. The record keeps the number of verity targets and how
many of them show `C`.

**Lockdown.** One line of tokens separated by single spaces; each token is `none`,
`integrity` or `confidentiality`, and exactly one is in square brackets: that is the
mode. An unknown token, a repeated token, two bracketed tokens, none bracketed, or any
other spacing is malformed.

**Case-open switch.** Tamper stage 1: a switch on a free SoC
GPIO of the board's expansion header, read by Linux on the A55. The input is the line's
value as one ASCII `0` or `1`, optionally followed by one newline; anything else (`2`,
an empty file, two lines, a carriage return, a space) is malformed. The record keeps the
raw level only (`case_switch.level`). Which level means "case open" depends on the
wiring ([case-switch.md](case-switch.md#polarity)); nothing in the detector reads the level as open or closed.

## The reader

`hsd_read_inputs(cfg, out, buf)` fills `struct hsd_inputs` from files under a root
directory. `struct hsd_reader_config` names the root and one path per input, relative to
the root; `struct hsd_reader_buffers` is the caller's storage (each buffer holds its
input's bound + 1 bytes, about 330 KiB in all, so give it static storage) and also
receives a status per input. `HSD_READER_CONFIG_DEFAULT` is the default config:

| Input | Default path (root `/`) | Note |
|-------|-------------------------|------|
| Kernel log | `run/hsd-a55/kernel-log` | a snapshot of the current boot's log, written by a collector |
| Watchdog boot status | `sys/class/watchdog/watchdog0/bootstatus` | |
| ELE counters | `hsd-a55-placeholder/ele_stats/<counter>` | **placeholder**: the expected path is in [a55-input-paths.md](a55-input-paths.md#ele-counters) and was not seen on a board |
| dm-verity status | `run/hsd-a55/dmsetup-status` | `dmsetup status` output, written by a collector |
| Lockdown mode | `sys/kernel/security/lockdown` | |
| Case-open switch | `run/hsd-a55/case-switch` | the level of the line named `case-open`, written by a collector |

The placeholder names a directory that is not on the platform image, so the ELE
counters read as absent until the real board path is set. The reader runs no command:
the kernel log, the `dmsetup status` output and the case-open level are files the
collector writes; until it runs they are absent too.

Rules:

- The root is opened as a directory; each path is opened with `openat` on it, with
  `O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK`. A path that is NULL, empty, absolute
  or has a `..` component is refused without being opened.
- A symlink as the last path component is refused (`O_NOFOLLOW`). Directories along the
  path may be symlinks, since sysfs class directories are; the root is trusted to be the
  A55's real filesystem, and a compromised A55 can forge any of these inputs anyway.
- Only a regular file is read; a directory, FIFO or device is refused (`O_NONBLOCK` keeps
  a FIFO from stalling the open).
- At most the input's bound + 1 bytes are read, so a file over the bound reaches the
  detector over the bound and is malformed, never silently truncated.
- Only a missing file is absent: the open failing with `ENOENT` or `ENOTDIR` is the
  existence test. Every other failure is a fault, never absent: `unreadable` (an open,
  `fstat` or read error, `EIO` included), `symlink`, `not-regular`, `bad-path` and
  `no-root`. The per-input status says which (`ok`, `missing`, or one of these). The
  return value is the number of inputs read when no input is a fault, else -1 (the root
  not opened included). `hsd_reader_mark_faults` then sets the faulted input's fields
  to `unreadable` in the record, and the command exits 3.
- No exec, no allocation, no writes. POSIX C99 (`_POSIX_C_SOURCE 200809L`).

`test/hsd_a55_reader_test.sh` builds a fake root tree in a temp dir and covers every
input present (fake tree to reader to detector to the golden record below), missing,
unreadable (mode 000; skipped, with a message, when run as root), overlong, malformed, a
symlink, `..` and absolute paths, a directory and a FIFO, and the case switch at `0`,
`1`, `2` and empty, and read by the default configuration from
`run/hsd-a55/case-switch`. For every input and every fault status it checks that the
record marks exactly that input's fields `unreadable`, and that `missing` stays `absent`.
Two mutants of `reader.c`, one without `O_NOFOLLOW` and one reading only the bound, must
fail it.

## The command and the collector

**`hsd-a55-detect`** (`hsm-self-defence/a55/detector_main.c`, built with `reader.c` and
`detector.c`):

    hsd-a55-detect [--root DIR] [--set INPUT=RELPATH]... [--out PATH]

- `--root DIR` (default `/`): the reader's root. An empty DIR is a usage error.
  `--root` and `--out` may each be given once.
- `--set INPUT=RELPATH`, repeatable: replaces the default path of one input, so the board
  configuration can point the placeholder (the ELE counters) or any other input at real files
  without a rebuild. `INPUT` is the reader's input name: `kernel-log`, `watchdog-bootstatus`,
  `ele-timeout-count`, `ele-recovery-count`, `ele-circuit-breaker-state`,
  `dmsetup-status`, `lockdown`, `case-switch` (`hsd_reader_input_name`). An unknown
  input, a second `--set` of the same input, or a path the reader would refuse (empty,
  absolute, a `..` component) is a usage error.
- `--out PATH` (default `/run/hsd-a55/record`): the record text (see
  [Record format](#record-format)). PATH has to name a file; a file name of 256 bytes or
  more is a usage error. The temp file's name is 6 bytes plus the digits of the process ID
  longer, so keep the name to 242 bytes: a longer one can fail with exit 2.
  It is written atomically: the parent directory is
  opened with `O_NOFOLLOW` and must exist (the command creates no directory), a temp file
  is created in it with `O_CREAT | O_EXCL | O_NOFOLLOW`, mode 0640, written, `fsync`ed and
  `renameat` over the final name, then the directory is `fsync`ed. A symlink at the final
  name is replaced, never followed; the temp file is removed on any failure.
- Nothing else: no option, no exec, no allocation beyond the reader's static buffers.

Exit codes:

| Code | Meaning |
|------|---------|
| 0 | record written |
| 1 | usage error; nothing written |
| 2 | record not written: a write step failed (if only the final directory `fsync` failed, the new record is in place but may not survive a power loss). Also given when an input was a fault as well |
| 3 | record written, but an input was a fault (any reader status but `ok` and `missing`, the root not opened included): its fields are `unreadable` |

One line on stderr (the journal's view, rung 1) gives the record format version, the
count of `present`, `absent`, `malformed` and `unreadable` fields, each input's reader
status and whether the record was written, for example:

    hsd-a55-detect: version=4 present=10 absent=1 malformed=0 unreadable=0 kernel-log=ok ... case-switch=ok record=written

On exit 2 the line ends with `record=not-written errno=<n>`. It says so also when only the
final `fsync` of the directory failed and the new record is in place.

No input text is echoed: it can be long and attacker-shaped. A usage error prints a
usage line instead.

**`detector-collect.sh [OUTDIR]`** (POSIX `sh`, default `/run/hsd-a55`) writes the three
snapshots the reader's defaults name: the current boot's kernel log (`dmesg`) to
`kernel-log`, the output of `dmsetup status` to `dmsetup-status`, and the level of the
GPIO line named `case-open` to `case-switch`.

- `umask 077` (snapshots are mode 0600). OUTDIR must be an existing directory and not a
  symlink, else exit 2 and nothing is written.
- Each output is kept to its bound + 1 bytes (262145 for the kernel log, 65537 for
  `dmsetup status`), so overlong text reaches the detector over its bound and is
  malformed, never cut to a valid-looking prefix. The command's remaining output is read
  and dropped, so it is not cut off by a closed pipe.
- Each snapshot is written to a temp file in OUTDIR and moved into place; a symlink at
  the name is replaced, not followed.
- Absent and could not read are kept apart. An input is not available only when
  `command -v` finds no `dmsetup` or no `gpioget`, or when `gpioget` gives its own answer
  for an unknown line name (both below). Could not read is a fault:
  a missing or failing `dmesg`, a failing `dmsetup`, or either printing nothing (output
  was due). A fault removes the old snapshot (a stale snapshot must read as absent, not
  as current), prints `detector-collect: <name> not collected (<why>); old snapshot
  removed` on stderr, collects the other inputs and makes the script exit 1. If the
  old snapshot cannot be removed, the line ends with `old snapshot not removed` instead. The
  collector reads no sysfs file itself; the reader does. Exit 0 when no input is a fault,
  1 when one is, 2 when OUTDIR is refused or the script is stopped by HUP, INT or TERM.
  Commands come from `PATH`.
- No `dmsetup` on `PATH` is not available, like the case switch below: no `dmsetup-status`
  file (the old one removed), one line `dmsetup-status: not available (no dmsetup)` on
  stderr, and the exit code is not changed. If the old file of an input that is not
  available cannot be removed, the script also prints
  `detector-collect: <name>: old snapshot not removed` and exits 1.
- The case-open level is read with `gpioget --numeric --strict --by-name case-open`
  (libgpiod 2; the pinned meta-openembedded carries libgpiod 1.6.5 and 2.2.4, and BitBake
  takes the newer unless a preferred version says otherwise). The line is found by its
  name (`--strict`: a name that is not unique is refused), requested as an input for the
  read only (no `--as-is`, no bias, nothing written to the line), and printed as `0` or
  `1`, the raw level (no `--active-low`). `case-switch` is written only when `gpioget`
  succeeds and prints exactly `0` or `1` and a newline; on any other answer no file is
  written and the old one is removed, so the reader reads the input as absent. Only two
  answers are not available, not a collector fault: no `gpioget` on `PATH`, and
  `gpioget`'s own answer for an unknown line name (no overlay: libgpiod 2's tools exit 1
  with nothing on stdout and the one stderr line `gpioget: cannot find line 'case-open'`).
  For these the collector prints one line `case-switch: not available (<reason>)` on
  stderr, collects every other input and does not change its exit code, so a board
  without the overlay or `gpioget` still exits 0. Every other answer is a failed read, a
  fault: another exit status, another or a longer message, or a success without exactly
  `0` or `1`. The collector prints the drop line
  (`case-switch not collected (gpioget read failed, ...)`) and exits 1. An answer it does
  not recognise is a fault, so a failed read of a tamper input never passes as not
  available.
- The same holds when writing the temp file fails (a full `/run`, say): the status of both
  pipe stages, the command and the write, is checked, and a partial temp file is removed,
  never moved into place.
- No filtering of the log.

`test/hsd_a55_detect_test.sh` builds the command (with sanitizers when available) and
covers every input present (the golden record below), an `open` breaker recorded as the
word and a numeric breaker state recorded as `malformed` with no value, `--set` for the ELE counters and
the case switch,
each refused `--set` form, a missing out directory, a symlink and a directory at the out
path, no temp file left, an unopenable root (exit 3, every field `unreadable`), a
symlink, a directory and an unopenable name at one input (exit 3, that field
`unreadable`), a missing input (exit 0, `absent`), mode 0640 and a stderr line without
input text; three mutants (writing in place through the out path, leaving the temp file
on failure, not marking faults) must fail it. `test/hsd_a55_collect_test.sh` stubs `dmesg`,
`dmsetup` and `gpioget` on `PATH`, runs the collector through `sh` and covers the
snapshots written, overlong output, a failing command, a missing `dmesg` or an empty
`dmesg` or `dmsetup` answer (exit 1, the drop line, the old snapshot removed), no
`dmsetup` (exit 0, the not-available line, no `dmsetup-status` file), the case-open level
`0` and `1` written, no `gpioget` and an unknown line name (exit 0, the not-available
line, no `case-switch` file), every other `gpioget` answer (another exit status or
message, a success without a clean level: exit 1, the drop line, the old `case-switch`
removed), a snapshot write that fails part way
(nothing moved into place; a mutant that ignores the write's status must fail it), OUTDIR
a symlink or missing, and the collector feeding the command end to end.

## Record format

`hsd_record_format` writes the record as `key=value` lines, each ending in `\n`. The keys
are unique and in byte-wise sorted order, and the format is stable: a change bumps
`detector.version`. Each field writes `<field>.state` and `<field>.trust`; its value keys
appear only when the state is `present`. The output fits `HSD_RECORD_TEXT_MAX` (2048)
bytes; a smaller buffer gets an empty string and `-1`, never a cut record.

| Key | Value |
|-----|-------|
| `case_switch.level` | `0` or `1`: the raw line level of the case-open switch, not "open" or "closed" |
| `detector.version` | `4` (records of version 1 carry no `case_switch.*` keys; records of version 2 carry `ele.circuit_breaker_state.value` as a decimal; records of version 3 carry no `unreadable` state, and a reader fault in them reads `absent`) |
| `ele.<counter>.state`, `ele.<counter>.trust`, `ele.<counter>.value` | per counter: `circuit_breaker_state` (value `open` or `closed`), `recovery_count` and `timeout_count` (value decimal) |
| `lockdown.mode` | `none`, `integrity` or `confidentiality` |
| `sm.<slot>.errid`, `sm.<slot>.origin`, `sm.<slot>.reason` | per slot: `lm_boot`, `lm_shutdown`, `sys_boot`, `sys_shutdown` |
| `verity.corrupted`, `verity.targets` | counts of verity targets with `C`, and of all verity targets |
| `watchdog.bootstatus` | the raw boot status |
| `*.state` | `absent`, `present`, `malformed` or `unreadable` |
| `*.trust` | `a55-self-reported` or `sm-reported` |

An example, every input present except the LM shutdown reason (the test's golden
record):

    case_switch.level=1
    case_switch.state=present
    case_switch.trust=a55-self-reported
    detector.version=4
    ele.circuit_breaker_state.state=present
    ele.circuit_breaker_state.trust=a55-self-reported
    ele.circuit_breaker_state.value=closed
    ele.recovery_count.state=present
    ele.recovery_count.trust=a55-self-reported
    ele.recovery_count.value=1
    ele.timeout_count.state=present
    ele.timeout_count.trust=a55-self-reported
    ele.timeout_count.value=3
    lockdown.mode=integrity
    lockdown.state=present
    lockdown.trust=a55-self-reported
    sm.lm_boot.errid=0
    sm.lm_boot.origin=7
    sm.lm_boot.reason=sw
    sm.lm_boot.state=present
    sm.lm_boot.trust=sm-reported
    sm.lm_shutdown.state=absent
    sm.lm_shutdown.trust=sm-reported
    sm.sys_boot.errid=-1
    sm.sys_boot.origin=2
    sm.sys_boot.reason=wdog3
    sm.sys_boot.state=present
    sm.sys_boot.trust=sm-reported
    sm.sys_shutdown.errid=-1
    sm.sys_shutdown.origin=2
    sm.sys_shutdown.reason=wdog3
    sm.sys_shutdown.state=present
    sm.sys_shutdown.trust=sm-reported
    verity.corrupted=0
    verity.state=present
    verity.targets=1
    verity.trust=a55-self-reported
    watchdog.bootstatus=32
    watchdog.state=present
    watchdog.trust=a55-self-reported

## What is confirmed and what is not

Sources: S1 is the NXP kernel fork at tag `lf-6.18.37-2.1.0`
(<https://github.com/nxp-imx/linux-imx/tree/lf-6.18.37-2.1.0>), the kernel the platform
image builds. S2 is LVM2's `libdm/dm-tools/dmsetup.c` at the commit the pinned
meta-openembedded `lvm2` recipe names.

- **Confirmed from source (S1) that the inputs exist:** the `ele_stats` group with the
  three counters, the SM misc driver printing the boot and shutdown reasons with
  an origin and an error id at probe, and the `imx2_wdt` driver reporting a card reset
  through the watchdog boot status. That driver does not serve the i.MX 95: the board's
  `wdog3` uses `imx7ulp_wdt`, which never sets the boot status, so the input reads 0. S1
  also prints `circuit_breaker_state` as the word `open` or `closed` and the two counts as
  unsigned decimals
  ([a55-input-paths.md](a55-input-paths.md)).
- **Confirmed from source: the text matches the grammar above.** The reset-reason line, its
  separators, the `-1` and every reason name for the i.MX 95 are in S1
  (`drivers/firmware/imx/sm-misc.c`). S1 also prints the lockdown file as the three modes
  with the current one in brackets (`security/lockdown/lockdown.c`), and the verity status
  as `V` or `C` with no error-correction count (`drivers/md/dm-verity-target.c`). S2,
  run as `dmsetup status` with no device named, prints each target as name, start, length,
  type and params, and `No devices found` when there is no device.
- **Not confirmed on a board: the exact text.** No printed line was seen on a board. If the
  board prints something else, the detector reports `malformed`, which is the intended
  failure.
- **Not confirmed: the meaning.** The mapping from SM faults to reason names;
  whether the counters rise after a real ELE abort; dm-verity and
  lockdown behaviour on the board. IMA and audit are not inputs of
  the detector.

## Board validation still open

All from the design note's board validation list; none is done.

- The kernel's reset-reason lines after each reset cause, including a watchdog timeout
  and an ELE-originated reset, against the grammar above.
- That `bootstatus` reads 0 after a watchdog reset too, as the driver's source says.
- The text of the three `ele_stats` files, and whether the counters rise after a real
  ELE abort.
- `dmsetup status` and `/sys/kernel/security/lockdown` on the platform image, including a
  verity target with forward error correction.
- Whether the non-secure A55 agent may read the reset reason on the PRO (design note).
- The `ele_stats` directory's path on the platform image, to replace the reader's
  placeholder.
- The case-open switch (tamper stage 1): the overlay in `case-switch.md` names the pin
  and the line `case-open`, and the collector reads it with `gpioget`. Not checked on a
  board: that the line shows up under that name once the overlay is applied, that the
  image carries `gpioget` of libgpiod 2, the wiring and so the polarity (which level
  means "open"), and that `case_switch.level` follows the line (`0` then `1`). None of
  this changes the board permanently.
- The kernel log's size on the board against `HSD_KERNEL_LOG_MAX`: the collector does not
  filter `dmesg`, so a boot log over 262144 bytes makes all four reset-reason slots
  malformed. Whether a long boot reaches that bound is a board item.

## Capturing a board

Two targets judge the items above on a booted image, without changing it.
Both are tested on the host only; neither has been run against a board.

**`make hsd-a55-capture HSD_A55_TARGET_HOST=<ssh destination> HSD_A55_CAPTURE=<new dir>`**
(`scripts/hsd-a55-capture.sh`; `HSD_A55_TARGET_SSH_OPTS` optional; the destination has to log in as root) reads over `ssh`, one
fixed read-only command per file fed to `sh -s`, and writes each answer under the reader's
relative path in the capture directory:

| Capture file | Remote command |
|--------------|----------------|
| `run/hsd-a55/kernel-log` | `dmesg` |
| `run/hsd-a55/dmsetup-status` | `dmsetup status` |
| `sys/class/watchdog/watchdog0/bootstatus` | `cat` of the same path |
| `sys/kernel/security/lockdown` | `cat` of the same path |
| `platform-devices` | `ls -1 /sys/bus/platform/devices/` |
| `ele-stats-dirs` | `ls -d /sys/bus/platform/devices/*/ele_stats`, or `ls -d /sys/bus/platform/devices` alone (the no-group answer) when no group matches |
| `sys/bus/platform/devices/<node>/ele_stats/<counter>` | `cat` of the same path, for each node listed and each of the three counters |
| `gpio-lines` | `gpioinfo`, else `cat /sys/kernel/debug/gpio` |
| `kernel-config` | `gzip -dc /proc/config.gz` |
| `run/hsd-a55/record` | `cat /run/hsd-a55/record`, present only where the detector's unit ran |
| `unit/run/hsd-a55/kernel-log` | `cat /run/hsd-a55/kernel-log`, the unit's own snapshot |
| `unit/run/hsd-a55/dmsetup-status` | `cat /run/hsd-a55/dmsetup-status`, the unit's own snapshot |
| `unit/run/hsd-a55/case-switch` | `cat /run/hsd-a55/case-switch`, the unit's own snapshot |
| `unit/hsd-a55-unit-state` | `systemctl show -p LoadState -p ActiveState -p SubState -p Result -p ExecMainCode -p ExecMainStatus trusted-imx95-hsd-a55.service` |

The first two rows are fresh reads of now. The three `unit/run/hsd-a55/` rows are the snapshots the detector's
unit took when it ran, the inputs its record was written from; they sit under `unit/` so
the fresh reads keep their paths and meaning. Each is absent where the unit did not run, or
where its collector found the input not there (no `case-open` line, no `dmsetup`).
The last row is the unit's result, by one query that starts, stops or changes nothing.
It has no existence test and is never absent: `ssh` exiting 255, any non-zero exit (3 and
127 included), an empty answer, or an answer without `LoadState=loaded` is a fault.

Nothing is installed or written on the board, and no GPIO line is requested (`gpioinfo`
lists names only), so the case-switch level is only the unit's snapshot, a file. A node name that is not a
plain sysfs name is never put in a command or a path; it is a fault of `ele-stats-dirs`.
A platform directory the step cannot read and search (`test -d`, `test -r`, `test -x`)
hides its groups, so it is a fault of `ele-stats-dirs`, never absent.

Each remote command sits behind an explicit existence test (`test -e`, `test -d` or
`command -v`), and each item ends as one line of `capture-manifest` in the capture
directory:

- `captured <item>`: the file holds the command's output.
- `absent <item>`: the existence test on the board said the file or tool is not there
  (the step exits 3 and prints nothing). Only this test may say absent. `ele-stats-dirs`
  is absent only on its printed no-group answer; its exit 3 is a fault.
- `fault <item> <why>`: could not read. `ssh` exited 255, the command exited non-zero
  (an I/O error included), it printed nothing where output was due, the no-group answer
  came with other lines, or the answer is none of these. A fault writes no file and one stderr line
  `hsd-a55-capture: FAIL <item>: could not read (<why>)`; the capture goes on. When an
  item is listed twice (a captured `ele-stats-dirs` with an unexpected line), the fault
  line wins.

The capture exits 0 when no item is a fault, 1 when one is or no step reached the host,
and 2 on a usage error. The directory must be new or empty; it is created when missing, and a
symlink is refused. The destination is refused when it is empty, starts with `-` or holds a
space. `ssh` runs with `BatchMode=yes` and `ConnectTimeout=15`.
`test/hsd_a55_capture_test.sh` runs it with a fake `ssh` on `PATH` against a synthetic
board tree and proves every remote step is one of the commands above and none writes (a
mutant with one write step must fail that check). It covers absent tools and files (exit
0), and as faults (exit 1, the stderr line) an `ssh` failure, a non-zero exit, an I/O
error, empty output, an unreachable host and an unexpected node line; a mutant that reads
any non-zero exit as absent must fail it.

**`make hsd-a55-capture-check HSD_A55_CAPTURE=<dir>`** (`scripts/hsd-a55-capture-check.sh`)
builds `hsd-a55-detect` on the host with `CC` (default `cc`) from `detector_main.c`,
`reader.c` and `detector.c`, runs it with `--root` on the capture (with `--set` for the three counters when the capture
holds exactly one `ele_stats` group), and prints one line per item, `ok`, `FAIL` or `INFO`:

| Item | ok | FAIL | INFO |
|------|----|------|------|
| `capture` | every step answered | the items that could not be read | the items the board said are absent |
| `reset-reason` | the SM slots present, with their values | a slot malformed | no reset-reason line |
| `reset-reason-grant` | the kernel log carries the SM's lines | | none: no print, or no read grant |
| `watchdog-bootstatus` | the value | not a decimal | no file |
| `ele-stats-path` | the one node's `ele_stats` path | more than one group | none |
| `ele-stats-text` | the three values | a counter malformed | counters absent |
| `verity-and-lockdown` | targets, corrupted, lockdown mode | either malformed | either absent |
| `case-switch-line` | a GPIO line is named `case-open` | | no names, or no such line |
| `set-paths` | the `--set` lines for the counters | | no single group |
| `kernel-log-size` | the size against `HSD_KERNEL_LOG_MAX` | over the bound | no log |
| `gpio-sim` | `CONFIG_GPIO_SIM` set | | not set, or no configuration |
| `host-read` | | the host's `hsd-a55-detect` exited 3 on the capture, or a field of its record is `unreadable` | |
| `board-read` | | a field of the board's record is `unreadable` | |
| `unit-result` | the unit ran and exited 0 | the unit failed, did not run to its end, or its state could not be read | |
| `board-record` | the board's record equals the host's record of the unit's snapshots, field for field | it differs (the keys are named), a unit snapshot could not be read, the host's `hsd-a55-detect` did not exit 0 on the unit's snapshots or a field of that record is `unreadable`, or no record on the board | |

The check reads `capture-manifest` first. `INFO` is only for what the board said is
absent. An item recorded as a fault, missing from the manifest (or no manifest at all),
recorded captured without its file, or recorded absent with a file is
`FAIL <item>: could not read (<why>)`, and every item of the table that reads it is
`FAIL <check>: could not read <item> (<why>)`, never `INFO`. A manifest line that is not
`captured`, `absent` or `fault` is a `FAIL`. A reader fault is a `FAIL` too: the host's
`hsd-a55-detect` exiting 3 on the capture (`host-read`), or a field whose state is
`unreadable` in the host's record or the board's (`host-read`, `board-read`). These two
lines appear only on a fault.

The board's record was written when its unit ran, from its own snapshots in `/run/hsd-a55/`;
the fresh kernel log of the capture may have grown or wrapped since, and the capture has no
case-switch level of its own. So `board-record` builds a second host record with the
reader's defaults but for the kernel log, `dmsetup` status and case switch, which are the
unit's snapshots (`--set kernel-log=unit/run/hsd-a55/kernel-log` and the same for
`dmsetup-status` and `case-switch`), and compares it with the board's record exactly, field
for field: any difference, a reset-reason slot included, is a `FAIL`. A snapshot the board
said is absent is read as absent, as the board's detector read it, and the `ok` line names
it. A snapshot that could not be read (a fault, not in the manifest, captured without its
file, or absent with a file) is `FAIL board-record: could not read <item> (<why>)`, never
`INFO` or `ok`. Every other item of the table reads the fresh capture.

`unit-result` reads `unit/hsd-a55-unit-state`. The unit is a oneshot that remains after
it exits, so it is `ok` only for `ActiveState=active`, `SubState=exited`,
`Result=success`, `ExecMainCode=1` (exited) and `ExecMainStatus=0`:

- `FAIL unit-result: the unit failed:<fields>`: `ActiveState=failed`, a `Result` other
  than `success` (an exit code or a signal), or a non-zero exit status.
- `FAIL unit-result: the unit did not run to its end:<fields>`: any other state, such as
  `inactive`/`dead` (the unit did not run this boot).
- `FAIL unit-result: could not read ...`: the item is a fault, not in the manifest,
  recorded absent, captured without its file, or not parseable (a missing, repeated or
  unknown line, a code that is not a decimal), or the unit is not loaded.

No record on the board is always a `FAIL`, never `INFO`: the unit removes its runtime
directory, and the record with it, when it fails or stops, so a missing record means
something went wrong. `board-record` says `could not read run/hsd-a55/record (<why>)`
when the record item itself could not be read, `the detector's unit did not succeed
(unit-result)` when `unit-result` is not `ok`, and `the unit succeeded but left no
record` when it is.

The last line is `hsd-a55-capture-check: no item FAIL` or
`hsd-a55-capture-check: <n> item(s) FAIL`.
It exits 1 when a line is `FAIL`, 2 on a usage or build error or when the detector exits with
a code other than 0 or 3, else 0, and reaches no board. `test/hsd_a55_capture_check_test.sh` covers a good capture, a differing board record,
an empty capture, malformed inputs, a kernel log at and over the bound, two `ele_stats`
groups and the usage errors on synthetic captures. It also covers absent items (`INFO`,
exit 0), and as `FAIL`s a fault, an item not in the manifest, no manifest, a captured item
without its file and an unknown manifest line. For the board record it covers a fresh log
grown or wrapped since the unit ran and a case-switch level only in the unit's snapshot
(`ok`), a reset-reason, watchdog or snapshot difference (`FAIL`), an absent unit
case-switch (compared as absent), and a unit snapshot that is a fault, not in the manifest
or captured without its file (`FAIL`). An `unreadable` field in the board's
record and a capture input the host cannot read (a symlink, exit 3) are `FAIL`s. For
`unit-result` it covers, by exit code, an `ok` unit (exit 0), a failed unit, one killed by
a signal, a non-zero exit status, a unit that did not run, and every could-not-read case
above (exit 1); no record on the board exits 1 both after a failed unit and after one that
succeeded. `test/hsd_a55_capture_test.sh` covers the unit-state query captured (a failed
unit included, as it is) and each of its faults; a mutant that reads its exit 3 as absent
must fail it.

## The image recipe

`platform-image/recipes-security/hsd-a55/trusted-imx95-hsd-a55_1.0.bb` builds
`hsd-a55-detect` from `detector_main.c`, `reader.c` and `detector.c`, with the warning flags
of the host test, and installs it as `/usr/sbin/hsd-a55-detect`, with the collector as
`/usr/sbin/hsd-a55-collect` and the unit
`trusted-imx95-hsd-a55.service`. Its sources are this repository's files, each named by its
full path; it depends at run time on `libgpiod-tools` for `gpioget`. It is opt-in: no image
names it, and a builder adds `CORE_IMAGE_EXTRA_INSTALL += "trusted-imx95-hsd-a55"` (whether to
install it by default is open). 

The unit is a oneshot that remains after it exits. It starts early at boot: after
`local-fs.target` and `sys-kernel-security.mount`, before `sysinit.target`. Its
`RuntimeDirectory=hsd-a55` has mode 0700. It runs without network access, with a read-only
file system and no new privileges. It runs `hsd-a55-collect /run/hsd-a55`, then
`hsd-a55-detect --out /run/hsd-a55/record`. The collector's `ExecStart=` has no `-`
prefix: a collector fault (exit 1, an input it could not read) fails the unit, the
detector does not run and no record is written, so a fault is never read as absent. An
input the collector found not available (exit 0) does not fail it. The record is in RAM
only and is gone at the next boot. `test/platform_image_hsd_a55_test.sh` compiles the command
from the recipe's own list and runs the unit's `ExecStart=` lines on a fake root, as a
oneshot does: a failing or empty `dmesg` and an empty `dmsetup` fail the unit at the
collector line, a `-` on that line fails the test, and a missing case-open line still
writes the record.
Not checked: a parse or build of the recipe on a build host (`make platform-image-parse`), the
packages that carry `dmesg` and `dmsetup` on the image, and the unit at boot on the board.

## Open items

- The unit passes no `--set`: until the board shows the real paths, the ELE counters are
  read at the reader's placeholders and are absent in the record. The case-open level is
  read from `run/hsd-a55/case-switch`, which the collector writes into the unit's runtime
  directory.
- The record is a local file for the HSM service only; no program reads it yet. No channel
  carries it to the M7 or go-xkms
  ([open question of the design](a55-self-defence-design.md#open-questions)).

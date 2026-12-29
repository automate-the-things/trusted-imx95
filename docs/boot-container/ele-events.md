# EdgeLock enclave event decoder

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

This page is part of the `boot-container` row of [SPEC.md](../SPEC.md). `scripts/ele-event-decode.py`
decodes EdgeLock enclave (ELE) event words and a life-cycle value: from a
captured U-Boot `ahab_status` console log, or given as arguments or on
standard input. It reads its input only: it never talks to a board,
and it runs no fuse, life-cycle or provisioning step.

These are the choices the decoder rests on:

- where the log is read: from U-Boot's `ahab_status` output, or as raw words from
  `scripts/ahab/nxpele-ro.sh get-events` where U-Boot has no such command;
- the source of the code tables: U-Boot's, kept as data with the commit they were taken from. They are not yet
  checked against RM00284 Rev. 4.5; [plan 376](../plans/376.md#slices), slice 7, does that;
- the pass criterion: before the SRK hash is fused, exactly the event set recorded for a signed image on an
  unfused board; after it, no event, which is when `--expect-none` applies;
- that `--strict` fails on any event, not only on unknown codes.

## Capture

The capture must be the `ahab_status` output from its command line up to the
next U-Boot prompt. Two other U-Boot commands, those that move the life cycle
to OEM closed and to OEM locked, also print a `Lifecycle:` line when they refuse
because the part is in another state (`arch/arm/mach-imx/ele_ahab.c`, at the
commit named under [Table source](#table-source)), and bare `0x%08x` lines from
other output would read as event words, so a capture that runs past the prompt,
or starts after the command line, can be misread.

## Output

The options and exit codes are in [cli.md](cli.md#ele-event-decodepy). A word decodes the same
from a log, an argument or standard input. A container header event on an OEM Open part:

```sh
scripts/ele-event-decode.py --lifecycle 0x10 0x0187F029
```

The decoder prints one line per item, then a summary:

```
LIFECYCLE run 1: raw=0x00000010 value=0x010 OEM Open
EVENT run 1 #1: 0x0187F029 mu=0x01 MU RTD | cmd=0x87 ELE_OEM_CNTN_AUTH_REQ (container header) | ind=0xF0 ELE_BAD_SIGNATURE_FAILURE_IND [signature-key] | status=0x29 ELE_FAILURE_IND
SUMMARY ele-event-decode: OK; runs=1; lifecycle=OEM Open; events=1; unknown=0
```

- **Event word.** Printed raw, then split into four fields: messaging
  unit (bits 31..24), command (23..16), indication (15..8), status (7..0)
  (RM00284 Rev. 4.5 §3.30).
- **Command.** Named from the table; `0x02`, `0x87`, `0x88` and `0x89` also
  carry the stage (enclave firmware, container header, image, release). The
  names are U-Boot's.
- **Indication group.** `signature-key`, `content`, `rollback` or `policy`
  as the decoder's tables group them; `other` for a code U-Boot names outside
  those groups; `unknown` for a code it does not name.
- **Unknown codes.** Any field or life-cycle value the tables do not hold is
  printed as `UNKNOWN(0x..)` with its raw value, never dropped, and counted
  in the summary.
- **Empty log.** U-Boot's `No Events Found!`, or no words given directly,
  is reported as `EVENTS run N: none (...)`, and the summary says
  `events=none`.
- **Several runs.** Each `Lifecycle:` line starts a run; a U-Boot prompt
  ends it. The enclave keeps its events since the last power cycle, so the
  verdict on events is taken from the last run. An unknown code counts in
  every run.
- **Notes.** A run of more than 8 words gets a `NOTE` line, because U-Boot
  prints at most 8 (`AHAB_MAX_EVENTS` in the same `ele_ahab.c`) and the
  capture may mix output. A run with no events section is printed as `INCOMPLETE run N`; when it is the last run, the summary says `INCOMPLETE`
  and the exit code is `2`.
- **Get-events error.** U-Boot's `Get ELE EVENTS error` line is printed as `ERROR run N`. In the
  last run it fails the decoder (exit code `1`, `events=error` in the summary), with or without
  `--strict`.

## Life cycle

The i.MX 95 encoding is used: `0x10` OEM Open, `0x20` OEM secure world
closed, `0x40` OEM closed, `0x80` OEM Locked, `0x100` and `0x200` field
return, `0x400` BRICKED, and the pre-OEM states below `0x10`. The value is
masked with `0x7ff`, wide enough for `0x400`. U-Boot itself
masks the fuse word with `0x3ff` before printing it (`do_ahab_status` in the
same `ele_ahab.c`), so a bricked part prints as `0x00000000`; the decoder adds a note when the masked value is zero.

## Table source

The code tables are data, in `scripts/ele-event-codes.txt`: one row per code
(`<table> <code> <name>`, the tables `ipc`, `status`, `cmd`, `ind` and
`lifecycle`), in the order of the source. Its `source` lines name where they
come from: `arch/arm/mach-imx/ele_ahab.c` in NXP's U-Boot fork, branch
`lf_v2026.04`, commit `bb41975aeb4cbd153b49c9fd62da1d64cd65968d`
(`uboot_commit` in `boot-container/inputs.lock`), that is the string tables
used by `display_event` and the i.MX 95 branch of `display_life_cycle`. The
stage names and the indication groups are this project's own and
stay in the script. The decoder fails with exit `2` on a table file it cannot
read: an unknown table, a bad or repeated code, a missing `source` line or an
empty table. When the lock pins another commit than the `source commit` line,
the decoder prints `WARN tables` and the test fails; under `--strict` the run
also fails, with a line naming both commits. A lock that cannot be read prints
`WARN tables` too, but does not fail the run, even under `--strict`.

## Checking the tables against U-Boot

```
make ele-event-codes-check
scripts/ele-event-decode.py --check-source <ele_ahab.c | U-Boot tree | archive.tar.gz>
```

`--check-source` reads the four string arrays and the i.MX 95
`display_life_cycle` cases out of `ele_ahab.c` and compares them, row by row,
with the table file. Any difference prints as `DIFF` lines. A `source commit`
other than the lock's `uboot_commit` fails at once, naming both commits, with
no `DIFF` lines: the source given is the lock's, not the table's. An archive is read only when
its SHA-256 is the lock's `uboot_archive_sha256`. Exit status: `0` equal, `1`
different, `2` the source or the table file cannot be read or parsed, or a log, a
life cycle or words are given with it.

`make ele-event-codes-check` downloads the archive the lock pins
(`uboot_archive_url`) once, outside the checkout (`ELE_UBOOT_ARCHIVE`,
default under `$XDG_CACHE_HOME/trusted-imx95`, or `~/.cache/trusted-imx95` when that is unset; a path inside the checkout is
refused), then runs `--check-source` on it against `scripts/ele-event-codes.txt`.
A cached archive whose SHA-256 is not the pinned one (a broken download, an
old pin) is not used: the target exits `2` and prints the `rm -f` command
that removes it, so the next run fetches the pinned archive again.
`make integration-test-boot-container` runs it last. It needs the
network the first time, so CI stages, which have none, do not run it. When
the pin moves, the `source` lines and the rows move with it in one change, and
this check shows the rows that differ.

## Tests

`test/ele_event_decode_test.sh` runs the decoder on fixture captures: known
events in every group and stage, unknown codes in every field, an unknown
and a zero life cycle, the empty log, several runs, a get-events error,
and the input errors. The direct form is checked against the log form word
for word, then covers one word of each indication group, an unknown
indication, an unknown command, the empty log, each life-cycle value (`0x400`,
outside U-Boot's `0x3ff` mask, included), each also under `--strict`. It checks
that the table file names the commit the lock pins, and runs `--check-source`
on a made-up `ele_ahab.c` as a file, a tree and an archive: a match passes;
one changed entry, an extra code and another commit fail; a wrong archive
digest and a source it cannot parse exit `2`.

## Open

- The decoder reads U-Boot's console output or words given directly. It does not fetch events itself, and
  the Linux path (`hsm_get_event()`) is not covered.
- The tables are not checked against RM00284 Rev. 4.5
  (indexed in [docs/references/README.md](../references/README.md)): that document is not in this repository.
- The events that a board with no SRK hash fused reports for a signed image are not known.

# hsm-self-defence: an independent check of the tamper-event test vectors

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

The check runs on the host. It reads the design note and, when given their paths, the
A55 parser's header and source. It changes no contract, no vector, no parser and no state
machine.

## What it checks

`scripts/tamper-event-vectors-check.py` is an oracle for
[the tamper-event message contract](a55-tamper-response-design.md#the-tamper-event-message-contract),
written in Python from the note's text alone, not from the C code. It finds the note's
tables by their section headings and reads:

- the Fields table (offset, size, field, value): the field offsets it decodes with, the
  magic bytes, the version, the length value, the two source values and the CRC rule;
- the Event codes table (code, name);
- the Validation order table (order, reject, condition), whose row order is the order it
  classifies in, and the conditions of `short` (8 bytes, 28 for version 1) and
  `source-code-mismatch` (source `0x02` with a code other than `0x0004`);
- the two Test vectors tables and the line before each that says the state a vector is
  delivered in (R12's own column says it is delivered after V1, last 1);
- the transition table of [the service's state machine](a55-tamper-response-design.md#the-services-state-machine),
  for the state each accepted code leads to (an unassigned code takes the "unknown code"
  row).

It then prints one line per check:

| Check | What it compares |
|-------|------------------|
| Fields | the rows are contiguous from offset 0 and add up to the record length the note gives (28); the length value is 28; the CRC row is the reflected `0xedb88320` rule over bytes 0 to 23, which `zlib.crc32` computes |
| Validation order | numbered 1 to 11; the 11 reject names the oracle has a rule for, each once; the version-1 size test runs right after check 3, which is `bad-version` |
| State machine | a row for each event code and one for an unknown code |
| Count | the V ids and the R ids each run from 1 with no gap (today V1 to V6 and R1 to R12); the totals are printed, not compared with a fixed number |
| Each vector | the recomputed result (accepted, or the first failing check in the note's order) equals the note's; for a rejected vector whose result differs, the line names which check comes first |
| Accepted vectors | the code is the row's name (or unassigned); the state and last sequence equal the note's "State after" |
| Rejected vectors | "CRC valid" in the note holds; R6's CRC does not match; a stated byte count holds; the state and last sequence are unchanged |
| Coverage | every event code and an unassigned code have an accepted vector; every reject name is used by a rejected vector, except one the note says no vector covers (reported as INFO) |
| Sequence tests | the paragraph's claims replayed through the oracle: V1, V2, V3 accepted in turn; V2 then V1 is `replay`; V5 then V1 is `replay`, the state unchanged |
| `--header` | the `#define`s ending `_SIZE` and `_VERSION`, and the values of the enums ending `code` and `source`, against the note's tables by value; enumerator names are reported, not compared |
| `--source` | each reject name of the Validation order table is a string literal; `replay` may be absent (the note puts that check in the service), reported as INFO with where it is named; other name-like literals are INFO |

Output lines are `OK|FAIL|INFO <check> (<note heading:line> or <file:line>)`, then
`SUMMARY tamper-event-vectors: <n> ok, <f> fail, <i> info`. Exit 0 when nothing fails, 1
on any FAIL, 2 on a usage error or an unreadable file. A missing section, a missing table
or a row it cannot read is a FAIL naming the heading and line, never skipped; for a missing
contract or state machine section the place is `(note)`, with no line. When the note's
contract cannot be read, the vectors, the header and the source are not checked, and
`FAIL vectors: not checked, the note's contract could not be read (note)` says so. It writes
nothing and fetches nothing.

## What it does not check

- It is written from the note, so a note error that is consistent with itself is outside
  it: for example a wrong but consistently used check order, a wrong field offset used the
  same way by every vector, or a transition the note gives wrongly in its table.
- Of the Validation order conditions it reads only the numbers of `short` and
  `source-code-mismatch`; the other conditions are the oracle's rules, written from their
  text. A changed condition text alone is not detected; a vector that no longer fits is.
- It keeps one last sequence, as the vectors do. The note's per-sender sequence ("per
  sender and boot") and the service's counters are the state machine's tests, not this one.
- It does not run or compile the C parser; `test/hsd_a55_test.sh` does, and checks that
  the note's vector bytes appear in the C tests.

## How to run it

From the repository root, with the real paths:

```sh
python3 scripts/tamper-event-vectors-check.py docs/hsm-self-defence/a55-tamper-response-design.md \
  --header hsm-self-defence/a55/tamper_event.h --source hsm-self-defence/a55/tamper_event.c
```

The script has no default path: the row's `make hsm-self-defence-check` scans scripts/
for the parser's names, so only the test passes them. `test/tamper_event_vectors_check_test.sh`
runs it on the real files, then on copies mutated at run time (a CRC byte, a reject name,
a relabelled reject, a removed row, a changed state, swapped validation rows, a renamed
heading, a Fields gap, a header size and code value, a misspelt reject string), and
checks the script stays outside that scan.

## Result on the current note and parser

On the note, header and source: 86 OK, 0 FAIL, 2 INFO (the note alone:
67 OK, 0 FAIL, 0 INFO). The results, states and last sequences of all 18 vectors agree
with the oracle, and so do the three sequence claims. The CRCs of all vectors but R1 and R4
are recomputed; those two are rejected for their size before the CRC check. The two INFO lines:

- `replay` is not a parser string: the header's comment (line 28) says the replay check
  needs the last accepted sequence, so it belongs to the state machine
  (`quarantine.h`), as the note puts it in the service.
- The source's other name-like literals are `ok` (the name of an accepted parse) and
  `unknown-status` (the fallback for a status out of range), beyond the reject names.

## Rules that no vector covers

The check finds no discrepancy between the note, its vectors and the parser's constants.
No vector covers these rules of the note:

- check 1's first clause: a record of fewer than 8 bytes (R1 is 27 bytes);
- "an unknown version of any size is `bad-version`, never `short` or `long`": R3 is version
  2 at 28 bytes, so no vector has an unknown version at another size;
- a sequence gap (a value above last plus one) is logged. That it is accepted is covered:
  V5 has sequence 5 and is delivered after last sequence 0.

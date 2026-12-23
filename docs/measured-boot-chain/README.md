# measured-boot-chain — design

> **Status: NORMATIVE** · Scope: trusted-imx95 `measured-boot-chain`, in progress · Last verified: 2026-12-23
> Conflicts with this document are defects. Fix them here first.

**Built: the host check of a captured event log and quote. Not built: the measuring.** This page is the target of the
`measured-boot-chain` row of [SPEC.md](../SPEC.md); the slices are in [plan 761](../plans/761.md). Today no boot stage
measures the next or writes an event log, OP-TEE does not forward one, the firmware TPM does not replay one, and no
capture of the board is stored as a fixture. The "Today" column below gives the state of each stage.

`make measured-boot-check MB_CAPTURE=<dir>` (`scripts/measured-boot-check.py`) runs on a host, with no board and no
TPM. `<dir>` holds six files:

- `eventlog.bin`: the kernel's `binary_bios_measurements`, byte for byte;
- `pcr-values.txt`: the text `tpm2_pcrread` prints;
- `quote.msg`: the TPM's attestation structure of the quote, byte for byte;
- `quote.sig`: the plain signature over `quote.msg` (DER for ECDSA, the bare signature value for RSA), not the TPM's
  signature structure;
- `quote-key.pem`: the public part of the quote's key, as one PEM `PUBLIC KEY`;
- `nonce.bin`: the nonce the quote was asked for, as raw bytes.

The check prints one line for each of seven checks, starting `PASS`, `FAIL` or `UNKNOWN`:

- `log-format`: the log is a crypto-agile log, and every event carries one digest for each algorithm its header lists;
- `log-replay`: the log replays to the captured value of every register it names, in every bank of its header, and a
  register of 0 to 16 that no event names holds its reset value. Register 10, which the kernel's IMA may extend outside
  this log, is reported and not judged;
- `quote-registers`: the register digest in the quote is the digest of the captured values the quote selects;
- `quote-selection`: the quote selects every register the log extends, in at least one bank of the log's header;
- `quote-nonce`: the quote carries the nonce of `nonce.bin`;
- `quote-signature`: `openssl` accepts `quote.sig` over `quote.msg` under `quote-key.pem`: ECDSA or RSASSA-PKCS1-v1_5,
  not RSA-PSS. Whose key it is, and whether a TPM holds it, is not judged;
- `stage-events`: the log holds exactly one event for each event stage of the list of stages, and no other event that
  extends a register. Where the event's type defines the digest as the hash of the event data, the two are compared; for
  another type the `PASS` line names the stage as not compared.

The list of stages is [stages.txt](../../measured-boot/stages.txt), the stage table below as a file; `MB_STAGES=<file>`
names another. Its measured stages have no register, event type or event data yet, so with this list `stage-events` is
`UNKNOWN` and the check fails on every capture. `python3 -I scripts/measured-boot-check.py gaps` reads no capture: it
passes when the list has the stages of the stage table and names every stage section of
[measured-boot.md](../ftpm/measured-boot.md).

A missing, empty or truncated file makes a check that reads it `UNKNOWN`, never `PASS`. The script exits 0 when every
line is `PASS`, 1 when one is not, and 2 on a usage error; `make` turns either failure into its own exit status 2.

When built, the row makes the board's boot measured end to end: each stage after the boot
ROM measures the next before running it, records a TCG event, and the events
reach the firmware TPM's registers and an event log the kernel reads, so that a
quote over the registers replays from the log. The stage-by-stage
reading of the pinned sources, what each stage does today and what closing
each gap would take, is [measured-boot.md](../ftpm/measured-boot.md); this file
is the row's target and its acceptance.

## Stage table

The acceptance capture carries one event for each row below that is measured.

| Stage | Measured by | What is recorded | Today (pinned sources) |
|---|---|---|---|
| Boot ROM, enclave firmware | nothing in this tree | named, with the reason: the ROM and the enclave authenticate the first container and write no event log; covered by the enclave's signed report | [measured-boot.md](../ftpm/measured-boot.md#boot-rom-and-enclave) |
| System Manager | nothing in this tree | named, with the reason: loaded by the ROM and enclave flow; covered by the enclave's signed report | [measured-boot.md](../ftpm/measured-boot.md#system-manager) |
| Cortex-M7 image | nothing in this tree | named, with the reason: in the first container, loaded by the ROM and enclave flow; covered by the enclave's signed report | [measured-boot.md](../ftpm/measured-boot.md#cortex-m7-image) |
| First boot loader (U-Boot SPL) | nothing in this tree | open: SPL is loaded by the ROM and enclave flow | loads BL31, OP-TEE and U-Boot proper and measures none of them ([measured-boot.md](../ftpm/measured-boot.md#u-boot-spl)) |
| Secure monitor (TF-A BL31) | its loader | its digest, in the event log handed on | not measured |
| Secure OS (OP-TEE OS) | its loader | its digest, in the event log handed on; OP-TEE forwards the log to the firmware TPM | not measured, forwarding off |
| Firmware TPM trusted application | OP-TEE | its digest; the TA replays the handed log into its registers at start | replay off |
| Boot loader (U-Boot proper) | its loader | its digest | not measured |
| Kernel, command line, initrd | the boot loader | one event each, extended into the firmware TPM and appended to the log the kernel reads | no log; the boot loader has no firmware TPM driver, and reaching the TPM from it needs the TPM's storage outside the REE file system |
| User space (IMA) | the kernel | the IMA list, extended into the firmware TPM once the TPM is present when IMA starts | TPM-bypass: the list is a log checked against the built image ([ima.md](../hsm-self-defence/ima.md)) |

## Event log

One TCG crypto-agile event log, started by the first measuring stage and handed
to each later stage, so that the kernel exposes the whole log and a verifier
replays it to the quoted registers. The digest algorithms the log carries are
parameters of the build, recorded in the log's header; this row fixes none.
Interpreting the log is the verifier's (go-xkms `boot-evidence`, `ima-evidence`):
the board records and does not appraise.

## Acceptance

A boot of the reference board captured as a test fixture (event log, quote and
registers) replays its log to the quoted registers with one event for each stage
of the stage table, and the same capture with one event altered fails the check.
No stage of this acceptance needs the firmware TPM's storage in replay-protected
memory: the boot loader's measurements reach the registers through the handed-on
log that the firmware TPM replays.

Blocked on the decision to program the replay-protected storage key, deferred to
the v1 release candidate: with the firmware TPM's storage in replay-protected
memory, a boot stage extends the firmware TPM directly, and a rolled-back copy of
the TPM's storage is refused at boot.

# measured-boot-chain — design

> **Status: NORMATIVE** · Scope: trusted-imx95 `measured-boot-chain`, in progress · Last verified: 2026-12-23
> Conflicts with this document are defects. Fix them here first.

**Built: the host check of a captured event log. Not built: the measuring.** This page is the target of the
`measured-boot-chain` row of [SPEC.md](../SPEC.md); the slices are in [plan 761](../plans/761.md). Today no boot stage
measures the next or writes an event log, OP-TEE does not forward one, the firmware TPM does not replay one, and no
capture of the board is stored as a fixture. The "Today" column below gives the state of each stage.

`make measured-boot-check MB_CAPTURE=<dir>` (`scripts/measured-boot-check.py`) runs on a host, with no board and no
TPM. `<dir>` holds two files: `eventlog.bin`, the kernel's `binary_bios_measurements` byte for byte, and
`pcr-values.txt`, the text `tpm2_pcrread` prints. The check prints one line for each of two checks, starting `PASS`,
`FAIL` or `UNKNOWN`:

- `log-format`: the log is a crypto-agile log, and every event carries one digest for each algorithm its header lists;
- `log-replay`: the log replays to the captured value of every register it names, in every bank of its header.

A missing, empty or truncated file makes a check `UNKNOWN`, never `PASS`. The script exits 0 when both lines are
`PASS`, 1 when one is not, and 2 on a usage error; `make` turns either failure into its own exit status 2. The check
reads no quote and does not compare the log with the stage table.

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

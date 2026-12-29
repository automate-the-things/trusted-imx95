# measured-boot-chain — design

> **Status: NORMATIVE** · Scope: trusted-imx95 `measured-boot-chain`, in progress · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

**Built: the host check of a captured event log and quote. In the tree but not booted: a U-Boot patch that makes SPL
measure BL31, OP-TEE and U-Boot proper.** This page is the target of the
`measured-boot-chain` row of [SPEC.md](../SPEC.md); the slices are in [plan 761](../plans/761.md). OP-TEE is
built to forward that log and the firmware TPM to replay it. No image with these parts has been built, nothing of them
has run on a board, and no capture of the board is stored as a fixture. The "Today" column below gives the state of each stage.

## The host check

`make measured-boot-check MB_CAPTURE=<dir>` (`scripts/measured-boot-check.py`) runs on a host, with no board and no
TPM. No script in this repository writes `<dir>`, and the check cannot read a capture of
[collect-layers.sh](../manifest-board-layers/cli.md#the-capture-directory), which has other names and formats. `<dir>`
holds six files:

| File | Content |
|---|---|
| `eventlog.bin` | the kernel's `binary_bios_measurements`, byte for byte |
| `pcr-values.txt` | the text `tpm2_pcrread` prints, one heading for each bank |
| `quote.msg` | the TPM's attestation structure of the quote, byte for byte |
| `quote.sig` | the plain signature over `quote.msg` (DER for ECDSA, the bare signature value for RSA), not the TPM's signature structure |
| `quote-key.pem` | the public part of the quote's key, as one PEM `PUBLIC KEY` |
| `nonce.bin` | the nonce the quote was asked for, as raw bytes |

The check prints one line for each of seven checks, in this order. A line is `PASS`, `FAIL` or `UNKNOWN`, the name of
the check, a colon and the detail.

| Check | Passes when |
|---|---|
| `log-format` | the log is a crypto-agile log, and every event carries exactly one digest for each algorithm its header lists |
| `log-replay` | in every bank of the header, the log replays to the captured value of every register it names, and a register of 0 to 16 that no event names holds its reset value |
| `quote-registers` | the register digest in the quote is the digest of the captured values the quote selects |
| `quote-selection` | the quote selects every register the log extends, in at least one bank of the log's header; the line names what a bank leaves out |
| `quote-nonce` | the quote carries exactly the bytes of `nonce.bin` |
| `quote-signature` | `openssl` accepts `quote.sig` over `quote.msg` under `quote-key.pem` |
| `stage-events` | the log holds exactly one event for each event stage of the list of stages, and no other event that extends a register |

- **Register 10.** The kernel's IMA may extend it outside this log. When no event names it and it is not at reset, the
  `PASS` line says so and does not judge it. When an event names it, it is replayed like any other.
- **Events that extend nothing.** `EV_NO_ACTION` events are parsed; they are not replayed and match no stage. A
  startup-locality event makes `log-replay` `UNKNOWN`, because it changes the start value of register 0.
- **The quote's hash** is taken from the length of its register digest: SHA-256, SHA-384 or SHA-512. Any other length
  makes `quote-registers` and `quote-signature` `UNKNOWN`.
- **The quote's key.** An EC key is checked as ECDSA and an RSA key as RSASSA-PKCS1-v1_5. RSA-PSS is not supported. A
  file that holds a private key is a `FAIL`. Without `openssl` on `PATH` the check is `UNKNOWN`. Whose key it is, and
  whether a TPM holds it, is not judged.
- **Event data.** Where the event's type defines the digest as the hash of the event data, `stage-events` compares the
  two, and a difference is a `FAIL`. For another type the `PASS` line names the stage as not compared.

A missing or empty file, or one that does not parse, makes each check that reads it `UNKNOWN`, never `PASS`. An event
whose digests do not match the header's algorithm list is a `FAIL` of `log-format`. The script cannot always tell that
a file was cut: a short `nonce.bin` is a `FAIL`, and a log cut between two events still passes `log-format`; the other
checks then judge what is left.

### The list of stages

[stages.txt](../../measured-boot/stages.txt) is the stage table below as a file, with thirteen stages:

- six `named` stages, for which no event of their own is expected: the enclave firmware, the OEI, the System Manager,
  the Cortex-M7 image, U-Boot SPL and the firmware TPM's trusted application;
- six `event` stages: BL31, OP-TEE, U-Boot proper, the kernel, its command line and the initrd;
- one `ima-list` stage, IMA, which is recorded in the kernel's IMA list and not in this log.

Nothing in the boot measures the first five named stages. The firmware TPM's trusted application is measured with the
stage that holds it: it is an early application, and its bytes are part of `tee.bin`, which SPL measures as OP-TEE. An
event of its own in the log belongs to no stage. `stage-events` is a `FAIL` for such an event only when every `event`
stage of the list has its register, event type and event data. While one of them is `unset`, the check returns `UNKNOWN`
before it reads the log. It does not judge events of the type `EV_NO_ACTION`.

BL31, OP-TEE and U-Boot proper have the register, event type and event data that the U-Boot SPL patch writes. The other
three event stages have none yet. So with this list `stage-events` is `UNKNOWN`, and the check fails on every capture.
The comments of the file give its format.

`python3 -I scripts/measured-boot-check.py gaps` reads no capture. It prints one line, which is `PASS` when the list has
the stages of the stage table, and when the list and the stage sections of [measured-boot.md](../ftpm/measured-boot.md)
name each other with none left out.

### Variables and exit status

| Variable of `make` | Default | Meaning |
|---|---|---|
| `MB_CAPTURE` | none, required | the capture directory |
| `MB_STAGES` | `measured-boot/stages.txt` | the list of stages |

A path that holds a dollar sign is refused on the command line of `make`. Set it in the environment:
`MB_CAPTURE='<dir>' make measured-boot-check`.

The script itself is called as `python3 -I scripts/measured-boot-check.py [--stages FILE] CAPTURE_DIR`. It exits 0 when
every line is `PASS`, 1 when one is not, and 2 on a usage error or when `CAPTURE_DIR` is not a directory. `make` turns
either failure into its own exit status 2, and also ends with 2 when `MB_CAPTURE` is not set.

### What is tested

Both tests write their captures at run time and need no board and no TPM. None of these captures comes from the board.

- `test/measured_boot_check_test.sh`, part of `make test`: each check with captures that pass, fail and cannot be
  judged; the format of the list of stages; `gaps` on the repository's list and pages and on altered copies; cut and
  altered files; usage errors. It needs `openssl`.
- `test/integration/measured_boot_test.sh` (`make integration-test-measured-boot`): the `make` target from end to end. A
  capture passes, a copy with one event altered fails, the repository's list stays `UNKNOWN`, and a path is never run
  as a command. Without `openssl` it uses unsigned captures and expects `quote-signature` to be `UNKNOWN`.

## The target

When built, the row makes the board's boot measured end to end: each stage after the boot
ROM measures the next before running it, records a TCG event, and the events
reach the firmware TPM's registers and an event log the kernel reads, so that a
quote over the registers replays from the log. The stage-by-stage
reading of the pinned sources, what each stage does today and what closing
each gap would take, is [measured-boot.md](../ftpm/measured-boot.md); this file
is the row's target and its acceptance.

## Stage table

The acceptance capture carries one event for each stage below that is measured. The row of the kernel, command line and
initrd is three stages, with one event each. IMA records in its own list, not in this event log.

| Stage | Measured by | What is recorded | Today (pinned sources) |
|---|---|---|---|
| Boot ROM, enclave firmware | nothing in this tree | named, with the reason: the ROM and the enclave authenticate the first container and write no event log; that the enclave's signed report covers it is unconfirmed | [measured-boot.md](../ftpm/measured-boot.md#boot-rom-and-enclave) |
| OEI | nothing in this tree | named, with the reason: runs before SPL, and no earlier stage in this tree measures it; the enclave authenticates it in the first container; that the enclave's signed report covers it is unconfirmed | [measured-boot.md](../ftpm/measured-boot.md#oei) |
| System Manager | nothing in this tree | named, with the reason: loaded by the ROM and enclave flow; that the enclave's signed report covers it is unconfirmed | [measured-boot.md](../ftpm/measured-boot.md#system-manager) |
| Cortex-M7 image | nothing in this tree | named, with the reason: in the first container, loaded by the ROM and enclave flow; that the enclave's signed report covers it is unconfirmed | [measured-boot.md](../ftpm/measured-boot.md#cortex-m7-image) |
| First boot loader (U-Boot SPL) | nothing in this tree | named, with the reason: loaded by the ROM and enclave flow, and no earlier stage in this tree measures it | a patch makes it write the event log of BL31, OP-TEE and U-Boot proper; not built into an image and not booted yet ([measured-boot.md](../ftpm/measured-boot.md#u-boot-spl)) |
| Secure monitor (TF-A BL31) | its loader | its digest, in the event log handed on | SPL's patch writes its event, `SECURE_RT_EL3`; OP-TEE is built to forward the log, not run on a board |
| Secure OS (OP-TEE OS) | its loader | its digest, in the event log handed on; OP-TEE forwards the log to the firmware TPM | SPL's patch writes its event, `SECURE_RT_EL1_OPTEE`; forwarding is built in, not run on a board |
| Firmware TPM trusted application | its loader, inside the OP-TEE image | named, with the reason: an early application, whose bytes are part of the measured `tee.bin`; it replays the handed log into its registers at start | replay is built in, not run on a board |
| Boot loader (U-Boot proper) | its loader | its digest | SPL's patch writes its event, `BL_33`; OP-TEE is built to forward the log, not run on a board |
| Kernel, command line, initrd | the boot loader, on a board whose firmware TPM storage is in replay-protected memory | one event each, extended into the firmware TPM and appended to the log the kernel reads; on any other board the three are stated as not measured | no log; the boot loader has a firmware TPM driver in the `rpmb` selection only, built and not run on a board, and nothing in it opens the TPM yet; reaching the TPM from it needs the TPM's storage outside the REE file system |
| User space (IMA) | the kernel | the IMA list, extended into the firmware TPM once the TPM is present when IMA starts | TPM-bypass: the list is a log checked against the built image ([ima.md](../hsm-self-defence/ima.md)) |

The first OEM container holds the OEI, the System Manager, the Cortex-M7 image and U-Boot SPL
([boot-image.yaml](../../scripts/ahab/boot-image.yaml)). OP-TEE is built with
`TRUSTED_IMX95_OPTEE_EVENT_LOG` `on`: it hands SPL's log to the firmware TPM, which extends its events. No image with
these parts has been built or booted yet.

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
of the stage table that the board measures, states the kernel, its command line
and the initrd as not measured where the board's firmware TPM storage is not in
replay-protected memory, and the same capture with one event altered fails the
check.

Blocked on the decision to program the replay-protected storage key, deferred to
the v1 release candidate: with the firmware TPM's storage in replay-protected
memory, a boot stage extends the firmware TPM directly, and a rolled-back copy of
the TPM's storage is refused at boot. It is shown on the first board provisioned
at the station, with one event for every stage of the table that is measured.

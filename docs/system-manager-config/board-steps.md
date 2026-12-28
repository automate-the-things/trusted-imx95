# System Manager configuration: board steps

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

This page is for the person at the board. It gives the order of the board steps of the
[plan](../plans/379.md) ("Board steps"), the commands that record and judge them, and what each verdict line means.
**Nothing on this page was run on a board.** The rules that hold for every step are in
[architecture.md](architecture.md#board-steps).

## Before a step

- Each step loads its container into RAM by serial download, or boots it from a removable microSD. A microSD boot is for
  observation only: its verdict is `OBSERVED` at best, and it does not count as a RAM pass.
- No step writes the eMMC, the RPMB or a fuse, sends a life-cycle command, arms tamper detection or needs rework of the
  board. Removing the card and a power cycle return the board to what it had.
- The person who runs the step takes the fuse readings, one before the capture starts and one after it ends; in step
  B2 the second one comes after the terminal session. They are read only. The method is that of steps F1 and F2 of the
  [device-lifecycle board validation](../device-lifecycle/board-validation.md#steps): the same command, the same words
  and the same order both times. The commands on this page read no fuse. No page names the words to read for these
  steps, so the run record names them.
- A capture directory is outside this repository and is never committed.

## One capture

1. Take the first fuse reading.
2. Start the capture with the label of the step and the route:

   ```sh
   SM_CONSOLE_DEV=/dev/serial/by-id/<System Manager console> SM_AP_CONSOLE_DEV=/dev/serial/by-id/<Cortex-A55 console> \
     SM_CONSOLE_SECONDS=<seconds> SM_CONSOLE_STEP=b1 SM_CONSOLE_ROUTE=ram SM_CONSOLE_CAPTURE=<new directory> \
     make sm-console-capture
   ```

3. Power the board or load the container. Type nothing while the capture runs.
4. When the capture has ended, take the second fuse reading. In step B2, take it later:
   [The typed commands of B2](#the-typed-commands-of-b2).
5. Put the readings into the capture directory as `fuses-before.txt` and `fuses-after.txt`.
6. Judge the capture:

   ```sh
   SM_CONSOLE_STEP=b1 SM_CONSOLE_CAPTURE=<directory> SM_CONSOLE_IMAGE_OUT=<image output directory> make sm-console-check
   ```

Name the consoles under `/dev/serial/by-id/` or `/dev/serial/by-path/`. A name such as `/dev/ttyUSB0` can be another port
the next time, and step `b6` does not accept it.

| Variable | Used by | Meaning |
|---|---|---|
| `SM_CONSOLE_DEV`, `SM_AP_CONSOLE_DEV` | capture | The serial devices of the System Manager and the Cortex-A55 console |
| `SM_CONSOLE_BAUD`, `SM_AP_CONSOLE_BAUD` | capture | Their line rates, default 115200 |
| `SM_CONSOLE_SECONDS` | capture | How long to record, 1 to 3600 |
| `SM_CONSOLE_ROUTE` | capture | `ram` or `media` |
| `SM_CONSOLE_STEP` | both | Capture: `b1`, `b2`, `b4-wdog`, `b4-lockup` or `b6` |
| `SM_CONSOLE_CAPTURE` | both | The capture directory |
| `SM_CONSOLE_IMAGE_OUT` | check, step `b1` | The image build's output directory |
| `SM_CONSOLE_PROOF` | check, step `b6` | The capture directory of step `b2` |
| `SM_CONSOLE_TRANSCRIPT` | check, step `b2` | The log of the terminal program in which the monitor commands were typed |
| `SM_CONSOLE_CONFIG` | check, step `b2` | The patched board file of a `make system-manager` build, in the `tree-<n>` directory of its output |

Give a value that holds a dollar sign through the environment, as above. After `make` it is refused.

[cli.md](cli.md#record-of-the-serial-consoles) describes both commands in full.

## Order

1. **B1**, with the mode 0 container that holds the `m33_image.bin` of `make system-manager`. The System Manager, the
   secure world and Linux start, with no ELE or V2X error. Its capture is also the record that B6 judges.
2. **B4**, once the two M7 test builds exist: one that stops serving `WDOG5` (label `b4-wdog`) and one that locks up
   (label `b4-lockup`). Take one capture for each, long enough to hold the fault and the boot after it. On the RAM route
   the board waits for a download again after the reset: load the same container a second time, without a power cycle in
   between, while the capture keeps running.
3. **B2**, once it is decided that a person may type the monitor commands: a capture with label `b2` of the mode 2
   development image, with nothing typed. B6 needs this capture as proof. The commands come after that capture has
   ended: [The typed commands of B2](#the-typed-commands-of-b2).
4. **B6**: step `b6` on the capture of B1, with the capture of B2 as `SM_CONSOLE_PROOF`.
5. **B3, B5 and B7**, by hand, with the M7 firmware of trusted-firmware's `imx95` row.

## The typed commands of B2

Whether a person may type on this console, and on which mode 2 development image, is not decided
([plan](../plans/379.md), question Q10). Until it is, type nothing. This step has not been run on a board.

A person types; no script does. Only the commands of
[`system-manager/monitor-readonly-commands.txt`](../../system-manager/monitor-readonly-commands.txt) are allowed, exactly
as they stand there. Today that is one command, `lm info`. Another monitor command may change the board.

In mode 2 the System Manager prints the line `Press key to enter monitor mode.` at boot, before any input (imx-sm at
`sm_commit` of [`sm.lock`](../../system-manager/sm.lock), `sm/boot/sm.c:116-118`). It is the monitor string to expect in
the passive capture. That the line is received on the board is not verified.

1. Take the first fuse reading and the capture with label `b2` as above, and wait until the capture has ended. Two readers
   of one device split its bytes, so the terminal program must not be open while the capture runs. Leave the board
   powered: the commands belong to the same boot.
2. Open the System Manager console in your terminal program with its log switched on. The log file is the transcript.
   Keep it outside this repository; it is never committed.
3. Type a command of the list and press Enter. Do not correct a typing error in the line: a corrected line does not
   match the list.
4. Wait for the next prompt, `>$ `, before you stop the log. An answer with no prompt after it counts as cut short, and
   so does one after which the terminal program writes a closing line of its own. Before the first prompt the log may hold
   only the lines the monitor prints there: an opening line of the terminal program makes `b2-commands` `UNKNOWN`.
5. Close the terminal program. When the session has ended, take the second fuse reading, and put both readings into the
   capture directory as `fuses-before.txt` and `fuses-after.txt`.
6. Judge the step, with the board file of the build that the image was made from:

   ```sh
   SM_CONSOLE_STEP=b2 SM_CONSOLE_CAPTURE=<directory> SM_CONSOLE_TRANSCRIPT=<terminal log> \
     SM_CONSOLE_CONFIG=out/system-manager/tree-1/configs/other/mx95frdm-pro.cfg make sm-console-check
   ```

[board-check.md](../secure-world/board-check.md) records the console's transmit as unreliable and does not say in which
direction, so neither direction is trusted. A damaged echo or answer is `UNKNOWN`: the check repairs and guesses nothing.
Type the command again with a new log file, and judge that log.

No command of the list prints two of the three things B2 compares: the fault reactions and the power-domain owners. So
`b2-fault-reactions` and `b2-pd-owners` are always `UNKNOWN`, and the summary of `b2` is never `PASS`: it is `UNKNOWN`, or
`FAIL` when a line fails. Read the other lines one by one.

## Verdict lines

Each line is `PASS`, `FAIL` or `UNKNOWN`. `UNKNOWN` means that the check could not be made; it is never a pass.

| Line | Step | What `PASS` says |
|---|---|---|
| `capture` | all | The record is complete, both consoles were read to the end, and the label is right. If not, every line is `UNKNOWN` |
| `fuses-unchanged` | all | The two fuse readings are byte-identical |
| `b1-system-manager` | `b1` | The System Manager answered the kernel's request for the reset reason |
| `b1-secure-world` | `b1` | BL31, OP-TEE and the kernel's OP-TEE driver are those of `secure-world/bsp.lock`. The detail names what was not judged |
| `b1-linux` | `b1` | Linux of the named build started on the route of the capture |
| `b1-ele-error`, `b1-v2x-error` | `b1` | No line matched the word lists. Another form of error can exist: read the lines the detail counts |
| `b2-monitor` | `b2` | The capture, with nothing typed, shows a monitor string on the System Manager console |
| `b2-reference` | `b2` | The board file passes the fault-posture check and the power-domain check. If not, the next lines but `b2-commands` are `UNKNOWN` |
| `b2-commands` | `b2` | Every command line of the transcript is on the list, and no other line can be a damaged one. `FAIL`: a command that must never be typed is in it |
| `b2-lm-list` | `b2` | The monitor lists the LMs of the board file, with the same numbers and names |
| `b2-fault-reactions`, `b2-pd-owners` | `b2` | Never `PASS`: no listed command prints them |
| `b4-system-reset` | `b4-wdog`, `b4-lockup` | A second boot followed, and its reset reason is the expected one |
| `b6-no-monitor` | `b6` | No monitor string on the System Manager console, with proof that this console was the one read |
| `SUMMARY sm-console <step>` | all | Every line passed on the RAM route. `OBSERVED`: every line passed on a microSD boot |

The check has no expected reset reason and no ELE or V2X word list yet, because these values are not yet read from the
pinned sources. Until they are, `b4-system-reset`, `b1-ele-error` and `b1-v2x-error` are `UNKNOWN`, and B1 and B4 cannot
pass. Read them before these steps are run. It is also open whether the passive capture receives the line that a mode 2
build prints at boot ([The typed commands of B2](#the-typed-commands-of-b2)). If it does not, `b2-monitor` and
`b6-no-monitor` cannot pass.

## Not scripted

- Loading the container, the boot switch, the power and the card. [board-boot.md](../platform-image/board-boot.md)
  records the routes for its own steps.
- Any byte to a console, and the fuse readings: the person does both.
- B3: its verdict is what the M7 firmware reports for each request, and this repository does not hold that firmware.
- B5: it needs the M7 test build. A Cortex-A55 console that falls silent proves nothing: a hang, a pulled cable and a
  shutdown look the same.
- B7: the requests and reads are made by hand on the debug image.
- The M7's console in B4: whether LM1 restarted on its own before the reset shows there. The check reads only the
  Cortex-A55 console.

## Not proven without the board

- Which host device is which console: UM12527 Rev. 1.0 §2.19 leaves the mapping of the debug ports open. The line rate
  of the System Manager console is open too.
- That opening and setting a serial device leaves the board alone, and that the record is clean on the real adapter.
- That a mode 0 build prints nothing on the System Manager console, and that the passive capture receives the boot line
  of a mode 2 build.
- That the reset-reason line reaches the Cortex-A55 console at the image's log level, and that the reason survives to the
  second boot on each route.
- The reset reasons B4 expects, and the form of an ELE or V2X error line.
- That the read-only fuse reading works on each route.
- That the echo and the answer of a typed monitor command have the form that the list records from the source.

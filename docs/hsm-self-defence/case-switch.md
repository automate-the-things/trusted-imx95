# hsm-self-defence: the case-open switch

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-23
> Conflicts with this document are defects. Fix them here first.

Tamper stage 1 is a cover switch on a free SoC GPIO of the J15 expansion header, read by
Linux on the A55. The design is checked offline only; nothing here was tried on a board. The
overlay source
[`imx95-frdm-pro-case-switch.dtso`](../../platform-image/recipes-kernel/linux/files/imx95-frdm-pro-case-switch.dtso)
is built only on request, as a second device tree (see [Building it](#building-it)), and no
board applies it. The detector's collector reads the line `case-open` with `gpioget` and
writes its level to `/run/hsd-a55/case-switch`, the reader's default path (see
[the A55 detector](a55-detector.md#the-command-and-the-collector)).

This note picks the pin, the wiring and the polarity, and gives the device-tree
overlay that names the line.

## The choice

| Item | Value |
|------|-------|
| Pad | `GPIO_IO24` |
| J15 pin | 18 |
| GND pin | 20 |
| GPIO | GPIO2 bit 24 |
| Pin function | `IMX95_PAD_GPIO_IO24__GPIO2_IO_BIT24` (`imx95-pinfunc.h`), GPIO input |
| Pin config | `0x31e`, internal pull-up |
| Line name | `case-open` |

`test/platform_image_case_switch_test.sh` reads this table and fails when the overlay
names another pad, J15 pin or GPIO bit.

## Why this pin

**J15.** J15 is the 2x20 2.54 mm expansion header (UM12527 Rev. 1.0, connector table,
p. 7, and §2.20, p. 22; design files 95794 rev B1, netlist). The SoC pads wired straight to it are
`GPIO_IO02` (pin 3), `IO03` (5), `IO04` (7), `IO14` (8), `IO15` (10), `IO17` (11),
`IO18` (12), `IO27` (13), `IO22` (15), `IO23` (16), `IO24` (18), `IO25` (22), `IO07`
(26), `IO05` (29), `IO06` (31), `IO12` (32), `IO13` (33), `IO19` (35), `IO16` (36),
`IO26` (37), `IO20` (38) and `IO21` (40). GND is on pins 6, 9, 14, 20, 25, 30, 34
and 39.

**Pads ruled out.**

- J15 pins 19, 21, 23 and 24 go through an analog switch shared with SPI3 (design
  files 95794 rev B1, netlist, U12).
- `GPIO_IO00` and `GPIO_IO01` reach J15 pins 27 and 28 only through 0-ohm resistors
  (R13 and R14, both fitted; design files 95794 rev B1, netlist and BOM), not straight. Their
  pull-down at reset (IMX95RM Rev. 7 §7.1.2, Table 32, p. 212) does not count against them:
  `GPIO_IO24` has the same one.
- `GPIO_IO14`, `IO15`, `IO36` and `IO37` are granted to the M7 by the stock System
  Manager configuration (`configs/other/mx95frdm-pro.cfg` at the `imx-sm` commit in
  `system-manager/sm.lock`). The same file grants every other `GPIO_IO` pad, `GPIO_IO24`
  included, and the GPIO2 controller to the non-secure A55, which sets the pin mux through
  the System Manager (SCMI). This repository's patches to the file change neither grant.
- Every pad the pinned board device tree uses (next list).

**What the pinned device tree uses.** Read from the public NXP kernel fork at tag
`lf-6.18.37-2.1.0` (<https://github.com/nxp-imx/linux-imx/tree/lf-6.18.37-2.1.0>, the
tag in `platform-image/manifest.lock`): `arch/arm64/boot/dts/freescale/imx95-19x19-frdm-pro.dts`
and the only device-tree file it includes, `imx95.dtsi`; the pin functions from
`imx95-pinfunc.h` at the same tag.

- `GPIO_IO` pads muxed by any node: `IO04`/`IO05` (LPUART6), `IO08` (GPIO2 bit 8,
  the LPSPI3 chip select), `IO09`-`IO11` (LPSPI3), `IO28`/`IO29` (LPI2C3),
  `IO30`/`IO31` (LPI2C4), `IO32`/`IO35` (PCIe CLKREQ) and `IO34` (GPIO5 bit 14, an
  interrupt line). `imx95.dtsi` muxes none.
- SoC GPIO lines claimed by any node: GPIO2 bit 8 (chip select), GPIO3 bits 0 and 7,
  and GPIO5 bits 8 and 14 (interrupts). The only line names and the only line held at
  boot are on the PCAL6524 I/O expander, not on a SoC GPIO controller.
- The `gpio2` node has no pin control of its own in the board file, so the overlay's
  `pinctrl-0` on it replaces nothing.

**Free J15 pads left:** `GPIO_IO02`, `IO03`, `IO06`, `IO07`, `IO12`, `IO13` and `IO16`
to `IO27`. `GPIO_IO24` on pin 18 is one of
them, and its neighbour, pin 20, is GND: one two-pin jumper position covers both.

## Wiring

- A normally-closed switch (closed while the lid is shut) between J15 pin 18
  (`GPIO_IO24`) and J15 pin 20 (GND), on two female jumper wires pushed onto the
  header pins.
- Removable: pulling the two wires restores the board as shipped. No soldering, no
  rework, no cut trace.
- Nothing is driven: the pad is an input and the switch only ties it to GND.

## Polarity

The pad's internal pull-up holds the line high; the closed switch pulls it to GND.

| State | Line reads |
|-------|------------|
| Lid closed (switch closed) | `0` |
| Lid open (switch open) | `1` |
| Wire cut or pulled off | `1` |
| No switch fitted | `1` |
| Signal wire shorted to GND, or to the GND wire | `0` |
| Switch contact stuck closed | `0` |

Only an open circuit is guaranteed to read like an open lid: a cut or
unplugged wire, or no switch fitted, never hides an opening. Other faults can:
a short between the two wires, the signal shorted to ground anywhere, or a
contact that is stuck closed (welded, jammed or bridged) all hold the line at
`0`, and a lid opening is then not seen. This wiring does not detect them. The detector
records the raw level only (`case_switch.level`); that `1` means "open" is this wiring's
meaning, applied by whatever reads the record.

## Electrical facts

These come from documents and source files, not from a measurement.

- **Pin config.** `0x31e` is the value the pinned board file gives the `GPIO_IO34` interrupt
  input and the LPUART6 pads. It means pull-up on (bit 9), pull-down off (bit 10), X4 drive
  strength and fast slew (IMX95RM Rev. 7 §33.3.2.158, pp. 1413-1415).
- **Pull-up strength.** At 3.3 V about 37 kOhm (18 to 72); at 1.8 V about 22 kOhm (12 to 49)
  (IMX95CEC Rev. 8, Table 36, p. 37). These values are indicative: that data sheet covers the
  commercial parts, and the board carries the automotive-grade MIMX9596AVZXNAC.
- **I/O voltage.** 3.3 V: both `NVCC_GPIO` balls of the SoC are tied to `VDD_3V3` (design files
  95794 rev B1, netlist).
- **State at reset.** The pad comes up as GPIO2 bit 24 with a pull-down (IMX95RM Rev. 7 §7.1.2,
  Table 32, p. 216), and a GPIO's direction resets to input (§40.7, p. 1951). The pad's JTAG
  output is alternate function 5, which is not the reset choice (§33.3.2.30, pp. 1218-1219).
  So nothing drives the pad at reset, and a closed switch needs no series resistor for that.
- **Who may set the pad.** The System Manager grants `PIN_GPIO_IO24` and `GPIO2` to the
  non-secure A55 (lines 954 and 747 of `configs/other/mx95frdm-pro.cfg` at the pinned `imx-sm`
  commit).

## Not confirmed

- **The board reading.** That the line reads `0` with the lid closed and `1` with it open is
  **not confirmed** on a board; [the board check](#the-board-check) would show it.
- **Earlier boot software.** The reset state above does not cover what the software that runs
  before Linux does with the pad: **not confirmed.**

## Building it

The kernel append, `platform-image/recipes-kernel/linux/linux-imx_%.bbappend`,
always names the overlay source in `SRC_URI`, in one plain line: a local file in the
layer, copied into the kernel's work directory with the append's other files, with no
network fetch. Only the task that compiles and installs it and the second device tree
follow `TRUSTED_IMX95_CASE_SWITCH`, which defaults off (`??= ""`) and which no image
recipe or configuration file in the layer sets.

With `TRUSTED_IMX95_CASE_SWITCH = "1"`, the task `do_case_switch_dts` (after
`do_patch`, before `do_configure`) places the overlay next to the board device trees
in the kernel's `arch/arm64/boot/dts/freescale/` directory and adds the kernel's own
overlay rule
(`imx95-19x19-frdm-pro-case-switch-dtbs := imx95-19x19-frdm-pro-trusted.dtb imx95-frdm-pro-case-switch.dtbo`,
applied with `fdtoverlay` at build time, the base built with symbols), and
`freescale/imx95-19x19-frdm-pro-case-switch.dtb` is added to `KERNEL_DEVICETREE`. The
result is a second device tree, deployed next to the image's own
`imx95-19x19-frdm-pro-trusted.dtb`.

The overlay is applied to the trusted device tree, the image's own. So the second device
tree carries what the trusted one adds to the NXP board device tree: the `no-map`
reservation over the secure window, and the CMA pool's `alloc-ranges` above it
([linux-reservations.md](../secure-world/linux-reservations.md)). The overlay changes
neither.

Unset, the default, the task is not added and `KERNEL_DEVICETREE` is unchanged. In a
build directory that was never built with the switch on, nothing from the overlay is
compiled, installed or deployed, and the copy in the work directory is read by nothing.

Nothing selects the second file at boot: the board keeps booting its own device tree.
Booting the second one is a manual, reversible choice of device tree at the boot
loader, made for the board check below.

On a build host (the build is not run in CI):

1. Set `PLATFORM_IMAGE_DIR` to a fresh directory of its own, used only for builds with the
   switch on. The task does not replace an overlay rule that is already in a directory's kernel
   source, so do not reuse one that was built with the switch on from another revision of the
   append. Put `TRUSTED_IMX95_CASE_SWITCH = "1"` in `build/conf/auto.conf` under it.
   `scripts/platform-image-build.sh` does not pass the variable through the environment and
   refuses configuration it did not write unless `ALLOW_DIRTY=1`, which records the build as
   `platform_image_dirty=yes`.
2. `ALLOW_DIRTY=1 make platform-image`.
3. The build runs the device-tree gate before it publishes (see [Build check](#build-check)).
   `make platform-image-dt-check DEPLOY=<deploy directory>` runs the gate again on its own. Give it
   BitBake's deploy directory: the published output does not hold the second device tree.
4. Never build a release in that directory, not even with `conf/auto.conf` removed. With the
   switch on, `imx95-19x19-frdm-pro-trusted.dtb` also carries the symbols node (`__symbols__`),
   and the overlay rule stays in that directory's kernel source.

### Build check

`scripts/platform-image-build.sh` runs the device-tree gate on every `*.dtb` in the deploy
directory before it publishes anything. A finding ends the build with nothing published, and
nothing skips the gate.

**Switch on.** A build of the production image (`make platform-image`, no `PI_DEBUG`) from commit
`41c542f0` with the switch on passed the gate and published. The build's own gate run and
`make platform-image-dt-check` on the same deploy directory both ended
`SUMMARY platform-image-dt: PASS (6 dtb, 12 checker runs, 0 failed, 0 unreadable)`. The six are
the two device trees, `imx95-19x19-frdm-pro-trusted.dtb` and
`imx95-19x19-frdm-pro-case-switch.dtb`, each under its own name and its two link names.

For the second device tree:

- The secure window passes: `PASS reservation` on `/reserved-memory/sm-secure@8a000000`,
  `PASS coverage` on `0x8A000000-0x8DFFFFFF`, and `PASS pool` on `/reserved-memory/linux,cma`
  at `0x8E000000-0xFEFFFFFF`.
- `rcec@1,0` is reported as `INFO open`, not as a FAIL, as on the trusted device tree: it is a
  named open finding ([dma-posture.md](../secure-world/dma-posture.md)).
- Decompiled with `dtc`, it differs from the trusted device tree only in the overlay's pin
  group, the GPIO2 pin control properties and the GPIO2 line names, where bit 24 is `case-open`.
- It is in the deploy directory only. It is not in the published output and not in the image's
  boot partition, so booting it means copying it to the boot medium by hand.

The build is recorded as `platform_image_dirty=yes`, because the switch is set in
`conf/auto.conf`. It is not a release build.

**Switch off.** `KERNEL_DEVICETREE` holds `imx95-19x19-frdm-pro-trusted.dtb` only, and no
case-switch device tree is built or deployed.

`test/platform_image_case_switch_test.sh` checks the append statically (the default off, the plain
`SRC_URI` line, the guards on the task and on `KERNEL_DEVICETREE`, exactly one overlay rule
and its `dtb-` line in the task, no other file in the layer naming the overlay or the variable),
and compiles the overlay alone with `dtc`. The toolchain image installs `dtc` and sets
`REQUIRE_DTC=1`, so there the compile is required: a missing `dtc` fails the test, and
so does an overlay `dtc` cannot compile (the test also shows `dtc` refusing a copy
with one closing brace removed). Elsewhere, without `dtc` on `PATH`, the compile is
skipped with a note.

## The board check

Read only, no writes, no change to the board's software beyond a reversible boot of
the overlay:

1. Booted on the second device tree ([Building it](#building-it)), list the lines (`gpioinfo`) and find
   `case-open` on the controller of GPIO2.
2. Read it with `gpioget`, lid closed and then lid open: `0` then `1`. Pull one jumper
   wire: `1`.
3. A read before the overlay is applied says nothing about the lid. The pad then has its
   reset pull-down (IMX95RM Rev. 7 §7.1.2, Table 32, p. 216), so the line should read `0` even
   with the lid open. Without the overlay the line also has no name, so `gpioget` has to be
   given the controller and the bit. Nothing is written to the line in either case.

## What is not done

- The second device tree passes the image gate ([Build check](#build-check)),
  but no board has booted it. The default build neither builds nor selects it: the overlay
  source is in the kernel's `SRC_URI` in every build, but only the opt-in task reads it. An
  overlay needs the base device tree's symbols to resolve `&scmi_iomuxc` and `&gpio2`, so it
  is applied at build time onto a base built with symbols.
- The line reaches the reader as a plain file through the GPIO character device:
  `hsm-self-defence/a55/detector-collect.sh` runs
  `gpioget --numeric --strict --by-name case-open` (libgpiod 2), an input-only read with
  no bias and no active-low, and writes the raw level `0` or `1` to
  `/run/hsd-a55/case-switch`; on any other answer it writes no file (see
  [the A55 detector](a55-detector.md#the-command-and-the-collector) and
  [the input paths](a55-input-paths.md#case-open-switch)). Host-tested with a fake
  `gpioget`; not run on a board. Without the overlay no line carries the name, so the
  input reads as absent. An opt-in boot unit runs the collector
  ([the image recipe](a55-detector.md#the-image-recipe)); no image installs it by default. On a board without the
  overlay or without `gpioget` the collector reports the case switch as not available on
  stderr and still exits 0, so the boot unit does not fail. Only those two
  are not available; a `gpioget` that is there and fails any other way (another exit
  status or message, or no clean `0` or `1`) is a failed read: the old file is removed,
  the collector says the read failed on stderr and exits 1.
- The SoC `TAMPER0`/`TAMPER1` pads have no GPIO function (IMX95RM Rev. 7 §7.1.2, Table 32, p. 212)
  and stay out of scope: arming them, the J6 rework, and any fuse or life-cycle step need the owner's approval and are not planned.

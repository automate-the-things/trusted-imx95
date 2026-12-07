# hsm-self-defence: the case-open switch

Status: issue #307 (part of #26 and #283), decided on paper and checked offline only.
Nothing here was tried on a board. The overlay source
[`imx95-frdm-pro-case-switch.dtso`](../../platform-image/recipes-kernel/linux/files/imx95-frdm-pro-case-switch.dtso)
is built only on request, as a second device tree (see [Building it](#building-it)); no
build of it has been recorded yet, and no board applies it. The detector's collector reads
the line `case-open` with `gpioget` and writes its level to `/run/hsd-a55/case-switch`, the
reader's default path (see [the A55 detector](a55-detector.md#the-command-and-the-collector)).

The owner chose tamper stage 1 on 2026-11-30:
a cover switch on a free SoC GPIO of the J15 expansion header, read by Linux on the
A55. This note picks the pin, the wiring and the polarity, and gives the device-tree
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
p. 7; design files 95794 rev B1, netlist). The SoC pads wired straight to it are
`GPIO_IO02` (pin 3), `IO03` (5), `IO04` (7), `IO14` (8), `IO15` (10), `IO17` (11),
`IO18` (12), `IO27` (13), `IO22` (15), `IO23` (16), `IO24` (18), `IO25` (22), `IO07`
(26), `IO05` (29), `IO06` (31), `IO12` (32), `IO13` (33), `IO19` (35), `IO16` (36),
`IO26` (37), `IO20` (38) and `IO21` (40). GND is on pins 6, 9, 14, 20, 25, 30, 34
and 39.

**Pads ruled out.**

- J15 pins 19, 21, 23 and 24 go through an analog switch shared with SPI3 (design
  files 95794 rev B1).
- `GPIO_IO00` and `GPIO_IO01` reach J15 pins 27 and 28 only through 0-ohm resistors,
  and reset to a GPIO with a pull-down (IMX95RM Rev. 7 §7.1.2, p. 212).
- `GPIO_IO14`, `IO15`, `IO36` and `IO37` are granted to the M7 by the stock System
  Manager configuration (tamper survey, "A cover switch Linux can read").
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
`0`, and a lid opening is then not seen. This wiring does not detect them. The detector records the raw level only (`case_switch.level`); that `1` means
"open" is this wiring's meaning, applied by whatever reads the record.

## Not confirmed

- **The pull-up bit.** `0x31e` is the pin config the pinned board file gives the
  `GPIO_IO34` interrupt input and the LPUART6 pads. That bit 9 (`0x200`) enables the
  pull-up and bit 10 (`0x400`) the pull-down is our reading of the i.MX 9 pad-control
  layout, **not confirmed**: no public source read for this note states it. The
  coordinator checks it against the pad-control register of `GPIO_IO24` in IMX95RM
  Rev. 7.
- **The pull-up strength:** **not confirmed.**
- **The pad's I/O voltage** (the supply of the `GPIO_IO` pad group, 3.3 V or
  1.8 V): **not confirmed.** The switch only ties the pad to GND, so either works.
- **The reset function of `GPIO_IO24`.** One of its alternate functions is a JTAG
  output. If the pad drives anything before the overlay's pin mux applies, a closed
  switch would short that output to GND until then. **Not confirmed**; the coordinator
  checks the reset column of IMX95RM Rev. 7 §7.1.2 before wiring. A 1 kOhm resistor in
  series with one jumper wire would limit the current and still read `0` against the
  internal pull-up, but this is not needed unless the check finds a driven pad.
- **The System Manager's pin grant.** On the i.MX 95 the A55 sets pin mux through the
  System Manager (SCMI); whether the stock configuration lets the A55 set `GPIO_IO24`
  is not confirmed.

## Building it

The kernel append, `platform-image/recipes-kernel/linux/linux-imx_%.bbappend`,
always names the overlay source in `SRC_URI`, in one plain line: a local file in the
layer, copied into the kernel's work directory with the append's other files, with no
network fetch. Only the task that compiles and installs it and the second device tree
follow `TRUSTED_IMX95_CASE_SWITCH`, which defaults off (`??= ""`) and which no image
recipe or configuration file in the layer sets.

With `TRUSTED_IMX95_CASE_SWITCH = "1"`, the task `do_case_switch_dts` (after
`do_patch`, before `do_configure`) places the overlay next to the board device tree
in the kernel's `arch/arm64/boot/dts/freescale/` directory and adds the kernel's own
overlay rule
(`imx95-19x19-frdm-pro-case-switch-dtbs := imx95-19x19-frdm-pro.dtb imx95-frdm-pro-case-switch.dtbo`,
applied with `fdtoverlay` at build time, the base built with symbols), and
`freescale/imx95-19x19-frdm-pro-case-switch.dtb` is added to `KERNEL_DEVICETREE`. The
result is a second device tree, the board device tree with the overlay applied,
deployed next to the first.

Unset, the default, the task is not added and `KERNEL_DEVICETREE` is unchanged:
nothing from the overlay is compiled, installed or deployed, and the copy in the
work directory is read by nothing.

Nothing selects the new file at boot: the board keeps booting its own device tree.
Booting the second one is a manual, reversible choice of device tree at the boot
loader, made for the board check below.

On a build host (the build is not run in CI):

1. Put `TRUSTED_IMX95_CASE_SWITCH = "1"` in `conf/auto.conf` of the build directory
   (`build/conf/` under `PLATFORM_IMAGE_DIR`). `scripts/platform-image-build.sh` does
   not pass the variable through the environment and refuses configuration it did not
   write unless `ALLOW_DIRTY=1`, which records the build as `platform_image_dirty=yes`.
2. `ALLOW_DIRTY=1 make platform-image`.
3. `make platform-image-dt-check DEPLOY=<dir>` on the deploy directory: it checks every
   `*.dtb`, the new one included.
4. Remove `conf/auto.conf` before the next release build.

**Build-host result: not recorded yet.** No build with the variable set has been run;
`test/platform_image_case_switch_test.sh` checks the append statically (the default off, the plain
`SRC_URI` line, the guards on the task and on `KERNEL_DEVICETREE`, the overlay rule, no
other file in the layer naming the overlay or the variable),
and compiles the overlay alone only where `dtc` is on `PATH`, which no CI image
provides.

## The board check (later, by the coordinator)

Read only, no writes, no change to the board's software beyond a reversible boot of
the overlay:

1. Booted on the second device tree ([Building it](#building-it)), list the lines (`gpioinfo`) and find
   `case-open` on the controller of GPIO2.
2. Read it with `gpioget`, lid closed and then lid open: `0` then `1`. Pull one jumper
   wire: `1`.
3. Before the overlay, the same `gpioget` read shows the pad's state with the stock
   pin mux; nothing is written to the line in either case.

## What is not done

- The second device tree has not been built on a build host yet, and no board has
  booted it; the default build neither builds nor selects it. The overlay source is
  in the kernel's `SRC_URI` in every build, but only the opt-in task reads it. A plugin needs the base device tree's symbols to resolve
  `&scmi_iomuxc` and `&gpio2`; the second device tree is applied at build time onto a
  base built with symbols (see [Building it](#building-it)).
- The line reaches the reader as a plain file through the GPIO character device:
  `hsm-self-defence/a55/detector-collect.sh` runs
  `gpioget --numeric --strict --by-name case-open` (libgpiod 2), an input-only read with
  no bias and no active-low, and writes the raw level `0` or `1` to
  `/run/hsd-a55/case-switch`; on any other answer it writes no file (see
  [the A55 detector](a55-detector.md#the-command-and-the-collector) and
  [the input paths](a55-input-paths.md#case-open-switch)). Host-tested with a fake
  `gpioget`; not run on a board. Without the overlay no line carries the name, so the
  input reads as absent. Nothing runs the collector at boot yet.
- The SoC `TAMPER0`/`TAMPER1` pads have no GPIO function (IMX95RM Rev. 7 §7.1.2
  Table 32, p. 212) and stay out of scope: arming them, the J6 rework, and any fuse or
  life-cycle step are owner approval required, not planned.

# hsm-self-defence: the case-open switch

Status: issue #307 (part of #26 and #283), decided on paper and checked offline only.
Nothing here was tried on a board. The overlay source
[`imx95-frdm-pro-case-switch.dtso`](../../platform-image/recipes-kernel/linux/files/imx95-frdm-pro-case-switch.dtso)
is built only on request, as a second device tree (see [Building it](#building-it)); no
build of it on the image's own board tree has been recorded yet, and no board applies it. The detector's collector reads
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
  and reset to a GPIO with a pull-down (IMX95RM §7.1.2).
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
  coordinator checks it against the pad-control register of `GPIO_IO24`
  (IMX95RM).
- **The pull-up strength:** **not confirmed.**
- **The pad's I/O voltage** (the supply of the `GPIO_IO` pad group, 3.3 V or
  1.8 V): **not confirmed.** The switch only ties the pad to GND, so either works.
- **The reset function of `GPIO_IO24`.** One of its alternate functions is a JTAG
  output. If the pad drives anything before the overlay's pin mux applies, a closed
  switch would short that output to GND until then. **Not confirmed**; the coordinator
  checks the reset column of IMX95RM §7.1.2 before wiring. A 1 kOhm resistor in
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
`do_patch`, before `do_configure`) places the overlay next to the board device trees
in the kernel's `arch/arm64/boot/dts/freescale/` directory and adds the kernel's own
overlay rule
(`imx95-19x19-frdm-pro-case-switch-dtbs := imx95-19x19-frdm-pro-trusted.dtb imx95-frdm-pro-case-switch.dtbo`,
applied with `fdtoverlay` at build time, the base built with symbols), and
`freescale/imx95-19x19-frdm-pro-case-switch.dtb` is added to `KERNEL_DEVICETREE`. The
result is a second device tree, the trusted board tree with the overlay applied,
deployed next to the first. The trusted tree, `imx95-19x19-frdm-pro-trusted.dtb`, is the
image's own board tree: the BSP tree plus the `no-map` reservation over the secure window
and the CMA pool's `alloc-ranges` above it
([linux-reservations.md](../secure-world/linux-reservations.md)). The overlay touches
neither, so the second device tree carries both.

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
2. `ALLOW_DIRTY=1 make platform-image`. Before it publishes, the build itself runs the
   image gate, `scripts/platform-image-dt-check.sh`, on every `*.dtb` at the top of
   BitBake's deploy directory, the new one included. On a FAIL the build ends there and
   publishes nothing.
3. `make platform-image-dt-check DEPLOY=<dir>` on the same deploy directory runs the
   gate again on its own, for the record. The published output directory is not enough:
   it holds the trusted board tree but not the new file.
4. Remove `conf/auto.conf` before the next release build.

### Build check

No build with the rule above has been recorded, so there is no gate result for a second
device tree built on the trusted board tree. The two builds below are a record of commit
`b4aef5ea`. They predate that rule: the second device tree was then built on the BSP's
`imx95-19x19-frdm-pro.dtb`, and the image had no board tree of its own.

**Switch on.** The production image (`make platform-image`, no `PI_DEBUG`) was built
from commit `b4aef5ea` with
`TRUSTED_IMX95_CASE_SWITCH = "1"` in `conf/auto.conf` and `ALLOW_DIRTY=1`, as in the
steps above. The kernel built and deployed `imx95-19x19-frdm-pro-case-switch.dtb`
next to the board device tree and the ten other device trees of `KERNEL_DEVICETREE`.
The build was stopped after the kernel's deploy and before the image was assembled, so
no `.wic`, `SHA256SUMS` or `build-info.txt` exists for it: the device trees below were
read from the kernel's deploy output.

| Device tree | sha256 |
| --- | --- |
| `imx95-19x19-frdm-pro-case-switch.dtb` (new) | `3dea28a78dac1d33fba08ecef00523d326f0eaec1365e5bd8926a9fac027d96d` |
| `imx95-19x19-frdm-pro.dtb` (the board) | `38206590c64ec3ed3ddde090c344afc0987c353ef12ddb348011423e95282982` |
| `imx95-19x19-frdm-pro-aqr113c.dtb` | `e860a67739fa141783ed116bf23f3f3d98fd0689ce10f574e5a997f93b39dc24` |
| `imx95-19x19-frdm-pro-aud-hat.dtb` | `386428e83444fb06f45dafad8b25f874d4b8f86aae799c85545537721cc73d05` |
| `imx95-19x19-frdm-pro-dual-os08a20-isp.dtb` | `b6a03946408ed26d91dff5c6e0d2b7baa17472937edfdd70ae8f57294f52f60b` |
| `imx95-19x19-frdm-pro-inmate.dtb` | `df17f914cbdb5a368f372a9fa42b7a763ec830873e41c140b45d67ebee8ff38f` |
| `imx95-19x19-frdm-pro-neutron.dtb` | `edaf69c7ab1701543d7a0832eae8e206e1f2ea3faea3d92a63ed5c625bf742c8` |
| `imx95-19x19-frdm-pro-os08a20-combo-isp.dtb` | `d12211dbc1c9dc93c6fc58661b10aee70cbb30a4e5b5f816f907d449a898c3a5` |
| `imx95-19x19-frdm-pro-os08a20-isp.dtb` | `c8b38a6b1be8849b400b0e1eba7e1086b3dc7fd2ef435b73cc8d467ed90aa642` |
| `imx95-19x19-frdm-pro-root.dtb` | `a1df1eebebc3c65d4e1f4415405bcc7f23da54f6ccbe7afed6c397e52dbacf00` |
| `imx95-19x19-frdm-pro-waveshare-7inch-c-panel.dtb` | `94cd1741e8958f80ae2f683b9884a6112524ae848f0c530db7694de35af62a8c` |

`make platform-image-dt-check DEPLOY=<dir>` on a directory holding these eleven files
did **not** pass: `SUMMARY platform-image-dt: FAIL (11 dtb, 22 checker runs, 22 failed, 0 unreadable)`.
On the new file alone it ended in
`SUMMARY platform-image-dt: FAIL (1 dtb, 2 checker runs, 2 failed, 0 unreadable)`, and
its output was line for line the output of the board device tree checked alone under
the same file name: `pool` and `coverage` FAIL on the secure window
(`/reserved-memory/linux,cma`, `0x8A000000`-`0x8DFFFFFF`) and `dt-master` FAIL on
`rcec@1,0`. Those are the findings
[dma-posture.md](../secure-world/dma-posture.md#42-image-gate-verdict-on-the-recorded-inputs)
records for every stock blob: the overlay added no finding and removed none, and the gate
passed on no device tree of that build. The gate has since passed on the trusted board tree
without the overlay
([dma-posture.md](../secure-world/dma-posture.md#the-gate-on-a-real-deploy-directory)).

With the switch on, the image's `IMAGE_BOOT_FILES` was unchanged (parsed with
`bitbake-getvar`): it named `Image`, `tee.bin` and the ten other device trees, not the
new one. The new device tree was in the kernel's deploy output only and was not written
to the boot partition; booting it means copying it to the boot medium by hand.

**Switch off.** The production image was then built from the same tree with the
variable removed, in the same build directory with the same sstate cache, download
directory and `PLATFORM_IMAGE_REPRO_STAMP`. The build passed. Read out of its `.wic`
without mounting (mtools), the boot partition holds 12 files: `Image`, `tee.bin` and
the ten device trees of the table above other than the new one, each with the sha256
the table gives; no case-switch device tree is in the boot partition or in the
kernel's deploy output. The parsed metadata (`bitbake-getvar`, both build directories
with the same configuration) agrees with main: with the switch off, only the kernel's
`SRC_URI` differs, by `file://imx95-frdm-pro-case-switch.dtso`; `KERNEL_DEVICETREE`,
the kernel's task list, `IMAGE_INSTALL` and `IMAGE_BOOT_FILES` are equal. With the
switch on, `KERNEL_DEVICETREE` gains `freescale/imx95-19x19-frdm-pro-case-switch.dtb`
and the task list gains `do_case_switch_dts`; nothing else of those differs. Main's
image itself was not built for this check, so no file-by-file comparison of the two
images is claimed.

`test/platform_image_case_switch_test.sh` checks the append statically (the default off, the plain
`SRC_URI` line, the guards on the task and on `KERNEL_DEVICETREE`, the overlay rule, no
other file in the layer naming the overlay or the variable),
and compiles the overlay alone with `dtc`. The toolchain image installs `dtc` and sets
`REQUIRE_DTC=1`, so there the compile is required: a missing `dtc` fails the test, and
so does an overlay `dtc` cannot compile (the test also shows `dtc` refusing a copy
with one closing brace removed). Elsewhere, without `dtc` on `PATH`, the compile is
skipped with a note.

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

- No build of the second device tree on the trusted board tree has been recorded, and no
  gate result for it. The one recorded build ([Build check](#build-check)) was made on the
  BSP tree, before the rule changed, and failed the image gate. No board has booted either; the default build neither builds nor selects it. The overlay source is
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
  input reads as absent. Nothing runs the collector at boot yet. On a board without the
  overlay or without `gpioget` the collector reports the case switch as not available on
  stderr and still exits 0, so a boot unit that runs it does not fail. Only those two
  are not available; a `gpioget` that is there and fails any other way (another exit
  status or message, or no clean `0` or `1`) is a failed read: the old file is removed,
  the collector says the read failed on stderr and exits 1.
- The SoC `TAMPER0`/`TAMPER1` pads have no GPIO function (IMX95RM §7.1.2) and stay out of scope: arming them, the J6 rework, and any fuse or
  life-cycle step are owner approval required, not planned.

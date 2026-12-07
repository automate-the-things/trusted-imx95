# The power-domain slice map

The i.MX 95 splits its power into 23 power-domain (mix) slices, indices 0 to 22 (IMX95RM Rev. 7 §19.3.1,
Table 100, p. 619). It also has 21 memory slices (Table 101, p. 620), which this map does not list. This page
gives, for each slice, five things:

- the System Manager's name for it;
- whether it is on when the Cortex-M33 boots;
- what it powers;
- its resets and isolation;
- the agent that holds it in this repository's patched System Manager configuration.

The machine-readable form is [`system-manager/power-domains.txt`](../../system-manager/power-domains.txt).
[`scripts/sm-pd-map-check.sh`](../../scripts/sm-pd-map-check.sh) checks it in every `make system-manager` run, right
after the grants checks ([build.md](build.md)), and fails the build when the map and the patched configuration
disagree. `scripts/sm-pd-map-check.sh --print system-manager/power-domains.txt` prints it as a table.

This page states facts only. What the Cortex-M7 does to the network on tamper is owner question 1 of
[m7-resource-map-survey.md](m7-resource-map-survey.md), section 9, and is not decided here.

## Sources

- The slices, the default states and the controls come from IMX95RM Rev. 7:
  - §19.3.1, Table 100 (p. 619): the slices.
  - Table 106 (p. 624): the state of each slice when the Cortex-M33 boots.
  - Table 96 (pp. 614-615): the reset regions.
  - Table 97 (p. 615): the individual resets.
  - Table 98 (p. 616): the isolation controls.
  - Fig. 40 (p. 398): the power architecture.
- The System Manager names come from imx-sm at the commit `system-manager/sm.lock` pins. `DEV_SM_PD_<x>` in
  `devices/MIMX95/sm/dev_sm_power.h` equals `PWR_MIX_SLICE_IDX_<x>` in `devices/MIMX95/drivers/fsl_power.h`, and
  those indices run in the same order as Table 100. All 23 names were confirmed there. The manual's slice
  "DRAM" is `PD_DDR` in imx-sm.
- What each slice powers comes from the device configuration of the same commit, `devices/MIMX95/configtool/*.cfg`,
  which puts every resource in a power domain. Bookkeeping entries, such as the TRDC, CMU and block-control
  registers, are left out of the list.
- The owners come from the patched `configs/other/mx95frdm-pro.cfg` (patches 0001 to 0003), with the device
  configuration's defines resolved. The check derives every owner from that file in each build (see
  [What the check enforces](#what-the-check-enforces)) and also holds the owners against
  [`m7-grants.txt`](../../system-manager/m7-grants.txt) and [`ap-s-grants.txt`](../../system-manager/ap-s-grants.txt).

## The slices

Each entry gives the index and the manual's name, then the imx-sm name and the state when the Cortex-M33 boots.
Every slice has a functional reset on reset region 0 (Table 96, p. 614), so the entries list only the further
resets.

The System Manager (LM0) holds these, or no agent holds them at all:

- **0 ANA**, `PD_ANA`, on. It powers the analog top (ANATOP) and the ADC. No reset region is recorded for it.
- **1 AON**, `PD_AON`, on. It powers the Cortex-M33 itself, the EdgeLock enclave and its six messaging units, the
  fuse block, GPIO1, eDMA1, CAN FD 1 and LPIT1. The enclave and Cortex-M33 resets are in this slice (Table 96,
  p. 614).
- **2 BBSM**, `PD_BBSM`, on. It powers the battery-backed non-secure module (BBNSM).
- **4 CCMSRCGPC**, `PD_CCMSRCGPC`, on. It powers the clock controller, the system reset controller and the general
  power controller.
- **12 DRAM**, `PD_DDR`, on. It powers the DDR controller and the DDR PHY. The DDR PHY has an individual reset
  (Table 97, p. 615).
- **16 HSIO_WAON**, `PD_HSIO_WAON`, on. The device configuration puts no resource in it, and the patched
  configuration grants it to no agent. Whether the HSIO PHY resets and isolation are on this slice or on HSIO_TOP
  is not established (see HSIO_TOP below); the map records them as unknown on both.
- **19 NOC**, `PD_NOC`, on. It powers the interrupt controller (GIC), the SMMU and the on-chip RAM.
- **22 WAKEUP**, `PD_WAKEUP`, on. It powers eDMA2, CAN FD 2 to 5, LPUART3 and LPUART7, watchdogs 3 to 5, the debug
  access port, eARC, and the Cortex-M7's tightly coupled memories (the M7MIX memory entry). It has three more reset
  regions besides region 0 (Table 96, pp. 614-615): the JTAG power-on reset (1), the WDOG3/4 reset (2) and the
  WDOG5 reset (3). Its isolation cuts off eARC (Table 98, p. 616). The Cortex-M7 owns LPUART3
  ([m7-grants.txt](../../system-manager/m7-grants.txt)), but it does not hold the slice itself: the device
  configuration defines the always-on slices' names (ANA, AON, BBSM, CCMSRCGPC, HSIO_WAON, NOC and WAKEUP) as
  empty, so no grant of a resource in them carries the slice.

The Cortex-M7 LM ("M7") holds one slice:

- **17 M7**, `PD_M7`, off. It powers the Cortex-M7 platform (`M7P`). The M7 LM's configuration powers it up when the
  LM starts and down when the LM stops (`PD_M7 start=1, stop=2` in [m7-grants.txt](../../system-manager/m7-grants.txt);
  the check requires that line). The manual's sequence to reset the Cortex-M7 is to mask its lockup reset event and
  then pulse the M7MIX functional reset. WDOG5 is reset through the WAKEUP slice's region 3 (§19.3.11.4, p. 627).
  The Cortex-M7's tightly coupled memories are in WAKEUP, not here.

The secure agent of the Cortex-A55 LM ("AP-S") holds the core and platform slices:

- **5 to 10 A55C0 to A55C5**, `PD_A55C0` to `PD_A55C5`, off. Each powers one Cortex-A55 core.
- **11 A55P**, `PD_A55P`, off. It powers the Cortex-A55 cluster platform and its temperature sensor.

The A55 LM powers its own cores up and down when it starts and stops. The AP-S agent owns them (`A55C0 OWNER` to
`A55C5 OWNER` and `A55P OWNER` in [ap-s-grants.txt](../../system-manager/ap-s-grants.txt)).

The non-secure agent of the Cortex-A55 LM ("AP-NS", Linux) holds the media, I/O and network slices:

- **3 CAMERA**, `PD_CAMERA`, off. It powers the image signal processor, eight camera and eight image-sensing
  interfaces, the two MIPI CSI receivers, MIPI DSI and the MIPI PHY.
- **13 DISPLAY**, `PD_DISPLAY`, off. It powers the display controller and LVDS. The LVDS and display paths have
  individual resets (Table 97, p. 615).
- **14 GPU**, `PD_GPU`, off. It powers the GPU.
- **15 HSIO_TOP**, `PD_HSIO_TOP`, on. It powers both USB controllers and both PCIe controllers. The manual gives the
  high-speed I/O mix four individual resets, one each for the USB1, USB2, PCIe1 and PCIe2 PHYs (IRST_0 to IRST_3,
  Table 97, p. 615). Its isolation cuts off USB, the PLL and PCIe (Table 98, p. 616). The manual names these
  controls for the high-speed I/O mix without saying which of the two HSIO slices carries them, and no document
  held here settles it. The map records them as unknown on both HSIO_TOP and HSIO_WAON and claims neither.
- **18 NETC**, `PD_NETC`, off. It powers the Ethernet controller (NETC): its three ports `NETC0` to `NETC2`, the MDIO
  master `NETC_EMDIO0`, the timer `NETC_TIMER0` and the integrated endpoint block `NETC_IERB`. It also powers SAI2.
  See the next section.
- **20 NPU**, `PD_NPU`, on. It powers the neural processing unit.
- **21 VPU**, `PD_VPU`, off. It powers the video codec, the JPEG decoder and the motion-JPEG encoders and decoders.

These seven slices are AP-NS's because the patched configuration grants that agent devices in each one; for GPU,
those are the GPU's protected and non-protected interfaces (`GPU_PROT`, `GPU_NPROT`), while the GPU mix's
block-control registers (`BLK_CTRL_GPUMIX`) stay with the System Manager (LM0). Neither [m7-grants.txt](../../system-manager/m7-grants.txt) nor
[ap-s-grants.txt](../../system-manager/ap-s-grants.txt) names any of them, and the check fails if either one starts
to.

## Powering NETC off: what it cuts and what it does not

The NETC block sits in its own mix, NETCMIX (Fig. 40, p. 398). Its slice is index 18, `PD_NETC`, and it is off when
the Cortex-M33 boots (Table 106, p. 624). With the slice off:

- **Gated:**
  - The NETC controller: all three ports, the MDIO master, the timer and the integrated endpoint block. These are
    the resources the device configuration places in `PD_NETC`.
  - The Ethernet PHY/PCS logic. Its individual reset, IRST_0, belongs to the NETC slice (Table 97, p. 615), and the
    slice's isolation cuts off the Ethernet block (Table 98, p. 616).
  - SAI2, which imx-sm also places in `PD_NETC`.
  - Because the MDIO master is in the slice, the SoC has no MDIO path to the board's Ethernet PHYs while it is off.
- **Not gated:**
  - The Ethernet SerDes PHY's supply. The SerDes PHY runs from its own VDD_ETH rail rather than from a gated mix
    (Fig. 40, p. 398), so switching the slice off does not remove that supply.
  - The board's external Ethernet PHYs. They are board parts outside the SoC, with their own supplies and reset
    lines. Those are not established here ([m7-resource-map-survey.md](m7-resource-map-survey.md), section 8,
    item 2).

Who can switch it: in the patched configuration the slice belongs to AP-NS. The Cortex-M7 holds no grant on
`PD_NETC`; `PD_M7` is the only power domain its list names. How software controls a slice (§19.3.4, p. 622;
§19.3.7, p. 623; §19.3.12.1, p. 627):

- Software can switch a slice off or on when the slice's low-power mode setting allows it.
- Powering up needs the low-power handshake, and the access controller (TRDC) has to release the slice.
- The EdgeLock enclave takes part in a handshake before power-off and after power-up.
- When the general power controller runs the slices, the last active core switches a slice off and the first one
  switches it on.

## What the check enforces

[`scripts/sm-pd-map-check.sh`](../../scripts/sm-pd-map-check.sh) fails, naming the rule, unless all of these hold:

- Every row has nine columns.
- Each index from 0 to 22 appears exactly once, with the name, imx-sm name and boot state of the fixed list above.
- Every `PD_*` that the patched configuration or a grants file names, and every `PD_*` that the configuration gives
  an agent through an included file or a define, is mapped exactly once.
- Every owner is M7, AP-S, AP-NS or SM, and equals the owner the patched configuration gives the slice. The check
  reads that file the way imx-sm's configuration tool does: it follows `include` lines, drops comments, joins
  continued lines and expands the `NAME:` defines in order, wherever a name stands as a whole word, inside
  `key=value` tokens too (`pd=NO_PD`). A `pd=` or `api=` value that is still not a permission after that, or a
  define that never stops expanding, stops the check. Then:
  - an agent holds a slice when one of its lines grants rights on something that expands to that slice: the
    first `pd=` or `api=` on the line, in token order, is the slice's permission (configtool expands `api=` in
    place and reads the first `pd=`), and `none` there revokes an
    earlier grant to that agent;
  - an LM that switches a slice on or off at start or stop (`start=`, `stop=`) gives it to the LM's first agent;
  - a slice no agent holds is the System Manager's (SM), and a slice two agents hold fails the check.
- A grants file that names a slice makes its agent the owner. A slice owned by M7 or AP-S has to be named in that
  agent's list, and an M7 slice needs a `start=1, stop=2` line there.
- Every row carries an `IMX95RM-r7:p<page>` cite. The resets and isolation columns are free text that the check does
  not parse; `unknown` there means the manual does not settle it.

The fixed list, the default states and the cites come from the manual pages above. The owners come from the patched
configuration, checked in every build, so if a patch moves a slice to another agent, the map has to change in the
same reviewed diff.

## SCMI identifiers

Each numeric SCMI power-domain identifier equals the slice index above, for all 23 slices. At the commit
`system-manager/sm.lock` pins, `devices/MIMX95/sm/dev_sm_power.h` lines 71-93 define `DEV_SM_PD_ANA` to
`DEV_SM_PD_WAKEUP` as `PWR_MIX_SLICE_IDX_<x>`, and `devices/MIMX95/drivers/fsl_power.h` lines 55-77 define
`PWR_MIX_SLICE_IDX_ANA` = 0 to `PWR_MIX_SLICE_IDX_WAKEUP` = 22 in the order of this page. This answers
[m7-resource-map-survey.md](m7-resource-map-survey.md), section 8, item 3. The M7's one power-domain grant,
`PD_M7` = 17, is checked in every build against [`m7-scmi.txt`](../../system-manager/m7-scmi.txt)
([build.md](build.md), section 7c).

## Not recorded

- The 21 memory slices (Table 101, p. 620). Only their count is given.
- Any reset region of ANA.
- Which of the two HSIO slices carries the HSIO PHY resets and isolation (Table 97, p. 615; Table 98, p. 616). The
  map records them as unknown on both.

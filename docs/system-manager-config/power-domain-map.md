# The power-domain slice map

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

The design maps the i.MX 95's 23 power-domain (mix) slices (IMX95RM §19.3.1), indices 0 to 22
(IMX95RM §19.3.10). The memory slices are not part of this map. This page gives, for each slice, five things:

- the System Manager's name for it;
- whether it is on when the Cortex-M33 boots;
- what it powers;
- its resets and isolation;
- the agent that holds it in this repository's patched System Manager configuration.

The machine-readable form is [`system-manager/power-domains.txt`](../../system-manager/power-domains.txt).
[`scripts/sm-pd-map-check.sh`](../../scripts/sm-pd-map-check.sh) checks it in every `make system-manager` run, right
after the grants checks, and fails the build when the map and the patched configuration disagree. The build checks a
copy of the map, in `out/system-manager/pd-map/`, beside copies of the M7 and `AP-S` lists alone
([build.md](build.md), section 7a says why). `scripts/sm-pd-map-check.sh --print system-manager/power-domains.txt` prints it as a table.

This page states facts only. What the Cortex-M7 does to the network on tamper is in
[architecture.md](architecture.md): it shuts the AP LM down, and holds no grant on `PD_NETC` or on a PHY.

## Sources

- The slice names are checked against IMX95RM §19.3.1, the indices and boot states against IMX95RM §19.3.10, and the
  resets and isolation against IMX95RM §19.1.1. This page does not restate the manual. The map's own `cite` column
  names these three sections in every row.
- The System Manager names come from imx-sm at the commit `system-manager/sm.lock` pins. `DEV_SM_PD_<x>` in
  `devices/MIMX95/sm/dev_sm_power.h` equals `PWR_MIX_SLICE_IDX_<x>` in `devices/MIMX95/drivers/fsl_power.h`, and
  those indices run in the order of the map. The slice the map names
  DRAM is `PD_DDR` in imx-sm.
- What each slice powers comes from the device configuration of the same commit, `devices/MIMX95/configtool/*.cfg`,
  which puts every resource in a power domain. The blocks listed on this page and in the map are a selection, above
  all for AON and WAKEUP; the device configuration has the full list.
- The owners come from the patched `configs/other/mx95frdm-pro.cfg` (patches 0001 to 0004; 0004 only adds three
  fault lines to LM0's list and changes no owner), with the device
  configuration's defines resolved. The check derives every owner from that file in each `make system-manager` build (see
  [What the check enforces](#what-the-check-enforces)) and also holds the owners against
  [`m7-grants.txt`](../../system-manager/m7-grants.txt) and [`ap-s-grants.txt`](../../system-manager/ap-s-grants.txt).

## The slices

Each entry gives the index and the map's name, then the imx-sm name and the state when the Cortex-M33 boots.
The resets and isolation columns of the map record what the design relies on (IMX95RM §19.1.1); this page names only
the entries the design uses.

The System Manager (LM0) holds these, or no agent holds them at all:

- **0 ANA**, `PD_ANA`, on. It powers the analog top (ANATOP) and the ADC. It has one function reset region
  (IMX95RM §19.1.1).
- **1 AON**, `PD_AON`, on. It powers, among others, the Cortex-M33 itself, the EdgeLock enclave and its six messaging
  units, the fuse block, GPIO1, eDMA1, CAN FD 1 and LPIT1. It also powers LPTMR1, LPTPM1, MSGINTR1 and MSGINTR2, which
  the pinned configuration grants to the Cortex-M7.
- **2 BBSM**, `PD_BBSM`, on. It powers the battery-backed non-secure module (BBNSM).
- **4 CCMSRCGPC**, `PD_CCMSRCGPC`, on. It powers the clock controller, the system reset controller and the general
  power controller.
- **12 DRAM**, `PD_DDR`, on. It powers the DDR controller and the DDR PHY.
- **16 HSIO_WAON**, `PD_HSIO_WAON`, on. The device configuration puts no resource in it, and the patched
  configuration grants it to no agent. It has one function reset and none of the HSIO PHY resets
  (IMX95RM §19.1.1; see HSIO_TOP below).
- **19 NOC**, `PD_NOC`, on. It powers the interrupt controller (GIC), the SMMU and the on-chip RAM.
- **22 WAKEUP**, `PD_WAKEUP`, on. It powers, among others, eDMA2, CAN FD 2 to 5, LPUART3 and LPUART7, watchdogs 3
  to 5, the debug access port, eARC, and the Cortex-M7's tightly coupled memories (the M7MIX memory entry). It also
  powers LPTMR2 and TSTMR2, which the pinned configuration grants to the Cortex-M7. The
  Cortex-M7 owns LPUART3
  ([m7-grants.txt](../../system-manager/m7-grants.txt)), but it does not hold the slice itself: the device
  configuration defines the always-on slices' names (ANA, AON, BBSM, CCMSRCGPC, HSIO_WAON, NOC and WAKEUP) as
  empty, so no grant of a resource in them carries the slice.

The Cortex-M7 LM ("M7") holds one slice:

- **17 M7**, `PD_M7`, off. It powers the Cortex-M7 platform (`M7P`). The M7 LM's configuration powers it up when the
  LM starts and down when the LM stops (`PD_M7 start=1, stop=2` in [m7-grants.txt](../../system-manager/m7-grants.txt);
  the check requires that line). The Cortex-M7's tightly coupled memories are in WAKEUP, not here.

The secure agent of the Cortex-A55 LM ("AP-S") holds the core and platform slices:

- **5 to 10 A55C0 to A55C5**, `PD_A55C0` to `PD_A55C5`, off. Each powers one Cortex-A55 core.
- **11 A55P**, `PD_A55P`, off. It powers the Cortex-A55 cluster platform and its temperature sensor.

The A55 LM powers its own cores up and down when it starts and stops. The AP-S agent owns them (`A55C0 OWNER` to
`A55C5 OWNER` and `A55P OWNER` in [ap-s-grants.txt](../../system-manager/ap-s-grants.txt)).

The non-secure agent of the Cortex-A55 LM ("AP-NS", Linux) holds the media, I/O and network slices:

- **3 CAMERA**, `PD_CAMERA`, off. It powers the image signal processor, eight camera and eight image-sensing
  interfaces, the two MIPI CSI receivers, MIPI DSI and the MIPI PHY.
- **13 DISPLAY**, `PD_DISPLAY`, off. It powers the display controller and LVDS.
- **14 GPU**, `PD_GPU`, off. It powers the GPU.
- **15 HSIO_TOP**, `PD_HSIO_TOP`, on. It powers both USB controllers and both PCIe controllers. It also
  carries the individual resets of the four PHYs (USB1, USB2, PCIe1 and PCIe2), IR0 to IR3 in the map
  (IMX95RM §19.1.1). imx-sm agrees: `devices/MIMX95/drivers/fsl_reset.c` lines 298-335 drive all four
  through the HSIO_TOP slice. Which HSIO slice carries the USB, PLL and PCIe isolation is not settled: the manual names
  the slice HSIO, beside a separate HSIO WAON (IMX95RM §19.1.1), and no imx-sm code confirms which one is meant. The
  map records the isolation as `unknown` on both HSIO_TOP and HSIO_WAON.
- **18 NETC**, `PD_NETC`, off. It powers the Ethernet controller (NETC): its three ports `NETC0` to `NETC2`, the MDIO
  master `NETC_EMDIO0`, the timer `NETC_TIMER0` and the integrated endpoint block `NETC_IERB`. It also powers SAI2.
  See the next section.
- **20 NPU**, `PD_NPU`, on. It powers the neural processing unit.
- **21 VPU**, `PD_VPU`, off. It powers the video codec, the JPEG decoder and the motion-JPEG encoders and decoders.

These seven slices are AP-NS's because the patched configuration grants that agent devices in each one; for GPU,
those are the GPU's protected and non-protected interfaces (`GPU_PROT`, `GPU_NPROT`), while the GPU mix's
block-control registers (`BLK_CTRL_GPUMIX`) stay with the System Manager (LM0). Neither
[m7-grants.txt](../../system-manager/m7-grants.txt) nor
[ap-s-grants.txt](../../system-manager/ap-s-grants.txt) names any of them, and the check fails if either one starts
to.

## Powering NETC off: what it cuts and what it does not

The design relies on these facts about slice 18, `PD_NETC`, which is off when the Cortex-M33 boots
(IMX95RM §19.3.10). With the slice off:

- **Gated:**
  - The NETC controller: all three ports, the MDIO master, the timer and the integrated endpoint block. These are
    the resources the device configuration places in `PD_NETC`.
  - The Ethernet PHY/PCS logic. Its individual reset, IRST_0, belongs to the NETC slice (IMX95RM), which the map
    records in its resets column (IMX95RM §19.1.1).
  - SAI2, which imx-sm also places in `PD_NETC`.
  - Because the MDIO master is in the slice, the SoC has no MDIO path to the board's Ethernet PHYs while it is off.
- **Not gated:**
  - The Ethernet SerDes PHY's supply. The SerDes PHY runs from its own VDD_ETH rail (IMX95RM), so switching the
    slice off does not remove that supply. The rail is an external 0.8 V or 1.8 V supply (IMX95RM §17.8); that it
    stays up follows from this and is not stated in the manual.
  - The board's external Ethernet PHYs. They are board parts outside the SoC, with their own supplies and reset
    lines. Those are not established here.

Who can switch it: in the patched configuration the slice belongs to AP-NS. The Cortex-M7 holds no grant on
`PD_NETC`; `PD_M7` is the only power domain its list names. In this design an agent switches a slice only
through the System Manager, which holds the power controls (IMX95RM §19.3.7, IMX95RM §19.3.12.1). Which domain may
change a slice is set by the domain access control (IMX95RM §19.5).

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
- Every row carries a bare section cite, `IMX95RM§<section>[,§<section>...]`, with no revision and no page. The
  resets and isolation columns are free text that the check does not parse; `unknown` in the isolation column
  marks a control the map does not assign to one of the two HSIO slices.

The fixed list and the default states match IMX95RM §19.3.10. The owners come from the patched
configuration, checked in every `make system-manager` build, so if a patch moves a slice to another agent, the map has
to change in the same reviewed diff.

## SCMI identifiers

Each numeric SCMI power-domain identifier equals the slice index above, for all 23 slices. At the commit
`system-manager/sm.lock` pins, `devices/MIMX95/sm/dev_sm_power.h` lines 71-93 define `DEV_SM_PD_ANA` to
`DEV_SM_PD_WAKEUP` as `PWR_MIX_SLICE_IDX_<x>`, and `devices/MIMX95/drivers/fsl_power.h` lines 55-77 define
`PWR_MIX_SLICE_IDX_ANA` = 0 to `PWR_MIX_SLICE_IDX_WAKEUP` = 22 in the order of this page. The M7's one power-domain
grant,
`PD_M7` = 17, is checked in every `make system-manager` build against [`m7-scmi.txt`](../../system-manager/m7-scmi.txt)
([build.md](build.md), section 7c).

## Not recorded

- The memory slices.
- Which of the two HSIO slices carries the USB, PLL and PCIe isolation.

# M7 grants and resource identifiers at the pinned imx-sm

Row: `system-manager-config` (issue #379). Documentation only.

This page records, for the Cortex-M7 logical machine (LM1 `M7`), which grants and owned resources the pinned System
Manager board file gives it, and the identifiers the board file and the device files attach to them. Each entry cites
a file and line of the pinned source. It gives the board-file facts behind owner questions 255 to 259
in [owner-questions.md](../owner-questions.md); those questions stay open.

## 1. Source and pin

All paths are in `https://github.com/nxp-imx/imx-sm` at the commit [`system-manager/sm.lock`](../../system-manager/sm.lock)
pins (`sm_commit=eec232878ab7dd460f5a8f3767d39dc7e9412efa`, tag `lf-6.18.37-2.1.0`). Line numbers are those of the
unpatched files at that commit.

| Tag | File |
|---|---|
| B | `configs/other/mx95frdm-pro.cfg` (the board file; its SHA-256 is `sm_config_sha256` in `sm.lock`) |
| A | `devices/MIMX95/configtool/aonmix.cfg` |
| W | `devices/MIMX95/configtool/wakeupmix.cfg` |
| M | `devices/MIMX95/configtool/m7mix.cfg` |
| N | `devices/MIMX95/configtool/netcmix.cfg` |
| D | `devices/MIMX95/configtool/device.cfg` |

The repository's delta is [`system-manager/patches/`](../../system-manager/patches/): patch 0001 changes the M7 fault
reactions (B lines 433-437), patch 0002 removes the M7's test-only grants (B lines 369, 381-382, 404, 412), patches 0003
and 0004 do not touch the M7 block (0004 adds three fault lines to LM0's list, before it).
[`system-manager/m7-grants.txt`](../../system-manager/m7-grants.txt) is the M7 block after the four patches and is the file `scripts/sm-grants-check.sh` holds every build to.

## 2. The M7 logical machine

| Item | Value | Cite |
|---|---|---|
| Logical machine | LM1, `name="M7"`, `rpc=scmi`, `boot=2`, `skip=1`, `safe=seenv` | B 340 |
| TRDC domain id | `did=4` | B 340 |
| SCMI agent | `SCMI_AGENT0`, `name="M7"` | B 368 |
| Mailbox | `type=mu, mu=9, priority=high` (patch 0002 drops `test=8`) | B 369 |
| Channels | `db=0` a2p (CRC32, `test=default`), `db=1` p2a notify (`notify=24`), `db=2` p2a priority | B 370-375 |
| Block defaults | `OWNER: perm=rw, api=all`; `EXEC: perm=full`; `DATA: perm=rw` | B 344-347 |
| Boot mode | `MODE msel=1, boot=2` | B 356 |
| Start and stop | `PD_M7 start=1, stop=2` then `CPU_M7P start=2, stop=1`, in the default select and in `msel` 1 and 2 | B 351-352, 358-359, 363-364 |

The A55 logical machine is LM2 `AP` (B 443; `default`), which is why the M7's `LMM_2` grant (below) addresses it. Its
agents are `SCMI_AGENT1` `"AP-S"` on MU 1 (B 496-497) and `SCMI_AGENT2` `"AP-NS"` on MU 3 (B 563-564).

## 3. API grants of the M7

The grant lines of the M7 block are B 379-392. After patch 0002 the M7 holds:

| Grant | Right | Cite (B) |
|---|---|---|
| `SYS` | ALL | 392 |
| `LMM_2` (the A55 LM) | ALL | 389 |
| `FUSA` | ALL | 388 |
| `RTC` | PRIV | 390 |
| `SENSOR_TEMP_ANA` | ALL | 391 |
| `BUTTON` | NOTIFY | 387 |
| `BRD_SM_CTRL_BUTTON` | NOTIFY | 379 |
| `BRD_SM_CTRL_PCA2131` | ALL | 380 |
| `BRD_SM_RTC_PCA2131` | ALL | 383 |
| `BRD_SM_SENSOR_TEMP_PF09`, `_PF5301`, `_PF5302` | SET | 384-386 |

Removed by patch 0002: `BRD_SM_CTRL_TEST` and `BRD_SM_CTRL_TEST_A` (B 381-382). The M7 block has no `PERF_*`,
`CLOCK_*` or `PD_*` API line; those come from owning `M7P` (section 5).

`SYS ALL` is held by the M7 and by the A55 secure agent (B 519), and only as `NOTIFY` by `AP-NS` (B 601). `LMM_2 ALL`
is held by the M7 alone; `AP-NS` holds `LMM_1 NOTIFY` (B 596).

## 4. Resources the M7 owns

Resource lines B 396-416, pins B 420-423, memory B 427-429.

| Resource | Right | Cite (B) | Defined in (power domain, TRDC slot) |
|---|---|---|---|
| `M7P` (CPU) | OWNER | 396 | M 39-42: `PD_M7`, `CLK_M7SYSTICK`, `PERF_M7`, `CPU_M7P` |
| `CAN_FD1` | OWNER | 397 | A 119: `PD_AON`, `MBC_A0=0.58` |
| `FSB` | READONLY | 398 | A 44: `PD_AON`, `MBC_A0=1.1` |
| `IRQSTEER_M7` | OWNER | 399 | A 163: `PD_AON`, `MBC_A0=0.104` |
| `LPIT1` | OWNER | 400 | A 101: `PD_AON`, `MBC_A0=0.47` |
| `LPTMR1` | OWNER | 401 | A 102-103: `PD_AON`, `MBC_A0=0.48` |
| `LPTMR2` | OWNER | 402 | W 61-63: `PD_WAKEUP`, `MBC_W0=0.77` |
| `LPTPM1` | OWNER | 403 | A 104: `PD_AON`, `MBC_A0=0.49` |
| `LPUART3` | OWNER | 404 | W 84-86: `PD_WAKEUP`, `MBC_W0=0.87` |
| `LPUART7` | OWNER | 405 | W 139-141: `PD_WAKEUP`, `MBC_W0=0.105` |
| `MSGINTR1`, `MSGINTR2` | OWNER | 406-407 | A 164-165: `PD_AON`, `MBC_A0=0.105`, `0.106` |
| `MU5_A` | OWNER | 408 | A 156: `PD_AON`, `MBC_A0=0.97` |
| `MU7_B` | OWNER | 409 | W 50: `PD_WAKEUP`, `MBC_W0=0.68` |
| `MU8_B` | OWNER | 410 | not in A, W or M (defined in another mix file) |
| `MU_ELE5` | OWNER | 411 | A 50: `PD_AON`, `MBC_A0=1.7`, `DFMT1`, `MDAC_A6=0` |
| `SYSCTR_RD` | READONLY | 413 | A 96: `PD_AON`, `MBC_A0=0.43` |
| `TSTMR2` | OWNER | 414 | W 53: `PD_WAKEUP`, `CLK_TSTMR2`, `MBC_W0=0.72` |
| `V2X_SHE1` | OWNER | 415 | not in A, W or M (defined in another mix file) |
| `WDOG5` | OWNER | 416 | W 58-59: `PD_WAKEUP`, `MBC_W0=0.75` |
| `PIN_GPIO_IO14`, `PIN_GPIO_IO15` | OWNER | 420-421 | pin resources |
| `PIN_GPIO_IO36`, `PIN_GPIO_IO37` | OWNER | 422-423 | pin resources |
| `M7MIX` memory | DATA `0x020380000` to `0x02047FFFF` | 427 | M 48: `PD_WAKEUP`, `MRC_W2=0` |
| `M7MIX` memory | DATA `0x04A060000` to `0x04A09FFFF` | 428 | M 48 |
| `DDR` | EXEC `0x080000000` to `0x089FFFFFF` | 429 | |

Notes on what the table shows:

- The board file gives the M7 both `LPUART3` (B 404) and `LPUART7` (B 405), and both pin pairs, `GPIO_IO14/15` and
  `GPIO_IO36/37` (B 420-423). Both UARTs are in `PD_WAKEUP` (W 84, 139), so `PD_WAKEUP` has to be on while either is
  used. Which UART the firmware uses is the firmware's choice.
- `MU_ELE5`, the EdgeLock enclave's mailbox for the M7, is owned by the M7 (B 411) and sits in `PD_AON` (A 50); `PD_AON`
  is an automatic power domain (D 57) and the Cortex-M33's own (power-domains.txt row 1).
- The M7's SCMI mailbox is MU index 9 (B 369). The MU resources the M7 owns are `MU5_A`, `MU7_B`, `MU8_B` (B 408-410).
  How the MU index maps to these resource names is not read from the board file.
- The M7's fault entries (B 433-437): `FAULT_M7_LOCKUP`, `FAULT_M7_RESET`, `FAULT_SW1`, `FAULT_WDOG5` react with
  `lm_reset` upstream and with `sys_reset` after patch 0001; `FAULT_SW0` reacts with `fusa` in both.

## 5. Power domains

The SM grants a power domain to the agent that owns a resource in it. Power-domain identifiers are the slice indices of
[power-domains.txt](../../system-manager/power-domains.txt) (column 1; sources in [power-domain-map.md](power-domain-map.md)).

| Power domain | Id (slice index) | Owner in the patched file | Why | Cite |
|---|---|---|---|---|
| `PD_M7` | 17 | M7 | start step 1 and stop step 2 of LM1 in every select; `M7P` carries it (M 39) | B 351, 358, 363; power-domains.txt line 44 |
| `PD_WAKEUP` | 22 | SM | automatic domain (D 62); holds the M7MIX TCM memory (M 48) and the M7's UARTs, timers and `WDOG5` | power-domains.txt line 49 |
| `PD_AON` | 1 | SM | automatic domain (D 57); holds `MU_ELE5` (A 50) | power-domains.txt line 28 |
| `PD_NETC` | 18 | AP-NS | every NETC resource is in it (N 43-71); `AP-NS` owns `NETC`, `NETC0` to `NETC2`, `NETC_ECAM`, `NETC_EMDIO0`, `NETC_IERB`, the `NETC_LDID*`, `NETC_PRB`, `NETC_TIMER0`, `NETC_VSI*` (B 818-840); the M7 owns none of them (B 396-416) | power-domains.txt line 45 |

`NETC` itself carries `CLK_ENETREF` and `CLK_ENETTIMER1` (N 39-42) and is owned by `AP-NS` (B 818). Consequently the
M7 holds no power-domain, clock or reset grant on the network side, and its route to taking the network down is the
`LMM_2` and `SYS` grants of section 3, as owner question 255
describes.

## 6. Performance domain and clocks

`PERF_M7` and `CLK_M7SYSTICK` are granted with `M7P` (M 39). `CLK_M7` and `CLK_BUSM7` are in the System Manager's own
LM0 block under "Modified via PERF protocol" with `ALL` (B 161, 180); the M7 has no clock line of its own. The M7's
UART, timer and watchdog clocks come with their resources (`CLK_LPUART3`, `CLK_LPUART7`, `CLK_LPTMR2` and
`CLK_TSTMR2` in W 53, 61, 84, 139; `CLK_LPTMR1` in A 102).

## 7. Corrections to earlier pages

Read against this board file, three statements of earlier notes on the M7 resource map,
since removed from this repository, are superseded:

- The board file does grant the M7 `SYS ALL` (B 392) and `MU_ELE5` (B 411), and owns `M7P` (B 396).
- The board file gives the M7 both `LPUART3` and `LPUART7` (B 404, 405), not one in place of the other.
- It gives the M7 all four pins, `GPIO_IO14/15` and `GPIO_IO36/37` (B 420-423), not one pair in place of the other.

[`m7-grants.txt`](../../system-manager/m7-grants.txt) and [`power-domains.txt`](../../system-manager/power-domains.txt)
already agree with the board file and the four patches line by line, so neither changes.

## 8. Not recorded here

- The numeric SCMI clock, performance-domain and reset-domain identifiers (for `CLK_M7SYSTICK`, `PERF_M7` and the
  M7's peripheral clocks) are enumerators in the System Manager's generated and device C headers and in Linux's
  `imx95-power.h` and `imx95-clock.h`; they are not stated in any board or device configuration file, and this page
  does not give them.
- The power-domain identifiers in section 5 are the slice indices recorded in `power-domains.txt`; the matching
  enumerators in the C headers are not re-read here.
- The definitions of `MU8_B` and `V2X_SHE1` are in mix files not listed in section 1.
- Patch 0002 (the removal of the M7's test grants) is settled: patches 0001 to 0004 are the accepted configuration (owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as written; plan 379, Q1).

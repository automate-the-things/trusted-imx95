# System Manager build: pins, command and reproducibility

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

NXP's System Manager (SM) is the Cortex-M33 firmware and stays NXP's code. This repository pins it, builds it, and
owns its board configuration through four reviewed patches (sections 6 to 7d). The build flashes nothing and signs
nothing: the image is a build output only. The requirement behind each patch is in
[architecture.md](architecture.md); every command, flag and exit code is in [cli.md](cli.md).

Line numbers of imx-sm files are those of the pinned commit.

## 1. The command and the pins

```sh
make system-manager                          # = scripts/sm-build.sh system-manager/sm.lock
make docker-run CMD='make system-manager'    # the same, in the devcontainer image (section 8)
```

The pins are in [`system-manager/sm.lock`](../../system-manager/sm.lock). They follow NXP's BSP release
`imx-6.18.37-2.1.0`, the platform image's baseline ([platform-image/build.md](../platform-image/build.md)).

| Pin | Value | Where it was read |
|---|---|---|
| Repository | `https://github.com/nxp-imx/imx-sm` | public |
| Tag | `lf-6.18.37-2.1.0` (annotated; `rel_imx_sm_2026q3` names the same commit) | `git ls-remote` |
| Commit | `eec232878ab7dd460f5a8f3767d39dc7e9412efa` | the tag, peeled |
| Board configuration | `mx95frdm-pro`, file `configs/other/mx95frdm-pro.cfg` | meta-imx machine `imx95-19x19-lpddr5-frdm-pro` |
| Configuration SHA-256 | `37d8f4c2b324cdc8dafb1de3f3f741850c86ca2e842880b9fdbdc16db72c1d63` | the file at the commit |
| Monitor mode | `M=0`, no debug monitor: the product image. The distro conf passes the same value to meta-imx's recipe, whose default is `M=2`. `M=2` is for development images only, which are never signed with the production key | `sm_monitor_mode` |
| Toolchain | Arm GNU Toolchain `15.2.rel1`, x86_64 host, `arm-none-eabi` | imx-sm's `TC_VERSION` default |
| Toolchain SHA-256 | `597893282ac8c6ab1a4073977f2362990184599643b4c5ee34870a8215783a16` | Arm's published `.sha256asc`, and the download |

What the script does, in order:

1. Parses the lock (never sources it): only the known keys, each once, each in its expected form.
   `--check` stops here, offline. A build then checks the digest of the patches against `sm_patch_sha256`.
2. Downloads the toolchain tarball once into `out/system-manager/cache/`, checks its SHA-256 on every run and
   extracts it fresh.
3. Fetches the tag once into a bare cache and fails unless it names the pinned commit.
4. Builds twice, each in its own fresh clone (`tree-1/`, `tree-2/`), and stops at the first failed step:
   1. checks the `.cfg` against its SHA-256, applies the patches in name order, and checks the patched file's SHA-256;
   2. checks the grants of the patched file: no `test` key in the M7 block (section 7), the M7, `AP-S` and `AP-NS` allowlists
      (section 7a), and the secure window (section 7b);
   3. checks the power-domain map ([power-domain-map.md](power-domain-map.md));
   4. checks the fault posture: every item must be closed ([fault-posture.md](fault-posture.md));
   5. runs `make config=mx95frdm-pro cfg`, then `make config=mx95frdm-pro M=<sm_monitor_mode> V=1 all`, as meta-imx's
      recipe does, with `SM_CROSS_COMPILE` set to the pinned toolchain and `SOURCE_DATE_EPOCH` set to the commit's
      time. The log is `build-<n>.log`;
   6. checks the generated `PERF_M7` permission (section 5) and the M7's SCMI manifest (section 7c);
   7. fails unless the image, the map and the ELF exist, and runs
      [`scripts/sm-monitor-check.py`](../../scripts/sm-monitor-check.py) `--lock <lock> --tree <tree> --log <build
      log>`:
      the tree must carry the lock's `sm_monitor_mode` ([monitor-check.md](monitor-check.md)).
5. Writes `m33_image.bin`, `SHA256SUMS` and `sm-manifest.txt` to `out/system-manager/` (gitignored), then fails unless
   the two images are byte-identical. The files are written in both cases; the manifest's `reproducible` line says
   which. The manifest holds every pin, `source_date_epoch`, `m7_perf_m7`, `m7_scmi_sha256`, `monitor_mode`,
   `monitor_check`, `build1_sha256`, `build2_sha256` and `reproducible`.

`SM_OUT`, `SM_JOBS` and `SM_SECURE_LOCK` change the output directory, the job count and the file that pins the secure
window ([cli.md](cli.md)).

[`test/sm_build_test.sh`](../../test/sm_build_test.sh) runs the script offline against a fake repository and
toolchain: the good path, the cache, a non-reproducible build, a failing build, every pin mismatch and every
malformed lock.

## 2. The reproducibility result

**Reproducible.** Two builds in two clean trees give the same bytes. With the pins of section 1 and patches 0001 to
0004, `m33_image.bin` is 144664 bytes with SHA-256
`d39f35891178ca9acaad5616338c8f731517bf42fb4bc94b0d4cf10c9c32b0f6`. Every run compares its two builds and fails when
they differ.

Two things would otherwise make them differ. imx-sm's `sm/makefiles/build_info.mak` writes the build date and time
into the generated `build_info.h` with `date +FORMAT`, which ignores `SOURCE_DATE_EPOCH`. Rather than
patch NXP's makefile, the script puts a small `date` first on the build's PATH that answers `date +FORMAT` with
the commit's time in UTC (`1788454215`) and passes any other call to the real `date`. The second is
the build directory: the two trees live at different paths, so equal images show that the path does not matter.

The same header also carries `SM_BRANCH`, `SM_BUILD` and `SM_COMMIT` from git. With the script's one-commit fetch
of the tag they are `HEAD`, `1` and `0xeec23287`; `SM_BUILD` is the first-parent commit count, so a full
clone gives another value. An image NXP's BSP build makes from the same commit may differ in it; that is
unconfirmed.

## 3. Where the configuration lives

- The source of truth is NXP's `configs/other/mx95frdm-pro.cfg` at the pinned commit, the base: the
  lock pins its SHA-256 and the build fails if it differs. This repository holds no copy; its delta is the four patches
  of sections 6 to 7d, which are the accepted configuration ([architecture.md](architecture.md), the four delta
  sections).
- `make cfg` turns it into the C headers in `configs/mx95frdm-pro/` of the build tree; they are build output,
  regenerated on every build, never carried.
- The file names the 19x19 EVK board port (`board=mcimx95evk`); its header comment still says "MX95 EVK".

## 4. How this repository carries its own changes

Each change is a patch, as patches 0001 to 0004 are (sections 6 to 7d):

1. A patch under `system-manager/patches/`, applied in name order, is a unified diff against the pinned upstream
   file, reviewed as a diff. The upstream file stays the base, so the reviewed change is the whole
   change, and a new NXP release is a rebase of the patch.
2. The lock carries the patches' digest and the patched file's; the script applies them after the upstream SHA-256
   check, before `make cfg`, and writes both digests to the manifest. The image's bbappend carries a byte-identical
   copy of each patch ([recipe-pins.md](recipe-pins.md), "Image delta").
3. If the change grows past a patch, the alternative applies:
   a new `.cfg` under a new name in `configs/`, beside NXP's unmodified file. Either way imx-sm itself is not
   forked.
4. Every change rebuilds the image, and with it the boot container, which must be re-signed with the OEM key.
   No key is used here.

## 5. The Cortex-M7 resources against the configuration's sections

This table lists what the pinned `mx95frdm-pro.cfg` gives the resources the Cortex-M7 firmware uses. The M7 is LM1
(`name="M7"`, SCMI agent 0);
"the M7's section" below is that LM's block. A **finding** is a change this repository needs; the table shows the
pinned file before the
patches, and sections 6 to 7d make the changes.

| Resource | Section of the `.cfg` | State at the pinned commit |
|---|---|---|
| M7 CPU `CPU_M7P`, power `PD_M7` | M7 LM, start/stop lines for `msel` 0, 1, 2 | Granted: the SM powers `PD_M7` and starts the CPU at LM start; `PD_M7` is also an M7 `test` resource |
| `M7P` (brings `PERF_M7`, `CLK_M7SYSTICK`) | M7 LM, Resources | Granted: the M7 owns `M7P` |
| `CLK_M7`, `CLK_BUSM7`, `CLK_ENET` | SM LM (LM0), API, the group changed through the Performance protocol | SM-held; the M7 reaches `CLK_M7` only through `PERF_M7` |
| `PERF_M7` explicit API line | M7 LM, API | **Not present.** The M7 keeps full rights on its own performance domain ([architecture.md](architecture.md#m7-grant-delta-patch-0002); Q8 of [docs/plans/379.md](../plans/379.md), accepted); whether the firmware needs them is not shown yet (board step B3). The PRO generated table gives ALL (`configs/mx95frdm-pro/config_scmi.h:96`), and every `make system-manager` checks that with `scripts/sm-perf-check.sh` (manifest line `m7_perf_m7=ALL`); the rest of the evidence is cited at the pinned revision only and stays provisional. `PERFORMANCE_LEVEL_SET` needs PRIV. An API line placed before `M7P  OWNER` would not lower it. |
| M7 console `LPUART7`; `LPUART3` | M7 LM, Resources | Granted: `LPUART7` owned; `LPUART3` owned (its `test` key dropped by 0002) |
| Pins `GPIO_IO36`, `GPIO_IO37` (also `GPIO_IO14`, `GPIO_IO15`) | M7 LM, Pins | Granted, all four. What they are wired to on the PRO is unconfirmed |
| M7 timers, CAN, watchdog, mailboxes (`LPIT1`, `LPTMR1/2`, `LPTPM1`, `CAN_FD1`, `WDOG5`, `MU5_A`, `MU7_B`, `MU8_B`, `IRQSTEER_M7`, `TSTMR2`) | M7 LM, Resources | Granted |
| EdgeLock mailbox `MU_ELE5` | M7 LM, Resources | Granted |
| Memory: M7MIX TCMs, DDR `0x80000000` to `0x89FFFFFF`, executable | M7 LM, Memory | Granted |
| SCMI channel: MU 9 (test MU 8), three CRC32-checked SMT channels | M7 LM, RPC Interface | Present |
| A55 LM control `LMM_2` | M7 LM, API | Granted, all rights |
| System power `SYS` | M7 LM, API | Granted, all rights (kept) |
| Fault reactions: M7 lock-up, M7 reset, `WDOG5`, `SW1` | M7 LM, Faults | Present, each `lm_reset`; `SW0` to the FuSa reaction. **Finding:** fail-open for the tamper responder; patch 0001 sets `sys_reset` (section 6) |
| `PD_NETC`, `NETC*`, `NETC_EMDIO0`, `BLK_CTRL_NETCMIX`, `PIN_ENET1_*`/`PIN_ENET2_*` | A55 non-secure agent (`AP-NS`), Resources and Pins | Owned by `AP-NS`, not the M7. No change: the tamper response shuts LM2 down with `LMM_SHUTDOWN` and does not use these resources ([architecture.md](architecture.md#power-domains-and-phys)) |
| Reset domains, `PD_WAKEUP` | none for the M7 | Not granted; whether the M7 needs them is still unconfirmed |

Two further points: LM1 carries `skip=1` (as LM2 does), whose effect on when the SM boots the M7 is not documented in
the sources read; and the SM's own debug UART is `LPUART2` (instance 2), owned by LM0.

The tamper response by `LMM_SHUTDOWN` or `SYSTEM_POWER_STATE_SET` is granted in the pinned file. The changes this table
points to are the M7 fault reactions; a `PERF_M7` line is not among them.

## 6. This repository's delta: the M7 fault reactions fail closed

The M7 faults take `sys_reset`. Requirement, acceptance criteria and revert:
[architecture.md, "M7 fault delta (patch 0001)"](architecture.md#m7-fault-delta-patch-0001). **Not yet run on a
board.**

The delta is
[`system-manager/patches/0001-m7-faults-fail-closed.patch`](../../system-manager/patches/0001-m7-faults-fail-closed.patch),
a unified diff against `configs/other/mx95frdm-pro.cfg` at the pinned commit. It changes four lines of the M7 LM
(LM1) Faults block, and nothing else; `FAULT_SW0` (the FuSa reaction) and every other line are unchanged.

| Line (upstream) | Before | After |
|---|---|---|
| 433 `FAULT_M7_LOCKUP` | `lm_reset` | `sys_reset` |
| 434 `FAULT_M7_RESET` | `lm_reset` | `sys_reset` |
| 436 `FAULT_SW1` | `lm_reset` | `sys_reset` |
| 437 `FAULT_WDOG5` | `lm_reset` | `sys_reset` |

Why: the M7 runs the trusted firmware and the tamper response. `lm_reset` restarts the M7 alone and leaves the A55
running unsupervised, which is fail-open. `sys_reset` restarts the A55 with the M7. A restart loop on a
persistent fault is the cost; `sys_shutdown` would avoid it and keep the board off until power is cycled.

Mechanism: [`sm.lock`](../../system-manager/sm.lock) holds `sm_patch_sha256` (the patches concatenated in name order)
and `sm_patched_config_sha256` (the file after they apply). `scripts/sm-build.sh` checks the patches' digest before
downloading anything, then in each build checks the upstream file's SHA-256, applies each patch in order with
`git apply`, checks the patched file's SHA-256, and builds. Either digest differing stops the build.
`test/sm_build_test.sh` covers both checks offline, and checks that the committed patch changes only those four
fault lines, each from `lm_reset` to `sys_reset` or `sys_shutdown`.
Any change to a patch rebuilds the image and the boot container, which must be re-signed.

## 7. This repository's second delta: the M7 LM's test-only grants dropped

Production builds carry no `test` keys. **Not yet run on a board.**

The delta is
[`system-manager/patches/0002-m7-no-test-grants.patch`](../../system-manager/patches/0002-m7-no-test-grants.patch),
applied after 0001 to `configs/other/mx95frdm-pro.cfg`. It changes only the M7 LM (LM1) block. The `Faults` lines,
`FAULT_SW0`, `SYS` and `LMM_2` are as 0001 leaves them. Its requirement, acceptance criteria and revert are in
[architecture.md, "M7 grant delta (patch 0002)"](architecture.md#m7-grant-delta-patch-0002).

| Line (0001's output) | Before | After | Reason |
|---|---|---|---|
| 369 `MAILBOX` | `type=mu, mu=9, test=8, priority=high` | `type=mu, mu=9, priority=high` | production builds carry no `test` keys |
| 370-371 `CHANNEL db=0` | `..., type=a2p, \` then `test=default` | **unchanged, kept** | the configuration tool stops with "missing default test channel" without it |
| 381-382 | `BRD_SM_CTRL_TEST ALL`, `BRD_SM_CTRL_TEST_A ALL` | removed | test-only grants |
| 404 | `LPUART3             OWNER, test` | `LPUART3             OWNER` | the `test` key drops, the ownership grant stays |
| 412 | `PD_M7               test` | removed | a `test` grant |

What stays, and why:

- `LPUART7` (the M7 console) and every other owned
  resource. `LPUART3` stays owned (`LPUART3 OWNER`): only its `test` key goes, the ownership grant is not touched.
- `PD_M7` power: the start/stop lines for `msel` 0, 1, 2 are untouched, so the SM still powers and starts the M7.
- `MU8_B` stays owned: it is an M7 mailbox resource, not a `test` key. The SCMI channel's test MU (8) was expressed
  as `test=8` on the `MAILBOX` line, so it is dropped with that key. Whether `MU8_B` is needed by the
  M7 firmware is not confirmed.
- `SYS`, `LMM_2`, `FUSA`, `RTC`, the sensors and the button.

Mechanism: [`sm.lock`](../../system-manager/sm.lock) carries the digest of all four patches in name order
(`sm_patch_sha256`) and that of the patched file (`sm_patched_config_sha256`). After the patched-file hash check,
`scripts/sm-build.sh`
refuses to build when the M7 LM block of the patched file holds a `test` key (other than `test=default`) or a
`BRD_SM_CTRL_TEST*` grant, or when
it finds no M7 block. `test/sm_build_test.sh` checks offline that 0002 touches only M7 block lines, that each removed
line carries `test` or `BRD_SM_CTRL_TEST`, that each added line is a removed one without the key, that no `Faults`,
`SYS` or `LMM_2` line is touched, and that the new check fails on a fake M7 block with a `test` key and passes without
one. The image and the boot container must be rebuilt and re-signed after any change.

Unconfirmed: whether a `test` key widens access in a release build. The configuration tool accepts the patched file,
as every build shows. It needs a default test channel, so `CHANNEL db=0` keeps `test=default`, and `sm-build.sh`
exempts exactly that key. Whether the tool can be satisfied another way is open.

## 7a. The M7 LM's grants are an allowlist

The M7 gets what it needs and nothing else. [`scripts/sm-grants-check.sh`](../../scripts/sm-grants-check.sh) `<patched
cfg> <allowlist>` extracts every
grant line of the M7 LM block (comments and blanks dropped, backslash continuations joined, whitespace collapsed,
sorted) and fails on a line the list lacks (`grants: UNLISTED`) and on a listed line the file lacks (`grants: STALE`).
A missing M7 block, an unreadable file and a missing or empty list each fail too. `scripts/sm-build.sh` runs it on the
patched file in every build, after the `test` key check, so an imx-sm bump or a new patch that widens the M7's grants
stops the build.

The list is [`system-manager/m7-grants.txt`](../../system-manager/m7-grants.txt) (61 lines), the M7 block after all
patches; 0003 and 0004 do not change that block. On the patched file the check prints `grants: OK (61 lines)`.
Regenerate the list with `scripts/sm-grants-check.sh --print <patched cfg>`
(`out/system-manager/tree-1/configs/other/mx95frdm-pro.cfg` after `make system-manager`). A change to it is a reviewed
diff that needs the owner's approval; it is not digest-pinned in `sm.lock`. `test/sm_build_test.sh` covers the check
offline, with a fake build whose patched file widens the M7 block.

The secure A55 agent, `AP-S`, has a list too: [`system-manager/ap-s-grants.txt`](../../system-manager/ap-s-grants.txt)
(41 lines), checked in every `make system-manager` build with `scripts/sm-grants-check.sh --ap-s`. The non-secure one, `AP-NS`,
has [`system-manager/ap-ns-grants.txt`](../../system-manager/ap-ns-grants.txt) (453 lines), checked with `--ap-ns`. It
marks the lines that [architecture.md](architecture.md) leaves open; listing a line does not settle it.

Before it compares either list, the script refuses a line of the AP LM that gives the A55 a right over the M7, and no
list can lift that (`grants: REFUSED`):

- `M7MIX`, `M7P`, `CPU_M7P`, `PD_M7`, `WDOG5`, `MU5_A` or `MU_ELE5`, with any permission or range;
- `LMM_1`, the M7 machine, except for `AP-NS` at get or notify;
- an `OCRAM` line that overlaps `0x20380000` to `0x2047FFFF`, or whose range the script cannot read.

`AP-NS` gets its power domains through the device definitions of its resources, so its list does not name each one. The
build therefore runs the power-domain map check on a copy of the map beside the M7 and `AP-S` lists, in
`out/system-manager/pd-map/`. The owner of each `AP-NS` domain is still checked against the patched file.

## 7b. This repository's third delta: no DDR grant over the secure window

Requirement, acceptance criteria and revert: [architecture.md](architecture.md#secure-window-delta-patch-0003). **Not
yet run on a board.**

`scripts/sm-build.sh` refuses a build when any DDR grant other than the `AP-S` agent's overlaps the A55 secure window
`0x8A000000` to `0x8DFFFFFF` (`scripts/sm-grants-check.sh --secure-window`; the window is pinned in
`secure-world/bsp.lock`). The pinned file with only 0001 and 0002 fails that check on four lines. They sit under
domain headers,
not under an LM:

| Line (0002's output) | Domain | Grant | In the window |
|---|---|---|---|
| 82 | `DOM0 name="ELE", did=0` | `DDR DATA` `0x080000000` to `0x87FFFFFFF` | all of it, read and write |
| 107 | `DOM12 name="V2X", did=12` | `DDR READONLY` `0x080000000` to `0x08AFFFFFF` | `0x8A000000` to `0x8AFFFFFF`, read |
| 108 | `DOM12 name="V2X", did=12` | `DDR DATA` `0x08B000000` to `0x08BFFFFFF` | all of it, read and write |
| 109 | `DOM12 name="V2X", did=12` | `DDR READONLY` `0x08C000000` to `0x87FFFFFFF` | `0x8C000000` to `0x8DFFFFFF`, read |

What these lines do: in the configuration tool of the pinned imx-sm (`configs/configtool.pl` at `eec2328`), a
`DOMn` header sets the domain id of the lines under it, exactly as an `LMn` header does (lines 2776-2796). Each memory
line under it with no `did=` of its own takes that id (line 2993). It becomes a TRDC memory region descriptor for
that domain, written with its valid bit set (lines 3311-3330). So these are access grants to the ELE and V2X bus
domains, not a memory map, and without 0003 the window is open to both. `scripts/sm-grants-check.sh` reads a `DOMn`
header
as it reads an `LMn` header, so a failure names the domain.

The delta is
[`system-manager/patches/0003-no-ddr-grant-over-secure-window.patch`](../../system-manager/patches/0003-no-ddr-grant-over-secure-window.patch),
applied after 0002. It splits each grant around the window and adds nothing:

- ELE: `DDR DATA` `0x080000000` to `0x089FFFFFF` and `0x08E000000` to `0x87FFFFFFF`.
- V2X: `DDR READONLY` over the same two ranges. The `DATA` range `0x8B000000` to `0x8BFFFFFF` lies wholly inside the
  window, so it is dropped.

The file keeps its line count after line 109, so no later line moves. With 0003 applied, the check prints
`secure-window: OK ... 0x8A000000..0x8DFFFFFF (7 non-AP-S DDR grants checked)` on the pinned file. Without 0003 it
prints the four `OVERLAP` lines above. `test/sm_build_test.sh` keeps those four lines, under their domain headers,
as a fixture that must fail. It also checks that 0003 turns them into a passing file, and that 0003 changes only
`DDR` lines; it does not check which domain they belong to.

**Risk, unconfirmed on a board.** ELE (EdgeLock Enclave) authenticates boot images, and V2X is a crypto accelerator.
If ELE reads TF-A (`0x8A200000`) or OP-TEE (`0x8C000000`) in DDR to check their hashes, the boot fails with 0003.
The same is true if V2X firmware uses `0x8B000000` to `0x8BFFFFFF`. Neither is settled by the imx-sm source. The
first boot of an image with 0003 must be watched on the console. Revert: drop 0003 and restore the two `sm.lock`
digests; then the secure-window check fails again, by design. If the first boot fails with 0003, ELE and V2X get
only the ranges it shows they read, never the whole secure window. Until then 0003 stays.

## 7c. The M7's SCMI permissions are a checked manifest

[`scripts/sm-scmi-check.sh`](../../scripts/sm-scmi-check.sh) `<imx-sm tree> <config> <manifest>` reads the M7
agent's record in the generated `configs/<config>/config_scmi.h` (the `SM_SCMI_AGNT0_CONFIG` macro, lines 61-112 for
`mx95frdm-pro` at `eec2328`) and resolves every permission to its number through the device and board definition
files. It fails when the result differs from [`system-manager/m7-scmi.txt`](../../system-manager/m7-scmi.txt).
`scripts/sm-build.sh` runs it in every build, after `make cfg`, and records the file's SHA-256 in `sm-manifest.txt`
as `m7_scmi_sha256`. `--print <imx-sm tree> <config>` writes the manifest, and
`--sources <imx-sm tree> <config>` names the definition behind each number.

`m7-scmi.txt` holds 44 permissions, one a line, below a comment header. On the pinned tree the check prints
`sm-scmi-check: OK, 44 SCMI permissions of the M7 agent match m7-scmi.txt`. The numbers come from, at
`eec2328`:

- `devices/MIMX95/sm/`: `dev_sm_bbm.h` 59, 81, 88; `dev_sm_clock.h` 113-225; `dev_sm_cpu.h` 71, 131-146;
  `dev_sm_control.h` 57; `dev_sm_pin.h` 86-109 and 203-299; `dev_sm_fault.h` 84-102; `dev_sm_power.h` 88;
  `dev_sm_perf.h` 67; `dev_sm_sensor.h` 57, 63.
- `devices/MIMX95/drivers/`: `fsl_clock.h` 74 and 124-236; `fsl_cpu.h` 56, 109-124; `fsl_power.h` 72.
- `boards/mcimx95evk/sm/`: `brd_sm_control.h` 84-86; `brd_sm_bbm.h` 80; `brd_sm_sensor.h` 79-81.

The `lmm 2` line is a literal in the record; `fusa -` and `system -` are scalar permissions with no number.

## 7d. This repository's fourth delta: the NoC faults reset the system

Acceptance criteria and revert: [architecture.md](architecture.md#noc-fault-delta-patch-0004). **Not yet run on a
board.**

Requirement: [architecture.md, "Fault reactions"](architecture.md#fault-reactions): the Main, Mega and Central NoC
faults react with a system reset, written out in the configuration, never inferred from a missing entry. The pinned
`configs/other/mx95frdm-pro.cfg` has no NoC fault line, and without 0004 `scripts/sm-fault-posture-check.py` reports
the three as
OPEN ([fault-posture.md](fault-posture.md) section 2).

The delta is
[`system-manager/patches/0004-noc-faults-sys-reset.patch`](../../system-manager/patches/0004-noc-faults-sys-reset.patch),
applied after 0003. It adds three lines to the LM0 "SM" fault list, after `FAULT_DRAM` (line 334), and changes
nothing else:

| Line (0004's output) | Added |
|---|---|
| 335 | `FAULT_MAIN_NOC` on `sys_reset` |
| 336 | `FAULT_MEGA_NOC` on `sys_reset` |
| 337 | `FAULT_CENTRAL_NOC` on `sys_reset` |

The lines take the form of the 15x15 reference board file, `configs/mx95frdm.cfg` lines 335-337 at `eec2328`, which
lists the same three faults on `sys_reset`. Every line after 334 moves down by three.

Acceptance: `test/sm_build_test.sh` checks offline that 0004 only adds lines, that they are exactly these three faults,
each on `sys_reset`, and that `sm.lock` names 0004 and carries the patches' digest. On the pinned file with 0001 to
0004 applied, `scripts/sm-fault-posture-check.py --strict` exits 0 with 11 closed, 0 open, 0 unknown. `make
system-manager` (CI job `system-manager-build`) applies the four patches, checks both `sm.lock` digests and builds
twice; it is also the check that the configuration tool accepts the three names on this board file.

**Risk, unconfirmed on a board.** A NoC mission fault resets the whole system. The pinned file has no line for
these faults, and what the SM does then is not confirmed ([fault-posture.md](fault-posture.md) section 6), so a board
that runs on through such a fault without 0004 may restart with it.

Revert: drop 0004 and restore the two `sm.lock` digests (`sm_patch_sha256` and `sm_patched_config_sha256`); the three
faults are then OPEN again in the posture check. Its `--strict` run in `scripts/sm-build.sh` `build` (section 1) then
stops the build.

## 8. Build host and what is not confirmed

- Host: x86_64 Linux with a glibc loader. Arm's toolchain is glibc-hosted and the devcontainer image is Alpine
  (musl), so the image installs `gcompat`, Alpine's glibc loader and shims; `test/sm_build_test.sh` checks that.
- Host tools the script requires: git, curl, tar, xz, make, perl, python3 and sha256sum. imx-sm's README also names
  `gcc`, `g++-multilib` and `srecord`; whether the build uses any of the three is unconfirmed.
- `make sm-toolchain-check` runs [`scripts/sm-toolchain-check.sh`](../../scripts/sm-toolchain-check.sh) in the
  devcontainer image; the CI job `system-manager-build` runs it. It runs `make system-manager` with the pinned
  toolchain, then checks that the compiler starts, that the image and the manifest exist, that the linked `.elf` is an
  ARM ELF, and, with [`scripts/sm-perf-placement-check.sh`](../../scripts/sm-perf-placement-check.sh), that the place
  of a `PERF_M7` line decides whether it lowers the grant (section 5). It covers reproducibility, because the build
  fails when its two images differ. It does not run the image on a board.
- Nothing on this page has been run on a board. The board steps are in [docs/plans/379.md](../plans/379.md).

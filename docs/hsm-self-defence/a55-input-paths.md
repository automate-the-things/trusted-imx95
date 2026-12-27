# A55 detector: where each reader input lives

> **Status: REFERENCE** · Scope: the pinned linux-imx kernel source, not trusted-imx95 code · Last verified: 2026-12-23
> Conflicts with this document are defects. Fix them here first.

This note answers one question for each input of the A55 detector's reader: which
file on the running image carries it, and how sure the answer is. The facts come from
the public kernel source at tag `lf-6.18.37-2.1.0` (nxp-imx/linux-imx, commit
`6e694eda40aabd6671fca82b5416dbd76beeebb9`, the same commit as the SRCREV in the
`linux-imx_6.18.bb` recipe of the meta-imx commit that `platform-image/manifest.lock`
pins, `2eb758f42cfb96042344815b7dd7755b06ba1e3b`). Line ranges are at that tag. No source text is copied; only identifiers are named.

The image kernel config is `imx_v8_defconfig` plus the five fragments in
`platform-image/recipes-kernel/linux/files/` (hardening, ftpm, ima, xkmsd-node, watchdog).
The image's device tree is `imx95-19x19-frdm-pro-trusted.dts`. It includes the NXP
FRDM-PRO one (`imx95-19x19-frdm-pro.dts`, with `imx95.dtsi`) and changes memory
reservations only, so the NXP files are the ones cited below.

Each section ends with a status line. **confirmed from source** means the path, name
and format follow from the source and config named in the section. **not confirmed**
means a part of the answer needs the board or a package list that was not read. The
board check named in each section is read-only.

## ELE counters

Path (expected): `/sys/bus/platform/devices/secure-enclave-0/ele_stats/<counter>`

Source (tag `lf-6.18.37-2.1.0`): `drivers/firmware/imx/se_ctrl.c` lines 575-617 (attributes), 627-630 (group
named `ele_stats`), 2537 (group created in `se_if_probe`), 2586-2588 (counters
initialised). Increments are in `drivers/firmware/imx/ele_common.c` lines 81-86 and
290-293. Device tree: `imx95.dtsi` lines 3274-3308 (six `secure-enclave-N` nodes,
compatible `fsl,imx95-se`; node 0 is the ELE interface).

Facts:

- The counters are sysfs files on a platform device, not debugfs.
- Names are `timeout_count`, `recovery_count` and `circuit_breaker_state`;
  `circuit_breaker_reset` is write-only and the reader has no reason to touch it.
- `timeout_count` and `recovery_count` print an unsigned decimal. `circuit_breaker_state`
  prints a word, `open` or `closed`, not a number.
- The driver creates one such directory per message unit (six in `imx95_info`, lines
  178 onward), so up to six `ele_stats` directories exist. The ELE one is expected
  under the node name `secure-enclave-0`: the node sits at the root of the device tree
  and has no `reg`, so the kernel uses the bare node name (`drivers/of/device.c` lines
  284-314). It was not seen on a board.
- Config: `CONFIG_IMX_SEC_ENCLAVE=y` (`imx_v8_defconfig` line 221; Kconfig
  `drivers/firmware/imx/Kconfig` lines 59-71). State: on.

Board check (read-only): list `/sys/bus/platform/devices/` for `secure-enclave-*`
and read each `ele_stats` file once.

Status: **confirmed from source**

## Watchdog boot status

Path: `/sys/class/watchdog/watchdog0/bootstatus`

Source (tag `lf-6.18.37-2.1.0`): `drivers/watchdog/watchdog_dev.c` lines 488-495 and 648 (attribute, always
present, value is the device's bootstatus field); `drivers/watchdog/imx7ulp_wdt.c`
lines 238-241 (watchdog info), 357 (registration), 420-423 (match, includes
`fsl,imx93-wdt`); `imx95.dtsi` lines 851-858 (`wdog3`, disabled by default);
`imx95-19x19-frdm-pro.dts` lines 1176-1178 (`wdog3` enabled).

Facts:

- The only enabled watchdog node on the PRO device tree is `wdog3`, driven by
  `imx7ulp_wdt`.
- That driver never sets the bootstatus field and does not advertise the card-reset
  flag, so the file exists and reads 0 on every boot.
- `imx2_wdt.c` does set bootstatus (line 324) but its match list (lines 450-470) has
  no i.MX93 or i.MX95 entry.
- Config: `CONFIG_IMX7ULP_WDT=y` (`imx_v8_defconfig` line 496; also required by
  `kernel-required.txt`), `CONFIG_WATCHDOG=y`.
  State: on. Other watchdog drivers are also built in; whether `watchdog0` is `wdog3`
  depends on registration order and only `wdog3` has a node.

Board check (read-only): read `bootstatus` and the `identity` file in the same
directory for every `watchdog*` entry.

Status: **confirmed from source**

## Lockdown mode

Path: `/sys/kernel/security/lockdown`

Source (tag `lf-6.18.37-2.1.0`): `security/lockdown/lockdown.c` lines 96 (read), 159 (file created), 169-171
(LSM registration); `security/lockdown/Kconfig` lines 1-45; `security/inode.c` lines
332-351 (securityfs setup); `security/Kconfig` line 93.

Facts:

- The file exists only when `CONFIG_SECURITY_LOCKDOWN_LSM` is built in. It defaults
  to off.
- `imx_v8_defconfig` sets `CONFIG_SECURITY=y` (line 1070) and nothing about lockdown;
  none of the five image fragments nor `kernel-required.txt` name it. As configured,
  the file is absent.
- securityfs itself is present because `CONFIG_IMA=y` selects `SECURITYFS`
  (`security/integrity/ima/Kconfig` lines 4-6), so `/sys/kernel/security` can exist
  without a lockdown file in it. systemd mounts it early in PID 1 (systemd v259.5
  `src/shared/mount-setup.c` lines 136-138).
- Making the file exist needs a kernel config change in `platform-image/`.

Board check (read-only): list `/sys/kernel/security/` and read `/proc/config.gz` if
present, for the lockdown symbol.

Status: **confirmed from source**

## dm-verity status and kernel log

Path: `/run/hsd-a55/dmsetup-status` and `/run/hsd-a55/kernel-log`, both written by the
collector `hsm-self-defence/a55/detector-collect.sh` (this note gives facts only).

Source (tag `lf-6.18.37-2.1.0`): `imx_v8_defconfig` lines 268-270 (`CONFIG_MD=y`, `CONFIG_BLK_DEV_DM=m`; no
`DM_VERITY`); `platform-image/recipes-core/images/trusted-imx95-image.bb` (package
list and read-only rootfs feature); `drivers/firmware/imx/sm-misc.c` (messages go to
the kernel ring buffer); `kernel-required.txt` (`CONFIG_SECURITY_DMESG_RESTRICT=y`).

Facts:

- No dm-verity target is configured in the kernel or the image, so a verity status
  line has nothing to report.
- Device-mapper is a module in the defconfig; `dmsetup` comes from a package that the
  image recipe does not name. Its presence was not confirmed.
- Kernel messages are timestamped (`CONFIG_PRINTK_TIME=y`, defconfig line 1123) and
  reading the ring buffer needs root or `CAP_SYSLOG` under the dmesg restriction.

Board check (read-only): `which dmsetup`, read `/proc/modules` for `dm_`, and read
`/proc/cmdline` for a `dm-mod.create` or `root=/dev/dm-` entry.

Status: **not confirmed**

## Case-open switch

Path: `/run/hsd-a55/case-switch`, written by the collector from the character device
(the second option below). The stock PRO tree has no node for a case switch (no
`gpio-keys` node); the overlay in `case-switch.md` names the line `case-open`.

Source (tag `lf-6.18.37-2.1.0`): `drivers/gpio/Kconfig` lines 64-106; `drivers/gpio/gpiolib-sysfs.c` lines
163, 604; `drivers/input/keyboard/gpio_keys.c` lines 72, 102-125, 305, 378-380,
795-835; `imx95.dtsi` GPIO nodes (compatible `fsl,imx95-gpio`); defconfig lines 365,
367, 451, 453.

Options, with config needs and costs:

- Legacy sysfs GPIO value file, `/sys/class/gpio/gpioN/value`. Needs
  `CONFIG_GPIO_SYSFS` (prompt only under `EXPERT`, off in the defconfig; the legacy
  part is deprecated) and an export step before the file exists. Cost: a kernel
  config change plus a boot-time export, and global pin numbering.
- Character device `/dev/gpiochipN`. Already built (`CONFIG_GPIO_CDEV` defaults on).
  It is not a plain file; reading it needs a helper, for example the libgpiod tools,
  which the opt-in recipe `trusted-imx95-hsd-a55` pulls in. Cost: a helper that writes the value
  to a file the reader can open.
- `gpio-keys` switch event. Needs a device tree node with compatible `gpio-keys`,
  an `EV_SW` input type, a key code and optional debounce. `CONFIG_KEYBOARD_GPIO=y`
  and `CONFIG_INPUT_EVDEV=y` are already set. Cost: a device tree change and a helper
  that reads the event device; the sysfs `switches` attribute lists which switch
  codes exist, not their state.

Taken: the character device. It needs no kernel config change and no device tree
change beyond the overlay's line name. `hsm-self-defence/a55/detector-collect.sh` runs
`gpioget --numeric --strict --by-name case-open` from libgpiod 2 (the pinned
meta-openembedded carries libgpiod 1.6.5 and 2.2.4; BitBake takes the newer unless a
preferred version says otherwise; the tools are in the `libgpiod-tools` package). The
line is found by name, refused when the name is not unique, requested as an input for
the read only, and printed as the raw level `0` or `1`; the collector writes that to
`/run/hsd-a55/case-switch` and writes no file on any other answer. The pin is in
`case-switch.md`.

Board check (read-only): read `/proc/bus/input/devices` and `/sys/kernel/debug/gpio`
if debugfs is mounted, to see which lines are already claimed; `gpioinfo` to see the
line `case-open` once the overlay is applied. The default image does not install the
detector's recipe, so it has no `gpioget` from it.

Status: **not confirmed**

## SM reset reason

Path: the kernel ring buffer (boot-time lines), and debugfs
`/sys/kernel/debug/scmi_imx/syslog` for the System Manager log.

Source (tag `lf-6.18.37-2.1.0`): `drivers/firmware/imx/sm-misc.c` lines 37-40 (allowlist includes
`fsl,imx95`), 74-99 (syslog view), 106-152 (reason lookup and the two print sites),
209-213 (debugfs file and probe call); `drivers/firmware/arm_scmi/vendors/imx/imx-sm-misc.c`
lines 30 and 488-546 (protocol call); `imx95.dtsi` lines 419-421 (protocol node);
`drivers/firmware/imx/Kconfig` lines 48-57 and
`drivers/firmware/arm_scmi/vendors/imx/Kconfig` lines 39-49 (both default on for
`ARCH_MXC`, so no explicit defconfig line).

Facts:

- The reasons are printed once, at probe, in up to four lines. Each names the scope
  (`SYS` for the system, `LM` for the logical machine), the kind (boot or shutdown), the
  reason name, the origin and the error id; the last two are `-1` when the System
  Manager gives none. A reason that is not valid prints no line. The boot kind starts with
  a capital letter and the shutdown kind does
  not, so a reader that matches kinds needs to ignore case.
- No sysfs, nvmem or procfs file carries the reason. The debugfs file is a hex dump
  of the System Manager log and needs `CONFIG_DEBUG_FS=y` (defconfig line 1128) and
  a debugfs mount.
- The ring buffer may wrap before the collector reads it.

Board check (read-only): read the kernel log for the boot and shutdown reason lines
and list `/sys/kernel/debug/scmi_imx/`.

Status: **confirmed from source**

## What changes in the reader

What the facts mean for the reader's default paths. The parser takes
`circuit_breaker_state` as the word `open` or `closed` and records it as that word; any
other text, a number included, is `malformed`.

- ELE counters: the default is a placeholder directory that does not exist, so the inputs
  read as absent. It can be replaced by
  `sys/bus/platform/devices/secure-enclave-0/ele_stats/<counter>`, once the board
  check shows that node name. The two counts are decimal. Not checked on a board.
- Watchdog boot status: the default path stays valid, but it always reads 0, so it
  adds no signal on this driver.
- Lockdown: the default path stays as written; the file does not exist until a
  kernel config change adds the lockdown LSM.
- dm-verity status and kernel log: the collector paths stay as they are; there is no
  verity target for the first to report.
- Case-open switch: `HSD_READER_DEFAULT_CASE_SWITCH` is
  `run/hsd-a55/case-switch`, the file the collector writes from `gpioget`; the record
  keeps the raw level.
- SM reset reason: arrives through the kernel log path; the line shape matches the
  documented grammar, which takes the kind in any ASCII case.

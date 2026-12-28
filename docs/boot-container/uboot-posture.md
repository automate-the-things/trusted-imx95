# boot-container: the pinned U-Boot's closed-device posture

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

This page is part of the `boot-container` row of [SPEC.md](../SPEC.md). It gives where the pinned U-Boot
build stands against the closing values that `scripts/uboot-posture-check.py` lists. A closed device has a stored
environment with two values that can be written, the order of the two systems and their tries, no U-Boot prompt and
one boot path (questions 70 to 72 of [owner-questions.md](../owner-questions.md)). Two closing values below follow
slice 10 of [plan 376](../plans/376.md#slices), which builds that configuration: `ENV_IS_IN_*`, where the stored
environment stays, and the list of writable variables. How the kernel is authenticated is open (question 69). This
page changes no U-Boot configuration, patch or recipe. Everything here is read from source and configuration, not from
a board.

## What was read

| Input | Value |
| --- | --- |
| U-Boot | `nxp-imx/uboot-imx` commit `bb41975aeb4cbd153b49c9fd62da1d64cd65968d` (branch `lf_v2026.04`), `boot-container/inputs.lock` `uboot_commit` |
| U-Boot archive SHA-256 | `9d060f32c84b15c1ae2e9903c300d51b3088898b3ad80b95bca74c67ef6a4a52`, checked against `inputs.lock` `uboot_archive_sha256` before use |
| meta-imx | `2eb758f42cfb96042344815b7dd7755b06ba1e3b` (upstream tag `rel_imx_6.18.37_2.1.0_v1`; the lock's comment names `rel_imx_6.18.37_2.1.0`, which names another commit, see [build.md](../secure-world/build.md)), `inputs.lock` `meta_imx_commit` |
| meta-freescale | `ca31f33c5b5e433939c5f8442d2de56925d638bd`, `platform-image/manifest.lock` `layer_meta_freescale_commit` |
| Machine | `imx95-19x19-lpddr5-frdm-pro` |
| Defconfig | `imx95_19x19_frdm_pro_defconfig` (SHA-256 `26e4a635ef379d948db827cf725be0773ad2df2cb7629ab66a66ff8d867842ab`) |
| Board environment | `board/nxp/imx95_frdm/imx95_frdm.env` (SHA-256 `9fbbed163efcda580c491ec516007e95eb04bc6f226da124a295adf20ae19d83`), with its `#include` of `include/env/nxp/imx_env.env` |
| Cross compiler | Arm GNU Toolchain 15.2.Rel1, `aarch64-none-linux-gnu-gcc` 15.2.1 20251203 (Build arm-15.86); archive SHA-256 `9a685b335bd709d683a8c782253c37e8c36c10e6924e59e39d4769b02132eb43` checked against `secure-world/bsp.lock` `TOOLCHAIN_SHA256` |
| Host compiler | the host's gcc 14.2.0, as `HOSTCC` for Kconfig's own tool only |
| Parser generators | bison 3.8.2, flex 2.6.4 and m4 1.4.19, built from their release archives (see [Not confirmed](#not-confirmed)) |
| Resolved `.config` SHA-256 | `37302c949c27fb53cbdff914b4a4990f2993e2f07acfa80c130f0d6570d95190` |

How the defconfig was found, at the pinned commits:

- meta-imx `meta-imx-bsp/conf/machine/imx95-19x19-lpddr5-frdm-pro.conf`: line 9
  requires `conf/machine/include/imx95-evk.inc`; line 28 sets the U-Boot config
  base name to `imx95_19x19_frdm_pro`.
- meta-freescale `conf/machine/include/imx95-evk.inc`, lines 20-21: the default
  U-Boot config is `sd`, which maps to `<base name>_defconfig`. `sd-ecc` (line 22)
  maps to the same defconfig. `fspi` (line 23) maps to `<base name>_fspi_defconfig`,
  which was not read.
- meta-imx `meta-imx-bsp/recipes-bsp/u-boot/u-boot-imx_2026.04.bb` and
  `u-boot-imx-common_2026.04.inc` (line 11: the same U-Boot commit) add no
  configuration fragment; `meta-imx-sdk/recipes-bsp/u-boot/u-boot-imx_%.bbappend`
  adds a build dependency only. This repository adds no U-Boot fragment either.

To reproduce the result, unpack the pinned U-Boot in `<uboot>` and use a build directory outside it, `<dir>`, given as
an absolute path. `make` runs in the U-Boot tree, and the checker runs from the root of this repository:

```sh
make -C <uboot> O=<dir> CROSS_COMPILE=<pinned toolchain prefix> imx95_19x19_frdm_pro_defconfig
scripts/uboot-posture-check.py --env <uboot>/board/nxp/imx95_frdm/imx95_frdm.env \
    --include-dir <uboot>/include <dir>/.config
```

This resolves the configuration only. It does not build U-Boot.

## Result

`SUMMARY uboot-posture: 1 closed, 25 open, 0 unknown` (exit 0 in report mode,
1 with `--strict`). Every `#ifdef` in the environment resolves against the
`.config`, and the one `#include` is read. The checker prints four WARN lines, for
the `CONFIG_` symbols used in the values of `dom0fdt_file`, `fdtfile`,
`kernel_addr_r` and `mmcdev`. While these are there, no environment item can be
CLOSED (see [How the checker reads the environment](#how-the-checker-reads-the-environment)).

| Item | Got | Closing value | Section | State |
| --- | --- | --- | --- | --- |
| `ENV_IS_IN_*` | `ENV_IS_IN_MMC` | none (`ENV_IS_NOWHERE` only) | §5.1 | OPEN |
| `ENV_WRITEABLE_LIST` | n | y | §5.1 | OPEN |
| `ENV_FLAGS_LIST_STATIC` | unset | non-empty | §5.1 | OPEN |
| `ENV_APPEND` | n | y | §5.1 | OPEN |
| `ENV_ACCESS_IGNORE_FORCE` | n | y | §5.1 | OPEN |
| `ENV_OVERWRITE` | y | n | §5.1 | OPEN |
| `APPEND_BOOTARGS` | n | n | §5.1 | CLOSED |
| `CMDLINE` | y | n | §5.2 | OPEN |
| `BOOTDELAY` | 2 | -2 | §5.2 | OPEN |
| `AUTOBOOT_KEYED` + `AUTOBOOT_ENCRYPTION` | n+n | y+y | §5.2 | OPEN |
| `SILENT_CONSOLE` or `DISABLE_CONSOLE` | n+n | one y | §5.2 | OPEN |
| `BOOTCOMMAND` | `"bootflow scan -l; run bsp_bootcmd"` | authenticated path only | §5.3 | OPEN |
| `BOOTMETH_EXTLINUX` | y | n | §5.3 | OPEN |
| `BOOTMETH_EFILOADER` | y | n | §5.3 | OPEN |
| `BOOTMETH_SCRIPT` | y | n | §5.3 | OPEN |
| `LEGACY_IMAGE_FORMAT` | y | n | §5.3 | OPEN |
| `CMD_FASTBOOT` | y | n | §5.3 | OPEN |
| `CMD_USB_SDP` | y | n | §5.3 | OPEN |
| `CMD_USB_MASS_STORAGE` | y | n | §5.3 | OPEN |
| `CMD_DFU` | y | n | §5.3 | OPEN |
| `CMD_FUSE` | y | n | §5.3 | OPEN |
| `CMD_MEMORY` | y | n | §5.3 | OPEN |
| `CMD_GO` | y | n | §5.3 | OPEN |
| `env:sec_boot` | no | yes | §5.1 | OPEN |
| `env:bootcmd-order` | `bootflow-first(CONFIG_BOOTCOMMAND)` | AHAB path first | §5.3 | OPEN |
| `env:raw-boot` | `boot_os`, `bootcmd_mfg`, `fb_cmd`, `mmcboot`, `netboot`, `xenboot_common` | none | §5.3 | OPEN |

What the three environment items rest on:

- `env:sec_boot` is `no` because `CONFIG_AHAB_BOOT` is not set in the resolved
  `.config`; the environment picks the default under `#ifdef CONFIG_AHAB_BOOT`
  (`imx95_frdm.env` lines 14-18). With the stock defconfig, the board
  environment's own `sec_boot` test therefore takes the non-AHAB branches.
- `env:bootcmd-order`: the environment sets no `bootcmd`, so the checker reads
  `CONFIG_BOOTCOMMAND`, whose first command is `bootflow scan`. With the
  `bootflow scan` step taken out of a scratch copy of the `.config`, the checker
  reports `source-first(CONFIG_BOOTCOMMAND>bsp_bootcmd>bootscript)`:
  `bsp_bootcmd` sources a script from the boot partition before its `sec_boot`
  test (`imx95_frdm.env` lines 129-146, with `bootscript` at line 84).
- `env:raw-boot`: `boot_os` (line 89) is a `booti` of the plain kernel,
  `mmcboot` and `netboot` reach `bootm` when `boot_fit` is set (lines 90-104 and
  107-128), `xenboot_common` ends in a `booti` (lines 42-52), and `bootcmd_mfg`
  (`imx_env.env` lines 29-38) reaches `bootm` or the `booti` alias. `fb_cmd`
  (`imx_env.env` lines 14 and 16) is `fastboot`, which hands the board to the
  host. `auth_os`
  (line 88, `booti` on `${cntr_addr}`) is not counted as a raw boot.

## Differences from the EVK defconfig

`imx95_19x19_evk_defconfig` (SHA-256
`9c7823acd4cf990fe9135afb44aef516a8be07f1f5a02bd635d9ce77862900c7`), resolved the
same way, was read for comparison. Its resolved `.config` (SHA-256
`6266c13a63b791f737f396e276cdb652334a22a6983e4a69715a7a334340fe16`) differs from the
FRDM Pro one in 115 symbols; the two defconfigs differ in 46 symbols.

- Posture items: the only difference is `BOOTCOMMAND`. The EVK runs
  `sr_ir_v2_cmd` first and scans with `-lb` (boot as it scans); the FRDM Pro
  scans with `-l` only. Every other item, and all three environment items (the
  EVK read with `board/nxp/imx95_evk/imx95_evk.env`), have the same state:
  1 closed, 25 open on both.
- The EVK enables, and the FRDM Pro does not: OP-TEE and the TEE driver
  (`OPTEE`, `TEE`, `CMD_OPTEE`, `CMD_OPTEE_RPMB`, `SUPPORT_EMMC_RPMB`,
  `EFI_MM_COMM_TEE`); UEFI secure boot and authenticated capsules
  (`EFI_SECURE_BOOT`, `EFI_CAPSULE_AUTHENTICATE`, `EFI_CAPSULE_ON_DISK`,
  `EFI_CAPSULE_FIRMWARE_RAW`, `EFI_RUNTIME_UPDATE_CAPSULE`,
  `EFI_IGNORE_OSINDICATIONS`, `EFI_SET_TIME`, `EFI_VAR_BUF_SIZE`,
  `EFI_CAPSULE_CRT_FILE`); the enclave RNG (`IMX_ELE_RNG`, `DM_RNG`,
  `ELE_SHARED_BUFFER`); and its own display and SPI-NOR parts.
- The FRDM Pro sets its board target, device tree, environment source
  (`imx95_frdm`), `ENV_SECT_SIZE`, `IMX_CONFIG`, an ADC, the LVDS display path,
  a Motorcomm PHY and a Winbond SPI-NOR part.

## Not confirmed

1. Whether `booti` on an AHAB OS container address authenticates it in NXP's
   fork (not confirmed). `env:raw-boot` leaves `auth_os` out on that assumption.
2. Whether `bootflow scan -l` without `-b` boots anything. U-Boot's
   `doc/usage/cmd/bootflow.rst` at the pinned commit (lines 31-33 and 53-68)
   describes `-b` as the flag that boots and `-l` as listing, with
   `BOOTSTD_FULL` set (it is). The checker reports the item by its definition,
   "`bootflow scan` reached before the AHAB path"; the source-first result above
   keeps the item OPEN either way.
3. The environment items are a text reading of the hush scripts, not an execution. The rules of that reading
   are in [How the checker reads the environment](#how-the-checker-reads-the-environment).
4. Kconfig was resolved with bison, flex and m4 built from their release
   archives (bison-3.8.2.tar.xz SHA-256
   `9bba0214ccf7f1079c5d59210045227bcf619519840ebfa80cd3849cff5a5bf2`,
   flex-2.6.4.tar.gz `e87aae032bf07c26f85ac0ed3250998c37621d95f8bd748b31f15b33c45ee995`,
   m4-1.4.19.tar.xz `63aede5c6d33b6d9b13511cd0be2cac046f2e70fd0a07aa9573a04a82783af96`),
   not with the Yocto build's `bison-native` and `flex-native`. The `.config`
   was not compared with one from a BitBake run.
5. Only the defconfig of the `sd` and `sd-ecc` U-Boot configs was read; the
   `fspi` variant and the SPL symbols were not judged.

## What the checker prints

The arguments and exit codes are in [cli.md](cli.md#uboot-posture-checkpy). The checker prints its WARN
lines, then one line for each item, then a summary:

```
OPEN CMD_FUSE got=y want=n (§5.3, owner Q4)
SUMMARY uboot-posture: 1 closed, 25 open, 0 unknown
```

- `CLOSED`: the setting has the closing value. `OPEN`: it does not. `UNKNOWN`: the input does not show it.
- `§5.1` is the stored environment, `§5.2` the prompt and autoboot, `§5.3` the boot paths.
- `owner Q<k>` names the open choice the item belongs to: `Q1` how the kernel is authenticated, `Q2` the
  stored environment, `Q3` the prompt, `Q4` the boot paths. They are questions 69, 70, 71 and 72 of
  [owner-questions.md](../owner-questions.md); question 69 is open and the others are answered.

There are 23 items from the configuration, and 26 with `--env`.

Example, on the pinned U-Boot unpacked in `<uboot>`, without resolving Kconfig:

```sh
scripts/uboot-posture-check.py --defconfig \
    --env <uboot>/board/nxp/imx95_frdm/imx95_frdm.env --include-dir <uboot>/include \
    <uboot>/configs/imx95_19x19_frdm_pro_defconfig
```

This form reports `0 closed, 10 open, 16 unknown`, because the defaults Kconfig sets are not known.
`test/uboot_posture_check_test.sh` covers the checker.

## How the checker reads the environment

The checker walks the boot commands as text. It runs nothing.

**Commands and branches**

- Commands are split on `;`, newlines, `&&` and `||`. A command after `&&` or `||` may run or be skipped, so
  the walk takes both.
- A backslash quotes the next character, inside double quotes too. `!`, `{ }` and `( )` groups run their
  commands in order.
- Every branch of `if`/`elif`/`else`, `while`/`until` and `for` is walked. An `if` without `else` also continues
  past its last condition. A loop also continues past each test of its condition, and a `for` body may not run at
  all. A loop body is walked again with the values its last pass set, the `for` variable holding each word of its
  list.
- A path ends at its first unauthenticated boot command, or at `reset` or `poweroff`.
- Syntax the walk does not follow (`case`, `select`, function definitions, `break`, `continue`, `[[`, a single `|`
  or `&`, backtick substitution) leaves every later hit uncertain and every variable unknown, so the item is
  never CLOSED.

**Authentication**

- An authentication is `auth_cntr`, or `booti`, `bootz` or `bootm` of `${cntr_addr}`. It may fail and return, so
  the path also goes on past it. An unauthenticated boot reached there makes the item OPEN. A path that ends after
  a failed authentication boots nothing.
- An unauthenticated boot command is any hand-off to code no AHAB check covered: `bootflow`, `source`, `sysboot`,
  `bootefi`, `pxe`, a `booti`, `bootz` or `bootm` not on `${cntr_addr}`, `go`, `bootelf`, `bootvx`, `zboot`,
  `boota`, `bootaux`, `fastboot`, `sdp`, `cpu ... release`, `rproc start`, and a network or disk load while
  `autostart` is set. When `autostart` is not followed, the item is never CLOSED.
- A command name counts up to its first dot (`go.l` is `go`). A `cpu`, `rproc` or `env` subcommand also counts by
  any prefix (`cpu 1 rel`, `env im`).

**Which variables are walked**

- With `CONFIG_USE_PREBOOT` on (or, with `--defconfig`, not known), `preboot` (or `CONFIG_PREBOOT`) is walked
  first, and the variables it sets carry into `bootcmd`. A failed authentication in it ends only `preboot`.
- An unauthenticated command that `preboot` reaches makes `env:bootcmd-order` OPEN and leaves `env:sec_boot` and
  `env:raw-boot` at best UNKNOWN. A change `preboot` makes to `sec_boot` leaves only `env:sec_boot` at best
  UNKNOWN.
- With `CONFIG_BOOTCOUNT_LIMIT` not off, `altbootcmd` is walked as another path in place of `bootcmd`.
- `boot` and `bootd` walk `bootcmd`. `bootmenu`, and a command name that is only an abbreviation U-Boot would
  expand, may run anything.

**Variable values**

- A `${var}` command name or a `run` target is walked with every value an unresolved `#if` may give it, and with
  the value a `setenv`, `env set`, `env delete` or hush `name=value` earlier on the path gives it. An assignment
  that may be skipped keeps the old values too.
- A value with a `$` expansion, or one set by `setexpr`, `askenv`, `editenv`, `env ask`, `env edit` or any other
  command that is not modelled, is not followed. The literal arguments of such a command and the variables loads
  set are treated as written. After `env import`, `env default`, `env load`, `env select` or an unknown `env`
  subcommand no variable is known.
- A command name or `run` target that is an expansion nothing resolves may run anything: the walk continues past
  it and the item is never CLOSED.

**The `.env` file**

- An `#include` is read where it stands, so a `+=` in it appends to the value set before it. Under an unresolved
  `#if` everything it sets is uncertain.
- Only `CONFIG_` symbols are resolved. An `#ifdef` or `#ifndef` on any other symbol, or a condition on a symbol the
  environment files `#define` or `#undef`, is unresolved: both branches are read and a WARN line names it.
- The file goes through the C preprocessor, so a name `#define`d in it or a `CONFIG_` symbol is replaced wherever
  it stands as a word of a variable name or value (`#define START source` makes `bootcmd=START ${loadaddr}` source
  first). What it becomes is not followed: a WARN line names each such use and no environment item is CLOSED.
- Macros from the board header that `config.h` pulls in are not read.

**The state of each item**

- `env:bootcmd-order` is OPEN when any path reaches an unauthenticated command first, including after an
  authentication failed. It is CLOSED only when the AHAB path is reached, nothing on the way was uncertain, and
  every path ends at the AHAB path, after its failure with no unauthenticated boot, or at `reset` or `poweroff`.
  It is UNKNOWN (`no-boot-path-found`) when the walk finds no boot path.
- `env:raw-boot` reads the value of every variable, on the boot path or not, with each run-time assignment any value
  makes applied. It lists the variables whose own commands include an unauthenticated boot command. It is UNKNOWN when
  it lists none and a command name in a value is not followed.
- `env:raw-boot` skips two kinds of value. One is a bare alias: a single literal word that names `booti`, `bootz`,
  `bootm`, `go`, `bootelf`, `bootvx`, `zboot`, `boota`, `bootaux`, `fastboot` or `sdp`, with no argument
  (`kboot=booti`). It boots nothing itself; a variable that uses it as a command name (`${kboot} ${loadaddr}`) is
  listed. With an argument, the value is read as any other. The other is a value that is not followed.
- `env:raw-boot` does not count a `booti`, `bootz` or `bootm` of `${cntr_addr}`, or a `run` of another variable: the
  variable that holds the boot command is listed, not the one that runs it. It does not count `bootflow`, `source`,
  `sysboot`, `bootefi` or `pxe` either: only `env:bootcmd-order`, where the boot path reaches them, and
  `BOOTCOMMAND` report those.
- `BOOTCOMMAND`, read from the `.config` alone, is OPEN when it names an unauthenticated command or a `booti`,
  `bootz` or `bootm` not on `${cntr_addr}`. It is CLOSED only when the AHAB path is reached and every branch ends
  at it or at `reset` or `poweroff`. Otherwise it is UNKNOWN: it is unset, has a `run` target or a `${var}`
  command (their values are in the environment), uses syntax the walk does not follow, or has a branch that may
  skip the AHAB path.

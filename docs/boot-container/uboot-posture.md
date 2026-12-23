# boot-container: the pinned U-Boot's closed-device posture

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-03
> Conflicts with this document are defects. Fix them here first.

This page is part of the `boot-container` row of [SPEC.md](../SPEC.md). It gives where the pinned U-Boot
build stands against the closing values that `scripts/uboot-posture-check.py` lists. The closing values are
proposed, not decided: whether a closed device has a stored environment, a U-Boot prompt, and which boot
paths stay needs the owner's approval. This page changes no U-Boot configuration, patch or recipe. No board
was used.

## What was read

| Input | Value |
| --- | --- |
| U-Boot | `nxp-imx/uboot-imx` commit `bb41975aeb4cbd153b49c9fd62da1d64cd65968d` (branch `lf_v2026.04`), `boot-container/inputs.lock` `uboot_commit` |
| U-Boot archive SHA-256 | `9d060f32c84b15c1ae2e9903c300d51b3088898b3ad80b95bca74c67ef6a4a52`, checked against `inputs.lock` `uboot_archive_sha256` before use |
| meta-imx | `2eb758f42cfb96042344815b7dd7755b06ba1e3b` (upstream tag `rel_imx_6.18.37_2.1.0_v1`; the lock's comment names `rel_imx_6.18.37_2.1.0`, which is now at another commit, see [build.md](../secure-world/build.md)), `inputs.lock` `meta_imx_commit` |
| meta-freescale | `ca31f33c5b5e433939c5f8442d2de56925d638bd`, `platform-image/manifest.lock` `layer_meta_freescale_commit` |
| Machine | `imx95-19x19-lpddr5-frdm-pro` |
| Defconfig | `imx95_19x19_frdm_pro_defconfig` (SHA-256 `26e4a635ef379d948db827cf725be0773ad2df2cb7629ab66a66ff8d867842ab`) |
| Board environment | `board/nxp/imx95_frdm/imx95_frdm.env` (SHA-256 `9fbbed163efcda580c491ec516007e95eb04bc6f226da124a295adf20ae19d83`), with its `#include` of `include/env/nxp/imx_env.env` |
| Cross compiler | Arm GNU Toolchain 15.2.Rel1, `aarch64-none-linux-gnu-gcc` 15.2.1 20251203 (Build arm-15.86); archive SHA-256 `9a685b335bd709d683a8c782253c37e8c36c10e6924e59e39d4769b02132eb43` checked against `secure-world/bsp.lock` `TOOLCHAIN_SHA256` |
| Host compiler | the host's gcc 14.2.0, as `HOSTCC` for Kconfig's own tool only; no fallback for the cross compiler was needed |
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

The run, with an out-of-tree build directory: `make O=<dir>
CROSS_COMPILE=<pinned toolchain prefix> imx95_19x19_frdm_pro_defconfig`, then

```sh
scripts/uboot-posture-check.py --env board/nxp/imx95_frdm/imx95_frdm.env \
    --include-dir include <dir>/.config
```

U-Boot itself was not built.

## Result

`SUMMARY uboot-posture: 1 closed, 25 open, 0 unknown` (exit 0 in report mode,
1 with `--strict`). The checker printed no WARN line: every `#ifdef` in the
environment resolved against the `.config`, and the one `#include` was read.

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
3. The environment items are a text reading of the hush scripts, not an
   execution. Commands are split on `;`, newlines, `&&` and `||`; a command
   after `&&` or `||` may run or be skipped, so the walk takes both. A
   backslash quotes the next character, inside double quotes too. `!`, `{ }`
   and `( )` groups run their commands in order. `if`/`elif`/`else`,
   `while`/`until` and `for` are parsed into a tree and every branch is walked: a path
   ends at its first unauthenticated boot command, or at `reset` or
   `poweroff`; an `if` without `else` also continues past its last condition,
   and a loop continues past each test of its condition (a `for` list may be
   empty, so a `for` body may not run at all); a loop body is walked again
   with the values its last pass set, the `for` variable holding each word
   of its list. An authentication (`auth_cntr`, or `booti`, `bootz` or
   `bootm` of `${cntr_addr}`) may fail and return, so the path also goes on
   past it: whatever its failure reaches (after `||` or `;`, an `else`, a
   loop, the next `run` target or the command after `run`) is walked, and an
   unauthenticated boot there makes the item OPEN; a path that ends after a
   failed authentication boots nothing. Syntax the walk does not follow (`case`, `select`, function
   definitions, `break`, `continue`, `[[`, a single `|` or `&`, backtick
   substitution) leaves every later hit uncertain and every variable
   unknown, so the item is never CLOSED. An unauthenticated boot command is
   any hand-off to code no AHAB check covered: the commands above, a `booti`,
   `bootz` or `bootm` not on `${cntr_addr}`, `go`, `bootelf`, `bootvx`,
   `zboot`, `boota`, `bootaux`, `fastboot`, `sdp`, `cpu ... release`, `rproc
   start`, and a network or disk load while `autostart` is set (when
   `autostart` is not followed, the item is never CLOSED). A command name
   counts up to its first dot, as U-Boot looks it up (`go.l` is `go`), and a
   `cpu`, `rproc` or `env` subcommand also by any prefix (`cpu 1 rel`,
   `env im`). With `CONFIG_USE_PREBOOT` on (or, with `--defconfig`, not
   known), `preboot` (or `CONFIG_PREBOOT`) is walked first and the variables
   it sets carry into `bootcmd`; a failed authentication in it ends only
   `preboot`. An unauthenticated command it reaches makes `env:bootcmd-order`
   OPEN and leaves `env:sec_boot` and `env:raw-boot` at best UNKNOWN, and so
   does a change it makes to `sec_boot`. With `CONFIG_BOOTCOUNT_LIMIT` not
   off, `altbootcmd` is walked as another path in place of `bootcmd`. `boot` and `bootd`
   walk `bootcmd`; `bootmenu`, and a command name that is only an abbreviation
   U-Boot would expand, may run anything. A `${var}` command name or a `run`
   target is walked with every value an unresolved `#if` may give it, and
   with the value a `setenv`, `env set`, `env delete` or hush `name=value`
   earlier on the path gives it (an assignment that may be skipped keeps the
   old values too). A value with a `$` expansion, or one set by `setexpr`,
   `askenv`, `editenv`, `env ask`, `env edit` or any other command that is not
   modelled (its literal arguments and the variables loads set are treated
   as written), is not followed, and after `env import`, `env default`, `env
   load`, `env select` or an unknown `env` subcommand no variable is known.
   A command name or `run` target that is an expansion nothing resolves may
   run anything: the walk continues past it and the item is never CLOSED.
   `env:raw-boot` reads every value with each run-time assignment any value
   makes applied, and is UNKNOWN when a command name in it is not followed. An
   `#include` is read where it stands, so a `+=` in it appends to the value set
   before it, and under an unresolved `#if` everything it sets is uncertain.
   Only `CONFIG_` symbols are resolved: an `#ifdef` or `#ifndef` on any other
   symbol (a header the checker does not read may define it), or a condition
   on a symbol the environment files `#define` or `#undef`, is unresolved, so
   both branches are read and a WARN line names it.
   The `.env` file goes through the C preprocessor, so a name `#define`d in it
   or a `CONFIG_` symbol is replaced wherever it stands as a word of a
   variable name or value (`#define START source` makes `bootcmd=START
   ${loadaddr}` source first); what it becomes is not followed, so a WARN line
   names each such use and no env item is CLOSED. Macros from the board
   header that `config.h` pulls in are not read.
   `env:bootcmd-order` is OPEN when any path reaches an unauthenticated command
   first, including after an authentication failed, and CLOSED only when the
   AHAB path is reached, every path ends at it, after its failure with no
   unauthenticated boot, or at `reset` or `poweroff`, and nothing on the way
   was uncertain.
   `BOOTCOMMAND` read from the `.config` alone is OPEN when it names an
   unauthenticated command or a `booti`, `bootz` or `bootm` not on
   `${cntr_addr}`; UNKNOWN when it has a `run` target or a `${var}` command
   (their values are in the environment) or a branch of it may skip the AHAB
   path; and CLOSED only when the AHAB path is reached and every branch ends at
   it or at `reset` or `poweroff`.
4. Kconfig was resolved with bison, flex and m4 built from their release
   archives (bison-3.8.2.tar.xz SHA-256
   `9bba0214ccf7f1079c5d59210045227bcf619519840ebfa80cd3849cff5a5bf2`,
   flex-2.6.4.tar.gz `e87aae032bf07c26f85ac0ed3250998c37621d95f8bd748b31f15b33c45ee995`,
   m4-1.4.19.tar.xz `63aede5c6d33b6d9b13511cd0be2cac046f2e70fd0a07aa9573a04a82783af96`),
   not with the Yocto build's `bison-native` and `flex-native`. The `.config`
   was not compared with one from a BitBake run.
5. Only the defconfig of the `sd` and `sd-ecc` U-Boot configs was read; the
   `fspi` variant and the SPL symbols were not judged.

## Using the checker

```
scripts/uboot-posture-check.py [--defconfig] [--env FILE] [--include-dir DIR]... [--strict] <config>
```

| Argument or option | Type | Default | Effect |
| --- | --- | --- | --- |
| `<config>` | file, required | none | a resolved U-Boot `.config`, or a defconfig with `--defconfig` |
| `--defconfig` | flag | off | the file is a defconfig: Kconfig defaults are not applied, `WARN unresolved: Kconfig defaults not applied` is printed, and an absent symbol is UNKNOWN |
| `--env` | file | none | the board's default-environment `.env` file; it adds the three `env:` items |
| `--include-dir` | directory, repeatable | none | where an `#include <...>` of the `.env` file is read from; the first directory that holds it is used |
| `--strict` | flag | off | exit 1 when any item is OPEN or UNKNOWN |

The checker writes and fetches nothing. It prints its WARN lines, then one line for each item, then a summary:

```
OPEN CMD_FUSE got=y want=n (§5.3, owner Q4)
SUMMARY uboot-posture: 1 closed, 25 open, 0 unknown
```

- `CLOSED`: the setting has the closing value. `OPEN`: it does not. `UNKNOWN`: the input does not show it.
- `§5.1` is the stored environment, `§5.2` the prompt and autoboot, `§5.3` the boot paths.
- `owner Q<k>` names the open choice the item belongs to: `Q1` how the kernel is authenticated, `Q2` the
  stored environment, `Q3` the prompt, `Q4` the boot paths.

There are 23 items from the configuration, and 26 with `--env`.

Exit status: `0` report printed; `1` with `--strict`, an item is OPEN or UNKNOWN; `2` a usage error, a file
that cannot be read or a malformed configuration line.

Example, on the pinned U-Boot unpacked in `<uboot>`, without resolving Kconfig:

```sh
scripts/uboot-posture-check.py --defconfig \
    --env <uboot>/board/nxp/imx95_frdm/imx95_frdm.env --include-dir <uboot>/include \
    <uboot>/configs/imx95_19x19_frdm_pro_defconfig
```

This form reports `0 closed, 10 open, 16 unknown`, because the defaults Kconfig sets are not known.
`test/uboot_posture_check_test.sh` covers the checker.

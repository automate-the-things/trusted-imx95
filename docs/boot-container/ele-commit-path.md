# Boot container: every path that sends the ELE commit

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-23
> Conflicts with this document are defects. Fix them here first.

This page records which code paths send the EdgeLock enclave (ELE) commit request (`ELE_COMMIT_REQ`,
the request that raises the fused anti-rollback floor), and whether any of them runs without an
operator. It covers the pinned U-Boot, the board's default environment, the enclave user library and
this repository. It changes no U-Boot setting.

The commit writes fuses and cannot be undone. It needs the owner's approval, and nothing in this
repository scripts it.

The scanner is `scripts/ele-commit-scan.py`; its test is `test/ele_commit_scan_test.sh`. The scanner
reads files only: it writes nothing, fetches nothing and never talks to a board.

## What the scanner prints

The options, exit codes and an example are in [cli.md](cli.md#ele-commit-scanpy).

The scanner prints one line for each finding, `<finding> <name> <file>:<line> [<detail>]`, and then
`SUMMARY ele-commit: <n> defines, <n> manual, <n> automatic, <n> unknown, <n> repo, <n> info`.

| Finding | Meaning |
|---|---|
| DEFINE | a definition, a prototype or a command entry of a name, or the message id inside the function that sends it |
| MANUAL | a send only an operator reaches |
| AUTO | a send on a path that runs without an operator |
| UNKNOWN | a place the scanner cannot judge |
| REPO | a use in this repository's files: reported, not judged |
| INFO | a mention in a comment of this repository's files |

## 1. What was read

| Input | Pin | How it was found |
|---|---|---|
| U-Boot (`nxp-imx/uboot-imx`) | commit `bb41975aeb4cbd153b49c9fd62da1d64cd65968d`; archive SHA-256 `9d060f32c84b15c1ae2e9903c300d51b3088898b3ad80b95bca74c67ef6a4a52`, equal to `uboot_archive_sha256` before unpacking | `boot-container/inputs.lock` (`uboot_commit`, `uboot_archive_url`) |
| meta-imx | commit `2eb758f42cfb96042344815b7dd7755b06ba1e3b` | `boot-container/inputs.lock` (`meta_imx_commit`) |
| Machine | `meta-imx-bsp/conf/machine/imx95-19x19-lpddr5-frdm-pro.conf` at that commit: `UBOOT_CONFIG_BASENAME = "imx95_19x19_frdm_pro"` (line 28) | the file at that commit |
| `UBOOT_CONFIG` | meta-freescale `ca31f33c5b5e433939c5f8442d2de56925d638bd` (`platform-image/manifest.lock`), `conf/machine/include/imx95-evk.inc`, lines 20 to 23: default `sd`, which maps to `${UBOOT_CONFIG_BASENAME}_defconfig` | the machine file's `require` |
| Defconfig | `configs/imx95_19x19_frdm_pro_defconfig` in the U-Boot tree: `CONFIG_ENV_SOURCE_FILE="imx95_frdm"` (line 10), `CONFIG_BOOTCOMMAND="bootflow scan -l; run bsp_bootcmd"` (line 41); no `CONFIG_PREBOOT`, no `CONFIG_AHAB_BOOT` | from `UBOOT_CONFIG` |
| Default environment | `board/nxp/imx95_frdm/imx95_frdm.env`, which includes `include/env/nxp/imx_env.env` | `CONFIG_ENV_SOURCE_FILE`, in the board directory |
| Enclave user library (`NXP/imx-secure-enclave`) | commit `463845060a79dd9a6d39db3b3d8dff60225b9dfd` | `secure-key-handling/ele-lib.lock` (`ELE_COMMIT`) |
| This repository | the tracked files under `scripts/`, `platform-image/`, `boot-container/`, `secure-key-handling/`, `system-manager/`, `secure-world/` and the `Makefile` (not `docs/`, `test/` or the scanner) | the scanner's default scan |

Nothing was built: no U-Boot `make`, no bitbake.

## 2. The names

The scanner holds this table, with the same citations, beside its name list.
U-Boot lines are at `bb41975a`; library lines are at `46384506`.

| Name | Kind | Role | Citation |
|---|---|---|---|
| `ahab_commit` | command | the operator's console command | `arch/arm/mach-imx/ele_ahab.c:819` (the `U_BOOT_CMD` entry, which names `do_ahab_commit`) |
| `do_ahab_commit` | C function | the command's handler | `arch/arm/mach-imx/ele_ahab.c:752` |
| `ele_commit` | C function | builds and sends the request | `drivers/misc/imx_ele/ele_api.c:703`; prototype `arch/arm/include/asm/mach-imx/ele_api.h:198` |
| `ELE_COMMIT_REQ` | message id | the request | `arch/arm/include/asm/mach-imx/ele_api.h:36`; used at `drivers/misc/imx_ele/ele_api.c:718`, inside `ele_commit` |
| `hsm_commit` | library call | the enclave library's commit call | `include/hsm/internal/hsm_commit.h:47`; `src/common/hsm_api/hsm_commit.c:16` |

No other U-Boot function uses `ELE_COMMIT_REQ`: its only use outside the
header is inside `ele_commit`. The U-Boot tree also has an i.MX 8 command of
the same name, `ahab_commit` with its own `do_ahab_commit`
(`arch/arm/mach-imx/imx8/ahab.c:445` and `:406`). It does not call
`ele_commit`, and the i.MX 95 build does not include it (section 4).

The library's `hsm_commit` sends `ROM_COMMIT_MSG_REQ` (`src/common/hsm_api/hsm_commit.c:45`). That is
message id `0xA8` (`src/common/include/sab_msg_def.h:130`), the same id as U-Boot's `ELE_COMMIT_REQ`.
Its only caller is `exchange_commit_command` (`test/common/test_commit.c:54`), which the library's own
command-line tool also reaches (`tools/se_tools.c:419`). Both are run by hand.

## 3. The scanner's output

The table is the output of the example in [cli.md](cli.md#ele-commit-scanpy) on the inputs of section 1. The exit
status is 0, and 1 with `--strict`, because of the UNKNOWN findings.

| Finding | Name | File:line | Function or variable chain |
|---|---|---|---|
| DEFINE | `ELE_COMMIT_REQ` | `arch/arm/include/asm/mach-imx/ele_api.h:36` | |
| DEFINE | `ele_commit` | `arch/arm/include/asm/mach-imx/ele_api.h:198` | |
| DEFINE | `do_ahab_commit` | `arch/arm/mach-imx/ele_ahab.c:752` | |
| MANUAL | `ele_commit` | `arch/arm/mach-imx/ele_ahab.c:765` | in `do_ahab_commit` |
| DEFINE | `ahab_commit` | `arch/arm/mach-imx/ele_ahab.c:819` | |
| DEFINE | `do_ahab_commit` | `arch/arm/mach-imx/ele_ahab.c:819` | |
| DEFINE | `do_ahab_commit` | `arch/arm/mach-imx/imx8/ahab.c:406` | |
| DEFINE | `ahab_commit` | `arch/arm/mach-imx/imx8/ahab.c:445` | |
| DEFINE | `do_ahab_commit` | `arch/arm/mach-imx/imx8/ahab.c:445` | |
| DEFINE | `ele_commit` | `drivers/misc/imx_ele/ele_api.c:703` | |
| DEFINE | `ELE_COMMIT_REQ` | `drivers/misc/imx_ele/ele_api.c:718` | in `ele_commit` |
| UNKNOWN | `ahab_commit` | `board/nxp/imx95_frdm/imx95_frdm.env:41` | `dom0fdt_file`: the macro `CONFIG_DEFAULT_FDT_FILE` is not followed |
| UNKNOWN | `ahab_commit` | `board/nxp/imx95_frdm/imx95_frdm.env:66` | `kernel_addr_r`: the macro `CONFIG_SYS_LOAD_ADDR` is not followed |
| UNKNOWN | `ahab_commit` | `board/nxp/imx95_frdm/imx95_frdm.env:75` | `fdtfile`: the macro `CONFIG_DEFAULT_FDT_FILE` is not followed |
| UNKNOWN | `ahab_commit` | `board/nxp/imx95_frdm/imx95_frdm.env:77` | `mmcdev`: the macro `CONFIG_ENV_MMC_DEVICE_INDEX` is not followed |
| UNKNOWN | `ahab_commit` | `board/nxp/imx95_frdm/imx95_frdm.env:84` | `bootcmd>bsp_bootcmd>bootscript>source`: a boot script the environment does not hold |
| UNKNOWN | `ahab_commit` | `include/env/nxp/imx_env.env:6` | `bootcmd>bsp_bootcmd>mmcboot>mmcargs>console>${console},${baudrate}`: a command name that is an expansion |

`SUMMARY ele-commit: 10 defines, 1 manual, 0 automatic, 6 unknown, 31 repo, 0 info`

The macros stand for a device tree name, a load address and an MMC device index. The last UNKNOWN comes
from the kernel arguments (`console=...`). None of these five values holds the command. The boot script is the one open path (section 5).

The 31 REPO findings are all `enum ele_commit`, the enclave client's type for how a key-store update was
acknowledged, in these files under `secure-key-handling/client/`. The name matches U-Boot's function, but
the type sends nothing.

| File | Findings |
|---|---|
| `ele_client.c` | 6 |
| `ele_client.h` | 6 |
| `ele_client_cli.c` | 4 |
| `ele_client_test.c` | 10 |
| `ele_hsm_backend_test.c` | 5 |

No scanned file uses `ahab_commit`, `do_ahab_commit`, `ELE_COMMIT_REQ` or `hsm_commit`.

The scanner reads the environment as follows. `bootcmd` comes from the
defconfig's `CONFIG_BOOTCOMMAND`. `bootflow scan -l` lists boot flows and
boots none, so it is not followed. `${get_cmd}` in `netboot` takes the values
that `setenv get_cmd` gives elsewhere in the environment (`dhcp`, `tftp`,
`fatload ...`). The `#ifdef` branches of the environment file are all kept.
A `+=` appends to every value the variable can hold. Under a conditional, the
value without the append is kept as well. Past 64 values a conditional `+=` is
UNKNOWN.

A variable's values are its default ones plus every value a `setenv`
(with or without `-f`), `env set` or hush `name=value` elsewhere in the
environment gives it, including one inside a value set this way (`setenv a
'setenv b ...'`), to any depth. A command name, and an `env` or `bootflow`
subcommand, counts up to its first dot, as U-Boot looks it up (`setenv.x` is
`setenv`, `ahab_commit.x` is `ahab_commit`, `bootflow boot.x` boots). A
`setenv` with no value and an `env delete` give the variable an empty value.
A command whose name is a whole expansion (`${prefix} ahab_commit 1`) is
read as each value of the variable followed by the command's other words, so
an empty `prefix` leaves `ahab_commit` as the command; a value that keeps
expanding into itself stops at a limit and is UNKNOWN. Where a value cannot
be established, the scan reports UNKNOWN rather than following the default:

- `env import`, `env default`, `env load`, `env select`, an `env` subcommand
  the scanner does not model, `setenv -e` or `env set -e`, and a `setenv` or
  `env delete` whose name is an expansion may replace any variable. Each one reached is
  UNKNOWN, and so is every `run`, `${var}` command and `boot` lookup reached,
  including one in a helper the import is called from.
- `setexpr` (any size suffix), `askenv`, `editenv`, `env ask` and `env edit`
  set their variable to a value the scan does not follow, and so does a `for`
  loop (`c=echo; for c in ahab_commit; do ${c} 1; done` runs
  `ahab_commit`). So may any other
  command not modelled, for its literal arguments (`fdt get value`, `part
  uuid`) and for the variables loads set (`filesize`, `bootfile`, ...). A
  `run`, `${var}` command or `boot` lookup of such a variable is UNKNOWN.
- A command name that is part expansion (`r${a}n`), or an abbreviation that
  U-Boot would run as `run`, `setenv`, `source` or another command the scan
  follows, is UNKNOWN.
- A shell form the scan does not model is UNKNOWN: an unquoted `{`, `}`,
  `(` or `)` outside `${...}` (a group, a subshell, a function definition),
  a `$(...)` or backquoted command substitution, a pipe (`|`), a background
  job (`&`), an unterminated `${`, and a command that starts with `case`,
  `esac`, `function`, `select` or `in`. The commands inside a group are
  still read, so `{ ahab_commit 1; }` is AUTO as well.

Words are read as hush reads them: quotes and backslashes are removed before
a command name is matched (`ahab_\commit`, `ahab_"commit"` and
`"ahab"_commit` are `ahab_commit`), a backslash inside single quotes is text,
and a newline ends a command as `;` does. A line of an environment file that
names `ahab_commit` but is neither a variable nor an `#include` (a `#define`
the preprocessor can expand into a value, a line the reader does not parse)
is UNKNOWN, and so is a `CONFIG_BOOTCOMMAND` or `CONFIG_PREBOOT` line whose
value is not a quoted string. A name `#define`d in an environment file (or a
file it includes), or a `CONFIG_` symbol, used as a word of a variable name or
value is UNKNOWN: the preprocessor replaces it (`#define R run` makes
`bootcmd=R next` run `next`) and what it becomes is not followed. Macros from
the board header that `config.h` pulls in are not read.

These rules are not ordered: an import anywhere on a reached path makes
every lookup reached UNKNOWN.

In C sources a name outside a function is DEFINE only as a prototype or
definition (the name followed by `(`), as an argument of a `U_BOOT_CMD` or
`U_BOOT_SUBCMD` registration, or as the name a declaration declares
(`extern const u8 ELE_COMMIT_REQ;`) or a `#define` defines. Inside the value of another macro it is UNKNOWN. Any other file-scope use, such as an
alias `static const unsigned req = ELE_COMMIT_REQ;` or a string holding the
command, is UNKNOWN: the code that reads it is not followed. A function name used without a call (a function
pointer's initialiser or assignment, `&name`, an argument), at file scope or
inside a function, is UNKNOWN: the pointer can be called from code that does
not name the function.

## 4. What builds each defining file in

| File | Makefile line | Kconfig symbol | For this board |
|---|---|---|---|
| `arch/arm/mach-imx/ele_ahab.c` (`ahab_commit`, `do_ahab_commit`) | `arch/arm/mach-imx/Makefile:102`, `obj-$(CONFIG_AHAB_BOOT)`, inside the `imx8ulp imx9` block (lines 100 to 103) | `AHAB_BOOT` (`arch/arm/mach-imx/imx9/Kconfig:3`, a bool with no default) | the defconfig does not set it, so the stock build has no `ahab_commit` command |
| `drivers/misc/imx_ele/ele_api.c` (`ele_commit`) | `drivers/misc/Makefile:50` (`obj-$(CONFIG_IMX_ELE) += imx_ele/`); `drivers/misc/imx_ele/Makefile:3` | `IMX_ELE` (`drivers/misc/Kconfig:374`), selected by `ARCH_IMX9` (`arch/arm/Kconfig:943`, select at line 952) | built in |
| `arch/arm/mach-imx/imx8/ahab.c` (the i.MX 8 `ahab_commit`) | `arch/arm/mach-imx/Makefile:348` (`obj-$(CONFIG_ARCH_IMX8) += imx8/`); `arch/arm/mach-imx/imx8/Makefile:9` | `ARCH_IMX8` and `AHAB_BOOT` | not built for i.MX 95 |

No file in this repository sets `CONFIG_AHAB_BOOT` for a build; only a test fixture holds it.

## 5. Does any path run without an operator?

Nothing in the pinned U-Boot or in this repository sends the commit without an
operator.

- In the pinned U-Boot, `ele_commit` has one caller: the handler of the
  `ahab_commit` console command. No SPL, board, AVB or boot-control code calls
  it, and no other function sends `ELE_COMMIT_REQ`. The command is built only
  with `CONFIG_AHAB_BOOT`, which the board's defconfig does not set.
- The board's default environment does not run `ahab_commit` from `bootcmd`,
  or from any variable `bootcmd` reaches. No variable holds it at all.
- This repository's scripts, recipes and client code do not use the command,
  the handler, the message id or the library's commit call.
- The enclave library's command-line tool can send the commit from Linux, but only when an operator runs it.

One open path: the default `bootcmd` can run a boot script from the boot
partition (`bsp_bootcmd` runs `loadbootscript`, which loads `${script}` from
mmc, then `bootscript`, which runs `source`). A script there
could hold `ahab_commit` once `CONFIG_AHAB_BOOT` is set. This repository
installs no such script, but the environment cannot show what a boot
partition holds.

Recommendation (a) of question 2 in [owner-questions.md](../owner-questions.md#boot-container), a manual and
owner-authorised commit, is what this read found. That is the answer to the question. The commit is not scripted
here, and each one needs the owner's approval.

## 6. Not confirmed

- The boot script that `bsp_bootcmd` sources
  (`board/nxp/imx95_frdm/imx95_frdm.env:84`). Its file name
  is `${script}`, which the environment file does not define; board code that
  could set it at run time was not read.
- Code paths that build the request without any of the names in section 2
  (for example a raw message id number). The scanner matches names.
- Environment `#ifdef` branches are not evaluated; all are kept, which can only
  add findings.
- The environment a board really holds. Section 3 reads the default environment
  in the source. No captured environment has been scanned.

To scan a captured environment, save the output of U-Boot's `printenv` to a
file, with each variable at the start of its line, and give that file alone to
the scanner:

```sh
scripts/ele-commit-scan.py --env printenv.txt
```

Leave out `--defconfig`: the capture holds its own `bootcmd`. Read the lines
that name the capture file:

- AUTO: `bootcmd`, `preboot` or `altbootcmd` reaches `ahab_commit`. The check fails.
- MANUAL: a variable holds `ahab_commit`, but nothing automatic runs it. The
  check fails too: no variable may hold the command.
- UNKNOWN: read the variable the line names. The default environment gives one
  for the boot script (section 5), so `--strict` exits 1 on it.

The scanner does not report `saveenv`. Search the capture for it and for
`env save` separately:

```sh
grep -nE 'saveenv|env +save' printenv.txt
```

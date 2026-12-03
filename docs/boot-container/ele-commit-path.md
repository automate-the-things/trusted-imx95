# Boot container: every path that sends the ELE commit

Status: measured, report only (#359). This page changes no U-Boot setting and
answers no owner question. It records which code paths send the EdgeLock
Enclave commit request (`ELE_COMMIT_REQ`, the request that raises the fused
anti-rollback floor), and whether any of them runs without an operator. That
fact is the input to
[anti-rollback-survey.md, section 5, question 2](anti-rollback-survey.md#5-questions-for-the-owner).
The survey and its questions stay as they are; they are the owner's.

The scanner is `scripts/ele-commit-scan.py`; its test is
`test/ele_commit_scan_test.sh`.

## 1. What was read

| Input | Pin | How it was found |
|---|---|---|
| U-Boot (`nxp-imx/uboot-imx`) | commit `bb41975aeb4cbd153b49c9fd62da1d64cd65968d`; archive SHA-256 `9d060f32c84b15c1ae2e9903c300d51b3088898b3ad80b95bca74c67ef6a4a52`, equal to `uboot_archive_sha256` before unpacking | `boot-container/inputs.lock` (`uboot_commit`, `uboot_archive_url`) |
| meta-imx | commit `2eb758f42cfb96042344815b7dd7755b06ba1e3b` | `boot-container/inputs.lock` (`meta_imx_commit`) |
| Machine | `meta-imx-bsp/conf/machine/imx95-19x19-lpddr5-frdm-pro.conf` at that commit: `UBOOT_CONFIG_BASENAME = "imx95_19x19_frdm_pro"` (line 28) | read with `git show` from a blobless clone |
| `UBOOT_CONFIG` | meta-freescale `ca31f33c5b5e433939c5f8442d2de56925d638bd` (`platform-image/manifest.lock`), `conf/machine/include/imx95-evk.inc`, lines 20 to 23: default `sd`, which maps to `${UBOOT_CONFIG_BASENAME}_defconfig` | the machine file's `require` |
| Defconfig | `configs/imx95_19x19_frdm_pro_defconfig` in the U-Boot tree: `CONFIG_ENV_SOURCE_FILE="imx95_frdm"` (line 10), `CONFIG_BOOTCOMMAND="bootflow scan -l; run bsp_bootcmd"` (line 41); no `CONFIG_PREBOOT`, no `CONFIG_AHAB_BOOT` | from `UBOOT_CONFIG` |
| Default environment | `board/nxp/imx95_frdm/imx95_frdm.env`, which includes `include/env/nxp/imx_env.env` | `CONFIG_ENV_SOURCE_FILE`, in the board directory |
| Enclave user library (`NXP/imx-secure-enclave`) | commit `463845060a79dd9a6d39db3b3d8dff60225b9dfd` (`git rev-parse HEAD` equal) | `secure-key-handling/ele-lib.lock` (`ELE_COMMIT`) |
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

The library has commit sources named `hsm_commit` and `sab_commit`
(`src/common/hsm_api/hsm_commit.c`, `src/common/sab_msg/sab_commit.c`). Its
only caller of `hsm_commit` is its own test program,
`test/common/test_commit.c:54`, in `exchange_commit_command`. Which enclave
message id `sab_commit` sends was not read (section 6).

## 3. The scanner's output

Command (from the U-Boot tree's root):
`scripts/ele-commit-scan.py --uboot . --env board/nxp/imx95_frdm/imx95_frdm.env --defconfig configs/imx95_19x19_frdm_pro_defconfig`,
with the repository scan at its default. Exit 0; with `--strict`, exit 1 (one
UNKNOWN).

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
| UNKNOWN | `ahab_commit` | `board/nxp/imx95_frdm/imx95_frdm.env:84` | `bootcmd>bsp_bootcmd>bootscript>source` (a boot script the environment does not hold) |
| REPO | `ele_commit` | `secure-key-handling/client/ele_client.c:4, 22, 33, 55, 97` | as an enum tag |
| REPO | `ele_commit` | `secure-key-handling/client/ele_client.h:30, 53, 54, 77, 87` | as an enum tag |
| REPO | `ele_commit` | `secure-key-handling/client/ele_client_cli.c:37` | as an enum tag |
| REPO | `ele_commit` | `secure-key-handling/client/ele_client_test.c:32, 36, 64, 112, 127, 146` | as an enum tag |
| REPO | `ele_commit` | `secure-key-handling/client/ele_hsm_backend_test.c:117, 280, 459` | as an enum tag |

`SUMMARY ele-commit: 10 defines, 1 manual, 0 automatic, 1 unknown, 20 repo, 0 info`

The table groups the 20 REPO lines by file; the scanner prints one line each.
They are all `enum ele_commit`, the client's type for how a key-store update
was acknowledged. The name matches U-Boot's function, but the type sends
nothing. No file in this repository uses `ahab_commit`, `do_ahab_commit`,
`ELE_COMMIT_REQ` or `hsm_commit`.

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
every lookup reached UNKNOWN. For the board's environment the rules before
the shell-form rule add no finding; the table above is the output under
them. The shell-form, word and unparsed-line rules came later (section 6).

In C sources a name outside a function is DEFINE only as a prototype or
definition (the name followed by `(`), as an argument of a `U_BOOT_CMD` or
`U_BOOT_SUBCMD` registration, or as the name a declaration declares
(`extern const u8 ELE_COMMIT_REQ;`). Any other file-scope use, such as an
alias `static const unsigned req = ELE_COMMIT_REQ;` or a string holding the
command, is UNKNOWN: the code that reads it is not followed. A function name used without a call (a function
pointer's initialiser or assignment, `&name`, an argument), at file scope or
inside a function, is UNKNOWN: the pointer can be called from code that does
not name the function. Every DEFINE in the table above is a prototype, a
definition or a `U_BOOT_CMD` entry, so the table is the same under this rule.

## 4. What builds each defining file in

| File | Makefile line | Kconfig symbol | For this board |
|---|---|---|---|
| `arch/arm/mach-imx/ele_ahab.c` (`ahab_commit`, `do_ahab_commit`) | `arch/arm/mach-imx/Makefile:102`, `obj-$(CONFIG_AHAB_BOOT)`, inside the `imx8ulp imx9` block (lines 100 to 103) | `AHAB_BOOT` (`arch/arm/mach-imx/imx9/Kconfig:3`, a bool with no default) | the defconfig does not set it, so the stock build has no `ahab_commit` command |
| `drivers/misc/imx_ele/ele_api.c` (`ele_commit`) | `drivers/misc/Makefile:50` (`obj-$(CONFIG_IMX_ELE) += imx_ele/`); `drivers/misc/imx_ele/Makefile:3` | `IMX_ELE` (`drivers/misc/Kconfig:374`), selected by `ARCH_IMX9` (`arch/arm/Kconfig:943`, select at line 952) | built in |
| `arch/arm/mach-imx/imx8/ahab.c` (the i.MX 8 `ahab_commit`) | `arch/arm/mach-imx/Makefile:348` (`obj-$(CONFIG_ARCH_IMX8) += imx8/`); `arch/arm/mach-imx/imx8/Makefile:9` | `ARCH_IMX8` and `AHAB_BOOT` | not built for i.MX 95 |

No file in this repository sets `CONFIG_AHAB_BOOT`.

## 5. Answer for question 2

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

One open path: the default `bootcmd` can run a boot script from the boot
partition (`bsp_bootcmd` runs `loadbootscript`, which loads `${script}` from
mmc, then `bootscript`, which runs `source`). A script there
could hold `ahab_commit` once `CONFIG_AHAB_BOOT` is set. This repository
installs no such script, but the environment cannot show what a boot
partition holds.

Recommendation (a) in question 2, a manual and owner-authorised commit, is
what this read found. The decision stays the owner's.

## 6. Not confirmed

- The boot script that `bsp_bootcmd` sources
  (`board/nxp/imx95_frdm/imx95_frdm.env:84`, the one UNKNOWN). Its file name
  is `${script}`, which the environment file does not define; board code that
  could set it at run time was not read.
- Which enclave message `sab_commit` in the library sends, and whether it is
  the same request as U-Boot's `ELE_COMMIT_REQ`. The scanner found the library
  names by name only; their bodies were not read.
- Code paths that build the request without any of the names in section 2
  (for example a raw message id number). The scanner matches names.
- Environment `#ifdef` branches are not evaluated; all are kept, which can only
  add findings.
- The board's environment has not been scanned again under the shell-form,
  word and unparsed-line rules of section 3; the table there was measured
  before them.

## 7. Link from the boot container architecture

This page is not linked from `architecture.md` or `boot-image.md` yet (#313 and
#300 change them). The link line to add to `architecture.md` later:

`- Every path that sends the ELE commit, and whether any runs without an operator: [ele-commit-path.md](ele-commit-path.md).`

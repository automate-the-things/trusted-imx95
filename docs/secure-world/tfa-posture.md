# TF-A BL31 build posture (imx-atf, i.MX 95)

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

What the BL31 build that `make secure-world` runs resolves to, read from the pinned TF-A tree's makefiles. The release
set is in [imx-atf-flags.inc](../../platform-image/recipes-bsp/imx-atf/imx-atf-flags.inc), which the image's imx-atf
bbappend and the build script both read. Every flag of the checker is in [cli.md](cli.md).

## 1. What was read

- **Tree:** NXP `imx-atf` at `TFA_COMMIT` `af9eb2c1748ee3abc0ead7dc76e462f50c573036` (branch `lf_v2.14`), the
  commit [secure-world/bsp.lock](../../secure-world/bsp.lock) pins, cloned into a temporary directory outside this
  repository; `git rev-parse HEAD` equalled the pin.
- **Command line:** the one `scripts/secure-world-build.sh` passes to the `bl31` step (its `bl31_args` list):
  `PLAT=imx95 SPD=opteed BL32_BASE=0x8C000000 BL32_SIZE=0x02000000` (from the lock), the TF-A release set
  `DEBUG=0 LOG_LEVEL=20 ENABLE_ASSERTIONS=1 HARDEN_SLS=1 SEPARATE_CODE_AND_RODATA=1 SDEI_SUPPORT=0` (from
  `imx-atf-flags.inc`), plus `BUILD_BASE` and `CROSS_COMPILE`, which set no posture. Items the set does not name
  take the tree's default.
- **Makefiles, in make's include order** (top-level `Makefile` lines 25-27, 33, 37, 40, 51, 172, 211, 255, 272, then
  the later includes): the checker reads `Makefile`, `make_helpers/build_macros.mk` (its `define` bodies, to see what
  each `$(call ...)` assigns), `make_helpers/defaults.mk`, `services/spd/opteed/opteed.mk`,
  `plat/imx/imx9/imx95/platform.mk` (with `lib/xlat_tables_v2/xlat_tables.mk`, which it includes),
  `lib/stack_protector/stack_protector.mk` and `bl31/bl31.mk`. It mirrors `make_helpers/plat_helpers.mk` lines 26
  and 31-32 (the platform makefile is the one `plat/**/imx95/platform.mk`; the tree has no
  `platform_defaults.mk` for it). It skips the other includes (`build-rules.mk`, `common.mk`, `cpu-ops.mk`,
  `toolchain.mk`, `compiler-rt.mk`, `backtrace.mk`, `arch_features.mk`, `rmmd.mk`, `libc.mk`, `gic.mk`, `constraints.mk`,
  `cflags.mk`, and the includes of `bl31.mk`); `--list-files` prints the list. The cross-check in section 3 shows
  no item takes its final value in a skipped file.
- **Toolchain** (for the cross-check only): Arm GNU Toolchain 15.2.Rel1, the lock's `TOOLCHAIN_URL`, its SHA-256
  checked against `TOOLCHAIN_SHA256` before unpacking.

The checker is [scripts/tfa-posture-check.py](../../scripts/tfa-posture-check.py) (python3, stdlib, offline):

```
python3 scripts/tfa-posture-check.py --tree <imx-atf tree> [--lock FILE] [--set VAR=VALUE]... [--strict] [--list-files]
```

From the lock it takes `TFA_PLAT`, `BL32_BASE` and `BL32_SIZE`, and it adds `SPD=opteed`. It does not read
`imx-atf-flags.inc`: give each setting of the release set with `--set`, or the report shows the tree's defaults.

It applies `:=`, `::=`, `:::=`, `=`, `?=`, `+=` and `!=` (UNKNOWN: a shell runs it), with the `override`, `export`
and `private` modifiers in any order, by GNU make's precedence (command-line variables win over every assignment that
is not `override`). A `define` is an assignment of its body under its header's operator (none is `=`), so `ifdef`
sees it, a later `define` replaces an earlier assignment and the reverse, and `define X ?=` sets `X` only when unset;
`undefine` unsets a name again. A `define` or `undefine` under a false condition does nothing, one under a condition
it cannot evaluate makes the name UNKNOWN, and one of a name it cannot expand is not knowable (below). It expands `$(VAR)` and `${VAR}`, and
the substitution references `$(VAR:A=B)` and `$(VAR:%A=%B)` as `$(patsubst %A,%B,$(VAR))` (GNU make 4.4
`src/expand.c`, `variable_expand_string`; one with a backslash in A or B is UNKNOWN), and evaluates `ifeq`, `ifneq`, `ifdef` and
`ifndef` when every operand is known. Whitespace counts as GNU make 4.4 counts it (`src/read.c`,
`conditional_line`): a quoted operand keeps all of it, so `ifneq "0" "0 "` is true; in `(A,B)` the blanks around the
comma are dropped but `A` keeps its leading and `B` its trailing blanks; a value keeps its trailing blanks, those
before a `#` comment and through `$(eval ...)` included (`parse_variable_definition` in `src/variable.c`,
`remove_comments` in `src/read.c`), and a continuation folds to one space (`collapse_continuations` in
`src/misc.c`). `ifdef` on more than one word is UNKNOWN, and a conditional without its closing paren or quote exits 2. A value behind `$(shell ...)`, a `$(call ...)` or `$(eval ...)` that may assign
it, or a condition it cannot evaluate is UNKNOWN with the file and line. A makefile included under a condition it
cannot evaluate is still read, with every assignment in it UNKNOWN. A macro's computed target (`$(1) := 1`) is bound
to the call's arguments, so a helper variable it sets is UNKNOWN too, and a computed function name (`$(X)_RULE`) is
bound to every macro it can name; a `define` or `undefine` in a macro body sets its bound name as an
assignment does. A line that is one `$(eval TEXT)` without a `$(call ...)` is read as make reads
it: TEXT is expanded (a `define`d variable reads as its body) and the result is read as makefile lines, so
`POSTURE = SDEI_SUPPORT := 1` then `$(eval $(POSTURE))` sets `SDEI_SUPPORT`. An `$(eval ...)` whose text cannot be
expanded, expands to a conditional, include or `define`, or assigns a computed name inside another function is not
knowable; so is a macro body line that is an `$(eval ...)` of anything but an assignment or a `$(call ...)`, and a
macro body line that is one variable reference it cannot expand or that expands to an assignment with a computed
name (one that expands to a literal assignment makes that name UNKNOWN). Text make expands as it reads a line (an
immediate value, including the command of `!=` and a `+=` onto a simple variable, even when the command line overrides
the assignment; a condition; an include, `export` or `vpath` line; a rule's targets and prerequisites; an `$(info ...)`
line; a line of references; a recipe, when it runs) runs every `$(eval ...)` and `$(call ...)` it reaches, written in
it or held by a recursive variable it references, so `IGNORED := $(eval SDEI_SUPPORT := 1)` sets `SDEI_SUPPORT`. They run
in make's order: left to right, a reference's arguments before it, a variable's text again on every reference, and a
variable an earlier one defines is expanded by a later reference; more references than the checker follows make the
line not knowable. What they set is applied when they surely run, and UNKNOWN when they may not (inside another function, under a condition it
cannot evaluate, in a recipe or a target-specific value); a computed function name, or a variable whose text is not
known, makes the line not knowable. When a line may set
a name the checker cannot know, every item and every variable set so far outside the command line is UNKNOWN, and
from then on so is a variable never set. `--set`, `--strict` and `--list-files` work with `--tree` only. Report mode
exits 0; `--strict` exits 1 on any OPEN or UNKNOWN item; usage errors, a missing tree or included makefile and an unreadable file exit 2. Its test is
`test/tfa_posture_check_test.sh` (a synthetic tree built at run time; no TF-A source is committed).

## 2. Result

Each item with a closing value is held to it: `DEBUG=0` ([build.md](build.md) `bl31.bin` row, "release build"),
`SDEI_SUPPORT=0` ([section 4](#4-sdei)), and the TF-A release settings of
[architecture.md](architecture.md#tf-a-release-settings): `LOG_LEVEL` one decimal number no greater than 20,
`ENABLE_ASSERTIONS=1`, `HARDEN_SLS=1`, `SEPARATE_CODE_AND_RODATA=1`, and `ENABLE_STACK_PROTECTOR=strong` (an open
finding until the i.MX 95 port supplies a canary source). A value that does not meet its closing value, including an
empty or unset one, a list or a non-number where a number is wanted, is OPEN. The other items are INFO: the value is
reported and no policy is set here.

**Checker output on the tree above:** `SUMMARY tfa-posture: 0 closed, 0 open, 12 unknown, 0 info`, with and
without the release set and the lock's values as `--set` arguments; `--strict` exits 1. Every item is UNKNOWN at `Makefile:971`, `$(eval $(call MAKE_LIB,c))`: the `MAKE_LIB_OBJS` macro it calls
runs `$(eval $(foreach obj,$(C_OBJS),$(call MAKE_C_LIB,...)))`, which the checker cannot bind to a known set of
names, and the macro bodies it reaches `-include` generated dependency files. The checker fails closed there rather
than assume what those lines set.

**The values, from make's database** (section 3). Paths are in the `imx-atf` tree at `af9eb2c`; lines are 1-based.

| Verdict | Item | Got | Closing value | Source (file:line) | Document |
| --- | --- | --- | --- | --- | --- |
| meets | `DEBUG` | `0` | `0` | command line (`imx-atf-flags.inc`; the tree's default, `make_helpers/defaults.mk:73`, is also 0) | [build.md](build.md) `bl31.bin` row |
| meets | `LOG_LEVEL` | `20` (NOTICE) | 20 or lower | command line (`imx-atf-flags.inc`; without it, `Makefile:143` gives 20 when `DEBUG` is 0) | architecture.md |
| meets | `ENABLE_ASSERTIONS` | `1` | `1` | command line (`imx-atf-flags.inc`; the tree's `Makefile:54` would give `${DEBUG}`, 0) | architecture.md |
| meets | `HARDEN_SLS` | `1` | `1` | command line (`imx-atf-flags.inc`; default 0, `make_helpers/defaults.mk:177`) | architecture.md |
| meets | `SEPARATE_CODE_AND_RODATA` | `1` | `1` | command line (`imx-atf-flags.inc`; default 0, `make_helpers/defaults.mk:255`) | architecture.md |
| INFO | `CRASH_REPORTING` | `0` | none given | `bl31/bl31.mk:219` (`:= $(DEBUG)` under `ifndef`, lines 218-220) | none |
| meets | `SDEI_SUPPORT` | `0` | `0` | command line (`imx-atf-flags.inc`; default 0, `make_helpers/defaults.mk:236`) | [Section 4](#4-sdei) |
| INFO | `ENABLE_RUNTIME_INSTRUMENTATION` | `0` | none given | `make_helpers/defaults.mk:101` | none |
| INFO | `ENABLE_PMF` | `0` | none given | `Makefile:55` (`:= ${ENABLE_RUNTIME_INSTRUMENTATION}`; the default at `defaults.mk:95` is overwritten) | none |
| does not meet | `ENABLE_STACK_PROTECTOR` | `none` | `strong` | `lib/stack_protector/stack_protector.mk:11` (the `defaults.mk:104` value 0 becomes `none`, so the build passes `-fno-stack-protector`, lines 14-15) | architecture.md |
| INFO | `BRANCH_PROTECTION` | `0` | none given | `make_helpers/defaults.mk:49` (0 selects `BP_OPTION := none`, `Makefile:284-286`: no PAC, no BTI) | none |
| INFO | `SPD` | `opteed` | none given | command line (`services/spd/opteed/opteed.mk` is included, `Makefile:255`) | none |

- **Does not meet:** `ENABLE_STACK_PROTECTOR` only, an open finding: the release set does not carry it, and it stays
  open until the i.MX 95 port supplies a canary source.
- **The built binary** (`make secure-world`, two clean builds byte-identical): `bl31.bin` is 50373
  bytes, SHA-256 `8bdf5e89f3470f8bc5dbc2dd1062be4b1dbecde8d52995d9a80f648c80ed8bba`. In `bl31.elf`, `__BL31_END__`
  is `0x8A225000`, below the `BL31_BASE` + `BL31_SIZE` limit `0x8A240000` (110592 bytes to spare), and
  `__TEXT_END__` (`0x8A20B000`) and `__RW_START__` (`0x8A20C000`) fall on page boundaries, as
  `SEPARATE_CODE_AND_RODATA=1` lays them out. Every setting of the set built; none is left open for a build failure
  or a `BL31_SIZE` overflow.
- **Platform switches added:** none. `plat/imx/imx9/imx95/platform.mk` has one optional switch,
  `SYS_PWR_FULL_CTRL ?= 0` (line 60), which is not tied to a debug console, a SiP call or a test path. The
  M7, logical-machine and SiP handler sources are listed without a switch (`platform.mk:30-31`, `42-43`), so
  the i.MX 95 build has no make-level switch for them; leaving the M7 SiP calls out would need a source change.

### The build gate: make's own database

The makefile resolver (`--tree`) stays for reports: on this tree it gives every item as UNKNOWN, so the table above holds
make's values. The build itself is also judged from the values make resolved. `scripts/secure-world-build.sh` runs the BL31 make line a second time with `-p -n` in place
of `-j` (the one `bl31_args` list both calls use, the same `env -i` environment), which prints make's database and builds nothing, and
judges it:

```
python3 scripts/tfa-posture-check.py --make-db <database> [--open NAME]...
```

`--make-db` reads the `# Variables` section of the database (a simple variable's printed value; a recursive one's
`$(VAR)` and `${VAR}` expanded from the same section, any other expansion not met) and judges every item of the table
with the same closing values. An item that meets its value prints `OK`, one that does not prints `FAIL`, and one named
by `--open` prints `INFO open` in place of `FAIL`. An item without a closing value prints `INFO`. `--open` takes only an item with a closing value; any other name
exits 2. An item the database lacks does not meet. The global section is
not the whole story when a makefile scopes a value to a target or a pattern (`bl31: NAME := value`,
`%.o: NAME := value`), which make prints in the later sections of the database; the checker does not judge such a
value, so an item with a closing value and one of these prints `FAIL ... target-specific value not judged`, `--open` or not. The checker exits 0 when
every item is met or open, 1 when an item is not met (the `FAIL` line names it) and 2 on a usage error or when the file
is not a make database. Its last two lines are `SUMMARY tfa-posture make-db: <n> met, <n> open, <n> not met, <n> info` and the posture
line: `tfa-posture: DEBUG=0 LOG_LEVEL=20 ... ENABLE_STACK_PROTECTOR=none(open)`, which lists the
judged values.

The build passes `--open ENABLE_STACK_PROTECTOR`, the one open setting above, and no other. Any other setting not met
stops the build before anything is published; on success the `tfa-posture:` line goes into `build-info.txt`.

## 3. Cross-check against make's database

`make -C <tree> PLAT=imx95 SPD=opteed BL32_BASE=0x8C000000 BL32_SIZE=0x02000000 DEBUG=0 LOG_LEVEL=20
ENABLE_ASSERTIONS=1 HARDEN_SLS=1 SEPARATE_CODE_AND_RODATA=1 SDEI_SUPPORT=0 CROSS_COMPILE=aarch64-none-linux-gnu-
BUILD_BASE=<tmp> -p -n bl31`, with the pinned toolchain on `PATH` and a clean environment, exited 0. For every item, make's database gives the value and origin below (the source column of section 2):

| Item | make value | make origin |
| --- | --- | --- |
| `DEBUG` | `0` | command line |
| `LOG_LEVEL` | `20` | command line |
| `ENABLE_ASSERTIONS` | `1` | command line |
| `HARDEN_SLS` | `1` | command line |
| `SEPARATE_CODE_AND_RODATA` | `1` | command line |
| `CRASH_REPORTING` | `0` | `bl31/bl31.mk`, line 219 |
| `SDEI_SUPPORT` | `0` | command line |
| `ENABLE_RUNTIME_INSTRUMENTATION` | `0` | `make_helpers/defaults.mk`, line 101 |
| `ENABLE_PMF` | `0` | `Makefile`, line 55 |
| `ENABLE_STACK_PROTECTOR` | `none` | `lib/stack_protector/stack_protector.mk`, line 11 |
| `BRANCH_PROTECTION` | `0` | `make_helpers/defaults.mk`, line 49 |
| `SPD` | `opteed` | command line |

Without the release set the same command gives `ENABLE_ASSERTIONS`, `HARDEN_SLS` and `SEPARATE_CODE_AND_RODATA` 0 from
`Makefile:54`, `defaults.mk:177` and `defaults.mk:255`, and `DEBUG`, `LOG_LEVEL` and `SDEI_SUPPORT` the same values
from the tree's defaults.

The database also gives `ENABLE_PAUTH 0` and `ENABLE_BTI 0` (`arch_features.mk` lines 157 and
192) and `BP_OPTION none`, consistent with `BRANCH_PROTECTION 0`.

## 4. SDEI

SDEI is **not enabled** in the pinned i.MX 95 BL31 build: `SDEI_SUPPORT` is 0 (`make_helpers/defaults.mk:236`),
the release set on the command line sets it to 0 (`imx-atf-flags.inc`), and make's database agrees (section 3). The
database's `BL31_SOURCES` names no SDEI source. The class of TF-A security advisory TFV-11 (SDEI) is
therefore not built in.

## 5. Not confirmed

- The C side: this page reads makefiles only. What each value does in the C source (for example, which messages
  `LOG_LEVEL` 20 still prints on the console, or what the SiP handler compiles in) is not read.
- The skipped makefiles are not read by the checker; that they set no item rests on the section 3 cross-check at
  this commit. A later commit could move an item into one of them; the cross-check would then differ.
- The binary: `bl31.bin` was built and its size and section bounds read (section 2); its code was not
  disassembled, so `HARDEN_SLS` and `ENABLE_ASSERTIONS` are confirmed as build inputs, not in the instructions.
- The image: its imx-atf bbappend requires the same `imx-atf-flags.inc`, so its BL31 takes the same set. The image's own
  `bl31.bin` is not judged by this checker.

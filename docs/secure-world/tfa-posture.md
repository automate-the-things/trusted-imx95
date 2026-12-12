# TF-A BL31 build posture (imx-atf, i.MX 95)

> Status: measured, report only (#352). This page changes no build flag and decides no owner question. It reads the
> pinned TF-A tree's makefiles and reports what the BL31 build that `make secure-world` runs resolves to.

## 1. What was read

- **Tree:** NXP `imx-atf` at `TFA_COMMIT` `af9eb2c1748ee3abc0ead7dc76e462f50c573036` (branch `lf_v2.14`), the
  commit [secure-world/bsp.lock](../../secure-world/bsp.lock) pins, cloned into a temporary directory outside this
  repository; `git rev-parse HEAD` equalled the pin.
- **Command line:** the one `scripts/secure-world-build.sh` lines 470-471 passes to the `bl31` step:
  `PLAT=imx95 SPD=opteed BL32_BASE=0x8C000000 BL32_SIZE=0x02000000` (from the lock), plus `BUILD_BASE` and
  `CROSS_COMPILE`, which set no posture. There is no `DEBUG=` on it, so every item below takes the tree's default.
- **Makefiles, in make's include order** (top-level `Makefile` lines 25-27, 33, 37, 40, 51, 172, 211, 255, 272, then
  the later includes): the checker reads `Makefile`, `make_helpers/build_macros.mk` (its `define` bodies, to see what
  each `$(call ...)` assigns), `make_helpers/defaults.mk`, `services/spd/opteed/opteed.mk`,
  `plat/imx/imx9/imx95/platform.mk` (with `lib/xlat_tables_v2/xlat_tables.mk`, which it includes),
  `lib/stack_protector/stack_protector.mk` and `bl31/bl31.mk`. It mirrors `make_helpers/plat_helpers.mk` lines 26
  and 31-32 (the platform makefile is the one `plat/**/imx95/platform.mk`; the tree has no
  `platform_defaults.mk` for it). It skips the other includes (`build-rules.mk`, `common.mk`, `cpu-ops.mk`,
  `toolchain.mk`, `compiler-rt.mk`, `backtrace.mk`, `arch_features.mk`, `libc.mk`, `gic.mk`, `constraints.mk`,
  `cflags.mk`, and the includes of `bl31.mk`); `--list-files` prints the list. The cross-check in section 3 shows
  no item takes its final value in a skipped file.
- **Toolchain** (for the cross-check only): Arm GNU Toolchain 15.2.Rel1, the lock's `TOOLCHAIN_URL`, its SHA-256
  checked against `TOOLCHAIN_SHA256` before unpacking.

The checker is [scripts/tfa-posture-check.py](../../scripts/tfa-posture-check.py) (python3, stdlib, offline):

```
python3 scripts/tfa-posture-check.py --tree <imx-atf tree> [--lock FILE] [--set VAR=VALUE]... [--strict] [--list-files]
```

It applies `:=`, `::=`, `:::=`, `=`, `?=`, `+=` and `!=` (UNKNOWN: a shell runs it), with the `override`, `export`
and `private` modifiers in any order, by GNU make's precedence (command-line variables win over every assignment that
is not `override`). A `define` is an assignment of its body under its header's operator (none is `=`), so `ifdef`
sees it, a later `define` replaces an earlier assignment and the reverse, and `define X ?=` sets `X` only when unset;
`undefine` unsets a name again. A `define` or `undefine` under a false condition does nothing, one under a condition
it cannot evaluate makes the name UNKNOWN, and one of a name it cannot expand is not knowable (below). It expands `$(VAR)` and `${VAR}`, and evaluates `ifeq`, `ifneq`, `ifdef` and
`ifndef` when every operand is known. A value behind `$(shell ...)`, a `$(call ...)` or `$(eval ...)` that may assign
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
it or held by a recursive variable it references, so `IGNORED := $(eval SDEI_SUPPORT := 1)` sets `SDEI_SUPPORT`. What
they set is applied when they surely run, and UNKNOWN when they may not (inside another function, under a condition it
cannot evaluate, in a recipe or a target-specific value, through a computed name it cannot expand). They run in the
order make runs them: left to right, a reference's arguments first, a recursive variable's value read when its
reference is reached (after what an earlier one set), and a variable referenced twice runs twice. A computed function
name, a variable whose text is not known, a variable that references itself or an expansion too large to follow
makes the line not knowable. When a line may set
a name the checker cannot know, every item and every variable set so far outside the command line is UNKNOWN, and
from then on so is a variable never set. Report mode exits 0; `--strict` exits 1 on
any OPEN or UNKNOWN item; usage errors, a missing tree or included makefile and an unreadable file exit 2. Its test is
`test/tfa_posture_check_test.sh` (a synthetic tree built at run time; no TF-A source is committed).

## 2. Result

Checker output on the tree above (`SUMMARY tfa-posture: 2 closed, 0 open, 0 unknown, 8 info`). Paths are in the
`imx-atf` tree at `af9eb2c`; lines are 1-based.

| Verdict | Item | Got | Closing value | Source (file:line) | Document |
| --- | --- | --- | --- | --- | --- |
| CLOSED | `DEBUG` | `0` | `0` | `make_helpers/defaults.mk:73` | [build.md](build.md) `bl31.bin` row ("release build") |
| INFO | `LOG_LEVEL` | `20` (NOTICE) | none given | `Makefile:143` (the `DEBUG=0` branch of `Makefile:136-144`; 40 when `DEBUG` is not 0) | none |
| INFO | `ENABLE_ASSERTIONS` | `0` | none given | `Makefile:54` (`:= ${DEBUG}`) | none |
| INFO | `CRASH_REPORTING` | `0` | none given | `bl31/bl31.mk:219` (`:= $(DEBUG)` under `ifndef`, lines 218-220) | none |
| CLOSED | `SDEI_SUPPORT` | `0` | `0` | `make_helpers/defaults.mk:236` | [attack-surface-survey.md](attack-surface-survey.md) section 4 |
| INFO | `ENABLE_RUNTIME_INSTRUMENTATION` | `0` | none given | `make_helpers/defaults.mk:101` | none |
| INFO | `ENABLE_PMF` | `0` | none given | `Makefile:55` (`:= ${ENABLE_RUNTIME_INSTRUMENTATION}`; the default at `defaults.mk:95` is overwritten) | none |
| INFO | `ENABLE_STACK_PROTECTOR` | `none` | none given | `lib/stack_protector/stack_protector.mk:11` (the `defaults.mk:104` value 0 becomes `none`, so the build passes `-fno-stack-protector`, lines 14-15) | none |
| INFO | `BRANCH_PROTECTION` | `0` | none given | `make_helpers/defaults.mk:49` (0 selects `BP_OPTION := none`, `Makefile:284-286`: no PAC, no BTI) | none |
| INFO | `SPD` | `opteed` | none given | command line (`services/spd/opteed/opteed.mk` is included, `Makefile:255`) | none |

- **OPEN:** none. **UNKNOWN:** none.
- **Closing values.** Only two documents give one: `DEBUG=0` (build.md and `scripts/secure-world-build.sh` line 468
  call BL31 a release build) and `SDEI_SUPPORT=0` (attack-surface-survey.md section 4: "Leave disabled"). The other
  rows are INFO: the value is reported and no policy is set here. The release build leaves stack protection and
  branch protection off; whether to turn them on is a build-flag change, outside this report.
- **Platform switches added:** none. `plat/imx/imx9/imx95/platform.mk` has one optional switch,
  `SYS_PWR_FULL_CTRL ?= 0` (line 60), which neither survey ties to a debug console, a SiP call or a test path. The
  M7, logical-machine and SiP handler sources are listed without a switch (`platform.mk:30-31`, `42-43`), so
  attack-surface-survey.md section 4's open line "whether the i.MX 95 build has a switch for this" is answered at
  the make level: there is none; leaving the M7 SiP calls out would need a source change.

## 3. Cross-check against make's database

`make -C <tree> PLAT=imx95 SPD=opteed BL32_BASE=0x8C000000 BL32_SIZE=0x02000000
CROSS_COMPILE=aarch64-none-linux-gnu- BUILD_BASE=<tmp> -p -n bl31`, with the pinned toolchain on `PATH` and a clean
environment, exited 0. The real `bl31` build was not run. For every item, make's database gives the same value and
the same origin as the checker:

| Item | make value | make origin |
| --- | --- | --- |
| `DEBUG` | `0` | `make_helpers/defaults.mk`, line 73 |
| `LOG_LEVEL` | `20` | `Makefile`, line 143 |
| `ENABLE_ASSERTIONS` | `0` | `Makefile`, line 54 |
| `CRASH_REPORTING` | `0` | `bl31/bl31.mk`, line 219 |
| `SDEI_SUPPORT` | `0` | `make_helpers/defaults.mk`, line 236 |
| `ENABLE_RUNTIME_INSTRUMENTATION` | `0` | `make_helpers/defaults.mk`, line 101 |
| `ENABLE_PMF` | `0` | `Makefile`, line 55 |
| `ENABLE_STACK_PROTECTOR` | `none` | `lib/stack_protector/stack_protector.mk`, line 11 |
| `BRANCH_PROTECTION` | `0` | `make_helpers/defaults.mk`, line 49 |
| `SPD` | `opteed` | command line |

Differences: none. The database also gives `ENABLE_PAUTH 0` and `ENABLE_BTI 0` (`arch_features.mk` lines 157 and
192) and `BP_OPTION none`, consistent with `BRANCH_PROTECTION 0`.

## 4. SDEI

SDEI is **not enabled** in the pinned i.MX 95 BL31 build: `SDEI_SUPPORT` is 0 (`make_helpers/defaults.mk:236`),
no file the build reads sets it, the command line does not set it, and make's database agrees (section 3). The
database's `BL31_SOURCES` names no SDEI source. This answers the SDEI part of the open line in
[attack-surface-survey.md](attack-surface-survey.md) section 6 ("whether SDEI is enabled") and the condition of
the TFV-11 row in section 5.1: the TFV-11 class is not built in. That page is not edited here.

## 5. Not confirmed

- The C side: this page reads makefiles only. What each value does in the C source (for example, which messages
  `LOG_LEVEL` 20 still prints on the console, or what the SiP handler compiles in) is not read.
- The skipped makefiles are not read by the checker; that they set no item rests on the section 3 cross-check at
  this commit. A later commit could move an item into one of them; the cross-check would then differ.
- The binary: no `bl31.bin` was built or inspected; the values are the build's inputs, not a measurement of the
  output.

## 6. Links that follow

Not linked from [architecture.md](architecture.md) or [build.md](build.md) here (#325, #309 and the #299 lane
change those files). The lines to add later:

- build.md, the TF-A build-arguments paragraph: "The posture these arguments resolve to (debug, log level,
  assertions, crash reporting, SDEI, instrumentation, stack and branch protection) is measured in
  [tfa-posture.md](tfa-posture.md)."
- architecture.md, next to BL31: "BL31's build posture: [tfa-posture.md](tfa-posture.md)."

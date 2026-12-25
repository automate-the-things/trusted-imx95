# System Manager debug monitor: the offline build check

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-23
> Conflicts with this document are defects. Fix them here first.

[`scripts/sm-monitor-check.py`](../../scripts/sm-monitor-check.py) reads the output of a System Manager (SM) build
and says whether it carries the debug monitor that `sm_monitor_mode` in
[`system-manager/sm.lock`](../../system-manager/sm.lock) names. It reads files only: it builds nothing, changes no
build setting and touches no board. Python 3, standard library only.

The lock pins mode 0, no debug monitor, for the product image.
Mode 2, NXP's default, is for development builds only, which are never signed with the production key.

Every `make system-manager` build runs it. `scripts/sm-build.sh` builds each of its two trees with `make V=1`, keeps the output as
`build-<n>.log` beside the tree, then runs
`scripts/sm-monitor-check.py --lock <lock> --tree <tree> --log <build-n.log>` and stops on any exit but 0, so a build
whose map, ELF, image or compiler command lines disagree with the lock's `sm_monitor_mode` fails. A passing build's
`sm-manifest.txt` carries `monitor_mode=<n>` and `monitor_check=PASS`.
[`test/sm_build_test.sh`](../../test/sm_build_test.sh) proves it on a fake build: a lock at mode 0 over a build
that links the monitor fails, a lock at mode 2 over a build without it fails, a build log without compiler command lines fails, and a lock at mode 2 over a build compiled at mode 1 fails.
[`test/integration/system_manager_config_test.sh`](../../test/integration/system_manager_config_test.sh) proves the
first of these cases and a passing build.

## 1. The checks

Each check prints `PASS`, `FAIL` or `INFO` lines, `<STATUS> <check>: <detail>`, and the run ends with
`SUMMARY sm-monitor: PASS` or `SUMMARY sm-monitor: FAIL`. Exit 0 is a pass, 1 is any `FAIL`, 2 is a usage or input
error (a missing or unreadable file, a map without its memory-map part or with no linked input section in it, an ELF
that is not ELF32 little-endian, is
truncated or has no `.symtab`). Long name lists stop at 20 names and then give a count.

| Check | Input | What it counts | Mode 0 | Mode 1 or 2 |
|---|---|---|---|---|
| `map-objects` | `m33_image.map` (GNU ld `-Map`) | Objects with a non-empty input section in a loaded output section, after "Linker script and memory map". `LOAD` lines, "Discarded input sections" and the `.debug*`, `.comment`, `.ARM.attributes`, `.stab` and `/DISCARD/` output sections do not count. Kinds: monitor `monitor.o`, `monitor_cmds.o`, `monitor_trdc.o`; gcov `gcov_dump.o`; test `test_*.o`, `wrap_*.o` | `FAIL` per kind found | `PASS` with the monitor objects; gcov and test objects `INFO` |
| `elf-symbols` | `m33_image.elf` `.symtab` | Defined symbols (not undefined, not section or file symbols) with prefix `MONITOR_` (monitor), `GCOV_` (gcov), `__wrap_` or `TEST_` (test) | `FAIL` per kind found | `PASS` with the monitor symbols; gcov and test `INFO` |
| `image-strings` | `m33_image.bin` | The monitor banner, the `M=2` key prompt, the command prompt `>$` and the monitor's dotted command names (`fuse.w`, `md.b`, `mm.w`, `cpu.w`, `trdc.raw` and the others in the command table), each counted only when NUL, whitespace or a file edge bounds it on both sides | `FAIL` when any is found | `PASS` with the strings found |
| `compile-lines` | the `make V=1` build log (`--log`) | Compiler command lines, those with `-c` and `-o <file>.o`: the defines `-DMONITOR` (monitor), `-DGCOV` (gcov), `-DTEST_MODE` and `-DRUN_TEST` (test), each also as two words (`-D MONITOR`), and the objects compiled, by the same names as `map-objects` | `FAIL` per kind found | `PASS` with `-DMONITOR` or the monitor objects; gcov and test `INFO` |
| `compile-mode` | the same lines | The last `-DMONITOR_MODE=<n>` (or `-D MONITOR_MODE=<n>`) on each line | `PASS` when every line has `-DMONITOR_MODE=0`, else `FAIL` with a count per value | `PASS` when every line has the lock's mode, else `FAIL`: this is what tells mode 1 from mode 2 |
| `mode-agreement` | the results above | Mode 0: `PASS` only when no input shows monitor or test code. Mode 1 or 2: `FAIL` when no input shows the monitor, `FAIL` when the inputs disagree (one shows it, another does not, both named), else `PASS` plus an `INFO` line that the product image takes `M=0` and a build with the monitor is a development build | as left | as left |

What a pass proves: the files given were linked, or were written, with (mode 1 or 2) or without (mode 0) the
monitor's objects, symbols and strings, and the inputs given agree with each other and with the lock.

What it does not prove:

- That the three files come from the same build, or from the image that was signed and shipped. The check
  compares them with each other, not with a boot container hash.
- Anything about code the SM's `MONITOR` define compiles into other objects. `MONITOR_MODE` and `MONITOR` also
  change code inside `sm.c` and other objects; with those objects linked in every mode, only the strings and
  `MONITOR_` symbols that code leaves behind are seen.
- Without `--log`, that a mode 1 build differs from a mode 2 build. Both link the same monitor objects; only the
  compile lines' `-DMONITOR_MODE` tells them apart.
- That the log is the build's whole log, or the log of the tree it is given with: a log with no compiler command
  line stops the check with exit 2 (at mode 0 it would otherwise read as clean), but a log cut short is read as far
  as it goes. A line with `-c` and `-o` as words (after any whitespace or at a line edge) that does not split into
  words (an unbalanced quote) also stops the
  check with exit 2, naming the log's line number, since it would otherwise escape both log checks.
- That a stripped ELF is clean: without `.symtab` the check stops with exit 2 rather than pass.
- That an empty input is clean: a zero-byte map, ELF or image, named or found under `--tree`, stops the check
  with exit 2 rather than pass.
- Keeping the evidence with the release is not done here.

## 2. Where the names come from

Read at imx-sm commit `eec232878ab7dd460f5a8f3767d39dc7e9412efa` (tag `lf-6.18.37-2.1.0`),
the commit `sm.lock` pins. Line ranges are at that commit; no source is copied here.

| What | File | Lines |
|---|---|---|
| `V=1` prints each command, so the log holds the compiler command lines | `Makefile` | 36-45 |
| `T` (tests): `RUN_TEST`, `TEST_MODE` | `Makefile` | 47-65 |
| `M` (monitor): default 1; non-zero defines `MONITOR` and sets `INC_LIBC`, `TEST_MODE`; every mode defines `MONITOR_MODE=<M>` | `Makefile` | 67-79 |
| `TEST_MODE=1` defines `TEST_MODE` | `Makefile` | 160-164 |
| The compile rule, `-c <source> -o <object>` | `Makefile` | 246-254 |
| `-DGCOV` when `GCOV` is not 0 | `sm/makefiles/gcc_cross.mak` | 139-141 |
| Output directory `build/<config>` | `Makefile` | 112-113 |
| gcov objects when `GCOV` is not 0 | `Makefile` | 143-148 |
| Monitor objects when `M` is not 0 | `Makefile` | 150-153 |
| Test objects when `T` is set | `Makefile` | 155-158 |
| Test wrappers when `TEST_MODE=1` | `Makefile` | 160-164 |
| `.elf` link and `.bin` by objcopy | `Makefile` | 260-264 |
| Image name `m33_image` | `sm/makefiles/gcc_cross.mak` | 34 |
| `-lgcov` when `GCOV` is not 0; `GCOV ?= 0` | `sm/makefiles/gcc_cross.mak` | 47-51; 90 |
| Map file `$(OUT)/m33_image.map` | `sm/makefiles/gcc_cross.mak` | 155 |
| `monitor.o`, `monitor_cmds.o`; `monitor_trdc.o` (hardware objects) | `sm/utilities/monitor/Makefile` | 41-46 |
| `gcov_dump.o` | `sm/utilities/gcov_dump/Makefile` | 41-42 |
| `test_*.o` | `sm/test/Makefile` | 46-50 |
| Wrapper directories (boot, device, lmm, board), all `wrap_*.o` | `sm/test/wrap/Makefile` | 40-50 |
| The `--wrap` list (hence `__wrap_` symbols) | `sm/test/wrap/lmm/Makefile` | 33-67 |
| `MONITOR_` functions | `sm/utilities/monitor/monitor.c`, `monitor_cmds.c`, `monitor_trdc.c` | whole files |
| `GCOV_` functions | `sm/utilities/gcov_dump/gcov_dump.c` | whole file |
| `TEST_Config` under `RUN_TEST` | `sm/boot/sm.c` | 87-231 (`main`) |
| Command table (`MONITOR_Dispatch`) | `sm/utilities/monitor/monitor_cmds.c` | 168-467; table 175-242 |
| Command prompt (`MONITOR_Cmd`) | `sm/utilities/monitor/monitor.c` | 103-183; prompt 117 |
| `M=2` key prompt; `M=1` monitor entry with its banner; `M=2` idle loop | `sm/boot/sm.c` | 116-118; 174-177; 180-216 |

## 3. The pinned build is `M=0`

`sm.lock` pins `sm_monitor_mode=0`: the product image carries no debug monitor.
meta-imx's recipe defaults to `M=2`; the image's distro conf sets
`SYSTEM_MANAGER_MONITOR_MODE` to the lock's value, and `scripts/sm-recipe-pins-check.py` fails when the two differ
([recipe-pins.md](recipe-pins.md)). At mode 0 the check passes only when no map object, ELF symbol, image string or
compile line shows monitor, gcov or test code, and every compile line has `-DMONITOR_MODE=0`. A mode 2 build is a
development build, never signed with the production key; run against it, the check at `--mode 0` fails, which is
what a product build with the monitor left in would show.

## 4. How to run it

`scripts/sm-build.sh` runs it on both trees at the lock's mode. To run it again by hand, or at another mode, on the
trees `scripts/sm-build.sh` leaves under `SM_OUT` (or `out/system-manager/` from `make system-manager`):

```sh
SM_OUT=<dir> bash scripts/sm-build.sh system-manager/sm.lock
python3 scripts/sm-monitor-check.py --tree <dir>/tree-1 --log <dir>/build-1.log   # mode and config from sm.lock
python3 scripts/sm-monitor-check.py --tree <dir>/tree-1 --mode 2   # ask whether it is a mode 2 build
```

`--tree DIR` reads `DIR/build/<config>/m33_image.{map,elf,bin}`, with `<config>` from the lock's `sm_config` or
`--config`; a missing file gives an `INFO` line, none of the three and no `--log` gives exit 2.
`--map`, `--elf` and `--bin` name the files one by one instead (any subset, not with `--tree`). `--log FILE` names the `make V=1` build log, with
`--tree` or with the others; without it the compile-line checks are skipped and an `INFO` line says so. `--lock` names
another lock; `--mode {0,1,2}`
overrides its `sm_monitor_mode`. `--help` lists the options.

[`test/sm_monitor_check_test.sh`](../../test/sm_monitor_check_test.sh) builds every map, ELF and image at run time
and covers: mode 2 with the monitor in all three inputs; a clean mode 0 build; mode 0 with a monitor object only,
a monitor symbol only, a command string only and test objects only; the 20-name cap; mode 2 with no monitor; map and
ELF disagreeing; objects that are only discarded, only `LOAD` lines or only in debug sections; the mode from a mode 0
and a mode 2 lock; `--tree`; and exit 2 for a missing build directory, a truncated ELF, an ELF64 file, a missing file,
a file that is not a map, a map cut off after its memory-map header (which at mode 0 would otherwise read as clean), a
zero-byte image given with `--bin` or found under `--tree`, an empty tree, `--tree` with `--elf`, no input, an unknown
option and mode 3.
For `--log` it covers: a clean mode 0 log; mode 0 with a `-DMONITOR` define and with the monitor object compiled;
compile lines at mixed modes; `--mode 1` over mode 2 lines; `--tree` with `--log`; the `INFO` line without
`--log`; the separate-word defines `-D MONITOR`, `-D MONITOR_MODE=2` and `-D MONITOR_MODE=0` read as the joined ones;
and exit 2 for a log with no compiler command line, a compile line with an unbalanced quote and a missing log.

## 5. Result on the pinned build

`make system-manager` with the four patches, on both trees, at `M=0`: `--mode 0` exits 0, with a PASS for each check.

| Check | Read |
|-------|------|
| map-objects | 1015 linked input sections |
| elf-symbols | 3135 defined symbols |
| image-strings | 144664 bytes |
| compile-lines | 114 compiler command lines |
| mode-agreement, compile-mode | agree with mode 0 |

`--mode 2` on the same tree and build log exits 1, with `FAIL mode-agreement: mode 2 but no input shows the monitor`
and a `FAIL compile-mode`. This is build output only; it was not run on a board.

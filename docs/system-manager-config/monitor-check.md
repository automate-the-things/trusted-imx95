# System Manager debug monitor: the offline build check

Row: `system-manager-config` ([SPEC.md](../SPEC.md)). Issue #353.

[`scripts/sm-monitor-check.py`](../../scripts/sm-monitor-check.py) reads the output of a System Manager (SM) build
and says whether it carries the debug monitor that `sm_monitor_mode` in
[`system-manager/sm.lock`](../../system-manager/sm.lock) names. It reads files only: it builds nothing, changes no
build setting and touches no board. Python 3, standard library only.

Every build runs it. After each of its two trees builds, `scripts/sm-build.sh` runs
`scripts/sm-monitor-check.py --lock <lock> --tree <tree>` and stops on any exit but 0, so a build whose map, ELF or
image disagrees with the lock's `sm_monitor_mode` fails. A passing build's `sm-manifest.txt` carries
`monitor_mode=<n>` and `monitor_check=PASS`. [`test/sm_build_test.sh`](../../test/sm_build_test.sh) and
[`test/integration/system_manager_config_test.sh`](../../test/integration/system_manager_config_test.sh) prove it on
a fake build: a lock at mode 0 over a build that links the monitor fails, and so does a lock at mode 2 over a build
without it.

## 1. The checks

Each check prints `PASS`, `FAIL` or `INFO` lines, `<STATUS> <check>: <detail>`, and the run ends with
`SUMMARY sm-monitor: PASS` or `SUMMARY sm-monitor: FAIL`. Exit 0 is a pass, 1 is any `FAIL`, 2 is a usage or input
error (a missing or unreadable file, a map without its memory-map part or with no linked input section in it, an ELF that is not ELF32 little-endian, is
truncated or has no `.symtab`). Long name lists stop at 20 names and then give a count.

| Check | Input | What it counts | Mode 0 | Mode 1 or 2 |
|---|---|---|---|---|
| `map-objects` | `m33_image.map` (GNU ld `-Map`) | Objects with a non-empty input section in a loaded output section, after "Linker script and memory map". `LOAD` lines, "Discarded input sections" and the `.debug*`, `.comment`, `.ARM.attributes`, `.stab` and `/DISCARD/` output sections do not count. Kinds: monitor `monitor.o`, `monitor_cmds.o`, `monitor_trdc.o`; gcov `gcov_dump.o`; test `test_*.o`, `wrap_*.o` | `FAIL` per kind found | `PASS` with the monitor objects; gcov and test objects `INFO` |
| `elf-symbols` | `m33_image.elf` `.symtab` | Defined symbols (not undefined, not section or file symbols) with prefix `MONITOR_` (monitor), `GCOV_` (gcov), `__wrap_` or `TEST_` (test) | `FAIL` per kind found | `PASS` with the monitor symbols; gcov and test `INFO` |
| `image-strings` | `m33_image.bin` | The monitor banner, the `M=2` key prompt, the command prompt `>$` and the monitor's dotted command names (`fuse.w`, `md.b`, `mm.w`, `cpu.w`, `trdc.raw` and the others in the command table), each counted only when NUL, whitespace or a file edge bounds it on both sides | `FAIL` when any is found | `PASS` with the strings found |
| `mode-agreement` | the results above | Mode 0: `PASS` only when no input shows monitor or test code. Mode 1 or 2: `FAIL` when no input shows the monitor, `FAIL` when the inputs disagree (one shows it, another does not, both named), else `PASS` plus an `INFO` line that whether production takes `M=0` is open ([architecture.md](architecture.md), owner question 260) | as left | as left |

What a pass proves: the files given were linked, or were written, with (mode 1 or 2) or without (mode 0) the
monitor's objects, symbols and strings, and the inputs given agree with each other and with the lock.

What it does not prove:

- That the three files come from the same build, or from the image that was signed and shipped. The check
  compares them with each other, not with a boot container hash.
- Anything about code the SM's `MONITOR` define compiles into other objects. `MONITOR_MODE` and `MONITOR` also
  change code inside `sm.c` and other objects; with those objects linked in every mode, only the strings and
  `MONITOR_` symbols that code leaves behind are seen.
- That a mode 1 build differs from a mode 2 build. Both link the same monitor objects; the check cannot tell
  them apart, and reports the mode the lock or `--mode` names.
- That a stripped ELF is clean: without `.symtab` the check stops with exit 2 rather than pass.
- That an empty input is clean: a zero-byte map, ELF or image, named or found under `--tree`, stops the check
  with exit 2 rather than pass.
- The compile-line check is **not done**. `scripts/sm-build.sh` does not pass `V=1`,
  so the build log has no compiler command lines to read. Items 3, 4 and 5 of that section are the three input
  checks here.
- Section 4.2 item 6 (keeping the evidence with the release) is not done here.

## 2. Where the names come from

Read at imx-sm commit `eec232878ab7dd460f5a8f3767d39dc7e9412efa` (tag `lf-6.18.37-2.1.0`, committed 2026-09-03),
the commit `sm.lock` pins. Line ranges are at that commit; no source is copied here.

| What | File | Lines |
|---|---|---|
| `T` (tests): `RUN_TEST`, `TEST_MODE` | `Makefile` | 47-65 |
| `M` (monitor): default 1; non-zero defines `MONITOR` and sets `INC_LIBC`, `TEST_MODE` | `Makefile` | 67-79 |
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
| `test_*.o` | `sm/test/Makefile` | 50 |
| Wrapper directories (boot, device, lmm, board), all `wrap_*.o` | `sm/test/wrap/Makefile` | 40-50 |
| The `--wrap` list (hence `__wrap_` symbols) | `sm/test/wrap/lmm/Makefile` | 33-67 |
| `MONITOR_` functions | `sm/utilities/monitor/monitor.c`, `monitor_cmds.c`, `monitor_trdc.c` | whole files |
| `GCOV_` functions | `sm/utilities/gcov_dump/gcov_dump.c` | whole file |
| `TEST_Config` under `RUN_TEST` | `sm/boot/sm.c` | 87-231 (`main`) |
| Command table (`MONITOR_Dispatch`) | `sm/utilities/monitor/monitor_cmds.c` | 168-467; table 175-242 |
| Command prompt (`MONITOR_Cmd`) | `sm/utilities/monitor/monitor.c` | 103-183; prompt 117 |
| `M=2` key prompt; `M=1` monitor entry with its banner; `M=2` idle loop | `sm/boot/sm.c` | 116-118; 174-177; 180-216 |

## 3. The pinned build is `M=2`: it reports and passes

`sm.lock` pins `sm_monitor_mode=2`, as NXP's BSP recipe passes it. With the lock's mode the check finds the
monitor, so it passes and prints the `INFO` line. That pass records what the build is, not that it is fit for
production. The monitor mode of the product image (`M=0` or not) is open, owner question 260, and how the build
proves the monitor is gone is open, owner question 261 ([owner-questions.md](../owner-questions.md)); this check is a tool for answering the second,
not the answer. With `--mode 0` the same build fails,
which is what a release build with the monitor left in would show.

## 4. How to run it

`scripts/sm-build.sh` runs it on both trees at the lock's mode. To run it again by hand, or at another mode, on the
trees `scripts/sm-build.sh` leaves under `SM_OUT` (or `out/system-manager/` from `make system-manager`):

```sh
SM_OUT=<dir> bash scripts/sm-build.sh system-manager/sm.lock
python3 scripts/sm-monitor-check.py --tree <dir>/tree-1             # mode and config from sm.lock
python3 scripts/sm-monitor-check.py --tree <dir>/tree-1 --mode 0    # ask whether it is a mode 0 build
```

`--tree DIR` reads `DIR/build/<config>/m33_image.{map,elf,bin}`, with `<config>` from the lock's `sm_config` or
`--config`; a missing file gives an `INFO` line, none of the three gives exit 2. `--map`, `--elf` and `--bin` name
the files one by one instead (any subset, not with `--tree`). `--lock` names another lock; `--mode {0,1,2}`
overrides its `sm_monitor_mode`. `--help` lists the options.

[`test/sm_monitor_check_test.sh`](../../test/sm_monitor_check_test.sh) builds every map, ELF and image at run time
and covers: mode 2 with the monitor in all three inputs; a clean mode 0 build; mode 0 with a monitor object only,
a monitor symbol only, a command string only and test objects only; the 20-name cap; mode 2 with no monitor; map and
ELF disagreeing; objects that are only discarded, only `LOAD` lines or only in debug sections; the mode from a mode 0
and a mode 2 lock; `--tree`; and exit 2 for a missing build directory, a truncated ELF, an ELF64 file, a missing file,
a file that is not a map, a map cut off after its memory-map header (which at mode 0 would otherwise read as clean), a zero-byte image given with `--bin` or found under `--tree`, an empty tree, `--tree` with `--elf`, no input, an unknown option and mode 3.

## 5. The real read

On 2026-12-01 `scripts/sm-build.sh` built the pinned SM twice (`M=2`, patches 0001 to 0003 applied), byte-identical,
`m33_image.bin` SHA-256 `351f439ba401e6290212656c87850032cfa1fd0fec6182124e12c8d8f6776c5c`. The check on build 1:

| Run | Result |
|---|---|
| `--tree <dir>/tree-1` (mode 2 from the lock) | exit 0, `SUMMARY sm-monitor: PASS`. Map: the three monitor objects, 31 `wrap_*.o` test objects, no `gcov_dump.o`. ELF: 28 `MONITOR_` symbols, 84 `__wrap_` symbols, no `GCOV_` or `TEST_` symbol. Image: all 37 monitor strings. The inputs agree; `INFO` line printed |
| `--tree <dir>/tree-1 --mode 0` | exit 1, `SUMMARY sm-monitor: FAIL`: `FAIL` lines for the monitor and test objects, the monitor and test symbols and the monitor strings, then `FAIL mode-agreement: mode 0 but map-objects, elf-symbols, image-strings show monitor or test code` |

So the pinned build carries the monitor and the test wrappers, as `M=2` makes it, and the map,
ELF and image agree. The image is a build output only: not signed, not flashed. Patch 0004 has landed since this
read, and CI's `system-manager-build` job builds with all four patches.

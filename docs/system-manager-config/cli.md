# System Manager commands: make targets and scripts

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

This page lists every command that builds or checks NXP's System Manager (SM) configuration, and the commands that
record the board's two serial consoles and judge the record: arguments, flags, environment variables, defaults, output and exit codes. What the build does step by step, and why, is in
[build.md](build.md). Run every command from the repository root. No command here writes to a board or signs an image.

| Command | Purpose | Network |
|---|---|---|
| [`make system-manager`](#make-system-manager) | Build the image twice and run every gate | yes |
| [`make sm-toolchain-check`](#make-sm-toolchain-check) | The same build in the devcontainer image, plus toolchain checks | yes |
| [`make integration-test-system-manager-config`](#make-integration-test-system-manager-config) | Test the row end to end on a fake source tree | no |
| [`make sm-console-capture`](#make-sm-console-capture) | Record the board's two serial consoles; receives only | no |
| [`make sm-console-check`](#make-sm-console-check) | Judge such a record for board step B1, B2, B4 or B6 | no |
| [`scripts/sm-build.sh`](#scriptssm-buildsh) | The script behind `make system-manager` | yes, except `--check` |
| [`scripts/sm-toolchain-check.sh`](#scriptssm-toolchain-checksh) | The script behind `make sm-toolchain-check` | yes |
| [`scripts/sm-grants-check.sh`](#scriptssm-grants-checksh) | Compare an agent's grants with its allowlist; check the secure window | no |
| [`scripts/sm-pd-map-check.sh`](#scriptssm-pd-map-checksh) | Check the power-domain map | no |
| [`scripts/sm-fault-posture-check.py`](#scriptssm-fault-posture-checkpy) | Report which fault reactions are closed | no |
| [`scripts/sm-perf-check.sh`](#scriptssm-perf-checksh) | Check the M7's `PERF_M7` permission | no |
| [`scripts/sm-perf-placement-check.sh`](#scriptssm-perf-placement-checksh) | Test where a `PERF_M7` line takes effect | no |
| [`scripts/sm-scmi-check.sh`](#scriptssm-scmi-checksh) | Compare the M7's SCMI permissions with the manifest | no |
| [`scripts/sm-monitor-check.py`](#scriptssm-monitor-checkpy) | Prove which monitor mode a build carries | no |
| [`scripts/sm-recipe-pins-check.py`](#scriptssm-recipe-pins-checkpy) | Compare the image recipe with the lock | no |
| [`scripts/sm-console-capture.sh`](#scriptssm-console-capturesh) | The script behind `make sm-console-capture` | no |
| [`scripts/sm-console-check.py`](#scriptssm-console-checkpy) | The script behind `make sm-console-check` | no |

`make` exits 2 when a recipe fails, whatever code the script returned. The codes below are the scripts' own.

## Make targets

### `make system-manager`

Runs `scripts/sm-build.sh system-manager/sm.lock`. It takes the variables of that script. It needs an x86_64 Linux
host with a glibc loader. To run it in the devcontainer image, which has all the tools:

```sh
make docker-run CMD='make system-manager'
```

### `make sm-toolchain-check`

Runs `scripts/sm-toolchain-check.sh` in the devcontainer image through `make docker-run`. It needs Docker.

### `make integration-test-system-manager-config`

Runs `test/integration/system_manager_config_test.sh`, offline. It takes no variables of its own.

### `make sm-console-capture`

Runs `scripts/sm-console-capture.sh`. It takes the variables of that script, and stops with a usage line when a
required one is not set. It is an operator command: CI does not run it.

### `make sm-console-check`

Runs `scripts/sm-console-check.py` on the host; it opens no device.

| Variable | Default | Argument |
|---|---|---|
| `SM_CONSOLE_STEP` | none, required | `--step` |
| `SM_CONSOLE_CAPTURE` | none, required | `--capture` |
| `SM_CONSOLE_IMAGE_OUT` | not passed on | `--image-out` |
| `SM_CONSOLE_PROOF` | not passed on | `--proof` |
| `SM_CONSOLE_TRANSCRIPT` | not passed on | `--transcript` |
| `SM_CONSOLE_CONFIG` | not passed on | `--config` |

A value given after `make`, on its command line, must not hold a dollar sign: it is refused, because Make would expand
it. Set it in the environment instead. The same holds for every variable of `make sm-console-capture`.

`make` exits 2 for every verdict but `PASS`, and for a usage error. The `SUMMARY` line tells them apart.

## The build

### `scripts/sm-build.sh`

```sh
scripts/sm-build.sh [--check] [<lock>]
```

| Argument | Type | Default | Meaning |
|---|---|---|---|
| `--check` | flag, must come first | off | Check the lock, then stop. Does not check the patches. Downloads nothing |
| `<lock>` | path | `system-manager/sm.lock` | The pins. The patches and grant lists are read from the lock's directory |

| Variable | Default | Meaning |
|---|---|---|
| `SM_OUT` | `out/system-manager` in the repository | Output directory |
| `SM_JOBS` | `nproc` | Parallel `make` jobs |
| `SM_SECURE_LOCK` | `secure-world/bsp.lock` | File that holds `SM_SECURE_BASE` and `SM_SECURE_END`, the A55 secure window, in `0x` hexadecimal with the base below the end |

The lock holds each of these keys exactly once: `sm_repo`, `sm_tag`, `sm_commit`, `sm_config`, `sm_config_file`,
`sm_config_sha256`, `sm_patch_sha256`, `sm_patched_config_sha256`, `sm_monitor_mode` (0, 1 or 2), `toolchain_version`,
`toolchain_url` and `toolchain_sha256`. An unknown, missing or repeated key stops the script.

Files written to `SM_OUT`:

| Name | Content |
|---|---|
| `m33_image.bin` | The image of the first build |
| `SHA256SUMS` | Its SHA-256 |
| `sm-manifest.txt` | Every pin, the digests of both builds and the results of the checks |
| `build-1.log`, `build-2.log` | The compiler logs |
| `tree-1/`, `tree-2/` | The two build trees |
| `pd-map/` | The power-domain map and the two grant lists it is checked against |
| `cache/`, `toolchain/`, `shim/` | Downloads, the extracted toolchain and the fixed `date` command |

Exit codes: 0 when both builds pass every gate and are byte-identical; 1 when a check fails. When the toolchain
download, the source fetch into the cache or the extraction fails, the script exits with that tool's code. A failed
clone, checkout or patch inside a build exits 1.

```sh
scripts/sm-build.sh --check                       # offline: is the lock well-formed?
SM_OUT=/tmp/sm SM_JOBS=4 scripts/sm-build.sh      # build into another directory with four jobs
```

### `scripts/sm-toolchain-check.sh`

Takes no arguments. It runs `make system-manager`, starts the pinned compiler, checks that the image, the manifest and
an ARM ELF exist, and runs `scripts/sm-perf-placement-check.sh` on `tree-1`.

| Variable | Default | Meaning |
|---|---|---|
| `SM_OUT` | `out/system-manager` | Output directory, passed on to the build |

Exit codes: 0 pass; 1 when a check fails; `make`'s code when the build fails.

## Checks of the configuration file

`<patched cfg>` is NXP's board file with this repository's patches applied. After a build it is
`out/system-manager/tree-1/configs/other/mx95frdm-pro.cfg`. The examples use `cfg` for that path.

### `scripts/sm-grants-check.sh`

```sh
scripts/sm-grants-check.sh [--ap-s | --ap-ns] <patched cfg> <allowlist>
scripts/sm-grants-check.sh [--ap-s | --ap-ns] --print <cfg>
scripts/sm-grants-check.sh --secure-window <cfg> <base> <end>
```

| Flag | Meaning |
|---|---|
| none | Compare the M7's grants with the allowlist, line for line |
| `--ap-s`, must come first | Use the secure A55 agent's section instead of the M7's |
| `--ap-ns`, must come first | Use the non-secure A55 agent's section instead of the M7's |
| `--print` | Print the grants in the form of the allowlist, and compare nothing |
| `--secure-window` | Fail on any DDR grant, other than the `AP-S` agent's, that overlaps `<base>` to `<end>`. The end is inclusive. Each is hexadecimal with `0x` or decimal, with an optional `K`, `M` or `G` |

A grant the list lacks prints `UNLISTED`; a listed line the file lacks prints `STALE`. With `--ap-s` or
`--ap-ns`, a line of the AP LM that gives the A55 a right over the M7 prints `REFUSED`, listed or not; the rules are in
[build.md](build.md), section 7a. `--print` refuses nothing.

Exit codes: 0 pass; 1 for a difference, a refused line, an overlap, a file with no such grants, a DDR line whose range it cannot
read, an unreadable file or wrong usage.

```sh
scripts/sm-grants-check.sh "$cfg" system-manager/m7-grants.txt
scripts/sm-grants-check.sh --ap-s "$cfg" system-manager/ap-s-grants.txt
scripts/sm-grants-check.sh --ap-ns "$cfg" system-manager/ap-ns-grants.txt
scripts/sm-grants-check.sh --secure-window "$cfg" 0x8A000000 0x8DFFFFFF
```

### `scripts/sm-pd-map-check.sh`

```sh
scripts/sm-pd-map-check.sh <map> <patched cfg>
scripts/sm-pd-map-check.sh --print <map>
```

The first form checks the map, `system-manager/power-domains.txt`, against the configuration and against every
`*-grants.txt` file beside the map; at least one must exist. `--print` prints the map as a table. The rules are in
[power-domain-map.md](power-domain-map.md). Run it on the copy a build leaves in `out/system-manager/pd-map/`: beside
`system-manager/ap-ns-grants.txt` it fails, because that list does not name every power domain of `AP-NS`.

Exit codes: 0 pass; 1 for a failed rule, an unreadable file or wrong usage.

```sh
scripts/sm-pd-map-check.sh out/system-manager/pd-map/power-domains.txt "$cfg"
```

### `scripts/sm-fault-posture-check.py`

```sh
scripts/sm-fault-posture-check.py [--lock FILE] [--strict] CONFIG
```

| Flag | Default | Meaning |
|---|---|---|
| `CONFIG` | required | The configuration file to read |
| `--lock FILE` | `system-manager/sm.lock` | Lock whose commit and configuration name label the report. It changes no result. A missing default lock is not an error; a missing `--lock` file is |
| `--strict` | off | Fail when an item is OPEN or UNKNOWN |

The output has a title line, one line for each item and a `SUMMARY` line. The items are in
[fault-posture.md](fault-posture.md).

Exit codes: 0 without `--strict`, whatever the items say, or with `--strict` when every item is closed; 1 with
`--strict` when an item is OPEN or UNKNOWN; 2 for wrong usage, an unreadable file, a missing include, a file or include that is not a regular file, a
macro it cannot follow or a file with no `LM` line.

```sh
scripts/sm-fault-posture-check.py --strict "$cfg"
```

## Checks of the build output

`tree` is a built source tree, for example `out/system-manager/tree-1`.

### `scripts/sm-perf-check.sh`

```sh
scripts/sm-perf-check.sh [--want <permission>] <config_scmi.h>
```

| Flag | Default | Meaning |
|---|---|---|
| `--want <permission>` | `ALL` | The permission the M7 must hold on `PERF_M7`, in capital letters, as in `SM_SCMI_PERM_<permission>` |

It also fails when another agent holds `PERF_M7`. Exit codes: 0 pass; 1 for any other result, including wrong usage.

```sh
scripts/sm-perf-check.sh "$tree/configs/mx95frdm-pro/config_scmi.h"
```

### `scripts/sm-perf-placement-check.sh`

```sh
scripts/sm-perf-placement-check.sh <built tree>
```

It works in a scratch copy beside the tree and removes the copy. The tree itself does not change.

| Variable | Default | Meaning |
|---|---|---|
| `SM_LOCK` | `system-manager/sm.lock` | Lock that names the configuration |

Exit codes: 0 pass; 1 for a failed check or wrong usage.

### `scripts/sm-scmi-check.sh`

```sh
scripts/sm-scmi-check.sh <imx-sm tree> <config> <manifest>
scripts/sm-scmi-check.sh --print <imx-sm tree> <config>
scripts/sm-scmi-check.sh --sources <imx-sm tree> <config>
```

The first form compares the M7's generated permissions with the manifest. `--print` writes the manifest. `--sources`
names the definition behind each number. The tree must hold the generated `configs/<config>/config_scmi.h`.

Exit codes: 0 pass; 1 for a difference, an unreadable file or wrong usage.

```sh
scripts/sm-scmi-check.sh "$tree" mx95frdm-pro system-manager/m7-scmi.txt
```

### `scripts/sm-monitor-check.py`

```sh
scripts/sm-monitor-check.py [--tree DIR | [--map FILE] [--elf FILE] [--bin FILE]] [--log FILE]
                            [--config NAME] [--mode 0|1|2] [--lock FILE]
```

| Flag | Default | Meaning |
|---|---|---|
| `--tree DIR` | none | A built tree. Reads its map, ELF and image. Not allowed with `--map`, `--elf` or `--bin` |
| `--map FILE` | none | The linker map, `m33_image.map` |
| `--elf FILE` | none | The linked image, `m33_image.elf` |
| `--bin FILE` | none | The raw image, `m33_image.bin` |
| `--log FILE` | none | The log of a build run with `V=1` |
| `--config NAME` | `sm_config` of the lock | The board configuration |
| `--mode 0\|1\|2` | `sm_monitor_mode` of the lock | The monitor mode the build must carry |
| `--lock FILE` | `system-manager/sm.lock` | Where the two defaults above come from |

Give at least one input. What each input proves is in [monitor-check.md](monitor-check.md).

A file missing from the `--tree` build and a missing `--log` are reported, and their checks are skipped. A `--map`,
`--elf` or `--bin` that is not given is skipped without a line.

Exit codes: 0 pass; 1 when a check fails; 2 for wrong usage or an unreadable input.

```sh
scripts/sm-monitor-check.py --tree out/system-manager/tree-1 --log out/system-manager/build-1.log
```

## Check of the image recipe

### `scripts/sm-recipe-pins-check.py`

```sh
scripts/sm-recipe-pins-check.py --tree-only [--root DIR] [--strict-delta] [--strict]
scripts/sm-recipe-pins-check.py --meta-imx DIR [--meta-freescale DIR] [--root DIR] [--strict-delta] [--strict]
```

| Flag | Default | Meaning |
|---|---|---|
| `--tree-only` | off | Check only this repository. Give this or `--meta-imx`, not both |
| `--meta-imx DIR` | none | A meta-imx checkout at the pinned commit |
| `--meta-freescale DIR` | none | A meta-freescale checkout at the pinned commit. Needs `--meta-imx` |
| `--root DIR` | this repository | The repository to check |
| `--strict-delta` | off | Fail, not only report, when the image lacks one of the patches in `system-manager/patches/` |
| `--strict` | off | Fail when a result is UNKNOWN |

The rules are in [recipe-pins.md](recipe-pins.md).

Exit codes: 0 pass, or UNKNOWN without `--strict`; 1 for FAIL, or UNKNOWN with `--strict`; 2 for wrong usage or a file
the check cannot parse.

```sh
scripts/sm-recipe-pins-check.py --tree-only --strict-delta
```

## Record of the serial consoles

### `scripts/sm-console-capture.sh`

Takes no arguments. It records what the board prints on the System Manager's and the Cortex-A55's serial consoles, both
over the same time. Run it on the host the two serial devices are attached to. It only receives: it turns the host's
echo and flow control off before it reads, and sends no byte to a console. This capture has not been run on the board.

| Variable | Default | Meaning |
|---|---|---|
| `SM_CONSOLE_DEV` | none, required | The serial device of the System Manager console: a character device under `/dev/`, named with letters, digits and `._/:-`, without a `..` part |
| `SM_AP_CONSOLE_DEV` | none, required | The serial device of the Cortex-A55 console, in the same form. It must be another device |
| `SM_CONSOLE_BAUD` | `115200` | Line rate of the System Manager console, a decimal number |
| `SM_AP_CONSOLE_BAUD` | `115200` | Line rate of the Cortex-A55 console, a decimal number |
| `SM_CONSOLE_SECONDS` | none, required | How long to record: a whole number from 1 to 3600 |
| `SM_CONSOLE_STEP` | none, required | The label of the run: `b1`, `b2`, `b4-wdog`, `b4-lockup` or `b6` |
| `SM_CONSOLE_ROUTE` | none, required | How you load the container: `ram` (serial download) or `media` (removable microSD). It is your statement; the script cannot see it |
| `SM_CONSOLE_CAPTURE` | none, required | Output directory: new, or existing and empty, and outside this repository |

Files written to `SM_CONSOLE_CAPTURE`:

| Name | Content |
|---|---|
| `sm-console.log`, `ap-console.log` | The bytes received from each console, unchanged |
| `capture.txt` | `step=`, `route=`, `sm=`, `ap=`, `sm_baud=`, `ap_baud=`, `seconds=`, `start=`, `sm_status=`, `ap_status=` and `end=`. The times are in UTC. `end=` is the last line: a capture that was cut short has none |

| Status | Meaning |
|---|---|
| `ok` | The console was read until the time was over. An empty log can be `ok` |
| `stty-failed` | The line settings could not be set or read back. The console was not read |
| `echo-on` | The settings read back did not show echo and flow control off. The console was not read |
| `reader-ended` | The reader stopped before the time was over |

Exit codes: 0 when both consoles are `ok`; 1 when a console has another status or the capture was cut short; 2 when an
input is refused, before anything is written or a device is opened.

```sh
SM_CONSOLE_DEV=/dev/ttyUSB0 SM_AP_CONSOLE_DEV=/dev/ttyUSB1 SM_CONSOLE_SECONDS=120 \
  SM_CONSOLE_STEP=b1 SM_CONSOLE_ROUTE=ram SM_CONSOLE_CAPTURE=/tmp/sm-b1 make sm-console-capture
```

### `scripts/sm-console-check.py`

```sh
python3 -I scripts/sm-console-check.py --step <step> --capture <dir> [--image-out <dir>] [--proof <dir>] \
  [--transcript <file>] [--config <file>]
```

Judges one capture directory of `scripts/sm-console-capture.sh`. It reads files on the host, opens no device, sends no
byte to a console, reads no fuse and writes no file. It has judged no capture of a board. [board-steps.md](board-steps.md) says how a step is run.

| Argument | Default | Meaning |
|---|---|---|
| `--step` | none, required | `b1`, `b2`, `b4-wdog`, `b4-lockup` or `b6` |
| `--capture` | none, required | The capture directory, with `fuses-before.txt` and `fuses-after.txt` added |
| `--image-out` | none | The image build's output directory. Step `b1` needs it; the other steps do not read it |
| `--proof` | none | A capture directory of step `b2`. Step `b6` needs it; the other steps do not read it |
| `--transcript` | none | The log of the terminal program in which a person typed the monitor commands. Step `b2` needs it; the other steps do not read it |
| `--config` | none | The patched board file of a `make system-manager` build. Step `b2` needs it in the `tree-<n>` directory of the build, with the `pd-map/` directory beside that tree; the other steps do not read it |

It prints one line per check, `PASS`, `FAIL` or `UNKNOWN`, the check's name and a detail. `PASS` needs evidence that is
in the record; a check that could not be made is `UNKNOWN`. A log is clean when it holds only tab, line feed, carriage
return, escape and the bytes 0x20 to 0x7e.

| Check | Step | `PASS` | `FAIL` |
|---|---|---|---|
| `capture` | all | `capture.txt` is complete, both statuses are `ok` and the step is the one asked for (`b6` also takes a `b1` capture). Otherwise every line is `UNKNOWN` | never |
| `fuses-unchanged` | all | The two fuse readings are there, not empty and byte-identical | They differ |
| `b1-system-manager` | `b1` | The last boot holds a well-formed `SYS Boot reason:` line of the kernel | never |
| `b1-secure-world` | `b1` | `scripts/secure-world-bootlog-check.py` prints `PASS` for `bl31-version`, `optee-version` and `optee-driver` on the last boot, and the log is clean. The detail names the checks that script skipped | It prints a `FAIL` line |
| `b1-linux` | `b1` | `scripts/platform-image-bootlog-check.py` passes on the last boot for the capture's route, and the log is clean | It fails |
| `b1-ele-error`, `b1-v2x-error` | `b1` | No line names the component with an error word, and the log is clean | Such a line is in the last boot, or in a log with one boot or none |
| `b2-monitor` | `b2` | The System Manager log of the capture holds a monitor string | never |
| `b2-reference` | `b2` | `scripts/sm-fault-posture-check.py --strict` with `system-manager/sm.lock`, and `scripts/sm-pd-map-check.sh` with the map copy in `pd-map/` of the build that holds `--config`, both exit 0 on `--config`. Otherwise the three lines after `b2-commands` are `UNKNOWN` | never |
| `b2-commands` | `b2` | Every command line of the transcript is, byte for byte, a command of `system-manager/monitor-readonly-commands.txt`, the lines before the first prompt are lines the monitor prints there, every line after a command line has the form of an answer line of `lm info`, with rising numbers, and the transcript is clean and holds no escape | A command that is never listed is typed: one that ends in `.w`, or `clock.reset`, `ctrl.action`, `ctrl.notify`, `md.b`, `mm.b`, `fuse.r` or `sfuse.r`. Upper and lower case count as the same, and so does a longer word that begins with such a name, because the monitor runs both |
| `b2-lm-list` | `b2` | Every answer of `lm info` parses in full and holds the LMs of `--config`, by number and name | An answer that parses holds another LM name, or an LM too many, whatever the other answers are |
| `b2-fault-reactions` | `b2` | never: no listed command prints the fault reactions | never |
| `b2-pd-owners` | `b2` | never: no listed command prints the power-domain owners | never |
| `b4-system-reset` | `b4-wdog`, `b4-lockup` | The log holds two boots or more, and the second gives the expected reset reason | The second gives another reason |
| `b6-no-monitor` | `b6` | No monitor string on the System Manager console, its log is clean, the Cortex-A55 log holds a boot, and the proof shows a monitor string on the same device and rate. The device is named under `/dev/serial/by-id/` or `/dev/serial/by-path/` | A monitor string is found |

The script has no expected reset reason and no word list for the ELE and the V2X yet: these values are not yet read
from the pinned sources. Until they are, `b4-system-reset`, `b1-ele-error` and `b1-v2x-error` are `UNKNOWN`, and steps
`b1`, `b4-wdog` and `b4-lockup` cannot pass. Step `b2` cannot pass either, because two of its checks are always `UNKNOWN`.

In a transcript, a line that starts with the monitor's prompt `>$ ` is a command line, and the lines up to the next prompt
are its answer. An answer with no prompt after it is cut short, and `b2-lm-list` is `UNKNOWN`. A line that is not of an
answer can be a command line with a damaged prompt, and an answer whose numbers start again can have lost one:
`b2-commands` is then `UNKNOWN`. A wrong state in an answer line, such as `0n`, is a matter of `b2-lm-list` alone. The
script repairs no damaged character and guesses none.

The last line is `SUMMARY sm-console <step>: <verdict>`: `FAIL` when a line is `FAIL`, else `UNKNOWN` when a line is
`UNKNOWN`, else `PASS` for a `route=ram` capture and `OBSERVED` for a `route=media` one.

Exit codes: 0 `PASS`; 1 `FAIL` or `UNKNOWN`; 2 a usage error; 3 `OBSERVED`.

```sh
SM_CONSOLE_STEP=b1 SM_CONSOLE_CAPTURE=/tmp/sm-b1 SM_CONSOLE_IMAGE_OUT=<image output directory> make sm-console-check
SM_CONSOLE_STEP=b2 SM_CONSOLE_CAPTURE=/tmp/sm-b2 SM_CONSOLE_TRANSCRIPT=/tmp/sm-b2-typed.log \
  SM_CONSOLE_CONFIG=out/system-manager/tree-1/configs/other/mx95frdm-pro.cfg make sm-console-check
```

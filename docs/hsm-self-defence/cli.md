# hsm-self-defence: commands

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-23
> Conflicts with this document are defects. Fix them here first.

Every make target, script and program of this feature, with its variables, flags, defaults and exit codes.
None of them writes a fuse, a key or a life-cycle state.

None of these tools reads a configuration file. The detector has no configuration keys: its settings are the flags of
[`hsd-a55-detect`](#hsd-a55-detect).

## Make targets

The exit codes below are those of the script. When a script fails, `make` prints the script's code and itself exits 2.

Variables reach the scripts through the environment, so `make <target> VAR=value` and `VAR=value make <target>` both
work. In the first form `make` expands a `$` in the value; use the second form for such a value.

### `make hsm-self-defence-check`

Checks that the tree builds only the allowed parts of the feature (see the [README](README.md#what-the-check-enforces)).
It runs `scripts/hsm-self-defence-check.py <root>` and prints one `ok` or `FAIL` line for each check.

| Variable | Required | Default | Meaning |
|---|---|---|---|
| `HSD_ROOT` | no | this checkout | the tree to check |

A `HSD_ROOT` that holds a `$` is refused on the command line of `make`; set it in the environment.

| Exit | Meaning |
|---|---|
| 0 | every check holds |
| 1 | a check failed |
| 2 | usage error, or `HSD_ROOT` is not a directory |

```sh
make hsm-self-defence-check
HSD_ROOT=<other checkout> make hsm-self-defence-check
```

### `make integration-test-hsm-self-defence`

Runs `test/integration/hsm_self_defence_test.sh`: the check above, on this tree and on trees that break it. It takes no
variable. Exit 0 means that every case passed.

```sh
make integration-test-hsm-self-defence
```

### `make hsd-a55-capture`

Reads the detector's inputs from a booted board over `ssh` into a directory. It writes nothing on the board. The files
and the manifest are described in [a55-detector.md](a55-detector.md#capturing-a-board).

| Variable | Required | Default | Meaning |
|---|---|---|---|
| `HSD_A55_TARGET_HOST` | yes | none | the `ssh` destination, a root login; not empty, no leading `-`, no space |
| `HSD_A55_CAPTURE` | yes | none | the capture directory, new or empty; created when missing, a symlink is refused |
| `HSD_A55_TARGET_SSH_OPTS` | no | empty | more `ssh` options, separated by spaces |

`ssh` always runs with `BatchMode=yes` and `ConnectTimeout=15`, so it never asks for a password.

| Exit | Meaning |
|---|---|
| 0 | every item was captured, or the board said that it is absent |
| 1 | an item could not be read, or the host was not reached |
| 2 | usage error |

```sh
make hsd-a55-capture HSD_A55_TARGET_HOST=root@board.example.com HSD_A55_CAPTURE=<new-dir>
```

### `make hsd-a55-capture-check`

Judges such a capture on the host. It builds `hsd-a55-detect` with the host's compiler, runs it on the capture and
prints one `ok`, `FAIL` or `INFO` line for each item. It reaches no board.

| Variable | Required | Default | Meaning |
|---|---|---|---|
| `HSD_A55_CAPTURE` | yes | none | the capture directory |
| `CC` | no | `cc` | the C compiler |

| Exit | Meaning |
|---|---|
| 0 | no `FAIL` line |
| 1 | at least one `FAIL` line |
| 2 | usage or build error, or the detector exited with a code other than 0 or 3 |

```sh
make hsd-a55-capture-check HSD_A55_CAPTURE=<dir>
```

### `make ima-capture`

Reads the IMA state of a booted board over `ssh`. It changes no file system that survives a reboot: it runs one edited
program from a temporary directory in a tmpfs. See [ima.md](ima.md).

| Variable | Required | Default | Meaning |
|---|---|---|---|
| `IMA_TARGET_HOST` | yes | none | the `ssh` destination, a root login |
| `IMA_CAPTURE` | yes | none | the capture directory, new or empty; created when missing, a symlink is refused |
| `IMA_TARGET_SSH_OPTS` | no | empty | more `ssh` options, separated by spaces |

`ssh` runs with `BatchMode=yes` and `ConnectTimeout=15`.

| Exit | Meaning |
|---|---|
| 0 | every file that the script reads was captured; a missing `pcr10-sha1` is only a note |
| 1 | a file was left out, or the measurement count kept moving |
| 2 | usage error |

```sh
make ima-capture IMA_TARGET_HOST=root@board.example.com IMA_CAPTURE=<new-dir>
```

### `make ima-capture-check`

Judges such a capture on the host. It reaches no board and needs no TPM.

| Variable | Required | Default | Meaning |
|---|---|---|---|
| `IMA_CAPTURE` | yes | none | the capture directory |
| `IMA_MANIFEST` | yes | none | the manifest file of the image's root file system, from `ima-log-check.py manifest` |

| Exit | Meaning |
|---|---|
| 0 | every item is `PASS` |
| 1 | an item is `FAIL` or `UNKNOWN` |
| 2 | usage error |

```sh
make ima-capture-check IMA_CAPTURE=<dir> IMA_MANIFEST=<manifest.txt>
```

## Scripts with no make target

### `scripts/ima-log-check.py`

```sh
python3 scripts/ima-log-check.py manifest <rootfs-dir> > manifest.txt
python3 scripts/ima-log-check.py check --log <file> --manifest manifest.txt --require /usr/bin/example
```

`manifest ROOTFS_DIR` prints one `sha256:<hex> <path>` line for each regular file.

`check` verifies a measurement list:

| Flag | Default | Meaning |
|---|---|---|
| `--log FILE` | required | the measurement list |
| `--format ascii\|binary` | detected | the format of the list |
| `--bank sha1\|sha256\|sha384\|sha512` | `sha1` for a binary list; the hash length shows it in an ASCII list | the PCR bank of the list |
| `--manifest FILE` | none | the known file hashes |
| `--require PATH` | none | a path that the list has to hold with the manifest's hash; repeatable; needs `--manifest`, else exit 2 |
| `--expect-bypass` | off | the list comes from a boot without a TPM |
| `--pcr10 HEX` | none | the PCR 10 value to compare with |
| `--strict` | off | the strict mode of [ima.md](ima.md) |

Exit 0: pass. Exit 1: a check failed. Exit 2: usage error or unreadable input.

### `scripts/ima-policy-check.py`

Checks the IMA policy and the kernel fragment on the host ([ima-policy-check.md](ima-policy-check.md)).

| Flag | Default |
|---|---|
| `--root DIR` | this checkout |
| `--policy FILE` | `<root>/platform-image/recipes-security/ima/files/ima-policy` |
| `--kconfig FILE` | `<root>/platform-image/recipes-kernel/linux/files/ima.cfg` |

Exit 0: pass. Exit 1: a `FAIL`. Exit 2: usage error or unreadable file.

```sh
python3 scripts/ima-policy-check.py
```

### `scripts/tamper-event-vectors-check.py`

Recomputes the test vectors of the tamper-event contract
([tamper-vectors-check.md](tamper-vectors-check.md)).

| Argument | Default | Meaning |
|---|---|---|
| `NOTE` | required | the design note |
| `--header H` | none | the parser's C header, compared with the note |
| `--source C` | none | the parser's C source, compared with the note |

Exit 0: nothing failed. Exit 1: a `FAIL`. Exit 2: usage error or unreadable file.

```sh
python3 scripts/tamper-event-vectors-check.py docs/hsm-self-defence/a55-tamper-response-design.md \
  --header hsm-self-defence/a55/tamper_event.h --source hsm-self-defence/a55/tamper_event.c
```

## Programs on the board

The opt-in package `trusted-imx95-hsd-a55` installs both programs in `/usr/sbin` and one boot unit
([a55-detector.md](a55-detector.md#the-image-recipe)). No image installs the package by default.

### `hsd-a55-detect`

Reads every input once and writes one record. The [record format](a55-detector.md#record-format) has version 4.

    hsd-a55-detect [--root DIR] [--set INPUT=RELPATH]... [--out PATH]

| Flag | Default | Meaning |
|---|---|---|
| `--root DIR` | `/` | the directory that the input paths are relative to; at most once |
| `--set INPUT=RELPATH` | the table below | the path of one input; once for each input. Empty, absolute and `..` paths are refused |
| `--out PATH` | `/run/hsd-a55/record` | the record file, mode 0640; at most once. The directory has to exist |

| `INPUT` | Default path under the root |
|---|---|
| `kernel-log` | `run/hsd-a55/kernel-log` |
| `watchdog-bootstatus` | `sys/class/watchdog/watchdog0/bootstatus` |
| `ele-timeout-count` | `hsd-a55-placeholder/ele_stats/timeout_count` |
| `ele-recovery-count` | `hsd-a55-placeholder/ele_stats/recovery_count` |
| `ele-circuit-breaker-state` | `hsd-a55-placeholder/ele_stats/circuit_breaker_state` |
| `dmsetup-status` | `run/hsd-a55/dmsetup-status` |
| `lockdown` | `sys/kernel/security/lockdown` |
| `case-switch` | `run/hsd-a55/case-switch` |

The `hsd-a55-placeholder` directory does not exist on the image. The three ELE inputs read as absent until `--set`
names their real paths.

| Exit | Meaning |
|---|---|
| 0 | record written |
| 1 | usage error; nothing written |
| 2 | record not written; or only the last `fsync` of its directory failed, and the new record is in place |
| 3 | record written, but an input could not be read; its fields are `unreadable` |

```sh
hsd-a55-detect --out /run/hsd-a55/record
```

### `hsd-a55-collect`

Writes the snapshots `kernel-log`, `dmsetup-status` and `case-switch` that the detector reads. Its source is
`hsm-self-defence/a55/detector-collect.sh`.

    hsd-a55-collect [OUTDIR]

`OUTDIR` defaults to `/run/hsd-a55`. It has to be an existing directory and not a symlink. The commands come from
`PATH`: `dmesg` is required; without `dmsetup` or `gpioget`, or without a GPIO line named `case-open`, that snapshot is
reported as not available and the exit code does not change.

| Exit | Meaning |
|---|---|
| 0 | no input failed |
| 1 | an input could not be read, a snapshot could not be written, or an old one could not be removed |
| 2 | `OUTDIR` is refused and nothing is written, or a signal stopped the script |

```sh
hsd-a55-collect /run/hsd-a55
```

## Build switches

| Setting | Default | Effect |
|---|---|---|
| `CORE_IMAGE_EXTRA_INSTALL += "trusted-imx95-hsd-a55"` | not set | installs the detector, the collector and the unit `trusted-imx95-hsd-a55.service` |
| `TRUSTED_IMX95_CASE_SWITCH = "1"` | empty | builds the case-switch device tree; see [case-switch.md](case-switch.md#building-it) for its effect on the image build |

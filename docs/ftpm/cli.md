# ftpm — commands and variables

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-23
> Conflicts with this document are defects. Fix them here first.

The make targets, scripts and variables of the `ftpm` row. The design is [README.md](README.md), the image configuration
[build.md](build.md). No command on this page programs the RPMB key, writes a fuse or changes the life cycle. Run every
command from the root of the checkout, unless its section says that it runs on the board.

| Command | Runs on | Section |
|---|---|---|
| `make ftpm-capture-check` | any host, offline | [ftpm-capture-check](#ftpm-capture-check) |
| `make integration-test-ftpm` | any host, offline | [integration-test-ftpm](#integration-test-ftpm) |
| `scripts/secure-world-bootlog-check.py` | any host, offline | [secure-world-bootlog-check](#secure-world-bootlog-check) |
| `scripts/ftpm-nv-select.sh` | any host, offline | [ftpm-nv-select](#ftpm-nv-select) |
| `ftpm-nv-level` | any host, offline | [ftpm-nv-level](#ftpm-nv-level) |
| `make secure-world`, `make platform-image` and others | a build host | [Shared build targets](#shared-build-targets) |
| `ftpm-ek-create`, `tee-data-mount` | the board, started by systemd | [Commands in the image](#commands-in-the-image) |

`make` itself exits 2 when a command it runs fails, whatever that command's own exit code. Run the script directly when
the difference between 1 and 2 matters.

## Build variables

| Variable | Default | Values | Effect |
|---|---|---|---|
| `TRUSTED_IMX95_FTPM_NV` | `reefs` | `reefs`, `rpmb` | Where the fTPM keeps its NV ([NV storage](README.md#nv-storage)). The builds and the parse stop on any other value. The debug image refuses `rpmb` |
| `TRUSTED_IMX95_FTPM_EK_HANDLE` | `0x81010001` | `0x81000000` to `0x817FFFFF` | Persistent handle of the endorsement key |
| `TRUSTED_IMX95_FTPM_EK_ALG` | `rsa2048` | `rsa2048`, `ecc256` | Algorithm of the endorsement key |

For the two EK variables:

- a malformed value stops the BitBake parse, and an empty one makes the EK recipe skip itself;
- the production image skips itself with any value other than the defaults, and `make platform-image-parse` stops;
- only a build of the debug image can use another value.

### The NV selection

`make secure-world`, `make platform-image` and `make platform-image-parse` resolve `TRUSTED_IMX95_FTPM_NV` with the same
script, `scripts/ftpm-nv-select.sh`, so that the `tee.bin` of the boot container and the OP-TEE of the image use the same
storage. The order is:

1. the environment, when the variable is set and not empty;
2. the configuration: `platform-image/conf/local.conf.template`, then each `*.conf` of the build's `conf` directory;
3. the default in `platform-image/recipes-security/optee/optee-ftpm-flags.inc`.

Two places that select different values stop the build; the environment does not override a configuration file that
says something else.

The script reads the configuration files as text, not through BitBake, and refuses what it cannot resolve:

- An assignment is `TRUSTED_IMX95_FTPM_NV`, then `=`, `:=` or `?=`, then a value in double quotes. `export` may stand
  before it. `??=`, `+=`, `:append`, an override suffix and single quotes are refused.
- `include` and `require` lines are followed. A relative path is looked up beside the file that includes it, then in the
  build directory, then in `platform-image/`. A path with a variable, a quote or a space, `include_all`, a file that is not
  found, and more than 16 levels of nesting are refused.

## ftpm-capture-check

Checks the files of one board capture. It talks to no TPM and no board. The files of the capture and the meaning of each
check are in [Checking a capture](README.md#checking-a-capture).

```
make ftpm-capture-check FTPM_CAPTURE=<capture dir> [FTPM_NV=reefs|rpmb] [FTPM_MEASURED_BOOT=off|on]
```

| Make variable | Required | Default | Meaning |
|---|---|---|---|
| `FTPM_CAPTURE` | yes | none | The capture directory |
| `FTPM_NV` | no | `reefs` | The NV selection the image was built with; passed as `--nv` |
| `FTPM_MEASURED_BOOT` | no | `off` | Whether the image measures its boot; passed as `--measured-boot` |

The script takes one more flag:

```
python3 -I scripts/ftpm-capture-check.py [--recipe FILE] [--nv reefs|rpmb] [--measured-boot off|on] CAPTURE_DIR
```

| Argument | Required | Default | Meaning |
|---|---|---|---|
| `CAPTURE_DIR` | yes | none | The capture directory |
| `--nv` | no | `reefs` | `reefs` or `rpmb`: the level `nv-level.txt` must state |
| `--measured-boot` | no | `off` | `off` or `on`: what `measured-boot-level.txt` must state, and which PCR check runs |
| `--recipe` | no | the one `platform-image/recipes-security/optee/optee-ftpm_*.bb` | The recipe the pinned version is read from. With no such file, or several, the pinned checks are `UNKNOWN` |

Output: one line per check, `PASS|FAIL|UNKNOWN <check>: <detail>`, in this order: `tpm-identity`, `firmware-version`,
`sha256-bank`, `ek-stable`, `device-node`, `tpm-target`, `pcr-unextended`, `fuses-unchanged`, `nv-protection`,
`measured-boot-level`. With `--measured-boot on`, `pcr-measured` takes the place of `pcr-unextended`. With `off` and no
`measured-boot-level.txt` in the capture, there is no `measured-boot-level` line.

| Exit code | Meaning |
|---|---|
| 0 | Every line is `PASS` |
| 1 | At least one check is `FAIL` or `UNKNOWN` |
| 2 | Usage error, or `CAPTURE_DIR` is not a directory |

Example, for a capture from a development board:

```
python3 -I scripts/ftpm-capture-check.py --nv reefs /path/to/capture
```

## integration-test-ftpm

```
make integration-test-ftpm
```

Runs `test/integration/ftpm_capture_test.sh` (the capture checker on synthetic captures) and
`test/integration/ftpm_ek_test.sh` (the first-boot EK and the evidence bundle on a TPM double). It takes no variables,
needs no network and reaches no board. Both tests run even when the first one fails; `FAIL <test>` names each failed
test, and the target then fails.

## secure-world-bootlog-check

Checks a saved console log of one boot and, with `--runtime`, a transcript of read-only commands from the running system.
What to capture, and what each check means, is in [board-check.md](../secure-world/board-check.md).

```
python3 scripts/secure-world-bootlog-check.py --log FILE [--runtime FILE] [--lock FILE] [--driver-only]
```

| Flag | Required | Default | Meaning |
|---|---|---|---|
| `--log` | yes | none | The console log |
| `--runtime` | no | none | The runtime transcript |
| `--lock` | no | `secure-world/bsp.lock` | The lock that holds the expected versions |
| `--driver-only` | no | off | Limits the run to the kernel driver checks. Refused together with `--runtime` |

Output: `PASS|FAIL|INFO|SKIP <check>: <detail>` lines, then `SUMMARY secure-world-bootlog: PASS` or `FAIL`, with the
skipped checks named.

| Exit code | Meaning |
|---|---|
| 0 | The summary is `PASS` |
| 1 | The summary is `FAIL` |
| 2 | Usage error or unusable input; with `--driver-only` also an empty log |

Example:

```
python3 scripts/secure-world-bootlog-check.py --log /path/to/boot.log --runtime /path/to/runtime.txt
```

## ftpm-nv-select

Prints the selection the builds would use for one build directory ([the rules](#the-nv-selection)).

```
bash scripts/ftpm-nv-select.sh <root> <build conf dir>
```

| Argument | Required | Meaning |
|---|---|---|
| `<root>` | yes | The root of the checkout |
| `<build conf dir>` | yes | The `conf` directory of the BitBake build. It may be missing: then only the environment, the template and the default count |

It reads `TRUSTED_IMX95_FTPM_NV` from the environment. Output: the value on the first line, its source on the second
(`the environment`, a configuration file, or `the recipe default (<file>)`). It does not check that the value is `reefs` or
`rpmb`; the build scripts that use it do.

| Exit code | Meaning |
|---|---|
| 0 | The selection is printed |
| 1 | Refused; the reason is on standard error |
| 2 | Usage error |

Example:

```
bash scripts/ftpm-nv-select.sh . /path/to/build/conf
```

## ftpm-nv-level

Prints the line that the image carries at `/usr/share/trusted-imx95/ftpm-nv-level`. The `optee-ftpm` recipe runs it in
`do_deploy`.

```
sh platform-image/recipes-security/optee/optee-ftpm/ftpm-nv-level reefs|rpmb
```

| Argument | Output | Exit code |
|---|---|---|
| `reefs` | `ftpm-nv-level: REE FS, no rollback protection` | 0 |
| `rpmb` | `ftpm-nv-level: RPMB` | 0 |
| anything else | an error | 2 |

Example:

```
sh platform-image/recipes-security/optee/optee-ftpm/ftpm-nv-level reefs
```

## Shared build targets

These targets belong to other rows, whose pages give their variables and exit codes. This table gives what the fTPM adds.

| Target | What it does for the fTPM | Page |
|---|---|---|
| `make secure-world` | Builds `tee.bin` with the fTPM early TA for the selected NV storage | [secure-world/build.md](../secure-world/build.md) |
| `make secure-world-check-lock` | Checks the pins offline, the fTPM's among them | [secure-world/build.md](../secure-world/build.md) |
| `make platform-image-parse` | Checks the NV selection, the level line and the EK values that BitBake holds | [rpmb-parse.md](rpmb-parse.md) |
| `make platform-image-kernel-config` | Checks the kernel's fTPM driver symbols. Needs `make platform-image-parse` first | [platform-image/build.md](../platform-image/build.md) |
| `make platform-image` | Builds the image with the TA, the `tee-data` partition and the EK unit | [platform-image/build.md](../platform-image/build.md) |
| `make platform-image-repro-check` | Compares the two builds in `REPRO_A=<dir>` and `REPRO_B=<dir>`, both required, the fTPM TA's ELF among the files | [platform-image/build.md](../platform-image/build.md) |

Examples, on a build host:

```
make platform-image-parse
TRUSTED_IMX95_FTPM_NV=rpmb make secure-world SW_WORK=/path/to/work SW_OUT=/path/to/out
```

The second command builds files only. RPMB storage works on a board only after the RPMB key has been programmed: an
irreversible step that needs the owner's approval, and that nothing in this repository does.

## Commands in the image

systemd starts both commands at boot. Neither needs to be run by hand.

### ftpm-ek-create

`/usr/sbin/ftpm-ek-create HANDLE ALG`, started by `trusted-imx95-ftpm-ek.service` after `trusted-imx95-tpm.target`. It
creates the endorsement key, makes it persistent at `HANDLE` and reads it back. A key that is already at the handle is
kept. The command never clears the TPM and never removes a key ([EK lifecycle](README.md#ek-lifecycle)).

| Argument | Required | Value in the image |
|---|---|---|
| `HANDLE` | yes | `TRUSTED_IMX95_FTPM_EK_HANDLE` |
| `ALG` | yes | `TRUSTED_IMX95_FTPM_EK_ALG`: `rsa2048` or `ecc256` |

It uses `/dev/tpmrm0` and replaces any `TPM2TOOLS_TCTI` in its environment. `FTPM_EK_DEV` names another device; it exists
for the tests only.

| Exit code | Meaning |
|---|---|
| 0 | The key was created, or was already there |
| 1 | Any error, a usage error included |

To see the result on a booted image:

```
systemctl status trusted-imx95-ftpm-ek.service
```

### tee-data-mount

`/usr/sbin/tee-data-mount`, started by `tee-data-mount.service` before `tee-supplicant`. It takes no arguments. It finds
the partition with the GPT name `tee-data` on the disk that holds `/`, and mounts it on `/data` as ext4 with
`rw,nosuid,nodev,noexec`. The `TEE_NV_*` variables in the script exist for its test only.

| Exit code | Meaning |
|---|---|
| 0 | The partition is mounted |
| not 0 | There is no such partition on that disk, there is more than one, or the mount failed; `tee-supplicant` then does not start |

To see the result on a booted image:

```
findmnt /data
```

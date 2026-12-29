# Platform image: command reference

> **Status: NORMATIVE** · Scope: trusted-imx95 `platform-image` · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

This page lists every `make` target and script of the platform image. For the order in which to use them, read
[user.md](user.md).

## Conventions

- Run the commands from the top of the checkout.
- The exit codes on this page are the scripts' own: 0 is a pass, 1 a failure and 2 a usage error or an input that
  cannot be read, unless an entry says otherwise. `make` itself exits 2 on any failure. Call the script directly when
  you need its code.
- A target with a required variable left out exits 2.
- A command-line value of `LOG`, `OUT`, `BUNDLE`, `IMAGE`, `REPRO_A`, `REPRO_B`, `PI_SD_DEVICE`, `PI_SD_IMAGE` or
  `ROUTE` that holds a dollar sign is refused. Set such a value in the environment instead: `OUT='<dir>' make <target>`.
- `<cache>` is `$XDG_CACHE_HOME`, or `~/.cache` when that is unset.
- "Build directory" is the tree with the fetched layers and the build. "Output directory" is what a build publishes,
  by default `.platform-image/out`.

## Targets at a glance

| Target | Purpose | Required variables |
|---|---|---|
| [`platform-image-hosttools`](#platform-image-hosttools) | Install the build host's tools | none |
| [`platform-image`](#platform-image) | Build the image | none |
| [`platform-image-verify`](#platform-image-verify) | Check an output against the pins | `OUT` |
| [`platform-image-audit`](#platform-image-audit) | Run every offline checker on an output | `OUT` |
| [`platform-image-cyclonedx`](#platform-image-cyclonedx) | Write the CycloneDX SBOM of an image | `OUT`, `SOURCE_DATE_EPOCH` |
| [`platform-image-write-sd`](#platform-image-write-sd) | Write an image to a card; **erases it** | `OUT`, `PI_SD_DEVICE` |
| [`platform-image-bootlog-check`](#platform-image-bootlog-check) | Check a serial log of a boot | `LOG`, `OUT` |
| [`platform-image-target-check`](#platform-image-target-check) | Check a running image over ssh | `PI_TARGET_HOST` |
| [`platform-image-xkmsd-target-check`](#platform-image-xkmsd-target-check) | Check a running xkmsd over ssh | `XKMSD_TARGET_HOST` |
| [`platform-image-ram-bundle`](#platform-image-ram-bundle) | Make a bundle for a start from RAM | `OUT`, `BUNDLE` |
| [`platform-image-repro-check`](#platform-image-repro-check) | Compare two deploy directories | `REPRO_A`, `REPRO_B` |
| [`platform-image-fetch`](#platform-image-fetch) | Fetch the pinned layers | none |
| [`platform-image-parse`](#platform-image-parse) | Check the build metadata | none |
| [`platform-image-layer-check`](#platform-image-layer-check) | Check the fetched layers | none |
| [`platform-image-kernel-config`](#platform-image-kernel-config) | Check the kernel configuration with bitbake | none |
| [`platform-image-kernel-resolve`](#platform-image-kernel-resolve) | Check the kernel configuration without bitbake | none |
| [`platform-image-dt-check`](#platform-image-dt-check) | Check the device trees | `DEPLOY` |
| [`platform-image-xkmsd-smoke`](#platform-image-xkmsd-smoke) | Build and start xkmsd on the host | none |
| [`platform-image-xkmsd-netface`](#platform-image-xkmsd-netface) | Measure xkmsd's listeners on the host | none |
| [`integration-test-platform-image`](#integration-test-platform-image) | Run the row's tests | none |

## Build

### `platform-image-hosttools`

Installs the Yocto tools and a few apt packages into a cache directory, without root. The Yocto tools are checked
against a pinned hash. Needs an x86_64 host, network, `curl`, `apt-get`, `dpkg` and an apt release that has `libmagic1t64`.

Script: `scripts/platform-image-hosttools.sh [DIR]`. Exit codes: 0, 1.

| Input | Type | Default | Meaning |
|---|---|---|---|
| `HOSTTOOLS_DIR` (the script's `DIR`) | directory | `$PLATFORM_IMAGE_HOSTTOOLS_DIR`, else `<cache>/trusted-imx95/hosttools` | Where the tools go |

It writes `env.sh` into that directory. Source it in each shell that builds. It sets `PATH`, the locale, `DL_DIR`,
`SSTATE_DIR`, `BB_ENV_PASSTHROUGH_ADDITIONS`, two Python cache variables and `PLATFORM_IMAGE_DIR`. The last one moves
the build directory to `<dir>/platform-image`.

Last line: `platform-image-hosttools: OK; source <dir>/env.sh`.

```sh
make platform-image-hosttools
source "${XDG_CACHE_HOME:-$HOME/.cache}/trusted-imx95/hosttools/env.sh"
```

### `platform-image`

Builds `trusted-imx95-image` from the pinned layers and publishes the output. `bitbake` is one of the pinned layers;
the build fetches it. Needs the host tools, network and hours. The build also runs
[`platform-image-dt-check`](#platform-image-dt-check) and publishes nothing when that fails.

Script: `scripts/platform-image-build.sh [--check|--dry-run] [--repro] [DIR]`. Exit codes: 0; 1; or
bitbake's own code when bitbake fails. There is no `-h`. With `make`, pass the options in `ARGS`.

| Option | Default | Meaning |
|---|---|---|
| `--check`, `--dry-run` | off | Name every missing host tool. Fetch and build nothing |
| `--repro` | off | Build twice, in `<DIR>.repro-a` and `<DIR>.repro-b`, and publish only when the outputs match. **Both directories are emptied first.** One that has files but no marker file of the script is refused. Outputs that differ stay in `<output directory>.repro-a` and `.repro-b` |
| `DIR` | `$PLATFORM_IMAGE_DIR`, else `<cache>/trusted-imx95/platform-image` | The build directory; outside the checkout, with no `..` |

```sh
make platform-image ARGS=--check
make platform-image
make platform-image ARGS=--repro
```

Last line: `platform-image-build: OK, <n> artefacts in <out>`. `--repro` adds `(two builds identical)`.

#### Build variables

Set them in the environment or on the `make` command line.

| Variable | Default | Meaning |
|---|---|---|
| `PI_DEBUG` | unset | `1` also builds `trusted-imx95-image-debug` |
| `PLATFORM_IMAGE_DIR` | see `DIR` above | The build directory |
| `PLATFORM_IMAGE_OUT` | `.platform-image/out` in the checkout | The output directory. An absolute path with no `..`, not a symlink; inside the checkout only under `.platform-image/`, and never inside the build directory or a parent of it or of the checkout. **The build deletes and rewrites it when it publishes**, also when publishing then fails. A directory with files that is not a build output is refused |
| `PLATFORM_IMAGE_BUILD_FORCE` | unset | `1` overwrites a `local.conf` or `bblayers.conf` that differs from its template. **Edits in them are lost** |
| `PLATFORM_IMAGE_BITBAKE_ARGS` | empty | Extra `bitbake` options. Only `-k`, `--continue`, `-v`, `--verbose`, `-q`, `--quiet`, `-D`, `-DD`, `-DDD`, `--debug`, `--no-setscene` and `--skip-setscene` |
| `PLATFORM_IMAGE_REPRO_STAMP` | the clock | A fixed build stamp, `YYYYMMDDHHMMSS`. `--repro` sets `20380119031407` for its second build |
| `ALLOW_DIRTY` | unset | `1` accepts extra `conf/*.conf` files in the build directory, and records the build as dirty |
| `BB_NUMBER_THREADS` | the CPU count, 16 at most | Parallel bitbake tasks |
| `PARALLEL_MAKE` | `-j` with the CPU count, 16 at most | Parallel compile jobs in each task |
| `SSTATE_DIR` | set by `env.sh` | bitbake's shared-state cache. `--repro` uses its own |
| `TRUSTED_IMX95_FTPM_NV` | `reefs` | Where the firmware TPM keeps its state: `reefs` or `rpmb`. The debug image refuses `rpmb`. No image was built with `rpmb` ([ftpm](../ftpm/README.md)) |

#### Recipe variables

The build does not pass these on by itself. Set the variable, and add its name to `BB_ENV_PASSTHROUGH_ADDITIONS`
after you source `env.sh`. A `local.conf` that differs from the template is refused.

| Variable | Default | Meaning |
|---|---|---|
| `TRUSTED_IMX95_DEBUG_SSH_PUBKEY` | unset | Required with `PI_DEBUG=1`. The absolute path, outside the repository, of a file of OpenSSH public keys without key options |
| `TRUSTED_IMX95_CASE_SWITCH` | empty | `1` adds the case-switch device tree `imx95-19x19-frdm-pro-case-switch.dtb` |
| `TRUSTED_IMX95_FTPM_EK_HANDLE` | `0x81010001` | Handle of the firmware TPM's endorsement key. The production image accepts only the default |
| `TRUSTED_IMX95_FTPM_EK_ALG` | `rsa2048` | Algorithm of that key. The production image accepts only the default |

```sh
TRUSTED_IMX95_DEBUG_SSH_PUBKEY=<absolute path>/debug-key.pub \
BB_ENV_PASSTHROUGH_ADDITIONS="${BB_ENV_PASSTHROUGH_ADDITIONS:-} TRUSTED_IMX95_DEBUG_SSH_PUBKEY" \
	make platform-image PI_DEBUG=1
```

#### Output files

| File | Content |
|---|---|
| `<image>*.wic`, `.wic.bmap` | The disk image and its block map |
| `<image>*.rootfs.tar*` | The root file system archive |
| `<image>*.manifest`, `.spdx.json` | The package list and the SBOM |
| `Image`, `imx95-19x19-frdm-pro-trusted.dtb` | The kernel and the device tree |
| `imx-boot.tagged` | The unsigned boot image |
| `u-boot.bin`, `u-boot-spl.bin`, `oei.bin` | Inputs of the separate boot container build. `oei.bin` holds the OEI and its memory training firmware |
| `SHA256SUMS` | The hash of every artefact |
| `build-info.txt` | `key=value` lines: machine, distro, targets, source commits, build time, the dirty mark and the parts of `oei.bin` |

`make boot-image-inputs` and the signing step take this directory as `BI_PLATFORM_IMAGE`
([boot-image.md](../boot-container/boot-image.md)).

### `platform-image-fetch`

Checks out every layer that `platform-image/manifest.lock` pins. Fails when a commit differs or a
layer has local edits or extra files. Needs network.

Script: `scripts/platform-image-fetch.sh [LOCK [DIR]]`. Exit codes: 0, 1.

| Input | Type | Default | Meaning |
|---|---|---|---|
| `LOCK` | file | `platform-image/manifest.lock` | The pins. The target always uses the default |
| `DIR` | directory | `$PLATFORM_IMAGE_DIR`, else `<cache>/trusted-imx95/platform-image` | The build directory, outside the checkout |

```sh
make platform-image-fetch
```

### `platform-image-parse`

Fetches the layers, writes the build configuration and lets bitbake parse it. Checks the machine, distro, init
system, image features, firmware TPM storage and endorsement key. Builds nothing. Needs the host tools and network.

Script: `scripts/platform-image-parse.sh [DIR]`. Exit codes: 0; 1; or bitbake's own code when bitbake fails.

| Input | Type | Default | Meaning |
|---|---|---|---|
| `DIR` | directory | as for `platform-image-fetch` | The build directory |
| `PLATFORM_IMAGE_PARSE_FORCE` | 0 or 1 | `0` | `1` overwrites a configuration file that differs from its template. **Edits in it are lost** |
| `TRUSTED_IMX95_FTPM_NV` | `reefs`, `rpmb` | `reefs` | With `rpmb` the debug image is skipped |
| `BB_NUMBER_THREADS`, `PARALLEL_MAKE` | number, `-j` option | set from the CPU count | Parallel work |

```sh
make platform-image-parse
```

### `platform-image-layer-check`

Checks a fetched tree without bitbake: each layer has a `conf/layer.conf`, its dependencies are present and it
supports the release series. Run `platform-image-fetch` first.

Script: `scripts/platform-image-layer-check.sh [DIR]`. Exit codes: 0, 1. `DIR` is as for `platform-image-fetch`.

```sh
make platform-image-layer-check
```

### `platform-image-kernel-config`

Configures the kernel with bitbake and compares the result with `platform-image/kernel-required.txt`, then runs the
DMA check on it. Run `platform-image-parse` first.

Script: `scripts/platform-image-kernel-config.sh [DIR]`. `DIR`, `BB_NUMBER_THREADS` and `PARALLEL_MAKE` are as for
`platform-image-parse`. Exit codes: 0; 1; 2 when the DMA check cannot read the
configuration; or bitbake's own code when bitbake fails.

```sh
make platform-image-kernel-config
```

### `platform-image-kernel-resolve`

Resolves the kernel configuration fragments with the kernel's own tools, without bitbake. Prints `kept` or `dropped`
for each symbol, and fails on any drop. Needs network, `git`, `make`, `tar`, `sha256sum`, `gcc`, `flex` and
`bison`. Without `--toolchain` it also needs an x86_64 Linux host and `curl`.

Script: `scripts/platform-image-kernel-resolve.sh [options]`. Exit codes: 0, 1. The target passes no options.

| Option | Type | Default | Meaning |
|---|---|---|---|
| `--lock` | file | `platform-image/manifest.lock` | The kernel pin |
| `--bsp-lock` | file | `secure-world/bsp.lock` | The toolchain pin |
| `--work` | directory | `<cache>/trusted-imx95/kernel-resolve/work` | **Deleted and made again on each run.** A directory with other files is refused |
| `--cache` | directory | `<cache>/trusted-imx95/secure-world/cache` | Download cache |
| `--toolchain` | directory | the pinned download | An extracted toolchain to use instead |
| `--repo` | URL | from the lock | A mirror of the kernel. The pinned commit must still match |
| `--required` | file | `platform-image/kernel-required.txt` | The required symbols |
| `--fragment` | file, may repeat | those of the kernel recipe | The fragments to merge |
| `-h`, `--help` | | | Print the usage and exit 0 |

```sh
make platform-image-kernel-resolve
```

## Check an output

These commands need no board, no network and no bitbake.

### `platform-image-verify`

Checks the hashes, unlisted files, build information, pins, the image and SBOM of each target, and that the
production manifest has no debug package and no package manager.

Script: `scripts/platform-image-verify.sh [--allow-dirty] OUT [LOCK]`.

| Input | Type | Default | Meaning |
|---|---|---|---|
| `OUT` | directory | required | The output directory |
| `ALLOW_DIRTY` (`--allow-dirty`) | empty, 0 or 1 | off | `1` accepts a build with local changes |
| `LOCK` | file | `platform-image/manifest.lock` | The pins, script only |

Last line of a pass: `platform-image-verify: OK, <n> artefacts, pins match <lock>`.

**An output with the production image is expected to exit 1**, with
`FAIL: <file>.manifest: debug package tpm2-tools is in the production manifest`. The production image installs that
package on purpose, and the check does not know it. Any other `FAIL` line is a real failure.

```sh
make platform-image-verify OUT=.platform-image/out
```

### `platform-image-audit`

Runs the verify, then for each image the root file system audit and the partition layout check, then the SBOM check.
It goes on after a failure. It has no option to accept a build with local changes: such a build fails the verify.

Script: `scripts/platform-image-audit.sh OUT`.

| Input | Type | Default | Meaning |
|---|---|---|---|
| `OUT` | directory | required | The output directory |
| `TMPDIR` | directory | the system's | A compressed `.wic` is unpacked here and needs several GiB |

Last line: `SUMMARY platform-image-audit: PASS|FAIL`. **It is expected to fail on the production image**, in the
verify and in the root file system audit (`debug-tools` lines for `tpm2` and `tpm2_*`), for the reason given under
[`platform-image-verify`](#platform-image-verify).

```sh
make platform-image-audit OUT=.platform-image/out
```

### `platform-image-cyclonedx`

Writes the CycloneDX 1.6 SBOM of an image from its Yocto SPDX file. It runs the SBOM check first and stops when that
fails. The manifest and layer commits of `platform-image/manifest.lock` must be those in the `build-info.txt` of `OUT`.
After an error there is no file at the output path, also not an older one. An output path that is a symbolic link is
refused, and the link and its target stay as they are. A `NOTE` line names the GPL and LGPL packages without a source
location.
[The image SBOM](../sbom/README.md#the-image-sbom) says what it holds. It works offline.

Script: `python3 -I scripts/platform-image-cyclonedx.py --out DIR --output FILE [--image NAME]`.

| Input | Type | Default | Meaning |
|---|---|---|---|
| `OUT` (`--out`) | directory | required | The output directory |
| `SOURCE_DATE_EPOCH` | seconds | required | The time stamp of the SBOM; `build-info.txt` of the build holds it. A command-line value with a dollar sign is refused |
| `CYCLONEDX` (`--output`) | file | `.platform-image/platform-image.cdx.json` | Where the SBOM goes; not inside `OUT` and not a symbolic link. The script has no default |
| `IMAGE` (`--image`) | `<image>-<machine>` | the only image in `OUT` | Needed when `OUT` holds two images |

The script exits 0 when the file is written, 1 on an error and 2 on wrong usage.

```sh
make platform-image-cyclonedx OUT=.platform-image/out SOURCE_DATE_EPOCH=<seconds>
```

### `platform-image-dt-check`

Runs the secure-window and DMA checks on each `*.dtb` at the top of a directory, and the DMA check on a kernel
configuration when one is given. The rules are in [dma-posture.md](../secure-world/dma-posture.md) and
[linux-reservations.md](../secure-world/linux-reservations.md).

Script: `scripts/platform-image-dt-check.sh [--kconfig FILE] DEPLOY_DIR`, or `--kconfig-only FILE`, or `-h`.

| Input | Type | Default | Meaning |
|---|---|---|---|
| `DEPLOY` | directory | required | The directory with the `*.dtb` files |
| `KCONFIG` (`--kconfig`) | file | none | A kernel `.config` to check too |
| `--kconfig-only` | file | | Check only a kernel `.config`, script only |
| `PLATFORM_IMAGE_DT_OPEN_FINDINGS` | file | `platform-image/dt-open-findings.txt` | Known open findings, printed as `INFO` |

Last line: `SUMMARY platform-image-dt: PASS|FAIL (...)`. A directory without a `*.dtb` fails.

```sh
make platform-image-dt-check DEPLOY=.platform-image/out
```

### `platform-image-repro-check`

Compares two clean builds: the secure-world firmware, the kernel, the device trees, the boot and tee-data partitions
and the root file system, file by file. It takes
bitbake **deploy directories**, not output directories. `make platform-image ARGS=--repro` compares its own outputs
and does not need this target.

Script: `scripts/platform-image-repro-check.sh DEPLOY_A DEPLOY_B`.

| Input | Type | Default | Meaning |
|---|---|---|---|
| `REPRO_A`, `REPRO_B` | directory | required | The two deploy directories |

Last line of a pass: `platform-image-repro-check: all artefacts match`.

```sh
make platform-image-repro-check REPRO_A=<deploy dir A> REPRO_B=<deploy dir B>
```

## Write and boot

### `platform-image-write-sd`

**Erases the medium.** Writes a published `.wic` to a removable disk and reads it back. Needs `blockdev`, `python3`
and write access to the device. It never calls `sudo`.

Script: `scripts/platform-image-write-sd.sh --out DIR --device DEV [--image NAME]`.

| Input | Type | Default | Meaning |
|---|---|---|---|
| `OUT` (`--out`) | directory | required | The output directory |
| `PI_SD_DEVICE` (`--device`) | block device | required | The whole disk, not a partition |
| `PI_SD_IMAGE` (`--image`) | file name | the one production `.wic` in `OUT` | The image to write. Needed for the debug image, or when `OUT` holds several production images |

It refuses, before it writes anything:

- an image that does not match `SHA256SUMS`, or does not fit;
- a partition, or a path that is not a block device;
- an eMMC, an eMMC boot partition or an RPMB device;
- a disk the kernel does not report as removable, unless it is an SD card;
- a disk that is read-only, mounted, used as swap, held by a stacked device such as LVM or dm-crypt, or busy.

Exit codes: 0 written and read back; 1 refused or a mismatch; 2 a usage error, which includes `-h`, more than one
candidate image, and an image name that is a path or not an uncompressed `.wic`. Last line:
`SUMMARY platform-image-write-sd: PASS|FAIL`; a usage error does not print it.

```sh
make platform-image-write-sd OUT=.platform-image/out PI_SD_DEVICE=/dev/<disk>
```

### `platform-image-bootlog-check`

Checks a captured serial log against the build. Only the last boot in the log counts.

Script: `python3 -I scripts/platform-image-bootlog-check.py --log FILE --out DIR --route ram|media`. The script
requires all three options.

| Input | Type | Default | Meaning |
|---|---|---|---|
| `LOG` (`--log`) | file | required | The serial log |
| `OUT` (`--out`) | directory | required | The output directory the board started |
| `ROUTE` (`--route`) | `media`, `ram` | `media` | `media` for a card, `ram` for a start from RAM |

Prints `STAGE`, `NOTE`, `UNIT failed`, `BUILD` and `FAIL` lines. Last line:
`SUMMARY platform-image-bootlog-check: PASS|FAIL (route <route>)`. The rules are in
[board-boot.md](board-boot.md#the-console-log-check).

`ROUTE=ram` accepts only a log in which the kernel runs `/init`. A boot with `rdinit=/sbin/init` fails this check.

```sh
make platform-image-bootlog-check LOG=boot.log OUT=.platform-image/out
```

### `platform-image-ram-bundle`

Converts an output into the files for a start from RAM: `Image`, `imx95-19x19-frdm-pro-trusted.dtb`,
`initramfs.cpio` and `SHA256SUMS`. Writes to no board. How a bundle is started, and what is still open, is in
[board-boot.md](board-boot.md#the-ram-boot-bundle-and-board-steps-b1-and-b2).

Script: `python3 -I scripts/platform-image-ram-bundle.py --out DIR --bundle DIR [--image NAME]`.

| Input | Type | Default | Meaning |
|---|---|---|---|
| `OUT` (`--out`) | directory | required | The output directory |
| `BUNDLE` (`--bundle`) | directory | required | Where the bundle goes; not `OUT` |
| `IMAGE` (`--image`) | `<image>-<machine>` | the only image in `OUT` | Needed when `OUT` holds two images |

It refuses a root file system archive in `.tar.zst` form. A `NOTE` names each file that loses its extended
attributes. Last line: `PASS  RAM boot bundle written to <bundle>`.

```sh
make platform-image-ram-bundle OUT=.platform-image/out BUNDLE=.platform-image/ram-bundle
```

## Check a running board

Both commands log in over ssh as root, so they reach the debug image only: the production image has no ssh server.
They use ssh's batch mode, which asks no questions. The board's host key must already be known.

### `platform-image-target-check`

Checks that the root is the read-only root partition, that only the xkmsd state and secure-world storage partitions
are writable, and that xkmsd is in the state its recipe sets.

Script: `scripts/platform-image-target-check.sh [--bounded-restart] [--persist write|verify]`. With `make`, pass the
options in `ARGS`.

| Input | Type | Default | Meaning |
|---|---|---|---|
| `PI_TARGET_HOST` | ssh destination | required | `root@<board>` |
| `PI_TARGET_SSH_OPTS` | ssh options, split on spaces | empty | For example `-i <key file>` |
| `PI_TARGET_PERSIST_FILE` | file | `<cache>/trusted-imx95/platform-image-target-check.persist` | The host's record of `--persist write` |
| `--bounded-restart` | flag | off | Check that a failing xkmsd stops at its start limit |
| `--persist write` | flag | off | Write a marker on the state partition and one in `/tmp`. Reboot, then run `--persist verify`. Refused while an earlier write is not verified |
| `--persist verify` | flag | off | Check that the board was rebooted, that the state marker is still there and that the `/tmp` marker is gone. Remove the markers |

Last line: `SUMMARY platform-image-target-check: PASS|FAIL`.

**The xkmsd check is expected to fail on the debug image.** The recipe leaves xkmsd disabled, and the debug image
enables it. `--bounded-restart` and `--persist write` run only after the other checks pass, so they do not run there
either.

**`--bounded-restart` starts xkmsd again and again.** With a hardware key store, repeated starts may use up
one-time-programmable counters. The script therefore starts nothing when the board's configuration sets a key store
or cannot be read.

```sh
PI_TARGET_HOST=root@<board> PI_TARGET_SSH_OPTS="-i <key file>" make platform-image-target-check
```

### `platform-image-xkmsd-target-check`

Checks a running `xkmsd.service`: its user, its sandbox, its state partition, and that it does not start when that
partition is read-only. **The last check stops xkmsd and remounts the partition for a moment.** It runs only after
the others pass. The script takes no arguments. It wants an active xkmsd, as the debug image has; a pass on the
debug image is **unconfirmed**.

Script: `scripts/platform-image-xkmsd-target-check.sh`. Details: [xkmsd.md](xkmsd.md#the-on-target-check).

| Input | Type | Default | Meaning |
|---|---|---|---|
| `XKMSD_TARGET_HOST` | ssh destination | required | `root@<board>` |
| `XKMSD_TARGET_SSH_OPTS` | ssh options, split on spaces | empty | For example `-i <key file>` |

```sh
XKMSD_TARGET_HOST=root@<board> XKMSD_TARGET_SSH_OPTS="-i <key file>" make platform-image-xkmsd-target-check
```

## Test on the host

### `platform-image-xkmsd-smoke`

Builds the pinned xkmsd, starts it on the development configuration in a temporary directory, and checks that it gets
ready, stops cleanly and refuses a read-only state directory. Run it as a normal user. Needs network, `git`, `go`,
`gcc`, `pkg-config`, `curl`, `od`, `base64`, `python3` and the libusb headers.

Script: `scripts/platform-image-xkmsd-smoke.sh`, no arguments. Exit codes: 0, 1.

| Variable | Default | Meaning |
|---|---|---|
| `XKMSD_SMOKE_CACHE` | `${TMPDIR:-/tmp}/trusted-imx95-xkmsd-smoke-<uid>` | Source and Go caches. Your user must own it. **A directory with a mode other than 0700 is emptied** |
| `XKMSD_SMOKE_REPO` | the recipe's | Another repository to fetch from |
| `XKMSD_SMOKE_REST_PORT` | `18643` | REST port on the loopback address. gRPC uses the next one |
| `XKMSD_SMOKE_UNSEAL_WAIT` | `60` | Seconds to wait until the node is ready |
| `XKMSD_SMOKE_OFFLINE_UNITS` | unset | Any value checks the units by reading them, without `systemd-analyze` |

```sh
make platform-image-xkmsd-smoke
```

### `platform-image-xkmsd-netface`

Starts the same xkmsd with its listeners on the loopback address, and runs the network-face and TLS checks against
it. Needs the smoke test's tools, `openssl`, `ip`, `ss`, `unshare`, `setpriv` and user namespaces. What it measures
and the results are in [xkmsd.md](xkmsd.md#the-listener-posture-measurement-on-a-host).

Script: `scripts/platform-image-xkmsd-netface.sh`. Exit codes: 0, 1. Its `--isolated` option is internal.

| Variable | Default | Meaning |
|---|---|---|
| `XKMSD_SMOKE_CACHE`, `XKMSD_SMOKE_REPO` | as for the smoke test | Shared with the smoke test |
| `XKMSD_NETFACE_REST_PORT` | `18443` | REST port |
| `XKMSD_NETFACE_GRPC_PORT` | `19443` | gRPC port |
| `XKMSD_NETFACE_ANSWER_TIMEOUT` | `10` | Seconds to wait for an answer |
| `XKMSD_NETFACE_UNSEAL_WAIT` | `60` | Seconds to wait until the node is ready |

```sh
make platform-image-xkmsd-netface
```

### `integration-test-platform-image`

Runs every `test/platform_image*_test.sh`, then the xkmsd smoke test. Runs all of them, and fails when one fails.
Needs what the smoke test needs. Exit codes: 0, or 2 from `make`. It takes the smoke test's variables.

```sh
make integration-test-platform-image
```

## Scripts without a target

Other commands call these. You can run them on their own.

### `platform-image-rootfs-audit.py`

Audits one root file system archive. The checks are in [rootfs-audit.md](rootfs-audit.md#the-checks). Last line:
`SUMMARY rootfs-audit: PASS|FAIL`.

| Option | Type | Default | Meaning |
|---|---|---|---|
| `--tar` | file | required | `.tar`, `.tar.gz`, `.tar.xz`, `.tar.bz2`, or `.tar.zst` with `zstd` installed |
| `--profile` | `production`, `debug` | `production` | `debug` accepts debug tools and requires the development xkmsd profile |
| `--repo` | directory | none | The checkout to compare the xkmsd unit with. Without it the unit is not compared |

```sh
python3 scripts/platform-image-rootfs-audit.py --tar <archive> --profile debug
```

### `platform-image-sbom-check.py`

Compares an SBOM with its package manifest. Give `--out DIR` (an output directory), or both `--manifest FILE` and
`--sbom FILE`. Last line: `SUMMARY sbom: PASS|FAIL`. The checks are in [sbom-check.md](sbom-check.md#checks).

```sh
python3 scripts/platform-image-sbom-check.py --out .platform-image/out
```

### `platform-image-wic-layout.py`

Reads or plans the partition layout. It writes nothing. The three commands are `entries` (print the partitions of an
image), `plan` (compute the layout) and `check` (compare an image with it).

| Option | Commands | Type | Default | Meaning |
|---|---|---|---|---|
| `--wic` | `entries`, `check` | file | required | The uncompressed image |
| `--wks` | `plan`, `check` | file | required | The layout description |
| `--var` | `plan`, `check` | `NAME=VALUE`, may repeat | `IMX_BOOT_SEEK` is required | A variable of the layout, in KiB for `IMX_BOOT_SEEK` |
| `--uboot-size` | `plan`, `check` | bytes | the largest that fits | The size of `imx-boot.tagged` |
| `--env-offset`, `--env-size` | `plan`, `check` | bytes | none | The U-Boot environment. Give both or neither |

Last line: `SUMMARY wic-layout: PASS|FAIL` for `plan`, `SUMMARY wic-check: PASS|FAIL` for `check`.

```sh
python3 scripts/platform-image-wic-layout.py entries --wic <image>.wic
python3 scripts/platform-image-wic-layout.py check --wic <image>.wic \
	--wks platform-image/files/wic/trusted-imx95.wks.in --var IMX_BOOT_SEEK=32
```

### `platform-image-recipe-check.py`

Checks the layer's recipes offline. `--layer DIR` names another layer; the default is this repository's. Last line:
`SUMMARY platform-image-recipe-check: PASS|FAIL`. The rules are in [recipe-check.md](recipe-check.md#the-rules).

```sh
python3 scripts/platform-image-recipe-check.py
```

### `platform-image-repro-compare.sh`

`platform-image-repro-compare.sh OUT_A OUT_B` compares two **output** directories. `make platform-image ARGS=--repro`
runs it. Every artefact must have the same hash; an SBOM may differ only in its order, its node numbers and its per-build
values, such as task hashes. Last line of a pass:
`platform-image-repro: OK, <n> artefacts identical`.

```sh
scripts/platform-image-repro-compare.sh <output A> <output B>
```

### Build helpers

The build calls these. An operator does not need them.

- `bash scripts/ftpm-nv-select.sh <root> <build conf dir>` decides where the firmware TPM keeps its state. The
  environment comes first, then the configuration files, then the recipe's default. Values that
  disagree are refused. Exit codes: 0, 1 refused, 2 usage.
- `platform-image/recipes-security/xkmsd/files/xkmsd-build.sh SRCDIR OUTFILE VERSION COMMIT` builds xkmsd.
- `scripts/platform-image-layers.sh` and `scripts/platform-image-effective.sh` are read by other scripts and are not
  commands.

## Variables for the tests only

Do not set these in a real run. The tests use them to replace an input.

| Variable | Used by |
|---|---|
| `PLATFORM_IMAGE_FETCH` | `platform-image`, `platform-image-parse` |
| `HOSTTOOLS_CURL`, `HOSTTOOLS_APT_GET`, `HOSTTOOLS_DPKG`, `HOSTTOOLS_BUILDTOOLS_URL`, `HOSTTOOLS_BUILDTOOLS_SHA256` | `platform-image-hosttools` |
| `PLATFORM_IMAGE_BBLAYERS_TEMPLATE`, `PLATFORM_IMAGE_REPO_DIR` | `platform-image-layer-check` |
| `PLATFORM_IMAGE_AUDIT_WKS` | `platform-image-audit` |
| `PI_SD_FIXTURE_ROOT`, `PI_SD_FIXTURE_BUSY` | `platform-image-write-sd` |
| `PI_TARGET_RECIPE` | `platform-image-target-check` |
| `XKMSD_NETFACE_BIN_DIR`, `XKMSD_NETFACE_BURNIN`, `XKMSD_NETFACE_ISOLATE`, `XKMSD_NETFACE_WORK` | `platform-image-xkmsd-netface` |

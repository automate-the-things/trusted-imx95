# secure-world — commands

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

The `make` targets and scripts of the secure world. What the build does is in [build.md](build.md); what the board
check decides is in [board-check.md](board-check.md).

Every command here runs on a host, except the capture script, which reads a booted board. None writes a fuse, the RPMB
key or a boot medium. Run the examples from the root of the checkout.

## Make targets

`make` itself exits 2 when a recipe fails, whatever code the script returned.

| Target | What it does | Variables |
|---|---|---|
| `secure-world` | Builds `bl31.bin` and `tee.bin` twice and publishes them only if both builds are identical. Needs the network | `SW_LOCK`, `SW_WORK`, `SW_OUT`, `SW_CACHE` |
| `secure-world-check-lock` | The offline checks of the lock file and what depends on it. Builds nothing | `SW_LOCK` |
| `integration-test-secure-world` | Drives the two targets above on a fixture copy of the repository, offline | none |
| `secure-world-board-check` | Checks one unpacked board capture | `SW_CAPTURE` (required) |
| `platform-image-dt-check` | Checks every `*.dtb` of an image's deploy directory, and optionally the kernel configuration | `DEPLOY` (required), `KCONFIG` |
| `sw-image` | Prints the tag of the `secure-world` build image, derived from its inputs | none |
| `sw-ref` | Prints the image to run: the tag, or in a trusted CI run the recorded image ID | `SW_ID_FILE` |
| `docker-build-sw` | Builds the image if the Docker daemon lacks its tag. A trusted CI run always rebuilds without the cache and records the ID | `SW_ID_FILE`, `APT_PROXY` |

A trusted CI run is one where `GITHUB_EVENT_NAME` is set and is neither `pull_request` nor `pull_request_target`.

| Variable | Default |
|---|---|
| `SW_BASE` | `$XDG_CACHE_HOME/trusted-imx95/secure-world`, or the same under `~/.cache` |
| `SW_WORK` | `$(SW_BASE)/work`; recreated on every run |
| `SW_OUT` | `.secure-world/out` in the checkout |
| `SW_CACHE` | `$(SW_BASE)/cache` |
| `SW_LOCK` | `secure-world/bsp.lock` in the checkout |
| `SW_CAPTURE` | none; the target fails when it is unset |
| `DEPLOY` | none; the target fails when it is unset |
| `KCONFIG` | none; without it the kernel configuration is not checked |
| `SW_ID_FILE` | `$RUNNER_TEMP/secure-world-image.id`; empty without `RUNNER_TEMP`. A trusted CI run needs it |
| `APT_PROXY` | empty, no proxy. It reaches the image build only as a BuildKit secret |

```sh
make secure-world-check-lock
make secure-world SW_OUT=/path/to/out
make secure-world-board-check SW_CAPTURE=cap/secure-world-capture
make platform-image-dt-check DEPLOY=/path/to/deploy KCONFIG=/path/to/.config
make docker-build-sw && make sw-ref
```

## Build

### `scripts/secure-world-build.sh`

| Flag | Default | Meaning |
|---|---|---|
| `--lock FILE` | `secure-world/bsp.lock` | The pins |
| `--grants FILE` | `system-manager/ap-s-grants.txt` | The System Manager grants the secure window must equal |
| `--container FILE` | `scripts/ahab/boot-image.yaml` | The boot container whose load addresses must match |
| `--work DIR` | as `SW_WORK` | Sources and build trees. A non-empty directory the script did not make is refused |
| `--out DIR` | `.secure-world/out` | Where the artefacts go |
| `--cache DIR` | as `SW_CACHE` | The toolchain and the wheels |
| `--jobs N` | `nproc`, or 4 | Parallel jobs; a positive number |
| `--check-lock` | off | Run the offline checks and stop |
| `-h`, `--help` | | Print the usage |

| Environment | Meaning |
|---|---|
| `XDG_CACHE_HOME`, `HOME` | Place the default work and cache directories. `HOME` must be set when `XDG_CACHE_HOME` is not |
| `SOURCE_DATE_EPOCH` | A number of seconds; default the pinned OP-TEE commit's committer time |
| `TRUSTED_IMX95_FTPM_NV` | `reefs` or `rpmb`; see [`ftpm-nv-select.sh`](#scriptsftpm-nv-selectsh) |
| `PLATFORM_IMAGE_DIR` | The platform image's build area, whose `build/conf` is read for the same selection. Default `trusted-imx95/platform-image` under `XDG_CACHE_HOME` or `~/.cache` |

Exit 0 on success, 1 on any refusal or failure, an unknown argument included.

```sh
scripts/secure-world-build.sh --check-lock
scripts/secure-world-build.sh --work /path/to/work --out /path/to/out --jobs 8
```

### `scripts/ftpm-nv-select.sh`

Finds the one fTPM NV selection. Other scripts source it; run directly it takes `<root> <build conf dir>`. It reads the
environment, `platform-image/conf/local.conf.template` and the build directory's `conf/*.conf`, then falls back to the
recipe's default, `reefs`. Places that disagree are refused.

Exit 0; 1 on a refusal; 2 on a usage error.

```sh
bash scripts/ftpm-nv-select.sh . /path/to/build/conf
```

## Board check

### `scripts/secure-world-board-capture.sh`

Runs on the board, reads only, and writes one tar stream to standard output. It refuses to write to a terminal.

| Flag | Default | Meaning |
|---|---|---|
| `--root DIR` | `/` | Prefix of the paths it reads, the mount table included. Not a prefix for `--work` and `--tee-storage`, which are used as given |
| `--work DIR` | `/run` | Working directory; must be on tmpfs |
| `--ta` | off | Also query the PKCS#11 and fTPM trusted applications. Refused unless the storage directory is on tmpfs and the build record says `ftpm-nv: reefs` |
| `--tee-storage DIR` | `/data/tee` | tee-supplicant's storage directory |
| `--build-info FILE` | none | The booted build's `build-info.txt`, read under `--root`; required with `--ta` |

Exit 0 on a capture; 1 when the final `tar` fails; 2 on a usage error or a refusal.

```sh
secure-world-board-capture.sh > capture.tar
```

### `scripts/secure-world-board-check.sh`

`[--lock FILE] <capture dir>`; `--lock` defaults to `secure-world/bsp.lock`. The directory must hold `boot.log`,
`runtime.txt`, `dmesg.txt`, `cmdline`, `config.gz`, `fdt` and `devicetree/`; `build-info.txt` is optional.

Exit 0 with no FAIL; 1 with one; 2 on a usage error or a missing or malformed input.

```sh
scripts/secure-world-board-check.sh cap/secure-world-capture
```

### `scripts/secure-world-bootlog-check.py`

| Flag | Default | Meaning |
|---|---|---|
| `--log FILE` | required | The console log of one boot |
| `--lock FILE` | `secure-world/bsp.lock`, relative to the current directory | The pins |
| `--runtime FILE` | none | The runtime transcript |
| `--driver-only` | off | Check only the Linux driver's lines. Not with `--runtime` |

Exit 0 with no FAIL; 1 with one; 2 on a usage error or an unreadable input.

```sh
python3 scripts/secure-world-bootlog-check.py --log boot.log --runtime runtime.txt
```

## Device tree and DMA checks

### `scripts/dtb-secure-window-check.py`

Checks that Linux cannot use the secure window ([linux-reservations.md](linux-reservations.md)). Give one of `--dtb`
and `--dt-dir`.

| Flag | Default | Meaning |
|---|---|---|
| `--dtb FILE` | | A device tree blob, FDT version 17 |
| `--dt-dir DIR` | | A tree laid out as `/sys/firmware/devicetree/base` |
| `--lock FILE` | `secure-world/bsp.lock` | Where the window is read |
| `--window BASE-END` | the lock's | The window, `END` inclusive |
| `--stage built\|live` | `built` | A built blob, or the tree of a booted board |
| `--require-coverage` | off | FAIL a tree that does not keep the whole window from Linux |
| `--board-fit BUILD_INFO` | none | Compare the tree with the `optee-board:` line instead of running the window check. Prints no SUMMARY line |

Exit 0 with no FAIL; 1 with one; 2 on a usage error or an unreadable input.

```sh
python3 scripts/dtb-secure-window-check.py --dtb board.dtb --require-coverage
```

### `scripts/dma-posture-check.py`

Checks the SMMU in front of the DMA masters ([dma-posture.md](dma-posture.md)). Give at least one input.

| Flag | Meaning |
|---|---|
| `--dt-dir DIR` or `--dtb FILE` | The device tree |
| `--cmdline FILE` or `--cmdline-string S` | The kernel command line |
| `--kconfig FILE` | The kernel `.config` |
| `--open-function PATH` | Report this node's missing `iommu-map` entry as open, not as FAIL. An absolute node path; repeatable. A path that names no node is a FAIL. Needs a device tree |
| `--list-masters` | Print the table of DMA masters and exit |

Exit 0 with no FAIL; 1 with one; 2 on a usage error or an unreadable input.

```sh
python3 scripts/dma-posture-check.py --dtb board.dtb --kconfig .config
```

### `scripts/platform-image-dt-check.sh`

Runs both checkers above over an image: `[--kconfig FILE] DEPLOY_DIR`, or `--kconfig-only FILE`; `-h` prints the usage.
The environment variable `PLATFORM_IMAGE_DT_OPEN_FINDINGS` names the list of open findings, by default
`platform-image/dt-open-findings.txt`.

Exit 0 on a pass; 1 on a FAIL or a directory with no `*.dtb`; 2 on a usage error, an unreadable input or a malformed
list.

```sh
scripts/platform-image-dt-check.sh --kconfig /path/to/.config /path/to/deploy
```

## Source checks

### `scripts/tfa-posture-check.py`

Judges the BL31 build settings ([tfa-posture.md](tfa-posture.md)). Give one of `--tree` and `--make-db`.

| Flag | Default | Meaning |
|---|---|---|
| `--tree DIR` | | An `imx-atf` source tree, read by the script's own makefile resolver |
| `--make-db FILE` | | The output of `make -p -n` for the BL31 make line |
| `--lock FILE` | `secure-world/bsp.lock` | The pins |
| `--set VAR=VALUE` | none | A make variable; repeatable. With `--tree` only |
| `--strict` | off | Exit 1 when a setting is open or unknown. With `--tree` only |
| `--list-files` | off | Also list the makefiles read. With `--tree` only |
| `--open NAME` | none | Accept this setting as open; repeatable. Only a setting the checker has a closing value for, else exit 2. With `--make-db` only |

With `--make-db`: exit 0 when every setting is met or open by name, 1 when one is not. With `--tree`: exit 0, or 1 only
with `--strict`. Both: 2 on a usage error or an unreadable input.

```sh
python3 scripts/tfa-posture-check.py --tree /path/to/imx-atf --strict
```

### `scripts/optee-cve-check.py`

Looks for the fixes of known CVEs in an OP-TEE tree ([optee-cves.md](optee-cves.md)).

| Flag | Default | Meaning |
|---|---|---|
| `--tree DIR` | required | An `imx-optee-os` source tree |
| `--table FILE` | `secure-world/optee-cves.txt` | The CVEs and their marks |
| `--strict` | off | Exit 1 when a CVE is open or unread |

Exit 0; 1 only with `--strict`; 2 on a usage error or an unreadable input.

```sh
python3 scripts/optee-cve-check.py --tree /path/to/imx-optee-os
```

### `scripts/bsp-recipe-pins-check.py`

Compares the platform image's pins with the vendor recipes ([recipe-pins.md](recipe-pins.md)). Give exactly one of
`--meta-imx` and `--tree-only`.

| Flag | Default | Meaning |
|---|---|---|
| `--meta-imx DIR` | | A `meta-imx` checkout or export at the pinned commit |
| `--tree-only` | | Only the checks inside this repository |
| `--root DIR` | this repository | The repository to check |
| `--meta-imx-commit SHA` | none | The 40-hex commit `DIR` is at. FAIL when it is not the lock's `META_IMX_COMMIT`, or not the HEAD of `DIR` when `DIR` is a git tree. Without it the commit is only printed. Needs `--meta-imx` |

Exit 0 with no FAIL; 1 with one; 2 on a usage error or an unreadable input.

```sh
python3 scripts/bsp-recipe-pins-check.py --tree-only
```

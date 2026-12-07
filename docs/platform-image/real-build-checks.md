# Platform image: the checkers on a real build

> **Status: provisional, pending #14.** This records one run of the image checkers on the outputs of a real
> `--repro` build (the eleventh `--repro` build, the first whose outputs the checkers read). It decides nothing; the
> findings below are open unless a line says what closed them. Refs #204.

## The build

| Item | Value |
|------|-------|
| Checkout | `456b8f81f8885a1687e32b4dffacce63fcaacd07`, both builds, `platform_image_dirty=no` |
| Pins | `platform-image/manifest.lock`, manifest commit `0c44ab18abe471b4326037b61893f4e69b6fc182` |
| Machine, distro, target | `imx95-19x19-lpddr5-frdm-pro`, `trusted-imx95`, `trusted-imx95-image` |
| `SOURCE_DATE_EPOCH` | `1302044400` |
| Build stamps | A: the build date (`20261204181056`); B: `PLATFORM_IMAGE_REPRO_STAMP=20380119031407` |
| Work removal | `rm_work`, passed through the environment (below); no change to the build configuration |
| Fetch | Not independent for `linux-imx`: build B's download cache was seeded with build A's completed `linux-imx` clone (finding 3 below); the fetcher checks it against the pinned revision. |
| Build time | A: 5928 s; B: 1304 s (see [Build B](#build-b)) |

Command (on a build host set up with `make platform-image-hosttools` and its `env.sh` sourced, `<w>` a work directory
outside the clone):

```sh
INHERIT="rm_work" BB_ENV_PASSTHROUGH_ADDITIONS="INHERIT" \
  PLATFORM_IMAGE_OUT=<w>/out scripts/platform-image-build.sh --repro <w>/build
```

`platform-image-build.sh` adds to `BB_ENV_PASSTHROUGH_ADDITIONS` rather than replacing it, so `INHERIT` reaches
bitbake and the tree stays clean; a `site.conf` would make it dirty.

### Build B

Build B (`<w>/build.repro-b`, its own `SSTATE_DIR`) failed in its first run on a fetch (finding 3), after most of
its tasks had run. It was then run alone, as the `--repro` loop runs it, and the two outputs compared by hand with the
loop's compare step:

```sh
PLATFORM_IMAGE_REPRO_STAMP=20380119031407 SSTATE_DIR=<w>/build.repro-b/sstate-cache \
  PLATFORM_IMAGE_OUT=<w>/out.repro-b scripts/platform-image-build.sh <w>/build.repro-b
scripts/platform-image-repro-compare.sh <w>/out.repro-a <w>/out.repro-b
```

The second run reused the shared state its first run had written to its own cache (4871 of 5184 tasks), hence its
shorter time; nothing of build A's state was used. The compare reports `OK, 7 artefacts identical`.

### Outputs

`SHA256SUMS` of `<w>/out.repro-a` and `<w>/out.repro-b`. File stem
`trusted-imx95-image-imx95-19x19-lpddr5-frdm-pro.rootfs-<stamp>`:

| File | Build A | Build B |
|------|---------|---------|
| `.manifest` | `7c58322f3ed0a182ac2104a6813cc282ccfcc98f2685b900505fd95b9f0ca826` | same |
| `.spdx.json` | `006c1717e0116c31dcd7fb9e98a3d6e31650f6d6a4018b0f0894db3d681a775b` | `5c1d54834d95a80eccd1f274f1d688da85f508d323dc6a9bc647a3fced65669d` |
| `.tar` | `e3865a8d6e4e24a10af9cc5cc0951047f89a008aff58463aac7af19031daa45b` | same |
| `.tar.zst` | `35ee956fd12057862445a59fe3a5f76445b3ba4b61e5a2e26e37d89540dee3bf` | same |
| `.wic` | `fb1a30bb0775c02854048ff401201631ca792150c932e3a0a772962fd75a0c6a` | same |
| `.wic.bmap` | `d073cc09cd3e4745e36f411dc86b55cfdf3ad3c64b86f0ae6fa829aaed304b26` | same |
| `.wic.zst` | `89aeece1e9ca2e825ea3897664a62976687eb8e7cae85fec9089542ba9df9c90` | same |

The SBOM files differ byte for byte and are equal after the compare step's normalisation (blank-node numbering,
list order and per-build task hashes; see the header of `scripts/platform-image-repro-compare.sh`).

## Checks on each build

`<out>` is `<w>/out.repro-a` or `<w>/out.repro-b`, `<stem>` that build's file stem. Both builds gave the same result
on every check.

| Check | Command | Result |
|-------|---------|--------|
| Published outputs | `make platform-image-verify OUT=<out>` | PASS: 7 artefacts, pins match |
| Rootfs audit | `python3 scripts/platform-image-rootfs-audit.py --tar <out>/<stem>.tar --profile production --repo .` | FAIL: setuid files only (finding 1) |
| SBOM | `python3 scripts/platform-image-sbom-check.py --out <out>` | PASS after the fix in finding 2: 98 manifest packages, all in the SBOM, all with a declared licence |
| wic layout | `python3 scripts/platform-image-wic-layout.py check --wic <out>/<stem>.wic --wks platform-image/files/wic/trusted-imx95.wks.in --var IMX_BOOT_SEEK=32 --uboot-size 3197992 --env-offset 0x700000 --env-size 0x4000` | PASS |

`--uboot-size` is the size of the deploy directory's `imx-boot.tagged` (3197992 bytes in both builds). The wic layout
check reports four GPT entries, in 512-byte sectors:

| Entry | Name | Start | Sectors |
|-------|------|-------|---------|
| 1 | `boot` | 16384 | 524288 |
| 2 | `root` | 540672 | 2097152 |
| 3 | `xkms-state` | 2637824 | 524288 |
| 4 | `tee-data` | 3162112 | 131072 |

## Reproducibility check

`<d>` is `build/tmp/deploy/images/imx95-19x19-lpddr5-frdm-pro`:

```sh
make platform-image-repro-check REPRO_A=<w>/build.repro-a/<d> REPRO_B=<w>/build.repro-b/<d>
```

At this run the check needed `sfdisk` (finding 4, since fixed) and, for the compressed images, `zstd` on `PATH`. The
hosttools `env.sh` provides `zstd` but not `sfdisk`. This run used the `sfdisk` that the build itself produced
(util-linux-native, from the build's `tmp/sysroots-components`, with util-linux-native's and ncurses-native's `usr/lib` on `LD_LIBRARY_PATH`).

Result after the fix in finding 5: exit 0, `all artefacts match`, 27 lines `OK`:

| Artefact | SHA-256 (both builds) |
|----------|-----------------------|
| `optee-ftpm/bc50d971-d4c9-42c4-82cb-343fb7f37896.stripped.elf` | `2d88c0e97c49ffa44193f25b13cb59cf90088b610109d1b7e3b62aba72e14667` |
| `tee.bin` | `8066a75d557ec2665cf6005fbc5c6556047a33c1d6fe3d67b934cb234e1e56fe` |
| `Image` | `4d8752982f2d0938ac4125c8e2e182ea8c5c83afd3569e1fe49b59f1f8dda801` |
| `imx95-19x19-frdm-pro.dtb` | `38206590c64ec3ed3ddde090c344afc0987c353ef12ddb348011423e95282982` |
| wic partition `boot` | `275161b6fcd490c1552fff0af3aa12e3787a609757262703cb68eb5ecbb8e81a` |
| wic partition `tee-data` | `2be8b2b0e9c45fca116740852f8265c26d3d2efee47f004c043759f28963005c` |
| rootfs members (digest of the member list) | `4f09d4d5d1b3c1f5c10a854d70a71d0071ba4c6c458a917afdc99870eb8a2715` |

The other 20 `OK` lines are the wic GPT entries (names, starts, sizes), the second undated name of that device
tree (`imx95-19x19-frdm-pro-imx95-19x19-lpddr5-frdm-pro.dtb`), and the board's nine other device trees, each under its
two undated names. The root partition and the `.wic` digest are not compared by this check (the root
file system is compared from the rootfs archive); the two `.wic` files are byte-identical in the table above.

## Findings

1. **Setuid files in the production rootfs (open).** The rootfs audit fails check a on seven mode-4755 files in both
   builds: `/usr/bin/busybox.suid`, `/usr/bin/mount.util-linux`, `/usr/bin/umount.util-linux`,
   `/usr/bin/newgrp.shadow`, `/usr/bin/su.shadow`, `/usr/libexec/dbus-daemon-launch-helper` (group 999) and
   `/usr/sbin/unix_chkpwd`. The audit's setuid allowlist is empty on purpose; each file is either removed by an image
   recipe change or allowed by the owner's decision (#14). The check stays as it is.
2. **SBOM versions of git recipes (fixed).** For a recipe whose `PV` holds a `+` (for example glibc `2.43+git`), the
   package manifest carries `PKGV`, which OE-core extends with bitbake's revision string (`2.43+git0+e9517114ac`:
   the AUTOINC count, 0 without a PR server, then the first ten characters of each `SRCREV`), while the SBOM keeps `PV`.
   Sources: OE-core `5d1aa5c` `meta/classes-global/package.bbclass` (`package_setup_pkgv`), bitbake `acfe02f`
   `lib/bb/fetch2/__init__.py` (`get_pkgv_string`). The SBOM check now accepts exactly that suffix, and only when each
   revision starts a commit the SBOM records in a `git+<url>@<commit>` download location of the package's own source;
   every other version difference still fails. The package's own source is read on one directed path: the
   `build_Build` that `hasOutput` the package, then the elements that build `hasInput`. The check follows no other
   relationship, so an input two recipe builds share does not give one package the other's commit. That path is
   tested against fixtures only; it has not yet run on a real image SBOM.
3. **A fetch that fails part-way leaves the second build without a resume (closed).** Build B's `linux-imx` clone failed
   (`early EOF`). Re-running build B alone was refused by the fetch step because Python left `__pycache__` directories
   in the `bitbake` and `openembedded-core` checkouts; the refusal names the fix (remove the layer directories and fetch
   again), which worked. Build B's download cache was seeded with build A's completed `linux-imx` clone; the fetcher
   checks it against the pinned revision. `scripts/platform-image-build.sh` and `scripts/platform-image-parse.sh` now
   remove, before the fetch, every file under a `__pycache__` directory of a layer checkout that git reports as ignored
   and untracked, and fail closed on any other.
4. **`sfdisk` is not in the host tools (fixed).** `make platform-image-repro-check` refused to run without `sfdisk`,
   which `make platform-image-hosttools` does not provide (see [Reproducibility check](#reproducibility-check)). The
   check now reads each image's GPT with `scripts/platform-image-wic-layout.py entries`, the repository's own GPT
   reader, and no longer needs `sfdisk`; it has not yet run on a real build.
5. **Dated device-tree copies (fixed).** A deploy directory holds each device tree under two undated names that link
   to a dated copy whose name ends in the build's date stamp (OE-core `kernel-artifact-names.bbclass`,
   `IMAGE_VERSION_SUFFIX`), so the dated names never match between two builds and the repro check failed on them. It
   now compares the dated copies through their undated names; a dated copy that no undated name links to still fails.
6. **xkmsd smoke test (open, outside this run).** `make integration-test-platform-image` runs every
   `test/platform_image*_test.sh` to a pass, then fails in `make platform-image-xkmsd-smoke`: xkmsd at the pinned
   go-xkms revision exits with status 143 (the signal's default action, no shutdown) when it gets SIGTERM while
   sealed, three runs out of three. This run changes neither the smoke test nor the pin.

Both build trees were removed after these results were recorded.

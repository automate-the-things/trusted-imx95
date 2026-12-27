# Platform image: the checkers on a real build

> **Status: REFERENCE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Provisional. Records three real `--repro` builds and what the image checkers said about their outputs. It decides nothing.

Results and digests are those of the commit each run names, not of the current tree. Each finding below says whether
it is closed.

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

## The debug image on a real build

Two debug runs are recorded. The first, below up to
[A second run, with the imx-test fix](#a-second-run-with-the-imx-test-fix), is the run in which builds A and B
differed (finding 7); the tables and results under it are that first run's only.

The first debug run: a second `--repro` build, with the debug image, run as the operator runs it: on a host set up by
`make platform-image-hosttools` alone, with `rm_work` passed through the environment as above:

```sh
INHERIT="rm_work" BB_ENV_PASSTHROUGH_ADDITIONS="INHERIT" make platform-image ARGS=--repro PI_DEBUG=1
make platform-image-audit OUT=.platform-image/out.repro-a
make platform-image-audit OUT=.platform-image/out.repro-b
```

| Item | Value |
|------|-------|
| Checkout | `56a852b49f2ee00bfd3ba47c8b14753999cef98d`, both builds |
| Build stamps | A: the build date (`20261207150336`); B: `20380119031407` |
| Images | `trusted-imx95-image` and `trusted-imx95-image-debug`, both in each output directory (17 artefacts) |
| `--repro` result | `not reproducible`, nothing published: the debug image's archive differs (finding 7) |

The first build of this checkout stopped in `imx-system-manager:do_patch` (finding 9).

### Outputs of the first debug run

`SHA256SUMS` of both output directories of the first debug run. File stems `trusted-imx95-image-imx95-19x19-lpddr5-frdm-pro.rootfs-<stamp>`
(production) and `trusted-imx95-image-debug-imx95-19x19-lpddr5-frdm-pro.rootfs-<stamp>` (debug):

| File | Build A | Build B |
|------|---------|---------|
| production `.manifest` | `7c58322f3ed0a182ac2104a6813cc282ccfcc98f2685b900505fd95b9f0ca826` | same |
| production `.spdx.json` | `0021600148603042eea8d72fab2507d7ca0918faca9c0a8b150719524e4a6de0` | `b8a3cbf887ae44463f6a836ca2d363c8f1cecabd2c56ce0676ab09bc7cb78054` |
| production `.tar` | `e75311ace0491d1540cc19815ed66a20742e5e8f2280a8b473f8d2bfcf2adc7e` | same |
| production `.tar.zst` | `9af15483bc99b0f257c2eca622b72c5b292dba90d3e9bb464a2eb725f36297ee` | same |
| production `.wic` | `52cca52662cfec2437edfba37bd6d685d3bd29b85043879ce3d5e1332b5860ea` | same |
| production `.wic.bmap` | `050a11d27392f2755709829c5e667649e3fcf75f46cf2213ecf8bd1fd09504a4` | same |
| production `.wic.zst` | `4f2f27fd038342848cd4921c9100504307f695b03a9d0bb48d28f95ff19c522b` | same |
| debug `.manifest` | `8363a2df209e39e54ba93c78d8280fa5e515f9f9d709915aca7e48dbd6f99dd4` | same |
| debug `.spdx.json` | `a1366dfefb8386f8aca05b99e5505871e0f1bad57c2ad96f4fd76912d3e46dda` | `59d4c4be02a33b89e01ba6a26af5338f740eda14439d2b92f7bd6f55be90b0e9` |
| debug `.tar` | `e995477b8b781c8b7a3e3d4163cef2f12575bd290b8fe55e707464a49287475e` | `85eb31f8f31bd715c7a98f374a8728efbb579f29791f2737819bd95e7c37a687` |
| debug `.tar.zst` | `63f4801f20239b0f13dcdd10d59d1c4be8edb880a275dde43e56e17f1b00171f` | `fae3fb45e0ad8708281fe5cc346eb2a64e5b4ac1c792dfa29677ca02dee2c2a2` |
| debug `.wic` | `02a7a04993f6e2fdd4608dfc058009523d6a4a58f59211eb590ed2dadba8fc8b` | `22c5fececf021ea5be9fee309cd4fd238a23c62fb89a0a7eef100524099541e4` |
| debug `.wic.bmap` | `e37b03fb537f13916021d00a253adaa10b3f129bda38aed454b7de4d40b59da1` | `cc0013b63323ee092b314cae5a5151170a4251a085ec5d07e9a1c6680ff7bc6b` |
| debug `.wic.zst` | `dce5f75c419396bd40ba364e8c774795a430fa8ea6b33c31f7d42c8f04c76965` | `83c8614915165cd1901c4aff4331ab565b481b76ae10e22456bd39b428415edb` |

The boot files in both deploy directories (`build/tmp/deploy/images/imx95-19x19-lpddr5-frdm-pro`):

| File | SHA-256 (both builds) |
|------|-----------------------|
| `imx-boot.tagged` | `1a84483698b5552b77d5715b2f1d69d81329197dc5f49be461d25b9457cf4ff6` |
| `Image` | `4d8752982f2d0938ac4125c8e2e182ea8c5c83afd3569e1fe49b59f1f8dda801` |
| `imx95-19x19-frdm-pro.dtb` | `38206590c64ec3ed3ddde090c344afc0987c353ef12ddb348011423e95282982` |

### Against the first run

The production image is reproducible again (A and B equal on every file but the SBOM, which the compare step
normalises). Its manifest, `Image` and device tree equal the first run's; its archive and images do not, as the checkout
moved from `456b8f81` (the System Manager patches added since change `imx-boot`, which the first run did not record). The
production audit gives the first run's result: FAIL on the same seven setuid files (finding 1) and nothing else.

### Checks on the debug image, first run

`make platform-image-audit` fails on both output directories (the script exits 1, `make` 2). Its only FAIL lines are the seven setuid files of
finding 1, once per image (production profile for the production image, `--profile debug` for the debug image):
the same seven paths, modes and owners in both. The image recipe has since cleared their bits (finding 1); the setuid
allowlist stays empty. Every other check passes:

| Check | Debug image result |
|-------|--------------------|
| Rootfs audit, `--profile debug` | 6030 members. FAIL: the seven setuid files only. PASS: accounts (24, no empty password, no second uid 0), private keys (3300 text files), world-writable, ownership, no OpenSSH server, units (72 enabled, 0 drop-ins, `xkmsd.service` installed and not enabled), xkmsd paths (7, writable by root only). INFO: root's login shell `/bin/sh`; the debug tools the profile allows (shells, `/unit_tests` from imx-test, gdb, gdbserver, opkg, strace, the tpm2 tools) |
| wic layout | PASS |
| SBOM | PASS: 149 manifest packages, all in the SBOM, all with a declared licence (production: 98) |

The audit requires a locked root password in the production profile only. In the debug profile a usable root password is
an `INFO` line, not a `FAIL`, and this run recorded no such line.

At this checkout the debug image had no ssh server and did not start xkmsd. It has both now
([build.md](build.md#reaching-the-debug-image)), and no audit of a debug image built since is recorded.

### Reproducibility check of the first debug run

`make platform-image-repro-check` on the two deploy directories fails (the script exits 1, `make` 2): every device tree, `Image`, `tee.bin` and
the fTPM TA match (23 lines `OK`), and the wic and rootfs steps stop on `not exactly one image` (finding 8, since
fixed).

### A second run, with the imx-test fix

A full debug `--repro` build with the fix of finding 7 in the tree:

```sh
make platform-image PI_DEBUG=1 ARGS=--repro
```

| Item | Value |
|------|-------|
| Checkout | `497071255f7bc86eb641a641504c00857cbe31f0`, the same tree as `b21cdffa` on `main` |
| `rm_work` | not passed. It can be passed through the environment, as in [The build](#the-build); an extra file in `conf/` is refused without `ALLOW_DIRTY=1` |
| Tasks | 5268 per build, all succeeded |
| `--repro` result | `platform-image-repro: OK, 17 artefacts identical`; the build published |

Builds A and B are identical for both images:

| File | `trusted-imx95-image` (A = B) | `trusted-imx95-image-debug` (A = B) |
|------|-------------------------------|-------------------------------------|
| `.wic` | `52cca52662cfec2437edfba37bd6d685d3bd29b85043879ce3d5e1332b5860ea` | `7258101346837c2d435ba8427eb778caa7dadcdcdc0f91607ecc22b408ecc70a` |
| rootfs `.tar` | `e75311ace0491d1540cc19815ed66a20742e5e8f2280a8b473f8d2bfcf2adc7e` | `6707498dc7c85ec7ac350c779c9937c4da6d5c51bbb85c34f5a361919780e20a` |

The kernel `Image`, taken from each image's boot FAT partition with `mcopy`, is the same in both images:
`4d8752982f2d0938ac4125c8e2e182ea8c5c83afd3569e1fe49b59f1f8dda801`.

Every production digest recorded under [Outputs of the first debug run](#outputs-of-the-first-debug-run) matched
this build: `.wic`, `.tar`, `.tar.zst`, `.manifest`, `.wic.bmap`, `.wic.zst`, `Image`, `imx-boot.tagged` and the
device tree. Of the debug digests, only the debug `.manifest` is unchanged from the first run. The debug `.tar.zst`,
`.wic.bmap`, `.wic.zst` and `.spdx.json` digests of this run were not recorded; the first run's values in that table
are not this run's.

No build-directory path is left in either rootfs: every file of both rootfs archives (4490 in the debug image, 2230
in the production image, including the 227 `/unit_tests` entries) was scanned for the `<build dir>` prefix and four
related strings, with 0 matches.

`make platform-image-repro-check` on the two deploy directories, at this tree, exits 2: the kernel, the
device trees, `tee.bin` and the fTPM TA are `OK`, and the wic and rootfs steps stop on `not exactly one image`
(finding 8, since fixed).

## Findings

1. **Setuid files in the production rootfs (closed).** The rootfs audit failed check a on seven mode-4755 files in both
   builds: `/usr/bin/busybox.suid`, `/usr/bin/mount.util-linux`, `/usr/bin/umount.util-linux`,
   `/usr/bin/newgrp.shadow`, `/usr/bin/su.shadow`, `/usr/libexec/dbus-daemon-launch-helper` (group 999) and
   `/usr/sbin/unix_chkpwd`. The boot needs none of them. `trusted-imx95-image.bb` now clears the setuid and setgid bits
   of fifteen files for both images: these seven and eight more that a build of later pins carried. The build fails if
   any other file has such a bit. The audit's allowlist stays empty. The reason for each file is in
   [rootfs-audit.md](rootfs-audit.md#the-setuid-and-setgid-allow-list). No audit of an image built since is recorded.
2. **SBOM versions of git recipes (fixed).** For a recipe whose `PV` holds a `+` (for example glibc `2.43+git`), the
   package manifest carries `PKGV`, which OE-core extends with bitbake's revision string (`2.43+git0+e9517114ac`:
   the AUTOINC count, 0 without a PR server, then the first ten characters of each `SRCREV`), while the SBOM keeps `PV`.
   Sources: OE-core `5d1aa5c` `meta/classes-global/package.bbclass` (`package_setup_pkgv`), bitbake `acfe02f`
   `lib/bb/fetch2/__init__.py` (`get_pkgv_string`). The SBOM check now accepts exactly that suffix, and only when each
   revision starts a commit the SBOM records in a `git+<url>@<commit>` download location of the package's own source;
   every other version difference still fails. The package's own source is read on one directed path: the
   `build_Build` that `hasOutput` the package, then the elements that build `hasInput`. The check follows no other
   relationship, so an input two recipe builds share does not give one package the other's commit. That path is
   tested against fixtures, and passed on the real SBOMs of both images in the debug run above.
3. **A fetch that fails part-way leaves the second build without a resume (closed).** Build B's `linux-imx` clone failed
   (`early EOF`). Re-running build B alone was refused by the fetch step because Python left `__pycache__` directories
   in the `bitbake` and `openembedded-core` checkouts; the refusal names the fix (remove the layer directories and fetch
   again), which worked. Build B's download cache was seeded with build A's completed `linux-imx` clone; the fetcher
   checks it against the pinned revision. `scripts/platform-image-build.sh` and `scripts/platform-image-parse.sh` now
   remove, before the fetch, every file under a `__pycache__` directory of a layer checkout that git reports as ignored
   and untracked, and fail closed on any other.
4. **`sfdisk` is not in the host tools (fixed).** `make platform-image-hosttools` does not provide it, and
   `make platform-image-repro-check` does not need it (see [Reproducibility check](#reproducibility-check)): the
   check reads each image's GPT with `scripts/platform-image-wic-layout.py entries`, the repository's own GPT
   reader. No run of that step on a real build is recorded: both debug runs stopped
   before it (finding 8).
5. **Dated device-tree copies (fixed).** A deploy directory holds each device tree under two undated names that link
   to a dated copy whose name ends in the build's date stamp (OE-core `kernel-artifact-names.bbclass`,
   `IMAGE_VERSION_SUFFIX`), so the dated names never match between two builds and the repro check failed on them. It
   now compares the dated copies through their undated names; a dated copy that no undated name links to still fails.
6. **xkmsd smoke test (closed, outside this run).** At the go-xkms revision pinned then, xkmsd exited with status 143
   (the signal's default action, no shutdown) when it got SIGTERM while sealed, three runs out of three, so
   `make platform-image-xkmsd-smoke` failed. With the current pin, `v0.67.0-alpha`, the smoke script's steps pass
   ([xkmsd.md](xkmsd.md#runtime-results-on-v0670-alpha)).
7. **imx-test build-ids carry the build directory (fixed).** The two debug archives have the same members, modes,
   owners, sizes and times; 50 files differ, all under `/unit_tests` (imx-test), and in each only the 20-byte GNU
   build-id differs. imx-test's `do_compile` sets `CFLAGS` to `TOOLCHAIN_OPTIONS` alone and its makefiles compile with
   `-g`, so OE's `DEBUG_PREFIX_MAP` never reaches the compiler: the build directory lands in the debug info, the
   build-id hashes it, and the makefile's strip keeps the build-id. The layer's `imx-test_%.bbappend` now appends
   `DEBUG_PREFIX_MAP` to `LDFLAGS`, which the recipe passes in `CC` on every compile and link; `test/platform_image_test.sh`
   checks the line. With it, `imx-test` alone was rebuilt in both build directories (`bitbake imx-test -c
   package_write_ipk`, each with its own shared-state cache): the build-id of `/unit_tests/SRTC/rtctest.out` was
   `1ced12a2…` in A and `828942ef…` in B before, and is `973c2a65…` in both after; all 190 files of the two rebuilt
   packages are identical. The full debug `--repro` build with the fix then ran, and both images were identical in
   A and B ([A second run, with the imx-test fix](#a-second-run-with-the-imx-test-fix)).
8. **The repro check took one image per deploy directory (fixed).** With `PI_DEBUG=1` a deploy directory holds a
   `.wic` and a rootfs archive for each image, and `make platform-image-repro-check` stopped with `not exactly one image`
   and `rootfs archive: not exactly one`. It now compares each image by name. No run of the fixed check on a real
   debug build is recorded.
9. **Layer patches without `Upstream-Status` (fixed).** Four System Manager patches had no
   `Upstream-Status` line, and OE-core's patch QA stops `imx-system-manager:do_patch` on that. Each patch now carries a
   subject and `Upstream-Status: Inappropriate [project configuration]` above the diff, `sm.lock` pins the new patch
   digest, and `test/platform_image_test.sh` checks that every patch of the layer has the line.

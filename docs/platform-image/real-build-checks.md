# Platform image: the checkers on a real build

> **Status: provisional, pending #14.** This records one run of the image checkers on the outputs of a real
> `--repro` build (the eleventh `--repro` build, the first whose outputs the checkers read). It decides nothing; the
> findings below are open unless a line says what closed them. Refs #204.

## The build

| Item | Value |
|------|-------|
| Checkout | `456b8f81f8885a1687e32b4dffacce63fcaacd07` (build A; build B: see [Build B](#build-b)) |
| Pins | `platform-image/manifest.lock`, manifest commit `0c44ab18abe471b4326037b61893f4e69b6fc182` |
| Machine, distro, target | `imx95-19x19-lpddr5-frdm-pro`, `trusted-imx95`, `trusted-imx95-image` |
| `SOURCE_DATE_EPOCH` | `1302044400` |
| Work removal | `rm_work`, passed through the environment (below); no change to the build configuration |
| Build A time | 5928 s |

Command (on a build host set up with `make platform-image-hosttools` and its `env.sh` sourced, `<w>` a work directory
outside the clone):

```sh
INHERIT="rm_work" BB_ENV_PASSTHROUGH_ADDITIONS="INHERIT" \
  PLATFORM_IMAGE_OUT=<w>/out scripts/platform-image-build.sh --repro <w>/build
```

`platform-image-build.sh` adds to `BB_ENV_PASSTHROUGH_ADDITIONS` rather than replacing it, so `INHERIT` reaches
bitbake and the tree stays clean (`platform_image_dirty=no`); a `site.conf` would make it dirty.

### Build A outputs

`SHA256SUMS` of `<w>/out.repro-a` (file stem `trusted-imx95-image-imx95-19x19-lpddr5-frdm-pro.rootfs-20261204181056`):

| File | SHA-256 |
|------|---------|
| `.manifest` | `7c58322f3ed0a182ac2104a6813cc282ccfcc98f2685b900505fd95b9f0ca826` |
| `.spdx.json` | `006c1717e0116c31dcd7fb9e98a3d6e31650f6d6a4018b0f0894db3d681a775b` |
| `.tar` | `e3865a8d6e4e24a10af9cc5cc0951047f89a008aff58463aac7af19031daa45b` |
| `.tar.zst` | `35ee956fd12057862445a59fe3a5f76445b3ba4b61e5a2e26e37d89540dee3bf` |
| `.wic` | `fb1a30bb0775c02854048ff401201631ca792150c932e3a0a772962fd75a0c6a` |
| `.wic.bmap` | `d073cc09cd3e4745e36f411dc86b55cfdf3ad3c64b86f0ae6fa829aaed304b26` |
| `.wic.zst` | `89aeece1e9ca2e825ea3897664a62976687eb8e7cae85fec9089542ba9df9c90` |

### Build B

BUILD_B_PLACEHOLDER

## Checks on build A

| Check | Command | Result |
|-------|---------|--------|
| Published outputs | `make platform-image-verify OUT=<w>/out.repro-a` | PASS: 7 artefacts, pins match |
| Rootfs audit | `python3 scripts/platform-image-rootfs-audit.py --tar <stem>.tar --profile production --repo .` | FAIL: setuid files only (finding 1) |
| SBOM | `python3 scripts/platform-image-sbom-check.py --out <w>/out.repro-a` | PASS after the fix in finding 2: 98 manifest packages, all in the SBOM, all with a declared licence |
| wic layout | `python3 scripts/platform-image-wic-layout.py check --wic <stem>.wic --wks platform-image/files/wic/trusted-imx95.wks.in --var IMX_BOOT_SEEK=32 --uboot-size 3197992 --env-offset 0x700000 --env-size 0x4000` | PASS |

`--uboot-size` is the size of the deploy directory's `imx-boot.tagged` (3197992 bytes). The wic layout check reports
four GPT entries, in 512-byte sectors:

| Entry | Name | Start | Sectors |
|-------|------|-------|---------|
| 1 | `boot` | 16384 | 524288 |
| 2 | `root` | 540672 | 2097152 |
| 3 | `xkms-state` | 2637824 | 524288 |
| 4 | `tee-data` | 3162112 | 131072 |

REPRO_PLACEHOLDER

## Findings

1. **Setuid files in the production rootfs (open).** The rootfs audit fails check a on seven mode-4755 files:
   `/usr/bin/busybox.suid`, `/usr/bin/mount.util-linux`, `/usr/bin/umount.util-linux`, `/usr/bin/newgrp.shadow`,
   `/usr/bin/su.shadow`, `/usr/libexec/dbus-daemon-launch-helper` (group 999) and `/usr/sbin/unix_chkpwd`. The audit's
   setuid allowlist is empty on purpose; each file is either removed by an image recipe change or allowed by the
   owner's decision (#14). The check stays as it is.
2. **SBOM versions of git recipes (fixed).** For a recipe whose `PV` holds a `+` (for example glibc `2.43+git`), the
   package manifest carries `PKGV`, which OE-core extends with bitbake's revision string (`2.43+git0+e9517114ac`:
   the AUTOINC count, 0 without a PR server, then the first ten characters of each `SRCREV`), while the SBOM keeps `PV`.
   Sources: OE-core `5d1aa5c` `meta/classes-global/package.bbclass` (`package_setup_pkgv`), bitbake `acfe02f`
   `lib/bb/fetch2/__init__.py` (`get_pkgv_string`). The SBOM check now accepts exactly that suffix, and only when each
   revision starts a commit the SBOM records in a `git+<url>@<commit>` download location; every other version
   difference still fails.
3. **A fetch that fails part-way leaves the second build without a resume.** Build B's `linux-imx` clone failed
   (`early EOF`). Re-running build B alone was refused by the fetch step because Python left `__pycache__` directories
   in the `bitbake` and `openembedded-core` checkouts; the refusal names the fix (remove the layer directories and fetch
   again), which worked. Build B's download cache was seeded with build A's completed `linux-imx` clone; the fetcher
   checks it against the pinned revision.
4. **xkmsd smoke test (open).** `make integration-test-platform-image` runs every `test/platform_image*_test.sh` to a
   pass, then fails in `make platform-image-xkmsd-smoke`: xkmsd at the pinned go-xkms revision exits with status 143
   (the signal's default action, no shutdown) when it gets SIGTERM while sealed, three runs out of three. The smoke
   test and the pin are unchanged by this run.

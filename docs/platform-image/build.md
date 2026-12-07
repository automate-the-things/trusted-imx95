# Platform image build configuration

Every choice here is a provisional default, pending the owner's answer on
#14. The owner has not answered; the defaults are the ones
[build-system-options.md](build-system-options.md) recommends (section 10 and
section 11), written down so the owner can read a working proposal.

## What is in the tree

- `platform-image/manifest.lock`: the pins. NXP's manifest repository at the
  commit tag `lf-6.18.37-2.1.0` peels to, the manifest file
  `imx-6.18.37-2.1.0.xml`, and every project the manifest lists (19 layers),
  each with its repository, path and 40-hex commit. Hashes were read from the
  manifest file, and by `git ls-remote` for the three layers the manifest
  names by tag. None is typed by hand and none is MISSING.
- `platform-image/conf/distro/trusted-imx95.conf`: the headless distro,
  requiring `poky.conf` (NXP's `fsl-imx-fb-minimal` sets an option wrynose
  rejects; see [build-host-check.md](build-host-check.md)), with the display,
  audio and wireless features removed. It signs nothing.
- `platform-image/conf/layer.conf`, `local.conf.template`,
  `bblayers.conf.template`: the layer, and the templates for machine
  `imx95-19x19-lpddr5-frdm-pro`.
- `scripts/platform-image-fetch.sh`, `make platform-image-fetch`: checks the
  layers out into a directory outside the clone and fails when a layer's
  commit differs from the lock. A fetched layer must also be clean: any staged,
  unstaged, untracked or ignored file fails the fetch, so remove the layer
  directory and fetch again. It needs the network, so it is in neither
  `make build` nor `make test`.
- `scripts/platform-image-parse.sh`, `make platform-image-parse`: the metadata
  check, run on a build host (bitbake and the network). It rejects a directory
  inside the clone first and deletes only an ignored, untracked
  `pyshtables.py` of the bitbake checkout and the ignored, untracked files under
  `__pycache__` directories of every layer checkout (else it fails closed). It fetches the pinned
  layers, writes the build directory's conf from the templates, runs
  `bitbake -p`, then `bitbake -e` for `trusted-imx95-image` and
  `trusted-imx95-image-debug`. It checks that the effective `MACHINE` is the
  lock's, `DISTRO` is `local.conf.template`'s, `INIT_MANAGER` is the distro's,
  and that `IMAGE_FEATURES` holds none of `debug-tweaks`, `empty-root-password`,
  `allow-empty-password` or `allow-root-login`. It refuses to overwrite a
  `build/conf/local.conf` or `bblayers.conf` that differs from the templates,
  unless `PLATFORM_IMAGE_PARSE_FORCE=1`. It builds no image.
- `scripts/platform-image-kernel-config.sh`, `make platform-image-kernel-config`:
  the kernel configuration check, run on a build host after the parse check.
  In the same build directory it runs `bitbake linux-imx -c configure`, finds
  the generated `.config` (`B` from `bitbake -e linux-imx`) and checks it
  against `platform-image/kernel-required.txt`, the one table
  `test/platform_image_kernel_test.sh` also checks the fragment against.
  A required `n` holds when the symbol is "is not set" or absent.
- `scripts/platform-image-layer-check.sh`, `make platform-image-layer-check`:
  the layer check, run on a host with the fetched tree (`make platform-image-fetch`;
  no bitbake). It reads the BBLAYERS paths of `platform-image/conf/bblayers.conf.template`
  and fails when a listed layer has no `conf/layer.conf`, when a `LAYERDEPENDS`
  entry names a collection no listed layer provides, or when a layer's
  `LAYERSERIES_COMPAT` lacks a series openembedded-core's `LAYERSERIES_CORENAMES`
  gives. Version constraints (`name:N`) are reported, not enforced. It parses the
  files as text, so it is weaker than bitbake's own parse. Its stub-tree test is
  `test/platform_image_layer_check_test.sh`.

- `scripts/platform-image-hosttools.sh`, `make platform-image-hosttools`: sets
  up a non-root build host in a cache directory: Yocto buildtools-extended 6.0.1
  (checked against its pinned and published sha256, failing closed) and the
  apt-fetched cpio, diffstat, file, gawk and socat, then writes an `env.sh` to
  source before the two targets below. Its stubbed test is
  `test/platform_image_hosttools_test.sh`.

- `scripts/platform-image-verify.sh`, `make platform-image-verify OUT=<dir>`:
  checks a published output directory against `platform-image/manifest.lock`,
  offline, with no bitbake (see "Checking an output directory" below). Its
  stubbed test is `test/platform_image_verify_test.sh`.

The build-host run is recorded in [build-host-check.md](build-host-check.md),
with a "repeat this run" section.

Both build-host targets, `make platform-image-parse` (the metadata check) and
`make platform-image-kernel-config` (the kernel-config check), need bitbake
and the network, and **CI does not run them yet** (provisional, pending a
build-host CI runner). Their stub-driven tests, `test/platform_image_parse_test.sh`
and `test/platform_image_kernel_config_test.sh`, run in `make test`.
- `test/platform_image_test.sh`, in `make test`: offline checks of the lock,
  the machine name, the distro file, the templates against the lock, and the
  absence of root-login relaxations (`debug-tweaks` and the like) in the image
  metadata.

## The #14 questions and the answer assumed

| Question | Assumed (provisional) |
|---|---|
| Q1 build system | (a) Yocto with NXP meta-imx |
| Q2 BSP baseline | (a) manifest imx-6.18.37-2.1.0, every layer at the manifest's commit; the release `system-manager/sm.lock` already pins |
| Q3 distro | (b) our own headless distro, based on poky.conf with the fsl-imx-base settings it needs |
| Q4 signing | (b) AHAB signing a separate step after the build, not inside it |

## The image recipes

Every setting below is a provisional default, pending the owner's answer on
#14 (hardening-survey question 7, recommendation (b)). Files:
`platform-image/recipes-core/images/trusted-imx95-image.bb` (production) and
`trusted-imx95-image-debug.bb` (debug, requires the production one and never
holds production keys). `conf/layer.conf` adds the `recipes-*/*/*.bb` BBFILES
line.

| Setting | Where | Source |
|---|---|---|
| `require recipes-core/images/core-image-minimal.bb` | production image | hardening-survey section 7, question 7 (b) |
| `IMAGE_FEATURES += "read-only-rootfs"` | production image | hardening-survey section 7; verified-boot-survey section 3.6, question 5 (a) (dm-verity comes later) |
| `IMAGE_INSTALL = "packagegroup-core-boot ..."` | production image | hardening-survey section 7 (only what exists today; `firmware-ele-imx` comes from the machine) |
| `SUMMARY` | both images | MISSING: no survey names it |
| `IMAGE_FEATURES += "tools-debug package-management"` | debug image | hardening-survey section 7 for the tools and package manager; no `debug-tweaks`: the login policy is not relaxed in the debug image (provisional, pending #14) |
| `IMAGE_INSTALL:append = " bash gdb strace imx-test"` | debug image | hardening-survey section 7 |
| `INIT_MANAGER = "systemd"` | distro | hardening-survey section 7 (systemd 259.5 on wrynose) |
| `DISTRO_FEATURES:remove`, `DISTRO_FEATURES_OPTED_OUT`, `IMAGE_FEATURES:remove` | distro | hardening-survey section 7 (no display stack or audio); removing bluetooth, wifi, nfc and 3g is MISSING |
| `DISTRO`, `DISTRO_NAME`, `DISTRO_VERSION` | distro | MISSING: naming choices of this layer |
| `BBFILES += recipes-*/*/*.bb` | layer.conf | MISSING: no survey covers it |

Reproducible builds and the SBOM stay at Yocto's defaults
(reproducible-build-survey sections 3 and 4, question 5 (a)): the fallback
`SOURCE_DATE_EPOCH`, the fixed `REPRODUCIBLE_TIMESTAMP_ROOTFS` and `create-spdx`
(SPDX 3.0) are on, and the test fails if any file under `platform-image/` sets
the first two or removes the third.

`make platform-image-repro-check REPRO_A=<deploy dir> REPRO_B=<deploy dir>`
(`scripts/platform-image-repro-check.sh`) compares two builds. On the build
host: build the image twice from clean (separate `TMPDIR`s, same inputs), then
pass the two deploy directories (`tmp/deploy/images/<machine>`). It needs no
network and is not in CI. It compares byte for byte the fTPM TA's stripped ELF,
`tee.bin`, `Image` and the `imx95-19x19-frdm-pro*.dtb` files, and the `.wic`'s
`boot` and `tee-data` partitions (by GPT name) with the GPT entries' names,
starts and sizes; and from the rootfs archive (`IMAGE_FSTYPES += "tar"`,
provisional, added for this check) each member's name, type, mode, owner, link
target and content hash. It does not compare the root partition byte for byte
(whether ext4 is reproducible is unconfirmed; its content is the rootfs
archive's), so not the `.wic` digest either, nor the GPT GUIDs. It
prints each difference with both SHA-256s and exits nonzero. Paths and GUID
behaviour are unconfirmed by a build: [docs/ftpm/build.md](../ftpm/build.md#reproducible-build).

Open, MISSING, and deliberately not set: the `BBFILES += recipes-*/*/*.bbappend`
line in `conf/layer.conf` (no survey covers the search path), `BB_NO_NETWORK`, hash equivalence, the
`SPDX_INCLUDE_*`, `SPDX_INVOKED_BY` and `SPDX_ON_BEHALF_OF` fields
(reproducible-build-survey question 6 has no recommendation), the xkmsd
package's key custody (no enclave backend at the pin; see
[xkmsd.md](xkmsd.md)), and any
login-policy image feature in the production image.

## Firmware TPM

The image carries a firmware TPM (SPEC row `ftpm`, provisional): the kernel driver fragment `ftpm.cfg`, OP-TEE
with the fTPM as an early TA, and tpm2-tools in the debug image only. What is built, each default and what is left
for the build host: [ftpm/build.md](../ftpm/build.md).

## Kernel hardening fragment

Proposed, pending owner approval (hardening-survey question 1 (c) and question
5 (b)). `platform-image/recipes-kernel/linux/linux-imx_%.bbappend` adds
`files/hardening.cfg` as a kernel-yocto fragment to meta-imx-bsp's
`linux-imx_6.18.bb`, which accepts fragments and rejects
`DELTA_KERNEL_DEFCONFIG` (survey section 5). `test/platform_image_kernel_test.sh`
checks the fragment offline.

| Setting group | Source section | Status |
|---|---|---|
| The "cheap, no expected driver impact" KSPP options with a plain value (`HARDENED_USERCOPY`, the SLAB and page-allocator randomisation, `LIST_HARDENED`, `FORTIFY_SOURCE`, `INIT_ON_ALLOC_DEFAULT_ON`, `DEFAULT_MMAP_MIN_ADDR=65536`, `SLAB_MERGE_DEFAULT`, `LDISC_AUTOLOAD`, `LEGACY_PTYS`, `LEGACY_TIOCSTI` off, and the rest of that list) | hardening-survey section 3 | provisional |
| `DEVMEM`, `DEVPORT`, `KEXEC`, `KEXEC_FILE`, `CRASH_DUMP` off | section 4, question 5 (b) | provisional |
| `PANIC_ON_OOPS=y`, `PANIC_TIMEOUT=-1`, `MAGIC_SYSRQ_DEFAULT_ENABLE=0xb0` | section 3 "behaviour changes", question 5 (b) | provisional |

Dropped because the survey states no usable value: `STATIC_USERMODEHELPER`
(it also needs a helper path, which the survey does not give; an empty path
would block every usermode helper).

Deliberately not set, left to the owner: `MODULES=n` and `MODULE_SIG_FORCE`
with its signing key (questions 2 and 3: out-of-tree BSP modules, key custody
and reproducibility); lockdown (question 4: its debugfs conflict is
unconfirmed, section 6); `COMPAT=n` (vendor binaries may be 32-bit); the
"runtime cost" group; the symbols the survey says 6.18 removed; and every
toolchain-dependent option (`SHADOW_CALL_STACK`, `CFI_CLANG`,
`ARM64_BTI_KERNEL`, `ARM64_MTE`, `KASAN_HW_TAGS`, `UNWIND_PATCH_PAC_INTO_SCS`),
which need a real cross build (sections 3 and 9).

Resolved in 6.18 (2026-12-03, `make platform-image-kernel-resolve`): the
kernel pin in `platform-image/manifest.lock` (`nxp-imx/linux-imx` tag
`lf-6.18.37-2.1.0`, commit `6e694eda40aabd6671fca82b5416dbd76beeebb9`; its
`KBUILD_DEFCONFIG:mx9-generic-bsp`, `imx_v8_defconfig`, read from
`linux-imx_6.18.bb` at the pinned meta-imx commit), the Arm GNU Toolchain
`15.2.rel1` of `secure-world/bsp.lock` (SHA-256 checked), then
`make imx_v8_defconfig`, `merge_config.sh -m` with `hardening.cfg`, `ftpm.cfg`
and `ima.cfg` in SRC_URI order, and `make olddefconfig`. Result: 89 kept,
0 dropped. That is every assignment of the three fragments (31 in
`hardening.cfg`, 2 in `ftpm.cfg`, 12 in `ima.cfg`) and every line of
`kernel-required.txt` (44). `olddefconfig` printed no warning.

| Dropped symbol | Fragment | Reason Kconfig gives |
|---|---|---|
| none | | |

To repeat it: `make platform-image-kernel-resolve` on an x86_64 Linux host
with network access, git, make, curl, gcc, flex and bison on PATH (the
script checks for them before it fetches anything). It fetches the pinned tag,
refuses it unless it peels to `kernel_commit`, and reuses the secure-world
toolchain cache. It prints one `kept` or `dropped` line per symbol, keeps
the step logs and the resolved `.config` under
`$XDG_CACHE_HOME/trusted-imx95/kernel-resolve/work`, and exits 1 on any drop.
A host without root can unpack Debian's `flex`, `bison` and `m4` packages
(`apt-get download`, then `dpkg-deb -x`) and put them on PATH through
wrappers that set `M4` and `BISON_PKGDATADIR`, as
`scripts/platform-image-hosttools.sh` does for its tools.
`test/platform_image_kernel_resolve_test.sh` checks the script offline
against a stub kernel tree.

Not verified: no kernel build; no check that the BSP drivers survive these
options (survey section 6, question 2). The survey
gave the SysRq mask as 176 without a base; Kconfig reads that symbol as hex, so
the fragment writes `0xb0` (sync 0x10, remount read-only 0x20, reboot 0x80).

## Verified and not verified

Verified: the lock's hashes were read from their sources; the test runs
offline; the test checks the two image recipes, the BBFILES line, the absence
of overrides of the reproducible and SBOM defaults, and that the fetch script
fails with "checked out X, the lock pins Y" for a pin on an annotated tag
object, against a local stub repository; `meta-imx` at its tag has the machine `imx95-19x19-lpddr5-frdm-pro`
and the `fsl-imx-fb-minimal` distro the file requires.

Also verified, on a build host ([build-host-check.md](build-host-check.md)):
the fetch, `bitbake -p` and `bitbake -e` of both images, and the kernel
`.config` generated by `bitbake linux-imx -c configure`.

Not verified: see "The first build" for the real build. The NXP EULA is
accepted (`ACCEPT_FSL_EULA = "1"` in `local.conf.template`, the owner's
acceptance of 2026-11-24; #14 is answered).

The rootfs contents: [rootfs-audit.md](rootfs-audit.md) (#318), an offline audit; on a real build it FAILs on setuid files only ([real-build-checks.md](real-build-checks.md#checks-on-each-build), finding 1).

## The first build (provisional)

Command, on a non-root x86_64 host with the network (provisional default,
pending #14):

```sh
make platform-image-hosttools                 # once; then source the env.sh it prints
make platform-image                           # PI_DEBUG=1 adds trusted-imx95-image-debug
make platform-image ARGS=--check              # names missing host tools; fetches and builds nothing
```

Besides the images below, the build publishes three boot files of the deploy directory, by content
and under their undated names: `imx-boot.tagged` (the boot container the wks
writes), the kernel `Image` and the board's device tree
`imx95-19x19-frdm-pro.dtb`. A deploy directory that lacks one fails the build.
`SHA256SUMS` lists them, so `make platform-image-verify` covers them and
`--repro` requires them equal.

`scripts/platform-image-build.sh` removes, as the parse check does, the ignored,
untracked `pyshtables.py` and `__pycache__` files of the layer checkouts (else it
fails closed), fetches the pins, writes the build
directory's conf from the templates (it refuses to overwrite a conf that
differs unless `PLATFORM_IMAGE_BUILD_FORCE=1`), runs bitbake (extra bitbake
arguments such as `-k` go in `PLATFORM_IMAGE_BITBAKE_ARGS`), then copies the
real wic and rootfs files of the deploy directory, with each target's package
manifest (`.manifest`) and SPDX SBOM (`.spdx.json`; a target with an image
artefact but no SBOM fails the build, because `create-spdx` stays on), not the
plain-name links, `.testdata.json`, `.env` or `.qemuboot.conf`,
to `.platform-image/out/` (git-ignored; `PLATFORM_IMAGE_OUT` overrides it),
with `SHA256SUMS` and `build-info.txt` (machine, distro, targets,
`SOURCE_DATE_EPOCH`, build seconds, this checkout's commit, whether
`platform-image/` differs from it (`platform_image_dirty=yes`, with the sha256
of the status and diff; dirty inputs are recorded, not refused), the manifest
commit and every layer commit). The script deletes `PLATFORM_IMAGE_OUT` only
when it carries the `.platform-image-out` marker it wrote, and refuses an empty
value, a relative path, any path with a `..` component (`.`, `//` and a
trailing slash are collapsed first, so the path checked is the one used), `/`,
the checkout or an ancestor, a path outside `.platform-image/`
inside the checkout, and any path overlapping the fetch directory. The fetch
directory is canonicalised the same way before that comparison, and one with a
`..` component is refused. `SOURCE_DATE_EPOCH` is read from `bitbake -e`
(plain or `export`ed, last value, decimal integer only; anything else stops
the script). Its stub test is `test/platform_image_build_test.sh`, in `make test`.
It is not in CI.

**Earlier result (before the EULA was accepted; see "Results of the first real build" below): no image was built.** The build stopped on the NXP EULA, which is
the owner's to accept (#14) and which this lane did not accept. Run on a lane
host (112 CPUs, 372 GB RAM, 866 GB free disk), `bitbake trusted-imx95-image`
attempted 1661 tasks, with the first failure at
`imx-m7-demos` `do_unpack`: "you need to accept the Freescale EULA". A second
run with `-k` (keep going) attempted 4651 tasks, 1660 of them already done,
and failed three: `do_unpack` of `imx-m7-demos`, `firmware-ele-imx` and
`imx-boot-firmware-files`, each with the same EULA message. No other task
failed, so no configuration error in `platform-image/` surfaced and none was
changed. The kernel, the toolchain, the native tools, OP-TEE OS, ATF, the
system manager and the OEI built or packaged. The image's
`do_rootfs` and `do_image_wic` did not run, because their inputs include the
three recipes above; so no `SHA256SUMS` exists.

Cost, measured: the `-k` run took about 7000 s (just under two hours) with
`BB_NUMBER_THREADS` and `make -j` at 16 (the script's cap); the build directory
reached 64 GB and the downloads and layers 7.5 GB.

Gaps, all provisional:

- **EULA.** Accepted on 2026-11-24 by the owner: `ACCEPT_FSL_EULA = "1"` is set
  in `local.conf.template` (#14 answered). The run above is the one before that.
- Reproducibility: the first real two-build run (2026-11-27, "Results of the
  --repro and debug builds" below) found the images **not identical**; the
  causes are named there. The fourth run (2026-11-28) is identical and
  published; the wic differs from the third run's, so cross-run
  reproducibility is still open.
- The debug image was built on its own on 2026-11-27 (same section).
- The host-tool list in the script (gcc, g++, make, git, python3, tar, xz,
  bzip2, patch, perl, unzip, wget, diffstat, chrpath, gawk, cpio, file, socat,
  zstd, lz4c) is a working list from this run, not Yocto's full required list.

## Results of the first real build

Date: 2026-11-24. Target `trusted-imx95-image` (not the debug image), with the
EULA accepted. Run on a 112-CPU lane build node with `BB_NUMBER_THREADS=16` and
`PARALLEL_MAKE="-j 16"`, a build directory and OUT outside the clone, no
changes to the script. bitbake attempted 4716 tasks, none was rerun from a
cache, all succeeded (3 warnings). `do_rootfs`, `do_image_wic` and the SPDX
tasks ran. Wall time: 7947 s for the build (`build_seconds`), about 8100 s with
the fetch. Disk: the build tree 71 GB, the fetched layers 166 MB (the download
cache is inside the tree). `rm_work` is not enabled; the tree is far under
250 GB. `sha256sum -c SHA256SUMS` and `make platform-image-verify` both pass.

Pins (from `build-info.txt`): machine `imx95-19x19-lpddr5-frdm-pro`, distro
`trusted-imx95`, `SOURCE_DATE_EPOCH=1302044400`, manifest commit
`0c44ab18abe471b4326037b61893f4e69b6fc182`, `platform_image_dirty=no`, and the
layers: bitbake `acfe02fa`, openembedded-core `5d1aa5c8`, meta-yocto `24c24cef`,
meta-clang `ef0d22f2`, meta-openembedded `6bf0d8ad`, fsl-community-bsp-base
`1d8c41be`, meta-freescale `ca31f33c`, meta-freescale-3rdparty `26d8b36a`,
meta-freescale-distro `4464f38b`, meta-freescale-ml `1330790b`, meta-arm
`0979b804`, meta-qt6 `302c4fab`, meta-browser `407e3ac9`, meta-security
`c0d1d620`, meta-timesys `bf4ff1bb`, meta-virtualization `30f1a9d7`, meta-imx
`2eb758f4`, meta-nxp-connectivity `12e139aa`, meta-nxp-demo-experience
`dd4e742a` (full hashes in `build-info.txt`).

Artefacts (name prefix `trusted-imx95-image-imx95-19x19-lpddr5-frdm-pro.rootfs-20261124152713`):

| Artefact | Bytes | SHA-256 |
| --- | --- | --- |
| `.wic.zst` | 39565817 | `e063e81f24053fb4eb00a00a31b7d7044264a7d37bf6da0847b65815ff972d11` |
| `.wic.bmap` | 3825 | `6051c1a434ffd048cdbe502035670c97b75ea9629625c47b8d6d05eaf7a0670b` |
| `.tar.zst` (rootfs) | 22452684 | `c091f99f0c13b6e1742a0083a311135dabbf0f312cd30f1413623cc6ac37b043` |
| `.manifest` | 3166 | `9a786f5267c99ef5c6dbcb8469a58b2ba9d5cd834b46c6e190326d519e5996d8` |
| `.spdx.json` (SBOM) | 3700404 | `541cd494c29b857540db3c298621bc2e3a58726752c34a118f4501a32a8fc9e1` |

The image is unsigned. The `--repro` run is recorded in "Results of the --repro
and debug builds" below.

## Reproducibility check (provisional; first real run found a difference)

`make platform-image ARGS=--repro` (or `scripts/platform-image-build.sh --repro`)
runs the build twice, each in its own freshly emptied build directory
(`<dir>.repro-a`, `<dir>.repro-b`) and output directory (`<out>.repro-a`,
`<out>.repro-b`), under the same pinned layers and the same
`SOURCE_DATE_EPOCH`. A directory is emptied only when it is absent, empty or
carries the marker this mode wrote. Then
`scripts/platform-image-repro-compare.sh OUT_A OUT_B` compares the outputs, and
`.platform-image/out/` is written only when they match; on a difference the two
outputs stay for inspection and nothing is published. `--check` with `--repro`
builds nothing. Each build has its own empty `SSTATE_DIR` (`<dir>.repro-a/sstate-cache`), so neither restores the other's tasks; the image uses the project wks `platform-image/files/wic/trusted-imx95.wks.in` (a `wic/` directory at the layer root fails OE-core's sanity check, which wants `files/wic`), which fixes the partition GUIDs, the ext4 UUID and the FAT volume id. The SBOM (`*.spdx.json`) is compared normalised (elements sorted, CreationInfo ids renumbered, nothing dropped) because BitBake writes the same graph in a different order each run; the compare also strips the per-build task-hash segment from every SPDX id and reference (the 64-hex segment after `<pn>-<uuid>`, from OE-core's `new_spdxid`), while the shipped SBOM stays as Yocto writes it, pending the owner's Q6 answer; every other file is compared byte for byte.

What is compared: each output against its own `SHA256SUMS` (a missing file, an
unlisted file or a changed byte fails); then every artefact in both
`SHA256SUMS` with the same hash; then `build-info.txt` line by line, layer
commits and `SOURCE_DATE_EPOCH` included. The one ignored key is
`build_seconds`, which differs every run. A difference names the artefact and
both hashes, or the build-info key and both values. A `build-info.txt` that is
missing, unreadable, empty, or without `SOURCE_DATE_EPOCH` or a layer commit
fails the compare, naming the file. Any differing or missing artefact fails;
the compare script has no exception option. An empty comparison fails too: two
`SHA256SUMS` that list no artefact never print OK.

The SBOM (`.spdx.json`) and the package manifest (`.manifest`) are artefacts
like the rest: they are listed in `SHA256SUMS`, paired across the two builds by
their name without the build timestamp, and compared byte for byte. The first
real run shows Yocto's SPDX 3.0 image SBOM is not byte-reproducible (see the
results section); the compare reports it and allows nothing.

The real run is in "Results of the --repro and debug builds" below. Besides
that run, `test/platform_image_repro_test.sh` and
`test/platform_image_build_test.sh` exercise the mode against a stub bitbake.


## Results of the --repro and debug builds

Date: 2026-11-27. Same host class, caps and checkout as the first build
(`BB_NUMBER_THREADS=16`, `PARALLEL_MAKE="-j 16"`, build and output directories
outside the clone), checkout commit `ce27c75d97262e8236b66a34b2285b9da1987a23`,
`platform_image_dirty=no`, manifest commit
`0c44ab18abe471b4326037b61893f4e69b6fc182` (`platform-image/manifest.lock`
unchanged; `platform-image-verify` checks every layer commit against it),
`SOURCE_DATE_EPOCH=1302044400`.
`ARGS=--check` passed first. No script was changed: the run exposed no script
defect. The EULA was not touched by this run (the template sets it).

A container kill between sessions stopped both builds mid-compile; the build
directories were kept and the builds restarted. The debug restart then failed
once in `binutils-native` `do_compile` (gas link: undefined x86 target symbols,
the half-written objects of the killed build). `bitbake -c cleansstate
binutils-native` and a restart finished it; this is not a script or recipe
fault. The `--repro` mode empties its two directories itself, so its restart
began from nothing.

### `make platform-image ARGS=--repro`: NOT identical (gap, row open)

Nothing was published to the default output directory. Both outputs were kept
and both pass `make platform-image-verify`. Build A took 6472 s. Build B
attempted 4716 tasks, 4686 of which "didn't need to be rerun": the two builds
share the host-tools cache's sstate directory, so B restored the recipes' built
packages from A and re-ran only the image assembly (rootfs, wic, SBOM), 1161 s.
So this run compares the image assembly of the same packages, **not** two
independent compiles of every recipe; whether the compiled packages are
reproducible is not shown, and a run with a separate `SSTATE_DIR` per build is
still to do.

| Artefact (name without the build stamp) | Build A SHA-256 | Build B SHA-256 | Same |
| --- | --- | --- | --- |
| `.manifest` | `9a786f5267c99ef5c6dbcb8469a58b2ba9d5cd834b46c6e190326d519e5996d8` | `9a786f5267c99ef5c6dbcb8469a58b2ba9d5cd834b46c6e190326d519e5996d8` | yes |
| `.tar.zst` (rootfs) | `c091f99f0c13b6e1742a0083a311135dabbf0f312cd30f1413623cc6ac37b043` | `c091f99f0c13b6e1742a0083a311135dabbf0f312cd30f1413623cc6ac37b043` | yes |
| `.wic.zst` | `0ec7d0f69ce1b5787abd44b998f15b952e58635d891e8a82a5ba973f5390c5af` | `7d8ca4c77b0623e8aaa3967da431f7ded93f63e4c516dee1556db6a1961e70b6` | **no** |
| `.wic.bmap` | `4798177db2553e86c8008872a1bf5a7b57cf767f44629d77b2b9e6adb10b7ffb` | `87de17ec36899bd46fff61e0e5af1d354e9e17c915773f2e1d2aa4ee70c16e86` | **no** |
| `.spdx.json` (SBOM) | `6b4027da615551eea26642afa4d63664238e551346500380c3522e5a83acd33f` | `5c358a66379d5ecb9e55d06151ec0f7c5993fe33b4289a4f9bb0f38fa2d2d936` | **no** |

The rootfs tarball and the package manifest are bit-identical across the two
builds (and equal to the first build's, 2026-11-24). `build-info.txt` matched
on every line but `build_seconds`.

Differing files and the cause found:

- `.wic.zst` and `.wic.bmap` (the `.bmap` follows the image's block map). The
  decompressed images have the same size (443534336 bytes) and differ in 62450
  bytes. The first differences read from a byte comparison are the two GPT
  partition GUIDs (bytes 1040-1055 and 1168-1183) and with them the
  partition-array and header CRCs (528-531, 600-603), the FAT volume serial of
  the `boot` partition (8388647-8388650), and a 16-byte run in the ext4
  superblock (276825193-276825207) that is the filesystem UUID. The remaining
  differences were not itemised; they are consistent with the checksums that
  depend on that UUID, but that was not verified. The disk GUID and the partition
  table layout are the same, and the rootfs tarball that feeds the root
  partition is identical. The likely cause is the wks file wic uses,
  NXP's `imx-imx-boot-bootpart.wks.in`: its three `part` lines set no `--uuid`
  and no `--fsuuid`. The fix, not made in this slice (it is outside its file
  map), is an own wks file in `platform-image/` with fixed `--uuid` and
  `--fsuuid` (and a FAT serial) per partition, selected by `WKS_FILE`.
- `.spdx.json`. Both documents hold 5063 graph elements of the same types. They
  differ in the order of `@graph`, in the numbering of the `_:CreationInfoNN`
  blank nodes (all 4916 elements with the same `spdxId` differ only there), and
  in which recipe's document carries 62 shared licence elements (62 `spdxId`s
  appear only in A and 62 others only in B, for example the same licence under
  another recipe's document; the order in which the recipe documents are
  combined is the likely cause, not confirmed). A
  fix is outside this slice: a normalising step or a Yocto SPDX setting,
  to be chosen with the reproducible-build survey's question 6.

### Second `--repro` run with the #257 fixes: NOT identical (gap, row open)

Date: 2026-11-27 (builds started 06:30Z, finished 10:43Z). Checkout commit
`7f7b60073e0d624663d6377911ae636513a8a329` (main with #257, plus the move of the
wks to `platform-image/files/wic/`), `platform_image_dirty=no`, manifest commit
`0c44ab18abe471b4326037b61893f4e69b6fc182`, `SOURCE_DATE_EPOCH=1302044400`,
`BB_NUMBER_THREADS=16`, `PARALLEL_MAKE="-j 16"`. `ARGS=--check` passed first.
Each build had its own empty `SSTATE_DIR` and ran all 4716 tasks (none restored):
build A 7576 s, build B about 7000 s (08:46Z to 10:43Z). Nothing was published; both outputs were
kept and both pass `make platform-image-verify` (5 artefacts, pins match).

One script-side defect surfaced: the first attempt stopped before bitbake, because
OE-core's sanity check refuses a `wic/` directory at the layer root ("wic/wks
files need to be moved to files/wic"). The wks now lives in
`platform-image/files/wic/` and `test/platform_image_test.sh` fails if
`platform-image/wic` exists.

| Artefact (name without the build stamp) | Build A SHA-256 | Build B SHA-256 | Same |
| --- | --- | --- | --- |
| `.manifest` | `9a786f5267c99ef5c6dbcb8469a58b2ba9d5cd834b46c6e190326d519e5996d8` | `9a786f5267c99ef5c6dbcb8469a58b2ba9d5cd834b46c6e190326d519e5996d8` | yes |
| `.tar.zst` (rootfs) | `c091f99f0c13b6e1742a0083a311135dabbf0f312cd30f1413623cc6ac37b043` | `c091f99f0c13b6e1742a0083a311135dabbf0f312cd30f1413623cc6ac37b043` | yes |
| `.wic.zst` | `4460c60063c2f17d1c8410567be0b13e2a4e8e88ca45fad9e9166b7df114f794` | `93b4d32ddaff3b1609979d8604831ff1997871dc5138e6cf88d4257c3dd1ae24` | **no** |
| `.wic.bmap` | `c4c781c1b3d89fadc213fc8008aaf6df1408aaf6e970c89355dfc22b183b939b` | `c72aea5715f314da5fbd586625db0c5370ee928aac97346cae0a4025e96dbe34` | **no** |
| `.spdx.json` (SBOM, as shipped) | `5ec0b4be7aa3bb621b8ab72f48d791b89b55613d183614240ca80ec2b0f3c0f0` | `a72650dec1de1c12988ad4d9185cc45b13441127170fd118accdf2c8665d175b` | **no** |

The rootfs tarball and package manifest are identical across two fully
independent compiles of every recipe (and equal to the earlier runs'): the
compiled packages are reproducible. The partition GUIDs, filesystem UUIDs, FAT
volume id and GPT CRCs now match (#257's wks works).

Differing files and the cause found:

- `.wic.zst` and `.wic.bmap`. The decompressed images have the same size
  (443534336 bytes) and differ in 103 bytes, all below 1 MiB (before the first
  partition at 8 MiB), in the bootloader area: byte ranges (0-based) 65712-65759,
  65840-65887 (two 48-byte runs), and a handful of single bytes at 224809-224815
  and 754957-754963. Every partition's contents are identical. The cause is
  inside the `imx-boot` image that wic writes there (the 48-byte runs have the
  size of a SHA-384 digest); `cmp -l` of the two builds' deployed
  `imx-boot-<machine>-sd.bin-flash_a55` shows the same 103 bytes (the first at
  file offset 32944, wic offset 65712 minus the 32 KiB boot offset), so the
  difference is made by the `imx-boot` recipe, not by wic; the field was not
  named.
  Next step: build `imx-boot` twice from the same sstate, or `cmp` the two
  `imx-boot` files in each build's deploy directory, to name the field and
  the recipe.
- `.spdx.json`. The compare normalises the SBOM (sorted, CreationInfo ids
  renumbered) and still reports a difference. Both documents hold 5063 graph
  elements, but about 84 `spdxId`s are in A only and 84 others in B only (for
  example the licence elements of `acl`, `acl-native`, `attr`, `util-linux`, and
  the image's own `document` and `sbom` ids). Those ids embed a hash of the
  owning document, which differs between the builds, so the normalisation, which
  keys on the id, cannot make them equal. Next step: normalise by stripping
  that hash component from ids and references, or find what feeds it.

The reproducibility row stays open.

### imx-boot difference

Date: 2026-11-27 (slice 3 of #160, Refs #160). Built on a fresh host
(`make platform-image-hosttools`, `make platform-image-parse`, same pinned
layers, `SOURCE_DATE_EPOCH=1302044400`, `BB_NUMBER_THREADS=16`,
`PARALLEL_MAKE="-j 16"`).

Result of the brief's test: `bitbake imx-boot`, copy
`imx-boot-<machine>-sd.bin-flash_a55` (and `-flash_all`) as A, `bitbake -c
cleansstate imx-boot`, build again, copy as B: **A and B are byte-identical**
(`cmp` finds no difference in either file). The `imx-boot` recipe (and
`mkimage_imx8`) is therefore deterministic for the same inputs; the 103 bytes of
the second `--repro` run come from its inputs, which the two independent builds
compiled twice.

Where the 103 bytes sit, read from the container format of the unchanged A
image (container header: 16 bytes, then 128-byte image entries; an entry's
SHA-384 field starts 32 bytes into it):

| Offsets (imx-boot file) | Field | Image it belongs to |
| --- | --- | --- |
| 32944-32991 (48 bytes) | hash of image 1 of the container at 0x8000 (entry at 0x8090) | `oei-m33-ddr.bin` joined with the LPDDR5 imem/dmem firmware (image at 0x2B000), from `imx-oei` |
| 33072-33119 (48 bytes) | hash of image 2 of the same container (entry at 0x8110) | `m33_image-mx95frdm-pro.bin` (image at 0x8A000), from `imx-system-manager` |
| 192041-192047 (a few bytes) | image data, offset 0x3EA9 of image 1, inside `oei-m33-ddr.bin` | the OEI build time `HH:MM:SS` |
| 722189-722195 (a few bytes) | image data, offset 0x26F8D of image 2, inside `m33_image-mx95frdm-pro.bin` | the System Manager build time `HH:MM:SS` |

The image hashes are made by `set_image_hash` in imx-mkimage `src/imx8qxb0.c`
(lines 234-292), which digests the input file, so a changed input changes its
hash and nothing else. The hash is not itself a source of difference.

Cause, shown by rebuilding only the two firmware recipes in the same build
directory (`bitbake -c cleansstate imx-oei imx-system-manager`, then build):
`oei-m33-ddr.bin` differs from the first build in 5 bytes and
`m33_image-mx95frdm-pro.bin` in 6, all of them the time-of-day string
(`18:22:54` against `20:12:32`; `18:24:14` against `20:12:56`) next to the build
date `Nov 27 2026`. Both recipes write it in their own
`<oei|sm>/makefiles/build_info.mak`: `date +'#define OEI_DATE "%b %d %C%y"'`
and `OEI_TIME "%T"` (lines 71-72, and line 98 for the release-notes date) in
imx-oei, and `SM_DATE`/`SM_TIME` (lines 83-84, 117) in imx-system-manager. Plain `date`
reads the wall clock and ignores `SOURCE_DATE_EPOCH`. The date part differs only
when the two builds straddle a day or month. The cause is therefore the
wall-clock time, fed by `date`, in two firmware images from NXP's sources.

Pin (slice 4): `platform-image/recipes-bsp/imx-oei/imx-oei_%.bbappend` and
`platform-image/recipes-bsp/imx-system-manager/imx-system-manager_%.bbappend`
each add `files/0001-build-info-use-source-date-epoch.patch`, which rewrites the
three `date` calls of that recipe's `build_info.mak` to `date -u -d
@$(SOURCE_DATE_EPOCH)`. `test/platform_image_test.sh` checks both structurally.

Verified (2026-11-27): `bitbake -c cleansstate imx-oei imx-system-manager
imx-boot`, `bitbake imx-boot`, copy the outputs as A; the same again as B, about
three minutes later (the unpinned build time moves in that interval). `cmp` of A
against B:

```
cmp equal: imx-boot-imx95-19x19-lpddr5-frdm-pro-sd.bin-flash_a55
cmp equal: imx-boot-imx95-19x19-lpddr5-frdm-pro-sd.bin-flash_all
cmp equal: m33_image-mx95frdm-pro.bin
cmp equal: oei-m33-ddr.bin
```

So the imx-boot difference is pinned: the two firmware images no longer carry the
wall-clock time and the container hashes follow.

### `make platform-image PI_DEBUG=1`

Built both targets, `trusted-imx95-image` and `trusted-imx95-image-debug`
(10 artefacts); `build_seconds=1219` for the run that finished (the earlier
partial run's tasks were reused). `make platform-image-verify OUT=<out dir>`
passes (10 artefacts, pins match). Output `SHA256SUMS`, stamp
`20261127015816`:

| Artefact | SHA-256 |
| --- | --- |
| `trusted-imx95-image-debug` `.manifest` | `3183831da97d482e5998965cb150469a323b05409bdc7f120aeac525f0aa7b34` |
| `trusted-imx95-image-debug` `.spdx.json` | `2d041bf89a0fc9c6c3defac861f7323b3eaca5dad900262371d0fb47a2d22d80` |
| `trusted-imx95-image-debug` `.tar.zst` | `15c645e589d9a4260d1468405a44864e34274e90a05ca36553089706804c3da1` |
| `trusted-imx95-image-debug` `.wic.bmap` | `d2b187e90bc104ac4de3c119cfed28dc9d7bb4e49e2a671f909105fca5142eb7` |
| `trusted-imx95-image-debug` `.wic.zst` | `1d0e3051ea227b7f1e12f00003753594b63dfb726fad51af08c5488153d02022` |
| `trusted-imx95-image` `.manifest` | `9a786f5267c99ef5c6dbcb8469a58b2ba9d5cd834b46c6e190326d519e5996d8` |
| `trusted-imx95-image` `.spdx.json` | `a9f870c5e2637567ee4cb6863784480a1ea0dd0671bfbbd85b246c674a5079df` |
| `trusted-imx95-image` `.tar.zst` | `c091f99f0c13b6e1742a0083a311135dabbf0f312cd30f1413623cc6ac37b043` |
| `trusted-imx95-image` `.wic.bmap` | `80d8ecb868c79bad17917f8c0d63a806f138db6d423804bb34ab3caec5daf874` |
| `trusted-imx95-image` `.wic.zst` | `8272a69cb17ae10fd5f72311e9350612dc07665f28a10f6950e97353ee60eaf9` |

The production rootfs tarball and manifest hashes equal the two `--repro` builds'
and the first build's: three builds, one hash. The debug build was not run
under `--repro`.

Open: the bootloader-area wic bytes and the SBOM ids of the second `--repro` run
above (the run with a separate `SSTATE_DIR` per build is done). The
reproducibility row stays open.

### Third `--repro` run with the #257 and #263 fixes: wic identical, SBOM still differs (gap, row open)

Date: 2026-11-28 (build A 00:51Z to 02:58Z, 7740 s; build B 03:03Z to 05:02Z,
7238 s). Checkout commit `1b76aed7d62e0ae3fd83cc730976db0ce8de23d4` (main with
#257 and #263), `platform_image_dirty=no`, manifest commit
`0c44ab18abe471b4326037b61893f4e69b6fc182`, `SOURCE_DATE_EPOCH=1302044400`,
`BB_NUMBER_THREADS=16`, `PARALLEL_MAKE="-j 16"`. `ARGS=--check` passed first.
Each build had its own empty `SSTATE_DIR` and ran all 4716 tasks. The compare
stopped on the SBOM and nothing was published, so `make platform-image-verify`
was not run on a published output.

| Artefact (name without the build stamp) | Build A SHA-256 | Build B SHA-256 | Same |
| --- | --- | --- | --- |
| `.manifest` | `9a786f5267c99ef5c6dbcb8469a58b2ba9d5cd834b46c6e190326d519e5996d8` | `9a786f5267c99ef5c6dbcb8469a58b2ba9d5cd834b46c6e190326d519e5996d8` | yes |
| `.tar.zst` (rootfs) | `c091f99f0c13b6e1742a0083a311135dabbf0f312cd30f1413623cc6ac37b043` | `c091f99f0c13b6e1742a0083a311135dabbf0f312cd30f1413623cc6ac37b043` | yes |
| `.wic.zst` | `c95a3c4d991210f617ac9210de825ddbf16a42946a36e5f925fe774e6e3588ba` | `c95a3c4d991210f617ac9210de825ddbf16a42946a36e5f925fe774e6e3588ba` | yes |
| `.wic.bmap` | `a104600003d3ce3fca66d1671d53d5f6baf001fbc864bf332e776a26592eaedb` | `a104600003d3ce3fca66d1671d53d5f6baf001fbc864bf332e776a26592eaedb` | yes |
| `.spdx.json` (SBOM, as shipped) | `91063601618860195f78658c969cf1f9ebdfddc091256ded6989d5b930dcf284` | `fcd601c61af882e3c0c57fe17cd7366b865638f5a6c8c292de6d92bf82abc070` | **no** |

The wic image is now identical (the #263 imx-oei/System Manager time pin closed
the bootloader-area difference), as are the rootfs and the manifest. Only the
SBOM differs, and the compare reports it after its normalisation (sorted,
renumbered, task hash stripped from ids). Both documents hold 5063 graph
elements. Cause found by comparing the two normalised documents:

- The SPDX 3.0 writer deduplicates licence-expression elements across recipe
  documents, so each one is owned by (its id is under the namespace of) the
  recipe whose task ran first. Which recipe that is depends on task scheduling,
  which differs per run: the `LGPL-2.1-or-later AND GPL-2.0-or-later` element is
  under `attr` in A and under `acl` in B, and `GPL-2.0-or-later` is under a
  different owner in each. 67 licence elements exist in each document; the
  owners of some differ, and every reference to them follows.
- Relationship element ids (`.../relationship/<hash>`) are a hash over the
  from/to ids, so they differ wherever an id they cover differs. After the owner
  namespace of licence ids is replaced by a constant, 17 elements still differ
  (creation-info numbering blanked); after the relationship hash is also
  blanked, 7 still differ and were not named in this run.

Rerun of the compare on these two kept SBOMs (no rebuild) with the normalisation
extended in the next slice:

1. Licence owner and relationship hash replaced by constants: 7 elements still
   differed. They are the image's own document element, its `sbom` root, three
   image-file elements (`.tar.zst`, `.wic.bmap`, `.wic.zst`) and the
   `hasOutput` relationship; the cause is the image build stamp
   (`IMAGE_VERSION_SUFFIX`, `20261128005108` in A and `20261128030308` in B) in
   their `name` fields and ids. The compare already ignores that stamp in file
   names; it now ignores it in the SBOM too (`.rootfs-<14 digits>`, in
   `name` values and ids only).
2. After that the element contents were equal, but 26 elements still pointed at
   a different CreationInfo node: a recipe, CVE or licence element that several
   recipe documents write keeps the CreationInfo (and so the `created` time) of
   whichever document the SBOM merge saw first, which changes with task order
   (for example the `dbus` recipe element: `created` 2025-02-27 in A and
   2011-04-05, the `SOURCE_DATE_EPOCH`, in B). The compare replaces every
   CreationInfo `created` by a constant; `SOURCE_DATE_EPOCH` stays compared
   through `build-info.txt`.

With the licence owner, the relationship hash, the image stamp and `created`
replaced, `scripts/platform-image-repro-compare.sh` on the two kept outputs
reports `OK, 5 artefacts identical`: all 5063 graph elements are equal. The
compare gives each relationship an id from a hash of its own content and
rewrites every reference through that mapping. It refuses (exit 1, `unsupported:
relationship references relationship <id>`) an SBOM in which a relationship
refers to another relationship, because ids for such a graph, a cycle above all,
need graph canonicalisation; neither kept SBOM has such a reference (1491
relationships each, none refers to another). The
shipped SBOM is unchanged and still differs byte for byte (the hashes above),
and `make platform-image ARGS=--repro` on a fresh double build is not rerun
here, so no output was published and `make platform-image-verify` was not run
on a published output. The next full `--repro` run publishes if nothing else
differs. The reproducibility row stays open until that run.

### Fourth `--repro` run with the #266 compare fix: identical, published

Date: 2026-11-28 (both builds and the compare 17:55Z to 21:51Z). Checkout
commit `3758416801978b5b9a303e31d384e7b4ad06d82d` (main with #264, plus the
#266 narrowing of the compare's rel->rel check to reference fields),
`platform_image_dirty=no`, manifest commit
`0c44ab18abe471b4326037b61893f4e69b6fc182` (`platform-image/manifest.lock`
unchanged), `SOURCE_DATE_EPOCH=1302044400`, `BB_NUMBER_THREADS=16`,
`PARALLEL_MAKE="-j 16"`, build and download directories outside the clone.
`ARGS=--check` passed first. Each build had its own empty `SSTATE_DIR`; build B
attempted 4716 tasks, 0 restored, all succeeded (1 warning). The published
build took `build_seconds=6893`. No script was changed: the run exposed no
script defect.

Result: `platform-image-repro: OK, 5 artefacts identical`, and the output was
published to `.platform-image/out/`. `make platform-image-verify
OUT=<out dir>` passes (`OK, 5 artefacts, pins match`). Published `SHA256SUMS`,
stamp `20261128180708`:

| Artefact | Bytes | SHA-256 |
| --- | --- | --- |
| `.manifest` | 3166 | `9a786f5267c99ef5c6dbcb8469a58b2ba9d5cd834b46c6e190326d519e5996d8` |
| `.spdx.json` (SBOM, as shipped) | 3698968 | `f784324bcaf753ac515c7cd311bd4428226580d58a94396f2b6f381485070ed9` |
| `.tar.zst` (rootfs) | 22452684 | `c091f99f0c13b6e1742a0083a311135dabbf0f312cd30f1413623cc6ac37b043` |
| `.wic.bmap` | 3825 | `2ff6a386a8ffc516b15eb20a4c543fb4047c702e94f9d0c049d714b1fa533371` |
| `.wic.zst` | 39565523 | `bf8a1492c480300dc1a55642eb34deeeadc915efd298262ba14d66bfaeac9f93` |

The two builds of this run are identical: wic, bmap, rootfs and manifest byte
for byte, and the SBOM after the compare's normalisation (the shipped SBOM is
as Yocto writes it, pending the owner's Q6 answer). The rootfs tarball and the
manifest equal every earlier run's.

Open, not investigated in this run: the `.wic.zst` and `.wic.bmap` hashes
differ from the third run's (`c95a3c4d...`, `a1046000...`), although the
rootfs tarball is the same. Within one `--repro` run both builds agree, so the
difference lies in an input that changes between runs but not between the two
builds of one run; the build stamp `IMAGE_VERSION_SUFFIX`
(`20261128180708` here) was the first candidate. The fifth run below rules the
stamp out and fixes the cause it found by reading, the root partition size.

### Fifth `--repro` run: fixed root partition size, build B on another stamp

Date: 2026-11-28 to 2026-11-29 (both builds and the compare 23:33Z to 03:29Z).
Checkout commit `58b72fcf1e00fc00f91883c8f01b7713fa4fc0d7`,
`platform_image_dirty=no`, manifest commit
`0c44ab18abe471b4326037b61893f4e69b6fc182` (`platform-image/manifest.lock`
unchanged), `SOURCE_DATE_EPOCH=1302044400`, `BB_NUMBER_THREADS=16`,
`PARALLEL_MAKE="-j 16"`, build and download directories outside the clone.
`ARGS=--check` passed first. Each build had its own empty `SSTATE_DIR` and
attempted 4716 tasks, 0 restored, all succeeded. The published build took
`build_seconds=7065`.

Cause of the fourth run's open difference, found by reading, not by comparing
the two runs' images (their artefacts are not kept here): the build stamp is
ruled out, because the third run's builds A and B had different stamps
(`20261128005108`, `20261128030308`) and an identical wic. Every other input wic
writes was already fixed: the partition GUIDs, disk GUID, FAT volume id and
ext4 UUID by the project wks, and the ext4 timestamps, hash seed and MBR
identifier through `SOURCE_DATE_EPOCH` (wic recipe `wic_0.3.0.bb`, source
`src/wic/partition.py` lines 401-414, `src/wic/direct.py` lines 319-327). The
ext4 root partition had no `--fixed-size`, so its size came from the build
host: `ROOTFS_SIZE` (OE-core `meta/classes-recipe/image.bbclass` lines 540-568,
which sums lstat sizes including directories through `oe.utils.directory_size`,
`meta/lib/oe/utils.py` lines 510-532) and then `du -ks` of the rootfs directory
(wic `src/wic/partition.py` lines 341-345 and 144-168). Both measure block
allocation and directory size on the build host's file system, not the rootfs
contents. Two builds of one run on one tree agree, while another tree, with
another directory layout, can give another size.

Fix: `platform-image/files/wic/trusted-imx95.wks.in` gives the root partition
`--fixed-size 1024` (MiB), the size `docs/platform-image/emmc-layout.md` gives.
wic fails the build if the rootfs outgrows it. `test/platform_image_test.sh` now
fails a wks whose filesystem partition has no `--fixed-size`. `--repro` also
builds B with a fixed build stamp, `20380119031407`, instead of the wall clock
(`PLATFORM_IMAGE_REPRO_STAMP`, passed to bitbake as `DATE`/`TIME` with `-R`), so
any stamp that reaches an artefact makes the two builds differ. The stub test
is in `test/platform_image_build_test.sh`.

Result: `platform-image-repro: OK, 5 artefacts identical`, with build B on the
2038 stamp, so the build stamp reaches none of the compared artefacts. The
output was published to `.platform-image/out/`. `make platform-image-verify
OUT=<out dir>` passes (`OK, 5 artefacts, pins match`). Published `SHA256SUMS`,
stamp `20261128233657`:

| Artefact | Bytes | SHA-256 |
| --- | --- | --- |
| `.manifest` | 3166 | `9a786f5267c99ef5c6dbcb8469a58b2ba9d5cd834b46c6e190326d519e5996d8` |
| `.spdx.json` (SBOM, as shipped) | 3700580 | `35ceb6ee5c3e19aba27b6eda9f01d30be6e27c1f1be490bc4e9e382dbb8af4e8` |
| `.tar.zst` (rootfs) | 22452684 | `c091f99f0c13b6e1742a0083a311135dabbf0f312cd30f1413623cc6ac37b043` |
| `.wic.bmap` | 3836 | `9f0bc05acfc31d1c1227f2dac65cb6cc1c314ede4883489c11b829b27b27ec4c` |
| `.wic.zst` | 39571432 | `568a0a3ca210053db31ab28cc2d4c2af83289835238b4530c36df775af1a48c5` |

The rootfs tarball and the manifest equal every earlier run's. The wic and bmap
differ from the fourth run's (`bf8a1492...`, `2ff6a386...`) as expected,
because the root partition is now 1024 MiB. The shipped SBOM differs from the
fourth run's, as it does between builds (the compare normalises it, pending the
owner's Q6 answer).

Open: this run builds both images on one host and one file system. It shows
that the build stamp and other per-build inputs do not reach the image, but by
itself it cannot show reproducibility across hosts or build trees, the class of
input this run fixed. The bmap's block ranges also follow how the build host
stores the sparse image. The fix is confirmed by reading, not yet by a
comparison: cross-run reproducibility of the wic and bmap is shown only when a
later run, on another day or file system, gives the hashes above. The
reproducibility row stays open until then.

### Sixth `--repro` run, confirming the fixed root size: identical, published; wic still differs from the fifth run (gap, row open)

Date: 2026-11-29 (both builds and the compare 14:36Z to 19:10Z). Checkout
commit `2483b55861d230cabe9fe26ccb3f29bebf99a932` (main with #268, #269 and
#270), `platform_image_dirty=no`, manifest commit
`0c44ab18abe471b4326037b61893f4e69b6fc182` (`platform-image/manifest.lock`
unchanged), `SOURCE_DATE_EPOCH=1302044400`, `BB_NUMBER_THREADS=16`,
`PARALLEL_MAKE="-j 16"` (the container's CPU quota is 16), build, download and
host-tool directories under `<build dir>`, outside the clone. `ARGS=--check`
passed first (after `make platform-image-hosttools`). Each build had its own
empty `SSTATE_DIR` and attempted 4716 tasks, 0 restored, all succeeded (1
warning). The published build took `build_seconds=8167`. No script was
changed: the run exposed no script defect.

Result: `platform-image-repro: OK, 5 artefacts identical` (build B on the 2038
stamp), and the output was published to `.platform-image/out/`. `make
platform-image-verify OUT=<out dir>` passes (`OK, 5 artefacts, pins match`).
Published `SHA256SUMS`, stamp `20261129143956`:

| Artefact | Bytes | SHA-256 |
| --- | --- | --- |
| `.manifest` | 3166 | `9a786f5267c99ef5c6dbcb8469a58b2ba9d5cd834b46c6e190326d519e5996d8` |
| `.spdx.json` (SBOM, as shipped) | 3701030 | `29ed03e3c9b0f381374e76141b23f6296364c1fe1982b3473bb0ad79a080ebad` |
| `.tar.zst` (rootfs) | 22452684 | `c091f99f0c13b6e1742a0083a311135dabbf0f312cd30f1413623cc6ac37b043` |
| `.wic.bmap` | 3836 | `1e1ba6cc46e6c0438fe2c7453e239f1aa96992a982e4ae0c2be3d44674edd935` |
| `.wic.zst` | 39571431 | `a370dbf6734eb9959d0abb07d4de0215c751f40c6b03737a45087bf2d4d9d2be` |

The rootfs tarball and the manifest again equal every earlier run's. The wic
digest does **not** match across runs: the `.wic.zst` and `.wic.bmap` differ
from the fifth run's (`568a0a3c...`, 39571432 bytes; `9f0bc05a...`), although
both runs use the fixed 1024 MiB root partition (the bmap has the same size,
3836 bytes, so the image layout is the same and the content differs). The
fixed root size was therefore not the only input that varies between runs.
The shipped SBOM differs as it does between builds (normalised by the
compare, pending the owner's Q6 answer).

What this run rules out, by reading this run's wic: no input under
`platform-image/` or `scripts/platform-image-*.sh` changed between the fifth
run's checkout and this one (`git diff` of those paths is empty), and the
decompressed wic holds neither the checkout commit, the clone path, the build
directories nor the build date as text. The FAT boot partition's files are all
dated `SOURCE_DATE_EPOCH` (2011-04-05), and the ext4 root's superblock has
`mkfs_time`, `wtime` and `lastcheck` at `SOURCE_DATE_EPOCH`, the wks UUID and
a fixed hash seed. The fifth run's images were not kept, so the differing
bytes are not located yet.

Remaining cause, a hypothesis not yet shown: the ext4 root is written by
`mkfs.ext4 -d` from the rootfs directory on the build host, which allocates
inodes and blocks in the host's `readdir` order. Two builds of one run sit on
one host file system and get one order; a run on another host or file system
can get another, with the same files (the identical tarball) in other inodes
and blocks, which changes the wic and the bmap's ranges and checksums. The FAT
boot partition, written by `mcopy`, can depend on the same order. To locate
it, the next run keeps its wic and compares per-partition digests with this
run's (decompressed wic, 1350583296 bytes, SHA-256
`18ccbc10812e4c9a56f644e189abee11d45e7f93682301ec299697455dabcdb5`):

| Region (512-byte sectors) | SHA-256 |
| --- | --- |
| before partition 1 (0-16383: GPT, imx-boot) | `6b6be0b968ab541994bf66aa02e68b6f82768fa35f1746e494424cd60bfb8fe1` |
| partition 1 `boot`, FAT (16384-540671) | `77724acabec12157cd584709fd3be84fb6d44142e534e1b972ab0f9d4708fce6` |
| partition 2 `root`, ext4 (540672-2637823) | `f4be26600ff1b487755f774591599d34de217bec058c7f5824eb9a3c3b921772` |

The reproducibility row stays open: one `--repro` run's two builds agree, but
two runs' wic images do not yet.

### Seventh `--repro` run: the two builds are identical; across runs the FAT boot partition's kernel `Image` differs, two causes fixed (row open)

Date: 2026-11-29 to 2026-11-30, started 21:04Z. Checkout commit
`698d4f78` (main with #272), manifest commit
`0c44ab18abe471b4326037b61893f4e69b6fc182`, `BB_NUMBER_THREADS=16`,
`PARALLEL_MAKE="-j 16"`, build, download and host-tool directories under
`<build dir>`, outside the clone. `ARGS=--check` passed first (after `make
platform-image-hosttools` into a fresh directory). Build A attempted 4716
tasks and finished (`build_seconds=7659`).

Build B did not finish in the `--repro` loop: a restart of the build
container killed it in `trusted-imx95-image:do_rootfs` (task 4703 of 4716),
leaving no exit status. It was finished in place, in its own tree, with the
variables the loop gives build 2 (`PLATFORM_IMAGE_REPRO_STAMP=20380119031407`,
its own `SSTATE_DIR`, `PLATFORM_IMAGE_OUT=<out dir>.repro-b`):
`platform-image-build: OK, 5 artefacts` (`build_seconds=201` for the rest).
`platform-image-repro-compare.sh` on the two outputs then stopped at
`build-info checkout_commit differs`, as it should: the resumed build ran at
the lane's work-in-progress commit `5d0e949a`, which changes only this file.
With that one line set to build A's commit in a copy of build B's output, the
compare gives `platform-image-repro: OK, 5 artefacts identical`. The `.wic.zst`
(`6e84f27f...`), `.wic.bmap` (`10fed56c...`), `.tar.zst` (`c091f99f...`) and
`.manifest` (`9a786f52...`) are byte-equal; the shipped SBOMs differ
(`fedfa18b...`, `093ee0f5...`) and are equal after the compare's
normalisation. Nothing was published from this run (the loop did not reach
its publish step).

Defect found by this run and fixed: build 2's fixed build stamp never reached
bitbake's tasks. The `--repro` loop's stamp file set only `DATE` and `TIME`,
and bitbake's cooker sets both to the wall clock when each build starts
(`BBCooker.buildSetVars`, `lib/bb/cooker.py` at the pinned bitbake commit
`acfe02fa38b5da9e6a36c6cedcf91d4fcbefbfbd`), after the `-R` file is read.
Build B's artefacts carry wall-clock stamps: the image
`...rootfs-20261130012613...` and the deployed kernel and dtbs
`...-20261129232239...` (the killed run's start), not `20380119031407`, while
`bitbake -e -R <stamp file> trusted-imx95-image` shows `DATETIME="20380119031407"`
(`-e` does not run that step). So the fifth and sixth runs' claim that the
stamp reaches no compared artefact rested on two builds hours apart, not on
two stamps years apart. Fix: `scripts/platform-image-build.sh` writes
`DATETIME = "<stamp>"` into the stamp file as well; `DATETIME` is what
`IMAGE_VERSION_SUFFIX` and the deployed names use, and the cooker leaves it
alone. The stub bitbake in `test/platform_image_build_test.sh` now takes only
`DATETIME` from `-R`, as bitbake does, so the stamp-leak case fails without
the fix (checked: the new test against the old script exits 1). On the real
build, `bitbake -R <stamp file> -f -c deploy linux-imx` in build B's tree with
the fixed stamp file deployed
`Image--6.18.37+git0+6e694eda40-r0-imx95-19x19-lpddr5-frdm-pro-20380119031407.bin`;
the next full `--repro` run shows it for every build 2 artefact name.

Build A's artefacts: `.tar.zst` (rootfs) `c091f99f...`, equal to every
earlier run; `.wic.zst` 39571432 bytes, SHA-256
`6e84f27fc079354ef9aa4bf4e97a854cba946267b4d2a5ec1d7f28d9496aca35`; `.wic.bmap`
`10fed56c4db819210f9f3d2f553572596ee6e821630c94a81b3b25c5c43737c7`. The wic
differs from both the fifth and the sixth run's. Decompressed wic, 1350583296
bytes, SHA-256 `0a30aa85a5dcedb8c5c6e05d2dcbed03f96475ed6a40436555149d3bec694261`:

| Region (512-byte sectors) | Run 6 | Run 7, build A |
| --- | --- | --- |
| before partition 1 (0-16383: GPT, imx-boot) | `6b6be0b968ab5419...` | `6b6be0b968ab541994bf66aa02e68b6f82768fa35f1746e494424cd60bfb8fe1`, same |
| partition 1 `boot`, FAT (16384-540671) | `77724acabec12157...` | `8cb671568f5e6e5e476c2a84bea3bbde9a4fa990731549f29c14827fd782f0b5`, **differs** |
| partition 2 `root`, ext4 (540672-2637823) | `f4be26600ff1b487...` | `f4be26600ff1b487755f774591599d34de217bec058c7f5824eb9a3c3b921772`, same |

The ext4 root and the region before partition 1 are byte-identical across
runs, so the sixth run's hypothesis (`mkfs.ext4 -d` following the host's
`readdir` order) is ruled out, and the GPT and imx-boot are ruled out. Only
the FAT boot partition differs. Inspecting it (decoded boot sector, both FATs,
every directory entry, the free clusters and each file's cluster slack):

- Metadata is ruled out: the volume id is the wks's `0x5C0DE001`, the two FATs
  are equal, every entry's create, access and write time is
  `SOURCE_DATE_EPOCH` (2011-04-05 23:00:00, create centiseconds 0), entries
  are in name order with contiguous clusters, and the reserved sectors, the
  free clusters and every file's slack are all zero bytes.
- `tee.bin` (`713ee016...`) and `mcore-demos/..._power_mode_switch.bin` are
  ruled out: their bytes occur verbatim inside the imx-boot region, which
  equals run 6's.
- The four `mcore-demos/*.bin` are ruled out: each equals the file in NXP's
  `imx95-m7-demo-26.09.00.bin`, whose SHA-256 is the recipe's pinned
  `4fce1f91...` (`imx-m7-demos_26.09.00.bb`).
- What is left are the kernel's outputs: `Image` (39029248 bytes, SHA-256
  `1ea32fc4dc1bf0953f869f8c8b5df6f8b4abfde105404d7babd81bf6eb8aa426`) and the
  ten dtbs (concatenated in name order, SHA-256
  `8e628d168f45d14ef0d9a93f3fafeae1bbff423774c88479d6b6ed636ac4fe0c`). The
  rootfs holds no `/lib/modules`, so it says nothing about the kernel build.
  The `Image`'s version string has the fixed `oe-user@oe-host` and the
  kernel's commit date, its embedded config (`CONFIG_IKCONFIG`) holds no path
  or date, there is no BTF or `IKHEADERS`, and any absolute build path would
  already differ between builds A and B (`build.repro-a`, `build.repro-b`).

Open: which of `Image` and the dtbs differs across runs is not shown, because
no earlier run kept its files. An input that is equal for a run's two builds
and fresh each run fits: `DL_DIR` lives in the host-tool directory, which the
two builds share and each run creates anew (a fresh git clone of the kernel
for every run). The next step is to rebuild `linux-imx` from a fresh `DL_DIR`
in one build tree and compare its `Image` and dtbs with the digests above.

Fresh-`DL_DIR` test (done): in build A's tree, with an empty download
directory, `bitbake -C fetch linux-imx` (1024 tasks, 992 not rerun, all
succeeded; 16 threads) cloned the kernel anew and rebuilt it. The checkout is
the same commit, `6e694eda40aabd6671fca82b5416dbd76beeebb9` (the recipe's
pinned `SRCREV`), and the `.config` is the same
(`fd9888bb5dcf573769dd0ed7278fc6e98228105d1bfc70737cfd6eaf9419dcae`). All ten
dtbs are byte-equal to build A's. The `Image` is **not**: `5fe1eef99c899cd126d9f69d290ab5e882bf5ed0676a06d56377667a184155be`
against build A's `1ea32fc4...`, and `vmlinux` differs too (`964ed3b9...`
against `03104e61...`). So the cross-run difference in the FAT partition is
the kernel `Image`, and the kernel build of one pinned source and config is
not reproducible across rebuilds, though the two builds of one `--repro` run
agree. The test does not separate the fresh clone from the other things a
rebuild changes (a newly unpacked source tree, the wall-clock time, the
scheduling of a parallel build). Build A's original `Image`, `vmlinux` and
`.config` are kept outside the clone.

`vmlinux` diff (done): the differing ELF sections are `.text` (226 bytes),
`.rodata` (59987), `__ksymtab_gpl` (1), `.notes` (20, the build id),
`.init.text` (12), `.relr.dyn` (4), `.debug_info` (84) and `.symtab` (103).
Every section has the same size and address in both. The first differing
symbol in `.rodata` is `kernel_config_data`, the `CONFIG_IKCONFIG` gzip blob
between the `IKCFG_ST` and `IKCFG_ED` markers. It is 55989 bytes in build A
and 56019 in the rebuild, so every `.rodata` symbol after it (`config_gz_proc_ops`,
`audit_*`, `seccomp_*`, `bpf_*`, ...) sits at another address. The other
sections differ only where code and tables refer to those symbols: the
`adrp`/`add` immediates in `.text` (`ikconfig_read_current`, `audit_log_start`,
`bpf_map_get`, ...) and the symbol values in `.symtab`.

Both blobs decompress to the same `.config` (`fd9888bb...`), and both have the
same gzip header (`1f8b0800000000000203`: no name, mtime 0, best
compression). Only the compressor differs. The kernel makes the blob with
`cat kernel/config_data | gzip -n -f -9` (`kernel/.config_data.gz.cmd`; the
kernel's `KGZIP` defaults to `gzip`). Run on that `.config`, the command
reproduces:

- build A's blob byte for byte with the host's GNU gzip 1.13 (`/usr/bin/gzip`,
  which the host-tool directory links);
- the rebuild's blob with pigz 2.8, with `-p 1` and with `-p 16`.

In the recipe's native sysroot, `gzip` is pigz. It comes from `pigz-native`,
the provider of `gzip-native` (`PREFERRED_PROVIDER_gzip-native` in
`default-providers.inc`). `kernel.bbclass` adds
`gzip-native:do_populate_sysroot` to `do_deploy[depends]` only, so the
sysroot gets pigz when `do_deploy` runs, after `do_compile`. Build A's logs
show the order:

1. `do_compile` finished at 22:17 and found only the host's gzip on `PATH`.
2. `do_deploy` logged `Installed into sysroot: ['linux-imx',
   'depmodwrapper-cross', 'pigz-native']` (22:53).
3. The forced rebuild's `do_compile` found pigz first.

So which gzip makes the config blob depends on whether `do_deploy` has
already run in the tree, and in a first build on the host's gzip. This
explains build A against the rebuild. Runs 6 and 7 were both first builds, so
it does not explain them, unless their hosts' gzip differed. The second cause
below does.

Fix: the platform-image layer's `linux-imx` bbappend adds `gzip-native` to
`DEPENDS`. The recipe sysroot then holds pigz from `do_prepare_recipe_sysroot`
on, and every `do_compile` compresses the config with the pinned pigz, built
from its sstate. `test/platform_image_kernel_test.sh` checks for the line and
fails on the old tree.

A clean build with that fix (`bitbake -c clean linux-imx`, then `-c compile`,
in build A's tree) embeds the rebuild's 56019-byte blob, so the config blob
is now settled. `vmlinux` still differs from the rebuild's (`da0715fe...`
against `964ed3b9...`), but only in `.notes` (the build id) and in 11 bytes
of `.rodata`, with the same symbol table. The 11 bytes are a 12-character
string in the Vivante GPU driver's `"%s built at %s"` text, next to its
version `6.4.11.p4.1190909`. Build A, the rebuild and this build each have
another 12-hex-digit value there.

`drivers/mxc/gpu-viv/Kbuild` sets `HOST := $(shell hostname)` and passes
`-DHOST=\"$(HOST)\"`. The string is the build container's hostname, its
12-character container id, and occurs once in each `vmlinux` and `Image`.
The two builds of a run share one container and agree. Every lane slice runs
in a new container, so no two runs share a hostname. This is the cross-run
difference in the FAT partition: an `Image` that names its build container.
Run 6's `Image` is gone, so its value is not shown. Nothing else in the
kernel tree reads `HOST`.

Fix: the bbappend passes `HOST="${KBUILD_BUILD_HOST}"` (`oe-host`, as in the
version string) through `EXTRA_OEMAKE`. A make command-line variable
overrides the Kbuild's `:=`, and every `oe_runmake` of the kernel gets it.
The kernel test checks for that line too, and fails on the old tree.

A clean build with both fixes, in the same tree and container, gives these
results:

- `vmlinux` `2e6ddbdc0ce8628c60a2a7c79736b0b4f786cb48a43c1aff78bc59b86d692cda`.
- `Image` `1d46d4035216624bc51923d2b211e7909db34b95eed54dd6086e48c2f8151965`.
- The same `.config`.
- The 56019-byte pigz config blob.
- `oe-host` (then a NUL and `6.4.11.p4.1190909`) where the container id was.
- No occurrence of the container's hostname in `vmlinux` or `Image`.

The string is shorter, so later GPU driver strings and their references
moved. This digest is the one to expect.

These builds do not show that the kernel is reproducible across containers.
A `--repro` run builds twice in one container, so it cannot show it either.

Next: in a new slice, so in another container, run the next full `--repro`.
Compare its deployed `Image` with `1d46d403...` and its wic with this run's
(the FAT partition will differ, because the `Image` changed). If the `Image`
differs again, diff it against this build's files, kept outside the clone
with the earlier ones, the same way.

### Eighth `--repro` run: the two builds are identical; in a new container the kernel `Image` from run 7's inputs equals run 7's (row open)

Date: 2026-11-30, in a new container. Branch tip `823ca44` (row/160-repro7
with run 7's kernel fixes, merged with main: #158 ftpm, the xkmsd recipe, the
xkms-state and tee-data partitions), `BB_NUMBER_THREADS=16`,
`PARALLEL_MAKE="-j 16"` (the container's quota is 16 CPUs), build, download
and host-tool directories under `<build dir>`, outside the clone.
`ARGS=--check` passed (after `make platform-image-hosttools`).

First attempt: build 1 attempted 4732 tasks and stopped at
`xkmsd:do_package_qa`: `ELF binary /usr/bin/xkmsd has relocations in .text
[textrel]`. With CGO the binary is linked by the target gcc, which links PIE,
while Go's default `exe` build mode compiles non-PIC code. Fix:
`xkmsd-build.sh` passes `-buildmode=pie` in `GOFLAGS` (as oe-core's go class
does on aarch64), checked by `test/platform_image_xkmsd_test.sh`. A clean
`bitbake xkmsd` in build 1's tree then passed package QA. (Re-running xkmsd's
`do_configure` in a tree that already configured it fails: base.bbclass runs
`make clean`, and go-xkms's `clean` target needs `go` on `PATH`. A fresh
build does not hit this.)

Second attempt, at the fix commit: build 1 attempted 4861 tasks and
finished. Build 1's artefacts (stamp `20261130045951`):

- `.wic.zst` `337c18530ff00e93b864d9f17c541040e3462a0e1dbb2ee13400e51338f64c2f`;
  decompressed, 1686127616 bytes,
  `165c80e70ba49fc8dcc8eb496bbbfcf7b4d60797f7d6b9b1d3e19b2fc0644cf1`.
- Kernel `Image` (in the boot FAT, by `mcopy`, and as deployed),
  39029248 bytes, `1185e14d84dfa57e73adf0725c7444f4707d1e619ad003cca4c8eeb51dfa8fe0`.
  This is **not** run 7's `1d46d403...`. The kernel's inputs changed: the
  main merge adds `ftpm.cfg` to the kernel's `SRC_URI` (#158), and the
  `.config` is `6b2451b7b6737f0d113b7f4f1a81a3c800a5cc2f6e691781ba0317de71618691`,
  not run 7's `fd9888bb...`. So this digest cannot show whether run 7's fix
  holds across containers.

| Region (512-byte sectors) | Run 7, build A | Run 8, build 1 |
| --- | --- | --- |
| before partition 1 (0-16383: GPT, imx-boot) | `6b6be0b968ab5419...` | `8fb12be2eae381dbdf566ce5e5dc008f3ed28aaa30b9583392117e2b098992d1`, differs (new partition table; imx-boot not yet separated) |
| partition 1 `boot`, FAT (16384-540671) | `8cb671568f5e6e5e...` | `e9c2e146951aa1090d2754653bd31e37826e9f769f1cc5082a9b3ee7574409aa`, differs (other `Image`) |
| partition 2 `root`, ext4 (540672-2637823) | `f4be26600ff1b487...` | `dc7e4859574f1a1b56fafda8fbef9ff76dae24590b86d8946cca9245dc267d86`, differs (xkmsd, tee-nv in the rootfs) |
| partition 3 `xkms-state` (2637824-3162111) | none | `fbd18fcf9730570480ad3afb157786f45c93cb591421b7598efcddb73cde21fc` |
| partition 4 `tee-data` (3162112-3293183) | none | `2be8b2b0e9c45fca116740852f8265c26d3d2efee47f004c043759f28963005c` |
| after the last partition (3293184-3293217, backup GPT) | none | `9cae26e84a1029de69896bfb39345532beac79b03cccfd8fb483f757231f5ed1` |

Build 2 (stamp `20380119031407`, its own `SSTATE_DIR`) attempted 4861 tasks,
all succeeded, and finished at 09:02Z. The compare gives `platform-image-repro:
OK, 6 artefacts identical`, and the output was published to
`.platform-image/out/`: within this run the two builds, on two stamps years
apart, are identical, the wic included, so build 1's table above is build 2's
too.

Build 2's deployed names carry the fixed stamp: the 20 names in its deploy
directory with a 14-digit stamp (kernel, dtbs, modules, image files) all have
`20380119031407`, and none has another; build 1's 20 all have its wall-clock
`20261130045951`. So run 7's `DATETIME` fix reaches every deployed name.

Kernel across containers: this run's `Image` cannot be compared with run 7's,
because its inputs differ (`ftpm.cfg`). So `linux-imx` was rebuilt in this
container from run 7's inputs: a `git worktree` of commit `55d8b9d` (run 7's
kernel fixes, before the main merge) outside the clone, layers from build 2's
fetch (`manifest.lock` is the same at both commits), its own build directory
and `SSTATE_DIR` (build 2's cache attached read-only as `SSTATE_MIRRORS`, so
the toolchain was restored and the kernel's own tasks ran), stamp
`20380119031407`. `bitbake linux-imx` attempted 1026 tasks, 992 not rerun, all
succeeded. Results:

| | Run 7 (previous container) | Run 7's inputs, rebuilt in this container | This run, build 2 |
| --- | --- | --- | --- |
| `.config` | `fd9888bb...` | `fd9888bb5dcf573769dd0ed7278fc6e98228105d1bfc70737cfd6eaf9419dcae`, same | `6b2451b7...` (`ftpm.cfg`) |
| `Image`, 39029248 bytes | `1d46d403...` | `1d46d4035216624bc51923d2b211e7909db34b95eed54dd6086e48c2f8151965`, **same** | `1185e14d...` |
| ten dtbs, concatenated in name order | | `554065386b43118d54b8c22d8f04b584e05e1e971bc1a3f60c2cc3d84ca7fd0e` | the same |

The kernel built from one pinned source and config is now byte-identical
across containers, a fresh `DL_DIR`, fresh host tools and a different build
stamp, so run 7's kernel fixes hold. A later run, in another container, can
compare this run's `Image` (`1185e14d...`) and wic (`165c80e7...`
decompressed) directly. The row stays open until two runs' wic images are
compared at the same inputs.

### Ninth `--repro` run: across containers at the same inputs the whole wic is identical

Date: 2026-11-30, in a new container. Main at `028c949` (run 8's merge, #280;
the one later commit on main, #281, is documents only), so the inputs are run
8's: the same layer pins, `platform-image/` tree, `ftpm.cfg` and partition
layout. `BB_NUMBER_THREADS=16`, `PARALLEL_MAKE="-j 16"` (the container's quota
is 16 CPUs); build, download and host-tool directories under `<build dir>`,
outside the clone, all fresh (empty `DL_DIR`, new buildtools from
`make platform-image-hosttools`). `ARGS=--check` passed. No script or recipe
change was needed.

Build 1 (stamp `20261130110003`) attempted 4861 tasks, all succeeded,
10:59Z to 13:03Z. Build 2 (stamp `20380119031407`, its own `SSTATE_DIR`)
attempted 4861 tasks, all succeeded, and finished at 15:13Z. The compare
gives `platform-image-repro: OK, 6 artefacts identical`, and the output was
published to `.platform-image/out/`.

Each build's `.wic.zst` was decompressed and hashed whole and by region, and
the kernel `Image` copied out of the boot FAT with `mcopy`. Build 1 and build
2 give the same values in every row, so one column stands for both:

| | Run 8, build 1 | Run 9, builds 1 and 2 |
| --- | --- | --- |
| `.wic.zst` | `337c18530ff00e93b864d9f17c541040e3462a0e1dbb2ee13400e51338f64c2f` | the same |
| wic, decompressed, 1686127616 bytes | `165c80e70ba49fc8dcc8eb496bbbfcf7b4d60797f7d6b9b1d3e19b2fc0644cf1` | the same |
| kernel `Image` (boot FAT), 39029248 bytes | `1185e14d84dfa57e73adf0725c7444f4707d1e619ad003cca4c8eeb51dfa8fe0` | the same |
| before partition 1 (0-16383: GPT, imx-boot) | `8fb12be2eae381dbdf566ce5e5dc008f3ed28aaa30b9583392117e2b098992d1` | the same |
| partition 1 `boot`, FAT (16384-540671) | `e9c2e146951aa1090d2754653bd31e37826e9f769f1cc5082a9b3ee7574409aa` | the same |
| partition 2 `root`, ext4 (540672-2637823) | `dc7e4859574f1a1b56fafda8fbef9ff76dae24590b86d8946cca9245dc267d86` | the same |
| partition 3 `xkms-state` (2637824-3162111) | `fbd18fcf9730570480ad3afb157786f45c93cb591421b7598efcddb73cde21fc` | the same |
| partition 4 `tee-data` (3162112-3293183) | `2be8b2b0e9c45fca116740852f8265c26d3d2efee47f004c043759f28963005c` | the same |
| after the last partition (3293184-3293217, backup GPT) | `9cae26e84a1029de69896bfb39345532beac79b03cccfd8fb483f757231f5ed1` | the same |

The partition table (`sgdisk -p`) is the four partitions above, at the same
sectors as run 8's. Even the compressed `.wic.zst` is byte-identical to run
8's, across two containers, three build stamps (run 8's `20261130045951`, this
run's `20261130110003` and `20380119031407`) and separate download and
sstate caches.

Result: at the same inputs the whole wic image is identical across
containers, as well as between the two builds of one run. No region differs,
so no cause is open. The row's reproducibility question is answered for
`trusted-imx95-image` at main `028c949`; the image stays provisional (the BSP
baseline is the owner's, #14) and was not flashed.

### Tenth `--repro` run: the IMA inputs (#284), the two builds identical, every change tied to an IMA input

Date: 2026-11-30, in a new container. Main at `b02909d` (#288 added IMA). The
platform inputs changed since run 9 are the IMA ones only (`git diff --stat
028c949 b02909d -- platform-image scripts`): `ima.cfg` in the linux-imx
bbappend, the `trusted-imx95-ima-policy` recipe (`/etc/ima/ima-policy`) in the
image, the systemd bbappend (`PACKAGECONFIG` keeps `ima`), and
`kernel-required.txt` and `hsm-self-defence-check.py`, which the build does not
read. `BB_NUMBER_THREADS=16`, `PARALLEL_MAKE="-j 16"` (the container's quota is
16 CPUs). Build, download and host-tool directories were fresh, under `<build
dir>`, outside the clone. `ARGS=--check` passed. No script or recipe change was
needed.

Build 1 (stamp `20261130184039`) attempted 4879 tasks (run 9: 4861; the
policy recipe adds the rest), all succeeded, in 7520 s. Build 2 (stamp
`20380119031407`, its own `SSTATE_DIR`) attempted 4879 tasks, all succeeded,
and finished at 22:56Z. The compare gives `platform-image-repro: OK, 6
artefacts identical`. The output was published to the artefacts directory.
Build 1 and build 2 give the same values in every row below, so one column
stands for both.

Run 9's inputs were also rebuilt in this container: a `git worktree` of
`028c949` outside the clone, its own build directory and `SSTATE_DIR`, build
2's cache as `SSTATE_MIRRORS` (a `site.conf`, so `ALLOW_DIRTY=1`; recorded
dirty), stamp `20380119031407`. It attempted 4861 tasks, 4647 restored, all
succeeded. Its wic is run 9's, byte for byte: `.wic.zst` `337c1853...`, whole
`165c80e7...`, every region in run 9's table, `Image` `1185e14d...`. So
three containers now give the same image at those inputs. The rebuild is also
the reference for the file-level comparisons below.

| | Run 9 (and run 9's inputs rebuilt here) | Run 10, builds 1 and 2 |
| --- | --- | --- |
| `.wic.zst` | `337c18530ff00e93b864d9f17c541040e3462a0e1dbb2ee13400e51338f64c2f` | `c1b96430254539053d71472f7787ea1779c748a2bca0e66a7aa16c065a0f19ee`, differs |
| wic, decompressed, 1686127616 bytes | `165c80e70ba49fc8dcc8eb496bbbfcf7b4d60797f7d6b9b1d3e19b2fc0644cf1` | `fb81710bef3d0af62ec61802738eea03bb265b16be4412a2bd19444224e7d628`, differs (same size) |
| kernel `Image` (boot FAT) | 39029248 bytes, `1185e14d84dfa57e73adf0725c7444f4707d1e619ad003cca4c8eeb51dfa8fe0` | 39160320 bytes, `4d8752982f2d0938ac4125c8e2e182ea8c5c83afd3569e1fe49b59f1f8dda801`, differs: `ima.cfg` |
| kernel `.config` | `6b2451b7b6737f0d113b7f4f1a81a3c800a5cc2f6e691781ba0317de71618691` | `571ec87fb7015dbbe69f73a62c08937a55ba852a507c5cd8dee2f72138bad717`, differs: `ima.cfg` |
| before partition 1 (0-16383: GPT, imx-boot) | `8fb12be2eae381dbdf566ce5e5dc008f3ed28aaa30b9583392117e2b098992d1` | the same |
| partition 1 `boot`, FAT (16384-540671) | `e9c2e146951aa1090d2754653bd31e37826e9f769f1cc5082a9b3ee7574409aa` | `e3bd2406af2014da63db0a64485b7264abd1b77607b8cbee5329d05e42af4fd2`, differs: `Image` only |
| partition 2 `root`, ext4 (540672-2637823) | `dc7e4859574f1a1b56fafda8fbef9ff76dae24590b86d8946cca9245dc267d86` | `ad72f3b5e338c230a536784894e6fe68a9ea1b12b2d077c3e81c9c7d10152130`, differs: `/etc/ima/ima-policy` only |
| partition 3 `xkms-state` (2637824-3162111) | `fbd18fcf9730570480ad3afb157786f45c93cb591421b7598efcddb73cde21fc` | the same |
| partition 4 `tee-data` (3162112-3293183) | `2be8b2b0e9c45fca116740852f8265c26d3d2efee47f004c043759f28963005c` | the same |
| after the last partition (3293184-3293217, backup GPT) | `9cae26e84a1029de69896bfb39345532beac79b03cccfd8fb483f757231f5ed1` | the same |

The partition table (`sgdisk -p`) is unchanged: the same four partitions at
the same sectors. Each changed region, against run 9's inputs rebuilt here:

- Boot FAT: the 12 files were copied out with `mcopy` and compared one by one.
  Only `Image` differs. The ten dtbs and `tee.bin` are identical (the ten dtbs
  concatenated in C-locale name order: `8e628d16...` in both). The `.config`
  diff is the `ima.cfg` options (`IMA`, PCR 10, `ima-ng`, SHA-256 default
  hash, `IMA_READ_POLICY`, `IMA_APPRAISE` and `IMA_WRITE_POLICY` not set, and
  the defaults IMA brings) plus three options IMA's own `select`s set
  (`security/integrity/ima/Kconfig` of the pinned kernel, lines 9, 11 and 14):
  `CRYPTO_SHA1` from `m` to `y`, `SECURITY_PATH=y`, and `TCG_CRB=y` (selected
  when `TCG_TPM` and `ACPI` are set; it was not set before). `Image` grows by 131072 bytes.
- Root ext4: the two rootfs archives were compared member by member (content
  digest, type, mode, owner, link target, mtime). Of 2786 and 2788 members the
  only difference is two added members, `./etc/ima` and
  `./etc/ima/ima-policy` (1008 bytes, mode 0644, root, mtime
  `SOURCE_DATE_EPOCH`). In the ext4 the file's content equals the layer's
  `ima-policy` (`4d47adef...`). `dumpe2fs -h` differs only in free blocks and
  free inodes (two fewer of each: the directory and the file) and the
  superblock checksum. The UUID, sizes and features are the same. Nothing
  else in the root file system changed: systemd's files are byte-identical,
  so the systemd bbappend's `PACKAGECONFIG` change (`ima` was already in
  OE-core's default list) changes no built file.

Result: with the IMA inputs the image stays reproducible. The two builds of
this run are identical, on two stamps years apart. Every region that differs
from run 9 is explained by an IMA input: the boot FAT by `ima.cfg` through the
kernel `Image`, and the root file system by `/etc/ima/ima-policy`. The other
regions are unchanged. No region is unexplained, so no cause is open. The
image stays provisional (#14) and was not flashed.

## Checking an output directory (provisional)

`scripts/platform-image-verify.sh [--allow-dirty] OUT [LOCK]`, or
`make platform-image-verify OUT=<dir>` (`ALLOW_DIRTY=1` for `--allow-dirty`; empty or `0` is off, any other value is an error),
checks that an output directory came from this checkout's pins. It is offline
and needs no bitbake. It fails, naming every problem, when: `SHA256SUMS` does
not verify or OUT holds an unlisted file (the compare script's own check, which
it calls); `build-info.txt` lacks a key or has one twice; `machine=`,
`manifest_commit=` or a `layer_*_commit=` differs from `LOCK` (default
`platform-image/manifest.lock`), or a layer is missing or extra;
`platform_image_dirty=yes` without `--allow-dirty`; or a target in `targets=`
has no `.spdx.json` listed; or the production target `trusted-imx95-image` has
no listed `.manifest`, an empty one, or one that names a package the debug
recipe adds (`IMAGE_INSTALL:append` in `trusted-imx95-image-debug.bb`, read
from that file, so the list is not typed twice; exit 2 if it cannot be parsed).
A package is matched by its whole name, so `gdbserver` is not `gdb`. The
production manifest must also name no package manager (`rpm`, `opkg`, `dnf`,
`apt`, `dpkg`: a list in the script, because the debug recipe installs one
through the `package-management` image feature, not a package name; a
provisional default, pending #14), again matched by whole name. The debug
target's manifest is not checked. Exit 0 is OK, 1 a mismatch, 2 a usage error.

A consumer runs it before AHAB signing (#14 Q4 (b)) or provisioning. It has
passed on real artefacts: the first build's output, and on 2026-11-27 the debug
output and both `--repro` outputs (see the results section below). Its stub
test is `test/platform_image_verify_test.sh`.

## Operator procedure (provisional, the EULA is accepted)

For a run with the NXP EULA accepted: the owner accepted it on 2026-11-24 and
the conf template sets `ACCEPT_FSL_EULA`; no step below sets it.

1. `make platform-image-hosttools`, then `source` the `env.sh` it prints.
2. `make platform-image ARGS=--check`: names missing host tools; builds nothing.
3. `make platform-image ARGS=--repro`: two builds and the compare; the output is
   published to `.platform-image/out/` only when they match. Add `PI_DEBUG=1`
   to build `trusted-imx95-image-debug` too.
4. `make platform-image-verify OUT=.platform-image/out`: the pins, the SBOMs and
   the production manifest check (see "Checking an output directory"). Add
   `ALLOW_DIRTY=1` only if `platform_image_dirty=yes` is expected, and say so.
5. Write back into this file, under "The first build": the sha256 of each
   artefact from `SHA256SUMS`; wall time of each build and the disk used;
   every failure, with the task and the message; the compare result (match, or
   the artefact and both hashes); and the verify result. Replace the "no image
   was built" result and the "not run" notes in the same commit.

If a step fails, stop there and record it; do not work around the compare or the
verify (neither has an exception option).

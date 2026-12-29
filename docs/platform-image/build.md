# Platform image build configuration

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

This page describes how the platform image is configured, built and checked. The choices are the accepted ones;
[owner-questions.md](../owner-questions.md#platform-image) records each, and says which question is still open.

## What is in the tree

- `platform-image/manifest.lock`: the pins. NXP's manifest repository at the
  commit tag `lf-6.18.37-2.1.0` peels to, the manifest file
  `imx-6.18.37-2.1.0.xml`, and every project the manifest lists (19 layers),
  each with its repository, path and 40-hex commit. The commit is the manifest
  file's, or the one the tag peels to for the three layers the manifest names
  by tag.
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
  `__pycache__` directories of every layer checkout (else it fails closed). It
  fetches the pinned layers, writes the build directory's conf from the
  templates, runs `bitbake -p`, then `bitbake -e` for `trusted-imx95-image` and
  `trusted-imx95-image-debug`. It checks that the effective `MACHINE` is the
  lock's, `DISTRO` is `local.conf.template`'s, `INIT_MANAGER` is the distro's,
  and that neither `IMAGE_FEATURES` nor `EXTRA_IMAGE_FEATURES` holds `debug-tweaks`,
  `empty-root-password`, `allow-empty-password` or `allow-root-login`. It
  also checks that the fTPM's NV backend is `reefs` or `rpmb`, is the one
  `scripts/ftpm-nv-select.sh` selects and is the one `optee-os` uses, and that
  the fTPM's EK has handle `0x81010001` and algorithm `rsa2048`. With `rpmb`
  it skips the debug image, after proving that the image refuses `rpmb`.
  `BB_NUMBER_THREADS` and `PARALLEL_MAKE` default to the processor count, at
  most 16; set them in the environment to change them (`PARALLEL_MAKE` takes the
  form `-j 8`). It refuses to overwrite a
  `build/conf/local.conf` or `bblayers.conf` that differs from the templates,
  unless `PLATFORM_IMAGE_PARSE_FORCE=1`. It builds no image.
- `scripts/platform-image-kernel-config.sh`, `make platform-image-kernel-config`:
  the kernel configuration check, run on a build host after the parse check.
  In the same build directory it runs `bitbake linux-imx -c configure`, finds
  the generated `.config` (`B` from `bitbake -e linux-imx`) and checks it
  against `platform-image/kernel-required.txt`, the one table
  `test/platform_image_kernel_test.sh` also checks the five fragments against.
  A required `n` holds when the symbol is "is not set" or absent. It then runs
  `scripts/platform-image-dt-check.sh --kconfig-only` on the same `.config`:
  the SMMUv3 driver, IOMMU support and strict invalidation must be on.
- `scripts/platform-image-layer-check.sh`, `make platform-image-layer-check`:
  the layer check, run on a host with the fetched tree (`make platform-image-fetch`;
  no bitbake). It reads the BBLAYERS paths of `platform-image/conf/bblayers.conf.template`
  and fails when a listed layer has no `conf/layer.conf`, when a `LAYERDEPENDS`
  entry names a collection no listed layer provides, or when a layer's
  `LAYERSERIES_COMPAT` shares no series with openembedded-core's
  `LAYERSERIES_CORENAMES`. Version constraints (`name:N`) are reported, not enforced. It parses the
  files as text, so it is weaker than bitbake's own parse. Its stub-tree test is
  `test/platform_image_layer_check_test.sh`.
- `scripts/platform-image-hosttools.sh`, `make platform-image-hosttools`: sets
  up a non-root build host in a cache directory: Yocto buildtools-extended 6.0.1
  (checked against its pinned and published sha256, failing closed) and the
  apt-fetched cpio, diffstat, file, gawk and socat, then writes an `env.sh` to
  source before `make platform-image-parse`, `make platform-image-kernel-config`
  or `make platform-image`. Its stubbed test is
  `test/platform_image_hosttools_test.sh`.
- `scripts/platform-image-verify.sh`, `make platform-image-verify OUT=<dir>`:
  checks a published output directory against `platform-image/manifest.lock`,
  offline, with no bitbake (see "Checking an output directory" below). Its
  stubbed test is `test/platform_image_verify_test.sh`.
- `test/platform_image_test.sh`, in `make test`: offline checks of the lock,
  the machine name, the distro file, the templates against the lock, and the
  absence of root-login relaxations (`debug-tweaks` and the like) in the image
  metadata.

The build-host run is recorded in [build-host-check.md](build-host-check.md),
with a "repeat this run" section.

Both build-host targets, `make platform-image-parse` (the metadata check) and
`make platform-image-kernel-config` (the kernel-config check), need bitbake
and the network, and **CI does not run them yet** (provisional, pending a
build-host CI runner). Their stub-driven tests, `test/platform_image_parse_test.sh`
and `test/platform_image_kernel_config_test.sh`, run in `make test`.

## Build-system choices

| Choice | What is built |
|---|---|
| Build system | Yocto with NXP meta-imx |
| BSP baseline | manifest imx-6.18.37-2.1.0, every layer at the manifest's commit; the release `system-manager/sm.lock` already pins |
| Distro | our own headless distro, based on `poky.conf`; it sets the `fsl` override, the generic Armv8.2-A tuning with the crypto extension, and PAM |
| Signing | AHAB signing a separate step after the build, not inside it |

## The image recipes

Files:
`platform-image/recipes-core/images/trusted-imx95-image.bb` (production) and
`trusted-imx95-image-debug.bb` (debug, requires the production one and never
holds production keys). `conf/layer.conf` adds the layer's recipes and its
bbappends to `BBFILES`. `test/platform_image_test.sh` checks that each
unindented assignment in these two recipes and the distro file has a comment
block directly above it, and that any line of the block contains `.md`, a page
under `https://docs.yoctoproject.org/`, a class of a layer that `manifest.lock`
pins, or MISSING. Any text that contains `.md` passes. The test skips an
assignment to a flag (`name[flag]`). It does not check that the cited path, page
or class exists, or that it supports the setting.

| Setting | Where | Why |
|---|---|---|
| `require recipes-core/images/core-image-minimal.bb` | production image | the image starts from OE-core's minimal pattern, not an `fsl-image-*` or `imx-image-*` one |
| `IMAGE_FEATURES += "read-only-rootfs"` | production image | a read-only root file system; dm-verity comes later |
| `IMAGE_INSTALL = "packagegroup-core-boot ..."` | production image | only the boot packagegroup and what the image needs (`firmware-ele-imx` comes from the machine) |
| `IMAGE_INSTALL` additions | production image | xkmsd, `enclave-access`, `gbe-network`, `systemd-watchdog`, `optee-client`, `trusted-imx95-tee-nv`, `trusted-imx95-ima-policy` and `trusted-imx95-ftpm-ek`. The last one brings in `tpm2-tools` |
| `IMAGE_FSTYPES`, `IMAGE_CMD_TAR` | production image | a `wic` image, and a `tar` archive that keeps extended attributes and ACLs, for the reproducibility check |
| `WKS_FILE` | production image and distro | `trusted-imx95.wks.in`, with fixed partition, disk and file-system identifiers |
| `IMAGE_BOOT_FILES:remove` | production image | leaves the BSP's Cortex-M7 demos out of `/boot` |
| `trusted_imx95_clear_suid`, `trusted_imx95_no_suid` | production image | clears the setuid and setgid bits of fifteen files, then fails the build if any file still has one |
| a check of the fTPM's EK | production image | the image is skipped when a conf sets the EK handle or algorithm to anything but `0x81010001` and `rsa2048` |
| `SUMMARY` | both images | MISSING: documentation only |
| `IMAGE_FEATURES += "tools-debug package-management"` | debug image | debug tools and a package manager only in the debug image; no `debug-tweaks`: the login policy is not relaxed in the debug image |
| `IMAGE_INSTALL:append = " bash gdb strace imx-test"` | debug image | the shells and debug tools the production image leaves out |
| `IMAGE_INSTALL:append = " openssh-sshd trusted-imx95-debug-ssh-key"`, `ROOTFS_POSTPROCESS_COMMAND += "trusted_imx95_sshd_key_only"` | debug image | the debug image, and only it, is reached over ssh, key-only (below, "Reaching the debug image") |
| `IMAGE_INSTALL:append = " tpm2-tools"`, `" trusted-imx95-xkmsd-dev"` | debug image | TPM tools for bring-up, and the development xkmsd profile on software keys ([xkmsd.md](xkmsd.md)) |
| a check of `TRUSTED_IMX95_FTPM_NV` | debug image | `rpmb` is for production devices only, so the debug image refuses it |
| `INIT_MANAGER = "systemd"` | distro | systemd 259.5 on wrynose |
| `KERNEL_DEVICETREE` | distro | one device tree, `imx95-19x19-frdm-pro-trusted.dtb`; the BSP's ten are removed by name (below, "Device tree") |
| `SYSTEM_MANAGER_MONITOR_MODE = "0"` | distro | no System Manager debug monitor in the product image |
| `DISTRO_FEATURES:remove`, `DISTRO_FEATURES_OPTED_OUT`, `IMAGE_FEATURES:remove` | distro | headless: no display stack, audio or wireless |
| `DISTRO`, `DISTRO_NAME`, `DISTRO_VERSION` | distro | MISSING: naming choices of this layer |
| `BBFILES`: `recipes-*/*/*.bb` and `recipes-*/*/*.bbappend` | layer.conf | the layer's recipes and its appends to BSP recipes |

The production image leaves out shells, debug tools, test suites and a package
manager. The debug image adds them and never holds production keys.

### Reaching the debug image

The debug image, and only it, runs OpenSSH's server (`openssh-sshd`; not
dropbear). Login is by key only: `trusted_imx95_sshd_key_only`, a rootfs
post-process step of the debug image, writes `PermitRootLogin
prohibit-password`, `PasswordAuthentication no` and
`KbdInteractiveAuthentication no` first in `/etc/ssh/sshd_config` and in
`/etc/ssh/sshd_config_readonly` (the file `sshd` reads on the read-only root),
and `sshd` takes the first value of a keyword. No image feature that allows a
password, an empty one or root login with one (`debug-tweaks`,
`allow-empty-password`, `empty-root-password`, `allow-root-login`) is set. The
production image installs no ssh server; `test/platform_image_test.sh` fails
if it names one, and the rootfs audit (`rootfs-audit.md`, check g) fails on
an `sshd` in a production archive and on password login in a debug one
(`--profile debug`).

Root's `authorized_keys` comes from the `trusted-imx95-debug-ssh-key` recipe
(`recipes-core/debug-ssh/`), which installs the public key file that
`local.conf` names. The key file is outside this repository; no key is
committed. To build the debug image:

1. Make or pick a key pair on the machine you connect from, for example
   `ssh-keygen -t ed25519 -f <dir>/debug-key`, with `<dir>` outside this
   repository.
2. Set `TRUSTED_IMX95_DEBUG_SSH_PUBKEY` to the absolute path of
   `<dir>/debug-key.pub`. The file holds OpenSSH public keys only, one per
   line, with no key options.
3. Build the image. With `make platform-image PI_DEBUG=1`, pass the
   variable through BitBake's environment, as shown below for the parse. The
   script refuses a `conf/local.conf` that differs from the template, and
   `PLATFORM_IMAGE_BUILD_FORCE=1` overwrites the edit. With a direct
   `bitbake trusted-imx95-image-debug`, set it in the build's
   `conf/local.conf` (`local.conf.template` has the line, commented out).

With the variable unset, not an absolute path, naming a file inside the
repository or no readable file, the key recipe skips itself at parse and a
build of the debug image stops with the reason, which names the variable.
`make platform-image-parse` stops too: `bitbake -p` and the production
image's check pass, then `bitbake -e trusted-imx95-image-debug` fails with
`Nothing RPROVIDES 'trusted-imx95-debug-ssh-key'`, as the debug image still
installs the skipped recipe, and the run prints no OK line. The parse refuses
an edited `build/conf/local.conf`, so to check both images give it a
throwaway public key file outside the tree through BitBake's environment,
adding the variable to the passthrough list already set (the host-tools
environment sets one, and a build host may add more, such as `LOCPATH`), not
replacing it:

```sh
TRUSTED_IMX95_DEBUG_SSH_PUBKEY=<dir>/throwaway.pub \
BB_ENV_PASSTHROUGH_ADDITIONS="${BB_ENV_PASSTHROUGH_ADDITIONS:-} TRUSTED_IMX95_DEBUG_SSH_PUBKEY" \
	make platform-image-parse
```

The script adds its own names to that list too.
`do_install` stops on a line of the file that is not an OpenSSH public key,
a private key among them.

On the board, the debug image's `sshd` generates its host keys at first start
in a writable run-time directory (the root is read-only), so they change at
every boot: check the host key out of band, on the serial console, before
trusting it. Connect with `ssh -i <dir>/debug-key root@<board address>`.

Reproducible builds and the SBOM stay at Yocto's defaults: the fallback
`SOURCE_DATE_EPOCH`, the fixed `REPRODUCIBLE_TIMESTAMP_ROOTFS` and `create-spdx`
(SPDX 3.0) are on. `test/platform_image_test.sh` fails if `layer.conf`, a
distro file, a conf template or an image recipe names one of the first two
outside a comment. For `create-spdx` it looks only for a removal: `:remove` on
`INHERIT`, or `:remove` or `-=` on `INHERIT_DISTRO`. It does not detect a plain
assignment that leaves the class out.

`make platform-image-repro-check REPRO_A=<deploy dir> REPRO_B=<deploy dir>`
(`scripts/platform-image-repro-check.sh`) compares two builds. On the build
host: build the image twice from clean (separate `TMPDIR`s, same inputs), then
pass the two deploy directories (`tmp/deploy/images/<machine>`). It needs no
network and is not in CI. It compares byte for byte the fTPM TA's stripped ELF,
`tee.bin`, `Image` and the `imx95-19x19-frdm-pro*.dtb` files, and the `.wic`'s
`boot` and `tee-data` partitions (by GPT name) with the GPT entries' names,
starts and sizes; and from the rootfs archive (`IMAGE_FSTYPES += "tar"`,
provisional, added for this check) each member's name, type, mode, user and
group (number and name), device numbers, link target, content hash, extended
attributes and ACLs. The `.wic` or archive of one image in several
compressions must unpack to the same bytes. It does not compare the root
partition byte for byte (its content is the rootfs archive's), so not the
`.wic` digest either, nor the GPT GUIDs.

It prints each difference. A file or partition difference shows both SHA-256s,
a GPT difference shows both entry lists, and a rootfs difference names the
first member that differs. A dated device-tree file that no undated name links
to is a difference. The script exits 1 for a difference and 2 for a usage error, a
missing or unreadable directory, or no `python3`; `make` exits 2 for all of them.

With a debug build (`PI_DEBUG=1`) a deploy directory holds the production and
the debug image: the `.wic` and the rootfs archive of each image are compared
by image name, each line starts with that name, and an image in one directory
only is a difference. A `.wic` or rootfs archive name that is a dangling link
(its target gone) is a difference too, named relative to its deploy directory,
not an absent image.
See also [docs/ftpm/build.md](../ftpm/build.md#reproducible-build).

Open, MISSING, and deliberately not set: `BB_NO_NETWORK`, hash equivalence, the `SPDX_INVOKED_BY` and
`SPDX_ON_BEHALF_OF` fields (the release statement holds the build's provenance), the `SPDX_INCLUDE_*` fields
([plan 885](../plans/885.md#slices), slice 13), the xkmsd package's key custody (no enclave backend at the pin; see
[xkmsd.md](xkmsd.md)), and any login-policy image feature in the production image.

## Firmware TPM

The image carries a firmware TPM (SPEC row `ftpm`): the kernel driver fragment `ftpm.cfg`, OP-TEE
with the fTPM as an early TA, and tpm2-tools. The production image carries tpm2-tools too, because
`trusted-imx95-ftpm-ek`, which creates the EK, needs it. What is built, each default and what is left
for the build host: [ftpm/build.md](../ftpm/build.md).

## Kernel hardening fragment

`platform-image/recipes-kernel/linux/linux-imx_%.bbappend`
adds five kernel-yocto fragments from `files/` to meta-imx-bsp's
`linux-imx_6.18.bb`: `hardening.cfg`, `ftpm.cfg`, `ima.cfg`, `xkmsd-node.cfg`
and `watchdog.cfg`. That recipe accepts fragments and rejects
`DELTA_KERNEL_DEFCONFIG`. `test/platform_image_kernel_test.sh` checks the
fragments offline against `platform-image/kernel-required.txt`, and
`hardening.cfg` against its own list of reviewed symbols. The table below is
`hardening.cfg`.

| Setting group | Status |
|---|---|
| The KSPP options with a plain value and no expected driver impact (`HARDENED_USERCOPY`, the SLAB and page-allocator randomisation, `LIST_HARDENED`, `FORTIFY_SOURCE`, `INIT_ON_ALLOC_DEFAULT_ON`, `DEFAULT_MMAP_MIN_ADDR=65536`, `SLAB_MERGE_DEFAULT`, `LDISC_AUTOLOAD`, `LEGACY_PTYS`, `LEGACY_TIOCSTI` off, and the rest of `hardening.cfg`) | decided |
| `DEVMEM`, `DEVPORT`, `KEXEC`, `KEXEC_FILE`, `CRASH_DUMP` off | decided |
| `PANIC_ON_OOPS=y`, `PANIC_TIMEOUT=-1`, `MAGIC_SYSRQ_DEFAULT_ENABLE=0xb0` | decided |

Not set: `STATIC_USERMODEHELPER` (it needs a helper path; an empty path would
block every usermode helper).

Deliberately not set, left to the owner (#14): `MODULES=n` and `MODULE_SIG_FORCE` with its signing key (out-of-tree BSP
modules, key custody and reproducibility); lockdown (its debugfs conflict is unconfirmed). Deliberately not set:
`COMPAT=n` (vendor binaries may be 32-bit); the options with a runtime cost; symbols 6.18
removed; and every toolchain-dependent option (`SHADOW_CALL_STACK`, `CFI_CLANG`, `ARM64_BTI_KERNEL`, `ARM64_MTE`,
`KASAN_HW_TAGS`, `UNWIND_PATCH_PAC_INTO_SCS`), which need a real cross build.

Nothing in this layer disables debugfs, in either image: no fragment, recipe,
systemd unit or kernel command line sets or masks it.

`make platform-image-kernel-resolve` resolves all five fragments with Kconfig,
without bitbake. The recorded run used the
kernel pin in `platform-image/manifest.lock` (`nxp-imx/linux-imx` tag
`lf-6.18.37-2.1.0`, commit `6e694eda40aabd6671fca82b5416dbd76beeebb9`; its
`KBUILD_DEFCONFIG:mx9-generic-bsp`, `imx_v8_defconfig`, read from
`linux-imx_6.18.bb` at the pinned meta-imx commit), the Arm GNU Toolchain
`15.2.rel1` of `secure-world/bsp.lock` (SHA-256 checked), then
`make imx_v8_defconfig`, `merge_config.sh -m` with `hardening.cfg`, `ftpm.cfg`,
`ima.cfg`, `xkmsd-node.cfg` and `watchdog.cfg` in SRC_URI order, and
`make olddefconfig`. Result: 106 kept, 0 dropped. That is every assignment of
the five fragments (31 in `hardening.cfg`, 2 in `ftpm.cfg`, 12 in `ima.cfg`,
5 in `xkmsd-node.cfg`, 3 in `watchdog.cfg`) and all 53 lines of
`kernel-required.txt`. The resolved `.config` has SHA-256
`681d911eb66a53bf58e00971d2cab1a17233e5d6a924fb5fb1018674211da4fa`.
`olddefconfig` printed no warning.

| Dropped symbol | Fragment | Reason Kconfig gives |
|---|---|---|
| none | | |

To run it: `make platform-image-kernel-resolve` on an x86_64 Linux host
with network access and git, make, tar, sha256sum, curl, gcc, flex and bison on
PATH (the script checks for them before it fetches anything). With
`scripts/platform-image-kernel-resolve.sh --toolchain <dir>`, curl and an
x86_64 Linux host are not required. It fetches the pinned tag,
refuses it unless it peels to `kernel_commit`, and reuses the secure-world
toolchain cache. It prints one `kept` or `dropped` line per symbol, keeps
the step logs and the resolved `.config` under
`$XDG_CACHE_HOME/trusted-imx95/kernel-resolve/work`, and exits 1 on any drop (`make` then exits 2).
A host without root can unpack Debian's `flex`, `bison` and `m4` packages
(`apt-get download`, then `dpkg-deb -x`) and put them on PATH through
wrappers that set `M4` and `BISON_PKGDATADIR`, as
`scripts/platform-image-hosttools.sh` does for its tools.
`test/platform_image_kernel_resolve_test.sh` checks the script offline
against a stub kernel tree.

Real builds have compiled the kernel `Image`
([real-build-checks.md](real-build-checks.md)). Not verified: that the BSP
drivers work with these options on a board. Kconfig reads
`MAGIC_SYSRQ_DEFAULT_ENABLE` as hex, so the fragment writes `0xb0` (sync 0x10,
remount read-only 0x20, reboot 0x80).

## Hardware watchdog

A hung image is to reset itself through the A55 hardware watchdog
(wdog3, driver `imx7ulp_wdt`). The watchdog stays software-enabled; no fuse
and no System Manager setting changes.

- Kernel: the fragment `platform-image/recipes-kernel/linux/files/watchdog.cfg`,
  added to SRC_URI by `linux-imx_%.bbappend`, sets `CONFIG_WATCHDOG`,
  `CONFIG_IMX7ULP_WDT` and `CONFIG_WATCHDOG_HANDLE_BOOT_ENABLED` to `y`. The
  watchdog section of `platform-image/kernel-required.txt` lists the same
  symbols, and `test/platform_image_kernel_test.sh` checks the two against
  each other. `CONFIG_WATCHDOG_NOWAYOUT` is left unset.
- systemd: the recipe `platform-image/recipes-core/systemd-watchdog`, which
  `trusted-imx95-image.bb` installs, puts the drop-in
  `system.conf.d/watchdog.conf` under the systemd unit directory with
  `RuntimeWatchdogSec=30s` (systemd opens the device and pings it while it
  runs) and `RebootWatchdogSec=10min` (the timeout kept armed across a
  reboot). `test/platform_image_recipe_check_test.sh` refuses either key
  missing, `0` or `off`.

The wdog3 driver rounds a timeout to the nearest value the hardware allows,
so the timeout in effect may differ from the configured one; only the board
shows it. Not verified: a watchdog timeout and reset on a board.

On a timeout of `WDOG3` or `WDOG4` the System Manager resets the A55 machine
(`lm_reset`): owner question 242 of [owner-questions.md](../owner-questions.md),
answered in [plan 379](../plans/379.md#open-questions), Q3. The setting is
recorded in [fault-posture.md](../system-manager-config/fault-posture.md#2-the-patched-pro-file).

## Verified and not verified

Verified offline by `test/platform_image_test.sh`: the two image recipes, the
BBFILES line, the absence of overrides of the reproducible and SBOM defaults,
and, against a local stub repository, that the fetch script fails with
"checked out X, the lock pins Y" for a pin on an annotated tag object.
`meta-imx` at its tag has the machine `imx95-19x19-lpddr5-frdm-pro`. The distro file requires `poky.conf`, not NXP's
`fsl-imx-fb-minimal`.

Verified on a build host ([build-host-check.md](build-host-check.md)): the
fetch, `bitbake -p` and `bitbake -e` of both images, the kernel `.config`
generated by `bitbake linux-imx -c configure`, and full builds of both images
(see "Reproducibility status"). The NXP EULA is accepted in
`local.conf.template` (`ACCEPT_FSL_EULA = "1"`).

The rootfs contents are checked offline by the audit in [rootfs-audit.md](rootfs-audit.md). On the recorded real
builds it failed on setuid files only ([real-build-checks.md](real-build-checks.md#checks-on-each-build), finding 1).
The image recipe now clears those bits and fails the build if one is left. No audit of a real build made after that
change is recorded. The production image also carries `tpm2-tools`, so an audit of an image of this tree is expected
to fail ([the open point](rootfs-audit.md#open-tpm2-tools-in-the-production-image)).

## Device tree

The image builds and deploys one device tree, `imx95-19x19-frdm-pro-trusted.dtb`, and a boot must load that file.
Its source is the layer's `platform-image/recipes-kernel/linux/files/imx95-19x19-frdm-pro-trusted.dts`: the
BSP's `imx95-19x19-frdm-pro.dts` plus a `no-map` reservation over the System Manager's secure window
`SM_SECURE_BASE`..`SM_SECURE_END` of `secure-world/bsp.lock` (`0x8A000000`-`0x8DFFFFFF`), and the default CMA
pool's `alloc-ranges` moved above it. What it reserves and why is in
[linux-reservations.md](../secure-world/linux-reservations.md#the-images-device-tree).

- The kernel append (`linux-imx_%.bbappend`) names the source in `SRC_URI`; its task `do_trusted_dts`, after
  `do_patch`, copies it into the kernel's `arch/arm64/boot/dts/freescale/` and adds one
  `dtb-$(CONFIG_ARCH_MXC) += imx95-19x19-frdm-pro-trusted.dtb` line to that directory's `Makefile`. It is compiled
  by the pinned kernel's own dtc, like the BSP's board trees.
- The distro configuration sets `KERNEL_DEVICETREE = "freescale/imx95-19x19-frdm-pro-trusted.dtb"`. The plain
  assignment replaces only the machine's base value: meta-imx-bsp's machine configuration adds the BSP's
  `imx95-19x19-frdm-pro.dtb` and nine variants with an `:append` under the `use-nxp-bsp` override, and bitbake
  applies an `:append` after every assignment, so a real build deployed all eleven blobs. The distro
  configuration therefore also removes the ten by name with one `KERNEL_DEVICETREE:remove` line, the only
  operation bitbake applies after an `:append`. The image does not build or deploy `imx95-19x19-frdm-pro.dtb`,
  its `-root` variant (SMMU disabled) or any other variant; each of them fails the secure-window check
  ([dma-posture.md](../secure-world/dma-posture.md)). A variant a later BSP adds is deployed, and the image
  build's device-tree gate refuses it until it is added to the removal. A use that needs a variant's overlay gets
  no blob until the overlay is rebuilt on this tree.
- `scripts/platform-image-build.sh` publishes `imx95-19x19-frdm-pro-trusted.dtb` with `Image` and
  `imx-boot.tagged`, and dies before bitbake builds anything when the effective `KERNEL_DEVICETREE` does not list it.
  After bitbake it runs the device-tree gate, `scripts/platform-image-dt-check.sh`, on the deploy directory
  (every `*.dtb` at its top, a second blob too) before it copies anything, and fails closed: a finding or no
  `*.dtb` (exit 1) or an input the gate cannot read (exit 2) ends the build with the gate's
  `SUMMARY platform-image-dt:` line, the output directory is left as it was and no `SHA256SUMS` is written.
  No setting skips it; each of the two `--repro` builds is gated the same way.
  `scripts/platform-image-ram-bundle.py` copies the same file into the RAM bundle. The name keeps the prefix
  `imx95-19x19-frdm-pro` that `scripts/platform-image-repro-check.sh` compares.
- With the case switch on (`TRUSTED_IMX95_CASE_SWITCH = "1"`, off by default), the kernel append adds
  `imx95-19x19-frdm-pro-case-switch.dtb` as a second blob. It is still built against the BSP's
  `imx95-19x19-frdm-pro.dtb`, not against the trusted tree, so it carries neither the reservation nor the CMA
  change, and nothing selects it at boot. The device-tree gate checks every deployed `*.dtb`, so
  `make platform-image` with the switch on is expected to fail; such a build has not been run.

`test/platform_image_secure_window_test.sh` checks the source's two values against the lock and the one
`KERNEL_DEVICETREE` entry. A build of this tree published with `imx95-19x19-frdm-pro-trusted.dtb` as the deploy
directory's one device tree, and the gate passed it
([dma-posture.md](../secure-world/dma-posture.md#the-gate-on-a-real-deploy-directory)).

## Building the image (provisional)

Command, on a non-root x86_64 host with the network:

```sh
make platform-image-hosttools                 # once; then source the env.sh it prints
make platform-image                           # PI_DEBUG=1 adds trusted-imx95-image-debug
make platform-image ARGS=--check              # names missing host tools; fetches and builds nothing
```

Besides the images below, the build publishes three boot files of the deploy directory, by content
and under their undated names: `imx-boot.tagged` (the boot container the wks
writes), the kernel `Image` and the image's device tree
`imx95-19x19-frdm-pro-trusted.dtb` ([Device tree](#device-tree)). It also publishes, by content, the
boot container's own inputs, the copies `imx-boot` packs into `imx-boot.tagged` from the deploy directory's
`imx-boot-tools/`: `u-boot.bin` (from `u-boot-<machine>.bin-sd`), `u-boot-spl.bin` (from
`u-boot-spl.bin-<machine>-sd`) and `oei.bin` (from `m33-oei-ddrfw.bin`,
[the joined OEI](#the-oei-and-its-memory-training-firmware)), the files
`scripts/boot-image-inputs.sh --platform-image` reads ([boot image](../boot-container/boot-image.md)).
A deploy directory that lacks any of these six files fails the build.
`SHA256SUMS` lists them, so `make platform-image-verify` covers them and
`--repro` requires them equal. `build-info.txt` records the U-Boot revision bitbake builds,
`uboot_commit=<40 hex>`, read before the build from the effective `SRCREV` of `bitbake -e u-boot-imx`; a
value that is not 40 lower-case hex digits fails the build before bitbake builds anything. It also records the
storage of the firmware TPM that U-Boot is built for, `uboot_ftpm_nv=<reefs|rpmb>`, the effective
`TRUSTED_IMX95_FTPM_NV` of the same query. A value that is empty or differs from that of `optee-ftpm` fails the build
at the same point, and the `do_compile` of `u-boot-imx` makes the same comparison with the deployed TA.

The layers and the build tree go in the script's `DIR` argument, by default `$PLATFORM_IMAGE_DIR`, else
`trusted-imx95/platform-image` under `$XDG_CACHE_HOME` or `~/.cache`. It must be outside the checkout, and the build
directory is its `build/`. [The command page](cli.md#platform-image) lists every option and variable.

`scripts/platform-image-build.sh` removes, as the parse check does, the ignored,
untracked `pyshtables.py` and `__pycache__` files of the layer checkouts (else it
fails closed), fetches the pins, writes the build
directory's conf from the templates (it refuses to overwrite a conf that
differs unless `PLATFORM_IMAGE_BUILD_FORCE=1`), runs bitbake (extra bitbake
arguments such as `-k` go in `PLATFORM_IMAGE_BITBAKE_ARGS`, which takes only options
that change no configuration, `-k`, `--continue`, `-v`, `--verbose`, `-q`, `--quiet`,
`-D`, `-DD`, `-DDD`, `--debug`, `--no-setscene` and `--skip-setscene`, since the
`bitbake -e` checks before the build do not take them; any other, such as `-R`, fails
the build before the first query), then copies the
real wic and rootfs files of the deploy directory, with each target's package
manifest (`.manifest`) and SPDX SBOM (`.spdx.json`; a target with an image
artefact but no SBOM fails the build, because `create-spdx` stays on), not the
plain-name links, `.testdata.json`, `.env` or `.qemuboot.conf`,
to `.platform-image/out/` (git-ignored; `PLATFORM_IMAGE_OUT` overrides it),
with `SHA256SUMS` and `build-info.txt` (machine, distro, targets,
`SOURCE_DATE_EPOCH`, build seconds, this checkout's commit, whether
`platform-image/` differs from it, untracked and ignored files included
(`platform_image_dirty=yes`, with the sha256 of the status and diff; dirty inputs are recorded, not refused), the U-Boot
revision (`uboot_commit`) and fTPM storage (`uboot_ftpm_nv`), the five parts of `oei.bin` (`oei_part_*`), the manifest commit and every layer commit). The `.wic.bmap` is published too, but
a target without a real wic or rootfs image fails the build.

Before it builds, the script checks what bitbake will use, not only the
templates:

- Any other `*.conf` in the build's `conf/` is refused. `ALLOW_DIRTY=1` accepts
  it and records `platform_image_dirty=yes` and one
  `platform_image_extra_conf=<name>:<sha256>` line per file.
- The fTPM's NV backend must be `reefs` or `rpmb`, equal to the one
  `scripts/ftpm-nv-select.sh` selects and to the one `optee-os` uses. With
  `rpmb` the debug image is refused.
- For each target, `MACHINE`, `DISTRO`, `INIT_MANAGER`, the prohibited image
  features and the published device tree are checked.

The script deletes and rewrites `PLATFORM_IMAGE_OUT` when it publishes, also when
publishing then fails. A directory with files but without the
`.platform-image-out` marker the script wrote is refused before anything is fetched. It also refuses an empty
value, a symbolic link, a relative path, any path with a `..` component (`.`, `//` and a
trailing slash are collapsed first, so the path checked is the one used), `/`,
the checkout or an ancestor, a path outside `.platform-image/`
inside the checkout, and any path overlapping the fetch directory. The fetch
directory is canonicalised the same way before that comparison, and one with a
`..` component is refused. `SOURCE_DATE_EPOCH` is read from `bitbake -e`
(plain or `export`ed, last value, decimal integer only; anything else stops
the script). Its stub test is `test/platform_image_build_test.sh`, in `make test`.
CI does not run the build.

A build of `trusted-imx95-image` runs about 4900 bitbake tasks and takes about
two hours with `BB_NUMBER_THREADS` and `make -j` at 16. Both default to the
processor count, at most 16; a value set in the environment is used as it is
(`PARALLEL_MAKE` takes the form `-j 8`). The
build tree needs about 75 GB; `rm_work` is not enabled.

The host-tool list in the script (gcc, g++, make, git, python3, tar, xz,
bzip2, patch, perl, unzip, wget, diffstat, chrpath, gawk, cpio, file, socat,
zstd, lz4c) is a working list, not Yocto's full required list.

### The OEI and its memory training firmware

`oei.bin` is the OEI joined with the four memory training files, the form `imx-boot` packs. NXP's recipe
deploys only the separate files, so `platform-image/recipes-bsp/imx-mkimage/imx-boot_%.bbappend` deploys the
joined one, `m33-oei-ddrfw.bin`, as well. Before it writes `SHA256SUMS`, the build checks `oei.bin` against the
layout that imx-mkimage `b1f801d` gives it (`iMX95/soc.mak:236-260`):

| Part | Content |
|---|---|
| `oei` | The plain OEI, `oei-m33-ddr.bin`, then zeros up to a multiple of 4 bytes |
| header | The sizes of `imem` and `dmem`, two 32-bit little-endian numbers |
| `imem`, `dmem` | The two training files |
| header | The sizes of `imem_qb` and `dmem_qb`, in the same form |
| `imem_qb`, `dmem_qb` | The two `qb` training files, then zeros up to a multiple of 8 bytes |

- The names of the four files come from the machine's `DDR_FIRMWARE_NAME`, read before the build from
  `bitbake -e u-boot-imx`. A value that does not name exactly one file for each part, or a name of a part that is
  not a plain file name, fails before bitbake builds anything. A name that belongs to no part is left out.
- Each part must equal the file of its name in `imx-boot-tools/`. A missing or empty file, a part or a header that
  differs or is cut short, or padding that is not zero fails the build with a message that names the part. Bytes
  after the last padding fail it with their number. In each case no `SHA256SUMS` is written.
- `build-info.txt` records each part as `oei_part_<part>=<file name> <offset> <size> <sha256>`, for `oei`,
  `imem`, `dmem`, `imem_qb` and `dmem_qb`. The numbers are decimal, and the size of `oei` leaves its padding out.
  `scripts/boot-image-inputs.sh --platform-image` requires these lines and checks `oei.bin` against them
  ([boot image](../boot-container/boot-image.md)); `make platform-image-verify` does not read them.

The training files are NXP's and are never committed. A full platform build has passed the check: its `oei.bin`
has the same bytes as the OEI entry of its own `imx-boot.tagged`, apart from the zero padding after the entry's
content. This image has not been started on the board.

## Reproducibility check (provisional)

`make platform-image ARGS=--repro` (or `scripts/platform-image-build.sh --repro`)
runs the build twice, each in its own freshly emptied build directory
(`<dir>.repro-a`, `<dir>.repro-b`) and output directory (`<out>.repro-a`,
`<out>.repro-b`), under the same pinned layers and the same
`SOURCE_DATE_EPOCH`. A directory is emptied only when it is absent, empty or
carries the marker this mode wrote. Then
`scripts/platform-image-repro-compare.sh OUT_A OUT_B` compares the outputs, and
`.platform-image/out/` is written only when they match; on a difference the two
outputs stay for inspection and nothing is published. `--check` with `--repro`
builds nothing. Each build has its own empty `SSTATE_DIR`
(`<dir>.repro-a/sstate-cache`, `<dir>.repro-b/sstate-cache`), so neither
restores the other's tasks. The image uses the project wks
`platform-image/files/wic/trusted-imx95.wks.in`, which fixes the partition
GUIDs, the ext4 UUID and the FAT volume id. The file is under `files/wic`
because OE-core's sanity check refuses a `wic/` directory at the layer root.

The SBOM (`*.spdx.json`) is compared normalised, because BitBake writes the same graph in a different order each
run. Every other file is compared byte for byte. The normalisation:

- sorts the elements and renumbers the CreationInfo ids;
- replaces with a constant the per-build task hash in every SPDX id and reference, the recipe that owns a shared
  licence element, the `created` time, and the build stamp in the ids and names of the image's own elements;
- derives each relationship's id from its content.

Nothing else is changed. An SBOM in which one relationship refers to another is refused. The shipped SBOM stays as
Yocto writes it.

What is compared: each output against its own `SHA256SUMS` (a missing file, an
unlisted file or a changed byte fails); then every artefact in both
`SHA256SUMS` with the same hash; then `build-info.txt` line by line, layer
commits and `SOURCE_DATE_EPOCH` included. The one ignored key is
`build_seconds`, which differs every run. A difference names the artefact and
both hashes, or the build-info key and both values. A `build-info.txt` that is
missing, unreadable, empty, or without `SOURCE_DATE_EPOCH` or a layer commit
fails the compare, naming the file. Any differing or missing artefact fails;
the compare script has no exception option. An empty comparison fails too: two
`SHA256SUMS` that list no artefact never print OK. So does an output with no
wic or rootfs image for one of its targets.

The SBOM (`.spdx.json`) and the package manifest (`.manifest`) are artefacts
like the rest: they are listed in `SHA256SUMS` and compared. Artefacts of the
two builds are paired by their name without the build timestamp. The shipped SBOM is CycloneDX JSON, derived from this
record ([plan 885](../plans/885.md#slices), slice 4).

`test/platform_image_repro_test.sh` and `test/platform_image_build_test.sh`
exercise the mode against a stub bitbake.

## Reproducibility status

At the same inputs, the two builds of a `--repro` run are identical, and the
whole wic image is identical across build containers, download caches and
build stamps. What keeps it so:

- Partition and file-system identifiers: NXP's wks file sets none, and wic then
  draws new ones per build. The project wks,
  `platform-image/files/wic/trusted-imx95.wks.in`, fixes the partition GUIDs,
  the ext4 UUID and the FAT volume id.
- Root partition size: without `--fixed-size` it follows the build host's
  block allocation. The wks gives the root partition a fixed size, and
  `test/platform_image_test.sh` fails a file-system partition without one.
- Firmware build time: imx-oei and imx-system-manager write the wall-clock
  date into their firmware (`makefiles/build_info.mak`), which changes the
  image hashes in the imx-boot container. Their bbappends patch the `date`
  calls to print `SOURCE_DATE_EPOCH` in UTC.
- Build stamp: `--repro` builds B with the fixed stamp `20380119031407` and
  sets `DATETIME` as well as `DATE` and `TIME`, because bitbake's cooker resets
  the last two at each build. So a stamp that reached an artefact would make
  the two builds differ.
- Kernel config blob: the kernel gzips its embedded `.config`
  (`CONFIG_IKCONFIG`) with the first `gzip` on `PATH`, and `kernel.bbclass`
  stages `gzip-native` (pigz) only for `do_deploy`. The linux-imx bbappend
  adds `gzip-native` to `DEPENDS`, so every `do_compile` uses the pinned pigz.
- GPU driver build host: the Vivante driver's Kbuild embeds
  `$(shell hostname)`. The bbappend passes `HOST="${KBUILD_BUILD_HOST}"`.
- SBOM: the SPDX 3.0 writer orders the graph, numbers CreationInfo nodes and
  assigns shared licence elements by task order. The compare normalises
  these (see above); the shipped SBOM is as Yocto writes it.
- xkmsd: with CGO the binary is linked PIE by the target gcc, so
  `xkmsd-build.sh` passes `-buildmode=pie` in `GOFLAGS`, or package QA fails
  on text relocations.

The IMA inputs keep the image reproducible. The image is unsigned and
provisional (#14).

## Checking an output directory (provisional)

`scripts/platform-image-verify.sh [--allow-dirty] OUT [LOCK]`, or
`make platform-image-verify OUT=<dir>` (`ALLOW_DIRTY=1` for `--allow-dirty`;
empty or `0` is off, any other value is an error), checks that
an output directory came from this checkout's pins. It is offline and needs no
bitbake. It fails, naming every problem, when: `SHA256SUMS` does not verify or OUT holds an unlisted file (the compare script's own check, which
it calls); `build-info.txt` lacks a required key (`uboot_commit`, `uboot_ftpm_nv` and the
`oei_part_*` keys are not among them) or has a key twice; `platform_image_dirty=` is neither `yes` nor `no`;
`targets=` names an unknown target or omits the production one; a target has no
wic or rootfs image; `machine=`,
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
through the `package-management` image feature, not a package name;
provisional, #14), again matched by whole name. The debug
target's manifest is not checked. The script exits 0 for OK, 1 for a mismatch and
2 for a usage error; `make` exits 2 for any failure.

A consumer runs it before AHAB signing or provisioning. It has passed on real
build outputs, the production and the debug image and both `--repro` outputs
([real-build-checks.md](real-build-checks.md)). An output of this tree is
expected to fail with `debug package tpm2-tools is in the production manifest`:
the debug recipe names `tpm2-tools`, and the production image installs it for
the fTPM's EK. Any other `FAIL` line is a real failure.
Its stub test is `test/platform_image_verify_test.sh`.

### All checkers on one output directory

`make platform-image-audit OUT=<dir>` (`scripts/platform-image-audit.sh OUT`)
runs, on the output directory of `make platform-image`, the commands
[the real-build checks](real-build-checks.md) record, in one place:

1. `scripts/platform-image-verify.sh OUT`.
2. For each target in `build-info.txt` `targets=`, the rootfs audit of its
   `.tar` (`--profile production` for `trusted-imx95-image`, `--profile debug`
   for `trusted-imx95-image-debug`, `--repo` this checkout), then the wic
   layout `check` of its `.wic` against
   `platform-image/files/wic/trusted-imx95.wks.in` with
   `--var IMX_BOOT_SEEK=32 --env-offset 0x700000 --env-size 0x4000` and
   `--uboot-size` the size of `OUT/imx-boot.tagged`. A compressed `.wic` is
   decompressed to a temporary file (`mktemp`, outside the checkout) that is
   removed on exit. A real `.wic` decompresses to several GiB there, so point
   `TMPDIR` at a disk with several GiB free, not a tmpfs.
3. `scripts/platform-image-sbom-check.py --out OUT`, every target.

Every checker runs even after one fails. A missing input (no rootfs archive,
no `.wic`, no `imx-boot.tagged`, no `targets=`) is a `FAIL` line, never a skip.
Each checker's output is followed by `PASS <checker>` or
`FAIL <checker>: exit <n>`; the last line is
`SUMMARY platform-image-audit: PASS` (exit 0) or `FAIL` (exit 1); a usage error
exits 2. These are the script's codes; `make` exits 2 for any failure. Its test is
`test/platform_image_audit_test.sh`.

## Operator procedure (provisional)

The conf template accepts the NXP EULA (`ACCEPT_FSL_EULA`); no step below sets it.

1. `make platform-image-hosttools`, then `source` the `env.sh` it prints.
2. `make platform-image ARGS=--check`: names missing host tools; builds nothing.
3. `make platform-image ARGS=--repro`: two builds and the compare; the output is
   published to `.platform-image/out/` only when they match. Add `PI_DEBUG=1`
   to build `trusted-imx95-image-debug` too; that also needs the SSH public key
   (see "Reaching the debug image").
4. `make platform-image-verify OUT=.platform-image/out`: the pins, the SBOMs and
   the production manifest check (see "Checking an output directory"). Add
   `ALLOW_DIRTY=1` only if `platform_image_dirty=yes` is expected, and say so.
   Then `make platform-image-audit OUT=.platform-image/out`: every checker on
   the same directory (see "All checkers on one output directory"). The audit has no
   `ALLOW_DIRTY`, so it fails a build with `platform_image_dirty=yes`. Both
   commands are expected to fail on `tpm2-tools` in the production image, and
   on nothing else ([user.md](user.md#4-verify-the-output)).
5. Keep `SHA256SUMS`, `build-info.txt` and the compare and verify output with
   the published directory, and every failure with its task and message.

If a step fails, stop there and record it; do not work around the compare or the
verify (the compare has no exception option; the verify has only `ALLOW_DIRTY=1`).

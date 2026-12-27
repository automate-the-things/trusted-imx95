# Build-host check of the platform image metadata

> **Status: REFERENCE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Provisional. Records one BitBake run of the metadata in `platform-image/`, and how to repeat it.

The run parsed the metadata and configured the kernel; it built no image. Its
results are those of the tree it ran on. The checks have grown since, as noted
below. Later builds of both images are in
[real-build-checks.md](real-build-checks.md).

- Yocto release: 6.0.1 (wrynose), through its buildtools-extended SDK.
- Machine: `imx95-19x19-lpddr5-frdm-pro` (the lock's).
- Worker: a non-root user on Debian 13 (trixie), x86_64, with no apt lists of
  its own, no `wget` and no `file`.

## The layers (from `platform-image/manifest.lock`)

NXP manifest `imx-6.18.37-2.1.0.xml` at tag `lf-6.18.37-2.1.0`
(`0c44ab18abe471b4326037b61893f4e69b6fc182`). The fetch check passed for all 19
layers, each at the lock's commit:

| Layer | Commit |
|---|---|
| bitbake | `acfe02fa38b5da9e6a36c6cedcf91d4fcbefbfbd` |
| openembedded-core | `5d1aa5c806c061a2994f4decb59016610f093213` |
| meta-yocto | `24c24cef5d1523fefe43a3e3d34667b37ae551f3` |
| meta-clang | `ef0d22f21910a0c30c967eeb17d8f209806e2d81` |
| meta-openembedded | `6bf0d8ad57b33950bab4c7f6c037e1ccb6f6e2eb` |
| fsl-community-bsp-base | `1d8c41be87979d063b34a98044cc5f8e1279eb2c` |
| meta-freescale | `ca31f33c5b5e433939c5f8442d2de56925d638bd` |
| meta-freescale-3rdparty | `26d8b36a72acf1458a2520e4e9f4d654a4ba77e4` |
| meta-freescale-distro | `4464f38b4aa618b5942f5e35dd25cff590f410a6` |
| meta-freescale-ml | `1330790bc6cdd3808260a16383d928e05a0e0eeb` |
| meta-arm | `0979b80429099f1a42dc0026c8c466cee780bc74` |
| meta-qt6 | `302c4fab8d230f5cb7b21e4304c728831a0658cb` |
| meta-browser | `407e3ac990f5ed466cb76e5002f918860503799c` |
| meta-security | `c0d1d6200e7a84c39fb940cb1f22aad4b0b3d808` |
| meta-timesys | `bf4ff1bb4c85bb7a1c65bc6f2cc6188ff5b76ef2` |
| meta-virtualization | `30f1a9d7e5ef1b41c64ff4c3c40951133d548ed8` |
| meta-imx (`rel_imx_6.18.37_2.1.0_v1`) | `2eb758f42cfb96042344815b7dd7755b06ba1e3b` |
| meta-nxp-connectivity (`rel_imx_6.18.37_2.1.0`) | `12e139aa362660e2a7545b2924076038958e5144` |
| meta-nxp-demo-experience (`rel_imx_6.18.37_2.1.0`) | `dd4e742a339c51f90dec8ea59c62add1f7f157fa` |

For meta-imx the lock names the tag `rel_imx_6.18.37_2.1.0`, which upstream now has at another commit. The commit is
the pin ([build.md](../secure-world/build.md)).

## The host tools

- Yocto buildtools-extended 6.0.1,
  `x86_64-buildtools-extended-nativesdk-standalone-6.0.1.sh`, sha256
  `fe21a5aaf7084db0792d0c7392201875ab813bef68e8ab04b02ad5d15447cd2c`. The
  script checks the download against this pin and against the published
  `.sh.sha256sum`; either mismatch fails closed and installs nothing.
- Host packages, fetched with `apt-get download` into a private apt state
  directory and unpacked with `dpkg -x` (no root):

| Package | Version |
|---|---|
| cpio | 2.15+dfsg-2 |
| diffstat | 1.67-1 |
| file | 1:5.46-5 |
| libmagic-mgc | 1:5.46-5 |
| libmagic1t64 | 1:5.46-5 |
| gawk | 1:5.2.1-2+b1 |
| libsigsegv2 | 2.14-1+b2 |
| socat | upstream 1.8, patch level 0.3, Debian revision 1+deb13u1 |
| libwrap0 | 7.6.q-36 |

BitBake runs its tasks with a filtered environment, so each extracted tool is
reached through a wrapper that sets `LD_LIBRARY_PATH` and `MAGIC`; without it
`gawk` could not load `libsigsegv` and quilt-native's configure failed.

## The commands and their exit status

| Command | Exit status |
|---|---|
| `make platform-image-hosttools` | 0 |
| `make platform-image-parse` (after sourcing the generated `env.sh`) | 0: 3604 recipes parsed, 0 errors |
| `make platform-image-kernel-config` (after sourcing the generated `env.sh`) | 0: 630 tasks, all succeeded; 31 required symbols checked (`kernel-required.txt` lists 53 now) |

What the run showed the configuration and the scripts must do:

- The distro uses `DISTRO_FEATURES_OPTED_OUT`, wrynose's name for
  `DISTRO_FEATURES_BACKFILL_CONSIDERED`.
- NXP's `fsl-imx-fb-minimal.conf` at the lock's meta-imx commit sets the
  obsolete `DISTRO_FEATURES_DEFAULT`. So the distro requires `poky.conf` and
  sets what it needs itself; the comment above each setting names a design
  note, a page of the Yocto documentation or a layer file, or says MISSING.
- The layer set includes meta-perl, which the layer configuration of meta-imx-sdk
  depends on, and meta-multimedia, for the `wireplumber` and `dvb-apps` bbappends
  of meta-imx.
- The parse script checks the fetch directory first. Then it removes BitBake's
  generated `lib/bb/pysh/pyshtables.py` and the files under `__pycache__`
  directories, only when git reports them ignored and untracked (else it fails
  closed). So a repeat run passes the fetch's cleanliness check.
- Both scripts stop the BitBake server they started on every exit.

## The checked values

`make platform-image-parse` checks `MACHINE`, `DISTRO`, `INIT_MANAGER` and
that `IMAGE_FEATURES` holds none of `debug-tweaks`, `empty-root-password`,
`allow-empty-password` or `allow-root-login`. It now also checks
`EXTRA_IMAGE_FEATURES`, the fTPM's NV backend and the fTPM's EK settings
([build.md](build.md#what-is-in-the-tree)). In this run `bitbake -e` gave:

| Image | `MACHINE` | `DISTRO` | `INIT_MANAGER` | `IMAGE_FEATURES` |
|---|---|---|---|---|
| `trusted-imx95-image` | `imx95-19x19-lpddr5-frdm-pro` | `trusted-imx95` | `systemd` | `read-only-rootfs` |
| `trusted-imx95-image-debug` | `imx95-19x19-lpddr5-frdm-pro` | `trusted-imx95` | `systemd` | `package-management read-only-rootfs tools-debug` |

`make platform-image-kernel-config` ran `bitbake linux-imx -c configure`
(linux-imx 6.18.37) and checked the generated `.config` against
`platform-image/kernel-required.txt` as it was then. Every required symbol held
its required state (a required `n` holds when the symbol is "is not set" or
absent):

| Symbol | Required state | Result |
|---|---|---|
| `HARDENED_USERCOPY`, `SLAB_FREELIST_RANDOM`, `SLAB_FREELIST_HARDENED`, `SLAB_BUCKETS`, `RANDOM_KMALLOC_CACHES`, `SHUFFLE_PAGE_ALLOCATOR`, `LIST_HARDENED`, `BUG_ON_DATA_CORRUPTION`, `SCHED_STACK_END_CHECK`, `FORTIFY_SOURCE`, `SECURITY_DMESG_RESTRICT`, `RANDOMIZE_KSTACK_OFFSET_DEFAULT`, `INIT_ON_ALLOC_DEFAULT_ON`, `SYN_COOKIES`, `PROC_MEM_NO_FORCE`, `DEBUG_WX`, `ARM64_SW_TTBR0_PAN`, `ZERO_CALL_USED_REGS`, `PANIC_ON_OOPS` | `y` | `y` |
| `SLAB_MERGE_DEFAULT`, `LDISC_AUTOLOAD`, `LEGACY_PTYS`, `LEGACY_TIOCSTI`, `DEVMEM`, `DEVPORT`, `KEXEC`, `KEXEC_FILE`, `CRASH_DUMP` | `n` | `n` |
| `DEFAULT_MMAP_MIN_ADDR` | `65536` | `65536` |
| `PANIC_TIMEOUT` | `-1` | `-1` |
| `MAGIC_SYSRQ_DEFAULT_ENABLE` | `0xb0` | `0xb0` |

The target now also runs `scripts/platform-image-dt-check.sh --kconfig-only`
on the same `.config` and fails when that check fails
([build.md](build.md#what-is-in-the-tree)).

## Not covered

This run built no image, compiled no kernel (it only configured one) and did
not check the options against the BSP drivers. It did not cover the 22 symbols
added to `kernel-required.txt` since. CI does not run these targets.

## Repeat this run

On an x86_64 Linux host with the network, a non-root user and `curl`,
`apt-get`, `dpkg` and `sha256sum`. The parse of the debug image also needs an
SSH public key file, passed as `TRUSTED_IMX95_DEBUG_SSH_PUBKEY`
([build.md](build.md#reaching-the-debug-image) says how to make one); without it
`make platform-image-parse` stops at the debug image. In the commands,
`<key>.pub` is the absolute path of that file, outside the repository. Source
the `env.sh` that the last line of `make platform-image-hosttools` names; the
path below is the default one.

```sh
make platform-image-hosttools        # buildtools + host tools into a cache directory (HOSTTOOLS_DIR overrides it)
. "${XDG_CACHE_HOME:-$HOME/.cache}/trusted-imx95/hosttools/env.sh"
# fetch the pins, bitbake -p, bitbake -e for both images
TRUSTED_IMX95_DEBUG_SSH_PUBKEY=<key>.pub \
BB_ENV_PASSTHROUGH_ADDITIONS="${BB_ENV_PASSTHROUGH_ADDITIONS:-} TRUSTED_IMX95_DEBUG_SSH_PUBKEY" \
	make platform-image-parse
make platform-image-kernel-config    # bitbake linux-imx -c configure, then the .config check
```

The first run downloads the sources and builds the native tools (630 tasks for
the kernel configure) and takes a long time. If the host tools change, delete
`build/tmp/hosttools` in `$PLATFORM_IMAGE_DIR` (`env.sh` sets it to
`platform-image` in the host-tools directory), because BitBake
keeps symlinks there to the old ones.

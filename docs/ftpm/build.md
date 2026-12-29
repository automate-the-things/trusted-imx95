# ftpm — image configuration

> **Status: PROPOSED** · Scope: trusted-imx95 `ftpm`, the image build (configuration only) · Last verified: 2026-12-27
> How the firmware TPM is configured into the platform image. The design is [README.md](README.md); conflicts with it
> are defects in this file. Issue #378. The NV selector, the EK template and tpm2-tools in
> the production image are decided. No board has run this configuration, the defaults marked provisional below can
> change, and what is still open is in [README.md](README.md#open-questions-for-the-owner).

The recipes parse, the TA and OP-TEE with the early TA compile, the kernel `.config` is checked under bitbake and the
image builds ([What the build host showed](#what-the-build-host-showed)). Nothing here programs a key, a fuse, a
life-cycle state or the RPMB key, and no step to do so is scripted or documented as a command to run. The commands and
variables are in [cli.md](cli.md).

## What is built

| Part | Where | What it sets |
|---|---|---|
| Kernel driver | `platform-image/recipes-kernel/linux/files/ftpm.cfg`, listed in the `linux-imx` bbappend | `CONFIG_TCG_TPM=y` and `CONFIG_TCG_FTPM_TEE=y`, built in, so `/dev/tpmrm0` exists once `tee-supplicant` has started. Both symbols are in `platform-image/kernel-required.txt` |
| TA recipe | `platform-image/recipes-security/optee/optee-ftpm_4.10.0.bb` | `optee_ftpm` 4.10.0 on `ms-tpm-20-ref`, at the commits [secure-world/build.md](../secure-world/build.md#the-pins) pins and `secure-world/bsp.lock` holds; no floating revision |
| OP-TEE OS | `optee-os_%.bbappend` and `optee-os-tadevkit_%.bbappend`, with the shared `optee-ftpm-flags.inc` | In `optee-os` alone, `CFG_EARLY_TA=y` with the fTPM TA (UUID in the bbappend) in `EARLY_TA_PATHS` and the PKCS#11 TA in `CFG_IN_TREE_EARLY_TAS`. In both, the NV storage flags chosen by `TRUSTED_IMX95_FTPM_NV`: `reefs` (default) `CFG_REE_FS=y`, `CFG_RPMB_FS=n`, `CFG_INSECURE=y`; `rpmb` `CFG_REE_FS=y`, `CFG_RPMB_FS=y`, `CFG_RPMB_WRITE_KEY=n`, `CFG_RPMB_TESTKEY=n`, `CFG_INSECURE=n`. Under both selections: `CFG_REE_FS_TA=n`, `CFG_SECSTOR_TA_MGMT_PTA=n` and the hardening flags of `TRUSTED_IMX95_OPTEE_HARDENING` ([why each](../secure-world/build.md#the-flags)), and the event-log flags of `TRUSTED_IMX95_OPTEE_EVENT_LOG`, which is `on`. After `do_compile`, `trusted_imx95_optee_conf_check` stops the build when the generated `conf.mk` is missing or does not show the production flags, the selection's storage flags (with `CFG_RPMB_WRITE_KEY=n` and `CFG_RPMB_TESTKEY=n` in both selections) and the event-log flags, and stops `optee-os` when the TA was built with the other event-log setting. Before `do_compile`, `trusted_imx95_ftpm_nv_match` stops `optee-os` when the TA was built with another NV selection |
| NV storage on the board | `trusted-imx95-tee-nv_1.0.bb` | `tee-data-mount.service`, which mounts the `tee-data` partition on `/data`; the `tee-supplicant` drop-in that requires it; `/etc/default/tee-supplicant`, which sets `--fs-parent-path=/data/tee`; `/usr/share/trusted-imx95/ftpm-nv-level` and `/usr/share/trusted-imx95/ftpm-measured-boot`, the two settings the TA was built with |
| Endorsement key | `platform-image/recipes-security/ftpm/trusted-imx95-ftpm-ek_1.0.bb` | The `trusted-imx95-ftpm-ek` unit, which creates an RSA 2048 EK at 0x81010001 on first boot ([EK lifecycle](README.md#ek-lifecycle)); in the production image, with tpm2-tools |
| TPM ordering point | `platform-image/recipes-security/optee/trusted-imx95-tee-nv/trusted-imx95-tpm.target`, installed and enabled (`multi-user.target.wants`) by `trusted-imx95-tee-nv_1.0.bb` | `Requires=` and `After=dev-tpmrm0.device`, `After=tee-supplicant@teepriv0.service`; a TPM user orders itself after it. A repo target, not systemd's `tpm2.target`, which is pulled in only once the device exists. No ordering cycle with the BSP's `tee-supplicant@.service` (`DefaultDependencies=no`, `Before=tpm2.target sysinit.target`, in imx-optee-client `0a2b1e95ba33` `tee-supplicant/tee-supplicant@.service.in`): the target is ordered after it and before nothing. `systemd-analyze verify` on a temporary root holding the target and the NV units passed; the BSP's supplicant unit was not in that root, so the cycle check against it is by reading its ordering only |
| Debug image | `trusted-imx95-image-debug.bb` | Everything of the production image, the EK unit and tpm2-tools included, and tpm2-tools named again |

## The defaults, each provisional

1. **NV storage chosen by one selector, `TRUSTED_IMX95_FTPM_NV`** (the selector is settled;
   programming the RPMB key is open, [question 1](README.md#open-questions-for-the-owner)). `reefs`, the default, is for development boards: the NV is in the OP-TEE REE file system
   (`CFG_REE_FS=y`, `CFG_RPMB_FS=n`, `CFG_INSECURE=y`; the TA's `CFG_FTPM_TA_TEE_STORAGE_ID` is `TEE_STORAGE_PRIVATE_REE`). `rpmb` is the
   production selection: the NV is in the eMMC RPMB (`CFG_RPMB_FS=y`, `CFG_INSECURE=n`, REE FS stays on for the PKCS#11 TA and other
   objects; the TA's storage ID is `TEE_STORAGE_PRIVATE_RPMB`). Any other value stops the parse, and the debug image
   skips itself under `rpmb` (`bb.parse.SkipRecipe`, so every other recipe, the production image included, still parses). In neither set does an option let OP-TEE program the RPMB key: `CFG_RPMB_WRITE_KEY=n` and
   `CFG_RPMB_TESTKEY=n` are set explicitly in the `rpmb` set, so RPMB writes fail until the provisioning station has
   programmed the key after OEM close ([secure-key-handling/architecture.md](../secure-key-handling/architecture.md#rpmb)). That step is
   outside this repository. **The secure world was built with `rpmb`, and the Yocto parse took `rpmb`, but no Yocto build built the image with `rpmb`** ([the run](#the-rpmb-selection-built), [the parse](rpmb-parse.md)): `tee.bin` builds reproducibly with the `rpmb` flags, while runtime RPMB access is unconfirmed (no board ran it, no RPMB key is programmed). Under `reefs` the limits
   are: **no rollback protection** (root on Linux can restore an older copy of the files). The NV is kept on the
   `tee-data` partition when the root partition is rewritten; a full `.wic` flash is the reprovisioning path: it
   recreates `tee-data` empty and so erases the fTPM NV and all OP-TEE REE-FS storage, which destroys the TPM's seeds
   and with them the EK.
2. **The TA is `optee_ftpm` 4.10.0** on the `ms-tpm-20-ref` commit in `secure-world/bsp.lock`, as an early TA linked
   into `tee.bin`. This one is settled ([README.md](README.md#components-and-boot-order)).
3. **The kernel driver is built in**, not a module. Reading the pinned kernel, OP-TEE and systemd shows this does not change when the device appears: the TA is put on the TEE bus only after
   `tee-supplicant` opens `/dev/teepriv0`.
4. **The EK is RSA 2048 at 0x81010001** ([EK lifecycle](README.md#ek-lifecycle)). `trusted-imx95-ftpm-ek_1.0.bb` defaults `TRUSTED_IMX95_FTPM_EK_ALG` to `rsa2048` and
   `TRUSTED_IMX95_FTPM_EK_HANDLE` to 0x81010001; its unit creates the key at first boot and keeps one that exists.
   A malformed value fails the parse, the production image skips itself with any value other than
   the defaults, and `make platform-image-parse` stops.
5. **tpm2-tools in the production image**: `trusted-imx95-image` installs
   `trusted-imx95-ftpm-ek`, which needs tpm2-tools; the evidence collector needs it too.

## Measured-boot gaps

This configuration turns on the event log: `CFG_CORE_TPM_EVENT_LOG` in OP-TEE and `CFG_TA_MEASURED_BOOT` in the TA. It
has not run on the board, and a new image is checked with `make ftpm-capture-check FTPM_MEASURED_BOOT=on`. For each
stage, read at the pinned sources in [measured-boot.md](measured-boot.md):

- Boot ROM and enclave (AHAB): no event log known; verification is not a measurement. **unconfirmed (board)**.
- System Manager (M33): no event log at the pinned imx-sm; nothing measures it.
- Cortex-M7 image: loaded by the ROM and enclave flow; no stage measures it.
- U-Boot SPL: loads BL31, OP-TEE and U-Boot from the second container and logs one event for each, with this
  repository's patch. Nothing measures SPL itself; there is no BL2.
- TF-A BL31: the i.MX 95 port does not build TF-A's measured boot (`MEASURED_BOOT := 0`, no BL2);
  SPL's event covers BL31.
- OP-TEE OS and early TAs: SPL's event for `tee.bin` covers them. OP-TEE forwards the log and the fTPM TA extends its
  events.
- U-Boot proper: the BSP's defconfig does not build `CONFIG_TPM2_FTPM_TEE`, and with REE FS it has no NV path.
- Linux kernel and initramfs: measured only once `/dev/tpmrm0` exists, so anything before `tee-supplicant` is
  measured only if U-Boot extended it; no firmware event log reaches the kernel.
- Linux user space (IMA): IMA starts in TPM-bypass and does not extend PCR 10
  ([ima.md](../hsm-self-defence/ima.md)).

## What the build host showed

Run on the build host as in [platform-image/build-host-check.md](../platform-image/build-host-check.md#repeat-this-run)
(Yocto wrynose, the lock's layers):

- **Parse.** `make platform-image-hosttools` and `make platform-image-parse` exit 0 with 0 errors; the output is in
  [rpmb-parse.md](rpmb-parse.md#the-parses-on-a-build-host). tpm2-tools comes from `meta-security/meta-tpm`, a layer
  of `bblayers.conf.template` pinned through `meta-security`.
- **`bitbake -e optee-os`** (read with `bitbake-getvar`) holds `CFG_EARLY_TA=y`, the fTPM UUID in `EARLY_TA_PATHS`
  (`bc50d971-d4c9-42c4-82cb-343fb7f37896.stripped.elf`), `CFG_REE_FS=y` and `CFG_RPMB_FS=n`.
- **Recipe name.** `optee-os-tadevkit` exists in meta-imx at the pinned revision
  (`optee-os-tadevkit_4.10.0.imx.bb`); the `%` bbappend applies.
- **Fetch and unpack.** `bitbake -c fetch optee-ftpm` passes with both pins. The recipe sets no `S`, because wrynose
  sets it itself, and `CFG_MS_TPM_20_REF` points into `${UNPACKDIR}`.
- **License.** The pinned `LICENSE` is Microsoft's two-clause BSD license: `LICENSE = "BSD-2-Clause"`, and
  `LIC_FILES_CHKSUM` carries its md5. `bitbake -c populate_lic optee-ftpm` passes.

### Compile run

| Command | Exit status |
|---|---|
| `make platform-image-hosttools` | 0 |
| `PLATFORM_IMAGE_PARSE_FORCE=1 make platform-image-parse` | 0 |
| `bitbake optee-ftpm` (stripped ELF only) | 0 |
| `bitbake optee-os` (early TA) | 0: the build holds `early_ta_bc50d971-d4c9-42c4-82cb-343fb7f37896.o` |
| `make platform-image-kernel-config` with `ftpm.cfg` | 0: the required symbols hold, `TCG_TPM=y` and `TCG_FTPM_TEE=y` among them |

The TA's make arguments carry `LIBGCC_LOCATE_CFLAGS=--sysroot=${STAGING_DIR_HOST}`, without which the cross compiler
does not find `libgcc.a`. `do_compile` builds only `<uuid>.stripped.elf`, not the signed `.ta`: an early TA is linked
into `tee.bin` and needs no signature, so no signing key is involved. The output is in `${S}`, and the deploy task
installs from there: the recipe passes `O=${B}`, which the TA dev kit takes as its output directory
(`ta/mk/ta_dev_kit.mk:16-22` of the pinned OP-TEE), and `B` is `${S}` by default (openembedded-core
`meta/conf/bitbake.conf:422`).

### Image build

The image uses the distro's wks, `platform-image/files/wic/trusted-imx95.wks.in`, with fixed `--uuid`, `--fsuuid` and
`--diskid` values. BitBake looks for it in `<layer>/files/wic`, not `<layer>/wic`. `imx-boot` stays in
`WKS_FILE_DEPENDS`, because the wks writes the raw boot container. `imx-boot` pulls in `imx-m7-demos`, which needs the
Freescale EULA accepted: `local.conf.template` sets `ACCEPT_FSL_EULA`.

| Command | Exit status |
|---|---|
| `bitbake optee-os` (fTPM and PKCS#11 early TAs) | 0: `early_ta_` objects for `bc50d971-…` and `fd02c9da-…` are in the build |
| `bitbake trusted-imx95-image-debug` | 0, with `optee-client`, `trusted-imx95-tee-nv` and the wic image |

This debug build used an earlier wks than the one on this page. Later debug builds are in
[real-build-checks.md](../platform-image/real-build-checks.md#the-debug-image-on-a-real-build). A debug build needs
`TRUSTED_IMX95_DEBUG_SSH_PUBKEY` set.

`tee-supplicant` is enabled at boot by `trusted-imx95-tee-nv`, which also mounts the `tee-data` partition on `/data`
(its REE-FS storage is `/data/tee`) before the supplicant starts; the NV therefore persists across a reboot and a rewrite of the root partition, and a full-image flash erases it
([README](README.md#nv-storage)). Not run on a board.

What the wks lays out:

| Part | Size | Holds |
|---|---|---|
| raw `imx-boot`, no partition entry | - | `imx-boot.tagged` at `IMX_BOOT_SEEK` |
| `boot` | 256 MiB | FAT, mounted read-only: `Image`, the device tree `imx95-19x19-frdm-pro-trusted.dtb` and the other boot files |
| `root` | 1 GiB | The read-only root file system, with the `/data` mountpoint |
| `xkms-state` | 256 MiB | `/var/lib/xkms` |
| `tee-data` | 64 MiB, provisional | `/data`: OP-TEE's REE-FS storage |

The image drops the `mcore-demos/` entries of `IMAGE_BOOT_FILES`. A rewrite of the root partition keeps the NV; a
full-image flash recreates `tee-data` empty and so erases it.

### The `rpmb` selection built

This run built the secure world alone with `rpmb` (`bl31.bin` and `tee.bin`,
[secure-world/build.md](../secure-world/build.md)): no Yocto build of the image used it, and nothing was flashed, copied
to a board or signed. Each `make secure-world` is two clean builds compared byte for byte.

| Command | Exit status |
|---|---|
| `make secure-world-check-lock` | 0 |
| `TRUSTED_IMX95_FTPM_NV=reefs make secure-world SW_WORK=<work dir>/reefs-work SW_OUT=<work dir>/reefs` | 0, `reproducible, two clean builds identical` |
| `TRUSTED_IMX95_FTPM_NV=rpmb make secure-world SW_WORK=<work dir>/rpmb-work SW_OUT=<work dir>/rpmb` | 0, `reproducible, two clean builds identical` |

`bl31.bin` does not depend on the selection; `tee.bin` does. The hashes of the current configuration, one row per
selection, are in [secure-world/build.md](../secure-world/build.md#reproducibility). The `ftpm-nv:` line of
`build-info.txt` lists the selection's flags, and its `ftpm:` line the storage, `TEE_STORAGE_PRIVATE_RPMB` for `rpmb`.
Both selections have the same `SOURCE_DATE_EPOCH`.

Effective OP-TEE configuration of the `rpmb` build, read from the generated `conf.mk` of its OP-TEE build directory
(`<work dir>/rpmb-work/build-2/build/optee/conf.mk`; build 1's is identical):

| Flag | Value |
|---|---|
| `CFG_REE_FS` | `y` |
| `CFG_RPMB_FS` | `y` |
| `CFG_RPMB_WRITE_KEY` | `n` |
| `CFG_RPMB_TESTKEY` | `n` |
| `CFG_INSECURE` | `n` |
| `CFG_EARLY_TA` | `y` (`CFG_IN_TREE_EARLY_TAS=pkcs11/fd02c9da-306c-48c7-a49c-bbd827ae86ee`; the fTPM TA through `EARLY_TA_PATHS`) |
| `CFG_REE_FS_INTEGRITY_RPMB` | `y` (follows `CFG_RPMB_FS`) |
| `CFG_REE_FS_TA`, `CFG_SECSTOR_TA_MGMT_PTA` | `n`, `n` |
| `CFG_RPMB_FS_DEV_ID`, `CFG_RPMB_RESET_FAT`, `CFG_REE_FS_ALLOW_RESET` | `0`, `n`, `n` |
| `CFG_CORE_TPM_EVENT_LOG`, `CFG_DT` | `y`, `n` |
| `CFG_TPM_LOG_BASE_ADDR`, `CFG_TPM_MAX_LOG_SIZE` | `0x8A300000`, `0x1000` |

The fTPM TA as built: the compile line of `platform/NVMem.c`, the TA's NV file, carries
`-DCFG_FTPM_TA_TEE_STORAGE_ID=TEE_STORAGE_PRIVATE_RPMB` (from the build's `.NVMem.o.cmd`). Under both
selections every compile line of the TA carries `-DCFG_TA_MEASURED_BOOT=1` and `-DCFG_TA_EVENT_LOG_SIZE='4096'`. The `reefs`
build's `conf.mk` has `CFG_RPMB_FS=n`, `CFG_REE_FS_INTEGRITY_RPMB=n` and `CFG_INSECURE=y` instead; it too has
`CFG_RPMB_WRITE_KEY=n` and `CFG_RPMB_TESTKEY=n`. So under `rpmb` OP-TEE cannot program the RPMB key, neither from a key
of its own nor from the test key.

Not shown by this run: that OP-TEE reaches the board's RPMB at runtime (no board ran this `tee.bin`, and no RPMB key is
programmed), and the Yocto image under `rpmb` (never built; only parsed, [rpmb-parse.md](rpmb-parse.md)).

What `CFG_REE_FS_INTEGRITY_RPMB=y` does when a full-image flash recreates `tee-data` empty is read from source only, not
seen on a board. OP-TEE keeps the hash of the REE FS directory file, `dirf.db`, in the RPMB. When the hash is there and
the file is gone, `open_dirh` returns `TEE_ERROR_SECURITY` unless `CFG_REE_FS_ALLOW_RESET=y`
(`core/tee/tee_ree_fs.c:548-601`), and this build has `n`. So after such a flash OP-TEE opens and creates no REE FS
object, the PKCS#11 TA's included, while the hash stays in the RPMB. The fTPM NV is in the RPMB and is not one of them.

### The NV protection level in the package

The package `trusted-imx95-tee-nv` carries the level the fTPM TA's build states
([README.md](README.md#nv-storage)). It was built on a build host for machine
architecture `imx95_19x19_lpddr5_frdm_pro`, with every work and output directory outside the clone. No image was built,
and nothing was flashed, copied to a board or signed. For each selection: `TRUSTED_IMX95_FTPM_NV=<selection> bitbake trusted-imx95-tee-nv`
(exit status 0), then `trusted-imx95-tee-nv_1.0-r0_imx95_19x19_lpddr5_frdm_pro.ipk` from `DEPLOY_DIR_IPK` unpacked into
an empty directory (`ar x`, then `tar -xf data.tar.*`).

| Selection | `usr/share/trusted-imx95/ftpm-nv-level` in the package | Mode | `cmp` with `sh platform-image/recipes-security/optee/optee-ftpm/ftpm-nv-level <selection>` | `${DEPLOY_DIR_IMAGE}/optee-ftpm/ftpm-nv` |
|---|---|---|---|---|
| `reefs` | `ftpm-nv-level: REE FS, no rollback protection` | 0444 | identical | `reefs` |
| `rpmb` | `ftpm-nv-level: RPMB` | 0444 | identical | `rpmb` |

Under `reefs`, `bitbake -c compile optee-os` then passed the `trusted_imx95_ftpm_nv_match` pre-function (exit status 0).

The negative, under `reefs`: with `TRUSTED_IMX95_FTPM_NV:pn-optee-ftpm = "rpmb"` added to the build's `local.conf`
and no wrapper script, `bitbake optee-os` exited 1. `optee-ftpm` deployed `rpmb` as its selection, and `do_compile` of
`optee-os` stopped at the pre-function, before any compile, with

```
ERROR: optee-os-4.10.0.imx-r0 do_compile: the fTPM TA was built with TRUSTED_IMX95_FTPM_NV=rpmb, OP-TEE with TRUSTED_IMX95_FTPM_NV=reefs: one value must reach both recipes
```

No `tee.bin` was deployed.

Not shown by this run: the file in a booted image, and any appraisal of the level. The file states the build
selection; it is bound to no evidence and given to no appraiser ([README.md](README.md#open-questions-for-the-owner),
questions 8 and 9).

### Reproducible build

**The image with the fTPM was built twice and is identical.** `make platform-image ARGS=--repro` builds
`trusted-imx95-image` twice from clean, on two build stamps and separate sstate caches, and compares the outputs
([reproducibility status](../platform-image/build.md#reproducibility-status)). Under the default `reefs` selection
the two builds match, and so does the decompressed wic, hashed whole and region by region. What that settles of the
fTPM's parts, read from the wks (`platform-image/files/wic/trusted-imx95.wks.in`) and the image recipe:

- `tee.bin` with the fTPM and PKCS#11 early TAs: the image carries it twice, and both copies are covered.
  - Inside `imx-boot`: the wks's raw `u-boot` part writes `imx-boot.tagged` at `IMX_BOOT_SEEK`, before partition 1
    (the image recipe keeps `imx-boot` in `WKS_FILE_DEPENDS` and depends on `optee-os:do_deploy`). The region before partition 1 (GPT and
    `imx-boot`) is identical, and the boot partition's `tee.bin` was found byte for byte inside it.
  - As a file in the FAT `boot` partition: that partition is identical as a whole, and `tee.bin` in it is identical
    file by file.

  So neither copy of `tee.bin` embeds anything per build.
- The kernel `Image` and the board's device tree, with `ftpm.cfg` in the kernel's configuration: they are
  in the FAT `boot` partition, which is identical (its volume id is the wks's fixed `--fsuuid`).
- The rootfs, with `trusted-imx95-tee-nv` and the `/data` mountpoint: the ext4 `root` partition is identical.
- GPT GUIDs and the disk GUID: fixed in the wks, and the GPT at both ends of the image is identical. The empty
  `tee-data` partition is identical too.

The debug image, `trusted-imx95-image-debug`, was built twice too, under `reefs`, and its two builds are identical
([the run](../platform-image/real-build-checks.md#a-second-run-with-the-imx-test-fix)).

The IMA inputs change only the kernel `Image` and the added `/etc/ima/ima-policy`, so the fTPM's parts stay
reproducible with them. The image is provisional (#14).

Still open:

- `make platform-image-repro-check REPRO_A=<dir> REPRO_B=<dir>` ([what it compares](../platform-image/build.md)) passed
  on the deploy directories of a real build of the production image, the fTPM TA's stripped ELF, `tee.bin`, the
  `tee-data` partition and the rootfs archive among them
  ([the run](../platform-image/real-build-checks.md#reproducibility-check)). On directories that hold the debug image
  too, the recorded runs matched the TA and `tee.bin` and stopped at the wic and rootfs steps; the check has been
  corrected since, and no run of it on a real debug build is recorded.
- The device tree `imx95-19x19-frdm-pro-trusted.dtb`: the recorded comparisons of two builds name the board's
  `imx95-19x19-frdm-pro.dtb`, not this one. A build that deployed this one is recorded
  ([dma-posture.md](../secure-world/dma-posture.md#the-gate-on-a-real-deploy-directory)), but no comparison of two such
  builds is.
- The image under `rpmb`: the runs above used `reefs`; no Yocto build built the image with `rpmb` (the
  secure world, [above](#the-rpmb-selection-built), and the [`trusted-imx95-tee-nv`
  package](#the-nv-protection-level-in-the-package) were built with it; the Yocto parse took it,
  [rpmb-parse.md](rpmb-parse.md)).
- The board check ([secure-world/build.md](../secure-world/build.md#step-c-on-the-board)).

## Effective OP-TEE storage flags and the device tree's fTPM node

Read from shallow fetches of the pinned commits (not copied; cited only).

**`CFG_REE_FS` and `CFG_RPMB_FS` in the built OP-TEE.** `nxp-imx/imx-optee-os` `99f40897dd1f`:

- Default: `mk/config.mk:161` is `CFG_REE_FS ?= y`; `mk/config.mk:170` is `CFG_RPMB_FS ?= n`
  (`CFG_REE_FS_INTEGRITY_RPMB` follows `CFG_RPMB_FS` at `mk/config.mk:174`). `CFG_REE_FS_TA ?= y` is at `:380`,
  `CFG_SECSTOR_TA ?=` at `:706` and `CFG_SECSTOR_TA_MGMT_PTA ?=` at `:710`.
- Platform override: none. `core/arch/arm/plat-imx/conf.mk` exists, and a search of `core/arch/arm/plat-imx` for
  `REE_FS` and `RPMB` found no match.
- Effective value with our recipe (`optee-ftpm-flags.inc`, default `TRUSTED_IMX95_FTPM_NV = "reefs"`, on the make
  command line through `EXTRA_OEMAKE`): `CFG_REE_FS=y`, `CFG_RPMB_FS=n`. A command-line value wins over `?=`, so the
  recipe's line is explicit and agrees with the default.
  `CFG_REE_FS_TA=n` and `CFG_SECSTOR_TA_MGMT_PTA=n` stay set explicitly, as the defaults above are `y`.
- The meta-imx recipe's own `EXTRA_OEMAKE` sets no storage flag for this machine: `optee-os-common-imx.inc:45-48`
  sets the two log levels only (meta-imx `2eb758f`,
  `meta-imx-bsp/dynamic-layers/meta-arm/recipes-security/optee/`).
- meta-imx has one bbappend that sets storage flags, `recipes-security/stmm-imx/optee-os_%.imx.bbappend:10-26` in the
  same dynamic layer, for a machine with `stmm` in `MACHINE_FEATURES`. No machine file of meta-imx or meta-freescale
  sets that at the pins, and this repository's build configuration does not either, so it adds nothing here. It sets
  `CFG_REE_FS=n`, on which `trusted_imx95_optee_conf_check` stops the build under both selections.

**The device tree's fTPM node.** `nxp-imx/linux-imx` `6e694eda40aa`, `arch/arm64/boot/dts/freescale/`:

- Files searched: the whole `freescale/` directory (1121 files) for `ftpm` and `microsoft,ftpm`, the board's
  `imx95-19x19-frdm-pro.dts` among them. No match. The `firmware` node at `imx95.dtsi:368` holds `scmi` and no OP-TEE or
  fTPM node, and no `linaro,optee` string occurs in the `imx95*` files. The image's own device tree,
  `imx95-19x19-frdm-pro-trusted.dts`, includes that board file and adds no such node.
- The driver's compatible is `microsoft,ftpm` (`drivers/char/tpm/tpm_ftpm_tee.c:312`); without a node the platform
  path never probes, and the driver binds through the TEE bus (`tpm_ftpm_tee.c:328-345`) when the TA's device is
  enumerated, which is the scan `tee-supplicant` triggers once it runs.
- Meaning for `trusted-imx95-tpm.target`: no node, so nothing probes the fTPM before `tee-supplicant`; the ordering
  (`After=tee-supplicant@teepriv0.service`, `dev-tpmrm0.device`) holds as written.
- At boot U-Boot adds an OP-TEE node (`linaro,optee-tz`) and reserved memory to this device tree, and no fTPM node
  (`nxp-imx/uboot-imx` `bb41975`, `arch/arm/mach-imx/dt_optee.c:14`, called from
  `arch/arm/mach-imx/imx9/scmi/soc.c:1960`). The device tree on a running board was not read.

# ftpm — measured boot at the pinned sources

> **Status: PROPOSED** · Scope: which boot stage of the FRDM-IMX95-PRO image can put a measurement into the fTPM's PCRs, read at the pinned public sources · Last verified: 2026-12-27

This page gives the source findings behind the [README's measured-boot table](README.md#measured-boot).
It reads code only: nothing here is a board result. A finding that only the board can settle is
marked **unconfirmed (board)**. On development boards every gap before Linux
user space is accepted as listed ([README](README.md#measured-boot)); each
"closing it" below is an option, not decided and not planned work, unless it names a slice of
[plan 761](../plans/761.md). `CFG_CORE_TPM_EVENT_LOG` and `CFG_TA_MEASURED_BOOT` are on
([build.md](build.md#measured-boot-gaps)): the patched U-Boot SPL writes an event log ([below](#u-boot-spl)), OP-TEE
forwards it and the fTPM TA extends its events. No image has been built with these settings and nothing of them has run
on the board. A new image is checked with `make ftpm-capture-check FTPM_MEASURED_BOOT=on`
([README](README.md#checking-a-capture)).

## Sources

Each finding cites the pinned commit as file and line. The upstream files are not in this repository.

| Component | Repository | Commit | Pinned by |
|-----------|------------|--------|-----------|
| Machine and recipes | nxp-imx/meta-imx | `2eb758f` | `secure-world/bsp.lock` `META_IMX_COMMIT` |
| Machine include | Freescale/meta-freescale | `ca31f33` | `platform-image/manifest.lock` `layer_meta_freescale_commit` |
| U-Boot (SPL and proper) | nxp-imx/uboot-imx | `bb41975` | `boot-container/inputs.lock` `uboot_commit` |
| Boot container | nxp-imx/imx-mkimage | `b1f801d` | meta-imx `meta-imx-bsp/recipes-bsp/imx-mkimage/imx-mkimage_git.inc:8-10`; no lock in this repository names it |
| TF-A BL31 | nxp-imx/imx-atf | `af9eb2c` | `secure-world/bsp.lock` `TFA_COMMIT` |
| OP-TEE OS | nxp-imx/imx-optee-os | `99f4089` | `secure-world/bsp.lock` `OPTEE_COMMIT` |
| fTPM TA | OP-TEE/optee_ftpm | `a09269b` | `secure-world/bsp.lock` `FTPM_COMMIT` |
| Linux | nxp-imx/linux-imx | `6e694ed` | `platform-image/manifest.lock` `kernel_commit` |
| System Manager | nxp-imx/imx-sm | `eec2328` | `system-manager/sm.lock` |

## Boot flow

The machine is `imx95-19x19-lpddr5-frdm-pro` (meta-imx
`meta-imx-bsp/conf/machine/imx95-19x19-lpddr5-frdm-pro.conf:9` requires meta-freescale's
`imx95-evk.inc`; `:28` sets `UBOOT_CONFIG_BASENAME`, `:30-35`
`IMXBOOT_TARGETS`). meta-freescale `conf/machine/include/imx95-evk.inc:18` sets
`SPL_BINARY` to `spl/u-boot-spl.bin`, and `:42-47` make the SD targets
`flash_all flash_a55`. meta-imx
`meta-imx-bsp/recipes-bsp/imx-mkimage/imx-boot_1.0.bb:474-485`
makes the first target the deployed `imx-boot`, so the image boots `flash_all`.

imx-mkimage `iMX95/soc.mak:441-446` builds `flash_all` as two containers. The
first holds the enclave firmware (AHAB), OEI, the System Manager (`-m33`), the
Cortex-M7 image (`-m7`) and U-Boot SPL on the A55 (`-ap`, `:50`). The second
(`u-boot-atf-container.img`, `:287-311`) holds `bl31.bin`, U-Boot and `tee.bin`
(`:63`). uboot-imx `configs/imx95_19x19_frdm_pro_defconfig:32` sets `CONFIG_SPL=y`
and `:50` `CONFIG_SPL_LOAD_IMX_CONTAINER=y`.

**Answer:** U-Boot SPL runs before BL31 and loads BL31, OP-TEE and U-Boot
from the second container. There is no TF-A BL2 on this board. That the
deployed binary is this build is **unconfirmed (board)** (the boot banner shows it).

## Boot ROM and enclave

**Finding:** no public source. The ROM and the enclave authenticate the first
container (RM00284 §3.12, as the README cites); they write no TCG event log
that any later stage reads.

**Closing it:** nothing in this tree can. Whether the enclave exposes image
hashes a later stage could log is a vendor question, **unconfirmed (board)**.

## OEI

**Finding:** the OEI runs before U-Boot SPL. It is in `flash_all`'s first container, ahead of the System Manager
(imx-mkimage `iMX95/soc.mak:168`, `:441-446`). No earlier stage in this tree measures it. The enclave authenticates it
in the first container and writes no event log. Whether the enclave's signed report covers it is **unconfirmed**.

**Closing it:** as for the System Manager below. The list of stages names it with this reason and expects no event.

## System Manager

**Finding:** imx-sm `eec2328` has no event log, PCR or measured-boot code in
`sm/`, `boards/` or `configs/` (its "TPM" names are the timer/PWM block). It
measures nothing and nothing measures it. Whether the enclave's signed report covers it is **unconfirmed**.

**Closing it:** a later stage would have to log the SM image hash; the only
stage that sees the container is the ROM and enclave flow above. Vendor work,
**unconfirmed (board)**.

## Cortex-M7 image

**Finding:** the M7 image sits in `flash_all`'s first container
(`iMX95/soc.mak:441-445`), loaded by the ROM and enclave flow, not by any stage
that measures. No stage logs it. Whether the enclave's signed report covers it is **unconfirmed**.

**Closing it:** as for the System Manager; or drop the M7 from the boot image
(`flash_a55`, `soc.mak:391-395`), a separate owner decision.

## U-Boot SPL

**Finding:** the pinned U-Boot has no TPM, TEE, `MEASURED_BOOT` or hash-log option in the defconfig. Its SPL loads
BL31, OP-TEE and U-Boot in `read_auth_container` (`common/spl/spl_imx_container.c:133`, the images at `:200-208`) and
records nothing about them.

This repository patches it. The patch and its options are in `platform-image/recipes-bsp/u-boot/files/`, and
`u-boot-imx_%.bbappend` applies them to the pinned commit only. SPL is then the first measuring stage of the
`measured-boot-chain` row:

- After the last image is loaded and authenticated, SPL hashes the three images at their load addresses and writes one
  event for each into a TCG crypto-agile log at `0x8A300000`. The events are in the order of the container.
- Each event has PCR 0 and the type `EV_POST_CODE`. The data are the names `SECURE_RT_EL3` (BL31),
  `SECURE_RT_EL1_OPTEE` (OP-TEE) and `BL_33` (U-Boot proper), each with one NUL byte.
- `TRUSTED_IMX95_MEASURED_BOOT_ALGS` selects the digests: `sha256`, `sha384`, `sha512`, or two or three of them in this
  order with a hyphen between them. The default is `sha256`; another value stops the parse.
- An unknown, missing, second or empty image, an image over the log, an entry point outside BL31, or a log that does not
  fit is an error, and SPL does not start the images. `spl_board_prepare_for_boot`
  (`arch/arm/mach-imx/imx9/scmi/soc.c:597`) stops the boot when no complete log was written.

SPL extends no PCR: it writes the log only. OP-TEE reads the log at the address that
`TRUSTED_IMX95_OPTEE_EVENT_LOG` sets ([below](#the-build-time-address-of-the-log)).

What has been built with the patch:

- `make platform-image-parse` passes with the default selection, and stops with `sha1` and with `sha512-sha256`.
- `bitbake u-boot-imx` passes with `sha256` and with `sha256-sha384-sha512`. `u-boot-spl.bin` is 183229 and 186301
  bytes. The limit is 196608 bytes (`CONFIG_SPL_MAX_SIZE`); the linker checks only the ELF sections against it, not the
  whole file.
- The other five selections were not built. No full image with the patch was built, and nothing of it ran on a board.

**Closing it:** nothing measures SPL itself. The ROM and the enclave load it, so the list of stages names it.

## TF-A BL31

**Finding:** imx-atf `af9eb2c` builds no measured boot for i.MX 95.
`make_helpers/defaults.mk:199` sets `MEASURED_BOOT := 0` and `plat/imx/imx9`
has no event-log or measurement code. TF-A measures in its loaders (BL1/BL2);
the i.MX 8M port does so in BL2 only (`plat/imx/imx8m/imx8m_measured_boot.c:37`,
`:53-55`; `imx8m_dyn_cfg_helpers.c:64-79` adds the `arm,tpm_event_log` node).
BL31 here loads nothing: `plat/imx/imx9/common/imx9_bl31_setup.c:62` and `:70`
jump to fixed addresses. `:82` writes one 32-bit zero at `BL32_FDT_OVERLAY_ADDR`
(`0x93200000`, `plat/imx/imx9/imx95/include/platform_def.h:38-39`), and `:83-84`
pass that address to U-Boot and to OP-TEE.
`services/spd/opteed/opteed_main.c:228-232` hands it to OP-TEE as its DT. No event
log is placed there.

The patched [SPL](#u-boot-spl) records BL31 as `SECURE_RT_EL3`.

**Closing it:** the measurement is SPL's (above), so no BL2 is ported; it would be
TF-A code of this repository's own, which [SPEC.md](../SPEC.md#boundaries)
excludes. BL31 passes an empty overlay on, and this repository patches neither
TF-A nor OP-TEE. OP-TEE takes the log at a build-time address
(`CFG_TPM_LOG_BASE_ADDR`) when it is built with `CFG_DT=n`, as it is here
([below](#the-build-time-address-of-the-log)).

## OP-TEE OS and early TAs

**Finding:** imx-optee-os `99f4089` can only forward a log.
`mk/config.mk:829` sets `CFG_CORE_TPM_EVENT_LOG ?= n` and nothing in `plat-imx`
sets it, so the recipe does; `core/kernel/sub.mk:33` builds `tpm.c` only with it. With device-tree
support, `core/kernel/tpm.c:27-82` reads the log's address and `tpm_event_log_size` from
an `arm,tpm_event_log` node. The address property is `tpm_event_log_sm_addr`
here, because `CFG_MAP_EXT_DT_SECURE` is off by default (`mk/config.mk:539`);
with it on, it is `tpm_event_log_addr` (`tpm.c:35-39`).
`core/arch/arm/kernel/boot.c:1017-1022` maps the log from the external DT, and
`core/pta/system.c:313` serves it as `PTA_SYSTEM_GET_TPM_EVENT_LOG`. OP-TEE
extends no PCR and logs neither itself nor its early TAs. Its attestation PTA
(`core/pta/attestation.c`, on by default for the platform,
`core/arch/arm/plat-imx/conf.mk:745`) hashes a TA or the OP-TEE image only when
a caller asks, and the result does not go to the fTPM.

**Closed in the configuration:** `CFG_CORE_TPM_EVENT_LOG=y` with the build-time address below, not run on the
board. OP-TEE hands out the whole region, not only the bytes the log uses
(`core/kernel/tpm.c:103`, `:116`), and refuses a smaller buffer (`:118-121`); the
[fTPM TA](#ftpm-ta) brings one that is large enough. The measurement of OP-TEE
itself is SPL's, with the event `SECURE_RT_EL1_OPTEE`. It covers the early TAs, whose
bytes are inside `tee.bin`.

### The build-time address of the log

`TRUSTED_IMX95_OPTEE_EVENT_LOG` in `platform-image/recipes-security/optee/optee-ftpm-flags.inc` selects it, for the
image recipes and for `scripts/secure-world-build.sh`. It is `on`, which adds four words to OP-TEE's flags:
`CFG_DT=n CFG_CORE_TPM_EVENT_LOG=y CFG_TPM_LOG_BASE_ADDR=0x8A300000 CFG_TPM_MAX_LOG_SIZE=0x1000`. The
[fTPM TA](#ftpm-ta) takes two words of its own. `off` adds no flag to either. The build of OP-TEE stops when the
configuration it generated lacks one of the four, or when the TA was built with the other setting.

The points below compare two builds of the pins of `secure-world/bsp.lock`, one `off` and one `on`. Both have the fTPM
TA without its two words. `tee.bin` has since been built with them for both NV selections
([build.md](../secure-world/build.md#reproducibility)), but not compared here. Nothing of this was run on the board. OP-TEE's `.c`
lines come from the debug information and the symbols of the two builds. The text of its C files was read only for
`tpm.c`, for `ele.c:615-629` and for the static shared memory in (d).

| Point | Result |
|-------|--------|
| (a) The build passes | Holds |
| (b) The address is in the secure window, clear of BL31 and BL32 | Holds |
| (b) The normal world cannot reach it | Holds in the configuration |
| (b) SPL can write there | Holds in the sources |
| (c) What the configuration loses | Holds: no setting is lost |
| (d) Console, interrupt controller, enclave driver, random source, TAs, RPMB | Holds |
| (d) The OP-TEE node that Linux gets | Holds in the sources |
| (d) The static shared memory without a reservation | Holds in the sources: no driver uses it |

**(a) The build.** `scripts/secure-world-build.sh` passes with the setting off and on, and each time its two clean
builds are identical. `bl31.bin` is the same file in both. With the setting on, `tee.bin` maps `0x1000` bytes at
`0x8A300000` as secure memory (`core/kernel/tpm.c:103`, `:148`, called at `core/arch/arm/kernel/boot.c:1022`), and
`core/pta/system.c:313` serves the log.

**(b) The address.** The log takes `0x8A300000` to `0x8A300FFF`.

- The secure window is `0x8A000000` to `0x8DFFFFFF` (`secure-world/bsp.lock:75-76`). BL31 ends below `0x8A240000`
  (`:65-66`) and BL32 starts at `0x8C000000` (`:58-59`). `scripts/secure-world-build.sh` refuses an address that
  leaves the window or overlaps one of the two.
- The System Manager grants the window to the secure A55 agent, for secure access only
  (`system-manager/ap-s-grants.txt:12`, `:57-59`). `scripts/sm-build.sh` refuses a configuration in which a DDR grant
  of another agent overlaps it (`secure-world/bsp.lock:68-74`).
- SPL maps the memory from `0x8A000000`, with a size of `0x06000000` (uboot-imx
  `arch/arm/mach-imx/imx9/scmi/soc.c:480-484`), and the log is inside it. The second container places BL31 at
  `0x8A200000` and `tee.bin` at `0x8C000000` (imx-mkimage `iMX95/soc.mak:43`, `:64`, `:302-304`), on both sides of
  the log and in the same grant.
- Nothing else that SPL places reaches the log. Its page tables start at `0x8A000000` and take 2 MB at most
  (`soc.c:588-592`), so they end below BL31. U-Boot proper is loaded at `0x90200000` (`iMX95/soc.mak:44`), and SPL's
  heap is at `0x93200000` (`configs/imx95_19x19_frdm_pro_defconfig`).

**Who can change the log before the replay.** The fTPM TA replays the log after U-Boot proper and Linux have started,
so the log must be out of their reach from the moment SPL starts them.

- U-Boot proper and Linux run in the normal world. Its System Manager agent has two DDR grants, `0x88000000` to
  `0x89FFFFFF` and from `0x8E000000` up (`system-manager/ap-ns-grants.txt:375`, `:379`). The M7's grant ends at
  `0x89FFFFFF` (`system-manager/m7-grants.txt:19`). None of them reaches the log.
- The only grant over the log is the secure agent's (`system-manager/ap-s-grants.txt:59`), and its rights are
  secure-only (`sec_rwx`, `:12`). A non-secure write to the log is therefore outside every grant of the configuration.
- `scripts/secure-world-build.sh` refuses a log address outside the window (`:390-391`) or over BL31 or BL32
  (`:392-397`).
- `scripts/sm-build.sh` compares the grant lists with the configuration it builds (`:194-199`), and refuses a DDR grant
  of any other agent that overlaps the window (`:200-201`).
- `test/platform_image_optee_flags_test.sh` compares the log's address and size with these grants.
- BL31 and OP-TEE lie in the same grant (`system-manager/ap-s-grants.txt:57`) and can still write the log, as SPL can.
  The log measures both of them. The replayed values therefore rest on these three stages.
- The TA's event-log parser therefore reads bytes that only SPL, BL31 or OP-TEE can write.

This is the configuration as built. That the normal world is refused at this address was not tried on the board.

**(c) The configuration.** `scripts/optee-dt-diff.py` on the two generated `conf.mk` lists `CFG_DT` and
`CFG_EXTERNAL_DT` from `y` to `n`, `CFG_CORE_TPM_EVENT_LOG` from `n` to `y`, and the address and the size as added.
Nothing is lost. `CFG_EXTERNAL_DT` follows `CFG_DT` (`mk/config.mk:538`), and `plat-imx` sets `CFG_DT` only as a
default (`core/arch/arm/plat-imx/conf.mk:718`). Two objects leave the core, `dt.c` and `dt_driver.c`
(`core/kernel/sub.mk:4-5`), and `tpm.c` enters it (`:33`).

**(d) What the image uses.**

- **Console: holds.** Both builds open the UART at `0x44380000` in the platform code
  (`core/arch/arm/plat-imx/main.c:105-108`, `UART1_BASE` from `conf.mk:626`). It is the console of the board's device
  tree ([build.md](../secure-world/build.md#board-fit-of-the-mx95evk-flavour)). Only the build with device-tree
  support can change the console afterwards (`core/arch/arm/kernel/boot.c:1026`).
- **Interrupt controller: holds.** Both builds start the GICv3 from the platform code with the same address
  (`boot_primary_init_intc`, `core/include/drivers/gic.h:81`). The probe from a device tree goes.
- **Enclave driver and random source: hold.** No object of the enclave driver or of its messaging unit calls a
  device-tree function in either build, so the driver's start needs no node (`imx_ele_global_init`,
  `core/drivers/crypto/ele/ele.c:615-627`, registered at `:629`).
  Both builds seed the random generator there (`ele.c:898-909`, called at `core/tee/tee_cryp_utl.c:220`).
- **PKCS#11 and firmware TPM TAs: hold.** Each stripped TA is the same file in both builds, which leave out the
  firmware TPM TA's two words for the log.
- **RPMB: holds for this image.** Its `reefs` selection sets `CFG_RPMB_FS=n`, so neither build has the RPMB code
  (`core/tee/sub.mk:41`). The `rpmb` selection builds with this setting
  ([build.md](../secure-world/build.md#reproducibility)); its RPMB code was not compared.
- **OP-TEE node and reserved memory: hold in the sources.** With device-tree support OP-TEE adds nodes to the overlay BL31
  passes, among them the reservations of its secure memory and of the static shared memory
  (`core/arch/arm/kernel/boot.c:812`, `:830`). With the setting on it writes none.
    - The secure window stays reserved: the image's own device tree has a `no-map` node over it
      ([linux-reservations.md](../secure-world/linux-reservations.md#the-images-device-tree)).
    - The static shared memory, `0x8E000000` to `0x8E1FFFFF`, has no node in the image's device tree, and
      neither OP-TEE driver uses it. Dynamic shared memory stays on in both builds (`mk/config.mk:751`). Without a device
      tree OP-TEE takes the non-secure memory from the platform's own list (`core/kernel/boot.c:178-203`,
      `core/arch/arm/plat-imx/main.c:98`, `:101`), and so it still announces dynamic shared memory
      (`core/arch/arm/tee/entry_fast.c:117-120`). The Linux driver then takes its pool from the kernel's own pages
      (linux-imx `drivers/tee/optee/smc_abi.c:1788`, `:1807`). It maps the static range only when it has no such pool
      (`:1813`, `:1828`): OP-TEE announced no dynamic shared memory, or the allocation of the pool's small descriptor
      failed. Under `reefs` U-Boot does not build its OP-TEE driver ([below](#u-boot-proper)).
    - Linux can therefore use the static range as ordinary memory. OP-TEE accepts pages from it as shared memory like
      any other non-secure page (`core/arch/arm/mm/core_mmu.c:90-94`, `:1740-1742`).
    - The image's device tree has no OP-TEE node either (linux-imx `imx95.dtsi:368`). U-Boot adds one at boot, also
      without an overlay: when the overlay's header is not valid (uboot-imx `arch/arm/mach-imx/dt_optee.c:33-38`), it
      adds the node itself (`:62-78`). It then reserves the region whose base and size BL31 passes on (`:80-101`,
      imx-atf `imx9_bl31_setup.c:74-75`). The static shared memory is outside that region.

## fTPM TA

**Finding:** optee_ftpm `a09269b` replays a log only with
`CFG_TA_MEASURED_BOOT=y` (`sub.mk:101-107`). Then `fTPM.c:233-246` asks the
system PTA for the log (`:99-120`), and `process_event`
(`platform/fTPM_event_log.c:168-355`) extends each event into the PCR it names.
`process_eventlog` (`:357-393`) runs the replay once per TA instance: it returns
at once when `log_extended` (`:24`) is set (`:362-367`), and sets it (`:369`)
before it reads the log's header (`:370`). A log whose header is rejected is
therefore not tried again by that instance. With the setting off, every PCR starts
at its reset value.

**Closed in the configuration:** `TRUSTED_IMX95_OPTEE_EVENT_LOG` `on` builds the TA with
`CFG_TA_MEASURED_BOOT=y CFG_TA_EVENT_LOG_SIZE=4096`, not run on the board. The size is at least OP-TEE's
`CFG_TPM_MAX_LOG_SIZE`, and `scripts/secure-world-build.sh` refuses a smaller one. With a smaller buffer the TA replays
nothing: the buffer is 1024 bytes by default (`sub.mk:102`), OP-TEE refuses one below `CFG_TPM_MAX_LOG_SIZE` (OP-TEE
`core/kernel/tpm.c:118-121`), and the TA goes on without the log (`fTPM.c:235`).

**Its own measurement:** the TA has no event of its own. It is an early TA, so its bytes are part of `tee.bin`, which SPL
measures as `SECURE_RT_EL1_OPTEE`. The [list of stages](../../measured-boot/stages.txt) names the TA with this reason and
expects no event. `scripts/secure-world-build.sh` writes the SHA-256 of `tee.bin` to `SHA256SUMS`, and the TA's UUID and
source commit to `build-info.txt`. It records no digest of the TA itself.

**The log until its replay.** The replay is late: it runs when the TA instance first starts, with the NV on REE FS when
Linux first opens the TA ([plan 761](../plans/761.md#risks)). Who can change the log until then is stated
[beside its address](#the-build-time-address-of-the-log).

## U-Boot proper

**What is built:** the U-Boot append in [`recipes-bsp/u-boot`](../../platform-image/recipes-bsp/u-boot/) takes
the selector `TRUSTED_IMX95_FTPM_NV` of OP-TEE and the TA and adds the configuration fragment of the selection. Another
value stops the parse. The patched [SPL](#u-boot-spl) records U-Boot proper as `BL_33` in both selections.

| Selection | Fragment | U-Boot proper |
|---|---|---|
| `reefs` (the default) | [`ftpm-reefs.cfg`](../../platform-image/recipes-bsp/u-boot/files/ftpm-reefs.cfg) | No option changes. The board's defconfig sets no TPM, TEE, OP-TEE or RPMB option, so there is no TPM driver. |
| `rpmb` | [`ftpm-rpmb.cfg`](../../platform-image/recipes-bsp/u-boot/files/ftpm-rpmb.cfg) | The fTPM driver with what it needs: `TEE`, `OPTEE`, `TPM`, `TPM_V2`, `TPM2_FTPM_TEE` and `SUPPORT_EMMC_RPMB`. The device tree has a `microsoft,ftpm` node and U-Boot's own `linaro,optee-tz` node. |

In uboot-imx `bb41975` the driver depends on `TEE`, `OPTEE` and `TPM_V2` (`drivers/tpm/Kconfig:179-181`) and binds to
the `microsoft,ftpm` node (`drivers/tpm/tpm2_ftpm_tee.c:241`). Patch `0002` of the append adds the node in a file of its
own, and only the `rpmb` fragment includes that file. U-Boot's RPMB relay passes on only reads of the write counter and
authenticated reads and writes, by patch `0003`.

**Why `reefs` has no driver:** U-Boot's OP-TEE supplicant serves no REE FS (`drivers/tee/optee/supplicant.c:85-86`),
only RPMB (`:89`, built with `SUPPORT_EMMC_RPMB`, `drivers/tee/optee/Makefile:6`). With the NV on REE FS the TA's NV
setup fails and the TA panics at creation (optee_ftpm `fTPM.c:167-168`), so U-Boot cannot open the fTPM.

**What `rpmb` leaves off:** the console commands for the RPMB, OP-TEE and the TPM (`CMD_MMC_RPMB`, `CMD_OPTEE_RPMB`,
`CMD_OPTEE`, `CMD_TPM`, `SCP03`), and `EFI_TCG2_PROTOCOL`. The EFI protocol extends PCR 0 with a version event of its own
(`lib/efi_loader/efi_tcg2.c`), which the log of SPL does not hold.

**What is still open:**

- No code of U-Boot opens the fTPM yet. The kernel, its command line and the initramfs are measured by no stage until
  slice 12 of [plan 761](../plans/761.md). Under `reefs` they stay not measured, because this gap cannot close there.
- The `rpmb` selection needs the RPMB key programmed: a permanent hardware change that needs the explicit approval of
  the owner. No build of this repository programs it.
- Nothing of this section has run on the board. The resolved configuration and the device tree of both selections were
  checked on the pinned source.

## Linux kernel and initramfs

**Finding:** linux-imx `6e694ed` reads a firmware event log from ACPI, EFI or a
DT property (`drivers/char/tpm/eventlog/common.c:76-95`): `of.c:64` wants
`linux,sml-base` on the TPM's DT node, or else a reserved `memory-region` there
(`:25-43`), and `efi.c:32` an EFI TCG2 log table. Only
with one does `common.c:115-137` create `binary_bios_measurements`. Neither is
produced here (no EFI TCG2 in U-Boot, no fTPM DT node). At boot U-Boot adds an
OP-TEE node (`linaro,optee-tz`) and reserved memory to the Linux device tree,
but no fTPM node (uboot-imx `arch/arm/mach-imx/dt_optee.c:14`, called from
`arch/arm/mach-imx/imx9/scmi/soc.c:1960`). The kernel and
initramfs are measured by no stage. Whether the fTPM's TEE-bus device carries
a DT node at all is **unconfirmed (board)**: `ls /sys/kernel/security/tpm0/`.

**Closing it:** U-Boot measures the kernel and initramfs and hands the log on
(EFI TCG2, or `linux,sml-base` in the DT), which needs the U-Boot item above.

## Linux user space (IMA)

**Finding:** IMA runs in TPM-bypass and never extends PCR 10; traced in
[ima.md](../hsm-self-defence/ima.md#init-order-ima-starts-before-the-firmware-tpm-exists).

**Closing it:** that page's options (a) to (d). Not repeated here.

## Summary

| Stage | Extends fTPM PCRs at the pins? | What closing it would take | Owner decision |
|-------|-------------------------------|----------------------------|----------------|
| Boot ROM, enclave | No log; **unconfirmed (board)** | Vendor question | Vendor |
| OEI | No | As the System Manager | Vendor |
| System Manager | No | A later stage logs it; vendor work | Vendor |
| Cortex-M7 image | No | As SM, or drop M7 (`flash_a55`) | Yes |
| U-Boot SPL | No; the patched SPL writes the log and extends nothing | Nothing measures SPL itself; OP-TEE and the fTPM TA read its log | No: decided, plan 761 Q1 |
| TF-A BL31 | No (`MEASURED_BOOT := 0`, no BL2) | SPL's event covers it; no patch on TF-A | No: decided, plan 761 Q3 |
| OP-TEE OS, early TAs | No; forwards SPL's log to the TA | On in the configuration; the board run is open | No: plan 761, slice 9 |
| fTPM TA | Yes: extends the events of SPL's log | On in the configuration; the board run is open. The list of stages names the TA: its bytes are in `tee.bin`, which SPL measures | No: plan 761, slice 9 |
| U-Boot proper | No. The `rpmb` selection builds the driver, and nothing in U-Boot opens the TPM yet; impossible under `reefs`, which has no driver | Code that opens the TPM; RPMB NV | Yes (RPMB key is permanent) |
| Linux kernel, initramfs | No log | U-Boot measures and hands on a log | Follows U-Boot |
| Linux user space (IMA) | No (TPM-bypass) | [ima.md](../hsm-self-defence/ima.md) options | Yes |

Board-only: that the deployed boot image is this build, what the enclave
records, and whether the fTPM device carries a DT node.

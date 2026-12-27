# ftpm — measured boot at the pinned sources

> **Status: PROPOSED** · Scope: which boot stage of the FRDM-IMX95-PRO image can put a measurement into the fTPM's PCRs, read at the pinned public sources · Last verified: 2026-12-27

This page gives the source findings behind the [README's measured-boot table](README.md#measured-boot).
It reads code only: nothing here is a board result, and it changes no flag and closes no gap. A finding that only the board can settle is
marked **unconfirmed (board)**. On development boards every gap before Linux
user space is accepted as listed ([README](README.md#measured-boot)); each
"closing it" below is an option, not decided and not planned work. `CFG_CORE_TPM_EVENT_LOG` and
`CFG_TA_MEASURED_BOOT` stay off until a stage writes an event log
([build.md](build.md#measured-boot-gaps)).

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
`conf/machine/imx95-19x19-lpddr5-frdm-pro.conf:9` requires meta-freescale's
`imx95-evk.inc`; `:28` sets `UBOOT_CONFIG_BASENAME`, `:30-35`
`IMXBOOT_TARGETS`). meta-freescale `conf/machine/include/imx95-evk.inc:18` sets
`SPL_BINARY` to `spl/u-boot-spl.bin`, and `:42-47` make the SD targets
`flash_all flash_a55`. meta-imx `recipes-bsp/imx-mkimage/imx-boot_1.0.bb:474-485`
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

## System Manager

**Finding:** imx-sm `eec2328` has no event log, PCR or measured-boot code in
`sm/`, `boards/` or `configs/` (its "TPM" names are the timer/PWM block). It
measures nothing and nothing measures it.

**Closing it:** a later stage would have to log the SM image hash; the only
stage that sees the container is the ROM and enclave flow above. Vendor work,
**unconfirmed (board)**.

## Cortex-M7 image

**Finding:** the M7 image sits in `flash_all`'s first container
(`iMX95/soc.mak:441-445`), loaded by the ROM and enclave flow, not by any stage
that measures. No stage logs it.

**Closing it:** as for the System Manager; or drop the M7 from the boot image
(`flash_a55`, `soc.mak:391-395`), a separate owner decision.

## U-Boot SPL

**Finding:** the defconfig has no TPM, TEE, `MEASURED_BOOT` or hash-log option;
SPL loads BL31, OP-TEE and U-Boot and records nothing about them.

**Closing it:** SPL needs a measuring loader that writes an event log, and the
log's place has to reach OP-TEE through BL31 (below). U-Boot has no such SPL
feature for this container format: a patch on the pinned U-Boot. SPL is the first
measuring stage of the `measured-boot-chain` row
([plan 761](../plans/761.md), slice 8).

## TF-A BL31

**Finding:** imx-atf `af9eb2c` builds no measured boot for i.MX 95.
`make_helpers/defaults.mk:199` sets `MEASURED_BOOT := 0` and `plat/imx/imx9`
has no event-log or measurement code. TF-A measures in its loaders (BL1/BL2);
the i.MX 8M port does so in BL2 only (`plat/imx/imx8m/imx8m_measured_boot.c:37`,
`:53-55`; `imx8m_dyn_cfg_helpers.c:64-79` adds the `arm,tpm_event_log` node).
BL31 here loads nothing: `plat/imx/imx9/common/imx9_bl31_setup.c:62` and `:70`
jump to fixed addresses, and `:82-84` zero the device-tree overlay area at
`BL32_FDT_OVERLAY_ADDR` and pass it to OP-TEE, which
`services/spd/opteed/opteed_main.c:228-232` hands over as OP-TEE's DT. No event
log is placed there.

**Closing it:** the measurement is SPL's (above), so no BL2 is ported; it would be
TF-A code of this repository's own, which [SPEC.md](../SPEC.md#boundaries)
excludes. BL31 passes an empty overlay on, and this repository patches neither
TF-A nor OP-TEE. OP-TEE takes the log at a build-time address
(`CFG_TPM_LOG_BASE_ADDR`) when it is built with `CFG_DT=n`. That setting builds on
this platform and is off; two points of it are not checked
([below](#the-build-time-address-of-the-log)).

## OP-TEE OS and early TAs

**Finding:** imx-optee-os `99f4089` can only forward a log, and does not here.
`mk/config.mk:829` sets `CFG_CORE_TPM_EVENT_LOG ?= n` and nothing in `plat-imx`
sets it; `core/kernel/sub.mk:33` builds `tpm.c` only with it. When on,
`core/kernel/tpm.c:27-82` reads the log's address and `tpm_event_log_size` from
an `arm,tpm_event_log` node. The address property is `tpm_event_log_sm_addr`
here, because `CFG_MAP_EXT_DT_SECURE` is off by default (`mk/config.mk:539`);
with it on, it is `tpm_event_log_addr` (`tpm.c:35-39`).
`core/arch/arm/kernel/boot.c:1017-1022` maps the log from the external DT, and
`core/pta/system.c:313` serves it as `PTA_SYSTEM_GET_TPM_EVENT_LOG`. OP-TEE
extends no PCR and logs neither itself nor its early TAs. Its attestation PTA
(`core/pta/attestation.c`, on by default for the platform,
`core/arch/arm/plat-imx/conf.mk:745`) hashes a TA or the OP-TEE image only when
a caller asks, and the result does not go to the fTPM.

**Closing it:** `CFG_CORE_TPM_EVENT_LOG=y` with the build-time address above, useful
only once SPL writes the log there. A measurement of OP-TEE itself comes from SPL,
and covers its early TAs, whose bytes are inside `tee.bin`.

### The build-time address of the log

`TRUSTED_IMX95_OPTEE_EVENT_LOG` in `platform-image/recipes-security/optee/optee-ftpm-flags.inc` selects it, for the
image recipe and for `scripts/secure-world-build.sh`. It is `off`, and `off` adds no flag. `on` adds four words:
`CFG_DT=n CFG_CORE_TPM_EVENT_LOG=y CFG_TPM_LOG_BASE_ADDR=0x8A300000 CFG_TPM_MAX_LOG_SIZE=0x1000`.

The points below compare two builds of the pins of `secure-world/bsp.lock`, one `off` and one `on`. Nothing of this
was run on the board. The `.c` lines come from the debug information and the symbols of the two builds. The text of
the C files was not read.

| Point | Result |
|-------|--------|
| (a) The build passes | Holds |
| (b) The address is in the secure window, clear of BL31 and BL32 | Holds |
| (b) The normal world cannot reach it | Holds in the configuration |
| (b) SPL can write there | **Not checked** |
| (c) What the configuration loses | Holds: no setting is lost |
| (d) Console, interrupt controller, enclave driver, random source, TAs, RPMB | Holds |
| (d) The OP-TEE node and the reserved memory that Linux gets | **Not checked** |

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
- No file in this repository shows that SPL can write at this address. The second container places BL31 at
  `0x8A200000` and `tee.bin` at `0x8C000000` (imx-mkimage `iMX95/soc.mak:43`, `:64`, `:302-304`), on both sides of
  the log and in the same grant. SPL's own memory map was not read.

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
  device-tree function in either build, so the driver's start needs no node (`core/drivers/crypto/ele/ele.c:627`).
  Both builds seed the random generator there (`ele.c:898-909`, called at `core/tee/tee_cryp_utl.c:220`).
- **PKCS#11 and firmware TPM TAs: hold.** Each stripped TA is the same file in both builds.
- **RPMB: holds for this image.** Its `reefs` selection sets `CFG_RPMB_FS=n`, so neither build has the RPMB code
  (`core/tee/sub.mk:41`). The `rpmb` selection was not built with this setting.
- **OP-TEE node and reserved memory: not checked.** With device-tree support OP-TEE adds nodes to the overlay BL31
  passes, among them the reservations of its secure memory and of the static shared memory
  (`core/arch/arm/kernel/boot.c:812`, `:830`). With the setting on it writes none.
    - The secure window stays reserved: the image's own device tree has a `no-map` node over it
      ([linux-reservations.md](../secure-world/linux-reservations.md#the-images-device-tree)).
    - The static shared memory, `0x8E000000` to `0x8E1FFFFF`, has no node in the image's device tree. Dynamic shared
      memory stays on in both builds (`mk/config.mk:751`). Whether Linux uses the static range is open
      ([build.md](../secure-world/build.md#board-fit-of-the-mx95evk-flavour)).
    - The image's device tree has no OP-TEE node either (linux-imx `imx95.dtsi:368`). U-Boot adds one at boot (uboot-imx
      `arch/arm/mach-imx/dt_optee.c:14`). Whether it does so without an overlay from OP-TEE was not read. Without the
      node Linux does not find OP-TEE, so this must be settled before the setting is turned on.

## fTPM TA

**Finding:** optee_ftpm `a09269b` replays a log only with
`CFG_TA_MEASURED_BOOT=y` (`sub.mk:101-107`). Then `fTPM.c:233-246` asks the
system PTA for the log (`:99-120`), and `process_event`
(`platform/fTPM_event_log.c:168-355`) extends each event into the PCR it names.
`process_eventlog` (`:357-393`) runs the replay once per TA instance: it returns
at once when `log_extended` (`:24`) is set (`:362-367`), and sets it (`:369`)
before it reads the log's header (`:370`). A log whose header is rejected is
therefore not tried again by that instance. Off, as here, every PCR starts at
its reset value.

**Closing it:** set `CFG_TA_MEASURED_BOOT=y` after OP-TEE forwards a log; on
its own it replays nothing. The TA has no event of its own: it is named as covered
by OP-TEE's measurement.

## U-Boot proper

**Finding:** uboot-imx `bb41975`'s `imx95_19x19_frdm_pro_defconfig` sets no
TPM, TEE, OP-TEE, RPMB, `MEASURED_BOOT` or TCG2 option, and the i.MX 9 Kconfig
selects none. The EFI loader is built, because it is on by default for Armv8
(`lib/efi_loader/Kconfig:18`), but its TCG2 protocol depends on `TPM_V2`
(`:437-440`), which is off. The fTPM driver needs `TEE`, `OPTEE` and `TPM_V2`
(`drivers/tpm/Kconfig:179-181`) and a `microsoft,ftpm` node
(`drivers/tpm/tpm2_ftpm_tee.c:241`); no i.MX device tree in this U-Boot has
one. U-Boot's OP-TEE supplicant serves no REE FS
(`drivers/tee/optee/supplicant.c:85-86`), only RPMB (`:89`, built with
`SUPPORT_EMMC_RPMB`, `drivers/tee/optee/Makefile:6`). With the NV on REE FS the
TA's NV setup fails and the TA panics at creation (optee_ftpm
`fTPM.c:167-168`), so U-Boot cannot open the fTPM. The BSP does not
build the driver either.

**Closing it:** a U-Boot defconfig fragment (`TEE`, `OPTEE`, `TPM_V2`,
`TPM2_FTPM_TEE`, `MEASURED_BOOT` or `EFI_TCG2_PROTOCOL`, `SUPPORT_EMMC_RPMB`),
the `microsoft,ftpm` node, and the NV on RPMB (the `rpmb` selection),
which needs the RPMB key programmed: a permanent hardware change that needs
explicit owner approval. Under `reefs` this gap cannot close, and the kernel, its
command line and the initramfs are stated as not measured ([plan 761](../plans/761.md),
slices 11 and 12).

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
| System Manager | No | A later stage logs it; vendor work | Vendor |
| Cortex-M7 image | No | As SM, or drop M7 (`flash_a55`) | Yes |
| U-Boot SPL | No | Measuring loader + event log at a build-time address; a patch on U-Boot | No: decided, plan 761 Q1 |
| TF-A BL31 | No (`MEASURED_BOOT := 0`, no BL2) | SPL measurement; no patch on TF-A | No: decided, plan 761 Q3 |
| OP-TEE OS, early TAs | No; forwarding off | `TRUSTED_IMX95_OPTEE_EVENT_LOG` on after a producer exists and its two open points are checked | No: off until a stage writes a log |
| fTPM TA | Replay off | `CFG_TA_MEASURED_BOOT=y` after the above; named, covered by OP-TEE's measurement | No: off until a stage writes a log |
| U-Boot proper | No driver; impossible under `reefs` | Defconfig fragment, DT node, RPMB NV | Yes (RPMB key is permanent) |
| Linux kernel, initramfs | No log | U-Boot measures and hands on a log | Follows U-Boot |
| Linux user space (IMA) | No (TPM-bypass) | [ima.md](../hsm-self-defence/ima.md) options | Yes |

Board-only: that the deployed boot image is this build, what the enclave
records, and whether the fTPM device carries a DT node.

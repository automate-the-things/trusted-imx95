# Platform image: eMMC layout

> **Status: proposed, pending owner approval.** Provisional, part of the image build system (#14). This document decides nothing: it puts,
> region by region, what is known about where each piece of the image sits on the FRDM-IMX95-PRO's eMMC, with the
> source of each fact. A fact without a source is marked **unconfirmed**. Refs #160.

## Scope

The four regions of the eMMC device (the two hardware boot partitions, the RPMB partition and the user area): what
sits in each, at what offset, and who writes it. Not covered: the update and rollback path (still
[Missing](architecture.md#missing)), the choice of production boot medium decision (the owner's), and any procedure for writing the device.
Board steps are named only to say what they do; nothing here runs, scripts or authorises one.

## Sources

| ID | Source | Used for |
|----|--------|----------|
| M | `imx-mkimage` branch `lf-6.18.37_2.1.0`: `Readme.imx95`, `iMX95/soc.mak` | `flash.bin` contents and offsets |
| B | `meta-imx` tag `rel_imx_6.18.37_2.1.0`, machine `imx95-19x19-lpddr5-frdm-pro.conf`, and `meta-freescale` `conf/machine/include/imx95-evk.inc` | The boot container the image deploys |
| U | `uboot-imx` tag `lf-6.18.37-2.1.0`: `configs/imx95_19x19_frdm_pro_defconfig`, `drivers/fastboot/fb_fsl/fb_fsl_partitions.c`; U-Boot `doc/board/nxp/imx95_frdm.rst` (tag `v2027.01-rc1`) | The U-Boot environment, the `flash.bin` offset written by fastboot |
| D | `mfgtools` (`uuu`) commit `450ef66`: `uuu/emmc_burn_loader.lst`, `uuu/emmc_burn_all.lst` | How `uuu` writes the boot partition and sets the boot-partition configuration |
| F | [docs/ftpm/README.md](../ftpm/README.md) | RPMB and the REE file system as the fTPM's NV |
| W | `platform-image/files/wic/trusted-imx95.wks.in` with the `tee-data` partition of #140 (PR #158, branch `row/140-ftpm-image`) | The user-area partitions |
| O | Owner ruling 1234, as stated in the brief of this lane; not recorded in a document of this repository | Who writes the production RPMB NV |

## Regions

Columns: what sits there, where, who writes it, source. "Unconfirmed" is the answer where no source gives it.

### boot0 (hardware boot partition 1)

| What | Offset | Written by | Source |
|------|--------|------------|--------|
| `flash.bin` (the boot container set) when the eMMC boot partition is the boot medium | 0 of the partition | NXP's fastboot code through `uuu` (a board step), or the boot-container flow of the image | U, D |
| Which partition the boot ROM reads (the boot-partition configuration, `mmc partconf`) | a setting on the eMMC device, not data in the partition | `uuu`'s eMMC scripts set it; it can be changed back | D |
| Whether the boot ROM falls back to the user area at 32 KiB when booting from eMMC, and whether a secondary container set exists | unconfirmed | unconfirmed | none |

### boot1 (hardware boot partition 2)

| What | Offset | Written by | Source |
|------|--------|------------|--------|
| Nothing is proposed or sourced for it. Unconfirmed whether it holds a second copy of `flash.bin` | unconfirmed | unconfirmed | none in U or D |

### RPMB

| What | Offset | Written by | Source |
|------|--------|------------|--------|
| The fTPM's NV, only if RPMB is chosen over the REE file system | addressed by RPMB block, not by byte offset; layout unconfirmed | OP-TEE through `tee-supplicant`; the production NV is written after OEM close by the provisioning station (the owner's decision) | F (storage table) |
| The RPMB authentication key | the device's key register | Nothing in this repository writes it. Programming it is one-time and irreversible, and is the owner's decision | F §open questions |

### User area

| What | Offset | Written by | Source |
|------|--------|------------|--------|
| The U-Boot environment (16 KiB) | 7 MiB (`0x700000`) | U-Boot at run time; **unconfirmed:** which MMC device and hardware partition it uses | U (defconfig) |
| `flash.bin`, when the user area is the boot medium instead of boot0 | 32 KiB (`0x8000`) | the boot-container flow, a board step | M, B, U |
| Partition table | GPT, from the start of the device | wic, when the image is built | W |
| `/boot` (vfat, label `boot`, 256 MiB, aligned to 8192 KiB) | first partition; start offset unconfirmed | wic | W |
| `/` (ext4, label `root`, 1024 MiB fixed, 4096-byte blocks) | second partition; start offset unconfirmed | wic | W |
| `tee-data` (ext4, 64 MiB, the fTPM NV under REE FS storage) | third partition; start offset unconfirmed | wic; recreated empty by every full-image flash | W, F (REE FS row) |

The user-area partition rows are the layout proposed in #140. The `/boot` start and the two sizes the wks file marks
as provisional (the root and `tee-data` sizes, MISSING there) are not decided. The `flash.bin` at 32 KiB and the
first partition must not overlap: whether the alignment keeps them apart is **unconfirmed** (the partition start
offsets are not given by any source).

## What is still missing

- The update and rollback path, and how the image is written to each boot device (architecture.md, Missing).
- Offsets of the user-area partitions, and whether any partition sits in front of `/boot`.
- boot1's use, the boot ROM's fallback behaviour, and the RPMB block layout of the fTPM's NV.
- The boot switch settings for each boot medium (FRDM-IMX95-PRO board user manual, UM12527).

## Open questions

These are the owner's to answer.

1. The production boot medium, and with it whether `flash.bin` sits in boot0 or at 32 KiB of the user area.
2. Whether boot1 holds anything, and whether the user-area layout of #140 is accepted: both wait on question 1 and on PR #158.

## Board steps

`uuu` (serial download of `flash.bin`, writing the eMMC boot partition and the user area) and `mmc partconf` (the
boot-partition setting) are the board steps that write this layout (source D). Nothing here runs either, programs an
RPMB key, touches a fuse or the life-cycle state, or flashes anything.

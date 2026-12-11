# Platform image: eMMC layout

> **Status: proposed, pending owner approval.** Provisional, part of the image build system (#14). This document decides nothing: it puts,
> region by region, what is known about where each piece of the image sits on the FRDM-IMX95-PRO's eMMC, with the
> source of each fact. A fact without a source is marked **unconfirmed**. Refs #160.

## Scope

The four regions of the eMMC device (the two hardware boot partitions, the RPMB partition and the user area): what
sits in each, at what offset, and who writes it. Not covered: the update and rollback path (still
[Missing](architecture.md#missing)), the production boot medium decision (the owner's), and any procedure for
writing the device. Board steps are named only to say what they do; nothing here runs, scripts or authorises one.

## Sources

| ID | Source | Used for |
|----|--------|----------|
| M | `imx-mkimage` branch `lf-6.18.37_2.1.0`: `Readme.imx95`, `iMX95/soc.mak` | `flash.bin` contents and offsets |
| B | `meta-imx` tag `rel_imx_6.18.37_2.1.0`, machine `imx95-19x19-lpddr5-frdm-pro.conf`, and `meta-freescale` `conf/machine/include/imx95-evk.inc` | The boot container the image deploys |
| U | `uboot-imx` tag `lf-6.18.37-2.1.0`: `configs/imx95_19x19_frdm_pro_defconfig`, `drivers/fastboot/fb_fsl/fb_fsl_partitions.c`; U-Boot `doc/board/nxp/imx95_frdm.rst` (tag `v2027.01-rc1`) | The U-Boot environment, the `flash.bin` offset written by fastboot |
| D | `mfgtools` (`uuu`) commit `450ef66`: `uuu/emmc_burn_loader.lst`, `uuu/emmc_burn_all.lst` | How `uuu` writes the boot partition and sets the boot-partition configuration |
| F | [docs/ftpm/README.md](../ftpm/README.md) | RPMB and the REE file system as the fTPM's NV |
| W | `platform-image/files/wic/trusted-imx95.wks.in` on main: part lines 48 to 52, `bootloader` line 54 | The user-area partitions: order, alignment, size, GPT name and identifiers |
| P | `scripts/platform-image-wic-layout.py plan`: the W parts placed with the rules of wic 5974ade (the standalone wic OE-core 5d1aa5c pins in `meta/recipes-support/wic/wic_0.3.0.bb` line 7); the script's header cites the file and lines of each rule (W1 to W8) | Computed starts and ends in the user area, and the overlap result |
| M1 | meta-freescale ca31f33 `conf/machine/include/imx95-evk.inc` line 56, which meta-imx 2eb758f `meta-imx-bsp/conf/machine/imx95-19x19-lpddr5-frdm-pro.conf` line 9 requires | `IMX_BOOT_SEEK` = 32 (KiB), the `--align` of the wks `u-boot` part |
| U1 | U-Boot bb41975: `configs/imx95_19x19_frdm_pro_defconfig` lines 12, 13 and 111; `env/Kconfig` lines 730 to 733; `env/mmc.c` lines 157 to 160 and 251 to 254; `arch/arm/mach-imx/imx9/soc.c` lines 77 to 101 | The environment's offset, size, device and hardware partition |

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
| Primary GPT: protective MBR, header and 128 entries (34 sectors) | bytes 0 to 17408 | wic, when the image is built | W line 54, P (W2) |
| `flash.bin`: wks line 48, part `u-boot` (`imx-boot.tagged`, no GPT entry), when the user area is the boot medium instead of boot0 | from 32 KiB (`0x8000`, byte 32768); a real build's is 3197992 bytes ([real-build-checks.md](real-build-checks.md#checks-on-each-build)), and up to 7307264 bytes it ends before the environment | wic writes it into the image; on the board, the boot-container flow (a board step) | M, B, M1, P (W3) |
| The U-Boot environment (16 KiB) | 7 MiB (`0x700000`, byte 7340032) to byte 7356416 | U-Boot at run time, in the user area (hardware partition 0) of the device the boot ROM booted from; **unconfirmed:** how the ROM's device instance maps to U-Boot's MMC index | U, U1 |
| p1 `/boot` (vfat, label and GPT name `boot`, 256 MiB fixed, aligned to 8192 KiB) | 8 MiB (byte 8388608) to 264 MiB (byte 276824064) | wic | W line 49, P (W3, W6, W8) |
| p2 `/` (ext4, label and GPT name `root`, 1024 MiB fixed, 4096-byte blocks) | 264 MiB (byte 276824064) to 1288 MiB (byte 1350565888) | wic | W line 50, P (W3, W6) |
| p3 `xkms-state` (ext4, label and GPT name `xkms-state`, 256 MiB fixed, aligned to 8192 KiB; xkmsd's state on `/var/lib/xkms`) | 1288 MiB (byte 1350565888) to 1544 MiB (byte 1619001344) | wic; xkmsd at run time | W line 51, P (W3, W6) |
| p4 `tee-data` (ext4, GPT name `tee-data`, 64 MiB, no alignment; the fTPM NV under REE FS storage) | 1544 MiB (byte 1619001344) to 1608 MiB (byte 1686110208) | wic; recreated empty by every full-image flash | W line 52, P (W5, W6), F (REE FS row) |
| Backup GPT: 128 entries and header (33 sectors), after one free sector | byte 1686110720 to the end of the image, byte 1686127616 | wic | P (W7) |

Rows p1 to p4 are the GPT partitions in wks order. Offsets are bytes from the start of the user area, start
included and end excluded, as P prints them from the wks on main with `IMX_BOOT_SEEK=32` (M1) and the environment at
`0x700000`, `0x4000` bytes (U1). The wks marks the `tee-data` size as provisional; no source sizes it.

Overlap result (P): no region overlaps another. `flash.bin` starts at 32 KiB, after the primary GPT, and has 7307264
bytes before the environment; `/boot` starts at 8 MiB, after the environment. A larger `imx-boot.tagged` runs into the
environment first, and wic then also moves `/boot` past it. The `imx-boot.tagged` of a real build is 3197992 bytes, in
both builds of [real-build-checks.md](real-build-checks.md#checks-on-each-build) (`plan --uboot-size` takes it), under
the 7307264 bytes before the environment. One input stays **unconfirmed**: the environment's device, since the ROM instance
to MMC index mapping is not sourced and only the U-Boot `-u-boot.dtsi` of the board was checked for an offset
property (U1, `env/mmc.c` lines 157 to 160).

To check a built image against this plan, without writing it: `python3 scripts/platform-image-wic-layout.py check
--wic <image>.wic --wks platform-image/files/wic/trusted-imx95.wks.in --var IMX_BOOT_SEEK=32 --uboot-size <bytes>
--env-offset 0x700000 --env-size 0x4000`. It compares the protective MBR, both GPT headers and their entries (GUID,
name, start, size, within the header's usable LBAs) with the plan. Each header's entry array must be 128 entries of
128 bytes, at LBA 2 for the primary and right before the backup header for the backup, and its usable LBAs must match
the plan; the extent a header declares is also checked for overlap with `flash.bin`, the environment and every
partition, so a CRC-valid header with a longer or moved array fails. It also fails on every failure of the plan itself as
well (an overlap, `flash.bin` off `IMX_BOOT_SEEK`): an image whose GPT matches a plan with an overlap fails. A zero or
negative `--uboot-size` or `--env-size`, or a negative `--env-offset`, is a usage error (exit 2). On the `.wic` of two real
builds, with `--uboot-size 3197992`, it PASSes and reports the four GPT entries `boot`, `root`, `xkms-state` and
`tee-data` ([real-build-checks.md](real-build-checks.md#checks-on-each-build)).

## What is still missing

- The update and rollback path, and how the image is written to each boot device (architecture.md, Missing).
- boot1's use, the boot ROM's fallback behaviour, and the RPMB block layout of the fTPM's NV.
- The boot switch settings for each boot medium (FRDM-IMX95-PRO board user manual, UM12527).

## Open questions

These are the owner's to answer. They are questions 1, 3 and 10 of [the row's plan](../plans/204.md#owner-questions).

1. The production boot medium, and with it whether `flash.bin` sits in boot0 or at 32 KiB of the user area.
2. Whether this image is written to the eMMC user area, and whether the user-area layout of #140 is accepted.
3. Whether boot1 holds a second boot copy, and whether the U-Boot environment is writable; both are decided with
   the boot-container row.

For the boot partitions on development boards: test images "boot from removable microSD or serial download to RAM,
observation only; nothing writes the eMMC boot partitions or any fuse" (owner decision 1873, queue item 457). This document
and the row's scripts write none of the regions above.

## Board steps

`uuu` (serial download of `flash.bin`, writing the eMMC boot partition and the user area) and `mmc partconf` (the
boot-partition setting) are the board steps that write this layout (source D). The layout check runs neither,
programs no RPMB key, touches no fuse and no life-cycle state, and flashes nothing; nothing else here does either.

# Platform image: eMMC layout

> **Status: REFERENCE** · Scope: trusted-imx95 `platform-image` · Last verified: 2026-12-27

Layout status: proposed, pending owner approval. The layout is part of the image build system (#14).

This page lists, region by region, where each piece of the image sits on the FRDM-IMX95-PRO's eMMC, with the source
of each fact. A fact without a source is marked **unconfirmed**. The page decides nothing.

## Scope

The four regions of the eMMC device (the two hardware boot partitions, the RPMB partition and the user area): what
sits in each, at what offset, and who writes it. Not covered: the update and rollback path
([plan 204](../plans/204.md#update-path)), and any procedure for
writing the device. Board steps are named only to say what they do; nothing here runs, scripts or authorises one.

## Sources

| ID | Source | Used for |
|----|--------|----------|
| M | `imx-mkimage` branch `lf-6.18.37_2.1.0`: `Readme.imx95`, `iMX95/soc.mak` | `flash.bin` contents |
| B | `meta-imx` commit `2eb758f` (upstream tag `rel_imx_6.18.37_2.1.0_v1`), machine `imx95-19x19-lpddr5-frdm-pro.conf`, and `meta-freescale` `conf/machine/include/imx95-evk.inc` | The boot container the image deploys |
| U | `uboot-imx` tag `lf-6.18.37-2.1.0`: `configs/imx95_19x19_frdm_pro_defconfig`, `drivers/fastboot/fb_fsl/fb_fsl_partitions.c`; U-Boot `doc/board/nxp/imx95_frdm.rst` (tag `v2027.01-rc1`) | The U-Boot environment, the `flash.bin` offset written by fastboot |
| D | `mfgtools` (`uuu`) commit `450ef66`: `uuu/emmc_burn_loader.lst`, `uuu/emmc_burn_all.lst` | How `uuu` writes the boot partition and sets the boot-partition configuration |
| F | [docs/ftpm/README.md](../ftpm/README.md) | RPMB and the REE file system as the fTPM's NV |
| W | `platform-image/files/wic/trusted-imx95.wks.in`: part lines 51 to 55, `bootloader` line 57 | The user-area partitions: order, alignment, size, GPT name and identifiers |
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
| A second copy of `flash.bin`, which the boot ROM starts when the first does not pass; a design, **unconfirmed** on a board | 0 of the partition | slice 29 of [plan 204](../plans/204.md); its first write needs the owner's explicit approval | IMX95RM §13.12.2, §13.13.10; none in U or D |

### RPMB

| What | Offset | Written by | Source |
|------|--------|------------|--------|
| The fTPM's NV, only in a production image built with `TRUSTED_IMX95_FTPM_NV = "rpmb"`. The default is `reefs`, the REE file system, and the debug image refuses `rpmb` | addressed by RPMB block, not by byte offset; layout unconfirmed | OP-TEE; the path of its RPMB frames to the eMMC is unconfirmed; the production NV is written after OEM close, by the provisioning station | F (storage table) |
| The RPMB authentication key | the device's key register | Nothing in this repository writes it. Programming it is one-time and irreversible, and is the owner's decision | F §open questions |

### User area

| What | Offset | Written by | Source |
|------|--------|------------|--------|
| Primary GPT: protective MBR, header and 128 entries (34 sectors) | bytes 0 to 17408 | wic, when the image is built | W line 57, P (W2) |
| `flash.bin`: wks line 51, part `u-boot` (`imx-boot.tagged`, no GPT entry), when the user area is the boot medium instead of boot0 | from 32 KiB (`0x8000`, byte 32768); a real build's is 3197992 bytes ([real-build-checks.md](real-build-checks.md#checks-on-each-build)), and up to 7307264 bytes it ends before the environment | wic writes it into the image; on the board, the boot-container flow (a board step) | M, B, U, M1, P (W3) |
| The U-Boot environment (16 KiB) | 7 MiB (`0x700000`, byte 7340032) to byte 7356416 | U-Boot at run time, in the user area (hardware partition 0) of the device the boot ROM booted from; **unconfirmed:** how the ROM's device instance maps to U-Boot's MMC index | U, U1 |
| p1 `/boot` (vfat, label and GPT name `boot`, 256 MiB fixed, aligned to 8192 KiB) | 8 MiB (byte 8388608) to 264 MiB (byte 276824064) | wic | W line 52, P (W3, W6, W8) |
| p2 `/` (ext4, label and GPT name `root`, 1024 MiB fixed, aligned to 8192 KiB, 4096-byte blocks) | 264 MiB (byte 276824064) to 1288 MiB (byte 1350565888) | wic | W line 53, P (W3, W6) |
| p3 `xkms-state` (ext4, label and GPT name `xkms-state`, 256 MiB fixed, aligned to 8192 KiB; xkmsd's state on `/var/lib/xkms`) | 1288 MiB (byte 1350565888) to 1544 MiB (byte 1619001344) | wic; xkmsd at run time; recreated empty when the whole image is written | W line 54, P (W3, W6) |
| p4 `tee-data` (ext4, label and GPT name `tee-data`, 64 MiB fixed, no alignment; the fTPM NV under REE FS storage) | 1544 MiB (byte 1619001344) to 1608 MiB (byte 1686110208) | wic; `tee-supplicant` at run time; recreated empty when the whole image is written | W line 55, P (W5, W6), F (REE FS row) |
| Backup GPT: 128 entries and header (33 sectors), after one free sector | byte 1686110720 to the end of the image, byte 1686127616 | wic | P (W7) |

Rows p1 to p4 are the GPT partitions in wks order. Offsets are bytes from the start of the user area, start
included and end excluded, as P computes them from the wks with `IMX_BOOT_SEEK=32` (M1) and the environment at
`0x700000`, `0x4000` bytes (U1). The wks marks the `tee-data` size as provisional; no source sizes it.

Overlap result (P): no region overlaps another. `flash.bin` starts at 32 KiB, after the primary GPT, and has 7307264
bytes before the environment; `/boot` starts at 8 MiB, after the environment. A larger `imx-boot.tagged` runs into the
environment first; one that ends past 8 MiB also moves `/boot`. The `imx-boot.tagged` of a real build is 3197992 bytes, in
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
partition, so a CRC-valid header with a longer or moved array fails. It also fails on every failure of the plan itself
(an overlap, `flash.bin` off `IMX_BOOT_SEEK`): an image whose GPT matches a plan with an overlap fails. Without
`--uboot-size`, `flash.bin` is taken to fill the space up to the environment, and a `NOTE` line says so. A zero or
negative `--uboot-size` or `--env-size`, or a negative `--env-offset`, is a usage error (exit 2). On the `.wic` of two real
builds, with `--uboot-size 3197992`, it PASSes and reports the four GPT entries `boot`, `root`, `xkms-state` and
`tee-data` ([real-build-checks.md](real-build-checks.md#checks-on-each-build)).

## What is still missing

- The update and rollback path, and how the image is written to the eMMC ([architecture.md](architecture.md#missing)).
  A removable microSD is written by `make platform-image-write-sd`
  ([architecture.md](architecture.md#boot-devices)).
- The boot ROM's fallback behaviour on a board, and the RPMB block layout of the fTPM's NV.
- The SW4 boot switch setting for each boot medium is not restated here: see UM12527 Rev. 1.0, §2.3, Table 7.

## Open questions

Question 3 of [the row's plan](../plans/204.md#owner-questions) is answered: this image is not written to the eMMC
user area before slice 16 of that plan is on main, and then only as board step B4, with the owner's approval of the
write. The question below is the owner's to answer. The production
boot medium is the eMMC: `boot0` holds the boot container set, and `boot1` a second copy
([plan 204](../plans/204.md#slices), slice 29).

1. Whether the user-area layout above is accepted.


On a development board, a test image boots from a removable microSD or by serial download to RAM, for observation
only: in such a boot nothing writes the eMMC boot partitions or any fuse. The row's scripts write none of the regions
above to an eMMC. The one tool here that writes an eMMC is [board rescue](../../scripts/board-rescue/README.md): it
restores a stock backup of the user area and both boot partitions, and never writes this image's layout.

## Board steps

`uuu` (serial download of `flash.bin`, writing the eMMC boot partition and the user area) and `mmc partconf` (the
boot-partition setting) are the board steps that write this layout (source D). The layout check runs neither,
programs no RPMB key, touches no fuse and no life-cycle state, and flashes nothing. Nothing else in this row does
either.

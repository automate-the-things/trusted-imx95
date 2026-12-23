# Resources

> **Status: REFERENCE** · Last verified: 2026-12-23
> Scope: CompuLab downloads for another i.MX 95 board. No build in this repository uses them.

These are the CompuLab UCM-iMX95 and SB-UCMIMX95 carrier artifacts, reference material for another i.MX 95 board.
Our device is the NXP FRDM-IMX95-PRO (see [docs/references/](../docs/references/README.md)). There is no recorded permission to redistribute
them, so they are not in this repository. Download them from CompuLab's UCM-iMX95 product page (https://www.compulab.com) and keep
them in your own local documentation project, outside this repository.

| Download | What |
|---|---|
| SB-UCMIMX95 carrier design 1v0 | schematics (PDF and DSN), BOM, gerbers, layout, assembly drawings |
| UCM-iMX95 mechanical drawings | DXF, PDF |
| UCM-iMX95 3D model | STEP |

## Linux image (not in git)

| | |
|---|---|
| File | ucm-imx95_yocto-linux_04-12-2025.zip, 2,010,963,911 bytes |
| sha256 | 069e4f89c79600b6fd0ba52f8577ed927940e6b208f811886a0a7c8f142bc2b3 |
| Location | CompuLab's UCM-iMX95 product page |
| Contents | CompuLab Yocto image 2025-12-03: imx-image-full-ucm-imx95 rootfs (wic.zst, bmap, manifest), kernel Image, dtbs (som, rpmsg, lvds overlay), modules, imx-boot binaries per silicon revision and DRAM variant, version.txt |

The size, the sha256 and the contents describe one download. They were not checked again, because the file is not in
this repository. Download it, then check the sha256 above. git ignores the zip in this directory.

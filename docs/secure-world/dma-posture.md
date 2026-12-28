# DMA posture: the SMMUv3 in front of the PCIe, Ethernet and USB masters

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

`scripts/dma-posture-check.py` answers one question offline: does the SoC's Arm SMMUv3 still sit between
the board's DMA masters and DRAM? It reads what a platform-image build produces, and what a booted image
exposes, and needs no board. Every flag is in [cli.md](cli.md).

## 1. Why it matters

There are two layers of DMA protection on the i.MX 95. The first, the TRDC, keeps a non-secure master out of
the secure window at `0x8A00_0000`. The second, the SMMUv3 at `0x490D_0000`, keeps each PCIe, NETC
Ethernet or USB master inside the pages its own driver mapped for it.

The second layer is what protects the normal world: xkmsd's process memory, its unsealed key material
while in use, the kernel and its page tables. The two 1 GbE ports carry xkmsd's network faces, and the
two M.2 slots and the 10 GbE path accept plug-in hardware. A network controller with a firmware or
descriptor bug, or a hostile PCIe card, issues DMA with addresses it chooses. Behind a translating SMMU
those addresses resolve only to the buffers the driver mapped; behind a passthrough SMMU, or none, they
are physical addresses and reach all of the normal world's DRAM. One such write rewrites xkmsd or the
kernel, and from there every key operation the HSM performs is the attacker's.

A build can lose the second layer without a code change: a kernel argument, kernel configuration or device-tree overlay can
undo the SMMU, which is why the checker exists.

## 2. The checks

Each line the script prints is `PASS|FAIL|INFO <check>: <detail>`, naming the node path, argument or
symbol; the last line is `SUMMARY dma-posture: PASS|FAIL`. Exit 0 on pass, 1 on any FAIL, 2 on a usage
error or an input it cannot read (a missing file, a property whose length is not a whole number of
cells, a dangling `iommus` phandle, a target without `#iommu-cells`, a malformed `iommu-map`, a kernel
config line it cannot parse, or a command line with an unterminated double quote).

### 2.1 Device tree (`--dt-dir` or `--dtb`)

| Check | Rule | What a PASS proves |
|---|---|---|
| `dt-smmu` | FAIL when no node is compatible with `arm,smmu-v3`, or when one is disabled (`status` other than `okay`/`ok` on it or a parent) | the SMMUv3 is probed |
| `dt-master` | each enabled node of the master classes (below) carries an `iommus` or `iommu-map` whose phandle resolves to an enabled `arm,smmu-v3`; FAIL on neither property, a phandle to a disabled SMMU, to a node that is not an SMMUv3 or to no node (`iommu-map`), and on an `iommu-map` entry of length 0 | the master's stream IDs are translated |
| `dt-master` (platform device) | a master that is not under a PCI bus node (an ancestor with `device_type = "pci"`), such as a USB controller, passes only by its own `iommus`; without one it FAILS, also when it or a non-PCI ancestor has an `iommu-map`, since the kernel reads `iommu-map` only for PCI (and fsl-mc) devices | the device's stream ID is translated |
| `dt-master` (PCI host) | a PCIe host controller or NETC bus passes only by an `iommu-map` that meets the row above; `iommus` alone on a host bridge FAILS, since it routes none of the requester IDs of the functions behind it (an `iommus` it also carries must still go to an enabled SMMUv3). The map must also cover, after `iommu-map-mask`, the requester IDs the board puts behind the host: for a PCIe host controller its root port (device 0 function 0 on the first bus of `bus-range`, default 0-0xff) and function 0 of the device on the root port's link (device 0 on the next bus); for any host, each enabled function the tree lists under it (a child with a unit address) outside the master classes. One in no entry FAILS; a listed function without `reg` FAILS; a malformed `bus-range` exits 2. An INFO line names the requester IDs the map covers | the root port, the endpoint's function 0 and every listed function are translated. Which other functions the board enumerates (more functions of a multi-function card, devices behind a switch) is not known offline: one at a requester ID outside the INFO line's list is not translated |
| `dt-master` (PCI function) | an ENETC function under a PCI host is always checked through that host, and its own `iommus` does not count: its requester ID (from `reg`, with the host's `iommu-map-mask`) lies in one of the host's `iommu-map` entries, and that entry goes to an enabled SMMUv3 | the function's own requester ID is translated |
| `dt-master` INFO | a master with `dma-ranges`, or a `memory-region` that is a `restricted-dma-pool`; a disabled master, which is not checked | |

The master classes are one table in the script (`--list-masters` prints it): PCIe host controllers
(`fsl,imx*-pcie`), the NETC bus (a `pci-host-ecam-generic` node with an ENETC function under it), ENETC
functions (`pci1131,e10x`, `pci1131,ef00` and the LS1028A IDs) and USB controllers (`snps,dwc3`,
`fsl,imx*-usb`, `chipidea,usb2`). A node is enabled only when it and every parent are.

`--open-function PATH` (repeatable, with `--dt-dir` or `--dtb`) names one PCI function whose unmapped requester ID is
a known open finding. That one fault prints as `INFO open dt-master` in place of `FAIL` and does not count in the exit
code. Every other fault of the function still FAILs: no `iommu-map` on its host, no `reg`, or a map entry to no node or
to a disabled SMMU. A path that names no node in the tree is a FAIL; a path that is not absolute exits 2.

### 2.2 Kernel command line (`--cmdline FILE`, `--cmdline-string S`)

Without either, the script reads `/chosen/bootargs` from the tree or the blob. The `INFO cmdline-source` line says
which source it used, or that the command line was not checked.
Arguments are split as the kernel splits them (double quotes group, arguments after a bare `--` go to
init and are not checked). Names are matched as the kernel's `parameq` matches them: `-` and `_` are the
same, and case counts, so `IOMMU.STRICT=1` is not `iommu.strict` and sets nothing (it is listed as INFO).

| Argument | Verdict | Why |
|---|---|---|
| `iommu.passthrough=1` (`on`, `y`, any value the kernel reads as true) | FAIL | the default domain becomes passthrough |
| `iommu=pt`, `iommu=off` | FAIL | passthrough or no IOMMU. The pinned kernel reads `iommu=` on x86 (`arch/x86/kernel/pci-dma.c:170`) and powerpc (`arch/powerpc/kernel/prom_init.c:803`), and neither `arch/arm64` nor `drivers/iommu` reads it, so on this SoC the argument sets nothing; the check still refuses a command line that asks for it |
| `iommu.strict=0` (any false value) | FAIL | lazy invalidation: a device keeps reaching unmapped pages until the next flush |
| `arm-smmu-v3.disable_bypass=0`, `arm_smmu_v3.disable_bypass=0` (any false value, either spelling) | FAIL | it asks the driver to let unconfigured stream IDs bypass translation. The SMMUv3 driver of the pinned kernel has no such parameter, so it sets nothing there; the check still refuses it |
| any other argument naming `iommu`, `smmu`, `swiotlb` or `dma` | INFO | |

### 2.3 Kernel configuration (`--kconfig FILE`)

| Symbol | Verdict |
|---|---|
| `CONFIG_IOMMU_SUPPORT` not `y` | FAIL |
| `CONFIG_ARM_SMMU_V3` not `y` (unset or `m`) | FAIL: the driver is not there from boot |
| `CONFIG_IOMMU_DEFAULT_PASSTHROUGH=y` | FAIL |
| `CONFIG_IOMMU_DEFAULT_DMA_STRICT`, `CONFIG_IOMMU_DEFAULT_DMA_LAZY`, `CONFIG_DMA_RESTRICTED_POOL` | INFO |
| `CONFIG_CMDLINE` (the built-in command line), when not empty | its arguments are checked as in 2.2. For `dma-strict` its `iommu.strict=` replaces the checked command line's under `CONFIG_CMDLINE_FORCE=y`. Under `CONFIG_CMDLINE_EXTEND=y` the kernel appends it to the boot loader's line in a 2048-byte buffer, and the check reads the joined line: a `--` in the boot loader's line hands the built-in arguments to init, and a boot loader's line that fills the buffer cuts them off. With no boot loader's line checked, a built-in true value is not counted (fail closed). An `INFO cmdline-extend` line says so when a built-in `iommu.strict=` does not count. Otherwise the kernel uses it only when the boot loader passes no command line, so only a false value counts (fail closed). The pinned kernel's arm64 configuration offers `CONFIG_CMDLINE_FORCE` (`arch/arm64/Kconfig:2431`) and no `CONFIG_CMDLINE_EXTEND` |
| Effective invalidation (`dma-strict`): the last `iommu.strict=` the kernel accepts on the checked command line, or, with none, `CONFIG_IOMMU_DEFAULT_DMA_STRICT=y` (the kernel's `iommu_dma_strict` starts from that symbol) | FAIL when lazy: `CONFIG_IOMMU_DEFAULT_DMA_LAZY=y` (or neither choice set) with no `iommu.strict=1` overriding it, also when no command line was checked |

The input is a full `.config` (as the kernel build writes it). A defconfig leaves out symbols at their
default, so `CONFIG_IOMMU_SUPPORT` reads as unset there.

## 3. Running it

On a build's kernel configuration (the kernel's build directory in the platform-image work tree):

```sh
scripts/dma-posture-check.py --kconfig <kernel-build-dir>/.config
```

On a live tree captured from a booted image: `scripts/secure-world-board-capture.sh` takes the tree, the blob,
`/proc/cmdline` and `/proc/config.gz` read only, and `scripts/secure-world-board-check.sh` runs this checker on them
on the host ([board-check.md](board-check.md#the-capture-read-only)).

`/proc/cmdline` is the command line the kernel used; `/chosen/bootargs` in the captured tree is the same
string as the boot loader passed it.

A flattened `.dtb` (FDT version 17) is read with `--dtb FILE` in place of `--dt-dir`, through the FDT parser of
`scripts/dtb-secure-window-check.py`. A built blob carries `/chosen/bootargs` only when the device tree source sets it;
without it, and without `--cmdline`, the command line is not checked.

```sh
scripts/dma-posture-check.py --dtb <board>.dtb --kconfig <kernel-build-dir>/.config
```

## 4. The real read of linux-imx `6e694eda`

Sources: meta-imx at `META_IMX_COMMIT` of `secure-world/bsp.lock`
(`2eb758f42cfb96042344815b7dd7755b06ba1e3b`), whose
`meta-imx-bsp/recipes-kernel/linux/linux-imx_6.18.bb:22-24` pins linux-imx branch `lf-6.18.y` at
`6e694eda40aabd6671fca82b5416dbd76beeebb9`. A sparse checkout of that linux-imx commit held
`arch/arm64/boot/dts/freescale/imx95*`, its `Makefile` and `arch/arm64/configs/imx_v8_defconfig`. Paths
below are under `arch/arm64/boot/dts/freescale/` unless named.

**The SMMU.** `imx95.dtsi:1839-1848`: `smmu: iommu@490d0000`, `arm,smmu-v3`, `#iommu-cells = <1>`, no
`status`.

**The masters the FRDM-IMX95-PRO board file enables, and their routing.**

| Master | Enabled in `imx95-19x19-frdm-pro.dts` | Routing in `imx95.dtsi` |
|---|---|---|
| `pcie0` (M.2 slot 1) | 1155-1160 | 2802-2850: `iommu-map` rid `0x000` to stream `0x10`, rid `0x100`-`0x106` to `0x11`-`0x17`, mask `0x1ff` (2846-2848) |
| `pcie1` (M.2 slot 2) | 1163-1168 | 2882-2930: `iommu-map` rid `0x000` to `0x18`, rid `0x100`-`0x106` to `0x19`-`0x1F`, mask `0x1ff` (2928-2930) |
| `netc_blk_ctrl` and `netc_bus0` | 612-613 (the parent; `netc_blk_ctrl` is disabled at `imx95.dtsi:3049`) | 3051-3074: `netc_bus0`, `pci-host-ecam-generic`, `iommu-map` of eight single-ID entries, rids `0x0`-`0xc0` to streams `0x20`-`0x27` (3067-3074) |
| `enetc_port0`, `enetc_port1` (the two 1 GbE ports) | 670-683 | 3087-3105, under `netc_bus0`: rids `0x0` and `0x40`, streams `0x20` and `0x23` |
| `netc_timer` | 686-687 | 3115-3119, rid `0xc0`, stream `0x27` |
| `usb2` | 710-714 | 2779-2787: `iommus` stream `0xf` |
| `usb3` glue and `usb3_dwc3` | 789-790, 803-812 | glue 2729-2742 has `dma-ranges` (INFO) and no `iommus`; `usb3_dwc3` 2744-2756 has `iommus` stream `0xe` |

The board file sets no `iommu-map`, `iommus` or SMMU property: the SoC file's routing applies.
`netc_bus1` (3127 on, the EMDIO bus) has no `iommu-map` and carries no ENETC
function, so the checker does not treat it as the NETC bus. Other SoC masters routed by `iommus`
(`edma3` stream `0x0` at 839, `usdhc1`-`usdhc3` streams `0x1`-`0x3` at 1318, 1336 and 1354, `neutron`
stream `0xd` at 3266) are outside the master classes.

**Overlays for the PRO board** (the `-dtbs` lines of `Makefile:1300-1343` and `1420-1422`, and the
`KERNEL_DEVICETREE` list of meta-imx `meta-imx-bsp/conf/machine/imx95-19x19-lpddr5-frdm-pro.conf:13-26`):

- `imx95-19x19-frdm-pro-aqr113c.dtso:54-60` enables `enetc_port2` with a `10gbase-r` PHY: the 10 GbE
  path through the SoC's own NETC. It sets no IOMMU property; `enetc_port2` (`imx95.dtsi:3107-3113`, rid
  `0x80`) is routed by `netc_bus0`'s entry to stream `0x24`. So for this
  overlay the 10 GbE path's DMA is the NETC's.
- `imx95-19x19-frdm-pro-root.dtb` is `imx95-19x19-frdm-pro.dtb` with `imx95-jailhouse-root.dtbo`
  (`Makefile:1310-1311`), and meta-imx builds it for this machine (`.conf:24`).
  `imx95-jailhouse-root.dtso:14-16` sets `&smmu` `status = "disabled"`. A board booted with that device
  tree has no SMMU translation for any master: the checker FAILs `dt-smmu` and every master on it. The
  image does not build it: `platform-image/conf/distro/trusted-imx95.conf` sets `KERNEL_DEVICETREE` to
  `freescale/imx95-19x19-frdm-pro-trusted.dtb`, and its `KERNEL_DEVICETREE:remove` line drops the BSP's ten blobs by
  name, `-root` among them. The assignment alone does not drop them, because the machine file adds them with an
  `:append` ([build.md](../platform-image/build.md#device-tree)). A boot loader that still loads a BSP blob is caught
  by the live checks ([board-check.md](board-check.md)), not by the build.
- No other `imx95*` overlay in the directory sets `smmu`, `iommu-map` or `iommus`, except
  `imx95-19x19-evk-pcie1-ep.dtso`, which only EVK device trees use (`Makefile:1023-1024`).

**The defconfig.** `arch/arm64/configs/imx_v8_defconfig:934-936` sets
`CONFIG_IOMMU_IO_PGTABLE_ARMV7S=y`, `CONFIG_ARM_SMMU=y` and `CONFIG_ARM_SMMU_V3=y`; 1009 sets
`CONFIG_ARM_SMMU_V3_PMU=m`; 1120 sets `CONFIG_SWIOTLB_DYNAMIC=y`. It names none of
`CONFIG_IOMMU_DEFAULT_PASSTHROUGH`, `CONFIG_IOMMU_DEFAULT_DMA_STRICT`, `CONFIG_IOMMU_DEFAULT_DMA_LAZY` or
`CONFIG_DMA_RESTRICTED_POOL`, so the kernel's defaults apply (translated, strict on arm64).

**Kernel arguments from the BSP layers.** The machine file, `conf/machine/include/imx95-evk.inc` of meta-freescale
(at `layer_meta_freescale_commit` of `platform-image/manifest.lock`), which it requires, and in meta-imx
`meta-imx-bsp/recipes-bsp/u-boot/` and `meta-imx-sdk/recipes-bsp/u-boot/` add no
kernel argument (no `APPEND`, `bootargs` or IOMMU setting). The command line then comes from U-Boot's
board environment: in uboot-imx at the commit `boot-container/inputs.lock` pins, `mmcargs` and `netargs` of
`board/nxp/imx95_frdm/imx95_frdm.env:81` and `:105` set `bootargs`, and the file names no IOMMU argument. A saved
environment can differ, so a captured `/proc/cmdline` answers what a board uses.

### 4.1 The first run on a resolved `.config` and built blobs

**Inputs.** `make platform-image-kernel-resolve` resolved the image's kernel fragments on the `kernel_defconfig` of
`platform-image/manifest.lock` at linux-imx `6e694eda40aabd6671fca82b5416dbd76beeebb9` (the commit above) with the
toolchain of `secure-world/bsp.lock`: 89 symbols kept, none dropped. The resolved `.config` has SHA-256
`681d911eb66a53bf58e00971d2cab1a17233e5d6a924fb5fb1018674211da4fa`. The blobs were built from the same tree and the
same resolved `.config`'s build directory, with the kernel's own dtc (DTC 1.7.2-g52f07dcc, built from
`scripts/dtc` of that tree) and the host compiler's preprocessor:

```sh
make platform-image-kernel-resolve
make -C <work>/linux ARCH=arm64 CROSS_COMPILE=aarch64-none-linux-gnu- O=<work>/build freescale/imx95-19x19-frdm-pro.dtb
scripts/dma-posture-check.py --dtb <work>/build/arch/arm64/boot/dts/freescale/imx95-19x19-frdm-pro.dtb --kconfig <work>/build/.config
```

`<work>` is `$XDG_CACHE_HOME/trusted-imx95/kernel-resolve/work` (`~/.cache` when unset). Every `imx95-19x19-frdm-pro*.dtb`
that `Makefile` lists was built the same way (the target name is the blob's name under `freescale/`) and checked with
this script and with `scripts/dtb-secure-window-check.py --dtb` (results in
[linux-reservations.md](linux-reservations.md#real-run-on-the-built-blobs)). Rebuilding the base blob gave
the same hash.

**Kernel configuration, alone and with every blob: PASS.** `CONFIG_IOMMU_SUPPORT=y`, `CONFIG_ARM_SMMU_V3=y`,
`CONFIG_IOMMU_DEFAULT_PASSTHROUGH` not set, `CONFIG_IOMMU_DEFAULT_DMA_STRICT=y`, `CONFIG_IOMMU_DEFAULT_DMA_LAZY` and
`CONFIG_DMA_RESTRICTED_POOL` not set; `dma-strict` holds on the config default. This confirms the defconfig read of
this section. No blob sets `/chosen/bootargs`, so the command line is still not checked; U-Boot's environment
supplies it.

**Device tree, `imx95-19x19-frdm-pro.dtb`** (SHA-256 `38206590c64ec3ed3ddde090c344afc0987c353ef12ddb348011423e95282982`):
the SMMU, both PCIe hosts, the NETC bus, `ethernet@0,0` and `ethernet@8,0` (the two 1 GbE ports) and both USB
controllers PASS, as read from the sources above. One FAIL, `dt-master` on the NETC bus: requester ID `0x8` of
`rcec@1,0` is in no `iommu-map` entry. The node is a root complex event collector (`reg = <0x800 ...>`, no
`compatible`, one interrupt) that the SoC file lists under `netc_bus0`; the map's eight entries cover device 0, 2, 4, 8,
16, 18, 20 and 24, function 0, and not device 1. The checker's rule fails any enabled listed function outside the
master classes whose requester ID the map misses. Whether an event collector issues any DMA is not read, so this is an
open finding for the SoC's device tree, not a confirmed gap.

| Blob | SHA-256 | `dma-posture-check.py` |
|---|---|---|
| `imx95-19x19-frdm-pro` | `38206590c64ec3ed3ddde090c344afc0987c353ef12ddb348011423e95282982` | FAIL: the event collector only |
| `-adv7535` | `dd9384d49c48e5f140bb81899da163a73fa67c1f892e482f5bf1d70bc3edb877` | same one FAIL |
| `-aqr113c` | `e860a67739fa141783ed116bf23f3f3d98fd0689ce10f574e5a997f93b39dc24` | same one FAIL; `enetc_port2` is routed by the NETC bus's map, no IOMMU property of its own |
| `-aud-hat` | `386428e83444fb06f45dafad8b25f874d4b8f86aae799c85545537721cc73d05` | same one FAIL |
| `-dual-os08a20-isp` | `b6a03946408ed26d91dff5c6e0d2b7baa17472937edfdd70ae8f57294f52f60b` | same one FAIL |
| `-expio` | `65157651c20ed348860dd8c56a8fa2cb3356fe888892ace8178b66b4cce9fbda` | same one FAIL |
| `-inmate` | `df17f914cbdb5a368f372a9fa42b7a763ec830873e41c140b45d67ebee8ff38f` | FAIL `dt-smmu`: no SMMU node (a Jailhouse guest cell's tree) |
| `-lt9611uxc` | `c15eac1748d1beae7d5049e223254307d2e6f3bfb3a6eb85dfb9ece5bc717473` | same one FAIL |
| `-neutron` | `edaf69c7ab1701543d7a0832eae8e206e1f2ea3faea3d92a63ed5c625bf742c8` | same one FAIL |
| `-os08a20-combo-isp` | `d12211dbc1c9dc93c6fc58661b10aee70cbb30a4e5b5f816f907d449a898c3a5` | same one FAIL |
| `-os08a20-isp` | `c8b38a6b1be8849b400b0e1eba7e1086b3dc7fd2ef435b73cc8d467ed90aa642` | same one FAIL |
| `-ox03c10-dual` | `5316f03379f3b5c70fd2ad1e9235fa6e989386d94061824e98b2c16976e9f126` | same one FAIL |
| `-ox03c10-isp` | `f1e973794756867ec7add2f1c93d1c9f47f9f2e29439176b7a8bdbf860e3fef6` | same one FAIL |
| `-root` | `a1df1eebebc3c65d4e1f4415405bcc7f23da54f6ccbe7afed6c397e52dbacf00` | FAIL `dt-smmu` (disabled) and every master behind it: 18 FAIL lines |
| `-waveshare-7inch-c-panel` | `94cd1741e8958f80ae2f683b9884a6112524ae848f0c530db7694de35af62a8c` | same one FAIL |

The `-root` result confirms the overlay read above: `imx95-jailhouse-root.dtso` disables the SMMU in the built
blob. Which blob a board boots is read from a capture (section 5).

### 4.2 Image gate verdict on the recorded inputs

`scripts/platform-image-dt-check.sh` (`make platform-image-dt-check DEPLOY=<dir> [KCONFIG=<file>]`) is the image
gate. On every `*.dtb` at the top of a deploy directory it runs `scripts/dtb-secure-window-check.py --dtb <blob>
--require-coverage` and `scripts/dma-posture-check.py --dtb <blob>` with the named open findings below, and with `--kconfig` it runs
`scripts/dma-posture-check.py --kconfig <file>`. It prints each checker's lines indented under an `INFO file:` line
naming the file and the checker, one `PASS gate:`/`FAIL gate:` line per run, and ends in one
`SUMMARY platform-image-dt:` line. A checker's FAIL is the gate's FAIL (exit 1),
a checker's exit 2 (a blob or configuration it cannot read) or any exit other than 0, 1 or 2 is the gate's exit 2,
and a directory with no `*.dtb` is a FAIL. Every checker runs on every file even after a failure.

**Named open findings.** `platform-image/dt-open-findings.txt` lists one finding per line: an absolute node path,
whitespace, then the reason. The variable `PLATFORM_IMAGE_DT_OPEN_FINDINGS` names another file. The gate prints each as
`INFO open-finding` and passes its path as `--open-function` to every `dma-posture-check.py --dtb` run (section 2.1), so
that one fault no longer fails the gate. A line without a reason, a malformed path or an unreadable list exits 2.

`scripts/platform-image-kernel-config.sh` runs the kernel-configuration half (`--kconfig-only`) after its own
symbol check. `scripts/platform-image-build.sh` runs the whole gate on its deploy directory (below).

The verdict below is computed from the lines recorded in 4.1 and in
[linux-reservations.md](linux-reservations.md#real-run-on-the-built-blobs), without the named open findings:

| Input | Gate verdict |
|---|---|
| `imx95-19x19-frdm-pro.dtb` and the 12 other blobs except `-root` and `-inmate` | FAIL: `pool` and `coverage` (secure window), `dt-master` on `rcec@1,0` |
| `-root` | FAIL: `pool` and `coverage`, `dt-smmu` (disabled) and every master behind it |
| `-inmate` | FAIL: `coverage` (no `/memory` range), `dt-smmu` (no SMMU node) |
| the resolved `.config` | PASS |

Every blob fails, so the gate on these inputs ends in `SUMMARY platform-image-dt: FAIL` with exit 1; no recorded
input is one a checker cannot load. By default the image builds and deploys one other blob,
`platform-image/recipes-kernel/linux/files/imx95-19x19-frdm-pro-trusted.dts`, which has the window reservation and the
CMA `alloc-ranges` above the window. Its one `dt-master` finding, `rcec@1,0` in no `iommu-map` entry, is the one entry of
`platform-image/dt-open-findings.txt`. It stays a named open finding until a capture shows whether the collector issues
DMA; no stream ID is guessed. `scripts/platform-image-build.sh` runs the gate on its deploy directory after bitbake and
before it publishes anything; on a FAIL it publishes nothing.

#### The gate on a real deploy directory

A Yocto build of `trusted-imx95-image` and `trusted-imx95-image-debug` (NXP manifest commit
`0c44ab18abe471b4326037b61893f4e69b6fc182`, tag `lf-6.18.37-2.1.0`, of `platform-image/manifest.lock`) from a clean
checkout published its output: `build-info.txt` records that manifest commit and `platform_image_dirty=no`, and
`sha256sum -c SHA256SUMS` passes on every published file. The distro keeps the BSP's blobs out of `KERNEL_DEVICETREE`
([build.md](../platform-image/build.md)), so the deploy directory holds one device tree,
`imx95-19x19-frdm-pro-trusted.dtb`, under its own name and its two
link names (the kernel-version one and the machine-suffixed one); each name gives the same lines.
`make platform-image-dt-check DEPLOY=<deploy directory> KCONFIG=<the kernel's built .config>` ran on it:

| Input | `dtb-secure-window` | `dma-posture` |
|---|---|---|
| `imx95-19x19-frdm-pro-trusted.dtb` | PASS: `PASS pool` on `/reserved-memory/linux,cma` `0x8E000000-0xFEFFFFFF` ("outside the window"), `PASS reservation` on `/reserved-memory/sm-secure@8a000000` `0x8A000000-0x8DFFFFFF` (static, no-map), `PASS coverage` on `0x8A000000-0x8DFFFFFF` ("every mapped byte of the window is under a no-map node") | PASS: `PASS dt-smmu` on `/soc/bus@49000000/iommu@490d0000`, every other `dt-master` PASS, with the one `INFO open` line below |
| the kernel's built `.config` | not run | PASS: `PASS kconfig` on `CONFIG_IOMMU_SUPPORT=y`, `CONFIG_ARM_SMMU_V3=y` and `CONFIG_IOMMU_DEFAULT_PASSTHROUGH is not set`, and `PASS dma-strict` (`CONFIG_IOMMU_DEFAULT_DMA_STRICT=y`, `CONFIG_IOMMU_DEFAULT_DMA_LAZY is not set`) |

The blob prints the open finding as the gate names it:

```text
INFO open dt-master: /soc/system-controller@4cde0000/pcie@4ca00000 (NETC bus): requester ID 0x8 of /soc/system-controller@4cde0000/pcie@4ca00000/rcec@1,0 is in no iommu-map entry: its DMA is not translated
```

The gate ends, with exit 0:

```text
SUMMARY platform-image-dt: PASS (3 dtb, 7 checker runs, 0 failed, 0 unreadable)
```

The build's own gate run, on the same directory without the kernel configuration, ended
`SUMMARY platform-image-dt: PASS (3 dtb, 6 checker runs, 0 failed, 0 unreadable)` before the build published.

## 5. Not covered here

- The board step itself. `scripts/secure-world-board-capture.sh` captures it
  ([board-check.md](board-check.md#the-capture-read-only)). A capture answers two things a build cannot: which blob the
  board boots (`/sys/firmware/fdt`), and the command line the boot loader passes (`/proc/cmdline`, checked against the
  blob's `/chosen/bootargs`). On the board's stock image
  ([board-check.md](board-check.md#observed-on-the-stock-image)): the booted blob is the
  `NXP FRDM-IMX95-PRO` tree (compatible `fsl,frdm-imx95-pro`, U-Boot `2026.04-lf_v2026.04`, Linux `6.18.20-2.0.0`),
  and its command line is `console=ttyLP0,115200 earlycon root=/dev/mmcblk0p2 rootwait rw`, equal to the blob's
  `/chosen/bootargs`; `cmdline` PASSes on both. `dt-master` FAILs on `rcec@1,0` in the live tree and in the blob, as
  in 4.2. Both root complex event collectors (class 0x080700, the `rcec@1,0` functions at PCI 0002:00:01.0 and
  0003:01:01.0) are bound to the generic `pcieport` driver; no endpoint driver binds them. The capture shows the
  binding, not whether a collector issues DMA, so the `rcec@1,0` finding stays open. This repository's
  build has not run on the board.
- Layer 1 (the TRDC) and the System Manager's grants, which `scripts/sm-grants-check.sh` covers.

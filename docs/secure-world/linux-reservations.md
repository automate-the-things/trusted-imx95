# Linux reservations over the A55 secure window

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-23
> Conflicts with this document are defects. Fix them here first.

`scripts/dtb-secure-window-check.py` is an offline check that a device tree keeps Linux off the A55 secure
window. That window is `SM_SECURE_BASE`..`SM_SECURE_END` of [`secure-world/bsp.lock`](../../secure-world/bsp.lock)
(`0x8A000000`-`0x8DFFFFFF`, inclusive). It holds BL31 and OP-TEE, and the System Manager closes it to the non-secure
A55. The check reads a flattened device tree (FDT version 17) or a directory capture of a live tree. It uses only the
Python standard library, and it changes nothing. Every flag is in [cli.md](cli.md).

## Why the Linux side has to agree

Three places describe the same window:

- `bsp.lock` pins it, together with the BL31 and BL32 ranges inside it. The build script refuses a lock whose BL31 or
  BL32 range falls outside it, whose two ranges overlap, or whose window differs from the `DDR EXEC` grant in
  [`system-manager/ap-s-grants.txt`](../../system-manager/ap-s-grants.txt).
- [`system-manager/patches/0003-no-ddr-grant-over-secure-window.patch`](../../system-manager/patches/0003-no-ddr-grant-over-secure-window.patch)
  splits the DDR grants of the `ELE` and `V2X` domains around that range. Every System Manager build then checks that
  no DDR grant other than the secure A55 agent's overlaps it, the non-secure A55's included
  ([build.md](build.md#the-pins)).
- The Linux device tree decides which memory Linux maps and hands out.

If the device tree leaves the window mapped, or puts a pool or a device buffer there, Linux will sooner or later
touch the window. The System Manager rules then turn the access into a bus fault. The result is a crash rather than a
leak, but the system still stops working. So the device tree needs to say what the other two say: the window is
reserved, `no-map`, and nothing in Linux allocates there.

## What each check proves

Each output line has the form `PASS|FAIL|WARN|INFO <check>: <node path> <range> <detail>`. Ranges are inclusive and
printed as `0x%08X-0x%08X`. The last line is `SUMMARY dtb-secure-window: PASS` or `FAIL`. The exit code is 0 on PASS,
1 on any FAIL, and 2 on a usage error or malformed input. A root without `#address-cells` or `#size-cells` is
malformed input: Linux and the devicetree specification default them differently.

| Check | Rule |
| --- | --- |
| `window` | INFO: the window and where it came from: the lock's `SM_SECURE_BASE`-`SM_SECURE_END`, or `--window`. |
| `memory` | INFO: every `/memory` range, read from `linux,usable-memory` in place of `reg` when a node has it, as Linux does. No `/memory` range at all: WARN with `--stage built`, because the boot loader fills it in; FAIL with `--stage live`. |
| `usable` | INFO: `linux,usable-memory-range` in `/chosen`, if present. As in Linux, the first range caps memory (a zero size caps nothing), the second is added to memory even outside `/memory`, and later ranges are ignored. |
| `reserved-memory` | FAIL: Linux rejects the `/reserved-memory` node (the first root child named `reserved-memory` or `reserved-memory@<unit>`) because it lacks `ranges`, lacks `#address-cells` or `#size-cells`, or has cells unlike the root's. Every child is then listed as INFO `ignored` and covers nothing. |
| `disabled` | INFO: a reservation whose `status` is not `okay` or `ok` (an empty status included); Linux ignores it. |
| `memreserve` | INFO: every `/memreserve/` entry. |
| `pool` | FAIL: a CMA or `reusable` pool overlaps the window. A dynamic pool without `alloc-ranges` counts as overlapping when memory Linux maps overlaps the window, or when the tree has no `/memory` range. PASS otherwise. |
| `reservation` | FAIL: a reservation without `no-map` that lies in the window, or a dynamic one that may be placed there. WARN: a dynamic `no-map` reservation that may be placed there; it covers nothing. PASS: a static `no-map` reservation in the window. |
| `device` | FAIL: a device's `memory-region` points into the window, naming the device, unless the device is OP-TEE (INFO). A target outside `/reserved-memory` is read by its own `reg`, without translation. WARN: the target has no `reg`, or lies under a `/reserved-memory` node Linux rejects. PASS: the target is outside the window. |
| `allocation` | INFO: the part of the window a `/memreserve/` entry holds. Linux keeps it from its allocator but still maps it, so it covers nothing. |
| `coverage` | Covered means a static `no-map` reservation that is not a pool. A `/memreserve/` entry does not cover. Gap means part of the window that Linux maps but nothing covers. With `--stage built`, a gap is a WARN, because the reservation is expected to be added at boot; with `--require-coverage` it is a FAIL. With `--stage live`, a gap is a FAIL. A tree with no `/memory` range is a WARN with `--stage built`, or a FAIL with `--require-coverage`; with `--stage live` it is a FAIL. |
| `v2x` | INFO: what lies over `0x8B000000`-`0x8BFFFFFF`, the part of the window the `V2X` domain could write before System Manager patch 0003. |
| `bl31`, `bl32` | INFO: whether the lock's BL31 and BL32 ranges are covered. |
| `optee` | INFO: whether `/firmware/optee` is present. |
| `outside` | INFO: every reservation outside the window. |

Two notes on what counts:

- The `pool` FAIL is conservative. The kernel places a dynamic pool outside memblock-reserved memory, so a `no-map`
  reservation added at boot would keep CMA out of the window. The check still fails, because the built tree does not
  show that the reservation exists.
- A `/memreserve/` entry does not count as covered. Linux only marks it reserved in memblock and keeps it in the
  linear map, so a stray or speculative access from Linux can still reach the window. Only a `no-map` node, or a
  `/memory` layout that leaves the window out, keeps the window out of Linux's mapping.

The parser functions (`parse_fdt`, `load_dt_dir`, `Node`, `reg_ranges`, `phandle_map`) are importable, so other
offline checks can reuse them.

## Built vs live

`--stage built` (the default) checks the tree the build produces. Firmware can add the window reservation later
(OP-TEE can add a `reserved-memory` node to the tree it is handed, `core/arch/arm/kernel/boot.c:812` in the pinned tree,
and the pinned TF-A passes the next stages an address for an FDT overlay, `plat/imx/imx9/common/imx9_bl31_setup.c:82-84`), so an uncovered
window is only a WARN at this stage. Pools, mapped static reservations and device regions in the window are already a
FAIL, because firmware will not remove them.

`--stage live` checks the tree the running kernel actually got. By then every fixup has happened, so an uncovered
window is a FAIL. The running kernel's tree also has its memory ranges, so a capture with no `/memory` range is
incomplete: it does not show what Linux maps, and both `memory` and `coverage` are a FAIL. An empty `--dt-dir` has no
root `#address-cells` either, so it is malformed input (exit 2).

## Running it

On a built blob (`--lock` defaults to `secure-world/bsp.lock`):

```sh
scripts/dtb-secure-window-check.py --dtb path/to/imx95-board.dtb --lock secure-world/bsp.lock
```

On a live tree: `scripts/secure-world-board-capture.sh` captures the tree and `/sys/firmware/fdt` on the board,
read only, and `scripts/secure-world-board-check.sh` runs this check with `--stage live` on both on the host
([board-check.md](board-check.md#the-capture-read-only)). By hand, on an unpacked tree:

```sh
scripts/dtb-secure-window-check.py --dt-dir <capture>/devicetree --lock secure-world/bsp.lock --stage live
```

The directory form refuses a symlink, as the directory itself or inside it, with exit 2: give it the capture, not a
path such as `/proc/device-tree`. It has no `/memreserve/` block. To include it, check `/sys/firmware/fdt` (the blob the kernel
booted with) with `--dtb` as well.

`--window BASE-END` replaces the lock's window (the lock is still read for BL31 and BL32), for example `--window 0x8A000000-0x8DFFFFFF`.

`--board-fit BUILD_INFO` replaces the window check. It compares the tree's `/memory` size and console with the
`optee-board:` line of a `build-info.txt`, prints no `SUMMARY` line, and exits 0 on a match, 1 on a difference, 2 on input it cannot read
([board-check.md](board-check.md#the-host-script)).

## Real read of linux-imx `6e694eda`

- Source: meta-imx `2eb758f4`, `meta-imx-bsp/recipes-kernel/linux/linux-imx_6.18.bb:22,24` pins linux-imx branch
  `lf-6.18.y` at `6e694eda40aabd6671fca82b5416dbd76beeebb9`. All the line ranges below are in that commit, under
  `arch/arm64/boot/dts/freescale/`.
- `imx95-19x19-frdm-pro.dts:13` includes `imx95.dtsi`. `:55-58` declares `memory@80000000` with 2 GiB at
  `0x80000000`. `:60-114` is `reserved-memory` with 2/2 cells:
  - `linux,cma` (`:65-71`): `shared-dma-pool`, `reusable`, size `0x3C000000`, `alloc-ranges` `0x80000000`-`0xFEFFFFFF`,
    `linux,cma-default`;
  - `vdev0vring0`/`vdev0vring1`/`vdev1vring0`/`vdev1vring1` at `0x88000000`-`0x8801FFFF`, `no-map` (`:78-96`);
  - `vdevbuffer@88020000`, 1 MiB `shared-dma-pool`, `no-map` (`:103-107`);
  - `rsc-table@88220000`, 4 KiB, `no-map` (`:98-101`);
  - `vpu_boot@a0000000`, 1 MiB, `no-map` (`:73-76`);
  - `ele-reserved@a4120000`, 1 MiB, `no-map` (`:109-113`), used by `&ele_if0` (`:24-26`).
  - The M7 remoteproc's `memory-region` list is at `:304-305`.
- `imx95.dtsi`: the root has 2/2 cells (`:19-20`). `firmware` (`:368`) has no `optee` node. The ISP remoteproc
  (`:2090-2101`, status disabled) points its `memory-region` at `ocram@4af80000` (`:2085-2088`), on-chip RAM, not DDR.

Verdict:

- The secure window is not reserved for Linux. No node covers
  `0x8A000000`-`0x8DFFFFFF`. The default CMA pool may land anywhere in `0x80000000`-`0xFEFFFFFF`, which includes the
  window, so the check FAILs the `pool` rule on this tree and WARNs the `coverage` rule in the built stage.
- `0x8B000000`: nothing in the tree reserves or references it. There is no V2X or ISP buffer there. The ISP
  firmware region is on-chip RAM at `0x4AF80000`.
- The checker's run on the built blobs is in the next section.
- The image's own device tree makes both changes: a `no-map` window node, and the CMA `alloc-ranges` from
  `0x8E000000` ([The image's device tree](#the-images-device-tree)).

## Real run on the built blobs

The blobs are the `imx95-19x19-frdm-pro*.dtb` that linux-imx `6e694eda40aabd6671fca82b5416dbd76beeebb9` builds with
its own dtc (DTC 1.7.2-g52f07dcc) in the build directory of `make platform-image-kernel-resolve`; the commands and
every blob's SHA-256 are in [dma-posture.md](dma-posture.md#41-the-first-run-on-a-resolved-config-and-built-blobs).
The check ran as `scripts/dtb-secure-window-check.py --dtb <blob>`, stage `built`, lock `secure-world/bsp.lock`.

- `imx95-19x19-frdm-pro.dtb` (SHA-256 `38206590c64ec3ed3ddde090c344afc0987c353ef12ddb348011423e95282982`): exit 1,
  `SUMMARY dtb-secure-window: FAIL`. The `pool` rule FAILs on `/reserved-memory/linux,cma`
  (`0x80000000`-`0xFEFFFFFF`, dynamic, mapped: it may be placed in the window); the `coverage` rule WARNs that no
  `no-map` node covers `0x8A000000`-`0x8DFFFFFF`. Every `device` line PASSes: the M7 vring and buffer regions
  (`0x88000000`-`0x8811FFFF`, `0x88220000`), the enclave region (`0xA4120000`) and the ISP's on-chip RAM
  (`0x4AF80000`) lie outside the window. An INFO line notes the CMA pool may also reach the V2X window
  `0x8B000000`-`0x8BFFFFFF`. This is the verdict the source read above predicted.
- The 12 other blobs of the board's overlay list, except `-root` and `-inmate`, give the same two lines and the
  same verdict.
- `-root` gives the same two lines, with the CMA `alloc-ranges` ending at `0xEFFFFFFF`.
- `-inmate` has no `/memory` node and no CMA pool; exit 0, with WARNs for the missing memory and the uncovered window.

## The image's device tree

The image has one device tree of its own,
`platform-image/recipes-kernel/linux/files/imx95-19x19-frdm-pro-trusted.dts`. It is a board source, not an overlay:
it includes the BSP's `imx95-19x19-frdm-pro.dts` and adds two things, nothing else.

- `/reserved-memory/sm-secure@8a000000`, `no-map`, over `0x8A000000`-`0x8DFFFFFF` (64 MiB). These are
  `SM_SECURE_BASE` and `SM_SECURE_END` of `secure-world/bsp.lock`, the System Manager's secure window for the A55
  (BL31 and OP-TEE). With `no-map`, Linux keeps the window out of its linear map, so no Linux access, stray or
  speculative, reaches it, and no allocator hands it out. This closes the `coverage` WARN recorded above.
- The default CMA pool `/reserved-memory/linux,cma` gets `alloc-ranges` `0x8E000000`-`0xFEFFFFFF`, from
  `SM_SECURE_END + 1` to the BSP pool's own upper bound. The pool can no longer be placed in the window. This
  closes the `pool` FAIL recorded above. The pool's size, `0x3C000000`, is unchanged, and it fits: the range holds
  `0x71000000` bytes.

The source writes each of the window's two values once, as a `#define`, and derives the node's size and the pool's
first address from them. `test/platform_image_secure_window_test.sh` reads the window from the lock and fails when
the source differs from it, so a window move fails the test until the tree follows. It also builds a blob with the
reserved-memory layout recorded above plus the two values, and requires this checker to print `PASS pool` and
`PASS coverage` for it (with `--require-coverage`) and to FAIL the same blob without them.

The tree does not change `rcec@1,0` and keeps every bus and slot the BSP tree enables. The image
builds and deploys this one blob ([build.md](../platform-image/build.md#device-tree)). The opt-in case-switch
blob is built on this tree, so it carries both changes
and passes the image gate ([case-switch.md](../hsm-self-defence/case-switch.md#build-check)).

## Image gate verdict on the recorded run

`--require-coverage` makes both built-stage `coverage` WARNs a FAIL: a window that no `no-map` node covers, and a
tree with no `/memory` range to check. It changes nothing for `--stage live`, where both are a
FAIL already. The image gate,
`scripts/platform-image-dt-check.sh` (`make platform-image-dt-check DEPLOY=<dir>`), runs the checker with it on every
`*.dtb` of a deploy directory, beside `scripts/dma-posture-check.py`; its rules are in
[dma-posture.md](dma-posture.md#42-image-gate-verdict-on-the-recorded-inputs).

Computed from the lines recorded above, without the gate's named open findings, the secure-window verdict is:

- `imx95-19x19-frdm-pro.dtb`, the 12 other blobs and `-root`: FAIL, `pool` on `/reserved-memory/linux,cma` and
  `coverage` on `0x8A000000`-`0x8DFFFFFF`.
- `-inmate`: FAIL, `coverage` (no `/memory` range to check); it has no CMA pool, so no `pool` line.

Every blob fails the gate. With the DMA posture lines of
[dma-posture.md](dma-posture.md#41-the-first-run-on-a-resolved-config-and-built-blobs), `-root` and `-inmate` also
fail `dt-smmu`, every other blob fails `dt-master` on `rcec@1,0`, and the kernel configuration passes. The image's
own device tree ([above](#the-images-device-tree)) passes `pool` and `coverage`. Its one `dt-master` finding, `rcec@1,0`,
is a named open finding of the gate and prints as `INFO open`.

The gate's run on a real deploy directory (a Yocto build at NXP manifest commit
`0c44ab18abe471b4326037b61893f4e69b6fc182` that published, `platform_image_dirty=no`; the whole record is in
[dma-posture.md](dma-posture.md#the-gate-on-a-real-deploy-directory)) gave, for the secure window:

- `imx95-19x19-frdm-pro-trusted.dtb`, the one device tree deployed: PASS, `PASS pool` on `/reserved-memory/linux,cma`
  `0x8E000000-0xFEFFFFFF`, `PASS reservation` on `/reserved-memory/sm-secure@8a000000` and `PASS coverage` on
  `0x8A000000-0x8DFFFFFF`. Its `dma-posture` passes too, with `rcec@1,0` printed as the gate's `INFO open dt-master`
  line, not a FAIL.
- The kernel configuration passes, and the gate ends
  `SUMMARY platform-image-dt: PASS (3 dtb, 7 checker runs, 0 failed, 0 unreadable)` (exit 0): it counts the blob's two
  link names in the deploy directory as well.

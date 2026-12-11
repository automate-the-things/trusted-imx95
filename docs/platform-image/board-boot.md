# Booting the platform image on a board

This document holds, for now, the check of a captured boot and the on-target
check of a running image: how the image
reaches a board, the boot medium and the board steps are added by later slices
of row #204 (slices 10 to 12 of [the row's plan](../plans/204.md)).

## The console-log check

A production image runs no ssh server, so the one evidence a boot leaves is the
serial console log captured on the host. `make platform-image-bootlog-check
LOG=<log> OUT=<build output>` runs `scripts/platform-image-bootlog-check.py`
on that file, with `--route media` unless `ROUTE=ram` is given. It needs no board and no
network: it reads the log, the build's output directory, the wks of the image
and this document.

It checks the last boot in the log (everything before the last `Linux version`
line is skipped) and prints one `STAGE` line for each stage it recognised, so a
boot that stops early names the last stage it reached:

1. **kernel**: the `Linux version` release equals the kernel release of the
   build in `OUT`. The build's `build-info.txt` records no kernel release yet,
   so the check takes a `kernel_release=` line there when a build writes one,
   and otherwise the kernel package of the image package manifests in `OUT`
   (`*.manifest`, the `kernel-<release>` package). With neither, or with two
   different releases, the check fails.
2. **cmdline**: the `Kernel command line` is printed. On the media route it
   ends in `ro` and its `root=` names the partition the wks labels `root` (by
   partition label, filesystem label, partition UUID or filesystem UUID).
3. **root**: on the media route, the kernel mounts the root read-only, the ext4
   mount just before it is the root partition's filesystem (when the kernel
   prints its UUID) and nothing re-mounts it read-write. The ext4 mount line is
   looked for in the 20 lines before `VFS: Mounted root`; when there is none,
   the check prints `NOTE stage root: no ext4 mount line ...` and skips the
   filesystem UUID and r/w cross-check, with no change to the pass or fail.
   When the log holds more than one boot, a `NOTE <n> kernel starts` line says
   that only the last is checked. On the RAM route the check
   needs positive evidence that the final root is the initramfs, since an
   initramfs can mount a disk and switch to it without the kernel's
   `VFS: Mounted root` line: the kernel loads an initramfs (`Unpacking
   initramfs`, `Trying to unpack rootfs image as initramfs` or `Freeing initrd
   memory`) and runs `/init` from it; no block filesystem is mounted anywhere
   in the boot (an ext2/3/4, XFS, F2FS, Btrfs or EROFS mount line, or
   `VFS: Mounted root`); no root handoff is seen after `/init` (`Switching
   root`, `switch_root`, `pivot_root`, `sysroot.mount`, `/sysroot`, the initrd
   root and switch-root targets, or systemd saying it runs in an initrd); and
   systemd starts only once before the multi-user target.
4. **systemd**: systemd starts in system mode.
5. **multi-user**: systemd reaches the multi-user target.
6. **units**: no unit failed, other than those listed below for the route.
   A unit counts as failed on its console status line alone (`Failed to
   start`, `stop`, `reload`, `restart`, `mount`, `unmount`, `remount`,
   `listen on`, `activate swap`, `deactivate swap` or `set up automount`,
   `Dependency failed for`, `Assertion failed for`, `Timed out starting`,
   `stopping` or `waiting for device`) or on its journal line (`Failed with
   result`, `Unit entered failed state`). A status line naming no unit is
   kept as its text and fails, since no list entry can match it.

Carriage returns and ANSI colour codes are removed, and every match is a
search within a line, so console noise and interleaved kernel lines are
tolerated; noise alone never passes, since each stage needs its own line.
Exit 0 is a pass, 1 a fail, 2 a usage error or an unreadable input.

## Boot routes

- **ram**: the kernel and its initramfs are started from RAM and the root
  stays in RAM; nothing is written to a medium. The partitions are not seen.
- **media**: the image boots from a removable medium holding the `.wic`, with
  the root on its partition labelled `root`.

## Tolerated failed units

A unit is listed here only with the reason it may fail on that route. The
check reads the backquoted unit name at the start of each item.

### Tolerated failed units, route ram

None.

### Tolerated failed units, route media

None.

## The RAM boot bundle and board steps B1 and B2

`make platform-image-ram-bundle OUT=<build output> BUNDLE=<dir>` runs
`scripts/platform-image-ram-bundle.py`. It needs no board, no network and no
root. It first checks every file listed in the `SHA256SUMS` of `OUT`; the kernel
`Image`, the device tree `imx95-19x19-frdm-pro-trusted.dtb` and the rootfs archive must
be listed there. Then it writes four files to `BUNDLE`: the kernel `Image`, the
device tree, `initramfs.cpio` and a `SHA256SUMS` of the three.
`initramfs.cpio` is a newc archive converted member by member from the rootfs
archive (`*.rootfs.tar`, `.tar.gz`, `.tar.bz2` or `.tar.xz`; `IMAGE=<image>-<machine>`
picks one when `OUT` holds two images). Nothing is extracted to disk. Modes, owners,
device numbers, symlinks and hard links are kept; times are set to 0 and
inode numbers are given in path order, so the same inputs give the same bytes.
A member that newc cannot hold makes it fail, and so does a file that does not
match `SHA256SUMS`. Then nothing is written. newc has no extended attributes, so
the script prints a `NOTE` for each member that has them: file capabilities are
lost in the bundle. The rootfs has no `/init`, so the kernel command line of
both steps carries `rdinit=/sbin/init`. The boot is checked with `ROUTE=ram`
(above).

Neither step stores anything on the board. The bundle lives in RAM until the
next power cycle.

B1 starts the bundle by kexec from the Linux the board already runs, the way
`scripts/board-rescue/restore.sh` starts its kernel. The bundle is copied to the
board, `kexec -l Image --initrd=initramfs.cpio --dtb=imx95-19x19-frdm-pro-trusted.dtb
--append="console=... rdinit=/sbin/init"` loads it, and `kexec -e` starts it.
This ends the running system and its xkmsd until the next power cycle, so B1 is
not run during a burn-in. The image's own kernel is built without kexec, so B1
runs only from the stock Linux.

B2 starts the board in serial download mode: SW4 is set as the FRDM-IMX95-PRO
board user manual says (UM12527 Rev. 1.0, §2.3, Table 7). Then
`uuu -b spl imx-boot.tagged` starts the boot image from RAM. `imx-boot.tagged`
comes from the deploy directory of the build and is in the build's output list.
The `spl` built-in script of `uuu` loads SPL and U-Boot into RAM and leaves
U-Boot in fastboot. It writes no medium (mfgtools (`uuu`) commit `450ef66`, the
built-in scripts; **unconfirmed**: the script was not read against that commit
for this section). The bundle then goes over fastboot into RAM (`FB: download`
of `Image`, the device tree and `initramfs.cpio` to load addresses), and
`booti` starts it. No `saveenv` is run, and no writing script (`emmc`,
`emmc_all`, `sd`, `sd_all`) is used. B2 waits on owner question 4 of the row's
plan, and it is not run before the `spl` script is confirmed against the source.

## The on-target check

`make platform-image-target-check PI_TARGET_HOST=<ssh destination>` runs
`scripts/platform-image-target-check.sh` over ssh, as root, against a board
that already runs the image. The production image runs no ssh server, so the
check needs an image that does. It boots, builds, flashes and reboots nothing,
it is not in CI and it has no default host. It fails closed: a missing or
unreadable ssh answer is a `FAIL`, never a skip. Exit 0 is a pass, 1 a fail,
2 a usage error; the last line is `SUMMARY platform-image-target-check:
PASS|FAIL`.

Without options it checks:

1. `/` is the partition labelled `root`, mounted read-only.
2. The writable mounts backed by a block device are exactly `/var/lib/xkms`
   (label `xkms-state`) and `/data` (GPT name `tee-data`). A `/boot` mount
   must be the vfat partition labelled `boot`, mounted read-only: the wks
   gives that partition `--fsoptions ro`, which wic writes only as its fstab
   options. A writable `/boot`, or another partition mounted there, is a
   `FAIL` naming `/boot`.
3. `xkmsd.service` is as `SYSTEMD_AUTO_ENABLE` in the xkmsd recipe says: with
   `disable` it is installed, not enabled and not active; with `enable` the
   check runs `scripts/platform-image-xkmsd-target-check.sh` against the same
   host and takes its result.

`ARGS=--bounded-restart` needs the unit disabled. It starts `xkmsd.service`
once and passes when the unit ends in the `failed` state by its start limit
within the unit's `StartLimitIntervalSec`, then resets the failed state.
Before that start it reads, over ssh, the configuration file named by the
`--config` path in the unit's `ExecStart`. It starts nothing, and prints a
`FAIL`, when that file sets key custody (`default_backend`, `backends`, `ca`
or a `keystore` key), when any top-level line is other than a bare `key:`
(unquoted, no space before the colon, no value) naming a key the shipped
`xkmsd.yaml` writes, which refuses a quoted key, a flow mapping, a second
document, an anchor, alias or merge key and a tab-indented line, with the
line number, when it cannot be read, or when the unit's `ExecStart`
or environment could supply another configuration: repeated starts against a
key-store backend may consume one-time-programmable counters.

`ARGS="--persist write"`, then a reboot by the operator, then
`ARGS="--persist verify"` checks that a marker under `/var/lib/xkms` survives
the reboot and one in `/tmp` does not. Each marker has a random name made on
the host and is created exclusively. An existing entry of any kind at that
name, such as a symlink to a device or a FIFO, is refused before the create,
left in place and never written through; the `FAIL` says so. A create that
fails is reported as such. Cleanup removes only the markers the check itself
created. `verify` reads back the `/var/lib/xkms` marker only when it is a
regular file, and removes both markers.

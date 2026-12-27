# Booting the platform image on a board

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

This document describes how the platform image is started on a board without
writing the board's own storage, and how a boot is checked. It covers the two
boot routes, the RAM boot bundle, the microSD writer, the check of a captured
console log and the check of a running image over ssh.

| Command | What it does | Touches a board or a medium |
| --- | --- | --- |
| `make platform-image-ram-bundle` | writes the files for a boot from RAM | no |
| `make platform-image-write-sd` | writes the image to a removable card on the host | the card |
| `make platform-image-bootlog-check` | checks a captured console log | no |
| `make platform-image-target-check` | checks a running image over ssh | the board |

None of these commands writes the eMMC, the FlexSPI NOR, a fuse or RPMB, or
changes the life cycle. Writing this image to the eMMC or the FlexSPI NOR needs
the owner's approval and is not scripted; when and how is an open question of
[plan 204](../plans/204.md#owner-questions).

## The console-log check

A production image runs no ssh server, so the one evidence a boot leaves is the
serial console log captured on the host. `make platform-image-bootlog-check
LOG=<log> OUT=<build output> [ROUTE=media|ram]` runs
`scripts/platform-image-bootlog-check.py` on that file; `ROUTE` defaults to
`media`. It needs no board and no network: it reads the log, the build's output
directory, the wks of the image and this document.

It checks the last boot in the log (everything before the last `Linux version`
line is skipped) and prints one `STAGE` line for each stage it recognised, so a
boot that stops early names the last stage it reached. When the log holds more
than one boot, a `NOTE <n> kernel starts` line says that only the last is
checked. The stages are:

1. **kernel**: the `Linux version` release equals the kernel release of the
   build in `OUT`. The check takes it from a `kernel_release=` line of
   `build-info.txt` when there is one (the build script writes none), and
   otherwise from the kernel package of the image package manifests in `OUT`
   (`*.manifest`, the `kernel-<release>` package). With neither, or with two
   different releases, the check fails.
2. **cmdline**: the `Kernel command line` is printed. On the media route the
   last of its `ro` and `rw` words is `ro`, and its `root=` names the partition
   the wks labels `root` (by partition label, filesystem label, partition UUID or
   filesystem UUID).
3. **root**: on the media route, the kernel mounts the root read-only, the ext4
   mount just before it is the root partition's filesystem (when the kernel
   prints its UUID) and nothing re-mounts it read-write. The ext4 mount line is
   looked for in the 20 lines before `VFS: Mounted root`; when there is none,
   the check prints `NOTE stage root: no ext4 mount line ...` and skips the
   filesystem UUID and r/w cross-check, with no change to the pass or fail.
   On the RAM route the check needs positive evidence that the final root is the initramfs, since an
   initramfs can mount a disk and switch to it without the kernel's
   `VFS: Mounted root` line: the kernel loads an initramfs (`Unpacking
   initramfs`, `Trying to unpack rootfs image as initramfs` or `Freeing initrd
   memory`) and runs `/init` from it (any other init path fails); no block
   filesystem is mounted anywhere in the boot (an ext2/3/4, XFS, F2FS, Btrfs or EROFS mount line, or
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
The last line is `SUMMARY platform-image-bootlog-check: PASS|FAIL (route
<route>)`. The script exits 0 for a pass, 1 for a fail and 2 for a usage error,
an empty log or an unreadable input; `make` exits 2 for any failure.

## Boot routes

- **ram**: the kernel and its initramfs are started from RAM and the root
  stays in RAM; nothing is written to a medium. The partitions are not
  mounted. Board steps [B1 and B2](#the-ram-boot-bundle-and-board-steps-b1-and-b2)
  use this route.
- **media**: the image boots from a removable medium holding the `.wic`, with
  the root on its partition labelled `root`. Board step
  [B3](#the-microsd-card-and-board-step-b3) uses this route.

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
device tree, `initramfs.cpio` and a `SHA256SUMS` of the three. `BUNDLE` must not
be `OUT`.

`initramfs.cpio` is a newc archive converted member by member from the rootfs
archive. The script takes `*.rootfs*.tar` when it is there, then `.tar.gz`,
`.tar.bz2` and `.tar.xz`; an image published as `.tar.zst` alone is refused.
`IMAGE=<image>-<machine>` picks one when `OUT` holds more than one image.
Nothing is extracted to disk. Modes, owners, device numbers, symlinks and hard
links are kept; times are set to 0 and inode numbers are given in path order,
so the same inputs give the same bytes.

The run fails on a file that does not match `SHA256SUMS`, a member that newc
cannot hold, an absolute path or one with `..`, and a name given twice. Then no
bundle file is written. newc has no extended attributes, so the script prints a
`NOTE` for each member that has them: file capabilities are lost in the bundle.
The script exits 0 when the bundle is written, 1 for a failed check and 2 for a
usage error; `make` exits 2 for any failure.

The rootfs has no `/init`, so the kernel command line of both steps carries
`rdinit=/sbin/init`. The console-log check with `ROUTE=ram` accepts only
`/init` as the kernel's first program, so it reports `FAIL stage root` for a
boot started with that command line. This mismatch is open.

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
is one of the files the build publishes in its output directory.
The `spl` built-in script of `uuu` loads SPL and U-Boot into RAM and ends there.
It writes no medium (mfgtools (`uuu`) commit `450ef66`, `uuu/buildincmd.cpp`
lines 356 to 358 and `uuu/spl_boot.lst` lines 4 to 25). U-Boot then enters
fastboot by itself: after a USB boot it runs `bootcmd_mfg`, which starts
fastboot unless it finds a valid image at `initrd_addr` (U-Boot at
`uboot_commit` of `boot-container/inputs.lock`, `common/autoboot.c` lines 483 to
488 and 514 to 516, `include/env/nxp/imx_env.env` lines 29 to 38).
The bundle then goes over fastboot into RAM (`FB: download`
of `Image`, the device tree and `initramfs.cpio` to load addresses), and
`booti` starts it. No `saveenv` is run, and no writing script (`emmc`,
`emmc_all`, `sd`, `sd_all`) is used.

B2 is held back until both of these are done:

- the `spl` script is confirmed against its source (done: the sources are named
  above);
- the boot-container documentation states that starting this unsigned
  `imx-boot` on a board in its open life cycle changes no fuse word (open).

The fuse words are also read before the first boot command and after the last
one, read-only, and the two readings are compared
([ftpm](../ftpm/README.md#board-run)). The reads do not replace the statement.

## The microSD card and board step B3

`make platform-image-write-sd OUT=<build output> PI_SD_DEVICE=<device>
[PI_SD_IMAGE=<name>.wic]` runs `scripts/platform-image-write-sd.sh` on the host.
It writes one published `.wic` to a removable card from offset 0, so everything
the card held is lost. Neither `OUT` nor the device has a default, and the
script never runs `sudo`: the caller needs write access to the device. It needs
`blockdev` and `python3`.

It takes the one uncompressed `trusted-imx95-image*.wic` in `OUT`. The debug
image is taken only when `PI_SD_IMAGE` names it, and more than one candidate is a
usage error. Compressed images are not taken.

The script refuses, and writes nothing, when:

- the image does not match its line in `SHA256SUMS`;
- the target is not a block device, or is a partition;
- the target is an eMMC, one of its boot partitions or its RPMB node;
- the kernel does not report the target as removable, unless it is an SD card;
- the target is read-only, mounted, used as swap or held by another device;
- the target is smaller than the image.

After the write it flushes the card, reads the image back with direct I/O and
compares it with `SHA256SUMS`. The last line is
`SUMMARY platform-image-write-sd: PASS|FAIL`. The script exits 0 for a pass, 1 for a
refusal or a failed write and 2 for a usage error; `make` exits 2 for any failure.

B3 puts the card in the board's microSD slot, sets SW4 to boot from microSD
(UM12527 Rev. 1.0, §2.3, Table 7) and powers the board on. The captured log is
checked with `ROUTE=media`, and an image that runs an ssh server also with the
[on-target check](#the-on-target-check). B3 writes neither the eMMC nor the
FlexSPI NOR. It starts the same unsigned `imx-boot` as B2, so it is held back
until the boot-container documentation states that no fuse word changes (open),
and the fuse words are read before and after it in the same way.

## The on-target check

`make platform-image-target-check PI_TARGET_HOST=<ssh destination>` runs
`scripts/platform-image-target-check.sh` over ssh, as root, against a board
that already runs the image. The production image runs no ssh server, so the
check needs the debug image. It boots, builds, flashes and reboots nothing,
it is not in CI and it has no default host. It fails closed: a missing or
unreadable ssh answer is a `FAIL`, never a skip. The script exits 0 for a
pass, 1 for a fail and 2 for a usage error; `make` exits 2 for any failure. The last
line is `SUMMARY platform-image-target-check: PASS|FAIL`.

| Variable | Meaning |
| --- | --- |
| `PI_TARGET_HOST` | the ssh destination; required |
| `PI_TARGET_SSH_OPTS` | extra `ssh` options, also passed to the xkmsd check |
| `PI_TARGET_PERSIST_FILE` | the host file that records a `--persist write`; default `trusted-imx95/platform-image-target-check.persist` in the user's cache directory |
| `ARGS` | the options below |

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
   host and takes its result. The recipe sets `disable`, and the debug image
   enables the unit through its development profile
   ([xkmsd.md](xkmsd.md#the-development-profile)), so check 3 fails on the
   debug image. This mismatch is open.

The options run only when checks 1 to 3 pass. One part always runs: with a
recorded write, `--persist verify` reads back and removes its markers.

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
created. `verify` needs the same destination and a changed boot id; without a
reboot it fails and keeps the markers and the record. It reads back the
`/var/lib/xkms` marker only when it is a regular file, and removes both markers.
The host record is removed only when the board confirms that both markers are
gone, and a second `write` is refused while a record is pending.

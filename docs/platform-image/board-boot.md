# Booting the platform image on a board

This document holds, for now, only the check of a captured boot: how the image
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
   that only the last is checked. On the RAM route the
   kernel runs `/init` from the initramfs and mounts no block root.
4. **systemd**: systemd starts in system mode.
5. **multi-user**: systemd reaches the multi-user target.
6. **units**: no unit failed, other than those listed below for the route.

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

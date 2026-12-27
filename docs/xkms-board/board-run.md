# The xkmsd board run

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

The host and board steps of row 382's plan (`docs/plans/382.md`, "Host and
board steps"), in order. Each step gives its command, what it proves, what it
leaves on the board and how to put the board back. Targets, directories,
commits and files are placeholders:

| Placeholder | Meaning |
| --- | --- |
| `<target>` | the board's ssh target (root) |
| `<commit>` | the go-xkms commit under test |
| `<dir>` | the build host's output directory for H1 |
| `<passphrase file>` | the unseal passphrase file, mode 0600, on the host |
| `<stamp>` | a backup name the deploy printed |
| `<stock backup>` | the board's stock eMMC backup directory |
| `<unused port>` | a TCP port that nothing on the board listens on |
| `<work>` | the burn-in suite's work directory on the host |
| `<hours>` | the length of the soak, in whole hours |
| `<rehearsal dir>` | B7's rehearsal backup directory on the host; it must not exist or be empty |

No step burns a fuse, changes the life cycle, writes RPMB or a boot
partition, needs rework or arms tamper detection. A record or a note taken
from a step names none of the placeholders' values: no address, host name,
passphrase or key goes into this repository.

A full restore is not run on the real board as evidence for this row: a full
restore (the eMMC user area and both boot partitions) is not a step of this
run. It returns the board to
stock, which erases xkmsd, its configuration, the key store and the deploy
backups (they are on the same eMMC), and a boot-partition write that is
interrupted leaves a board that starts only from another boot source. The
row's rescue evidence is the host tests, B6 and B7. A full drill runs only
when the key-store state is disposable or the owner has exported it, and then
as its own step that needs the owner's approval.

## H1: reproducible build (build host, no board)

    XKMS_OUT=<dir> scripts/xkms/xkmsd-build.sh --repro <commit>
    python3 scripts/xkmsd-build-check.py --repro <dir>
    python3 scripts/xkmsd-build-check.py <dir>/repro-1/<commit>
    python3 scripts/xkmsd-build-check.py <dir>/repro-2/<commit>

- Proves: two builds of `<commit>` give the same static arm64 binary, and each
  carries the commit and version it names (`docs/xkms-board/build-check.md`).
- Leaves on the board: nothing.
- Put back: nothing to put back; remove `<dir>` when the run is recorded.

## B1: fitness (board, read only)

    scripts/xkms/xkmsd-deploy.sh --dry-run <target> <dir>/repro-1/<commit>
    scripts/xkms/xkmsd-deploy.sh --barrier-status <target>

Then, on the board, check that `kexec` and `/boot/Image` are present. The dry
run contacts nothing and gives no free-space figure. The deploy in B2 measures
the space itself and refuses, with xkmsd still running, when there is too
little.

- Proves: the board is fit for the steps below.
- Leaves on the board: nothing.
- Put back: nothing to put back.

## B2: deploy

    scripts/xkms/xkmsd-deploy.sh --unseal-file <passphrase file> \
        <target> <dir>/repro-1/<commit>

- Proves: the deploy takes a backup with its `SHA256SUMS`, installs the H1
  binary and passes its health check; xkmsd is unsealed afterwards.
- Leaves on the board: the new binary and a new backup directory `<stamp>`. A
  successful deploy deletes all but the newest 5 backups (`XKMS_KEEP`).
- Put back: `scripts/xkms/xkmsd-deploy.sh --rollback <stamp> <target>`, then
  unseal with `scripts/xkms/xkmsd-deploy.sh --unseal-only --unseal-file
  <passphrase file> <target>`.

## B3: automatic rollback

A deploy made to fail its health check. The candidate trigger is a port no
listener owns. On the fake board, `test/xkms_board_tools_deploy_probe_test.sh`
shows that such a port fails the deploy, and
`test/xkms_board_tools_deploy_rollback_test.sh` shows the restore after a
failed health check:

    XKMS_PORT=<unused port> scripts/xkms/xkmsd-deploy.sh \
        --unseal-file <passphrase file> <target> <dir>/repro-1/<commit>

The deploy exits 1. The check after the restore uses the same wrong port, so it
also prints `restored, but the old build is unhealthy too`. Both are expected
here.

- Proves: the deploy rolls back by itself: the binary, `/etc/xkms` and
  `/var/lib/xkms` hash equal to the backup's `SHA256SUMS`, and the unit was
  stopped before the restore.
- Leaves on the board: what B2 left, restored; one more backup directory.
- Put back: nothing beyond the automatic rollback; unseal as in B2 if the
  daemon is sealed.

## B4: manual rollback

This erases every key and setting made since `<stamp>` and takes no backup
first.

    scripts/xkms/xkmsd-deploy.sh --rollback <stamp> <target>

then B2 again.

- Proves: the manual rollback to a named backup.
- Leaves on the board: as B2.
- Put back: as B2.

## B5: burn-in suite, destructive

The suite runs the board's own `xkmsctl`, by default
`/usr/local/bin/xkmsctl`. The deploy does not install it. If the board has
none, copy the one H1 built:

    scp <dir>/repro-1/<commit>/xkmsctl <target>:/usr/local/bin/xkmsctl
    ssh <target> chmod 755 /usr/local/bin/xkmsctl

If it is in another place on the board, set `XKMS_BOARD_CTL` to its path. Then,
as in `docs/xkms-board/burn-in.md`:

    XKMS_BOARD=<target> XKMS_WORK=<work> scripts/xkms/burnin/suite.sh \
        --ctl scripts/xkms/burnin/board-ctl.sh --server /run/xkms/xkms.sock \
        --unseal-file <passphrase file> --soak-hours <hours> --destructive <target>

The board's `xkmsctl` reaches xkmsd over its unix socket, not https: xkmsd's
listeners are bound to the board's network address only and the name in its
TLS certificate resolves to loopback on the board (burn-in.md, Board client).

Then check the record on the host:

    make xkms-board-record-check XB_SOAK_HOURS=<hours> \
        XB_RECORD=<work>/suite-record.txt XB_MANIFEST=<dir>/repro-1/<commit>/manifest.txt

`manifest.txt` is the build manifest `xkmsd-build.sh` wrote with the binary
(its `go-xkms-commit:` line). `record-check.sh` passes only when the verdict is
PASS, every script of the suite's order passed, `diskfull` and `powerloss`
ran (the destructive run), the soak itself spans at least the soak hours
asked, the record's go-xkms commit equals the manifest's, every line is one of
the fields `suite.sh` writes (any other line fails by its number), and no line
holds an address, a host name or key material. `--soak-hours` is the checker's own option
(default 1, as `suite.sh`'s). The soak's length comes only from the record's
`soak-start:` and `soak-end:` stamps, which `soak.sh` writes around its load
and `suite.sh` copies into the record; they must lie inside the run's `start:`
and `end:`. A record without them is refused: the run's own span covers every
script, not the soak. A failing check names the field and its line number,
never the line's value, so checking a contaminated record does not copy its
contents into a log.

- Proves: every acknowledged write survives a restart, `kill -9`, a sysrq
  reboot, a full disk and concurrent clients; the record is checked.
- Leaves on the board: the `bi-*` test keys and certificates in the daemon; a
  temporary filler file under `/var/lib/xkms` while `diskfull.sh` runs (it removes it); the
  `xkmsctl` you copied, if any; one reboot.
- Put back: the suite unseals xkmsd after each restart and the reboot; unseal
  as in B2 only if that failed. The `bi-*` keys and certificates stay (they are
  test data and name themselves so). A rollback does not remove a copied
  `xkmsctl`; delete it by hand if the board had none.

## B6: rescue boot, verify only (board, RAM only)

On the host, build the rescue initramfs. B6 and B7 upload it from
`build/board-rescue/rescue.cpio.gz` and stop if it is not there:

    scripts/board-rescue/build-initramfs.sh

Then:

    scripts/board-rescue/restore.sh <target> <stock backup> --verify-only

The script stops xkmsd itself. It exits 1 here, because the user area differs
from the stock backup. Judge the step by the line for each device.

- Proves: the board's own kernel boots the rescue system, its network and
  session key work, all three eMMC devices read, and the boot partitions hash
  equal to the stock backup (the user area differs: the board is in use).
- Leaves on the board: no write; one reboot.
- Put back: unseal after the reboot as in B2.

## B7: rescue write path, rehearsal (board, RAM only)

On the host, make the rehearsal directory (`scripts/board-rescue/README.md`,
"Rehearsal"):

    scripts/board-rescue/mk-rehearsal-backup.sh <rehearsal dir>

From Linux on the board, hash `mmcblk0boot0` and `mmcblk0boot1` and read their
`force_ro`; then

    scripts/board-rescue/restore.sh <target> <rehearsal dir> --rehearse

and the same reads again.

- Proves: the restore's steps on the real board, against stand-ins in RAM
  (authenticated chunks, read-back, the `force_ro` sequence, the reboot), and
  the reads before and after are equal. It proves nothing about writes to the
  real eMMC or its `force_ro` files.
- Leaves on the board: RAM only; one reboot.
- Put back: unseal after the reboot as in B2; remove `<rehearsal dir>` when
  the run is recorded.

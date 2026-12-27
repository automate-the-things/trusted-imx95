# Board rescue: restore the stock eMMC image from RAM

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-23
> Conflicts with this document are defects. Fix them here first.

When the U-Boot console is not reachable, the board's running Linux can kexec
its own kernel (`/boot/Image`) with a rescue initramfs. The rescue system runs
from RAM, takes the image over the network and writes the eMMC. Scope: the
`xkms-board` row of [SPEC.md](../../docs/SPEC.md#features), in progress.
Every option and exit code is in
[the command reference](../../docs/xkms-board/cli.md#rescue).

**A restore overwrites the whole eMMC, both boot partitions included.** It
erases everything written since the backup, and an interrupted boot-partition
write can leave a board that does not start from its eMMC. It needs the owner's
approval. `--verify-only` and `--rehearse` write nothing to the eMMC. Every mode
stops xkmsd and reboots the board.

| Step | Command |
| --- | --- |
| Build | `scripts/board-rescue/build-initramfs.sh` gives `build/board-rescue/rescue.cpio.gz` |
| Verify the board against a backup | `scripts/board-rescue/restore.sh <ssh target> <backup dir> --verify-only` |
| Restore, only with the owner's approval | `scripts/board-rescue/restore.sh <ssh target> <backup dir>` |
| Retry from the rescue system, only with the owner's approval | `scripts/board-rescue/restore.sh <ssh target> <backup dir> --no-kexec --ip <addr/prefix>` (needs a rescue system booted from a current initramfs, one that answers `mode`) |
| Rehearse in RAM | `scripts/board-rescue/mk-rehearsal-backup.sh <dir>`, then `scripts/board-rescue/restore.sh <ssh target> <dir> --rehearse` |

The board's target and addresses are always arguments.

## Build

The only binary is the static arm64 busybox of a pinned Debian
`busybox-static` `.deb`, fetched by exact version and checked against the
SHA-256 pinned in the script (the `.deb` is cached under `build/board-rescue/`,
which git ignores). The cpio is written by the script itself (sorted names,
mtime 0, uid and gid 0), then `gzip -n`, so two builds give the same bytes.
The script refuses a busybox that is not a static aarch64 ELF.

## Backup directory

`manifest.txt` has one line per device, `<dev> <file> <raw bytes> <sha256 of
the raw bytes>`, for `mmcblk0`, `mmcblk0boot0` and `mmcblk0boot1`; `<file>` is
the zstd dump, relative to the directory. `--manifest` names another file.
The size of `mmcblk0` in the manifest must equal the board's (not checked in a
rehearsal or with `--no-kexec`). A line `rehearsal-only` marks a rehearsal's
manifest (see Rehearsal).

Before it contacts the board, `restore.sh` decompresses the three dumps and
compares the size and SHA-256 of each with the manifest. It prints `restore:
dump <dev> matches the manifest` for each good one. If any dump does not match
or cannot be decompressed, it names the file and exits 1, and nothing is
written by that run. The check also runs with `--rehearse` and `--no-kexec`.
`--verify-only` skips it, because it reads only the manifest's digests; the
dump files must still exist.

## Rescue protocol

One TCP port (`rescue.port=`, default 7777), one command per connection,
one reply line. The rescue system has no sshd, so the port is reachable from
the network, and every message after the board's nonce (the command, each
chunk of a write's image, the reply) is authenticated with a per-session
key:

1. Before the kexec, over the operator's ssh session, the board generates a
   random 256-bit key and appends it to the uploaded initramfs as one more
   cpio archive holding `/rescue.key` (mode 0400), giving
   `/tmp/rescue-initrd.img`, the initrd the kexec loads. The key comes back
   over the same ssh session; `restore.sh` keeps it in a mode 0600 file
   (`--key-file`, default `<backup dir>/rescue-session.key`, which a
   `--no-kexec` retry reads) and deletes it once the board is back in its own
   system. The key is never printed, logged or put on a command line.
2. On each connection the board sends `nonce <64 hex>`, fresh per connection.
   The client answers `auth <mac> <command line>`, `<mac>` being the SHA-256
   of `<key>:<nonce>:<command line>`. The key never goes over the rescue port, and a
   captured MAC is good for no other connection or command.
3. Without `/rescue.key`, or with a missing or wrong MAC, the board answers
   `ERR no session key` or `ERR auth refused` and runs nothing.
4. A write's image follows in 1 MiB chunks (the last one shorter), chunk `k`
   (from 0) as the line `chunk <k> <mac>` and then its bytes, `<mac>` being
   the SHA-256 of `<key>:<nonce>:c:<k+1>:<k>:<bytes>:<len>:` followed by the
   chunk's `<len>` bytes (`<bytes>` is the write's total, `k+1` the chunk's
   sequence number after the command). The board reads the chunk into RAM
   and checks its MAC before it writes a byte of it at offset `k` MiB. The
   first chunk line that is missing or out of order, chunk cut short or
   wrong MAC aborts the write: nothing of that chunk or after it is written,
   the refusal is logged, and the reply is `ERR write aborted: chunk <k>:
   <why>`. A complete write is still read back and checked against
   `<sha256>`.
5. Every reply is `reply <mac> <reply>`, `<mac>` being the SHA-256 of
   `<key>:<nonce>:b:1:<length of reply>:<reply>`. `restore.sh` takes a reply
   only when its MAC is right for its key and that connection's nonce;
   anything else (no nonce, no MAC, a wrong MAC, a reply replayed from
   another connection) it prints as `UNAUTHENTICATED ...` and never takes for
   `OK` or for a digest. The replies before authentication (`ERR no session
   key`, `ERR auth refused`) carry no MAC, so they count as failures too.

Every length that precedes variable bytes is inside the MAC, and the
direction tag (`c` client, `b` board) and sequence number keep a MAC from
standing for any other message, so the SHA-256 construction the command MAC
used is kept and no other primitive is needed. What an attacker on the path
can still do, without the key, is deny service: drop or cut the connection,
alter a chunk so the board aborts, or replace a reply so `restore.sh` fails.
An aborted write leaves the chunks before the bad one written, so the eMMC
holds a mix of old and backup bytes until a retry (`--no-kexec`, same key)
completes; the attacker cannot make the board write a byte the key holder
did not send, or make `restore.sh` report a write or a digest the board did
not.

A connection must send its `auth` line within 30 s, and an authenticated one is
dropped after `rescue.life` seconds (600 to 86400, default 21600), so one client
cannot hold the only listener. `restore.sh` puts its estimate of the restore (at
least 21600; see Hardware watchdog) in `rescue.life` and prints the value. A
`--no-kexec` retry keeps the value set at the kexec.

The device is one of `mmcblk0`, `mmcblk0boot0`, `mmcblk0boot1`;
anything else is refused.

| Command | Reply |
| --- | --- |
| `hash <dev> <bytes>` | SHA-256 of the first `<bytes>` of the device (read only) |
| `write <dev> <bytes> <sha256>`, then that many bytes in authenticated chunks after the auth line | `OK`, or `MISMATCH <sha256 read back>` after the last chunk and a re-read, or `ERR write aborted: ...` at the first bad chunk |
| `reboot` | `OK`, then sync and `reboot -f` |
| `mode` | `emmc`, or `rehearsal` (see Rehearsal) |

Any command may instead answer `ERR <why>`: a refused device, a byte count that
is bad or larger than the device, wrong arguments, an unknown command, or a hash,
unlock or read-back that failed.

In a rehearsal every `hash` and `write` line ends in the token `rehearsal`
(`hash <dev> <bytes> rehearsal`, `write <dev> <bytes> <sha256> rehearsal`).
The token is part of the command line, so it is inside the command MAC. A
rehearsal system refuses a line without it (`ERR refused: no rehearsal token
on a rehearsal system`) and an eMMC system a line with it (`ERR refused:
rehearsal token on an eMMC system`); either refusal writes nothing.
`restore.sh` asks `mode` before each device's command and stops unless the
authenticated reply is the mode it expects.

The boot partitions are unlocked (`force_ro` 0) for the write and locked again
after. The kernel command line carries `rescue.ip=<addr/prefix>`,
`rescue.gw=`, `rescue.if=`, `rescue.port=` and `rescue.life=`; without
`rescue.ip` the init runs `udhcpc`, and without `rescue.if` it uses `eth0`.
`restore.sh` always sends `rescue.if`: the `--if` value, else the interface of
the board's default route, else `eth0`. When the init cannot read its command line
(see Rehearsal) it still brings the network up with these defaults (`eth0`,
`udhcpc`, port 7777), so a client gets a reply: every command on that
connection is refused (`ERR auth refused` without a valid MAC, `ERR refused:
no usable mode` with one) and nothing is written. The init logs every step to
the console and never reads a file on the eMMC.

The init waits a bounded time for the network: `rescue.netwait=<seconds>`
(30 to 3600, default 600; `restore.sh --net-wait <seconds>` sets it and
refuses any other value before any ssh). A malformed, out-of-range or
missing value means the default, and the init logs which it took. When the
interface has no link or address by then, the init logs it, syncs and runs
`reboot -f`, so a board whose network never comes up returns to its own
system instead of staying in the rescue system with nothing listening.
`restore.sh` says so when the rescue port does not answer. Past the network
wait, the hardware watchdog bounds the rescue system (see Hardware
watchdog).

Between the upload and the session key, `restore.sh` runs a `modules` step
over the same ssh session. The kexec boots the board's own kernel, so the
modules of the running system are the ones that match it. The board walks
the interface's `device` and `phydev` links in sysfs (the one it sends as
`rescue.if`) up to `/sys/devices`, and the same for every supplier of each device
on the way (the supplier end of its `supplier:*` device links: clock, reset,
PHY and power-domain providers such as the NETC block control), and takes
each driver that is a loaded module. An interface without a `phydev` link
(no PHY attached on the running system) is refused.

Then each driver of [`net-drivers.txt`](net-drivers.txt) (one line per
Kconfig symbol and its module name, or `-` for a symbol that is not a network
driver, which this step skips; the symbols are those of the xkmsd node
section of `platform-image/kernel-required.txt`, and
`test/board_rescue_test.sh` fails when the two differ) must be in the
running kernel: `=y` in its config (`/proc/config.gz`, else
`/boot/config-<release>`), or `=m`, and then its module is carried whether
or not anything has bound it. Without a config, `modules.builtin` says what
is built in and `modules.dep` what is a module. A symbol not set or `=n`, an
`=m` module missing from `modules.dep`, a gzip config without `gzip` on the
board, or neither a config nor `modules.builtin` stops the restore before
the kexec, naming the symbol or the file; `restore.sh` prints each driver's
state.

The board adds the modules those modules need (from `modules.dep`,
dependencies first), decompresses any `.ko.xz`, `.ko.zst` or `.ko.gz`, and
appends one cpio archive holding `/lib/modules/rescue/NN-<name>.ko` (mode
0400) and an `order` file. `restore.sh` prints each module's name and
SHA-256. A missing module tree or a compressed module without its
decompressor on the board stops the restore before the kexec; drivers that
are all built in append nothing. The session key's archive stays the last
one. Before bringing the network up the init loads each module in `order`
with `insmod`, logging each result and going on after a failure.

## Hardware watchdog

The network wait bounds only the time before the network is up. So that a
rescue system that hangs later (a stuck handler, a lost client, a wait that
never ends) cannot keep the board from its own system, the init arms the
board's hardware watchdog before it loads modules or waits for the network:
it starts `init --wdog-feed`, which opens `/dev/watchdog` once and writes a
byte other than `V` every quarter of the timeout in
`/sys/class/watchdog/watchdog0/timeout` (never more often than once a second,
and once a second when the timeout cannot be read). It never writes `V` and never closes
the device on purpose, so the watchdog stays armed for as long as the rescue
system runs. The busybox `watchdog` applet is not used: it disarms the
watchdog when it is stopped.

The feeder stops feeding, logs why and runs `reboot -f` as the soft path,
the watchdog's reset being the hard one, when either deadline passes:

| Deadline | Command line | `restore.sh` | Bounds | Default |
| --- | --- | --- | --- | --- |
| Since the rescue system started | `rescue.deadline=<seconds>` | `--deadline <seconds>` | 600 to 86400 | the restore's estimate, at least 28800 (8 h) |
| Since the last activity, until the eMMC is written | `rescue.idle=<seconds>` | `--idle <seconds>` | 300 to 21600 | 1800 |

Activity is each step of the network wait, each authenticated command, each
chunk written, and a hash or a write's read-back once a minute while it runs.
The idle deadline therefore starts once the network is up: a client has
`rescue.idle` seconds to connect, and a long write keeps it fresh.

A reset after the first chunk reaches the eMMC is a trade-off: the board then
has neither its own system (the eMMC, maybe a boot partition, is half
written) nor the rescue listener. So once a chunk is written to the eMMC (not
in a rehearsal, which writes RAM devices) the idle deadline no longer
applies: a client whose network dropped can reconnect with `--no-kexec` and
finish, up to `rescue.deadline`. That deadline still resets a board that
hangs mid-write, into a half-written eMMC: `restore.sh` sizes it to the
restore. Its estimate is the dumps' raw bytes written at 2 MB/s and read back
at 20 MB/s, plus `--net-wait` and 900 s; without `--deadline` the deadline is
the estimate (at least 28800), a `--deadline` below it is refused, and an
estimate above 86400 s is refused. Both are printed. The deadline counts from
the rescue system's start, not from a connection: a `--no-kexec` retry gets
only what is left of the deadline set at the kexec, and says so. The init reads each
value as it does `rescue.netwait` (a malformed, out-of-range or missing value
means the default, logged); `restore.sh` refuses any other value before any
ssh and puts both on the kexec's command line.

`restore.sh` also limits its own wait for the reply to one command, such as a
write or a hash. The limit is the same estimate, at least 7200 s, and it is
printed. `RESTORE_IO_TIMEOUT` (1 to 86400) sets another limit; a value below the
estimate is refused before any ssh.

A watchdog driver name with anything but letters, digits and `_.,:+-` is
refused, so it is never matched as a pattern. Time is read from
`/proc/uptime`.

When `/dev/watchdog` cannot be opened, or the clock cannot be read, the init
logs `NOT ARMED` on the console and the rescue system still runs, bounded only by
the network wait
and the connection deadlines: the check never strands the board itself. To
keep that from happening unseen, `restore.sh` runs a `watchdog` step after
the preflight and refuses the kexec unless the running system has
`/sys/class/watchdog/watchdog0` and its driver is built into the kernel (no
`module` link under the driver, a link to a module entry without
`initstate`, or, when the link does not resolve, the driver listed in
`modules.builtin`). The rescue system loads only network driver modules, so
a watchdog driver that is a module would be missing there. The refusal names
what is missing (no `watchdog0`, no driver, a loadable module) and changes
nothing on the board. The watchdog stays software-enabled: the rescue sets
no lock that would keep it from being stopped.

This repository's System Manager configuration resets the A55 partition when an
A55 watchdog (`WDOG3` or `WDOG4`) expires; see
[the fault table](../../docs/system-manager-config/fault-posture.md). No
record shows that reset on the board, and a board may run another
configuration. The rescue does not change it. The kernel's
`watchdog.open_timeout=` parameter is not set.

## Rehearsal

A rehearsal runs the whole restore (preflight, upload, session key, kexec,
authenticated chunks, read-back, the `force_ro` sequence, the reboot) against
plain files in RAM instead of the eMMC:

1. `mk-rehearsal-backup.sh <dir>` writes three small images of random bytes
   (`mmcblk0` 2 MiB and 4 KiB, the boot partitions 128 KiB each), their zstd
   dumps and a `manifest.txt` with the line `rehearsal-only`. `<dir>` must not
   exist or be empty.
2. `restore.sh <ssh target> <dir> --rehearse` takes only a marked manifest,
   skips the board-size check and adds `rescue.rehearse=<user MiB>,<boot MiB>`
   (the dumps' sizes rounded up to whole MiB) to the kexec's command line.
3. With `rescue.rehearse` on its command line the init creates `mmcblk0`,
   `mmcblk0boot0` and `mmcblk0boot1` as zero-filled files of those sizes under
   `/rehearse/dev` in the initramfs's RAM, and their `force_ro` files (1) under
   `/rehearse/sys/block`, before the listener starts, and points the handler
   at them. It makes no RPMB stand-in, and it opens no path under `/dev` but
   `/dev/zero`. It refuses a malformed value, a user size above 1024 MiB, a
   boot size above 64 MiB, and a total that with 128 MiB to spare exceeds the
   free memory in `/proc/meminfo`. A refused or failed setup does not fall
   back to the eMMC: the system answers every command, `mode` included, with
   `ERR refused: no usable mode`. The flag can only take capability away.
   A command line the init cannot read (missing, not a regular file, or a
   read that fails, even after part of it) is refused the same way, never
   taken for one without `rescue.rehearse`, and each refused command's
   handler exits with status 3.
4. `restore.sh --rehearse` then requires `mode` = `rehearsal` before each
   device's command and sends the token on every `hash` and `write`.
5. At the end `reboot` does what it does in eMMC mode: `OK`, then sync and
   `reboot -f`, and `restore.sh` waits for the board's own sshd. Only the
   tests skip the reboot, with their own switch (`RESCUE_TEST_HOST=1`), which
   the real boot removes before the listener starts.

Three separate stops keep a rehearsal off the eMMC and a real restore off a
rehearsal: the `mode` reply (authenticated, so an on-path host cannot turn one
mode into the other), the token inside the command MAC, and the marked
manifest. Without `--rehearse`, `restore.sh` requires `mode` = `emmc` and
refuses a marked manifest before any ssh. `--rehearse` with `--no-kexec` is
refused: the mode is set at the kexec. An initramfs built before the `mode`
command answers it with `ERR unknown command`, and `--rehearse` stops there,
before any write.

What a rehearsal does not prove: anything about writes to the real eMMC (the
eMMC driver's write path, the medium, the real `force_ro` files of the
kernel) or their duration; a full restore writes far more data than the RAM
devices hold. It does prove the board's kernel boots the rescue system, the
network and the authenticated protocol work end to end, and the board comes
back from the reboot.

## Limits

The initramfs itself has no kernel modules. The `modules` step carries the
network drivers the running system has bound to the rescue interface and
its suppliers, read from its sysfs, and the modules of the drivers that
`net-drivers.txt` lists. A driver that is neither listed nor bound on the
running system (an interface that is down and unbound, or a provider probed
only on demand) is not carried; the list names the board's own MAC, NETC
block control, MDIO and PHY drivers, so the board's ports are covered. The
eMMC driver and the watchdog driver must be built into `/boot/Image`.
`restore.sh` checks the second on the running kernel only (its sysfs and the
`modules.builtin` of `uname -r`, see Hardware watchdog), as the modules step
does: it assumes `/boot/Image` is the running kernel, so after a kernel
update reboot the board before a restore. The watchdog bounds
a hung rescue system only if its reset reaches the A55 cores, which depends
on the System Manager (see Hardware watchdog). The restore replaces the whole eMMC, so anything
written since the backup is lost; fuses, life-cycle and RPMB are not touched.

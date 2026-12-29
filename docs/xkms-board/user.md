# Run xkmsd on the board

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

This guide is for the operator who builds, installs and maintains xkmsd, the
go-xkms key daemon, on an i.MX95 board. Every option, variable and exit code is
in [cli.md](cli.md). How the scripts work is in [README.md](README.md).

Run every command from the root of this repository, on the build host.
Placeholders:

| Placeholder | Meaning |
| --- | --- |
| `<board>` | the board's ssh target, logging in as root |
| `<commit>` | a go-xkms commit, all 40 hex digits |
| `<stamp>` | a backup name, in the form `YYYYMMDDTHHMMSSZ` |
| `<passphrase file>` | a local file that holds the barrier passphrase |

## Which system this guide covers

The deploy script updates an xkmsd that is already installed. It does not do a
first installation. The board must already have:

- the program `/usr/local/bin/xkmsd`;
- a systemd unit named `xkmsd` that runs it;
- a configuration that xkmsd accepts, in `/etc/xkms`;
- the state directory `/var/lib/xkms`, set up by `xkmsd init`.

No script in `scripts/xkms/` creates these.

**The deploy, rollback and upgrade scripts do not work on the platform image.**
That image keeps xkmsd in `/usr/bin` on a read-only root and mounts a partition
at `/var/lib/xkms`. The script looks for `/usr/local/bin/xkmsd` and refuses a
mount point, so it stops before it changes anything. On that image a new xkmsd
comes with a new image; see
[the platform image page](../platform-image/xkmsd.md).

## Prerequisites

Build host:

- bash, git and network access to the go-xkms repository and to the Go module
  proxy and checksum database (`proxy.golang.org`, `sum.golang.org`);
- the Go release named by `GO_VERSION` in `scripts/tool-pins.sh`; the build
  refuses any other;
- ssh key login to the board as root. The scripts never ask for a password.

Board:

- bash, systemctl, curl, openssl, sha256sum and base64;
- one of `ss`, `netstat` or `/proc/net/tcp`;
- `/usr/local/bin/xkmsd`, `/etc/xkms` and `/var/lib/xkms` as plain files and
  directories, not symlinks and not mount points, with no symlink above or
  inside them and no mount point under them;
- free space for the backup, the new program and the copies a rollback makes,
  with 50 MiB left over. The deploy measures this and refuses if there is too
  little.

## First run

**1. Build.** This builds the newest commit of go-xkms's `main` branch. Give a
commit to build that one.

    scripts/xkms/xkmsd-build.sh
    scripts/xkms/xkmsd-build.sh <commit>

The line `xkmsd-build: output <dir>` names the result directory; the last line
is the hash of `xkmsd`. By default the directory is `build/xkms/<commit>`. It
holds `xkmsd`, `xkmsctl` and `manifest.txt`.

**2. Make the passphrase file.** xkmsd starts sealed: it refuses key operations
until it gets the barrier passphrase, the PIN that was given to `xkmsd init`.
Create an empty private file, then put the passphrase on its first line with an
editor.

    install -m 600 /dev/null <passphrase file>

Keep the file outside the repository. The script refuses it unless it is a
regular file, mode 600 and owned by you.

**3. Print the plan.** This contacts nothing. It does not check the board, its
free space or the build directory.

    scripts/xkms/xkmsd-deploy.sh --dry-run --unseal-file <passphrase file> \
        <board> build/xkms/<commit>

**4. Deploy.** xkmsd stops while the script backs it up and installs the new
program.

Ctrl-C is safe: before the installation begins nothing is installed, and after it
the script restores the backup. Let it finish; the exit code is then 130. Unseal
xkmsd again if it was stopped.

    scripts/xkms/xkmsd-deploy.sh --unseal-file <passphrase file> \
        <board> build/xkms/<commit>

The last line is
`xkmsd-deploy: deployed go-xkms <commit>; backup <stamp>`. Write down the stamp;
a rollback needs it.

**5. Check the barrier.** The answer must be `health: barrier unsealed`.

    scripts/xkms/xkmsd-deploy.sh --barrier-status <board>

The web console is at `/ui/` on the REST port, 8443 by default. You log in with
the admin client certificate. A headless build has no console: once unsealed,
`/ui/` answers 404 to the admin client certificate, and the deploy log says
`health: headless build, no console`. If the deploy leaves the barrier sealed and
`/ui/` answers 503, the log says
`health: console not checked, the barrier is sealed (GET /ui/ answered 503)`.
No headless build has been deployed to a board.

## Configuration

xkmsd reads one YAML file, named by `--config` in its unit. This shows which:

    ssh <board> systemctl cat xkmsd

The deploy script installs only the program. It never writes a configuration.
Its rollback does put back the whole of `/etc/xkms`.

### The production file does not start

The platform image installs
`platform-image/recipes-security/xkmsd/files/xkmsd.yaml` as
`/etc/xkms/xkmsd.yaml`. **xkmsd refuses this file on purpose** and exits with an
error:

1. It names no listener port. xkmsd stops with `invalid REST port: 0`.
2. With ports set, it still names no key store. xkmsd stops with
   `default_backend must be specified`.

Production keys belong in the enclave, and the packaged go-xkms release has no
backend for the i.MX95 enclave. The file leaves the key store out so that no
production key is kept in a file that root can read. The unit is installed
disabled for the same reason.

To make xkmsd start, an operator must supply all of these:

| What | Where |
| --- | --- |
| REST and gRPC ports | the file, or `XKMS_SERVER_REST_PORT` and `XKMS_SERVER_GRPC_PORT` in the unit's environment |
| a key store | `default_backend` and an enabled entry under `backends:` |
| a CA identity | a `ca:` section |
| the client CA file | `/var/lib/xkms/storage/ca-bundle.pem`, written by `xkmsd init` |
| a barrier passphrase | given to `xkmsd init`, then at every unseal |

**No key store is approved for production today.** Leave xkmsd stopped on a
production image. The `software` and `pkcs8` backends keep keys in files that
root can read. Use them only for development keys.

The debug image does start xkmsd. It uses
`platform-image/recipes-security/xkmsd/dev/xkmsd-dev.yaml` and makes its own
development keys and PIN at the first start. Never put a production key on it.

### Keys and values

The table shows what the two files set. A key that a file leaves out takes
go-xkms's own default. An environment variable `XKMS_<SECTION>_<KEY>` or an
xkmsd flag overrides the file.

| Key | Production file | Development file |
| --- | --- | --- |
| `server.host` | the IPv4 wildcard: every address | the IPv4 loopback address |
| `protocols.unix` | on | on |
| `protocols.rest`, `protocols.grpc` | on | off |
| `protocols.quic`, `protocols.mcp` | off | off |
| `unix.socket_path` | `/run/xkms/xkms.sock` | the same |
| `logging.level`, `logging.format` | `info`, `json` | the same |
| `tls.enabled` | on | on |
| `tls.client_auth` | `require_and_verify` | `verify` |
| `tls.ca_file` | `/var/lib/xkms/storage/ca-bundle.pem` | the same |
| `tls.server_cn` | not set | the IPv4 loopback address |
| `auth.enabled`, `auth.type` | on, `composite` | the same |
| `barrier.enabled`, `barrier.strategy` | on, `passphrase` | the same |
| `ratelimit.enabled` | on | off |
| `ratelimit.requests_per_min`, `ratelimit.burst` | 60, 100 | not set |
| `ratelimit.cleanup_interval_sec`, `ratelimit.max_idle_sec` | 600, 1800 | not set |
| `metrics.enabled` | off | off |
| `health.enabled`, `health.path` | on, `/health` | the same |
| `datastore.engine`, `datastore.path` | `pebble`, `/var/lib/xkms/storage` | the same |
| `rng.mode`, `rng.fallback_mode` | `software`, `software` | the same |
| `default_backend` | not set, on purpose | `software` |
| `backends` | not set, on purpose | `software` and `pkcs8`, under `/var/lib/xkms/keys/` |
| `ca` | not set, on purpose | a software root CA |

### Change a value

Edit the file on the board, then restart xkmsd. xkmsd has no command that checks
a file; a bad value shows as a failed start. Every restart seals the barrier, so
unseal it afterwards.

    ssh <board> systemctl restart xkmsd
    ssh <board> systemctl is-active xkmsd
    scripts/xkms/xkmsd-deploy.sh --unseal-only --unseal-file <passphrase file> <board>

The scripts expect the REST listener on port 8443. If yours differs, set
`XKMS_PORT` for every deploy, rollback, unseal and status command.

## Common tasks

### Check health

Only a deploy runs the full health check; a rollback leaves out the barrier
probe, and prints the answer of `/ui/` without judging it. Between deploys, use these read-only commands:

    ssh <board> systemctl is-active xkmsd
    ssh <board> /usr/local/bin/xkmsd --version
    scripts/xkms/xkmsd-deploy.sh --barrier-status <board>

The last one exits 0 whether xkmsd is sealed or not. It exits 1 when it gets no
answer. Read its output to tell sealed from unsealed.

### Unseal after a restart or reboot

    scripts/xkms/xkmsd-deploy.sh --unseal-only --unseal-file <passphrase file> <board>

This does not stop xkmsd or change a file. It exits 0 only when xkmsd ends
unsealed.

### Back up

Every deploy takes a backup before it installs. There is no separate backup
command. To take one without changing the version, deploy the build the board
already runs. xkmsd stops for that time.

    scripts/xkms/xkmsd-deploy.sh --unseal-file <passphrase file> \
        <board> build/xkms/<commit>

List the backups:

    ssh <board> ls -1 /var/backups/xkms

Each backup holds the program, all of `/etc/xkms`, all of `/var/lib/xkms` and a
list of hashes.

- **It contains the key store.** Protect it like the keys.
- **It is on the board only.** If the board's storage is lost, so are the
  backups.
- After a successful deploy the script deletes all but the newest 5. Set
  `XKMS_KEEP` to keep more.

### Restore or roll back

A restore and a rollback are the same command. It checks the backup's hashes,
then puts back the program, the configuration and the state together.

**This erases every key, certificate and setting made after the backup, and it
takes no backup first.** To be able to come back, take a backup as above before
you start. Check that the backup you want is still listed, because a deploy can
delete the oldest one.

    scripts/xkms/xkmsd-deploy.sh --rollback <stamp> --dry-run <board>
    scripts/xkms/xkmsd-deploy.sh --rollback <stamp> <board>
    scripts/xkms/xkmsd-deploy.sh --unseal-only --unseal-file <passphrase file> <board>

The rollback leaves xkmsd sealed, so the last command unseals it.

If xkmsd was stopped when the backup was taken, the rollback leaves it stopped.
Its health check then fails and it exits 1, although the files are back.

### Upgrade

Ask whether the board runs the newest go-xkms. This changes nothing.

    scripts/xkms/xkmsd-upgrade.sh <board>

It prints `current` and exits 0, or `behind` and exits 10. To build and deploy
the newest commit, then unseal:

    scripts/xkms/xkmsd-upgrade.sh --apply <board>
    scripts/xkms/xkmsd-deploy.sh --unseal-only --unseal-file <passphrase file> <board>

The upgrade goes through the deploy, so it takes a backup and has the same
automatic restore.

### Test the board

The burn-in scripts prove that xkmsd keeps its data across restarts, crashes and
a full disk. They create test keys on the server. Start with the plan, which
contacts nothing:

    scripts/xkms/burnin/suite.sh --dry-run <board>

The full run uses the board's own `xkmsctl`, by default
`/usr/local/bin/xkmsctl`. The deploy does not install it. If the board has none,
copy the one from the build directory:

    scp build/xkms/<commit>/xkmsctl <board>:/usr/local/bin/xkmsctl
    ssh <board> chmod 755 /usr/local/bin/xkmsctl

[burn-in.md](burn-in.md#board-client) gives the full run.

### Put the whole eMMC back

`scripts/board-rescue/restore.sh` can write a full eMMC backup to the board.
That overwrites both eMMC boot partitions and erases xkmsd, its keys and its
backups. It needs the owner's approval and is not a step of this guide.
[The rescue README](../../scripts/board-rescue/README.md) describes the tool and
its modes that write nothing to the eMMC.

Fuses, SRK hashes, the life cycle and RPMB also need the owner's approval. No
script here writes them.

## Troubleshooting

| What you see | Cause | What to do |
| --- | --- | --- |
| `health: barrier sealed; unseal with --unseal-file or the UI` | the deploy worked; xkmsd starts sealed | run `--unseal-only` |
| Key operations are refused after a reboot | every start seals the barrier | run `--unseal-only` |
| `--unseal-file ... must be mode 600` or `must be owned by the caller` | the passphrase file is not private | fix its mode or owner |
| `preflight failed` | something the deploy needs is missing on the board, or there is too little free space | read the line above it; xkmsd was not touched |
| Preflight refuses a mount point or a symlink | the deploy swaps these paths whole | use plain directories; on the platform image use a new image |
| `staging failed; the board still runs the old binary` | the upload's hash or version is wrong, or the program does not run on the board | build again, then deploy again |
| `backup failed; nothing was installed` | xkmsd did not stop, or the backup could not be written or does not verify | read the line above it; check free space; the script starts xkmsd again, so unseal it |
| `FAILED: ...; restoring backup <stamp>` | the new build could not be installed, did not start, did not pass its health check, or could not be unsealed (a wrong passphrase, for example), or the deploy was interrupted | the old build is back but may be sealed; unseal it, then read `journalctl -u xkmsd` on the board |
| `interrupted by <signal> before backup <stamp>; the old xkmsd was never stopped` | the deploy was interrupted early | nothing changed; deploy again |
| `interrupted by <signal> during backup <stamp>; nothing was installed; starting the old xkmsd` | the deploy was interrupted while it made the backup | the old xkmsd is started again, sealed; unseal it, then deploy again |
| `START FAILED: xkmsd may be stopped; the old binary and data are in place; ...` | the old xkmsd could not be started again | start the unit on the board, then read `journalctl -u xkmsd` |
| `restored, but the old build is unhealthy too` | the check fails for both builds, for example because `XKMS_PORT` is wrong | check the port, then the unit's log |
| `RESTORE FAILED: the backup is in ...` | the automatic restore stopped | do not delete that backup; read the lines above it |
| `invalid REST port: 0` | the configuration names no port | see [Configuration](#the-production-file-does-not-start) |
| `default_backend must be specified` | the configuration names no key store | see [Configuration](#the-production-file-does-not-start) |
| The unit is `failed` after five starts | on the platform image systemd stops trying after 5 starts in 300 seconds | fix the configuration first |
| `unknown: ...` from the upgrade | the board gave no version, or one that names no go-xkms commit | check ssh and `xkmsd --version`; the upgrade will not install over an unknown version |

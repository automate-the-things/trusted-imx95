# Command reference: xkmsd on the board

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-23
> Conflicts with this document are defects. Fix them here first.

This page lists every command, option, variable, default and exit code of the
scripts that build, deploy, test and rescue xkmsd on the board. For the steps in
order, see [user.md](user.md).

Run the commands from the repository root. `<board>` is the board's ssh target,
as root. Unless a table says otherwise, an option is not required.

| Group | Commands |
| --- | --- |
| [Build](#build) | `xkmsd-build.sh`, `xkmsd-build-check.py` |
| [Deploy](#deploy) | `xkmsd-deploy.sh` |
| [Upgrade](#upgrade) | `xkmsd-upgrade.sh` |
| [Burn-in](#burn-in) | `suite.sh`, nine test scripts, `board-ctl.sh`, `record-check.sh` |
| [Rescue](#rescue) | `restore.sh`, `build-initramfs.sh`, `mk-rehearsal-backup.sh` |
| [Make targets](#make-targets) | `integration-test-xkms-board` and others |

## Build

### scripts/xkms/xkmsd-build.sh

Builds `xkmsd` and `xkmsctl` for linux/arm64 from one go-xkms commit. Needs git,
the Go release of `GO_VERSION` in `scripts/tool-pins.sh` and the network.

    scripts/xkms/xkmsd-build.sh [--help] [--dry-run] [--repro] [<go-xkms commit>]

| Argument | Type | Default | Meaning |
| --- | --- | --- | --- |
| `<go-xkms commit>` | commit | the tip of `main` | the commit to build |
| `--dry-run` | switch | off | print the plan and build nothing; without a commit it still asks the repository for the tip of `main` |
| `--repro` | switch | off | build twice and compare; **erases** `repro-1/` and `repro-2/` under the output root first; one `--repro` run at a time is possible in a clone, a second is refused |
| `-h`, `--help` | switch | | print the usage |

| Variable | Default | Meaning |
| --- | --- | --- |
| `XKMS_OUT` | `build/xkms` | output root; a relative path starts at the directory you run from |
| `XKMS_SRC` | `build/go-xkms/src` | the source cache |
| `XKMS_REPO` | `https://github.com/jeremyhahn/go-xkms` | the go-xkms repository |
| `XKMSD_TAGS` | `codec_cbor codec_json codec_msgpack pkcs8 frost qrdb_vlog webui` | Go build tags, separated by spaces; must hold every core tag of the commit; without `webui` the build is headless and `noui` is added |
| `XKMSCTL_HOST` | `0` | `1` also builds `host/xkmsctl` for this host |
| `XKMS_REPRO_RUN` | none | internal; do not set it |

Output: `<output root>/<commit>/` with `xkmsd`, `xkmsctl` and `manifest.txt`. The
last two lines are `xkmsd-build: output <dir>` and
`xkmsd-build: sha256: <hash>  xkmsd`. With `--repro` the directories are
`<output root>/repro-1/<commit>/` and `<output root>/repro-2/<commit>/`, and the
last line is
`xkmsd-build: repro: OK: the two builds of <commit> are byte-identical`.

| Exit | Meaning |
| --- | --- |
| 0 | built; with `--repro`, both builds are identical |
| 1 | refused (the wrong Go release, a `go.mod` that asks for a newer one, a missing core tag, a console that disagrees with the tags, a second `--repro` run in the clone), failed, or the two builds differ |
| 2 | unknown option, or a bad `XKMSCTL_HOST` or `XKMS_REPRO_RUN` |
| other | the status of a git or go command that failed |

    scripts/xkms/xkmsd-build.sh --dry-run <commit>
    XKMSCTL_HOST=1 scripts/xkms/xkmsd-build.sh <commit>
    XKMSD_TAGS='codec_cbor codec_json codec_msgpack pkcs8 frost qrdb_vlog' scripts/xkms/xkmsd-build.sh <commit>
    XKMS_OUT=<dir> scripts/xkms/xkmsd-build.sh --repro <commit>

### scripts/xkmsd-build-check.py

Checks a build offline, against its manifest. [build-check.md](build-check.md)
describes each check.

    python3 scripts/xkmsd-build-check.py [-h] [--repro] <builddir>

| Argument | Type | Required | Meaning |
| --- | --- | --- | --- |
| `<builddir>` | directory | yes | a build directory; with `--repro`, the output root that holds `repro-1` and `repro-2` |
| `--repro` | switch | no, off | compare the two builds instead of checking one |

Output: one line per check, marked `OK`, `FAIL`, `INFO` or `UNBOUND`, then the
counts.

| Exit | Meaning |
| --- | --- |
| 0 | every check is `OK` or `INFO` |
| 1 | a check failed, or the version stamp is `UNBOUND` |
| 2 | usage error, or input it cannot use |

    python3 scripts/xkmsd-build-check.py build/xkms/<commit>
    python3 scripts/xkmsd-build-check.py --repro <dir>

## Deploy

### scripts/xkms/xkmsd-deploy.sh

Updates an xkmsd that is already installed at `/usr/local/bin/xkmsd`. It cannot
do a first installation and does not work on the platform image; see
[user.md](user.md#which-system-this-guide-covers). One script has four forms.

#### Deploy a build

    scripts/xkms/xkmsd-deploy.sh [--dry-run] [--unseal-file <file>] <board> <build dir>

Checks the build and the board, stops xkmsd, takes a backup, installs the
program, starts it and checks its health. A failure or an interruption
(Ctrl-C, a lost terminal, a TERM signal) after the installation begins restores
the backup. An earlier one installs nothing, and starts xkmsd again if it was
stopped. The step running on the board ends first. Once every check has passed,
an interruption no longer stops the deploy. KILL, a lost network or a power cut
cannot be caught; use `--rollback <stamp>` then.

| Argument | Type | Required | Meaning |
| --- | --- | --- | --- |
| `<board>` | ssh target | yes | the board |
| `<build dir>` | directory | yes | holds `xkmsd` and `manifest.txt`; the manifest must have one `ui:` line that is not empty |
| `--unseal-file <file>` | file | no | unseal after the start; a failed unseal restores the backup |

Without `--unseal-file` xkmsd stays sealed. That is reported and is not a
failure.

The manifest's `ui:` line decides what `GET /ui/` must answer: 200 with a
`<title>` for a build with the console, 404 for a headless build (`ui: none`).
For a headless build the request carries the board's admin client certificate,
and the log says `health: headless build, no console`. While the barrier is
sealed, 503 passes too, for both kinds of build, and the log says
`health: console not checked, the barrier is sealed (GET /ui/ answered 503)`.
Use `--unseal-file` to have the console checked. No headless build has been
deployed to a board.

    scripts/xkms/xkmsd-deploy.sh --dry-run <board> build/xkms/<commit>
    scripts/xkms/xkmsd-deploy.sh --unseal-file <file> <board> build/xkms/<commit>

Output on success: `xkmsd-deploy: deployed go-xkms <commit>; backup <stamp>`.

#### Roll back

    scripts/xkms/xkmsd-deploy.sh --rollback <stamp> [--dry-run] <board>

**Erases every change to the program, `/etc/xkms` and `/var/lib/xkms` made since
that backup, keys included, and takes no backup first.** It checks the backup's
hashes, puts all three back, starts xkmsd and checks its health. xkmsd is left
sealed. If xkmsd was not running when the backup was taken, it is left stopped,
and the command exits 1 at the health check. The restored build's answer to
`GET /ui/` is printed and does not change the result. `<stamp>` is required and is the name of a directory in
`/var/backups/xkms`. Once begun, a rollback is finished: Ctrl-C, a lost
terminal or a TERM signal does not stop it.

    scripts/xkms/xkmsd-deploy.sh --rollback <stamp> --dry-run <board>

Output on success: `xkmsd-deploy: rolled back to <stamp>, healthy`.

#### Unseal only

    scripts/xkms/xkmsd-deploy.sh --unseal-only --unseal-file <file> [--dry-run] <board>

Unseals the running xkmsd. Stops, installs and backs up nothing. `--unseal-file`
is required. An unsealed barrier is left alone.

    scripts/xkms/xkmsd-deploy.sh --unseal-only --unseal-file <file> <board>

#### Barrier status

    scripts/xkms/xkmsd-deploy.sh --barrier-status [--dry-run] <board>

Prints whether the barrier is sealed. Changes nothing.

    scripts/xkms/xkmsd-deploy.sh --barrier-status <board>

Output: `health: barrier unsealed`, or
`health: barrier sealed; unseal with --unseal-file or the UI`.

#### Options and variables of every form

`--dry-run` (default off) prints the plan and contacts nothing. It still checks
the unseal file. It does not check that the build directory exists and does not
report free space. `-h` or `--help` prints the usage.

The unseal file must be a regular file, not a symlink, mode 600 and owned by
you. Its first line is the barrier passphrase and must not be empty.

| Variable | Default | Meaning |
| --- | --- | --- |
| `XKMS_PORT` | `8443` | xkmsd's REST port, a number from 1 to 65535, never the gRPC one |
| `XKMS_UI_HOST` | none | host the probes use instead of the listener's own address; with `XKMS_PORT` it also names the listener when no address is found |
| `XKMS_KEEP` | `5` | backups to keep after a successful deploy |
| `XKMS_HEALTH_WAIT` | `30` | seconds to wait for the unit and its listener, and for the barrier after an unseal |
| `XKMS_SETTLE` | `3` | seconds the unit must stay up after the check |
| `XKMS_MIN_FREE_KB` | `51200` | free space to leave on each filesystem, in KiB |
| `XKMS_STAMP` | the UTC time now | name of the new backup, `YYYYMMDDTHHMMSSZ`; an existing name is refused |
| `XKMS_SSH_OPTS` | `-o BatchMode=yes -o ConnectTimeout=10` | ssh options; a value **replaces** the defaults |
| `XKMS_FAKE_ROOT` | none | tests only |

| Exit | Meaning |
| --- | --- |
| 0 | done; for `--barrier-status`, xkmsd answered, sealed or not |
| 1 | any refusal or failure, a failed deploy that was restored, or a refused unseal file |
| 2 | a usage error: an unknown option, a missing or bad value of an option or a variable, options that do not go together, or the wrong number of arguments; the board is not contacted |
| 129, 130, 143 | a deploy interrupted by HUP, INT (Ctrl-C) or TERM, whether or not the restore worked: read the last lines |

## Upgrade

### scripts/xkms/xkmsd-upgrade.sh

Compares the board's xkmsd with a go-xkms ref. With `--apply` it builds and
deploys that commit.

    scripts/xkms/xkmsd-upgrade.sh [--help] [--dry-run] [--apply] [--ref <ref>] <board>

| Argument | Type | Default | Meaning |
| --- | --- | --- | --- |
| `<board>` | ssh target | required | the board |
| `--ref <ref>` | git ref | `refs/heads/main` | the version to compare with |
| `--apply` | switch | off | build and deploy when the board is behind |
| `--dry-run` | switch | off | print the plan and contact nothing |
| `-h`, `--help` | switch | | print the usage |

| Variable | Default | Meaning |
| --- | --- | --- |
| `XKMS_REPO` | as `xkmsd-build.sh` | the go-xkms repository |
| `XKMS_SSH_OPTS` | as `xkmsd-deploy.sh` | ssh options |
| `XKMSD_BUILD`, `XKMSD_DEPLOY` | the scripts beside it | tests only |

The build and the deploy also read their own variables. `--apply` has no way to
pass an unseal file, so xkmsd is left sealed.

Output: `current <commit>`, `behind: board <reported>, latest <commit>` or
`unknown: <reason>`.

| Exit | Meaning |
| --- | --- |
| 0 | the board is current, or the deploy worked |
| 1 | the ref does not resolve, ssh failed, the board's version is unknown, or the build directory is missing or names another commit |
| 2 | usage error |
| 10 | the board is behind and `--apply` was not given |
| other | with `--apply`, the status of the build or the deploy that failed |

    scripts/xkms/xkmsd-upgrade.sh <board>
    scripts/xkms/xkmsd-upgrade.sh --apply <board>
    scripts/xkms/xkmsd-upgrade.sh --ref refs/tags/<tag> <board>

## Burn-in

The scripts are in `scripts/xkms/burnin/`. [burn-in.md](burn-in.md) says what
each one proves. `<board>` is the one positional argument.

### Common options

`suite.sh` and the nine test scripts take these.

| Option | Variable | Default | Meaning |
| --- | --- | --- | --- |
| `<board>` | `XKMS_BOARD` | none | ssh target; required, except by `functional.sh`, `tlsposture.sh` and the `rest` and `grpc` phases of `netface.sh` |
| `--server <url>` | `XKMS_SERVER` | xkmsctl's own | xkmsd's URL or socket path |
| `--ctl <path>` | `XKMS_CTL` | `xkmsctl` | the client program |
| `--ctl-args "<args>"` | `XKMS_CTL_ARGS` | none | more client arguments, split at spaces |
| `--work <dir>` | `XKMS_WORK` | a new temporary directory | logs, ledgers and test certificates; private test keys are made there and removed, but a killed run can leave one, so keep it private. `functional.sh` does not start when `ca.key`, `s.key`, `c.key`, `exported.bin` or `refused.bin`, which it would delete, or `ca.crt`, `s.crt` or `c.crt`, which it would replace, is already there; the certificates stay, so give each run its own directory. The soak and the write sets use the file names `<set>.ca.key` there and delete them, so keep no file of that name in it |
| `--unseal-file <file>` | `XKMS_UNSEAL_FILE` | none | unseal after each restart; the same rules as for the deploy |
| `--dry-run` | | off | print the plan; contact nothing |
| `-h`, `--help` | | | print the usage |

| Variable | Default | Meaning |
| --- | --- | --- |
| `XKMS_READY_WAIT` | `120` | seconds a restarted xkmsd has to answer |
| `XKMS_KILL_WAIT` | `3` | seconds after a `kill -9` before a start |
| `XKMS_REBOOT_WAIT` | `15` | seconds after a hard reboot before the first poll |
| `BI_CTL_TIMEOUT` | `60` | seconds for one client call; the clean-up of `functional.sh` allows at most 10 for each |
| `BI_DRAIN_SECS` | 3 × `BI_CTL_TIMEOUT` + 10 | seconds to let the background writers finish; an interrupted `soak.sh` always gives its clients 10 |
| `XKMS_DEPLOY` | `scripts/xkms/xkmsd-deploy.sh` | the script that unseals |
| `XKMS_HEALTH_WAIT` | `30` | most seconds one unseal attempt after a restart waits for health |
| `TMPDIR` | `/tmp` | where the work directory is made when none is given |
| `XKMS_FAKE_ROOT` | none | tests only |

Output: one `PASS` or `FAIL` line per check, `CRITICAL` for lost data, `refused
writes: <n>` when the script's main process had any, then `SUMMARY <name>: ...`.

| Exit | Meaning |
| --- | --- |
| 0 | PASS, or `powerloss.sh` skipped |
| 1 | FAIL or CRITICAL; also, in most scripts, one of the script's own options given without its value |
| 2 | usage error, or the script cannot start: no `xkmsctl`, a refused unseal file, no work directory or, for `functional.sh`, a file with the name of one of its private keys or certificates already in the work directory, a `--prefix` in use on the server or no usable answer about that |
| 130 | interrupted: `functional.sh`, `soak.sh`, `netface.sh` (INT and TERM only), `suite.sh` (INT only), or a script while its background writers ran |

### suite.sh

Runs `functional.sh`, `concurrency.sh`, `durability.sh`, `restart-load.sh` and
`soak.sh` in that order, then with `--destructive` `diskfull.sh` and
`powerloss.sh`. It stops after the first CRITICAL. It does not run `netface.sh`
or `tlsposture.sh`. It writes `<work>/suite-record.txt`. Ctrl-C ends it once the
running script has ended, and no further script starts. The record then has no
`end:` and no `verdict:` line, so `record-check.sh` refuses it.

| Option | Default | Meaning |
| --- | --- | --- |
| `--soak-hours <n>` | `1` | length of the soak, in whole hours |
| `--destructive` | off | also **fills the disk that holds `/var/lib/xkms`** and **reboots the board without a sync** |

`XKMS_SUITE_DIR` is for tests only.

    scripts/xkms/burnin/suite.sh --dry-run <board>
    XKMS_BOARD=<board> scripts/xkms/burnin/suite.sh \
        --ctl scripts/xkms/burnin/board-ctl.sh --server /run/xkms/xkms.sock \
        --unseal-file <file> --soak-hours 8 <board>

### Test scripts

| Script | Option | Default | Meaning |
| --- | --- | --- | --- |
| `functional.sh` | `--prefix <id>` | `bi-func-<pid>` | prefix of the key and certificate names; it must not be in use on the server, and the script stops when a name it would make is already there |
| `concurrency.sh` | `--clients <n>` | `8` | parallel clients |
| | `--rounds <n>` | `10` | rounds |
| `durability.sh` | `--keys <n>` | `20` | keys to write in each of its three sets |
| `restart-load.sh` | `--writers <n>` | `4` | background writers |
| | `--cycles <n>` | `6` | restarts |
| | `--gap-secs <n>` | `5` | seconds between restarts |
| `soak.sh` | `--hours <n>` | `1` | length in whole hours |
| | `--seconds <n>` | none | length in seconds, instead of `--hours` |
| | `--workers <n>` | `4` | parallel clients |
| | `--sample-secs <n>` | `60` | time between board samples |
| | `--max-error-pct <n>` | `0.5` | allowed error rate, in percent, with at most two decimals |
| | `--max-rss-growth-pct <n>` | `20` | allowed memory growth, in percent |
| | `--max-fd-growth <n>` | `20` | allowed growth in open descriptors |
| `diskfull.sh` | `--state-dir <dir>` | `/var/lib/xkms` | absolute path on the disk to fill |
| | `--margin-kib <n>` | `256` | space to leave for xkmsd |
| | `--max-writes <n>` | `5000` | stop after this many writes |
| | `--max-kib <n>` | 4 × the margin | stop after this much data |
| | `--nospace-re <regex>` | `no space\|ENOSPC\|disk full\|out of space` | text that means the disk is full |
| | `--attempts <n>` | `5` | writes to try once the disk is full |
| | `--slow-secs <n>` | `25` | a create that takes this long is reported as slow, not as lost |
| | `--keys <n>` | `20` | keys to write first |
| `powerloss.sh` | `--hard-reboot` | off | **reboots the board without a sync**; without it the script prints SKIP and exits 0 |
| | `--keys <n>` | `20` | keys to write first |
| | `--writer-secs <n>` | `6` | seconds of writes before the reboot |
| | `--cycles <n>` | `1` | reboots |

When `functional.sh` cannot delete a key or certificate it made on the server, its
last line starts with `clean-up:` and names each one, also those it did not try
because a call timed out or 30 seconds had passed. `delete not confirmed` means
that the server gave no usable answer: the object may be gone. An object whose
creation the server did not confirm is left on the server and named under
`create not confirmed, not deleted`. When both outputs are closed, the line is lost.

`diskfull.sh` has no switch that arms it: **starting it without `--dry-run`
fills the disk.** It removes its filler file when it ends.

    scripts/xkms/burnin/functional.sh --ctl-args "<transport and TLS>"
    scripts/xkms/burnin/concurrency.sh --clients 4 <board>
    scripts/xkms/burnin/durability.sh --unseal-file <file> <board>
    scripts/xkms/burnin/restart-load.sh --unseal-file <file> --cycles 3 <board>
    scripts/xkms/burnin/soak.sh --seconds 600 <board>
    scripts/xkms/burnin/diskfull.sh --dry-run <board>
    scripts/xkms/burnin/powerloss.sh --dry-run <board>

### netface.sh

Checks what xkmsd exposes to the network. It writes nothing on the board, but its
flood phase loads xkmsd. The `rest`, `grpc` and `flood` phases need curl and
openssl on this host, and `flood` needs python3. So does `grpc` when
`--addr` is not the host of `--server`: its calls then go through a local relay.
Proxy variables in the environment are ignored. With `board-ctl.sh` as the
`--ctl` client, the gRPC checks that need a client on this host are SKIP.

| Option | Default | Range or meaning |
| --- | --- | --- |
| `--rest-port <n>` | `8443` | 1 to 65535 |
| `--grpc-port <n>` | `9443` | 1 to 65535 |
| `--addr <host>` | the host of `--server`, else of `<board>` | address to connect to |
| `--tls-ca <file>` | the one in `--ctl-args` | CA of the server certificate; the `rest`, `grpc` and `flood` phases need it in one of the two places |
| `--routes <file>` | the list in the script | one `METHOD /path auth\|public` per line |
| `--phases <list>` | `inventory,rest,grpc,flood` | phases to run, separated by commas |
| `--flood-conns <n>` | `128` | held connections per port, 1 to 1024 |
| `--flood-secs <n>` | `30` | 1 to 3600 |
| `--settle-secs <n>` | `30` | 0 to 3600 |
| `--max-fd-growth <n>` | `16` | 0 to 100000 |

The variable `NF_CURL_TIMEOUT` sets how many seconds one REST request may take.
The default is `10`.

    scripts/xkms/burnin/netface.sh --phases inventory,rest --tls-ca <ca.pem> \
        --ctl-args "<transport and TLS>" <board>

### tlsposture.sh

Checks the TLS setup of both ports from this host. It uses no ssh. It needs curl
and openssl.

| Option | Default | Meaning |
| --- | --- | --- |
| `--addr <host>` | the host of `--server` | address to check; one of the two is required |
| `--rest-port <n>` | `8443` | REST port |
| `--grpc-port <n>` | `9443` | gRPC port |
| `--min-days <n>` | `30` | days the server certificate must still be valid |
| `--tls-ca <file>` | the one in `--ctl-args` | the board's CA bundle; required in one of the two places |
| `--tls-cert <file>`, `--tls-key <file>` | those in `--ctl-args` | client certificate and key; give both or neither |
| `--openssl <path>` | `XKMS_TLS_OPENSSL`, else `openssl` | the openssl program |

`XKMS_TLS_TIMEOUT` (default `15`) is the limit in seconds for one handshake, and for
the `GET /ui/` request.

    scripts/xkms/burnin/tlsposture.sh --addr <board address> --tls-ca <ca.pem>

### board-ctl.sh

A client to give to `--ctl`. It runs the board's own `xkmsctl` over ssh, as the
board's `xkms` user, so the client key stays on the board. It puts the board's TLS flags first, then
passes its arguments on. It has no `--help` of its own.

File arguments name files on this host. The script copies them to or from a
temporary directory on the board and passes the board's paths instead. This
applies to `--ca-cert`, `--ca-key`, `--csr`, `--output`, `--key-output`, and the
file of `cert save <id> <file>` and `key export <id> <file>`. `-o` and its value
are passed on as they are.

| Variable | Default | Meaning |
| --- | --- | --- |
| `XKMS_BOARD` | required | ssh target |
| `XKMS_BOARD_CTL` | `/usr/local/bin/xkmsctl` | `xkmsctl` on the board; the deploy does not install it |
| `XKMS_BOARD_TLS_CA` | `/var/lib/xkms/storage/unified-tls/ca-bundle.pem` | CA file on the board |
| `XKMS_BOARD_TLS_CERT` | `/var/lib/xkms/storage/admin-cert.pem` | client certificate on the board |
| `XKMS_BOARD_TLS_KEY` | `/var/lib/xkms/storage/admin-key.pem` | path of the client key on the board |
| `XKMS_BOARD_CLEANUP_TIMEOUT` | `10` | seconds to remove its temporary directory |

Exit: `xkmsctl`'s own status; 1 when a file transfer fails or the board's
temporary directory cannot be made; 2 when `XKMS_BOARD` is not set, this host
cannot make a temporary file, or the board returns an unexpected directory name;
129, 130 or 143 after a signal; 255 when ssh fails.

    XKMS_BOARD=<board> scripts/xkms/burnin/board-ctl.sh \
        --server /run/xkms/xkms.sock key list

### record-check.sh

Checks a suite record on this host. Only a record of a `--destructive` run can
pass.

    scripts/xkms/burnin/record-check.sh [--soak-hours <n>] [--dry-run] <record> [<manifest>]

| Argument | Default | Meaning |
| --- | --- | --- |
| `<record>` | required | a `suite-record.txt` |
| `<manifest>` | none | the build's `manifest.txt`; the commits must match |
| `--soak-hours <n>` | `1` | shortest soak to accept, in whole hours |
| `--dry-run` | off | list the checks and read no file |
| `--ctl <path>`, `--ctl-args "<args>"` | | accepted and ignored |

Exit: 0 PASS; 1 a check failed; 2 usage error or a file it cannot read.

    scripts/xkms/burnin/record-check.sh --soak-hours 8 \
        <work>/suite-record.txt build/xkms/<commit>/manifest.txt

## Rescue

### scripts/board-rescue/restore.sh

Boots the board into a small rescue system in memory, then checks or writes the
eMMC from a backup.

> **Without `--verify-only` or `--rehearse` this command overwrites the whole
> eMMC, both boot partitions included.** It erases xkmsd, its keys and its
> backups. An interrupted boot-partition write can leave a board that does not
> start from its eMMC. That run needs the owner's approval, and this page gives
> no example of it.

    scripts/board-rescue/restore.sh [options] <board> <backup dir>

| Option | Default | Meaning |
| --- | --- | --- |
| `--verify-only` | off | compare the eMMC with the backup; write nothing to it |
| `--rehearse` | off | test the write path on a disk in the board's memory; takes only a directory made by `mk-rehearsal-backup.sh`; not with `--no-kexec` |
| `--no-kexec` | off | the rescue system already runs; connect to it; needs `--ip` |
| `--ip <address>/<prefix>` | the board's current | address of the rescue system |
| `--gw <address>` | the board's current; none with `--ip` | gateway; needs `--ip` |
| `--if <name>` | the interface of the board's default route, else `eth0` | network interface |
| `--manifest <file>` | `<backup dir>/manifest.txt` | the backup's file list |
| `--cpio <file>` | `build/board-rescue/rescue.cpio.gz` | the rescue system |
| `--key-file <file>` | `<backup dir>/rescue-session.key` | this session's key; deleted once the board answers from its own system again, kept after a failure for `--no-kexec` |
| `--net-wait <s>` | `600` | wait for the network, 30 to 3600 |
| `--deadline <s>` | the estimate, at least `28800` | the watchdog resets the board after this time; 600 to 86400; a value below the estimate is refused |
| `--idle <s>` | `1800` | the watchdog resets the board after this long with no authenticated command and no chunk, until the first write to the eMMC; 300 to 21600 |
| `-h`, `--help` | | print the usage |

| Variable | Default | Meaning |
| --- | --- | --- |
| `RESTORE_SSH_OPTS` | `-o BatchMode=yes -o ConnectTimeout=10` | ssh options |
| `RESCUE_PORT` | `7777` | TCP port of the rescue system |
| `RESTORE_WAIT` | `240` | seconds to wait for the rescue system, and again for ssh after the reboot |
| `RESTORE_IO_TIMEOUT` | the estimate, at least `7200` | seconds to wait for the reply to one command, such as a hash or a write; 1 to 86400; a value below the estimate is refused |
| `RESTORE_SETTLE` | `0` | seconds to wait after ssh answers again, before the root device is read |
| `TMPDIR` | the system's | temporary files on this host |

Each manifest line is `<device> <file> <raw bytes> <sha256>`. The devices are
`mmcblk0`, `mmcblk0boot0` and `mmcblk0boot1`. Each file is a zstd file inside
the backup directory. This host needs bash, ssh, sha256sum and zstd.

Before it contacts the board, the script checks the size and SHA-256 of every dump
against the manifest. A damaged dump ends the run with exit 1. `--verify-only`
skips this check.

Every mode, `--verify-only` included, stops xkmsd and reboots the board. Unseal
xkmsd afterwards.

| Exit | Meaning |
| --- | --- |
| 0 | done; with `--verify-only`, every device matches the backup |
| 1 | a refusal, a failure, an unknown option, or a device that differs from the backup |
| 2 | the wrong number of positional arguments |

A board that has been in use since its backup differs from it, so
`--verify-only` exits 1 there. Read the line for each device.

    scripts/board-rescue/restore.sh --verify-only <board> <backup dir>
    scripts/board-rescue/restore.sh --rehearse <board> <rehearsal dir>

### scripts/board-rescue/build-initramfs.sh

Makes the rescue system `rescue.cpio.gz`.

    scripts/board-rescue/build-initramfs.sh [<output dir>]

It has no options and no `--help`: any argument is taken as the output directory.
`<output dir>` defaults to `build/board-rescue`. `BUSYBOX_DEB` names a local copy
of the pinned busybox package; without it the script downloads the package with
curl and checks its hash. Needs ar, tar, xz, gzip, sha256sum and python3. Exit: 0
done, 1 failed.

    scripts/board-rescue/build-initramfs.sh

### scripts/board-rescue/mk-rehearsal-backup.sh

Makes a small backup of random data for `restore.sh --rehearse` and prints the
path of its manifest.

    scripts/board-rescue/mk-rehearsal-backup.sh <dir>

`<dir>` is required and must be empty or not exist. Needs zstd and sha256sum.
Exit: 0 done, 1 refused or failed, 2 usage error.

    scripts/board-rescue/mk-rehearsal-backup.sh <rehearsal dir>

## Make targets

| Target | Contacts a board | Variables |
| --- | --- | --- |
| `integration-test-xkms-board` | no | none |
| `xkms-board-record-check` | no | `XB_RECORD` (required), `XB_MANIFEST`, `XB_SOAK_HOURS` |
| `platform-image-xkmsd-smoke` | no | `XKMSD_SMOKE_CACHE` and [others](../platform-image/cli.md#platform-image-xkmsd-smoke) |
| `platform-image-xkmsd-netface` | no | `XKMSD_SMOKE_CACHE` and [others](../platform-image/cli.md#platform-image-xkmsd-netface) |
| `platform-image-xkmsd-target-check` | yes; stops xkmsd and remounts its state | `XKMSD_TARGET_HOST` (required), `XKMSD_TARGET_SSH_OPTS` |
| `platform-image-target-check` | yes | `PI_TARGET_HOST` (required), `ARGS` and [others](../platform-image/cli.md#platform-image-target-check) |

The first runs every host test of this feature and ends with
`integration-test-xkms-board: OK`. The second runs `record-check.sh`. The last
four check the platform image; see
[the platform image page](../platform-image/xkmsd.md).

Exit: 0 on success. make exits 2 when a target fails, whatever the script's own
status was.

    make integration-test-xkms-board
    make xkms-board-record-check XB_RECORD=<work>/suite-record.txt XB_SOAK_HOURS=8
    make platform-image-xkmsd-smoke
    make platform-image-xkmsd-netface
    make platform-image-xkmsd-target-check XKMSD_TARGET_HOST=<board>
    make platform-image-target-check PI_TARGET_HOST=<board>

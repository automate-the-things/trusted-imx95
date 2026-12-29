# xkmsd on the board

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

Build, deploy and burn in the go-xkms daemon on the i.MX95 board. The board's
ssh target is always an argument; no address is kept in the repository.

Scope: the `xkms-board` row of [SPEC.md](../SPEC.md#features), in progress. It
is not done.

To run xkmsd, start with [user.md](user.md). Every option, variable and exit
code is in [cli.md](cli.md). What is tested, and what is not, is in
[test-plan.md](test-plan.md). This page says how the scripts work.

The deploy updates an xkmsd that is already installed in `/usr/local/bin`. It
does no first installation, and it refuses the platform image, which keeps
xkmsd in `/usr/bin` and mounts a partition at `/var/lib/xkms`.

| Step | Command | Result |
| --- | --- | --- |
| Build | `scripts/xkms/xkmsd-build.sh [<commit>]` | `build/xkms/<commit>/{xkmsd,xkmsctl,manifest.txt}`, static linux/arm64, stamped with the go-xkms commit (`xkmsd --version` prints it); `XKMSCTL_HOST=1` also builds `host/xkmsctl` for the build host |
| Deploy | `scripts/xkms/xkmsd-deploy.sh [--unseal-file <file>] <ssh target> build/xkms/<commit>` | new binary running, serving `/ui/` unless the build is headless, unsealed with `--unseal-file`; backup in `/var/backups/xkms/<stamp>/` |
| Roll back (**erases** every key and setting made since that backup) | `scripts/xkms/xkmsd-deploy.sh --rollback <stamp> <ssh target>` | that backup restored; xkmsd sealed; no new backup taken |
| Unseal only | `scripts/xkms/xkmsd-deploy.sh --unseal-only --unseal-file <file> <ssh target>` | the running xkmsd unsealed; no stop, install or backup; exit 0 only when unsealed (`--barrier-status` just reports it) |
| Upgrade | `scripts/xkms/xkmsd-upgrade.sh [--apply] <ssh target>` | says whether the board runs the latest go-xkms; with `--apply`, builds and deploys it |
| Burn in | `scripts/xkms/burnin/*.sh` | see [burn-in.md](burn-in.md) |

## Build

The script clones go-xkms read-only into `build/go-xkms/src` (ignored by git)
as an object cache only. Every build runs in a fresh checkout of the commit in
a temporary directory next to it, so an untracked or ignored file left in the
cache (a stray `.go` file would be compiled in) never reaches the build; the
script refuses to build if `git status --ignored` of that checkout is not
empty. It builds with `CGO_ENABLED=0 GOOS=linux GOARCH=arm64 -trimpath`.

The build tags are `XKMSD_TAGS`, by default
`codec_cbor codec_json codec_msgpack pkcs8 frost qrdb_vlog webui`. All but
`webui` are go-xkms's core tags. The script reads the `CORE_TAGS :=` line of the
commit's `Makefile` as text, without running make, and refuses to build when
one of those tags is missing from `XKMSD_TAGS`, naming it, or when the commit
has no such line, more than one, or one that is not plain words.

`webui` is the web console, go-xkms's committed `web/dist`, served at `/ui/`.
With it the script refuses the result when the built xkmsd does not carry the
`<title>` of `web/dist/index.html`, and the manifest records the embedded
console. Without it the build is headless: the script adds `noui`, the tag by
which go-xkms leaves the console out, refuses a binary that carries that
`<title>`, and writes `ui: none` to the manifest. A checkout without
`web/dist/index.html` is refused in both cases, because the binary could not be
judged. The deploy reads this `ui:` line and checks `/ui/` by it.

The version is `git describe` of the commit
and the build date is the commit date, so a rebuild at one commit gives the
same SHA-256 on the same toolchain.

The toolchain is pinned. The script refuses to build, before it clones or
compiles anything, unless `go version` is the release named by `GO_VERSION` in
`scripts/tool-pins.sh`, the one Go pin of this repository. It also refuses,
before anything is compiled, a commit whose `go.mod` asks for a newer release in
its `go` or `toolchain` line, and names both releases.
Go runs in a clean environment (`env -i`): `GOFLAGS` and `GOEXPERIMENT` empty,
`GOTOOLCHAIN=local` (go.mod cannot swap the toolchain), `GOAMD64=v1`,
`GOARM64=v8.0`, `CGO_ENABLED=0`, `GOWORK=off`, `GOENV=off`, `GOFIPS140=off`,
and a fixed `GOPATH` and `GOCACHE` under `build/go-xkms/`, outside the source
tree. Nothing from the caller's shell reaches the build except `PATH` and the
proxy and CA variables the module download needs. The manifest lists the
commit, the pinned and the actual Go version, the exact environment, the flags
(with the `-X` version stamp: `git describe` of the commit, the full sha, the
commit's own date) and the hashes.

`scripts/xkms/xkmsd-build.sh --repro [<commit>]` builds the one commit twice,
into `repro-1/<commit>/` and `repro-2/<commit>/` under the output root. Each
build has its own fresh checkout, its own empty `GOCACHE`, its own empty
`GOPATH` (so its own module download cache) and its own Go home, all under
`build/go-xkms/` as `gocache-repro-<n>`, `gopath-repro-<n>` and
`home-repro-<n>`; the script removes all three before and after each build,
also when a build fails. It exits 1 unless `xkmsd`, `xkmsctl` and, with
`XKMSCTL_HOST=1`, `host/xkmsctl` are byte-identical between the two builds.
`python3 scripts/xkmsd-build-check.py --repro <output root>` then checks the
pair offline; see [build-check.md](build-check.md). A plain build keeps the
shared `GOPATH` and `GOCACHE` above.

## Deploy

Preflight, upload and hash check, stop, back up `/usr/local/bin/xkmsd`,
`/etc/xkms` and `/var/lib/xkms` with a SHA256SUMS list, install, start, then a
health check: unit active, a listener owned by the daemon, the version names
the build's commit, the unit stays up. Any failure exits nonzero. A failure
from the install on restores the backup. One before the stop leaves the old
xkmsd running, and a failed backup starts it again; neither installs
anything. An interruption (Ctrl-C, a lost terminal, a TERM signal) from the
upload on follows the same rule, once the step running on the board has ended.
After the last check has passed it changes nothing and the deploy finishes. A
restore, once begun, is not interrupted, with `--rollback` either. The script
cannot catch KILL, a lost network or a power cut: the board stays as it was,
and `--rollback <stamp>` is the way back. A restore first stops the unit and proves it stopped (the
stop succeeded, the unit is inactive with no MainPID, no xkmsd process is
left); otherwise it refuses and leaves the live tree untouched. A restore
renames each live item aside before its restored copy takes its place and
deletes nothing live until the restored tree matches the backup's hashes; a
failed rename puts back what was already swapped and stops, naming the
backup. Because a restore replaces `/usr/local/bin/xkmsd`, `/etc/xkms` and
`/var/lib/xkms` whole, preflight (and `--rollback`) refuses, before stopping
xkmsd, when any of them is, holds or lies under a symlink, or is or holds a
mount point (`findmnt`, else `/proc/self/mountinfo`). Preflight
reserves room on each filesystem for the backup, the staged binary and the
copies a rollback makes beside the live trees. After a successful deploy only the
newest 5 backups are kept. The deploy does not install the `xkmsctl` of the
build directory; the burn-in needs one on the board
([user.md](user.md#test-the-board)). `--rollback` checks the unit, its listener, its
version and that it stays up. It does not check the barrier status. It prints
the restored build's answer to `GET /ui/` and does not judge it, because a backup
does not say whether its build has the console. The automatic restore after a
failed deploy does the same. A unit
that was stopped when the backup was taken is left stopped, and the rollback
then exits 1. `--dry-run` contacts nothing.
xkmsd has no config validate mode, so a bad config shows as a failed start.
The board needs systemctl and one of `ss`, `netstat` or `/proc/net/tcp` and
`/proc/net/tcp6` (tried in that order) to find the listener; `XKMS_PORT` is
the port of the daemon's HTTPS REST listener (default 8443), so the probes
never take its gRPC listener (9443).

After those checks the deploy probes the daemon over HTTPS on the address its
listener binds; xkmsd does not answer on loopback. If it listens on every
address, the board's first address of the listener's family is used (see
below). `XKMS_UI_HOST` replaces the listener's address in either case, and with
`XKMS_PORT` it names the listener when no address is found.
For a build with the console, `GET /ui/` must answer 200 with a `<title>`. For a
headless build, whose manifest says `ui: none`, it must answer 404, and the log
says `health: headless build, no console`. That request carries the board's admin
client certificate, because an unsealed xkmsd answers 401 without one on a path it
does not have. While the barrier is sealed, 503 passes too, for both kinds of
build, and the log says
`health: console not checked, the barrier is sealed (GET /ui/ answered 503)`.
Any other answer, or none, fails the
deploy and restores the backup. No headless build has been deployed to a board. A manifest without exactly one `ui:` line, or
with an empty one, is refused before the board is contacted. `GET /v1/barrier/status` is called with the board's admin
client certificate from `/var/lib/xkms/storage/` and must answer 200. A
transfer curl does not finish (its exit status is not 0) is a failed check
for every request, the unseal included, whatever part of the answer arrived
first. Every one of these requests checks the server (`curl --cacert`, never
`-k`), and none uses a proxy from the environment. While the barrier is sealed
(every restart re-seals it) xkmsd serves
its persisted self-signed bootstrap certificate,
`/var/lib/xkms/storage/unified-tls/cert.pem`, which does not chain to the CA
bundle: the sealed-window requests (the barrier status and the unseal) pin
that certificate. It names the board (its subject CN, or a SAN DNS name), not
an address, so those requests use that name in the URL, with
`curl --resolve` mapping it to the listener's address (`--connect-to` when
`XKMS_UI_HOST` is another host name); `openssl` on the board reads the
name, and a certificate with no usable name is refused before the passphrase
is sent. Once the status answers `"sealed":false`, every request
(the status re-check and `/ui/`) checks the server against the CA that issues
the served certificate, `/var/lib/xkms/storage/unified-tls/ca-bundle.pem` (the
same file the burn-in's `board-ctl.sh` trusts).
`/var/lib/xkms/storage/ca-bundle.pem` (the client-CA root) never verifies
the server. On freshly initialised data (after `xkmsd init`) the CA bundle
appears only after the first unseal: the sealed window pins the bootstrap
certificate as above, the unseal then waits for the CA bundle and requires
`"sealed":false` through it, and without `--unseal-file` the sealed barrier is
reported and `/ui/` is checked through the bootstrap pin. With neither
file no request is sent and the deploy fails and restores the backup. With only
`/proc/net/tcp` and `/proc/net/tcp6` to read, the address is taken from a
listening socket that xkmsd itself holds open, never from another daemon's
listener. An IPv6 address goes in brackets in the URL and an IPv4-mapped
address (`::ffff:a.b.c.d`) is used as plain IPv4.

A wildcard listener is probed on a board address it accepts, taken from
`hostname -I`, then `ip -4|-6 -o addr show scope global`:

- the IPv4 wildcard: the first IPv4 address, even when IPv6 is listed first;
- `ss`'s IPv6-only wildcard `[::]`: the first IPv6 address, else IPv6 loopback;
- `ss`'s dual-stack wildcard `*`: IPv4 first, then IPv6, then IPv6 loopback;
- `::` from `netstat` or `/proc/net/tcp6`, which cannot tell the two apart:
  IPv6 first (both kinds accept it), then IPv4, then IPv6 loopback.

`XKMS_UI_HOST` applies to every listener, also one on a specific address, IPv6
literals included; an address literal of the other family than an IPv4-only or
IPv6-only listener is refused, and the deploy restores the backup.

### Live check

What the board answered to the deploy's own curl calls (go-xkms e9c1ae3):

- xkmsd serves a leaf `O=go-xkms, OU=system, CN=<board>` issued by
  `O=go-xkms, CN=xkms Root CA (imx95)` and sends the root in its chain. The
  leaf's SAN holds the board's hostname, `localhost`, the board's IP address
  and the IPv6 loopback.
- `unified-tls/cert.pem` is a different, self-signed bootstrap certificate
  (`CN=<board>`, no extensions), the one xkmsd serves while the barrier is
  sealed. Once unsealed, with it as `--cacert`, curl exits 60
  ("self-signed certificate in certificate chain") on both
  `/v1/barrier/status` and `/ui/`.
- `unified-tls/ca-bundle.pem` (one certificate, the xkms root) verifies the
  served chain: `GET /v1/barrier/status` with the admin client certificate
  answers 200, and `GET /ui/` answers 200 with `<title>xKMS Console</title>`,
  with no client certificate.
- `/var/lib/xkms/storage/ca-bundle.pem` (the client-CA root) does not verify
  the server; curl gets no answer.
- An untrusted CA as `--cacert` is rejected with exit 60 before any request
  body is sent.
- `POST /v1/barrier/unseal` with `{"secret":"<base64 of the passphrase>"}`
  and the admin client certificate answered 204.

### Unsealing and the web UI

Every xkmsd start or restart re-seals the barrier, and a deploy restarts
xkmsd. Without `--unseal-file` the deploy reports
`health: barrier sealed; unseal with --unseal-file or the UI` and still
succeeds. To unseal as part of the deploy:

    scripts/xkms/xkmsd-deploy.sh --unseal-file <file> <ssh target> build/xkms/<commit>

`<file>` is a local file whose first line is the barrier passphrase (the SO
PIN). It must be a regular file, mode 600 and owned by you; anything else is
refused before the board is contacted. The passphrase goes to the board only
on the ssh session's stdin. On the board, curl gets it through a pipe and
POSTs `{"secret":"<base64 of the passphrase>"}` to `/v1/barrier/unseal` with
the admin client certificate. The passphrase never appears in an argv, an
environment string on a command line, a file on the board or a log. The
deploy then requires `"sealed":false`. The passphrase is sent only after the
board's certificate is found, to a server that certificate proves. A failed
unseal (a wrong passphrase, no board CA bundle, an HTTP error) is a failed
check like any other: the deploy restores the backup and exits nonzero.

The console is served over HTTPS on port 8443 of the board's address, at the
path `/ui/`. You log in with mTLS: import the
admin client certificate and its key into the browser. A sealed
daemon can also be unsealed from the UI.

`bash test/xkms_board_tools_deploy_test.sh` (and the other `test/xkms_board_tools_*_test.sh` files) runs the deploy against a fake board
(stub ssh, systemctl, df, curl for the barrier and `/ui/` and, per case, ss,
netstat or /proc/net/tcp), the
burn-in ledger, restart proofs, `concurrency.sh` and the removal of the private
test keys against a stub xkmsctl,
and every burn-in `--help` and `--dry-run`.
It does not touch a real board.

## Upgrade

The board must run the latest go-xkms.
`scripts/xkms/xkmsd-upgrade.sh [--apply] [--ref <go-xkms ref>] <ssh target>`
resolves the ref (default `refs/heads/main` of `XKMS_REPO`, the same default as
the build script; an annotated tag is peeled) to exactly one commit, runs
`/usr/local/bin/xkmsd --version` on the board over ssh and matches the commit
the way the deploy's health check does. It prints one line:

| Line | Exit |
| --- | --- |
| `current <commit>` | 0 |
| `behind: board <reported>, latest <commit>` | 10 (without `--apply`) |
| `unknown: <reason>` (no commit in the answer, or ssh failed) | 1 |
| the ref does not resolve, or the build directory is missing or names another commit | 1 |
| the build or the deploy failed (`--apply`) | that script's own status |
| usage | 2 |

With `--apply` and behind, it runs the build for that commit, then the deploy
with the build directory the build printed, and exits with the deploy's
status. It never deploys after a failed build, nor when the build directory's
manifest names another commit. With `--apply` and an unknown version it
refuses: installing over a board whose version is not known is done by hand
with the deploy script. Every upgrade goes through the deploy, so its backup
and its restore on a failed health check or an interruption cover every upgrade. `--dry-run`
contacts nothing.

`make integration-test-xkms-board` runs every host-side test of this row in
turn: each `test/xkms_*_test.sh`, `test/xkmsd_*_test.sh` and
`test/board_rescue*_test.sh` (the deploy and burn-in tools, the xkmsd build
check, the upgrade check, the rescue protocol). It stops on the first failure,
naming the test, fails when no test matches, and ends with
`integration-test-xkms-board: OK`.
The upgrade test uses a local bare repository, a stub ssh and stub build and
deploy scripts. The burn-in run on the board is a separate step.

## Rescue

A full restore overwrites the whole eMMC, both boot partitions included. It
erases xkmsd, its keys and its backups, and it needs the owner's approval.

To put the whole eMMC back to a stock backup,
`scripts/board-rescue/restore.sh` kexecs the board, over its ssh session,
into a rescue initramfs that writes the eMMC from the backup.
`scripts/board-rescue/build-initramfs.sh` must have built that initramfs first,
in `build/board-rescue/rescue.cpio.gz`; the protocol is in
[the rescue README](../../scripts/board-rescue/README.md#rescue-protocol).
The rescue port is open to the network, so everything on it after the
board's nonce is authenticated under a per-session key that the board returns
only over the ssh session, never over the rescue port: the command line, each 1 MiB chunk of a write's image (the
board checks a chunk's MAC before it writes a byte of it, and the first bad,
missing or short chunk aborts the write) and every reply (`restore.sh`
takes no reply without a MAC good for that connection's nonce). The
whole-image digest is still checked by reading the eMMC back. Before it contacts
the board, `restore.sh` checks every dump against the backup's manifest and stops
at a damaged one (`--verify-only` skips this check).

The rescue system boots the board's own kernel and must reach the network
with it. Before the kexec, `restore.sh` refuses, naming the Kconfig symbol,
when the running kernel lacks a driver of
[`net-drivers.txt`](../../scripts/board-rescue/net-drivers.txt) (the
ENETC port, the NETC block control, the EMDIO bus and the Motorcomm PHY,
built in or as a module it carries), and when the rescue interface has no
PHY attached; see the `modules` step in
[the rescue README](../../scripts/board-rescue/README.md#rescue-protocol).

An attacker on the path, without the key, can only deny service: drop or
cut a connection, alter a chunk so the write aborts, or replace a reply so
the restore fails. An aborted write leaves the chunks before the bad one
written, so the eMMC stays broken until a retry (`--no-kexec` with the same
key file) completes; the attacker cannot get a byte onto the eMMC that the
operator did not send, nor make `restore.sh` report OK or a digest the board
did not. `bash test/board_rescue_test.sh` drives the rescue handler and
`restore.sh` against plain files, with an on-path proxy that alters a chunk
and forges or replays an OK.

A rescue system that hangs, or that nobody connects to before anything is
written, does not keep the board from its own system: the rescue arms the
board's hardware watchdog before anything else and stops feeding it, so the
watchdog resets the board, once `--deadline` seconds have passed (600 to
86400; default the restore's estimate, at least 28800) or once nothing has
happened for `--idle` seconds (default 1800, 300 to 21600). Once a chunk is
written to the eMMC there is no own system to return to: the idle limit then
stops applying, so a dropped client can reconnect with `--no-kexec` until
`--deadline`, and a reset at the deadline leaves a half-written eMMC.
`restore.sh` refuses a `--deadline` below its estimate of the restore's
time. `restore.sh` refuses the kexec unless the running kernel has a `watchdog0`
whose driver is built into its kernel, naming what is missing. Details and
what the System Manager is configured to do on a watchdog timeout are
in [the rescue README](../../scripts/board-rescue/README.md#hardware-watchdog).

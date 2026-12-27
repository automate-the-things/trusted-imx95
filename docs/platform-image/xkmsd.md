# Platform image: how xkmsd is packaged and checked

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

xkmsd is go-xkms's key management daemon. This repository only packages it
(`docs/SPEC.md`, Boundaries). The files:

| Path | What it is |
| --- | --- |
| `platform-image/recipes-security/xkmsd/xkmsd_git.bb` | the recipe: pin, build, user, installed files |
| `platform-image/recipes-security/xkmsd/files/` | the production configuration, the unit, the state mount and the build script |
| `platform-image/recipes-security/xkmsd/trusted-imx95-xkmsd-dev_1.0.bb` and `dev/` | the [development profile](#the-development-profile) of the debug image |
| `scripts/platform-image-xkmsd-smoke.sh` | the [build-and-start check](#what-the-smoke-script-checks) on a host |
| `scripts/platform-image-xkmsd-netface.sh` | the [listener measurement](#the-listener-posture-measurement-on-a-host) on a host |
| `scripts/platform-image-xkmsd-target-check.sh` | the [on-target check](#the-on-target-check) |

The recipe takes a tagged go-xkms release and builds it with the Go toolchain
named in the recipe, on an x86_64 build host only. The compile step needs the
network: it downloads the Go modules and checks them against `go.sum`.

## Key custody

The production configuration (`files/xkmsd.yaml`, installed as
`/etc/xkms/xkmsd.yaml`, 0640 root:xkmsd) must not keep keys in files on the
state partition, where root can read them. Production keys belong in the
enclave. While go-xkms has no enclave key-custody backend, the production
configuration names no backend at all, and key operations stay unavailable.

go-xkms has no such backend at the pin (`v0.67.0-alpha`, commit `4a5fda98`):
`pkg/backend` holds `avr`, `awskms`, `azurekv`, `gcpkms`, `importtoken`,
`mocks`, `phone`, `pkcs11`, `software`, `tpm2` and `vault`, and
`pkg/enclaveprovider` seals memory and holds no keys. None of them is the
i.MX95 enclave (ELE) key store. `pkcs11` and `tpm2` are no stand-ins: the
board's key custody is the enclave's
(`docs/hsm-device-protocol/xkmsd-node.md`, R2), and neither is
configured here.

What the production file does:

- It serves the local socket `/run/xkms/xkms.sock`, and REST and gRPC on every
  interface. QUIC, MCP and metrics are off.
- TLS is on. A client must present a certificate that verifies against
  `/var/lib/xkms/storage/ca-bundle.pem`, never against the system roots.
  Authentication is on, and the rate limit is 60 requests per minute with a
  burst of 100.
- The barrier is sealed at start (`strategy: passphrase`): an operator
  initialises and unseals the node.

- It names no `default_backend`, no `backends:` entry and no `ca:` identity.
  The software and pkcs8 backends and the software CA keystore are only in
  `dev/xkmsd-dev.yaml`, which this recipe does not name, so the production
  image never carries it. `rng` is `software` in both files: that is the
  entropy source (the kernel's `getrandom`), not key custody.
- The real daemon refuses that file. Run on the binary built from the pin it
  logs `invalid configuration: invalid REST port: 0` and exits 1: the file
  names no listener ports and go-xkms takes none by default. Given ports (the
  smoke script sets them for loopback through `XKMS_SERVER_REST_PORT` and
  `XKMS_SERVER_GRPC_PORT`, and the address through `XKMS_SERVER_HOST`) it logs
  `Failed to load configuration` with the error `invalid configuration:
  default_backend must be specified` and exits 1; with a backend named but none
  enabled it says `at least one backend must be enabled`; with `pkcs11` or `tpm2` enabled and no library or device it
  says so and exits 1. It serves nothing, so no key operation is available.
- `xkmsd.service` keeps `Restart=on-failure` with `RestartSec=5s`, bounded by
  `StartLimitIntervalSec=300` and `StartLimitBurst=5` in `[Unit]`: until the
  enclave backend exists the daemon refuses to start, the unit is started at
  most five times in 300 seconds, and then it settles in the `failed` state
  instead of looping and flooding the journal. That is the fail-closed
  behaviour. `test/platform_image_xkmsd_test.sh` requires both limits, as
  positive numbers (0 or `infinity` would switch the bound off), and has a
  fixture for each way to lose it.
- **The unit ships disabled** (fail-safe). The recipe installs `xkmsd.service` with
  `SYSTEMD_AUTO_ENABLE:${PN} = "disable"`: no preset and no wants link enable
  it, so a production image does not start a daemon that can only refuse its
  configuration and restart every five seconds. The unit keeps
  `WantedBy=multi-user.target`, so the recipe can enable it with one line once
  the enclave backend exists. `test/platform_image_xkmsd_test.sh`
  requires `disable` and fails on `enable`, on the line removed (the systemd
  class then enables the unit), on a wants link and on a preset.

The unit runs the daemon as the `xkmsd` system user, with no capability, a
read-only file system apart from its state and runtime directories, a system
call filter (`@system-service` without `@privileged` and `@resources`) and only
the `AF_UNIX`, `AF_INET` and `AF_INET6` address families. Its state is the
persistent `xkms-state` partition, mounted on `/var/lib/xkms`.

Checks: `test/platform_image_xkmsd_test.sh` fails when an active line of the
production file, outside its `rng:` section, names `software` or `pkcs8`
(a `default_backend`, a `backends:` entry or a `keystore-type`), and when the
recipe names the development file. The smoke script starts the daemon on the
development file to reach the ready state, and checks the real daemon refuses
the production file for its missing key custody. It gives that run the board
CA from its scratch node and loopback ports, so no other setting is missing,
and the daemon must exit non-zero, serve no socket and log go-xkms's refusal
`invalid configuration: default_backend must be specified` as its JSON
`error`. Any other refusal (a missing CA, a port, a different message) fails
the check; the stubbed test has a fixture for each.

When go-xkms ships an enclave backend, the production file selects it, the
`ca:` section comes back with an enclave keystore, and the smoke script's
refusal check changes to a ready-state check on that file.

## The development profile

The debug image (`trusted-imx95-image-debug.bb`, never holding production
keys) runs xkmsd on software keys that xkmsd generates under `/var/lib/xkms` on
the device. `platform-image/recipes-security/xkmsd/trusted-imx95-xkmsd-dev_1.0.bb`
(package `trusted-imx95-xkmsd-dev`, which only the debug image installs)
holds it:

- `dev/xkmsd-dev.yaml` installed as `/etc/xkms/xkmsd-dev.yaml`, 0640
  root:xkmsd, as `xkmsd_git.bb` installs the production file;
- the drop-in `dev/50-xkmsd-dev.conf`, installed as
  `/usr/lib/systemd/system/xkmsd.service.d/50-xkmsd-dev.conf`, which clears
  `ExecStart=` and starts xkmsd on that file, after its provisioning step;
- the provisioning step `dev/xkmsd-dev-provision.sh`, installed as
  `/usr/libexec/xkmsd-dev-provision` (0755) and run by the drop-in's
  `ExecStartPre=` before every start. When `/var/lib/xkms/storage` does not
  exist it makes a PIN at `/var/lib/xkms/dev-so-pin` (0600, never printed or
  passed on a command line) and runs `xkmsd init` with it. When it holds a
  completed init, the step changes nothing, so a node keeps its CA and keys
  across restarts and xkmsd never sees a second init (which it refuses). A
  failed init removes the storage it created, and the next start provisions
  again.

  **An interrupted init is erased.** The step removes `/var/lib/xkms/storage`
  and provisions a new node when `/var/lib/xkms/dev-provision.pending` exists,
  or when `admin-cert.pem`, `admin-key.pem` or `ca-bundle.pem` in the storage
  directory is missing or empty. So deleting one of those three files on a
  working debug node loses that node's CA and keys at the next start. To start
  a debug node over, stop the unit and remove `/var/lib/xkms/storage`;
- the `multi-user.target.wants/xkmsd.service` link that enables the unit.

The node serves the local socket only: REST, gRPC, QUIC and MCP are off. It is
sealed after every start until an operator unseals it with the PIN in
`/var/lib/xkms/dev-so-pin`. The local socket answers no REST request. The
unseal tool of the xkms-board row (`docs/xkms-board/cli.md`) does not apply
to this node: it sends the unseal over REST on port 8443, which is off here. No
unseal command for a debug board is documented.

The profile changes neither `xkmsd_git.bb` nor `xkmsd.service`: the production package
ships the unit disabled and never names the development file. The development
recipe depends on the `xkmsd` package for the daemon, fetches only those three local
files and builds nothing. Its name does not start with `xkmsd`, so
`make hdp-boundary-check` B5 does not read it. B5 looks for a tagged go-xkms
release in every `xkmsd*` and `go-xkms*` recipe; a breach prints a notice and
does not fail the check. B6 of the same check holds the pin to
`public-surface/surfaces.lock`: a new go-xkms release changes the tag, `SRCREV`,
`PV` and the list in one commit.

Checks:

- `test/platform_image_xkmsd_test.sh` fails the development recipe when an
  active line holds a fetch entry that is not a local `file:` one, names go-xkms, `SRCREV`, the
  build script, `do_compile`, `do_configure` or `${bindir}`, inherits anything
  but `useradd`, or drops `RDEPENDS` on `xkmsd`. It fails when the debug image
  does not install `trusted-imx95-xkmsd-dev`, and when any other recipe,
  class, include or configuration file under `platform-image/` names it.
- The root file system audit (`docs/platform-image/rootfs-audit.md`, check h) requires
  the configuration, the enabled unit, the drop-in and an executable
  provisioning step with `--profile debug`, and fails a production rootfs that
  carries the development configuration or the provisioning step.

## What the smoke script checks

`make platform-image-xkmsd-smoke` builds the pinned go-xkms with the recipe's
build script and starts the daemon the debug image's way on an empty scratch
state directory: it reads `dev/50-xkmsd-dev.conf`, runs its `ExecStartPre=`
provisioning step and then its `ExecStart=`, the image paths mapped to the
scratch directory (a drop-in line it cannot map fails the run). The node must
reach its ready state. A second start over that state must leave it
byte-identical after the provisioning step and must keep the node's CA, keys
and PIN after the daemon runs again; a drop-in without the provisioning step
fails. The listener measurement starts its node the same way. Its offline
stubbed test is `test/platform_image_xkmsd_test.sh`, which runs in `make test`.

It needs the network, git, a Go toolchain that meets go-xkms's `go.mod`, a C
compiler, pkg-config, the libusb headers, curl and python3. It fails, never
skips, when one is missing, and it refuses to run as root, because a read-only
directory does not stop root.

| Variable | Default | Meaning |
| --- | --- | --- |
| `XKMSD_SMOKE_CACHE` | `${TMPDIR:-/tmp}/trusted-imx95-xkmsd-smoke-<uid>` | directory of the checkout and the Go caches, kept for the next run. **A directory whose mode is not 0700 is emptied**, so name one used for nothing else. One owned by another user is refused. |
| `XKMSD_SMOKE_REPO` | the recipe's `SRC_URI` | URL the pinned commit is fetched from |
| `XKMSD_SMOKE_REST_PORT` | 18643 | loopback REST port; the next port up is used for gRPC |
| `XKMSD_SMOKE_UNSEAL_WAIT` | 60 | seconds allowed for the sealed answer, and again for the unsealed node to be ready |
| `XKMSD_SMOKE_OFFLINE_UNITS` | unset | when set, the unit check reads the files instead of using `systemd-analyze` |

The image's daemon is built with go-xkms's server tags plus `noui`: no web
console is embedded, so the REST listener serves no `/ui/` (no SPEC row asks
for that endpoint). The build script (`xkmsd-build.sh`) holds the tag list, and
the test fails when `noui` is missing. Go accepts a tag no file uses, so the tag
alone proves nothing: the listener measurement's ui-absent step asks an
unsealed node, with the admin client certificate, for `/ui/` and requires the
404 status and body of a route that does not exist
([results](#runtime-results-on-v0670-alpha)).

The build stamps the daemon with `-X main.Version` and `-X main.GitCommit`, and
Go ignores a `-X` symbol the binary does not have. So the script reads the
built daemon's own `Version` and `Git Commit` fields and requires them to equal
`PV` and the full `SRCREV`; a missing, abbreviated or different value fails. The
stubbed test has a fixture for each (`FAKE_STAMP=wrongcommit`, `shortcommit`,
`nocommit`, `wrongversion`, `noversion`, `pvonly`).

Unit and mount (`xkmsd.service`, `var-lib-xkms.mount`): the script runs
`systemd-analyze verify` on both files, and `systemd-analyze condition` on the
two Assert lines of the service. Both Assert lines are required in the unit:

- `AssertPathIsMountPoint=/var/lib/xkms` makes the unit fail, not skip, when
  nothing is mounted on the state directory;
- `AssertPathIsReadWrite=/var/lib/xkms` makes it fail when the mount is
  read-only. It tests the mount's read-only flag, not directory permissions.

The script checks that `/` satisfies the mount-point assertion, that a plain
directory does not, and that a writable directory satisfies the read-write
assertion. When `systemd-analyze` is absent (some CI images), or
`XKMSD_SMOKE_OFFLINE_UNITS=1` is set, it falls back to reading the unit and the
mount file for the same lines (`RequiresMountsFor=`, `After=`, both Asserts,
and the mount's `What=` and `Where=`).

## The listener-posture measurement on a host

`make platform-image-xkmsd-netface` runs
[platform-image-xkmsd-netface.sh](../../scripts/platform-image-xkmsd-netface.sh)
([plan 24](../plans/24.md)). It builds the pinned xkmsd as the smoke test does,
starts it on `dev/xkmsd-dev.yaml` with REST and gRPC on the loopback address (in
a temp dir), initialises and unseals it, runs `scripts/xkms/burnin/netface.sh`
and `tlsposture.sh` against it through ssh and systemctl stand-ins, and checks
it still answers. It needs what the smoke script needs, and also openssl, `ss`,
`ip`, `setpriv`, and a host that lets a non-root user create a user namespace
(`unshare`). It is not in the offline CI tier. Its offline stubbed test is
`test/platform_image_xkmsd_netface_test.sh`, which runs in `make test`.

What a pass proves: the go-xkms commit the recipe pins, built with the recipe's own
build script and started on the development configuration, passes both burn-in
scripts unchanged. It owns no listener beyond its REST and gRPC ports, nothing
answers without a valid client certificate, plain HTTP gets no 2xx, the TLS
posture holds, and after the connection flood and the settle the daemon is the
same process, answers a TLS-verified `GET /health`, and its descriptors did not
grow past the limit.

What it does not prove: it is not the board. It measures development key
custody (software keys in files, never installed in the production image), on the
loopback address only, on the host's kernel. Board step 7 of
[board-validation.md](../hsm-device-protocol/board-validation.md) is the
measurement on the ports.

The daemon and both burn-in scripts run in a network, PID and mount namespace
of their own (unshare, as root of a new user namespace the caller owns; no
privilege on the host), so the listener inventory sees xkmsd's sockets and no
other service of the host. xkmsd runs there with every capability dropped.
Before anything is measured the node is initialised and unsealed with secrets
made at run time in the temp dir: it must answer as sealed (503, or 200 with
`"sealed": true`) before the unseal, accept the unseal with a 2xx, and within
one deadline answer `/health` 200 and `/v1/barrier/status` 200 with the admin
client certificate, reporting `"sealed": false`. As in the smoke check
([Stopping on SIGTERM](#stopping-on-sigterm)), a status body counts only when
it decodes as JSON to one object, with no key given twice, whose top-level
`sealed` is that boolean. A step short of that fails the run; no phase is a `SKIP`.
On that node `/ui/` must answer as a route that does not exist (404, same
body), then every `netface.sh` phase runs, the connection flood included, with
xkmsctl given the admin client certificate.

It uses the smoke script's cache and source variables, and these:

| Variable | Default | Meaning |
| --- | --- | --- |
| `XKMSD_NETFACE_REST_PORT` | 18443 | loopback REST port |
| `XKMSD_NETFACE_GRPC_PORT` | 19443 | loopback gRPC port |
| `XKMSD_NETFACE_UNSEAL_WAIT` | 60 | seconds allowed for the sealed answer, and again for the unsealed node to be ready |
| `XKMSD_NETFACE_ANSWER_TIMEOUT` | 10 | seconds allowed for the last `GET /health` |

`integration-test-platform-image` does not run it: no passing run against the
pinned daemon is recorded ([results](#runtime-results-on-v0670-alpha)). It goes
in once a run passes.

## Stopping on SIGTERM

A sealed node and an unsealed node stop differently. The smoke script
checks both, each on its exact log text, and
anything else fails it (it never skips):

- **Sealed** (the development config as it starts): SIGTERM after
  the ready line must end with status 0 and the line `Shutdown signal received
  before the server was up (sealed wait ended); exiting`, and without `Server
  shutdown complete`.
- **Unsealed**: a node of its own is initialised by the provisioning step
  (a PIN made at run time), given the client-CA file and unsealed over REST on the loopback address (the
  local socket answers no REST request). It must go from sealed to unsealed:
  `/v1/barrier/status` answers 503 (or 200 with `"sealed": true`) before the
  unseal, the unseal POST answers 2xx, and within one deadline `/health` answers
  200 and `/v1/barrier/status` 200 with `"sealed": false` for the admin client
  certificate. A status body counts only when it decodes as JSON (`python3 -I`)
  to one object, with no key given twice, whose top-level `sealed` is that
  boolean: a truncated or invalid body, an array, a `"sealed"` that is a string
  or a number, or one nested under another key is not a sealed or an unsealed
  answer, and the failure names why. A status that is not ready yet is asked
  again (`/health` answers as soon as the barrier opens, while the server
  behind it is still provisioning; a SIGTERM then ends with status 1). The deadline is hard: no
  request starts after it and none runs past it, and a node not ready by then
  fails with the last request's result, made over the server CA bundle;
  nothing is asked again after it. SIGTERM must then end with
  status 0 and `Server shutdown complete`, and without the sealed-wait line.

A node that the signal kills (status 143, no line) fails the check. The stubbed test has a fixture for
each passing stop and for each failure: the signal killing the daemon, status
0 with no line, the right line with a non-zero status, other words for the
sealed wait, `Server shutdown complete` from a sealed node, a node the unseal
leaves sealed, a node that starts unsealed, an unseal answered with an error, a
status that answers `"sealed": true` after the unseal, and a status that is
never ready before the deadline (a status ready after a few tries passes),
status bodies that are truncated, invalid JSON, an array, nested, carry
`sealed` as a string or a number, or repeat a key (after the unseal each of
them, before it all but the array and the number), and
a node that hangs after the unseal, whose connection log must show no request
after the deadline. Its
TLS fixture verifies the admin client certificate: a request without it gets
401, and the test fails when the request helpers stop sending it.

A failed stop does not hide the two checks that follow it. The script records
the failure, prints it as a `FAIL` line naming the sealed or unsealed stop, and
still runs the production-config refusal and the read-only-state refusal, each
of which prints its own `ok` or fails the script at once. It exits non-zero
after them with the stop failure named.

## Runtime results on v0.67.0-alpha

The pinned commit (`4a5fda98`), built with the recipe's build script, on a
development host:

- The smoke script's steps passed: the fetch and build, the version and commit
  stamp, the unit and mount check, the ready state on the development config,
  the sealed and the unsealed SIGTERM stop above, the production-config refusal
  and the read-only-state refusal.
- `/ui/`: on an initialised, unsealed node with the admin client certificate,
  the `noui` build answers `/ui/` with 404 and the same body as a route that
  does not exist, while `/health` answers 200 and `/v1/barrier/status` 200. A
  build without `noui` answers `/ui/` with 200 and the console page. The
  listener measurement's ui-absent step checks this on every run, on the node
  it initialised and unsealed before the burn-in, and fails on a served
  console, on a node left sealed (503 on every route) and on a 404 whose body
  is not the unknown route's.
- No inventory, flood or TLS-posture result of `make platform-image-xkmsd-netface`
  is recorded for this pin. The `/ui/` result above was taken by hand on an
  initialised, unsealed node. The inventory is expected to fail on the HTTP/3 listener below until
  go-xkms settles what that listener is.
- **Finding, HTTP/3:** xkmsd never passes its `protocols.quic` key to the
  embedded node, and the node opens an HTTP/3 (UDP) listener on the REST port
  whenever REST is on, with no key to turn it off. The production configuration
  turns REST on and sets `quic: false`, so a daemon that accepts it would still
  own a UDP socket on the REST port. The netface inventory allows only the REST
  and gRPC TCP ports and fails on that socket; the UDP listener is not added to
  any allow list. This is an open question for go-xkms.

## The on-target check

`scripts/platform-image-xkmsd-target-check.sh` is the on-target check of the
deployed unit and its state on a booted image. No run on a board is recorded.
Its stubbed test,
`test/platform_image_xkmsd_target_check_test.sh` (in `make test`), answers the
script's ssh calls from fixtures, with one failing fixture for each property
below, and runs no board and no network.

Run it with `XKMSD_TARGET_HOST=<ssh destination> make platform-image-xkmsd-target-check`.
There is no default host: the script and the make target refuse without the
variable, and the repository names no host. The ssh user must be root;
`XKMSD_TARGET_SSH_OPTS` adds ssh options. It fails closed: each of these
that does not hold prints a `FAIL` line and the script exits 1. When all hold it
prints `xkmsd-target-check: all passed` and exits 0. A missing or malformed
`XKMSD_TARGET_HOST` exits 2. Through `make`, every failure exits 2.

1. **The unit and its sandbox.** `systemctl show xkmsd.service` reports the
   unit `active` and `running` with a main process, `User=xkmsd` and
   `Group=xkmsd`, and the effective sandbox of the unit: `NoNewPrivileges`,
   `PrivateTmp`, `ProtectSystem=strict`, `ProtectHome`, `ProtectProc=invisible`,
   the `ProtectKernel*`, `ProtectClock` and `ProtectControlGroups` switches,
   `RestrictNamespaces`, `RestrictRealtime`, `RestrictSUIDSGID`,
   `LockPersonality`, an empty `CapabilityBoundingSet` and `UMask=0077`. The
   system call filter is checked in step 2; the address families are not checked. A
   property that is missing from the output fails, it is not assumed.
2. **The main process as the kernel sees it.** `/proc/<pid>/status` shows the
   uid and gid of the image's `xkmsd` user in all four fields (not 0), no
   capability in any set, `NoNewPrivs: 1` and `Seccomp: 2`. This is what the
   smoke script cannot show: it runs the daemon as the build user, outside the
   sandbox.
3. **The state directory is the persistent state mount.** `findmnt` says
   `/var/lib/xkms` is a mount point of ext4 labelled `xkms-state`, read-write,
   `nosuid,nodev,noexec`; `var-lib-xkms.mount` is active with the `What=` and
   `Where=` of the image layout; and the directory is owned by `xkmsd`, mode
   0750.
4. **The daemon refuses to start on a read-only state mount.** The script stops
   the unit, remounts `/var/lib/xkms` read-only, starts the unit and requires
   the start to fail and the unit not to be active (the unit's
   `AssertPathIsReadWrite=`), then remounts read-write and starts the unit
   again. Both restores must succeed, or the script fails; when the read-write
   remount fails it says to restore it by hand. A remount the kernel refused fails the check; it does not pass
   it. This step changes the board for a moment, so it runs only when steps 1 to
   3 passed.

**Expected result on a production image.** The unit ships disabled
([Key custody](#key-custody)), and the daemon refuses the production
configuration if it is started. Step 1 requires the unit to be active, so the
script fails on such an image. That is a true report, not a script fault: the
unit is not serving. A run that passes on a production image needs a
configuration the daemon accepts, with the enclave backend, and the unit
enabled.

The debug image enables the unit on the development configuration. The script
does not look at which configuration the daemon runs on, so a pass there says
nothing about production key custody.

## Checks of the whole image on a board

`make platform-image-target-check` checks what this script does not: that the
root file system is mounted read-only and that `xkms-state` and `tee-data` are the
only writable block mounts. It also checks `xkmsd.service` against
`SYSTEMD_AUTO_ENABLE` in `xkmsd_git.bb`: with `disable`, as today, the unit must
be installed, not enabled and not active, so this check fails on the debug
image, which enables it. With `enable` it runs the on-target check above. Two
more checks run only when asked for: with
`ARGS=--bounded-restart`, that a failing unit stops at its start limit; with
`ARGS="--persist write"`, a reboot, then `ARGS="--persist verify"`, that state
survives a reboot. `docs/platform-image/board-boot.md`, "The on-target
check", describes it. No run on a board is recorded. Off the board, the start limit, the
read-only root and the partition layout are checked in the recipes and unit
files only.

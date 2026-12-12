# Platform image: how xkmsd is packaged and checked

Every setting here is a provisional default, pending the owner's answer on #14.
xkmsd is go-xkms's daemon; this repository only packages it (SPEC.md,
Boundaries). Files: `platform-image/recipes-security/xkmsd/` (recipe, unit, mount
and config), `scripts/platform-image-xkmsd-smoke.sh` and
`scripts/platform-image-xkmsd-target-check.sh` (the on-target check, §The
on-target check).

## Key custody: which case applied

The production configuration (`files/xkmsd.yaml`, installed as
`/etc/xkms/xkmsd.yaml`) must not keep keys in files on the state partition,
where root can read them. The order was: use the enclave key-custody backend if
go-xkms at the pin has one; if it has none, leave key operations unavailable
until the enclave is provisioned.

Approved by the owner, 2026-11-25: the production configuration drops software key custody, and key
operations fail closed until the enclave is provisioned.

**Case that applied: go-xkms has no enclave key-custody backend at the pin
(`v0.64.2-alpha`, commit `9f040cea`), so production fails closed.** Read in the
checkout at the pin: `pkg/backend` holds `avr`, `awskms`, `azurekv`, `gcpkms`,
`importtoken`, `mocks`, `phone`, `pkcs11`, `software`, `tpm2` and `vault`;
`pkg/enclaveprovider` is go-enclave memory sealing, not a key backend. None of
them is the i.MX95 enclave (ELE) key store. `pkcs11` and `tpm2` are not claimed
as stand-ins: the board's key custody is the enclave's (hsm-device-protocol
R2), and neither is configured here.

What the production file does:

- It names no `default_backend`, no `backends:` entry and no `ca:` identity.
  The software and pkcs8 backends and the software CA keystore moved to
  `platform-image/recipes-security/xkmsd/dev/xkmsd-dev.yaml`, which the recipe
  does not name in `SRC_URI`, `do_install` or `FILES`, so the production image
  never carries it (only the debug image does, §The development profile). `rng` stays `software` in both: that is the entropy source
  (the kernel's `getrandom`), not key custody.
- The real daemon refuses that file. Run on the binary built from the pin it
  logs `Failed to load configuration ... default_backend must be specified` and
  exits 1; with a backend named but none enabled it says `at least one backend
  must be enabled`; with `pkcs11` or `tpm2` enabled and no library or device it
  says so and exits 1. It serves nothing, so no key operation is available.
- `xkmsd.service` keeps `Restart=on-failure` with `RestartSec=5s`, bounded by
  `StartLimitIntervalSec=300` and `StartLimitBurst=5` in `[Unit]`: until the
  enclave backend exists the daemon refuses to start, the unit is restarted at
  most five times in 300 seconds, and then it settles in the `failed` state
  instead of looping and flooding the journal. That is the fail-closed
  behaviour. `test/platform_image_xkmsd_test.sh` requires both limits, as
  positive numbers (0 or `infinity` would switch the bound off), and has a
  fixture for each way to lose it.
- **The unit ships disabled** (fail-safe). The recipe installs `xkmsd.service` with
  `SYSTEMD_AUTO_ENABLE:${PN} = "disable"`: no preset and no wants link enable
  it, so a production image does not start a daemon that can only refuse its
  configuration and restart every five seconds. The unit keeps
  `WantedBy=multi-user.target`, so the image-build row enables it with one
  line once the enclave backend exists. `test/platform_image_xkmsd_test.sh`
  requires `disable` and fails on `enable`, on the line removed (the systemd
  class then enables the unit), on a wants link and on a preset.

Checks: `test/platform_image_xkmsd_test.sh` fails when an active line of the
production file, outside its `rng:` section, names `software` or `pkcs8`
(a `default_backend`, a `backends:` entry or a `keystore-type`), and when the
recipe names the development file. The smoke script starts the daemon on the
development file to reach the ready state, and checks the real daemon refuses
the production file: it must exit non-zero and serve no socket.

When go-xkms ships an enclave backend, the production file selects it, the
`ca:` section comes back with an enclave keystore, and the smoke script's
refusal check changes to a ready-state check on that file.

## The development profile

The debug image's development xkmsd profile (development keys only) is
accepted (owner decision 1881, queue item IM-1: plan 204 question 8 answered
yes).

The debug image (`trusted-imx95-image-debug.bb`, never holding production
keys) runs xkmsd on software keys that xkmsd generates under `/var/lib/xkms` on
the device. `platform-image/recipes-security/xkmsd/trusted-imx95-xkmsd-dev_1.0.bb`
(package `trusted-imx95-xkmsd-dev`, which only the debug image installs)
holds it:

- `dev/xkmsd-dev.yaml` installed as `/etc/xkms/xkmsd-dev.yaml`, 0640
  root:xkmsd, as `xkmsd_git.bb` installs the production file;
- the drop-in `dev/50-xkmsd-dev.conf`, installed as
  `/usr/lib/systemd/system/xkmsd.service.d/50-xkmsd-dev.conf`, which clears
  `ExecStart=` and starts xkmsd on that file;
- the `multi-user.target.wants/xkmsd.service` link that enables the unit.

`xkmsd_git.bb` and `xkmsd.service` are unchanged: the production package still
ships the unit disabled and never names the development file. The recipe
depends on the `xkmsd` package for the daemon, fetches only those two local
files and builds nothing. Its name does not start with `xkmsd`, so
`make hdp-boundary-check` B5, which requires a tagged go-xkms release in every
`xkmsd*` and `go-xkms*` recipe, does not read it; B5 is unchanged for every
recipe that fetches or builds xkmsd. B6 of the same check holds the pin to
`public-surface/surfaces.lock`: a new go-xkms release changes the tag, `SRCREV`,
`PV` and the list in one commit.

Checks:

- `test/platform_image_xkmsd_test.sh` fails the development recipe when an
  active line holds a fetch entry that is not a local `file:` one, names go-xkms, `SRCREV`, the
  build script, `do_compile`, `do_configure` or `${bindir}`, inherits anything
  but `useradd`, or drops `RDEPENDS` on `xkmsd`. It fails when the debug image
  does not install `trusted-imx95-xkmsd-dev`, and when any other recipe,
  class, include or configuration file under `platform-image/` names it.
- The rootfs audit (docs/platform-image/rootfs-audit.md, check h) requires
  the configuration, the enabled unit and the drop-in with
  `--profile debug`, and fails a production rootfs that carries the
  development configuration.

## What the smoke script checks

`make platform-image-xkmsd-smoke` builds the pinned go-xkms with the recipe's
build script and starts the daemon on a scratch state directory. Its offline
stubbed test is `test/platform_image_xkmsd_test.sh`, which runs in `make test`.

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
(slice S4 of [plan 24](../plans/24.md)). Its Makefile help: build the pinned
xkmsd as the smoke test does, start it on `dev/xkmsd-dev.yaml` with REST and
gRPC on the loopback address (temp dir), run `scripts/xkms/burnin/netface.sh`
and `tlsposture.sh` against it through ssh and systemctl stand-ins, and check
it still answers. It needs network, Go, gcc and libusb headers, so it is not in
the offline CI tier. Its offline stubbed test is
`test/platform_image_xkmsd_netface_test.sh`, which runs in `make test`.

What it proves: the go-xkms commit the recipe pins, built with the recipe's own
build script and started on the development configuration, passes both burn-in
scripts unchanged. It owns no listener beyond its REST and gRPC ports, nothing
answers without a valid client certificate, plain HTTP gets no 2xx, the TLS
posture holds, and after the connection flood and the settle the daemon is the
same process, answers a TLS-verified `GET /health`, and its descriptors did not
grow past the limit.

What it does not prove: it is not the board. It measures development key
custody (software keys in files, never installed in the image), on the
loopback address only, on the host's kernel. Board step 7 of
[board-validation.md](../hsm-device-protocol/board-validation.md) is the
measurement on the ports.

The daemon and both burn-in scripts run in a network, PID and mount namespace
of their own (unshare, as root of a new user namespace the caller owns; no
privilege on the host), so the listener inventory sees xkmsd's sockets and no
other service of the host. xkmsd runs there with every capability dropped.
Phases that need an initialised, unsealed node and an admin client certificate
run only when the node could be brought there with secrets made at run time;
otherwise the summary prints them as `SKIP`, never as a pass.

`integration-test-platform-image` does not run it (deviation (a) of plan 24,
tracked in #521): at the pinned go-xkms commit the sealed node answers
503/Unimplemented where `netface.sh` expects 401/403. It goes back in once a
node initialised and unsealed for the run, or a `netface.sh` change for a sealed
node, makes it green. This page records no passing run against the pinned
daemon.

## Stopping on SIGTERM: an upstream question for go-xkms

The smoke script accepts a stop only when the daemon exits with status 0 **and**
logs `Server shutdown complete`. A status of 143 (the signal killed the process),
any other non-zero status, or status 0 with no such line fails the script; it
never skips. The string is in the binary built from the pin. The stubbed test
has a fixture for each of the three failures (`FAKE_DAEMON=sigterm-die`,
`sigterm-nonzero`, `sigterm-silent`).

What the real daemon does at the pin, run on the development config with the
barrier sealed (how it starts, §Key custody), SIGTERM sent after the ready line,
three seconds or immediately after it: it exits with status 143 and logs
nothing after `barrier sealed; sealed-window listener up, waiting for unseal`.
So **the real smoke run fails at this step** until go-xkms changes, or answers
that a sealed node should exit this way. This repository keeps the check
fail-closed rather than accept 143.

A failed stop does not hide the two checks that follow it. The script records
the failure, prints it as a `FAIL` line, and still runs the production-config
refusal and the read-only-state refusal, each of which prints its own `ok` or
fails the script at once. It exits non-zero after them with the stop failure
named. So against the pinned daemon a run reports the SIGTERM `FAIL`, the two
`ok` refusal lines, and then fails. The stubbed test has the three stop fixtures
assert both `ok` lines and a non-zero exit.

Upstream question for go-xkms: does xkmsd handle SIGTERM with a clean shutdown
(exit 0 and `Server shutdown complete`) when the barrier is still sealed, or
only after an unseal? `xkmsd.service` stops the daemon with SIGTERM, so a
sealed node that dies by the signal reports a failed stop to systemd.

## The on-target check

`scripts/platform-image-xkmsd-target-check.sh` is the on-target check of the
deployed unit and its state. It is to be run once an image is built and booted;
nothing here has run it on a board. Its stubbed test,
`test/platform_image_xkmsd_target_check_test.sh` (in `make test`), answers the
script's ssh calls from fixtures, with one failing fixture for each property
below, and runs no board and no network.

Run it with `XKMSD_TARGET_HOST=<ssh destination> make platform-image-xkmsd-target-check`.
There is no default host: the script and the make target refuse without the
variable, and the repository names no host. The ssh user must be root;
`XKMSD_TARGET_SSH_OPTS` adds ssh options. It fails closed: each of these
that does not hold prints a `FAIL` line and the script exits non-zero.

1. **The unit and its sandbox.** `systemctl show xkmsd.service` reports the
   unit `active` and `running` with a main process, `User=xkmsd` and
   `Group=xkmsd`, and the effective sandbox of the unit: `NoNewPrivileges`,
   `PrivateTmp`, `ProtectSystem=strict`, `ProtectHome`, `ProtectProc=invisible`,
   the `ProtectKernel*`, `ProtectClock` and `ProtectControlGroups` switches,
   `RestrictNamespaces`, `RestrictRealtime`, `RestrictSUIDSGID`,
   `LockPersonality`, an empty `CapabilityBoundingSet` and `UMask=0077`. A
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
   again. Both restores must succeed, or the script fails and says to restore the
   board by hand. A remount the kernel refused fails the check; it does not pass
   it. This step changes the board for a moment, so it runs only when steps 1 to
   3 passed.

**Expected result on a production image today.** The unit ships disabled
(§Key custody), and the production configuration names no key custody, so the
real daemon would refuse it if started. Step 1 requires the unit to be active,
so the script fails closed on such an image, at its first line. That is a true
report, not a script fault: the unit is not serving. A run that passes needs
the image-build row: a configuration the daemon accepts (the enclave backend,
once go-xkms has one) and the unit enabled. Until then the script is checked
against its stubs only.

**The bounded-restart guard.** The image-wide script
`scripts/platform-image-target-check.sh --bounded-restart` starts
`xkmsd.service` once, on a disabled unit. Before it starts anything it reads,
over ssh, the configuration file the unit's `ExecStart` names. It starts nothing
and prints a `FAIL` when that file sets key custody (`default_backend`,
`backends`, `ca` or a `keystore` key), cannot be read, or has a line the shipped
`files/xkmsd.yaml` does not write, or when the unit's `ExecStart` or environment
could supply another file. The reason is that repeated starts against a key-store
backend may consume one-time-programmable counters
([board-boot.md](board-boot.md), "The on-target check").

**Open work: re-check before an EdgeLock key-store pin.** The guard refuses a
key-custody configuration, so a production configuration that selects the
EdgeLock backend cannot be given the bounded-restart run as it stands. Before a
go-xkms with an EdgeLock key-store backend is pinned in the xkmsd recipe,
`--bounded-restart` and its guard must be re-checked against that backend: what
the daemon does at a start that fails, and whether any start touches the
counters. That re-check has not been done; go-xkms has no such backend at the
current pin.

## Decisions

- (a) **Key custody.** The production configuration drops software key custody,
  and key operations fail closed until the enclave is provisioned: approved by
  the owner, 2026-11-25. §Key custody
  describes what the file does.
- (b) **Reboot persistence test deferred.** The check that state under
  `/var/lib/xkms` survives a reboot (write a marker, reboot, read the marker and
  the mount) is deferred to the image-build row: approved by the owner, 2026-11-25. Nothing here boots an image or
  reboots a board.

## Deferred to the image-build row

This row builds no image and boots nothing, so two on-target checks are
deferred to the image-build row and are not acceptance checks of this row:

- **Read-only root mount.** That the booted root filesystem is mounted
  read-only (`read-only-rootfs` in the image recipe) and that `xkms-state` is
  the only writable persistent mount. This row checks the recipe and the wic
  layout statically only.
- **Reboot persistence.** That state under `/var/lib/xkms` survives a reboot,
  as (b) above.

The image-build row also enables `xkmsd.service` once the enclave backend
exists, runs the on-target check above, and confirms there that the bounded
restart (`StartLimitBurst=5` in 300 seconds) takes the unit to `failed` on a
production config that fails closed. That bound is checked statically only
until the re-check described under "Open work" above has been done.

# Test plan: `xkms-board`

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

What is tested, where, and what no test covers. "CI" is the coverage job, which runs every `test/*_test.sh`.
`make integration-test-xkms-board` runs this row's tests together on a host, without a board, and stops at the first
failure. No step burns a fuse, changes the life cycle, or writes RPMB or an eMMC boot partition.

## On the host and in CI

All of these run in the coverage job. The board, ssh and the network are stand-ins.

| What | Test |
|---|---|
| Build: toolchain pin, environment, clean checkout | `test/xkms_board_tools_build_test.sh` |
| The check of a built binary, on synthetic ELF files | `test/xkmsd_build_check_test.sh` |
| Deploy: success path, CA, sealed service, passphrase file, transfers | `test/xkms_board_tools_deploy_test.sh` |
| Deploy: what listens on the port | `test/xkms_board_tools_deploy_probe_test.sh` |
| Rollback byte for byte, refused staging, links, pruning | `test/xkms_board_tools_deploy_rollback_test.sh` |
| Deploy interrupted by Ctrl-C, a lost terminal or TERM at each stage: the restore, the exit code, no second restore; a rollback that finishes | `test/xkms_board_tools_deploy_interrupt_test.sh` |
| Unsealing after each restart; the barrier status | `test/xkms_board_tools_unseal_test.sh` |
| Upgrade: one commit, unknown version, manifest | `test/xkms_upgrade_test.sh` |
| Rescue: the real request handler on plain files, authentication, rehearsal mode | `test/board_rescue_test.sh` |
| Rescue: time limits, network interface, check of the dumps before any ssh | `test/board_rescue_limits_test.sh` |
| No access to fuses, the life cycle, RPMB or enclave key import in the board scripts | `test/xkms_board_scope_test.sh` |
| Burn-in scripts and suite order | `test/xkms_board_tools_burnin_test.sh`, `test/xkms_board_tools_suite_test.sh` |
| Burn-in: the private test keys are removed after a normal end, a failure or an interruption; a file already there under such a name is kept; an interrupted soak or suite stops | `test/xkms_board_tools_burnin_keys_test.sh` |
| The client that runs `xkmsctl` on the board | `test/xkms_burnin_ctl_test.sh` |
| Burn-in: network and TLS probes, against fake listeners | `test/xkms_burnin_netface_test.sh`, `test/xkms_burnin_tls_test.sh` |
| The burn-in record | `test/xkms_burnin_record_test.sh` |

The scope test is a text scan of the executable files under `scripts/xkms/` and `scripts/board-rescue/` and of
`scripts/xkmsd-build-check.py`. It does not look for boot-partition writes: a full restore makes them on purpose.

## On a build host

The platform image builds its own `xkmsd` with its recipe. The deploy installs a binary built on a host, which these
checks cover:

| What | How | In CI |
|---|---|---|
| Two builds of a real commit give the same bytes | `scripts/xkms/xkmsd-build.sh --repro <commit>`, then `python3 scripts/xkmsd-build-check.py --repro <dir>` (step H1) | no: needs the go-xkms source |
| Each result is a static arm64 binary of the named commit | `python3 scripts/xkmsd-build-check.py` on each build's directory | on synthetic files only |

## On the board

The commands, and how to put the board back, are in [board-run.md](board-run.md).

| Step | What it shows | Expected result | What it leaves on the board |
|---|---|---|---|
| B1 | The board is fit: dry run, barrier status, `kexec` and `/boot/Image` present. The dry run contacts nothing and measures no free space | the status is printed, both files are there | nothing |
| B2 | A deploy | exit 0; `xkmsd` healthy and unsealed | the new binary and one backup. The configuration and the key store are backed up, not replaced |
| B3 | The automatic rollback, by a deploy to a port nothing listens on | exit 1, with `restored, but the old build is unhealthy too`; binary, configuration and key store equal the backup | one more backup; `xkmsd` may be sealed |
| B4 | The rollback by hand, then B2 again | the named backup is restored | **every key and setting made since that backup is erased**; the rollback takes no backup first |
| B5 | The burn-in suite with `--destructive` | `make xkms-board-record-check` passes on the record | the `bi-*` test keys; a filler file for a short time; one hard reboot |
| B6 | The rescue boot, reading only | exit 1, because the user area is in use and differs; both boot partitions must match the backup. Judge the line of each device | no write; one reboot; `xkmsd` is sealed |
| B7 | The rescue write path, as a rehearsal | the hashes and `force_ro` of both boot partitions are equal before and after | writes RAM only; one reboot; `xkmsd` is sealed |

The suite of B5 runs in this order: functional, concurrency, durability, restart under load, soak, full disk, power
loss. The last two run only with `--destructive`. It stops after a script that reports a critical failure and goes on
after any other failure. Every write that `xkmsd` acknowledged must survive.

A full restore of the eMMC is not a test step. It overwrites the user area and both boot partitions and needs the
owner's approval.

## Not covered by a test

- No record of the board steps is in the repository. Until there is one, the real kernel's kexec and the watchdog's
  reset are unproven.
- The network and TLS probes of the burn-in are not part of the suite of B5; they are run separately.
- The power-loss step reboots the board by software. It does not cut the power and does not test the eMMC's own write
  cache.
- A write of the real eMMC by the rescue system: the host test uses files, and B7 uses RAM.
- `xkmsd`'s own behaviour is tested in go-xkms; here only its version, health and TLS, and the burn-in's operations,
  are checked.

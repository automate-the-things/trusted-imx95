# Test plan: `ftpm`

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

What is tested, where, and what no test covers. "Coverage" is the CI jobs that share out every
`test/*_test.sh` (`make coverage`); "integration" is the CI job that runs `test/integration/*_test.sh`. No step writes a
fuse, programs the RPMB key, changes the life cycle or writes the board's eMMC.

## On the host and in CI

`make integration-test-ftpm` runs the two integration files. Run any other file directly.

| What | Test | CI |
|---|---|---|
| The selection of the NV storage: one resolver, refusals | `test/ftpm_nv_select_test.sh` | coverage |
| Pins, NV storage flags, tools of the debug image; the storage comparison between OP-TEE and the trusted application, run as a function | `test/platform_image_ftpm_test.sh` | coverage |
| The line that states the NV level, for each selection | `test/platform_image_ftpm_nv_level_test.sh` | coverage |
| EK creation against a TPM double: refused values, existing key, read-back, recipe values | `test/platform_image_ftpm_ek_test.sh` | coverage |
| The EK in the provisioning evidence is the one the first boot created, and a second boot keeps it, on a TPM double | `test/integration/ftpm_ek_test.sh` | integration |
| OP-TEE's hardening options, and the check of the generated `conf.mk`, run as a function | `test/platform_image_optee_flags_test.sh` | coverage |
| The parse of both storage selections, and a disagreement between recipes, with a stand-in for bitbake | `test/platform_image_parse_test.sh` | coverage |
| Each capture check: pass, fail, unknown, on synthetic captures | `test/ftpm_capture_check_test.sh` | coverage |
| `make ftpm-capture-check` from end to end, on synthetic captures | `test/integration/ftpm_capture_test.sh` | integration |

## In the image build

| What | How | In CI |
|---|---|---|
| Each storage selection parses | on a build host, `make platform-image-parse` for `reefs` and `TRUSTED_IMX95_FTPM_NV=rpmb make platform-image-parse` for `rpmb`; one run parses one selection. Each ends `platform-image-parse: OK` and prints its NV level | no |
| OP-TEE and the trusted application use the same storage | `trusted_imx95_ftpm_nv_match` in `optee-os_%.bbappend` stops the build before the compile | the function only; the real build is not in CI |
| The generated `conf.mk` has the listed options | `trusted_imx95_optee_conf_check` in `optee-ftpm-flags.inc` stops the build after the compile | the function only; the real build is not in CI |
| BL31 and OP-TEE build twice to the same bytes | `make secure-world` | the secure-world job: on each push to `main`, in the merge queue, on a schedule, by hand, and on a pull request that changes a listed input. While the merge queue is off, the `ci:full` label also selects it |

## On the board

The steps are [Board run](README.md#board-run) and the plan's
[Steps that need the board](../plans/378.md#steps-that-need-the-board). No run has taken place.

Before the run:

- Only the `reefs` debug image is booted, from a microSD card or by serial download into RAM. The `rpmb` build is never
  booted on the board.
- **The run waits (open).** The boot-container documentation must first state that starting this build's unsigned
  `imx-boot` on a board in its open life cycle changes no fuse word. It does not state that yet
  ([secure-boot-test-plan.md](../boot-container/secure-boot-test-plan.md#8-not-covered-by-a-test)).
- **The command that reads the fuse words is not recorded yet (open).** Without it `fuses-unchanged` stays UNKNOWN, and
  the check cannot exit 0.

The run:

1. Read the fuse words (`fuses-before.txt`), then boot. The first boot creates the EK in the fTPM's NV storage, on the
   card's `tee-data` partition.
2. Capture the files that [Checking a capture](README.md#checking-a-capture) lists. The commands only read.
3. Read the EK (`ek-before.pub`), reboot, read it again (`ek-after.pub`). Read the fuse words again
   (`fuses-after.txt`).
4. On the host, at the commit the image was built from, run
   `python3 scripts/secure-world-bootlog-check.py --log boot.log --runtime runtime.txt` and
   `make ftpm-capture-check FTPM_CAPTURE=<dir>`.

The capture holds the device's EK and fuse words. It is never committed.

| Check | Question |
|---|---|
| `tpm-identity`, `firmware-version` | Is it this firmware TPM, at the pinned version? |
| `sha256-bank` | Is the SHA-256 bank there? |
| `ek-stable` | Is the public key at the handle the same before and after the reboot? |
| `device-node`, `tpm-target` | Does Linux have the device, and did the units that wait for it start? |
| `pcr-unextended` | Are PCRs 0 to 16 at reset, as expected of an image built with the event log off? The log is on now, and no image with it has run on a board; such an image is checked with `FTPM_MEASURED_BOOT=on`, where `pcr-measured` takes its place: is at least one of them extended? |
| `fuses-unchanged` | Are the fuse words the same before and after? |
| `nv-protection` | Does the image state the NV level that `FTPM_NV` expects (`reefs` when unset)? It is the image's own statement, not an appraised result |
| `measured-boot-level` | Does the image state the measured boot level that `FTPM_MEASURED_BOOT` expects (`off` when unset)? Not printed when `off` is expected and the capture has no `measured-boot-level.txt` |

Any other missing input is UNKNOWN, not a pass. `scripts/ftpm-capture-check.py` exits 0 only when every check passes,
1 on any FAIL or UNKNOWN, and 2 on wrong usage.

## Not covered by a test

- The order of the units at boot, and the EK unit in place: the tests run the script and read the unit. The board run
  covers it, and has not been made.
- An image built with `rpmb`, and RPMB at run time: only the parse and the option checks exist.
- The TPM's trusted application with real TPM commands: the tests use a double.
- Provisioning on the board. `make integration-test-device-lifecycle` runs it on doubles; go-xkms tests its own side.

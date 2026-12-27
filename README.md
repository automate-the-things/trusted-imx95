# trusted-imx95

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

trusted-imx95 is the device repository for the NXP FRDM-IMX95-PRO board. It holds the board's firmware configuration,
its secure world, its secure key handling and its Linux image.

You can build and test the repository without a board. Start with the [quick start](#quick-start).

## Status

| Area | Works | Does not work yet |
|---|---|---|
| Boot container | Signing and verifying a container with throwaway test keys, and signing through an external signer, tested with test keys | No container has been signed for a real device or booted on a closed one |
| System Manager | Reproducible build of the patched firmware image | Nothing is flashed or signed; the board steps have not been run |
| Secure world | Reproducible build of TF-A and OP-TEE | Nothing from this build has run on the board |
| Firmware TPM | The OP-TEE trusted application and the kernel driver are built | Nothing has run on the board, and the default storage has no rollback protection |
| Linux image | Production and debug images build, and two builds are identical | The image has not booted on a board, so the checks on a booted board have not been run |
| xkmsd on the board | Build, deploy, rollback, rescue and the burn-in suite are in the tree | The burn-in run on the board |
| Secure key handling | The enclave library build and the offline checks | The board steps have not been run |
| Self-defence | The Cortex-A55 tamper detector and the measurement-only IMA log are built | The parts that face the Cortex-M7 are blocked |

[ROADMAP.md](ROADMAP.md) has the detail for each feature.

## What belongs here

- **This repository** builds the System Manager configuration, the secure world (TF-A and OP-TEE), the signed boot
  container and the Linux image.
- **go-xkms** defines the device's wire protocol. Its server, `xkmsd`, runs on the board's Linux side.
- **go-trusted-platform** is to provision, enroll and attest the device and run its zero-trust operations. Nothing
  attests the board until the features `ftpm` and `device-lifecycle` ship.
- **trusted-firmware**, or a `trusted-firmware-xxx` variant, holds the other HSM devices.

## Safety

No make target, script or workflow in this repository writes a fuse or closes a device. The test
[test/no_lifecycle_close_test.sh](test/no_lifecycle_close_test.sh) searches the tree for the known commands that do
either, and fails if one is added.

These steps cannot be undone, so they need the owner's approval and are not scripted here:

- writing any fuse, including the SRK hash
- closing the device or changing its life cycle
- programming the RPMB key
- permanent rework of the board

Some commands do change things you own:

- `make platform-image-write-sd` overwrites the removable medium you name.
- The deploy and burn-in scripts of [xkms-board](docs/xkms-board/README.md) change the board you name.
- The [board rescue](scripts/board-rescue/README.md) script stops xkmsd and reboots the board in every mode. A restore
  rewrites the board's eMMC.
- `make platform-image-xkmsd-target-check` stops and starts xkmsd on the board you name, and mounts its state partition
  read-only for a moment. `make platform-image-target-check` runs that check when the image enables xkmsd. Its options
  `--bounded-restart` and `--persist` start xkmsd and write test files. See the
  [command reference](docs/platform-image/cli.md).

Read the linked guide before you run a command that takes a device or an SSH destination.

## Features

[docs/SPEC.md](docs/SPEC.md) defines each feature, its status and its acceptance.

| Feature | Documentation |
|---|---|
| `boot-container` | [architecture](docs/boot-container/architecture.md) |
| `boot-container-verification` | [SPEC](docs/SPEC.md) |
| `system-manager-config` | [architecture](docs/system-manager-config/architecture.md), [build](docs/system-manager-config/build.md) |
| `debug-port-pin-ownership` | [architecture](docs/system-manager-config/architecture.md) |
| `hsm-self-defence` | [overview](docs/hsm-self-defence/README.md) |
| `xkms-board` | [overview](docs/xkms-board/README.md) |
| `platform-image` | [architecture](docs/platform-image/architecture.md), [build](docs/platform-image/build.md) |
| `secure-world` | [architecture](docs/secure-world/architecture.md), [build](docs/secure-world/build.md) |
| `ftpm` | [overview](docs/ftpm/README.md), [build](docs/ftpm/build.md) |
| `measured-boot-chain` | [overview](docs/measured-boot-chain/README.md) |
| `secure-key-handling` | [architecture](docs/secure-key-handling/architecture.md) |
| `oem-key-provisioning` | [architecture](docs/oem-key-provisioning/architecture.md) |
| `hsm-device-protocol` | [xkmsd node](docs/hsm-device-protocol/xkmsd-node.md), [board validation](docs/hsm-device-protocol/board-validation.md), [commands](docs/hsm-device-protocol/cli.md) |
| `device-lifecycle` | [overview](docs/device-lifecycle/README.md) |
| `manifest-board-layers` | [overview](docs/manifest-board-layers/README.md), [board validation](docs/manifest-board-layers/board-validation.md), [commands](docs/manifest-board-layers/cli.md) |
| `pq-ahab` | [overview](docs/pq-ahab/README.md) |
| `enclave-key-parameters` | [overview](docs/enclave-key-parameters/README.md) |
| `public-surface-stability` | [overview](docs/public-surface-stability/README.md) |
| `docs-match-main` | [SPEC](docs/SPEC.md) |
| `sbom` | [licences of the pins](docs/sbom/README.md), [SBOM check](docs/platform-image/sbom-check.md) |
| `maintenance` | [dependency updates](docs/maintenance/dependency-updates.md), [toolchain images](docs/maintenance/toolchain-images.md), [checks](docs/maintenance/checks.md) |

## Install

For the quick start you need:

- an x86_64 Linux host
- `git`, `bash`, GNU `make` and `sha256sum`
- Docker with BuildKit, and a user that can run `docker`
- network access, for the first image build

You do not need a board, an NXP account or a signing key. The other tools are in the toolchain image.

## Quick start

1. Clone the repository and enter it.

   ```sh
   git clone https://github.com/automate-the-things/trusted-imx95.git
   cd trusted-imx95
   ```

2. List the targets.

   ```sh
   make help
   ```

3. Run the build stage in the toolchain image.

   ```sh
   make docker-run CMD='make build'
   ```

   The first run builds the toolchain image, which compiles several tools from source. Later runs reuse the image
   until its inputs change. Success ends with a line of this form:

   ```text
   build: OK (<n> shell and <n> Python scripts parse)
   ```

   This stage checks that every script parses and that the version pins agree. It does not build firmware.

4. Run the unit tests.

   ```sh
   make docker-run CMD='make test'
   ```

   Each test prints `--- <test>` when it starts. A failing test prints `FAIL <test>` and the command exits with an
   error. There is no summary line when all tests pass.

5. Sign and verify a boot container with throwaway test keys.

   ```sh
   make docker-run CMD='make ahab-sign-test'
   ```

   The toolchain image holds the pinned SPSDK, NXP's signing tool. The test uses no real key, no HSM and no
   board. Success ends with `ahab-sign-test: OK`. The SRK hash it prints belongs to the throwaway keys and is never a
   value for a device. See the [signing pipeline](docs/boot-container/signing-pipeline.md).

### If a step fails

| Symptom | Cause and fix |
|---|---|
| `make docker-run` runs no command and asks for `CMD` | Pass the command: `CMD='make build'` |
| The image build cannot fetch files | The first image build needs the network |
| The image build rejects `--mount` | Docker is not using BuildKit; enable it |
| A tool is missing when you run a target on the host | Run it through `make docker-run`, or see below |

### Without Docker

`make tools` installs `shellcheck`, `actionlint`, `gitleaks` and `trivy` into `.tools/bin`. The Makefile looks there
first. It needs an x86_64 Linux host, the network, and Go at the version pinned in
[scripts/tool-pins.sh](scripts/tool-pins.sh). You can then run `make build` and `make lint` on the host. Targets
that sign containers also need `python3` with `pip` and `venv`.

## Build the firmware and the image

These builds need the network and an x86_64 Linux host. None of them touches a board.

| Command | Extra needs | Output |
|---|---|---|
| `make docker-run CMD='make system-manager'` | Downloads an Arm toolchain the first time | `out/system-manager/` |
| `make secure-world` | A glibc host with CPython 3.13 and `uv`; it does not run in the toolchain image. See the [build guide](docs/secure-world/build.md) | `.secure-world/out/` |
| `make ele-lib` | A glibc host. See the [enclave client](docs/secure-key-handling/client.md) | `.ele-lib/out/` |
| `make platform-image` | A non-root user, about 75 GB of disk and several hours. See the [build guide](docs/platform-image/build.md) | `.platform-image/out/` |

Before a first image build, run `make platform-image-hosttools` and source the `env.sh` it names. Then run
`make platform-image ARGS=--check`. It lists missing host tools and builds nothing. The build configuration accepts
NXP's EULA for the i.MX packages (`ACCEPT_FSL_EULA`), so read NXP's terms first.

## Operator guides

| Task | Guide | Command reference |
|---|---|---|
| Build, write and boot the Linux image | [docs/platform-image/user.md](docs/platform-image/user.md) | [docs/platform-image/cli.md](docs/platform-image/cli.md) |
| Deploy and run xkmsd on the board | [docs/xkms-board/user.md](docs/xkms-board/user.md) | [docs/xkms-board/cli.md](docs/xkms-board/cli.md) |

## Configuration

| Variable | Default | Use |
|---|---|---|
| `CMD` | none, required | The command `make docker-run` runs |
| `COVERAGE_THRESHOLD` | `100` | The percentage `make coverage` requires |
| `SHARD` | none | The part `make coverage-shard` runs, as `<i>/<N>` |
| `SHARD_COUNT`, `SHARD_LOGS` | none | The number of parts and their logs, for `make coverage-fan-in` |
| `IT_IMAGE_ID` | empty | Runs `make integration-test` in this image, given as `sha256:` and 64 hex digits, without a build |
| `SPSDK_VENV` | under the user cache directory; `/opt/spsdk` in the toolchain image | Where the signing targets install SPSDK; it must be outside the clone |
| `GO_BUILD_PROXY` | empty | Go module proxy for the toolchain image build |
| `APT_PROXY` | empty | Package proxy for the secure-world image build |
| `CST_PATH` | unset | Your own copy of NXP's Code Signing Tool; only `make cst-check` and `make docker-run` read it |
| `SW_OUT` | `.secure-world/out` | Output directory of `make secure-world` |
| `ELE_OUT` | `.ele-lib/out` | Output directory of `make ele-lib` |

## Documentation

- [docs/SPEC.md](docs/SPEC.md): what the repository must deliver
- [ROADMAP.md](ROADMAP.md): progress of each feature
- [docs/threat-model.md](docs/threat-model.md): what the device defends against
- [docs/references/README.md](docs/references/README.md): the vendor documents and where to get them. Every hardware
  design and change cites them. The documents themselves are not in this repository.

## Development

`make help` lists the targets, those of the features included. Run these through `make docker-run CMD='make <target>'`
unless the table says otherwise. [Toolchain images](docs/maintenance/toolchain-images.md) explains the images, what
`docker-run` mounts and how the integration tests run. [Repository checks](docs/maintenance/checks.md) gives the rules
behind the lint, documentation, coverage and secret checks, and what to do when one fails.

| Target | What it does |
|---|---|
| `help` | Lists the targets; the default when you run `make` alone |
| `all` | Runs `build`, `lint` and `test`, in this order |
| `ci` | Runs the pull request checks that need no image build: the SPEC and roadmap check, `lint`, `security`, `build`, `coverage` and `integration-test-local` |
| `clean` | Removes the default build output and `.tools/bin`; call it on the host. It keeps `out/boot-image` |
| `build` | Parses every script, and checks the Dockerfile against the version pins |
| `test` | Runs the unit tests |
| `coverage` | Runs the unit tests once and checks the share of project scripts they run |
| `coverage-report` | Runs the unit tests once and lists each project script as tested or untested; has no threshold |
| `coverage-shard`, `coverage-fan-in` | Run one part of `coverage`, and combine the logs of all parts; CI uses them |
| `integration-test` | Runs the integration tests; call it on the host, it starts its own container without a network |
| `integration-test-local` | Runs the same tests in the current environment |
| `security` | Checks that no Code Signing Tool file is tracked, and scans the tree and the history for secrets |
| `gosec` | The same without the history scan |
| `lint` | Runs `lint-shell`, `lint-python`, `lint-workflows`, `lint-docs` and `docs-check` |
| `lint-shell`, `lint-python`, `lint-workflows`, `lint-docs` | Run one part of `lint` |
| `lint-files` | Prints the files that `lint-shell` and `lint-python` check |
| `references-check` | Checks that every NXP document cited in `docs/` and `README.md` is in the references list, at the cited revision |
| `check-tracked-cst` | Checks that no Code Signing Tool file is tracked |
| `cst-check` | Checks that `CST_PATH` names an extracted Code Signing Tool |
| `docs-check` | Checks the documentation's links, wording and vendor references; needs only `python3` |
| `pins-check` | Checks that the version pins are well formed and agree; works offline |
| `pin-licences-check` | Checks that every pinned dependency has its licence row; works offline |
| `licence-inventory` | Prints every resolved dependency with its licence; works offline |
| `licence-check` | Compares those licences with `docs/licence-allowlist`; works offline. See [the check](docs/sbom/README.md#the-check) |
| `pins-report` | Prints the pinned versions, except those of Go, gosec and the dependencies of a tool built from source; works offline |
| `deps-check` | Compares the pins with the latest releases; needs the network |
| `tools` | Installs the pinned tools on the host; see [Without Docker](#without-docker) |
| `docker-build` | Builds the toolchain and integration images, each only if it is missing; call it on the host |
| `docker-build-toolchain`, `docker-build-it`, `docker-build-sw` | Build the toolchain, integration or secure-world image alone; call them on the host |
| `toolchain-image`, `it-image`, `sw-image` | Print the name and tag of an image |
| `docker-run` | Runs `CMD` in the toolchain image; call it on the host |

## License

trusted-imx95 is available under a dual-license model: the open-source [AGPL-3.0](LICENSE), or a
[commercial license](LICENSE-COMMERCIAL.md) for use without the source disclosure requirements of the AGPL-3.0. For a
commercial license, write to licensing@automatethethings.com. [NOTICE](NOTICE) lists the third-party components.

# trusted-imx95

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-23
> Conflicts with this document are defects. Fix them here first.

trusted-imx95 is the device repository for the NXP FRDM-IMX95-PRO board. It holds the board's firmware configuration,
its secure world, its secure key handling and its Linux image.

You can build and test the repository without a board. Start with the [quick start](#quick-start).

## What belongs here

- **This repository** builds the System Manager configuration, the secure world (TF-A and OP-TEE), the signed boot
  container and the Linux image.
- **go-xkms** defines the device's wire protocol. Its server, `xkmsd`, runs on the board's Linux side.
- **go-trusted-platform** is to provision, enroll and attest the device and run its zero-trust operations. Nothing
  attests the board until the planned features `ftpm` and `device-lifecycle` ship.
- **trusted-firmware**, or a `trusted-firmware-xxx` variant, holds the other HSM devices.

## What works today

| Area | Works | Does not work yet |
|---|---|---|
| Boot container | Signing and verifying a container with throwaway test keys | Signing for a real, closed device |
| System Manager | Reproducible build of the patched firmware image | Nothing is flashed or signed; the board steps are not done |
| Secure world | Reproducible build of TF-A and OP-TEE | Nothing from this build has run on the board |
| Firmware TPM | The OP-TEE side is built | The default storage has no rollback protection |
| Linux image | Production and debug images build, and two builds are identical | The checks on a booted board have not been run |
| xkmsd on the board | Build, deploy, rollback, rescue and the burn-in suite are in the tree | The burn-in run on the board |
| Secure key handling | The enclave library build and the offline checks | The board steps have not been run |
| Self-defence | The Cortex-A55 tamper detector and the IMA log are built | The parts that face the Cortex-M7 are blocked |

[ROADMAP.md](ROADMAP.md) has the detail for each feature.

## Safety

No make target, script or workflow in this repository writes a fuse or closes a device. The test
[test/no_lifecycle_close_test.sh](test/no_lifecycle_close_test.sh) fails if one is added.

These steps cannot be undone, so they need the owner's approval and are not scripted here:

- writing any fuse, including the SRK hash
- closing the device or changing its life cycle
- programming the RPMB key
- permanent rework of the board

Some targets do change things you own. `make platform-image-write-sd` overwrites the card you name. Read the linked
guide before you run a target that takes a device or an SSH destination.

## Prerequisites

For the quick start you need:

- an x86_64 Linux host
- `git`, `bash`, GNU `make`, `sha256sum` and `python3`
- Docker with BuildKit, and a user that can run `docker`
- network access for the first image build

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

   This uses no real key, no HSM and no board. Success ends with `ahab-sign-test: OK`. The SRK hash it prints belongs
   to the throwaway keys and is never a value for a device. See the [signing pipeline](docs/boot-container/signing-pipeline.md).

### If a step fails

| Symptom | Cause and fix |
|---|---|
| `make docker-run` stops at once and asks for `CMD` | Pass the command: `CMD='make build'` |
| The image build cannot fetch files | The first image build needs the network |
| The image build rejects `--mount` | Docker is not using BuildKit; enable it |
| A tool is missing when you run a target on the host | Run it through `make docker-run`, or see below |

### Without Docker

`make tools` installs `shellcheck`, `actionlint`, `gitleaks` and `trivy` into `.tools/bin`. The Makefile looks there
first. It needs an x86_64 Linux host, the network, and Go at the version pinned in
[scripts/tool-pins.sh](scripts/tool-pins.sh). You can then run `make build` and `make lint` on the host. Targets
that sign containers also need `python3` with `pip` and `venv`.

## Everyday targets

Run these through `make docker-run CMD='make <target>'` unless the table says otherwise.

| Target | What it does |
|---|---|
| `build` | Parses every script and checks the version pins |
| `test` | Runs the unit tests |
| `lint` | Runs shellcheck, the Python parse check, actionlint and the documentation checks |
| `coverage` | Runs the unit tests and checks the share of project scripts they run |
| `security` | Checks that no code-signing tool is tracked and scans the tree and history for secrets |
| `docs-check` | Checks the documentation links and vendor references; needs only `python3` |
| `pins-report` | Prints every pinned version; works offline |
| `deps-check` | Compares the pins with the latest releases; needs the network |
| `integration-test` | Runs the integration tests; call it on the host, it starts its own container without a network |

### Variables

| Variable | Default | Use |
|---|---|---|
| `CMD` | none, required | The command `make docker-run` runs |
| `COVERAGE_THRESHOLD` | `100` | The percentage `make coverage` requires |
| `GO_BUILD_PROXY` | empty | Go module proxy for the image build |
| `APT_PROXY` | empty | Package proxy for the secure-world image build |
| `CST_PATH` | unset | Your own copy of NXP's Code Signing Tool; only `make cst-check` and `make docker-run` read it |
| `SW_OUT` | `.secure-world/out` | Output directory of `make secure-world` |
| `ELE_OUT` | `.ele-lib/out` | Output directory of `make ele-lib` |

## Build the firmware and the image

These builds need the network. None of them touches a board.

| Command | Extra needs | Output |
|---|---|---|
| `make docker-run CMD='make system-manager'` | Downloads an Arm toolchain the first time | `out/system-manager/` |
| `make secure-world` | A glibc x86_64 host; it does not run in the toolchain image. See the [build guide](docs/secure-world/build.md) | `.secure-world/out/` |
| `make ele-lib` | See the [library pins](docs/secure-key-handling/ele-lib-pins.md) | `.ele-lib/out/` |
| `make platform-image` | A non-root x86_64 host, about 75 GB of disk and several hours. See the [build guide](docs/platform-image/build.md) | `.platform-image/out/` |

Before a first image build, run `make platform-image-hosttools` and source the `env.sh` it names. Then run
`make platform-image ARGS=--check`. It lists missing host tools and builds nothing.

## Operator guides

| Task | Guide | Command reference |
|---|---|---|
| Build, write and boot the Linux image | [docs/platform-image/build.md](docs/platform-image/build.md), then [docs/platform-image/board-boot.md](docs/platform-image/board-boot.md) | in the two guides |
| Deploy and run xkmsd on the board | [docs/xkms-board/user.md](docs/xkms-board/user.md) | [docs/xkms-board/cli.md](docs/xkms-board/cli.md) |

## Features

[docs/SPEC.md](docs/SPEC.md) defines each feature, its status and its acceptance.

| Feature | Documentation |
|---|---|
| `boot-container` | [architecture](docs/boot-container/architecture.md) |
| `system-manager-config` | [architecture](docs/system-manager-config/architecture.md), [build](docs/system-manager-config/build.md) |
| `hsm-self-defence` | [overview](docs/hsm-self-defence/README.md) |
| `xkms-board` | [overview](docs/xkms-board/README.md) |
| `platform-image` | [architecture](docs/platform-image/architecture.md), [build](docs/platform-image/build.md) |
| `secure-world` | [architecture](docs/secure-world/architecture.md), [build](docs/secure-world/build.md) |
| `ftpm` | [overview](docs/ftpm/README.md), [build](docs/ftpm/build.md) |
| `measured-boot-chain` | [overview](docs/measured-boot-chain/README.md) |
| `secure-key-handling` | [architecture](docs/secure-key-handling/architecture.md) |
| `oem-key-provisioning` | [architecture](docs/oem-key-provisioning/architecture.md) |
| `hsm-device-protocol` | [xkmsd node](docs/hsm-device-protocol/xkmsd-node.md), [board validation](docs/hsm-device-protocol/board-validation.md) |
| `device-lifecycle` | [overview](docs/device-lifecycle/README.md) |
| `manifest-board-layers` | [overview](docs/manifest-board-layers/README.md) |
| `pq-ahab` | [overview](docs/pq-ahab/README.md) |
| `enclave-key-parameters` | [overview](docs/enclave-key-parameters/README.md) |
| `public-surface-stability` | [overview](docs/public-surface-stability/README.md) |
| `docs-match-main` | [SPEC](docs/SPEC.md) |
| `sbom` | [SBOM check](docs/platform-image/sbom-check.md) |
| `maintenance` | [dependency updates](docs/maintenance/dependency-updates.md) |

## More documentation

- [docs/SPEC.md](docs/SPEC.md): what the repository must deliver
- [ROADMAP.md](ROADMAP.md): progress of each feature
- [docs/threat-model.md](docs/threat-model.md): what the device defends against
- [docs/references/README.md](docs/references/README.md): the vendor documents and where to get them. Every hardware
  design and change cites them. The documents themselves are not in this repository.

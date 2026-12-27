# Working in trusted-imx95

`CLAUDE.md` and `AGENTS.md` hold the same text. Change both together; a test compares them.

## What this is

The device repository for the NXP FRDM-IMX95-PRO board: the System Manager configuration, the secure world (TF-A and
OP-TEE), the signed boot container, secure key handling and the Linux image. [README.md](README.md) has the overview.

## Where things are

- [docs/SPEC.md](docs/SPEC.md): the requirements. Each row is a feature, with its status and its acceptance.
- [ROADMAP.md](ROADMAP.md): the progress of each feature.
- `docs/<feature>/`: the design, build and command pages of a feature. The README's
  [feature table](README.md#features) links them.
- [docs/threat-model.md](docs/threat-model.md): what the device defends against.
- `boot-container/`, `hsm-self-defence/`, `measured-boot/`, `platform-image/`, `public-surface/`,
  `secure-key-handling/`, `secure-world/` and `system-manager/`: the inputs, pins and sources of the features.
- `scripts/` and `test/`: the tools and their tests.
- `changelog.d/<feature>.md`: the changelog entries of a feature.

## Safety: no fuse, no close

Never add, script or run a step that does one of these. They cannot be undone and need the owner's approval:

- writing any fuse, including the SRK hash
- closing the device or changing its life cycle
- programming the RPMB key
- permanent rework of the board

[test/no_lifecycle_close_test.sh](test/no_lifecycle_close_test.sh) searches the tree for the known commands. Some
other commands change a board or a disk you name; read the README's [Safety](README.md#safety) section first.

## Before a commit

```sh
make docker-run CMD='make build'
make docker-run CMD='make lint'
make docker-run CMD='make coverage'
make docker-run CMD='make security'
make integration-test
```

`make coverage` runs every unit test. For a change of documentation alone, `make docs-check` is the quick check. None of
these touches a board. [Repository checks](docs/maintenance/checks.md) says what each one tests and how to fix a failure.

## Rules

- **A change comes with its test.** Unit tests are `test/<name>_test.sh`, integration tests
  `test/integration/<name>_test.sh`. They work offline. A new script directly in `scripts/` needs a test that runs it.
- **Cite the vendor document.** [docs/references/](docs/references/README.md) is the directory of the standards and
  vendor documents. A statement about the hardware, boot, security or signing cites the document, its revision and
  the section. Never copy or paraphrase vendor text, and never commit a vendor file. A fact that the documents do not
  give is reported as missing, never guessed.
- **The documentation is public.** It holds no internal host, address, home path or secret.
- **Say what is true today.** A page names what has not been run on the board.

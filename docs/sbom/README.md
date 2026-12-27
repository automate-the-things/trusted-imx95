# The licences of the pinned dependencies

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-26
> Conflicts with this document are defects. Fix them here first.

[`sbom/pin-licences.txt`](../../sbom/pin-licences.txt) holds one reviewed licence row for every dependency that this
repository pins. `make pin-licences-check` compares the table with the pins. It works offline and needs only `python3`.

The table records what a licence file says. It does not say whether a licence is allowed, and nothing checks that yet.

## What counts as a pin

| Source | Pins |
|---|---|
| `boot-container/inputs.lock`, `secure-world/bsp.lock`, `system-manager/sm.lock`, `secure-key-handling/ele-lib.lock` | Each repository at its commit, each toolchain and firmware file at its version and SHA-256, each `PYWHEEL` line |
| `platform-image/manifest.lock` | The manifest, the kernel and each layer, at its commit |
| `scripts/ahab/requirements.txt`, `scripts/ahab/build-requirements.txt` | Each requirement |
| `scripts/tool-pins.sh` | Each tool, and each Go module raised to a pinned version |
| `build/docker/devcontainer/Dockerfile` | Each base image |
| `.github/workflows/` | Each remote action |

A dependency that two files pin has a row for each file. The other keys of these files describe a pin, such as its
address or tag, or set an option. [`scripts/pin-licences.py`](../../scripts/pin-licences.py) lists them by name.

## The columns

One tab separates the columns. Lines that start with `#` are comments.

| Column | Content |
|---|---|
| 1 | The source file and the key, as `<file>:<key>` |
| 2 | The name of the component |
| 3 | The pin value at which the licence was read |
| 4 | The SPDX licence expression |
| 5 | The path of the main licence file in the pinned tree |
| 6 | The scope: `shipped`, `build`, `test` or `environment` |
| 7 | The artifact the component is linked into, or `-` |

- **Scope.** `shipped` is code or firmware that goes into an artifact for the device. `build` is a tool, a layer or a
  package that the build uses. `test` is used by tests alone. `environment` is a base image.
- **Parts.** A row `<file>:<key>#<part>` is for something that a pin brings in and that has no pin of its own. The
  memory training files and OEI hang on the pin of the `meta-imx` layer. The runtime libraries `libgcc` and `newlib`
  hang on the System Manager's toolchain. A part has the value of its pin and does not replace the pin's own row.

## How a licence is written

- Read the licence in the pinned tree, at the pinned value. A package name or a web page is not enough.
- When the licence has an SPDX identifier, use it. For any other text, use an identifier that starts with
  `LicenseRef-`. Do not copy the text into this repository.
- When the tree offers a choice, join the licences with `OR`. When it holds several licences and does not offer a
  choice, join them with `AND`.
- When the tree holds only the text of a GNU licence and nothing says "or any later version", use the `-only` form.
- A base image has `-` as licence and as path. It holds many packages, each with its own licence.

Two words stand for a missing licence:

- `NOASSERTION`: the whole pinned tree was read, and it holds no licence file. The path is then `-`. The check accepts
  this row. It is a statement about the tree, not a permission.
- `UNREAD`: nobody has read the licence yet. The check refuses this row, so it can only stand in unfinished work.

## Add or move a pin

1. Change the pin. [Dependency updates](../maintenance/dependency-updates.md) has the steps for each kind.
2. Run `make pin-licences-check`. It names each pin that has no row or whose row was read at another value.
3. Get the dependency at the new value and read its licence file. Do not only copy the new value into the row: the
   licence can change between two versions.
4. Change the row, or add one. When a pin goes away, remove its row.
5. Run `make pin-licences-check` again.

A new key in a lock file or in the tool pins also needs its name in `scripts/pin-licences.py`, as a pin or as a key
that describes one. A new layer or tool that follows the naming of the others does not. A new part needs its name in
`PARTS` in the script.

`python3 scripts/pin-licences.py --list` prints the rows, sorted, after the same check.

## What the check refuses

- a pin or a part without a row, and a row without a pin
- a row that was read at another value than the pin
- a row with a missing, extra or empty column, or an unknown scope, and a second row for one key
- the licence `UNREAD`
- the licence `-` in any scope but `environment`
- the path `-`, except in scope `environment` or with the licence `NOASSERTION`
- `NOASSERTION` with a path, or inside an expression
- a key that the script does not know, and one action pinned at two commits
- a source file that is missing, cannot be read or holds no pin

Each error names the source file and the key. The check prints all errors and then exits 1.

## What the table leaves out

- the distribution packages in the base images, and those the Dockerfile installs into them
- the packages that the layers build into the Linux image; the [SBOM check](../platform-image/sbom-check.md) covers
  the SBOM of that image
- whether a licence row is right: the check compares values, and a person reads the licence

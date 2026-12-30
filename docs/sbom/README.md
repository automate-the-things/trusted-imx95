# The licences of the pinned dependencies

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

[`sbom/pin-licences.txt`](../../sbom/pin-licences.txt) holds one reviewed licence row for every dependency that this
repository pins. `make pin-licences-check` compares the table with the pins. It works offline and needs only `python3`.

The table records what a licence file says. It does not say whether a licence is allowed: [the check](#the-check) does.

## What counts as a pin

| Source | Pins |
|---|---|
| `boot-container/inputs.lock`, `secure-world/bsp.lock`, `system-manager/sm.lock`, `secure-key-handling/ele-lib.lock` | Each repository at its commit, each toolchain and firmware file at its version and SHA-256, each `PYWHEEL` line at its version and SHA-256 |
| `platform-image/manifest.lock` | The manifest, the kernel and each layer, at its commit |
| `scripts/ahab/requirements.txt`, `scripts/ahab/build-requirements.txt` | Each requirement |
| `scripts/tool-pins.sh` | Each tool, and each Go module raised to a pinned version |
| `build/docker/devcontainer/Dockerfile` | Each base image |
| `.github/workflows/` | Each remote action |
| `platform-image/recipes-security/xkmsd/xkmsd_git.bb` | go-xkms at its tag and commit, and the Go archive that builds it at its version and SHA-256 |
| `scripts/platform-image-hosttools.sh` | The archive of the Yocto build tools at its version and its default SHA-256 |

A dependency that two files pin has a row for each file. A remote action has one row for all workflows, under the key
`.github/workflows:<action>`. The other keys of these files describe a pin, such as its
address or tag, or set an option. [`scripts/pin-licences.py`](../../scripts/pin-licences.py) knows them by name, and those
of the layers and the tools by their ending.

The recipe and the build tools script hold more than pins, so the check reads only the assignments it knows by name. One
that is missing, set twice or not a plain value is an error. The licences of the Go runtime and the Go modules inside
xkmsd have no row yet.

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
  package that the build uses. `test` is used by tests alone. `environment` is a base image or the archive of the Yocto
  build tools.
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
- A base image has `-` as licence and as path. It holds many packages, each with its own licence. So does the archive
  of the Yocto build tools.
- go-xkms offers a commercial licence beside the AGPL. Its row names only `AGPL-3.0-only`, the licence under which the
  recipe takes it.

Two words stand for a missing licence:

- `NOASSERTION`: the whole pinned tree was read, and it holds no licence file. The path is then `-`.
  `make pin-licences-check` accepts this row. It is a statement about the tree, not a permission: `make licence-check`
  refuses it.
- `UNREAD`: nobody has read the licence yet. `make pin-licences-check` refuses this row, so it can only stand in
  unfinished work.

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

`make pin-licences-check` refuses:

- a pin or a part without a row, and a row without a pin
- a row that was read at another value than the pin
- a row with a missing, extra or empty column, or an unknown scope, and a second row for one key
- the licence `UNREAD`, and a licence with a character that no SPDX expression has
- the licence `-` in any scope but `environment`
- the path `-`, except in scope `environment` or with the licence `NOASSERTION`
- `NOASSERTION` with a path, or inside an expression
- a key that the script does not know, and one action pinned at two commits
- a pin that is missing or has no value, a second value for a key that takes one, and a line of a lock file, a
  requirements file or the tool pins that the script cannot read
- a `FROM` line of the Dockerfile that uses an argument without a pinned image
- a source file that is missing, cannot be read or holds no pin

Each error names the file, and the key when it is about one. The script prints all errors and then exits 1.

`make lint` does not run this check. `test/pin_licences_test.sh` runs it on the tree, so it is part of `make coverage` and
of the unit tests in CI. CI skips those for a change of documentation alone.

## The inventory

`make licence-inventory` prints every dependency that the tree resolves, with its licence. It works offline and needs only
`python3`. [`scripts/licence-inventory.py`](../../scripts/licence-inventory.py) makes the list: one line per dependency,
sorted, with one tab between the columns.

| Column | Content |
|---|---|
| 1 | The name |
| 2 | The version. For a pin it is the whole pin value, with the digest or commit if it has one. It is `-` when there is none |
| 3 | The SPDX licence expression, `-` in scope `environment`, or `pending` |
| 4 | The scope |
| 5 | The source file, or several joined with a comma |
| 6 | The artifact it is linked into, or `-` |

The sources are:

- **The pins.** Every row of the table, after the check above has passed. Pins of several files that agree in every other
  column are one line. A package that one file pins by version and another by version and digest has two lines.
- **The recipes of this repository**, `platform-image/recipes-*/**/*.bb`. The name and version come from the file name, the
  licence from the `LICENSE` line. The column for the artifact says `Linux image`, but not which image installs the
  recipe. For `optee-ftpm` it says `OP-TEE BL32`: optee-os links that trusted application into its own binary. A recipe
  that sets `do_install[noexec]` and has no artifact named in the script is an error, and so is a recipe that the script
  names and the tree does not have. xkmsd is listed as the pin go-xkms, and its `LICENSE` must equal the licence of that row.
  The two image recipes are left out: they install no code of their own.

Two sources cannot be read yet. Each has one line with the word `pending` as licence:

- the Go modules and the Go runtime that are linked into xkmsd
- the packages of the Linux images

A pin that fails the check, a recipe without one readable `LICENSE` line, an entry without a licence and a source without
an entry are errors. The script then prints all errors and no list, and exits 1.

The inventory does not say whether a licence is allowed.

## The check

`make licence-check` compares every entry of the inventory with [`docs/licence-allowlist`](../licence-allowlist). It works
offline and needs only `python3`. [`scripts/licence-check.py`](../../scripts/licence-check.py) holds the rule.

An entry passes when one of these is true:

- Every identifier of its licence expression is on the list, as exact text. `OR` gives no choice, so both sides must be
  on the list. For `WITH`, the licence and the exception identifier must both be on it.
- An `except` line names the same dependency and the same licence expression.

An entry in scope `environment` has no single licence and is not compared.

The list has two kinds of lines. Lines that start with `#` are comments.

| Line | Fields |
|---|---|
| `allow <identifier>` | One SPDX licence or exception identifier, after one space |
| `except` | Six fields, with one tab before each: the dependency, the licence expression, the scope, where it is linked, the owner's approval and the reason |

The check compares the dependency and the expression of an `except` line. The other four fields are a record for the
reader. Each exception needs the owner's approval, and the list has none yet.

These fail:

- an identifier that is not on the list, in an entry without an exception. This holds also when it differs only in letter
  case, and for one that starts with `LicenseRef-`
- an empty licence, an expression that does not parse, and the words `NONE`, `NOASSERTION`, `CLOSED` and `UNREAD`. No line
  of the list can admit one of these words
- a source that is still `pending`
- an exception that matches no entry
- a line of the list with an unknown word, a missing, extra or empty field, or a second line for the same thing
- a missing list
- an inventory that fails or prints nothing. A pin without a row and a row read at another value are such failures

The script prints all failures and then exits 1. Each entry that fails is one line with its name, version, licence, scope,
source and reason. The lines are sorted, with one tab between the columns.

This repository does not pass the check yet: two sources are `pending`, some licences are not on the list, and two
layers have no licence file (`NOASSERTION`). No CI job requires it to pass yet, and `make lint` does not run it.

## The image SBOM

`make platform-image-cyclonedx` writes a CycloneDX 1.6 JSON file for one platform image:

```sh
make platform-image-verify OUT=<output directory>
make platform-image-cyclonedx OUT=<output directory> SOURCE_DATE_EPOCH=<seconds> CYCLONEDX=<file>
```

`SOURCE_DATE_EPOCH` is in the `build-info.txt` of the output directory. The file goes outside that directory, because
`make platform-image-verify` refuses a file there that `SHA256SUMS` does not list.
[The commands page](../platform-image/cli.md#platform-image-cyclonedx) has every input.
[`scripts/platform-image-cyclonedx.py`](../../scripts/platform-image-cyclonedx.py) makes the file from the SPDX 3.0 file
that Yocto wrote. It does not compute the digest of the image: it takes it from `SHA256SUMS`, which the verify checks.
The same inputs give the same bytes.

### What it keeps

| Entry | Content |
|---|---|
| The image (`metadata.component`) | The `.wic` file with its SHA-256. It depends on every package and on the device tree |
| One component per installed package | Name, version, declared licence, checksums, CPE, package URL and supplier, and for each source its download location, checksums and git commit. A field that the SPDX file does not have is absent |
| The device tree | Its SHA-256 from `SHA256SUMS`, the kernel commit and repository of `platform-image/manifest.lock`, and the licence of the kernel's row in the table |
| One component per layer, scope `excluded` | The pinned commit, the repository and the licence of its row. The image does not depend on it. A layer whose row says `NOASSERTION` has no licence and a property that says why |

The kernel and its module are installed packages of the SPDX file. The device tree is in no package there, so it comes
from the table. CycloneDX has one CPE per component. More CPEs of a package are properties named `trusted-imx95:cpe`,
and the git commits of its sources are properties named `trusted-imx95:source-revision`.

Each source of a package is an external reference of the type `vcs` for git and `distribution` for the rest. A package
whose declared licence names the GPL or the LGPL has a second reference for each source, of the type
`source-distribution`, with the same location, revision and checksums. Its comment says where local patches are. The
device tree follows the same rule. A GPL or LGPL package for which the SPDX file records no source location is not an
error: one `NOTE` line on standard error counts and names these packages.

The script compares `manifest_commit` and each `layer_*_commit` of `platform-image/manifest.lock` with the
`build-info.txt` of the output directory. `SHA256SUMS` does not list `build-info.txt`, so no checksum covers it. It does
not hold the kernel commit. The kernel recipe is in the `meta-imx` layer and sets that commit, so the compared
`layer_meta_imx_commit` ties the kernel pin to the build. The script does not read the recipe and does not compare the
two kernel commits; the kernel package of the SBOM has the commit that the SPDX file records.

### What it drops

The original `.spdx.json` stays the full record. The conversion leaves these out. The last column says what the
CycloneDX 1.6 schema has for them.

| Left out | In the schema |
|---|---|
| Build steps with their inputs and outputs | `formulation` could hold a part. It is not used |
| The types and scopes of relationships, and the dependencies between packages | A dependency has only `dependsOn` and `provides`, with no type or scope. Dependencies between packages would fit and are not converted |
| Single files and their checksums | A component of type `file` could hold them. They are not converted |
| The text of licences that start with `LicenseRef-` | An entry with a licence expression has no field for a text. The identifier stays in the expression |
| A licence `NONE` or `NOASSERTION` | The schema takes any text as an expression, so it does not refuse these words. The script does |
| Concluded licences | `acknowledgement` can be `declared` or `concluded`. The script writes only `declared` |

The SPDX file also has the state of known vulnerabilities. That is left out too.

U-Boot, SPL and OEI are not in this SBOM. They are in the boot container, which has
[its own SBOM](#the-boot-container-sbom). The Go modules
inside xkmsd are missing as well, because the SPDX file does not have them.

### What it refuses

- an SPDX file that fails the [SBOM check](../platform-image/sbom-check.md), and one without a kernel package
- a package with the licence `NONE` or `NOASSERTION`, with no licence or with more than one
- a number of packages that differs from the number of lines in the manifest
- no `.wic` file of the image in `SHA256SUMS`, or more than one, and no device tree
- a kernel or layer pin without a row, or with a row read at another commit
- no `build-info.txt`, and a manifest or layer commit that differs between it and `platform-image/manifest.lock`, or that
  one of them does not have exactly once
- a source whose download location is a local path
- a checksum of an unknown algorithm, or one that is not lower-case hexadecimal of the length of its algorithm
- a `SOURCE_DATE_EPOCH` that is not set or not a number
- an output path that is a symbolic link, is not a regular file or is inside the output directory

After an error there is no file at the output path. Only a refused output path is left as it was: a link there and the
file it points to do not change. `test/platform_image_cyclonedx_test.sh` checks the output against
the published schema, which is in `test/testdata/sbom/`.

## The boot container SBOM

`make boot-image-cyclonedx` writes a CycloneDX 1.6 JSON file for the signed boot container that `make boot-image`
published in `BI_OUT/current`:

```sh
make boot-image-cyclonedx BI_OUT=<directory> SOURCE_DATE_EPOCH=<seconds> CYCLONEDX=<file>
```

[The commands page](../boot-container/cli.md) has every input.
[`scripts/boot-image-cyclonedx.py`](../../scripts/boot-image-cyclonedx.py) makes the file from `inputs.txt`,
`record.txt` and `SHA256SUMS` of the set, the lock files and the rows of the table. The same inputs give the same bytes.

The container (`metadata.component`) is `boot-image.bin` with its SHA-256. It depends on eight payloads, each a
component of the type `firmware` with its SHA-256, the version and licence of its row, and the row's key in the
property `trusted-imx95:pin`:

| Payload | Pin | Parts from other rows |
|---|---|---|
| `ele.bin` | `boot-container/inputs.lock:ele_version` | |
| `oei.bin` | `platform-image/manifest.lock:layer_meta_imx_commit#imx-oei` | the four `lpddr5` files of the same layer |
| `m33_image.bin` | `system-manager/sm.lock:sm_commit` | libgcc and newlib of `toolchain_version` |
| `m7_image.bin` | `boot-container/inputs.lock:m7_commit` | |
| `spl.bin`, `u-boot.bin` | `boot-container/inputs.lock:uboot_commit` | |
| `bl31.bin` | `secure-world/bsp.lock:TFA_COMMIT` | |
| `tee.bin` | `secure-world/bsp.lock:OPTEE_COMMIT` | `FTPM_COMMIT` and `MSTPM_COMMIT` of the same file |

The version of `oei.bin` is the commit of the `meta-imx` layer, because no lock file pins a commit of the OEI source.
The System Manager component lists each file of `system-manager/patches/` with its SHA-256. The signing tools of
`record.txt` are components of the scope `excluded`: the container does not depend on them.

A payload or part whose licence names the GPL or the LGPL has a source reference of the type `source-distribution`.
libgcc is the exception: it comes from the binary toolchain archive, and `system-manager/sm.lock` pins no address of its
source. Its property `trusted-imx95:source` says so.

### Which commit a payload comes from

Run the target in the checkout that built the set. The set holds digests and no commits, so every version is the pin
of the checkout in which the script runs.

- `ele.bin` and `m7_image.bin`: the digest must be one that the tree pins.
- `m33_image.bin`, `bl31.bin` and `tee.bin`: `make boot-image` checks the outputs of `make system-manager` and
  `make secure-world` against their lock files. `boot-image-inputs.sh` takes a file given with `--system-manager`,
  `--bl31` or `--tee` as it is. `inputs.txt` does not tell the two apart, so the set does not prove the commit. The property
  `trusted-imx95:commit-source` of these components says so.
- `spl.bin`, `u-boot.bin` and `oei.bin`: the SBOM names the pin of the tree. The script does not compare it with a build.

### What the boot container SBOM refuses

- a set without one of its five files, and a file that `SHA256SUMS` lists with another digest or does not list
- a stand-in, and a payload that is missing, repeated or unknown
- a payload whose digest differs between `inputs.txt` and `record.txt`
- a line of `inputs.txt` or `record.txt` that does not have the form of its kind
- a payload or part without a row, or with a row that was not read or was read at another commit
- a Cortex-M7 image whose digest has no row, and enclave firmware whose digest is on no `ele_container_sha256` line
- System Manager patches that do not have the digest `sm_patch_sha256`
- a `SOURCE_DATE_EPOCH` that is not set or not a number
- an output path that is a symbolic link, is not a regular file or is inside the set

The committed table has no row for a Cortex-M7 image, so a set gets an SBOM only after its image is pinned and has a
row. The script does not verify the signature of the container. After an error there is no file at the output path; only
a refused output path is left as it was. `test/boot_image_cyclonedx_test.sh` runs the target on an invented set. It has
not been run on a real one.

## What the table leaves out

- the distribution packages in the base images, and those the Dockerfile installs into them
- the packages that the layers build into the Linux image; the [SBOM check](../platform-image/sbom-check.md) covers
  the SBOM of that image
- whether a licence row is right: the check compares values, and a person reads the licence

The [plan](../plans/885.md) also has a release bundle that holds the SBOMs. It is not built yet.

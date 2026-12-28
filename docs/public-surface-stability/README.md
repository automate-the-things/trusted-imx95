# public-surface-stability

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

## Scope

Every public surface of this repository is listed with its version in one place,
`public-surface/surfaces.lock`. Vendor formats are pinned there and never
versioned here. `make public-surface-check` fails when the list and the tree
disagree.

## The list

| Key | Surface | Value is | State |
|---|---|---|---|
| `hdp_device_side_release`, `hdp_device_side_commit` | Device side of `hsm-device-protocol` | The go-xkms release the xkmsd recipe pins: its tag and `SRCREV` | Pinned release |
| `evidence_bundle_format`, `evidence_bundle_version` | Endorsement evidence bundle | `FORMAT` and `VERSION` of `scripts/device-lifecycle-capture-check.py` | **Proposed**: the bundle is not final |
| `station_record_version` | Provisioning record | Version 1 names the Fields table of `docs/oem-key-provisioning/record-format.md`; the record carries no version in band | **Proposed**: the record is not final |
| `update_interface_version` | Update interface of the platform image | `none`: no update interface exists yet | None |
| `vendor_pin_boot_container` | Boot container (vendor format) | `<file>:<key>` pins: `scripts/ahab/requirements.txt` (`spsdk`), `boot-container/inputs.lock` (`ele_version`, `uboot_commit`, `meta_imx_commit`) | Pinned, not versioned |
| `vendor_pin_enclave_messages` | Enclave messages (vendor format) | `secure-key-handling/ele-lib.lock` (`ELE_COMMIT`, `ELE_ARCHIVE_SHA256`), `boot-container/inputs.lock` (`ele_version`) | Pinned, not versioned |

The file holds one `key=value` per line, blank and `#` lines ignored, each key
once. It is parsed and never sourced.

## Two regimes

| Rule | Before the version 1 release-candidate freeze | From the freeze |
|---|---|---|
| Each surface listed with its version | Binds | Binds |
| Vendor formats pinned, not versioned | Binds | Binds |
| A surface may change with no compatibility or migration code | Yes: a change replaces the version in the list in one commit | No |
| No removal or incompatible change within a major version | Not yet | Built for the list, for the goldens' digests and for the tools that read and write the goldens; binds from the commit that adds the freeze record |
| A deprecation period stated in the release notes | Not yet | Binds |
| An upgrade from the previous release tested in CI | Not yet | Binds |

The first two rules are built and bind. The no-removal rule is built for the list
and for the goldens' digests (F1 to F3 under [Guards](#guards)) and for the tools
that read and write the goldens ([Goldens from the freeze](#goldens-from-the-freeze)).
It binds from the commit that adds the [freeze record](#the-freeze-record). The deprecation and
upgrade rules are not built. The freeze is not declared in this tree.

## The freeze record

The freeze record is one file, `public-surface/freeze.lock`. This tree has none, so
its rules bind nothing yet. The record has to be a regular file of the tree, not a
link. The file is UTF-8 text, parsed and never sourced; blank
lines and `#` lines are ignored. The fields of a line are separated by one space:

| Line | Holds |
|---|---|
| `release <name>` | Opens the section of a release |
| `surface <key> <value>` | The value the list holds, for each surface key. The vendor pins are not recorded: they have no version here |
| `pin go-xkms <MAJOR>` | The go-xkms release line: the MAJOR of `hdp_device_side_release`, a whole number from 1 |
| `golden <sha256> <path>` | The digest of one file under `test/fixtures/golden/`, the writer's inputs included; the path is relative to the tree |

This command prints the section of a tree and writes no file:

```sh
python3 -I scripts/public-surface-check.py --freeze-record <release> <tree>
```

It refuses an empty name and a name that holds whitespace or a control character.
It prints no section when L1 or G1 fails, or when an entry under
`test/fixtures/golden/` is a symbolic link, is not a regular file or directory, is
an empty directory, or has a control character in its name. It also prints none
when `hdp_device_side_release` is not `vMAJOR.MINOR.PATCH` with an optional
pre-release suffix, or is below `v1.0.0` and is not a candidate for it
(`v1.0.0-rc.N`): a release below 1.0 promises no stable line. The list of this tree
names a release below 1.0, so the command refuses this tree today.

The list is compared with the first section. A later release appends a section,
whose goldens are held too. A commit for the next major version replaces the
record.

## Guards

`make public-surface-check` (`PSS_TREE=<dir>`, default this repository; a path
holding a dollar sign only through the environment, never on the command line)
prints one line per check, and the faults under a check that fails. The script
behind it, `scripts/public-surface-check.py`, exits 0 only when none fails, 1 when
one fails or the list is missing, and 2 on a usage error or when the tree, the
list or the freeze record cannot be read. With `--freeze-record` it exits 0 when it
prints the section, 1 when the tree cannot be recorded, and 2 as above. `make`
returns 2 for either failure.

`pre-freeze` at the end of a check's line means that the tree holds no freeze
record: L1, L2 and G1 ran, and F1 to F3 did not. A tree with a record runs all six
checks and prints no `pre-freeze`.

| Check | Fails when |
|---|---|
| L1 surfaces | A surface has no version; `none` is listed for a surface other than the update interface; a line is not `key=value`; a key is unknown or repeated; the commit is not 40 hex digits; a version is not a whole number; the bundle's format or version differs from `FORMAT` or `VERSION` of the bundle reader |
| L2 vendor pins | A vendor format names no `<file>:<key>`; a pinned file is missing or lacks the key with a value; a pin names a file outside the tree; a vendor format has a version key |
| G1 goldens | `test/fixtures/golden/evidence-bundle/v<evidence_bundle_version>/` or `test/fixtures/golden/station-record/v<station_record_version>/` is missing or empty |
| F1 no removal | The freeze record is malformed, its first section has no `pin` line, a section has more than one, a `pin` line names something other than `go-xkms`, or a surface of the first section is not in the list |
| F2 majors | A surface of the first section has another major in the list. The versions are whole numbers, so the number is the major; `none` equals only `none`; the bundle's format is compared as a whole. `hdp_device_side_release` and `hdp_device_side_commit` are not compared here; B6 below holds the go-xkms MAJOR |
| F3 golden digests | A golden of any section is missing, is not a regular file of the tree, or has another digest. A golden the record does not name is no fault |

`make hdp-boundary-check` (B6) holds the go-xkms pin to the list: it fails when
there is no list, or `hdp_device_side_release` or `hdp_device_side_commit` differs
from the tag or `SRCREV` of the xkmsd recipe (`none` for both when the recipe
names no tag or the tree holds no recipe). A new go-xkms release changes the tag,
`SRCREV`, `PV` and the list in one commit. With a freeze record in the tree, B6
also fails when the MAJOR of the recipe's tag is not the one in the `pin` line of the
record's first section; a newer MINOR, PATCH or candidate of the same MAJOR passes.
It fails too when the tag has no MAJOR (`none` included), when that line is missing,
repeated or malformed, and when the record is not a regular file of the tree. B5 of the same check fails when an xkmsd
recipe does not fetch go-xkms at a release tag.

## Golden evidence bundles

`test/fixtures/golden/evidence-bundle/v1/` holds two cases, `rsa-ek-v2` (response
version 2, an RSA EK) and `ecc-ek-v3` (response version 3, an ECC EK). Each case is
the collector's own output for patterned inputs: a directory of exactly the six
files of the capture procedure. The signed region and the 96-byte signature the
doubles return sit under `v1.inputs/<case>/`. They hold no key and no signature
made with one. The version directory is named by `evidence_bundle_version`: before
the freeze, a change of the bundle's version adds a new `v<N>` directory and changes
the list in one commit.

## Golden provisioning records

`test/fixtures/golden/station-record/v1/` holds three synthetic records:
`after-a1`, `after-b0` and `before-a1`. Their hashes are patterned and of
the width the silicon revision gives; they hold no key and no signature made with
one. The record checker (`scripts/okp-record-check.py`) accepts each (`--pre-close`
for the last), and every top-level key of each is in the output of its
`--fields` mode.

## Goldens from the freeze

From the freeze a recorded golden, bundle or record, is never edited or removed.
New cases go beside the recorded ones.

`test/public_surface_golden_test.sh` judges a tree in three parts: the bundle
reader, the collector and the record checker. This tree holds no freeze record, so
the test names the cases itself and compares each bundle byte for byte. On a tree
with a record:

- The cases are the `golden` lines of every section, each case once. A recorded path
  that is gone fails, and so does a line that names no bundle or record case. A
  golden the record does not name is not run.
- The reader passes every bundle case. The record checker accepts every record case,
  with `--pre-close` when the case's name starts with `before-`, and its `--fields`
  output holds each top-level key of the case.
- The collector's bundle holds every key and value of the golden, with the same
  types. It may hold more keys, at any level. The test does not run the bundle
  reader on the new bundle. The reader accepts only the keys it knows, at each
  level, so an added key needs a change of the reader too.

The test runs these rules on scratch copies of the tree that hold a record.

Tests: `test/public_surface_check_test.sh`,
`test/public_surface_golden_test.sh` (the reader passes every case; the collector
writes each bundle, byte for byte on a tree without a freeze record) and
`test/integration/public_surface_stability_test.sh`.

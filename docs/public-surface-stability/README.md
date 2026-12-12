# Public surface stability

The public surfaces of this repository, each with its version, and the guards that fail the build on an incompatible
change. The SPEC row is `public-surface-stability`; the plan is [759.md](../plans/759.md).

## The list

[`public-surface/surfaces.lock`](../../public-surface/surfaces.lock) is the one place a version is listed: `key=value`
lines, parsed and never sourced. A commit that changes a surface changes its version there in the same commit: a
commit that moves the xkmsd recipe to another go-xkms tag or `SRCREV` changes `hdp_device_side_release` and
`hdp_device_side_commit` with it, or B6 of `make hdp-boundary-check` fails.

| Surface | Key | Version | State |
|---|---|---|---|
| The device side of the `hsm-device-protocol` wire protocol | `hdp_device_side_release`, `hdp_device_side_commit` | The go-xkms release the xkmsd recipe pins (`tag=` and `SRCREV` of [`xkmsd_git.bb`](../../platform-image/recipes-security/xkmsd/xkmsd_git.bb)) | go-xkms defines the protocol (go-xkms #1521); this repository defines none. Whether the protocol carries a version of its own is go-xkms's to answer |
| The endorsement evidence bundle | `evidence_bundle_format`, `evidence_bundle_version` | `trusted-imx95/endorse-evidence`, version 1, in band ([evidence-bundle.md](../device-lifecycle/evidence-bundle.md)) | Proposed |
| The provisioning record | `station_record_version` | 1: the [Fields](../oem-key-provisioning/record-format.md#fields) table of `record-format.md`. The record carries no version in band | Proposed |
| The platform image's update interface | `update_interface_version` | `none` | No update path exists yet ([architecture.md](../platform-image/architecture.md#missing)) |

Vendor formats are the vendor's: they are pinned, and never given a version here. Each is listed as `<file>:<key>`
pins, and each pinned file holds the key with a value.

| Vendor format | Key | Pins |
|---|---|---|
| The boot container | `vendor_pin_boot_container` | `spsdk` of `scripts/ahab/requirements.txt`; `ele_version`, `uboot_commit` and `meta_imx_commit` of `boot-container/inputs.lock` |
| The enclave's messages | `vendor_pin_enclave_messages` | `ELE_COMMIT` and `ELE_ARCHIVE_SHA256` of `secure-key-handling/ele-lib.lock`; `ele_version` of `boot-container/inputs.lock` |

## The two regimes

| Rule | Before the version 1 release-candidate freeze | From the freeze |
|---|---|---|
| Each surface listed with its version | Holds | Holds |
| Vendor formats pinned, not versioned | Holds | Holds |
| A surface may change with no compatibility or migration code | Yes: the change replaces the version in the same commit | No |
| No removal or incompatible change within a major version; additive change only | Not yet: F1 to F3 and the major part of B6 print `pre-freeze` and pass | Holds from the commit that adds `public-surface/freeze.lock` (F1 to F3, B6) |
| A deprecation period stated in the release notes | Not yet | Holds |
| An upgrade from the previous release tested in CI | Not yet | Holds |

## The guards

| Guard | What fails the build | Run it |
|---|---|---|
| The list | A surface without a version, `none` for any surface but the update interface, an unknown key, a vendor format given a version, or a vendor pin whose file or key is gone (L1, L2); no golden case under `test/golden/evidence-bundle/v<evidence_bundle_version>/` or `test/golden/station-record/v<station_record_version>/`, or anything there but case directories (bundles) or `<case>.json` files (records) (G1); from the freeze, a surface of the freeze record gone from the list or a record that is not well formed (F1), a surface whose major is not the recorded one (F2), a golden of the record edited, removed or replaced by a symlink (F3) | `make public-surface-check` (`PSS_TREE=<dir>` checks another tree; a path holding a dollar sign goes through the environment only) |
| The golden evidence bundles | A golden case that `make device-lifecycle-capture-check` fails, whose bundle carries another format or version than the list, or whose `d3-bundle.json` the current collector no longer writes byte for byte from the case's inputs (from the freeze: whose bundle lacks a key or value of the golden; an added key passes) | `bash test/public_surface_golden_test.sh` |
| The golden provisioning records | A golden record that `test/okp/record-check.py` refuses (a `pre-close-*` case in `--pre-close` mode), or a top-level key of the goldens that is not a field the checker prints with `--fields`, or a field it prints that no golden holds | `bash test/public_surface_golden_test.sh` |
| The protocol boundary | A wire protocol or xkmsd defined here, or the row's facts broken (B1 to B4); a list that is missing or names another go-xkms release or commit than the xkmsd recipes pin, or a recipe whose tag or `SRCREV` is a variable or `AUTOREV` (B6); from the freeze, a recipe whose go-xkms tag is not of the major a section of the freeze record holds (B6) | `make hdp-boundary-check` |

`make integration-test-public-surface-stability` runs the list and boundary guards through `make` on the repository and
on trees that break the list, one of them a list that names another go-xkms release than the recipe and one that
raises the evidence bundle's and the record's versions without goldens of the new version.

The goldens are synthetic captures of board step D3 ([evidence-bundle.md](../device-lifecycle/evidence-bundle.md)).
Before the freeze, a commit that changes the bundle's fields raises `evidence_bundle_version`, moves or regenerates the
goldens under the new version's directory with the changed collector, and changes the capture check with them, all in
the same commit; the old version's goldens go. The golden records are synthetic records written to the
[Fields](../oem-key-provisioning/record-format.md#fields) table; a change to that table changes the checker and the
goldens in the same commit, and raises `station_record_version` when a field is removed or changes meaning. The guard
still to come is in the plan: an update from the previous release's image.

## The freeze record

`python3 scripts/public-surface-check.py --freeze-record <release> .` prints, for a tree whose checks all pass, the
record section of the release and writes nothing: a `release <release>` line, one `surface <key> <value>` line per
surface of the list, and one `golden <sha256> <path>` line per file under `test/golden/`. The freeze commit adds it as
`public-surface/freeze.lock` when the owner declares the freeze; this repository holds none yet. A later release of
the same major appends its section; a new major replaces the file. With the record in the tree:

- F1: every surface a section records is still in the list; a line that is not a `release`, `surface` or `golden`
  line, a release recorded twice, or a release recording no surface fails.
- F2: each surface keeps the major every section records: the leading number of the go-xkms release and of the update
  interface's version, and the whole bundle format, bundle version and record version. The go-xkms commit may move.
- F3: every recorded golden is a regular file with the recorded sha256. New golden cases may be added beside them.
- B6 of `make hdp-boundary-check`: every go-xkms tag the xkmsd recipes pin has the recorded major.
- The golden test compares the collector's bundle with each golden additively: every key and value of the golden is
  in it.

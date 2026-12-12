# public-surface-stability

> **Status: PROPOSED** · Scope: trusted-imx95 · Last verified: 2026-12-12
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
| No removal or incompatible change within a major version | Not yet: F1 to F3 and the major part of B6 print `pre-freeze` and pass | Binds from the commit that adds `public-surface/freeze.lock` (F1 to F3, B6) |
| A deprecation period stated in the release notes | Not yet | Binds |
| An upgrade from the previous release tested in CI | Not yet | Binds |

The first two rules are built, and the checks of the third, which bind from the freeze. The freeze is not declared in
this tree.

## Guards

`make public-surface-check` (`PSS_TREE=<dir>`, default this repository; a path
holding a dollar sign only through the environment, never on the command line)
prints one line per check and exits 0 only when none fails, 1 when one fails,
2 when the tree is unreadable.

| Check | Fails when |
|---|---|
| L1 surfaces | A surface has no version; `none` is listed for a surface other than the update interface; a key is unknown or repeated; the bundle's format or version differs from `FORMAT` or `VERSION` of the bundle reader |
| L2 vendor pins | A vendor format names no `<file>:<key>`; a pinned file is missing or lacks the key with a value; a vendor format has a version key |
| G1 goldens | `test/fixtures/golden/evidence-bundle/v<evidence_bundle_version>/` or `test/fixtures/golden/station-record/v<station_record_version>/` is missing or empty |
| F1 no removal | From the freeze: a surface a section of the freeze record holds is gone from the list, or the record is not well formed |
| F2 majors | From the freeze: a surface's major is not the one the freeze record holds |
| F3 golden digests | From the freeze: a golden of the freeze record is edited, removed or replaced by a symlink |

`make hdp-boundary-check` (B6) holds the go-xkms pin to the list: it fails when
there is no list, or `hdp_device_side_release` or `hdp_device_side_commit` differs
from the tag or `SRCREV` of the xkmsd recipe (`none` for both when the recipe
names no tag or the tree holds no recipe). A new go-xkms release changes the tag,
`SRCREV`, `PV` and the list in one commit.
From the freeze, B6 also fails when a go-xkms tag the xkmsd recipes pin is not of
the major a section of the freeze record holds.

## The freeze record

`python3 scripts/public-surface-check.py --freeze-record <release> .` prints, for a tree whose checks all pass, the
record section of the release and writes nothing: a `release <release>` line, one `surface <key> <value>` line per
surface of the list, and one `golden <sha256> <path>` line per file under `test/fixtures/golden/`. The freeze commit
adds it as `public-surface/freeze.lock` when the owner declares the freeze; this repository holds none yet, and F1 to
F3 and the major part of B6 print `pre-freeze` and pass. A later release of the same major appends its section; a new
major replaces the file. With the record in the tree:

- F1: every surface a section records is still in the list; a line that is not a `release`, `surface` or `golden`
  line, a release recorded twice, or a release recording no surface fails.
- F2: each surface keeps the major every section records: the leading number of the go-xkms release and of the update
  interface's version, and the whole bundle format, bundle version and record version. The go-xkms commit may move.
- F3: every recorded golden is a regular file with the recorded sha256. New golden cases may be added beside them.
- B6 of `make hdp-boundary-check`: every go-xkms tag the xkmsd recipes pin has the recorded major.
- The golden test compares the collector's bundle with each golden additively: every key and value of the golden is
  in it.

## Golden evidence bundles

`test/fixtures/golden/evidence-bundle/v1/` holds two cases, `rsa-ek-v2` (response
version 2, an RSA EK) and `ecc-ek-v3` (response version 3, an ECC EK). Each case is
the collector's own output for patterned inputs: a directory of exactly the six
files of the capture procedure. The signed region and the 96-byte signature the
doubles return sit under `v1.inputs/<case>/`. They hold no key and no signature
made with one. The version directory is named by `evidence_bundle_version`: a
change of the bundle's version adds a new `v<N>` directory and changes the list in
one commit.

## Golden provisioning records

`test/fixtures/golden/station-record/v1/` holds three synthetic records:
`after-a1`, `after-b0` and `before-a1`. Their hashes are patterned and of
the width the silicon revision gives; they hold no key and no signature made with
one. The record checker (`test/okp/record-check.py`) accepts each (`--pre-close`
for the last), and every top-level key of each is in the output of its
`--fields` mode.

Tests: `test/public_surface_check_test.sh`,
`test/public_surface_golden_test.sh` (the reader passes every case; the collector
writes each bundle byte for byte) and
`test/integration/public_surface_stability_test.sh`.

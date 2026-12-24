# public-surface-stability

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-23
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
| No removal or incompatible change within a major version | Not yet | Binds |
| A deprecation period stated in the release notes | Not yet | Binds |
| An upgrade from the previous release tested in CI | Not yet | Binds |

Only the first two rules are built. The freeze is not declared in this tree.

## Guards

`make public-surface-check` (`PSS_TREE=<dir>`, default this repository; a path
holding a dollar sign only through the environment, never on the command line)
prints one line per check, and the faults under a check that fails. The script
behind it, `scripts/public-surface-check.py`, exits 0 only when none fails, 1 when
one fails or the list is missing, and 2 on a usage error or when the tree or the
list cannot be read. `make` returns 2 for either failure.

| Check | Fails when |
|---|---|
| L1 surfaces | A surface has no version; `none` is listed for a surface other than the update interface; a line is not `key=value`; a key is unknown or repeated; the commit is not 40 hex digits; a version is not a whole number; the bundle's format or version differs from `FORMAT` or `VERSION` of the bundle reader |
| L2 vendor pins | A vendor format names no `<file>:<key>`; a pinned file is missing or lacks the key with a value; a pin names a file outside the tree; a vendor format has a version key |
| G1 goldens | `test/fixtures/golden/evidence-bundle/v<evidence_bundle_version>/` or `test/fixtures/golden/station-record/v<station_record_version>/` is missing or empty |

`make hdp-boundary-check` (B6) holds the go-xkms pin to the list: it fails when
there is no list, or `hdp_device_side_release` or `hdp_device_side_commit` differs
from the tag or `SRCREV` of the xkmsd recipe (`none` for both when the recipe
names no tag or the tree holds no recipe). A new go-xkms release changes the tag,
`SRCREV`, `PV` and the list in one commit.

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

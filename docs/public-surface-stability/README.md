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
| No removal or incompatible change within a major version; additive change only | Not yet | Holds |
| A deprecation period stated in the release notes | Not yet | Holds |
| An upgrade from the previous release tested in CI | Not yet | Holds |

## The guards

| Guard | What fails the build | Run it |
|---|---|---|
| The list | A surface without a version, `none` for any surface but the update interface, an unknown key, a vendor format given a version, or a vendor pin whose file or key is gone | `make public-surface-check` (`PSS_TREE=<dir>` checks another tree; a path holding a dollar sign goes through the environment only) |
| The protocol boundary | A wire protocol or xkmsd defined here, or the row's facts broken (B1 to B4); a list that is missing or names another go-xkms release or commit than the xkmsd recipes pin, or a recipe whose tag or `SRCREV` is a variable or `AUTOREV` (B6) | `make hdp-boundary-check` |

`make integration-test-public-surface-stability` runs both guards through `make` on the repository and on trees that
break the list, one of them a list that names another go-xkms release than the recipe. The guards still to come are
in the plan: golden evidence bundles and provisioning records that the current tools read, the rules that bind from the freeze, and an
update from the previous release's image.

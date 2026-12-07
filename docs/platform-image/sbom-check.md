# Image SBOM check

[`scripts/platform-image-sbom-check.py`](../../scripts/platform-image-sbom-check.py)
checks offline that each target's Yocto SPDX 3.0 image SBOM (`.spdx.json`)
describes the package manifest (`.manifest`) published next to it, and that
every package names a declared licence. It reads build outputs only, writes
nothing and decides no licence policy. The shipped SBOM form stays the owner's
Q6 ([build.md](build.md)).

The other SBOM checks do not cover this:
`scripts/platform-image-verify.sh` checks that the SBOM is listed and hashed,
and `scripts/platform-image-repro-compare.sh` compares two SBOMs after
normalising them. Neither checks that the SBOM agrees with the image's own
package list. For a key-custody device the SBOM is the record an auditor
receives, so it is checked against the manifest before anyone relies on it.

## Checks

Each target prints `PASS|FAIL|INFO <check>: <detail>` lines, then
`SUMMARY sbom: PASS|FAIL`. The exit code is 0 when every target passes, 1 on
any FAIL, and 2 on a usage error or unreadable input.

| Check | Rule | What a PASS proves |
| --- | --- | --- |
| `manifest-in-sbom` | Every manifest package is an installed package of the SBOM (see below) with the same name and version. A miss, a package present in the SBOM but not installed, or a version mismatch FAILs, naming the package and both versions. More than one installed record with the package's name FAILs too, listing their versions: the rootfs installs one package per name, so one matching record must not hide another. | The SBOM records every package the image installs, at the version installed. |
| `sbom-in-manifest` | Every installed package of the SBOM is in the manifest. An extra one FAILs. An SBOM with no rootfs build FAILs. | The SBOM claims no package the image does not install. |
| `declared-licence` | Every installed record of every manifest package has a `hasDeclaredLicense` relationship to a licence expression that is neither empty nor `NOASSERTION`. | Every installed package names a declared licence. |
| `licence-summary` | INFO only: the count of packages per licence expression; every package whose expression holds a `GPL-3.0`, `LGPL-3.0` or `AGPL` identifier (`gpl3:`); every `CLOSED` or `NONE` package (`closed:`); every `LicenseRef-` package (`licenseref:`); the count of packages with a concluded licence. | Nothing: it reports facts for the owner. |
| `json` | An SBOM that is not JSON, or has no `@graph` list, exits 2. A manifest line that is not `<package> <arch> <version>` exits 2 too. | The input is readable. |

### Version rule

The manifest holds the package manager's version. The platform image uses
`package_ipk` (`platform-image/conf/local.conf.template`), whose version is
`[epoch:]PKGV-PKGR`. The SBOM holds `SPDX_PACKAGE_VERSION`, which defaults to
`PV`. The versions match when they are equal, or when the manifest version,
with its epoch and its last `-<release>` dropped, equals the SBOM version. A
recipe whose `PKGV` differs from `PV` therefore FAILs `manifest-in-sbom`; such
a FAIL is a real gap between the two records, not a checker fault.

### Licence summary

Which licences the device may ship (for example GPL-3.0 code on a device whose
boot chain is locked) is the owner's decision, recorded against the
platform-image row of the specification's [Features](../SPEC.md#features)
table. The check never FAILs on a licence identifier; it lists the facts the
owner needs to decide.

## OE-core graph shape

All citations are OpenEmbedded-Core at
`5d1aa5c806c061a2994f4decb59016610f093213`, the
`layer_openembedded_core_commit` that `platform-image/manifest.lock` pins.
Only element, field and relationship names are used here.

| Fact | Source |
| --- | --- |
| Each package is a `software_Package` with `name` (the package name) and `software_packageVersion`, primary purpose `install`; it has a `hasDeclaredLicense` relationship to a `simplelicensing_LicenseExpression`, and a `hasConcludedLicense` one only when `SPDX_CONCLUDED_LICENSE` is set. | `meta/lib/oe/spdx30_tasks.py` lines 807-1125 (`create_spdx`) |
| `SPDX_PACKAGE_VERSION` defaults to `PV`. | `meta/classes/create-spdx-3.0.bbclass` line 137 |
| The licence expression text is `simplelicensing_licenseExpression`; OE `&` becomes `AND`, `\|` becomes `OR`, `CLOSED` becomes `NONE`, and a name outside the SPDX list becomes `LicenseRef-<name>`. | `meta/lib/oe/spdx30_tasks.py` lines 37-136 (`add_license_expression`); `meta/lib/oe/sbom30.py` lines 571-618 (`new_license_expression`) |
| The rootfs is a `software_Package` of primary purpose `archive`; a `build_Build` (build type ending `/rootfs`) has a `hasOutput` relationship, scope `build`, to it. | `meta/lib/oe/spdx30_tasks.py` lines 1345-1418 (`create_rootfs_spdx`); `meta/lib/oe/sbom30.py` lines 774-811 (`new_task_build`) |
| That build has a `hasInput` relationship, scope `build`, to every installed package. The checker treats exactly these packages as installed. | `meta/lib/oe/spdx30_tasks.py` lines 1306-1342 (`collect_build_package_inputs`) |
| Relationships carry `from` (one id) and `to` (a list of ids). | `meta/lib/oe/sbom30.py` lines 518-557 (`_new_relationship`) |
| The image SBOM's root elements are the rootfs package and the image files; the rootfs document, build and relationships included, is merged in whole. | `meta/lib/oe/spdx30_tasks.py` lines 1521-1570 (`create_image_sbom_spdx`); `meta/lib/oe/sbom30.py` lines 1118-1168 (`create_sbom`) and 853-918 (`expand_collection`) |
| A manifest line is `<package> <arch> <version>`. | `meta/lib/oe/utils.py` lines 430-462 (`format_pkg_list`, the `ver` format) |

Other `software_Package` elements can reach the image SBOM through the merged
documents, so "installed" is decided by the rootfs build's `hasInput`
relationship, not by the element type alone.

## Running it

On a published output directory (read only; the file names come from
`SHA256SUMS` when present). Every stem that names a `.manifest`, a `.spdx.json`
or an image file (`<image>-<machine>.rootfs[-<version>].<suffix>`) is a
target, and each target needs both `<stem>.manifest` and `<stem>.spdx.json`:

```sh
python3 scripts/platform-image-sbom-check.py --out .platform-image/out
```

On one pair:

```sh
python3 scripts/platform-image-sbom-check.py --manifest IMAGE.manifest --sbom IMAGE.spdx.json
```

With `--out` each target starts with a `TARGET <stem>` line. A target missing
its manifest or its SBOM (for example a debug image published with an SBOM but
no manifest) exits 2, naming it; it is never skipped.

The test, `test/platform_image_sbom_check_test.sh`, builds synthetic manifests
and SPDX 3.0 graphs in this shape at run time; no real SBOM is committed.

## Real read

The checker read the SBOMs of two real `--repro` builds
([real-build-checks.md](real-build-checks.md#checks-on-each-build)): PASS after the fix in that record's finding 2
(the version of a git recipe), 98 manifest packages, all in the SBOM, all with a declared licence. The same finding
notes that the path to a package's own source is tested against fixtures only. That record carries neither the FAIL
lines before the fix nor the licence counts.

# fTPM board check (ROADMAP "ftpm", item (c))

**Not run on the board yet.** This page describes the host-side check of
captured `tpm2-tools` output and the read-only capture the coordinator runs
later on the debug image. `scripts/ftpm-board-check.py` reads files only and
runs no TPM command; `test/ftpm_board_check_test.sh` proves it against
fixtures it writes at run time.

## Pinned sources

Every fact below is cited by file and line at these revisions, or by TCG
document, version and section. No source text is copied.

| Source | Revision | Pinned by |
| --- | --- | --- |
| `optee_ftpm` | `a09269b15de635e1816fe832e26adfbfb44c5455` (tag 4.10.0) | `SRCREV_ftpm`, `platform-image/recipes-security/optee/optee-ftpm_4.10.0.bb` |
| `ms-tpm-20-ref` | `98b60a44aba79b15fcce1c0d1e46cf5918400f6a` | `SRCREV_mstpm`, same recipe |
| `meta-security` | `c0d1d6200e7a84c39fb940cb1f22aad4b0b3d808` | `platform-image/manifest.lock` |
| `tpm2-tools` | 5.7 (tag commit `c6e182cf690ca0022b77fe7d3c174659917a7e7e`) | `meta-tpm/recipes-tpm2/tpm2-tools/tpm2-tools_5.7.bb:9-11` in meta-security: the 5.7 release tarball by SHA-256; the cited files in the tarball are identical to the tag |

TCG documents: *TCG EK Credential Profile for TPM Family 2.0, Level 0*,
Version 2.5 Revision 2 (January 2022); *TCG TPM v2.0 Provisioning Guidance*,
Version 1.0 Revision 1.0 (March 2017); *Registry of Reserved TPM 2.0 Handles
and Localities*, Version 1.1 Revision 1.00 (February 2019).

## The checks

Each check prints `PASS|FAIL|INFO|SKIP <check>: <detail>`; the run ends with
`SUMMARY ftpm-board: PASS|FAIL|INCOMPLETE`, naming any failed or skipped
check. Exit 0 is a pass, with every check run and passed; 1 a fail; 2 a usage
error or a capture the script cannot parse; 3 `INCOMPLETE`, nothing failed but
a check was skipped. A board passes only with both EK captures, before and
after the reboot.

| Check | What it proves | Source |
| --- | --- | --- |
| `pin` (INFO) | Which `optee_ftpm` and `ms-tpm-20-ref` revisions the expected values belong to. The script keeps one row per pinned `SRCREV_ftpm`; a recipe at a revision it has no row for, or a different `SRCREV_mstpm`, stops the check with exit 2, so a recipe bump cannot pass against stale values. | the recipe's `SRCREV_ftpm` and `SRCREV_mstpm` |
| `family` | `TPM2_PT_FAMILY_INDICATOR` is 2.0 (raw `0x322E3000`). | ms-tpm-20-ref `TPMCmd/tpm/include/TpmTypes.h:291-292`, `TPMCmd/tpm/src/support/PropertyCap.c:63-66`; tpm2-tools `tools/tpm2_getcap.c:321-326` |
| `manufacturer` | The TPM that answers is the fTPM TA: manufacturer `MSFT`, vendor strings `SSE ` and `fTPM`, strings 3 and 4 zero. A FAIL names the manufacturer and vendor strings that answered instead. The reference implementation's own default (`xCG `) fails too: `optee_ftpm` forces its own header ahead of the reference's (same include guard). | optee_ftpm `reference/include/VendorString.h:36-37, 43, 59-62`, `sub.mk:12`; ms-tpm-20-ref `TPMCmd/tpm/include/VendorString.h:36-37, 59`, `PropertyCap.c:84-114` (zero when undefined: 97, 105, 113), byte order `TPMCmd/tpm/include/swap.h:38-63`; tpm2-tools `tools/tpm2_getcap.c:344-375` |
| `firmware` | `TPM2_PT_FIRMWARE_VERSION_1` and `_2` are `0x20180710` and `0x00105300`, the pinned TA's. The TPM stores the version in its NV when it manufactures the NV and reports the stored value, so a mismatch means another TA build, or NV first manufactured by one. | optee_ftpm `reference/include/VendorString.h:79, 84`, `fTPM.c:167-181`; ms-tpm-20-ref `TPMCmd/tpm/src/support/Manufacture.c:114-121`, `PropertyCap.c:120-126`; tpm2-tools `tools/tpm2_getcap.c:380-387` |
| `pcr-sha256` | A sha256 bank is allocated with all 24 PCRs, which measured boot (item (e)) extends. Other banks are INFO. | ms-tpm-20-ref `TPMCmd/tpm/include/TpmProfile.h:125`, default allocation `TPMCmd/tpm/src/subsystem/PCR.c:252-267`; tpm2-tools `lib/pcr.c:429-466` |
| `ek-handle` | The EK handle (default `0x81010001`) lies in the endorsement primary key range `0x81010000`-`0x810100FF`; with `--getcap-handles`, it is also listed persistent. | Provisioning Guidance §7.8, Table 2 (the EK at `0x81010001`); Handle Registry, Table 11 (the range); EK Credential Profile §2.2.1.7 and §2.2.1.8 (discovery, handle offsets); tpm2-tools `tools/tpm2_getcap.c:742-747` |
| `ek-present` | `tpm2_readpublic` returned a public area at the handle. An empty capture, or one holding only a tool error, is a FAIL: the EK is missing. | tpm2-tools `tools/tpm2_readpublic.c:44-49, 61-67` |
| `ek-template` | The key at the handle is the default EK: type, name algorithm sha256, attributes `fixedTPM`, `fixedParent`, `sensitiveDataOrigin`, `adminWithPolicy`, `restricted`, `decrypt` (raw `0x300b2`), AES-128 CFB, a null scheme, PolicySecret(TPM_RH_ENDORSEMENT) as its policy (computed by the script at run time), and RSA 2048 with exponent 65537 (`--ek-type rsa`, the default) or NIST P-256 with a null KDF (`--ek-type ecc`). | EK Credential Profile Annex B.3.3 (Template L-1) and B.3.4 (Template L-2), B.3.2 (PolicyA); tpm2-tools `tools/tpm2_createek.c:25-32, 34, 136, 140`, printed by `lib/tpm2_util.c:385-396, 457-562` |
| `ek-persistence` | With `--ek-after-reboot`, the EK's name and whole public area are identical after a plain reboot. A difference, or no EK after the reboot, is a FAIL with "NV lost or reset": with the NV on REE FS storage (the recipe's default, `TRUSTED_IMX95_FTPM_NV ?= "reefs"`), this is the first sign the NV was lost or reset. Without the second capture the check is `SKIP`, SUMMARY names it and the run is `INCOMPLETE` (exit 3), never a pass. | the two `tpm2_readpublic` captures |

The parser keeps only the field names and short tokens it needs:
`TPM2_PT_*` keys with their `raw:` values, the `selected-pcrs:` bank lines,
and the `readpublic` keys (`name`, `name-alg`, `attributes`, `type`, `bits`,
`exponent`, `curve-id`, `kdfa-alg`, `scheme`, `sym-alg`, `sym-mode`,
`sym-keybits`, `rsa`, `x`, `y`, `authorization policy`). It compares raw
numbers, not the printed strings, so the check does not depend on how
tpm2-tools renders a vendor string with spaces in it. In the
`properties-fixed` capture, a line indented four spaces or more under a
property is a nested display value and is skipped, never read as that
property's `raw:`; tpm2-tools 5.7 prints none (`tools/tpm2_getcap.c:259-267,
320-513`), and the test runs a complete 5.7-layout capture and one with such
lines.

## The capture (read only, debug image)

The debug image (`trusted-imx95-image-debug.bb`) installs `tpm2-tools`. The
coordinator runs these on the board, once before and once after a plain
reboot, and copies the files to the host. Every command reads; none writes
the TPM.

```sh
export TPM2TOOLS_TCTI=device:/dev/tpmrm0
tpm2_getcap properties-fixed  > getcap-fixed.yaml
tpm2_getcap pcrs              > getcap-pcrs.yaml
tpm2_getcap handles-persistent > getcap-handles.yaml
tpm2_readpublic -c 0x81010001 > ek.yaml
```

After `reboot`, the same `tpm2_readpublic` into `ek-after-reboot.yaml` (and,
to see that nothing else moved, the three `tpm2_getcap` captures again).
Then, on the host:

```sh
scripts/ftpm-board-check.py --getcap-fixed getcap-fixed.yaml \
    --getcap-pcrs getcap-pcrs.yaml --getcap-handles getcap-handles.yaml \
    --ek ek.yaml --ek-after-reboot ek-after-reboot.yaml
```

Not in the capture: `tpm2_clear`, `tpm2_evictcontrol`, `tpm2_nvdefine`,
`tpm2_changeauth` or any other command that changes the TPM.

**If no EK is persistent yet** (`ek.yaml` is empty, `ek-present` fails),
the EK has to be created first. `tpm2_createek -c 0x81010001 -G rsa` makes
the EK persistent and so writes the TPM's NV; it needs the coordinator's
go-ahead before it runs. The EK is derived from the endorsement seed, so a
transient EK created before and after a reboot would also show whether the
seed survived; that, too, is a TPM command beyond a read and needs the same
go-ahead.

## Not covered here

- The run itself: nothing in this page has run on the board.
- The EK certificate (item (d), go-xkms endorse-01) and measured boot
  (item (e)).
- The kernel's `tpm_ftpm_tee` driver and `/dev/tpmrm0` being present: a
  capture that exists implies them, and the script does not check for them.

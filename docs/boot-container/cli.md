# Boot container commands

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

The make targets and scripts that build, sign, check and place the i.MX 95 boot
container. Every command here runs on a host. None of them writes a fuse,
changes a life cycle or programs an RPMB key. The only one that can reach a
board is [`nxpele-ro.sh`](#nxpele-rosh), which lets reads through and refuses
everything else.

The pages behind the commands: [architecture.md](architecture.md) (the
containers and the acceptance stages), [signing-pipeline.md](signing-pipeline.md)
(signing and policy), [boot-image.md](boot-image.md) (the assembled image),
[ele-events.md](ele-events.md), [ele-commit-path.md](ele-commit-path.md) and
[uboot-posture.md](uboot-posture.md).

## Common rules

Run the commands from the root of the clone.

- **SPSDK.** The commands that build, sign or parse a container use SPSDK
  3.15.0 from the environment [`spsdk-venv.sh`](#spsdk-venvsh) makes. The first
  run needs `python3` with `pip`, and network access.
- **Work files.** Keys and work files go to a temporary directory, deleted on
  exit. Where a script checks this, it stops when that directory is inside the
  clone: set `TMPDIR` to a directory outside it.
- **Test keys.** The `*-test` targets make throwaway keys for each run. An SRK
  table hash such a run prints is never a value for a device.
- **Exit codes under make.** Make reports exit code 2 for every failed recipe.
  Run the script directly to see its own code.

These environment variables apply to several commands:

| Variable | Type | Default | Read by |
|---|---|---|---|
| `AHAB_TEST_CURVE` | `secp256r1` or `secp384r1` | `secp384r1` | `sign-test.sh`, `hsm-sign-test.sh`, `boot-image.sh`, `srk-hash-check.sh`; any other value is refused before a key is made |
| `AHAB_TEST_PQC` | `mldsa65` or `mldsa87` | unset: ECDSA only | `hsm-sign-test.sh`; it needs the `secp384r1` curve, and any other value is refused before a key is made |
| `AHAB_OUT_DIR` | directory | unset: the container is not kept | `sign-test.sh`, `hsm-sign-test.sh` |
| `SPSDK_VENV` | directory outside the clone | see [`spsdk-venv.sh`](#spsdk-venvsh) | every command that uses SPSDK |
| `TMPDIR` | directory outside the clone | the system default | every command that makes a work directory |

## Make targets

### Test targets

None of these needs a board, and none takes an argument. A target succeeds with
exit code 0 and fails with 2.

| Target | Runs | Variables |
|---|---|---|
| `ahab-sign-test` | [`sign-test.sh`](#sign-testsh): build, sign and verify one container | `AHAB_OUT_DIR`, `AHAB_TEST_CURVE` |
| `ahab-m7-test` | `sign-test.sh m7`: the same with one Cortex-M7 image entry | `M7_PAYLOAD` (file, optional), `AHAB_OUT_DIR`, `AHAB_TEST_CURVE` |
| `ahab-hsm-test` | [`hsm-sign-test.sh`](#hsm-sign-testsh): the key stays in a test HSM | `AHAB_OUT_DIR`, `AHAB_TEST_CURVE`, `AHAB_TEST_PQC` |
| `ahab-policy-test` | `test/ahab_policy_test.sh`: [`policy-check.sh`](#policy-checksh) on a test container | |
| `ahab-tamper-test` | `test/ahab_tamper_test.sh`: altered containers must fail `nxpimage ahab verify` | |
| `ahab-accept-test` | `test/ahab_accept_test.sh`: [`accept.sh`](#acceptsh) on the [negative fixtures](architecture.md#negative-fixtures) N1 to N13 and P1 | |
| `ahab-wic-place-test` | `test/ahab_wic_place_test.sh`: [`wic-place.sh`](#wic-placesh) on a small image file | |
| `boot-image-test` | `boot-image-inputs`, then [`boot-image.sh`](#boot-imagesh): the whole image on a test PKI | `BI_OUT` and the input variables below |
| `boot-image-sign-test` | `test/boot_image_sign_test.sh`: [`boot-image-sign.sh`](#boot-image-signsh) against a test HSM on the loopback address | |
| `ele-event-codes-check` | see [below](#ele-event-codes-check) | `ELE_UBOOT_ARCHIVE` |
| `integration-test-boot-container` | all of the above, see [below](#integration-test-boot-container) | those of the targets it runs |

```sh
AHAB_OUT_DIR=/path/to/output make ahab-sign-test
```

### `integration-test-boot-container`

Runs, in this order: `ahab-sign-test`, `ahab-m7-test`, `ahab-hsm-test`,
`ahab-policy-test`, `ahab-tamper-test`, `ahab-accept-test`,
`ahab-wic-place-test`, `boot-image-test`, `boot-image-sign-test` and
`ele-event-codes-check`.

It stops at the first failure and prints
`integration-test-boot-container: FAIL <target>`. When all pass, the last line
is `integration-test-boot-container: OK`.

```sh
make integration-test-boot-container
```

### `ele-event-codes-check`

Compares the code tables in `scripts/ele-event-codes.txt` with U-Boot's
`ele_ahab.c` at the commit `boot-container/inputs.lock` pins. The archive is
fetched over HTTPS when the file is absent, and used only when its SHA-256 is
the pinned one.

| Variable | Type | Default | Meaning |
|---|---|---|---|
| `ELE_UBOOT_ARCHIVE` | file outside the clone | `${XDG_CACHE_HOME:-~/.cache}/trusted-imx95/uboot-imx-<commit>.tar.gz` | the U-Boot archive |

The recipe fails on a lock value it cannot read, an archive path inside the
clone, a failed fetch, a wrong SHA-256, or a difference in the tables. A
difference prints `DIFF` lines. The last line of a completed comparison is
`SUMMARY ele-event-codes: OK; ...` or `SUMMARY ele-event-codes: FAIL; ...`.

```sh
make ele-event-codes-check
```

### Boot image targets

`boot-image-inputs`, `boot-image-test` and `boot-image` share these variables.
The first two put a labelled stand-in where an input is not given; `boot-image`
refuses stand-ins.

| Variable | Type | Default | Meaning |
|---|---|---|---|
| `BI_OUT` | directory | `out/boot-image` in the clone | the published set goes to `BI_OUT/current/`; `boot-image-inputs` and `boot-image-test` collect the inputs in `BI_OUT/inputs`, `boot-image` in its work directory |
| `BI_M7` | file | unset | the Cortex-M7 image of trusted-firmware |
| `BI_PLATFORM_IMAGE` | directory | unset | a platform-image build output, for U-Boot, SPL and OEI |
| `BI_ELE` | file | unset | the enclave firmware container; needs `BI_ELE_LICENCE=accepted` |
| `BI_ELE_LICENCE` | `accepted` | unset | you accept the NXP licence of the enclave firmware |
| `SM_OUT`, `SW_OUT` | directory | `out/system-manager`, `.secure-world/out` | the outputs of `make system-manager` and `make secure-world` |

**`boot-image-inputs`** checks the pins, then collects the inputs with
[`boot-image-inputs.sh`](#boot-image-inputssh).

```sh
make boot-image-inputs BI_PLATFORM_IMAGE=/path/to/platform-image/out
```

**`boot-image-test`** runs `boot-image-inputs` and then `boot-image.sh`. It
publishes `boot-image.bin`, `inputs.txt` and `SHA256SUMS`.

```sh
make boot-image-test BI_OUT=/path/to/output
```

**`boot-image`** signs with an external signer through
[`boot-image-sign.sh`](#boot-image-signsh). It also needs:

| Variable | Type | Default | Meaning |
|---|---|---|---|
| `BI_SIGNER` | SPSDK signature provider string | none, required | who signs O1 and O2; never a key file |
| `BI_SRK_PUBKEYS` | four files, separated by spaces | none, required | the OEM SRK public keys in table order |
| `BI_POLICY` | file | none, required | the reviewed policy file |

```sh
make boot-image \
  BI_SIGNER='type=proxy;host=hsm.example;port=8000;prehash=sha384' \
  BI_SRK_PUBKEYS='srk0.pub srk1.pub srk2.pub srk3.pub' \
  BI_POLICY=/path/to/policy.txt \
  BI_PLATFORM_IMAGE=/path/to/platform-image/out \
  BI_M7=/path/to/m7_image.bin \
  BI_ELE=/path/to/ele-container.img BI_ELE_LICENCE=accepted
```

**`boot-image-place`** puts a signed container into a built image file with
[`wic-place.sh`](#wic-placesh).

| Variable | Type | Default | Meaning |
|---|---|---|---|
| `BI_WIC` | file | none, required | the image file to change |
| `BI_CONTAINER` | file | none, required | the signed container |
| `BI_POLICY` | file | none, required | the policy file |
| `BI_MANIFEST` | file | the default manifest | the manifest |

```sh
make boot-image-place BI_WIC=/path/to/image.wic \
  BI_CONTAINER=out/boot-image/current/boot-image.bin \
  BI_POLICY=/path/to/policy.txt
```

**`boot-image-cyclonedx`** writes the CycloneDX 1.6 SBOM of the container in
`BI_OUT/current` with its eight payloads. Run it in the checkout that built the
set. [The boot container SBOM](../sbom/README.md#the-boot-container-sbom) says what
it holds and refuses.

| Variable | Type | Default | Meaning |
|---|---|---|---|
| `BI_OUT` | directory | `out/boot-image` in the clone | the set is read from `BI_OUT/current/` |
| `SOURCE_DATE_EPOCH` | seconds | none, required | the timestamp of the SBOM |
| `CYCLONEDX` | file | `BI_OUT/boot-image.cdx.json` | the SBOM to write, outside `BI_OUT/current/`; a file there is replaced |

```sh
make boot-image-cyclonedx SOURCE_DATE_EPOCH="$(git log -1 --format=%ct)"
```

## Building and signing

### `boot-image-inputs.sh`

`scripts/boot-image-inputs.sh` checks, fetches or collects the eight inputs of
the boot image.

```text
boot-image-inputs.sh --check | --fetch DIR | --collect DIR [options]
```

One mode is required:

| Mode | What it does |
|---|---|
| `--check` | validates the pins of the lock file and resolves every input; prints one `<file> real\|STAND-IN <source>` line per input; copies and fetches nothing |
| `--fetch DIR` | downloads the pinned U-Boot archive and, when the licence is accepted, the pinned enclave firmware installer; each must have its pinned SHA-256. The installer is neither run nor unpacked |
| `--collect DIR` | copies the eight inputs into `DIR` and writes `DIR/inputs.txt`, one `<name> real\|STAND-IN <sha256>` line each |

All options are optional:

| Option | Type | Default | Meaning |
|---|---|---|---|
| `--platform-image D` | directory | `$BI_PLATFORM_IMAGE`, else stand-ins | U-Boot, SPL and OEI of a platform-image build that matches the pins and is not dirty |
| `--m7 F` | file | stand-in | the Cortex-M7 image; its SHA-256 must be an `m7_sha256` line of the lock file, which also names its source in `m7_repo` and `m7_commit` |
| `--ele F` | file | stand-in | the enclave firmware container; needs the licence, a SHA-256 that is an `ele_container_sha256` line of the lock file, and a file git does not track |
| `--system-manager F` | file | `$SM_OUT/m33_image.bin` when the file exists (refused if that build does not match its lock file), else stand-in | the System Manager image; a file given here is not checked |
| `--bl31 F`, `--tee F` | file | `$SW_OUT/bl31.bin`, `$SW_OUT/tee.bin` when the file exists (refused if that build does not match its lock file), else stand-in | the secure-world images; a file given here is not checked |
| `--accept-ele-licence` | flag | off, or on with `BI_ELE_LICENCE=accepted` | you accept the NXP licence of the enclave firmware |
| `--require-real` | flag | off | fails before anything is copied when an input is a stand-in |
| `--lock FILE` | file | `boot-container/inputs.lock` | the lock file |

`--uboot` is refused: U-Boot comes only from a platform-image build output.

Exit codes: 0 done; 1 refused, failed or wrong usage. `--collect` ends with
129, 130 or 143 when HUP, INT or TERM interrupts it, and removes what it
collected.

```sh
scripts/boot-image-inputs.sh --check
scripts/boot-image-inputs.sh --collect /path/to/inputs --m7 /path/to/m7_image.bin
```

### `boot-image.sh`

`scripts/ahab/boot-image.sh` assembles the boot image on two throwaway key sets
(vendor for V1, OEM for O1 and O2), verifies it and tamper-tests it.

```text
boot-image.sh [--inputs DIR] [--out DIR] [--policy-out FILE]
boot-image.sh verify <image>
boot-image.sh policy <image> <OEM SRK hash> <vendor SRK hash> <policy out>
```

| Option | Type | Default | Meaning |
|---|---|---|---|
| `--inputs DIR` | directory | collected for this run | a directory `boot-image-inputs.sh --collect` wrote |
| `--out DIR` | directory | `out/boot-image` | the set is published in `DIR/current/` |
| `--policy-out FILE` | file | not written | also copies the policy file the run used |

`verify` runs `nxpimage ahab verify` on an image and prints `verify: OK` or
`verify: FAILED`. `policy` writes a policy file from the values of the image
itself. It is a test fixture and never the policy of a release: a policy made
from an image accepts that image.

Exit codes: 0 done or verified; 1 failed, refused or wrong usage. The last line
of a full run is `boot-image-test: OK`.

```sh
scripts/ahab/boot-image.sh --inputs /path/to/inputs --out /path/to/output
scripts/ahab/boot-image.sh verify /path/to/output/current/boot-image.bin
```

### `boot-image-sign.sh`

`scripts/ahab/boot-image-sign.sh` signs O1 and O2 through an external signer,
takes V1 as the vendor delivered it, and publishes the image only when
[`accept.sh`](#acceptsh) accepts it.

```text
BI_SIGNER=... BI_SRK_PUBKEYS=... BI_POLICY=... BI_OUT=... boot-image-sign.sh [input options]
```

| Variable | Type | Default | Meaning |
|---|---|---|---|
| `BI_SIGNER` | `type=<name>;<key>=<value>...` | none, required | the SPSDK signature provider. `type=file`, a file name, and a value that names a private key file are refused. A `prehash` that differs from the key set's is refused. The `proxy` provider sends the signer a digest only when `prehash` is set, and the whole signed data when it is not. The examples use `sha384`, for P-384 keys |
| `BI_SRK_PUBKEYS` | four files, separated by spaces | none, required | the OEM SRK public keys in table order; the signer signs with SRK 0. The keys share one curve: P-256, P-384 or P-521 |
| `BI_POLICY` | file | none, required | the reviewed policy file |
| `BI_OUT` | directory | none, required (`make boot-image` sets it) | the set is published in `BI_OUT/current/` |

The input options are those of `boot-image-inputs.sh`; `--require-real` is
always on, and `--check`, `--collect` and `--fetch` are refused. `-h` and
`--help` print the usage and exit 0.

It publishes `boot-image.bin`, `srk-table-hash.txt`, `inputs.txt`, `record.txt`
(the digest of every input, public key, configuration, manifest, policy and
image, and the tool versions) and `SHA256SUMS`.

Exit codes: 0 signed, accepted and published; 1 refused or failed, nothing
published. The last line is `boot-image-sign: OK`.

```sh
BI_SIGNER='type=proxy;host=hsm.example;port=8000;prehash=sha384' \
BI_SRK_PUBKEYS='srk0.pub srk1.pub srk2.pub srk3.pub' \
BI_POLICY=/path/to/policy.txt BI_OUT=/path/to/output \
BI_ELE_LICENCE=accepted \
scripts/ahab/boot-image-sign.sh --platform-image /path/to/platform-image/out \
  --m7 /path/to/m7_image.bin --ele /path/to/ele-container.img
```

### `sign-test.sh`

`scripts/ahab/sign-test.sh` builds, signs and verifies one container on a
throwaway key set.

```text
sign-test.sh [verify <container.bin> | m7 [<payload file>]]
```

| Argument | Type | Default | Meaning |
|---|---|---|---|
| none | | | signs the container of `scripts/ahab/container.yaml` |
| `m7 [<payload file>]` | file, optional | a generated payload | signs the container of `scripts/ahab/m7-container.yaml` |
| `verify <container.bin>` | file, required | | runs `nxpimage ahab verify` and prints `verify: OK` or `verify: FAILED` |

`AHAB_OUT_DIR` receives `container.bin`, or `m7-container.bin` with `m7`.

Exit codes: 0 done; 1 failed, refused or wrong usage.

```sh
AHAB_OUT_DIR=/path/to/output scripts/ahab/sign-test.sh m7
scripts/ahab/sign-test.sh verify /path/to/output/m7-container.bin
```

### `hsm-sign-test.sh`

`scripts/ahab/hsm-sign-test.sh` signs the Cortex-M7 container through SPSDK's
`proxy` provider. A test HSM on the loopback address holds the key; the build
directory holds public keys only. With `AHAB_TEST_PQC` the container is
[hybrid](signing-pipeline.md#hybrid-container): a second test HSM holds an ML-DSA
key and makes a second signature.

| Option | Type | Default | Meaning |
|---|---|---|---|
| `--hsm-key N` | 0 to 3 | 0 | the SRK the HSM holds. The container is signed with SRK 0, so any other value must fail |
| `--no-hsm` | flag | off | starts no HSM; the run must fail, because there is no fallback to a key file |
| `--pqc-hsm-key N` | 0 to 3 | 0 | the ML-DSA SRK the second HSM holds. The container is signed with SRK 0, so any other value must fail. Needs `AHAB_TEST_PQC` |
| `--no-pqc-hsm` | flag | off | starts no second HSM; the run must fail. Needs `AHAB_TEST_PQC` |

`AHAB_OUT_DIR` receives `m7-container.bin`; a hybrid run adds `srk0.pub` and
`pqc-srk0.pub`, the public keys that verify its two signatures.

Example: `AHAB_TEST_PQC=mldsa65 scripts/ahab/hsm-sign-test.sh`

Exit codes: 0 signed and verified; 1 failed, refused or wrong usage.

```sh
scripts/ahab/hsm-sign-test.sh
```

### `spsdk-venv.sh`

`scripts/ahab/spsdk-venv.sh` prints the path of a Python environment with the
pinned SPSDK 3.15.0. It creates the environment with hash-checked installs when
it is missing; an existing one is only checked. It takes no arguments.
Callers take turns through the lock file `<environment>.lock` next to the
environment, so a second caller waits for a build that runs. A build needs
`flock`.

| Variable | Type | Default |
|---|---|---|
| `SPSDK_VENV` | directory outside the clone | `${XDG_CACHE_HOME:-~/.cache}/trusted-imx95/spsdk-3.15.0-<first 12 hex digits of the requirements digest>` |

Exit codes: 0 with the path on standard output; 1 with the reason on standard
error.

```sh
venv=$(scripts/ahab/spsdk-venv.sh)
```

## Checking and placing

### `accept.sh`

`scripts/ahab/accept.sh` runs the three release acceptance stages of
[architecture.md](architecture.md) and stops at the first rejection.

```text
accept.sh [--stage 2.1|2.2|2.3] <image> <policy file> [<manifest>]
```

| Argument | Type | Default | Meaning |
|---|---|---|---|
| `<image>` | file | required | the signed image |
| `<policy file>` | file | required | see [the policy file](#the-policy-file) |
| `<manifest>` | file | `scripts/ahab/boot-image-manifest.yaml` | the containers and entries the image must hold |
| `--stage` | `2.1`, `2.2` or `2.3` | all three | runs one stage alone, for diagnosis. Its exit code 0 is not acceptance |

Each stage prints `stage 2.x: PASS` or `stage 2.x: REJECT <class>: <reason>`.
The class is `structure`, `digest`, `signature`, `anchor`, `contents` or
`policy`. Only a full run that passes all stages prints `accept: OK`.

Exit codes: 0 accepted, or the one stage passed; 1 rejected; 2 wrong usage, a
missing file, or a work directory inside the clone.

```sh
scripts/ahab/accept.sh out/boot-image/current/boot-image.bin /path/to/policy.txt
```

### `policy-check.sh`

`scripts/ahab/policy-check.sh` compares a signed image with the manifest and
the policy file. A difference, a missing field, or a non-zero byte that no
container accounts for fails.

```text
policy-check.sh <container.bin> <policy file> [<manifest>]
```

The arguments are those of `accept.sh`. The last line is `policy: OK` (exit
code 0) or `policy: FAILED` (exit code 1, also for wrong usage).

```sh
scripts/ahab/policy-check.sh /path/to/container.bin /path/to/policy.txt
```

#### The policy file

One `KEY=VALUE` per line; blank lines and lines that start with `#` are
skipped. An unknown, repeated or empty key fails, and so does a NUL byte
anywhere in the file. There is no default policy.

| Key | Value | Compared |
|---|---|---|
| `SRK_TABLE_HASH` | hex | equals the hash of the OEM containers' first SRK table |
| `PQC_SRK_TABLE_HASH` | 128 hex digits | equals the hash of the OEM containers' second (ML-DSA) SRK table |
| `USED_SRK_ID` | 0 to 3 | equal |
| `SRK_REVOKE_MASK` | 0 to 0xF | equal |
| `FUSE_VERSION_MIN` | 0 to 255 | floor for the OEM containers |
| `SW_VERSION_MIN` | 0 to 65535 | floor for the OEM containers |
| `NXP_SRK_TABLE_HASH` | hex | equals the vendor container's |
| `NXP_USED_SRK_ID`, `NXP_SRK_REVOKE_MASK`, `NXP_FUSE_VERSION`, `NXP_SW_VERSION` | same ranges as above | equal to the vendor container's |
| `NXP_CONTAINER_SHA256` | 64 hex digits | equals the SHA-256 of the vendor container |
| `<NAME>_IMAGE_SHA256`, `<NAME>_LOAD_ADDRESS`, `<NAME>_ENTRY_POINT` | 64 hex digits; addresses | the image entry the manifest calls `<NAME>` |

`PQC_SRK_TABLE_HASH` is optional, whatever the manifest says, and is read only
from this file. Without it, an OEM container with a second SRK table fails.

`SRK_TABLE_HASH`, `USED_SRK_ID`, `SRK_REVOKE_MASK`, `FUSE_VERSION_MIN`,
`SW_VERSION_MIN`, `NXP_SRK_TABLE_HASH` and the four keys in the row after it are
always required. The manifest decides whether the keys in the last two rows are;
each of those can also come from an environment variable of the same name.

### `rm-layout-check.py`

`scripts/ahab/rm-layout-check.py` reads the bytes of an image without SPSDK and
checks them against the container layout. The rules are in
[boot-image.md](boot-image.md#layout-check).

| Argument | Type | Default | Meaning |
|---|---|---|---|
| `<image>` | file | required | the signed image |
| `--profile F` | file | required | the boot device, the page size and the known deviations |
| `--srk-hash HEX` | 128 hex digits | required | the OEM SRK table hash |
| `--nxp-srk-hash HEX` | 128 hex digits | none; needed when a container uses the vendor SRK set | the vendor SRK table hash; must differ from `--srk-hash` |
| `--pqc-srk-hash HEX` | 128 hex digits | none; needed when the OEM containers carry two SRK tables, refused when they carry one | the hash of the second (ML-DSA) SRK table; must differ from `--srk-hash` and `--nxp-srk-hash` |
| `--offset N` | integer, `0x` allowed | 0 | where the first container starts in the file |
| `--reference F` | file | none | the unsigned container of the Yocto build; both must hold the same containers and entries |
| `--reference-offset N` | integer, `0x` allowed | 0 | where the first container starts in the reference |

The profile (`scripts/ahab/boot-image-rm-profile.txt` for the test image) holds
`key=value` lines:

| Key | Value |
|---|---|
| `boot_device` | `sd`, `emmc-boot` or `emmc-user`; required |
| `boot_offset` | integer; required |
| `page_size` | integer; required |
| `deviation` | `<known name> <class> <section cite>`; may repeat; one the image does not show fails |
| `reference_difference` | `c<k> missing\|extra <type> <core> <load> <entry> <reason>`; may repeat; needs `--reference` |

Each check prints `ok <rule> <where>` or `FAIL <rule> <where>: <why>`. The last
line is `rm-layout: OK, ...` or `rm-layout: FAIL (<count>)`.

Exit codes: 0 passed; 1 failed, also for an unreadable file; 2 wrong usage.

```sh
python3 -I scripts/ahab/rm-layout-check.py /path/to/boot-image.bin \
  --profile scripts/ahab/boot-image-rm-profile.txt \
  --srk-hash "$OEM_SRK_HASH" --nxp-srk-hash "$NXP_SRK_HASH"
```

### `wic-place.sh`

`scripts/ahab/wic-place.sh` writes a signed container into a built image file,
in the place of the U-Boot part. It refuses a device node and a symbolic link,
a container `accept.sh` rejects, and one that does not fit before the U-Boot
environment. If the write or the read-back fails, it puts the old bytes back.

```text
wic-place.sh <image file> <signed container> <policy file> [<manifest>]
```

The policy file and manifest are those of `accept.sh`. The image file is
changed in place: keep a copy.

| Variable | Type | Default | Meaning |
|---|---|---|---|
| `WP_WKS` | file | `platform-image/files/wic/trusted-imx95.wks.in` | the partition layout |
| `WP_BOOT_SEEK` | KiB | 32 | where the U-Boot part starts |
| `WP_ENV_OFFSET` | bytes | `0x700000` | where the U-Boot environment starts |
| `WP_ENV_SIZE` | bytes | `0x4000` | the size of the environment |
| `WP_RECORD` | file | `<image file>.place` | the record, with the image's SHA-256 before and after |

`WP_TEST_WRITE_FAIL_AFTER`, `WP_TEST_RESTORE_FAIL` and `WP_TEST_PAUSE_DIR` are
for the test only. They are ignored, with a message, unless `WP_TEST_SEAMS=1`.

| Exit code | Meaning |
|---|---|
| 0 | placed and accepted; the record is written and `wic-place: OK` printed |
| 1 | refused or failed; the image is as it was |
| 2 | wrong usage, a missing file, or a device node |
| 3 | the image is changed and the run did not finish; replace it with your copy |
| 129, 130, 143 | HUP, INT or TERM during the write; the old bytes are restored |

```sh
scripts/ahab/wic-place.sh /path/to/image.wic \
  out/boot-image/current/boot-image.bin /path/to/policy.txt
```

## SRK keys and hashes

These read public keys only, and none signs for a device. The Python tools run
with the Python of [`spsdk-venv.sh`](#spsdk-venvsh):

```sh
py=$(scripts/ahab/spsdk-venv.sh)/bin/python
```

### `key-set.py`

`scripts/ahab/key-set.py <public key>... [--pqc <public key>...]` reads the keys
of one SRK set (PEM or DER; at least one, required) and prints `srk_type`,
`curve`, `hash_type` and `prehash`, one `name=value` line each.

With `--pqc` the set is hybrid. The keys before the flag are the ECDSA table and
must be on P-384; the keys after it are the ML-DSA table (ML-DSA-65 or
ML-DSA-87, one parameter set). Two more lines follow: `pqc_srk_type` and
`pqc_param`.

Exit codes: 0 done; 1 refused: a key it cannot read, a private key, a key of
another type or curve, a set with mixed curves, an ML-DSA key before `--pqc`, or,
with `--pqc`, a classical set that is not P-384, a key after the flag that is not
ML-DSA, or mixed parameter sets; 2 wrong usage: no key, `--pqc` twice or without
a key on each side, or another option.

```sh
"$py" -I scripts/ahab/key-set.py srk0.pub srk1.pub srk2.pub srk3.pub
```

### `srk-hash.py`

`scripts/ahab/srk-hash.py [--srk-set oem|nxp] <config.yaml>` prints the SRK
table hash of an SPSDK container configuration in upper-case hex. `--srk-set`
is optional and defaults to `oem`. Relative paths in the configuration resolve
from the current directory, so run it from the directory that holds the files.

Exit codes: 0 done; 1 the configuration cannot be loaded, holds no container of
the set, or its containers of the set differ in their tables; 2 wrong usage.

```sh
(cd /path/to/config && "$py" -I "$OLDPWD/scripts/ahab/srk-hash.py" container.yaml)
```

### `srk-hash-check.sh`

`scripts/ahab/srk-hash-check.sh <expected-hash-file> <srk0> <srk1> <srk2> <srk3>`
computes the table hash of four PEM public keys or certificates and compares it
with the file, which holds 128 hex digits. All arguments are required. See
[srk-hash-check.md](../oem-key-provisioning/srk-hash-check.md).

Exit codes: 0 match; 1 mismatch, or SPSDK is not available; 2 refused input or
wrong usage.

```sh
scripts/ahab/srk-hash-check.sh expected-hash.txt srk0.pub srk1.pub srk2.pub srk3.pub
```

### `srk-denylist.py`

`scripts/ahab/srk-denylist.py` checks keys and hashes against
`scripts/ahab/srk-denylist.txt`, the test SRKs whose private keys are public.
The signing scripts run it before they sign, and there is no override.

| Form | What it does |
|---|---|
| `check [--srk-hash HEX] [PEM ...]` | checks a table hash, public keys or certificates; at least one is required, and `--srk-hash` comes first |
| `derive DIR` | prints the `pubkey-sha256` lines for `DIR/srk0.pub` to `srk3.pub` |

Exit codes: 0 nothing deny-listed (`srk-denylist: OK, ...`); 1 a deny-listed
key or hash, or a malformed hash (`srk-denylist: REFUSED ...`); 2 a file it
cannot read, or wrong usage.

```sh
"$py" -I scripts/ahab/srk-denylist.py check srk0.pub srk1.pub srk2.pub srk3.pub
```

### `srk-denylist-regen.sh`

`scripts/ahab/srk-denylist-regen.sh [--check]` rebuilds the deny-list. With
`--check` (optional) it only compares the result with the committed file.

Exit codes: 0 written, or equal; 1 different, failed or wrong usage.

```sh
scripts/ahab/srk-denylist-regen.sh --check
```

## Enclave and U-Boot tools

### `nxpele-ro.sh`

`scripts/ahab/nxpele-ro.sh` runs the first `nxpele` on `PATH` for a read-only
enclave command and refuses every other command before `nxpele` starts.

```text
nxpele-ro.sh [global options] <command> [command options]
```

- Commands: `get-info`, `get-events`, `read-common-fuse`, `read-shadow-fuse`.
- Global options with a value, as the next argument or as `--option=value` in
  the long form: `-t`/`--timeout`, `-p`/`--port`, `-u`/`--usb`,
  `-l`/`--lpcusbsio`, `-b`/`--buspal`, `--uboot-prompt`, `-d`/`--device`,
  `--buffer-addr`, `--buffer-size`, `--fb-addr`, `--fb-size`, `-f`/`--family`
  (the short form only takes the next argument).
- Global flags: `-v`, `-vv`, `-vvv`, `--verbose`, `--debug`, `--trace`.
- Any other option before the command is refused, `--help` too.

All options are `nxpele`'s own, with its types and defaults; the wrapper
requires only the command.

Exit codes: 2 refused, or no `nxpele` on `PATH`; otherwise the exit code of
`nxpele`.

This example is refused and reaches no device:

```sh
scripts/ahab/nxpele-ro.sh --help
```

### `ele-event-decode.py`

`scripts/ele-event-decode.py` decodes enclave event words and the life cycle,
offline. [ele-events.md](ele-events.md) explains the capture and the output.

```text
ele-event-decode.py --log F [--expect-none] [--strict] [--lock F]
ele-event-decode.py --lifecycle V [WORD...] [--expect-none] [--strict] [--lock F]
ele-event-decode.py --check-source PATH [--lock F]
ele-event-decode.py --lock-value KEY [--lock F]
```

One of `--log`, `--lifecycle`, `--check-source` and `--lock-value` is required:

| Option | Type | Default | Meaning |
|---|---|---|---|
| `--log F` | file | none | a console capture with `ahab_status` output; serial noise, CR line ends and ANSI codes are ignored |
| `--lifecycle V [WORD...]` | hex | none | a life-cycle value and event words; `-` among the words reads words from standard input, and `--lifecycle -` reads the value, then the words, from it |
| `--check-source PATH` | file, directory or `.tar.gz` | none | compares the code tables with U-Boot's `ele_ahab.c` instead of decoding; takes no log, life cycle or words |
| `--lock-value KEY` | lock file key | none | prints that value of the lock file and stops; combines only with `--lock` |
| `--lock F` | file | `boot-container/inputs.lock` | the lock file whose `uboot_commit` the tables must match |
| `--expect-none` | flag | off | fails when the last run holds events |
| `--strict` | flag | off | fails on events in the last run, on an unknown code or life cycle in any run, and on tables from another U-Boot commit than the lock file pins |

Values and words are hexadecimal, with or without `0x`, up to 32 bits. Words
given directly form one run; with no words, the log is empty.

Exit codes:

- 0: done, and the checks asked for passed.
- 1: a check failed, U-Boot reported a get-events error in the last run, or the
  tables differ from the source.
- 2, when decoding: `--log` and `--lifecycle` are both or neither given; words are
  given with `--log`; a value or word is not a 32-bit hexadecimal number; the
  log is missing or empty, or holds no `ahab_status` output; its last run has no
  events section (`SUMMARY ele-event-decode: INCOMPLETE`); or the table file
  cannot be read.
- 2, with `--check-source`: the source or the table file cannot be read or
  parsed, or a log, a life cycle or words are given with it.
- 2, with `--lock-value`: the key is not a valid key name, is missing or is empty,
  the lock file cannot be read, or an option other than `--lock` is given.

```sh
python3 scripts/ele-event-decode.py --lifecycle 0x8 0x0287EED6
```

### `ele-commit-scan.py`

`scripts/ele-commit-scan.py` finds what can reach the enclave's commit command
in U-Boot sources and in this repository. It reads files only.
[ele-commit-path.md](ele-commit-path.md#what-the-scanner-prints) explains the
output.

```text
ele-commit-scan.py [--uboot DIR] [--env FILE]... [--defconfig FILE] [--repo DIR] [--strict]
```

No option is required. With none, only the repository is scanned.

| Option | Type | Default | Meaning |
|---|---|---|---|
| `--uboot DIR` | directory | none | scans the C sources of this U-Boot tree; an `#include` of an environment file is read from its `include/` |
| `--env FILE` | file, may repeat | none | reads a U-Boot default-environment file (`.env` form) |
| `--defconfig FILE` | file | none | reads `bootcmd` and `preboot` from `CONFIG_BOOTCOMMAND` and `CONFIG_PREBOOT` of this defconfig |
| `--repo DIR` | directory | this repository | the repository to scan; it is always scanned |
| `--strict` | flag | off | an AUTO or UNKNOWN finding fails the run |

Exit codes: 0 reported; 1 with `--strict`, when a finding is AUTO or UNKNOWN; 2
wrong usage, or a missing or unreadable input.

With the pinned U-Boot unpacked in `<uboot>`:

```sh
scripts/ele-commit-scan.py --uboot <uboot> \
    --env <uboot>/board/nxp/imx95_frdm/imx95_frdm.env \
    --defconfig <uboot>/configs/imx95_19x19_frdm_pro_defconfig
```

### `uboot-posture-check.py`

`scripts/uboot-posture-check.py` reports the closed-device settings of a U-Boot
configuration. It writes and fetches nothing.
[uboot-posture.md](uboot-posture.md) lists the items and explains the output.

```text
uboot-posture-check.py [--defconfig] [--env FILE] [--include-dir DIR]... [--strict] <config>
```

| Argument | Type | Default | Meaning |
|---|---|---|---|
| `<config>` | file | required | a resolved `.config`, or a defconfig with `--defconfig` |
| `--defconfig` | flag | off | the file is a defconfig: Kconfig defaults are not applied, `WARN unresolved: Kconfig defaults not applied` is printed, and an absent symbol is UNKNOWN |
| `--env FILE` | file | none | the board's default-environment `.env` file; adds the three `env:` items |
| `--include-dir DIR` | directory, may repeat | none | where an `#include <...>` of the environment file is read from; the first directory that holds it is used |
| `--strict` | flag | off | an OPEN or UNKNOWN item fails the run |

Exit codes: 0 reported; 1 with `--strict`, when an item is OPEN or UNKNOWN; 2
wrong usage, a file that cannot be read or a malformed configuration line.

```sh
python3 scripts/uboot-posture-check.py --strict /path/to/uboot-build/.config
```

## Other files in `scripts/ahab/`

- The signed-message tools (`key-chain-test.sh`, `key-exchange-test.sh`,
  `key-import-test.sh`, `msg-sig-check.py`, `key-import-check.py`,
  `enclave-double.py`, `okp-fixed-keys.py`, `okp-fixed-vectors-regen.sh`)
  belong to [OEM key provisioning](../oem-key-provisioning/architecture.md).
  `hsm-sign-test.sh` also uses `msg-sig-check.py` to check a hybrid container.
- `policy-num.sh`, `okp-msg-config.sh` and `bi-out-publish.sh` are sourced by
  other scripts, and `hsm-sign-test.sh`,
  `test/ahab_hsm_test.sh` and `test/boot_image_sign_test.sh` start `test-hsm.py`.
  They are not commands.

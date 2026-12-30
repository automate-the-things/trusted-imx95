# Boot-container signing pipeline (test PKI)

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

This page describes how the host builds, signs and checks AHAB containers for the `boot-container` row
of [docs/SPEC.md](../SPEC.md). The signing tool is SPSDK 3.15.0 and the chip is the i.MX 95 B0 (SPSDK
family `mimx9596`, revision `b0`). Signatures are ECDSA: P-384 by default, P-256 on request in the test
targets, and P-256, P-384 or P-521 through the [external signer](#external-signer). One test run adds an
ML-DSA signature, the [hybrid container](#hybrid-container). Every command,
option, default and exit code is in [cli.md](cli.md).

`make ahab-sign-test` builds one AHAB OEM container around a random test payload, signs it with a
throwaway test PKI and verifies it with `nxpimage ahab verify`. It never touches a real key, an HSM,
a fuse, the life cycle or a board.

## How to run

In the devcontainer image, where the pinned SPSDK venv is at `/opt/spsdk` (`SPSDK_VENV`):

```sh
make docker-run CMD='make ahab-sign-test'
```

On a host with `python3` and `pip`, `make ahab-sign-test` runs the same steps. The first run
installs the pinned closure (`scripts/ahab/requirements.txt` and `build-requirements.txt`, every
file checked against its SHA-256 with `pip install --require-hashes`, as listed with
`--no-deps`, then `pip check`, which may report only SPSDK's own version caps on `cryptography` and
`filelock`) into a venv under
`${XDG_CACHE_HOME:-$HOME/.cache}/trusted-imx95/`; set `SPSDK_VENV` to use another directory
outside the clone. The run fails, naming the pin, if the venv's `nxpimage` is not 3.15.0.

Set `AHAB_OUT_DIR` to keep a copy of the signed `container.bin`; nothing else leaves the run.
`scripts/ahab/sign-test.sh verify <container.bin>` verifies a container on its own and prints
`verify: OK` or `verify: FAILED`.

What one run does, in a `mktemp -d` work directory outside the clone that is removed on exit:

1. `nxpcrypto key generate -k <curve>` writes four test SRKs (`srkN.pem`, `srkN.pub`). The curve is
   `AHAB_TEST_CURVE`, `secp256r1` or `secp384r1` (default `secp384r1`); any other value is refused by
   name before a key is made. The same variable sets the test PKI's curve of `sign-test.sh`,
   `hsm-sign-test.sh` and `boot-image.sh`, and the throwaway signer's curve of `srk-hash-check.sh`.
2. [scripts/ahab/key-set.py](../../scripts/ahab/key-set.py) reads the four public SRKs, and its
   `hash_type` (`sha256` for P-256, `sha384` for P-384) goes into every image entry of the work copy of
   [scripts/ahab/container.yaml](../../scripts/ahab/container.yaml). `nxpimage ahab export -c
   container.yaml --no-fuse-scripts` builds and signs the container from it with SRK 0.
   Before the export, [srk-denylist.py](../../scripts/ahab/srk-denylist.py) refuses a key set that holds
   a public test SRK on the deny list, or whose SRK table hash is on it, and a
   table hash that is not 128 hex digits (one `0x` prefix is allowed). There is no override.
   `hsm-sign-test.sh`, `boot-image.sh` and `boot-image-sign.sh` make the same check.
3. No `.bcf` fuse script is written, and the run fails if one is present after the export.
4. `nxpimage ahab verify` checks the container.
5. The run prints the SRK table hash, labelled as for this test PKI only. It is not a value for any
   device's fuses.

`test/ahab_sign_test.sh` (in `make test`) checks that the container verifies, that copies with one
signature byte or one payload byte flipped are rejected, that the run writes nothing in the clone,
and that a wrong SPSDK version fails.

## musl and libuuu

SPSDK 3.15.0 requires `libuuu`, which publishes only glibc (manylinux) wheels. On musl (the Alpine
image) pip installs the pinned `libuuu` sdist instead. The sdist compiles nothing. It only packages
NXP's prebuilt glibc `libuuu.so`, which `nxpimage ahab export` and `verify` never load, so the
pipeline runs on musl. Board flashing through `nxpuuu` would load that library and is not part of
this pipeline.

## M7 container

`make ahab-m7-test` (`scripts/ahab/sign-test.sh m7 [<payload file>]`, or `M7_PAYLOAD=<file> make
ahab-m7-test`) builds, with the same test PKI and steps as above, one OEM container whose single image
entry is laid out for the Cortex-M7 of trusted-firmware's `imx95` row, from
[scripts/ahab/m7-container.yaml](../../scripts/ahab/m7-container.yaml). The default payload is a
generated 4 KiB random stand-in (not an ELF). After `nxpimage ahab verify` the run prints the entry's
fields from `nxpimage ahab parse` (the parse output stays in the work directory; the export writes no
`.bcf` fuse script and is checked for one, and the one the parse writes is deleted unread). `test/ahab_sign_test.sh` checks that it verifies, that the parsed core,
load and entry address match the yaml, and that a flipped payload byte is rejected. The board step
(boot it, read the ELE events) is out of scope.

| Field | Value | Source |
|---|---|---|
| `core_id` | `cortex-m7-1` | the only M7 name SPSDK 3.15.0 accepts for `mimx9596` |
| `load_address` | `0x0` | the M7's own view of its TCM (`m7-container.yaml`) |
| `entry_point` | `0x303C0000` | the TCM seen from the system bus (`m7-container.yaml`) |
| `image_type` | `executable` | `m7_image.bin` is firmware the core runs |
| `hash_type` | `sha384` | the default test PKI's P-384; the run writes the key set's hash (`sha256` for P-256) |

The TCM lies in the M7MIX ranges the System Manager grants the M7
([system-manager-config/build.md](../system-manager-config/build.md) §5). Whether the M7 image runs from TCM or DDR
is not decided; this container uses the TCM.

The container uses SPSDK's core and image-type names (IMX95RM §13.5) and places the M7 image in the TCM:
the load address in the M7's own view (IMX95RM §3.2), the entry point in the Cortex-M33's (IMX95RM §3.3). The TCM split
is in IMX95RM §32.5.1.42. The manual defines the load address as a system-map address (IMX95RM §13.5), so `0x0` departs
from it; no board run has confirmed that the enclave accepts it
([boot-image.md](boot-image.md#known-deviations-of-the-test-image)). Left open: the
container version, `fuse_version` and SRK hash fuse values for a real device.

## HSM custody test

The `boot-container` row of [SPEC.md](../SPEC.md) signs containers with keys held in an HSM, after
AN14471's model for the custody of the signing keys (AN14471 §3.1, §3.6). `make ahab-hsm-test`
(`scripts/ahab/hsm-sign-test.sh`) tests that model with the test PKI, before any real HSM:

1. Four test SRKs on the `AHAB_TEST_CURVE` curve (default `secp384r1`) are generated in an "HSM"
   directory (`mktemp -d`, outside the clone). Only the four public keys move to the build directory,
   a second `mktemp -d`, where `key-set.py` reads the key set's hash from them.
2. [scripts/ahab/test-hsm.py](../../scripts/ahab/test-hsm.py), a test stand-in for the HSM, holds
   SRK 0's private key and serves SPSDK 3.15.0's `proxy` signature provider (REST API 2.0) on
   the loopback interface, on an ephemeral port. With an ECDSA key, as here, it signs only a pre-hashed digest of
   its key's curve hash (SHA-256 for P-256, SHA-384 for P-384): it never sees the container.
3. The M7 configuration ([m7-container.yaml](../../scripts/ahab/m7-container.yaml)) has its `signer`
   set to `type=proxy;host=<hsm-host>;port=<port>;url_prefix=api;prehash=<hash>` and its `hash_type`
   to `<hash>`, the key set's hash (`prehash=sha384` for the default P-384 set).
   `nxpimage ahab export` signs through the HSM, and `nxpimage ahab verify` checks the container.
4. The run fails when the build directory holds a private key, before or after the export, or when
   the HSM logged no sign request of the key set's hash (`sign <hash> <digest>`, the digest 64 hex
   digits for SHA-256 and 96 for SHA-384).

`test/ahab_hsm_test.sh` (in `make test`) also checks that a flipped payload byte is rejected, that an
HSM holding a key other than the used SRK (`--hsm-key 1`) and no HSM at all (`--no-hsm`) both fail the
export (there is no fallback to a key file), that the test HSM with an ECDSA key refuses raw data, the
other curve's hash and a digest whose length is not that of its key's hash (32 bytes for P-256, 48 for
P-384), that it does not start with a P-521 or an RSA key, that a run on each `AHAB_TEST_CURVE` curve
signs and verifies and `secp521r1` is refused, that a fuse script left by the export fails the run, and
that the runs write nothing in the clone.

`test-hsm.py` also takes an ML-DSA-65 or ML-DSA-87 key. It then signs whole data and refuses a pre-hashed
digest, so its provider string has no `prehash`. `test/ahab_hsm_test.sh` tests this on a plain message, and
the [hybrid container](#hybrid-container) run signs a container with it ([pq-ahab](../pq-ahab/README.md)).

The real custody, its PKCS#11 or KMS back
end and its access control, is go-xkms's and out of this row's scope; `test-hsm.py` is never a
production signer.

### Hybrid container

`AHAB_TEST_PQC=mldsa65 make ahab-hsm-test` signs a container with two SRK tables, ECDSA P-384 and
ML-DSA-65, through two test HSMs; `mldsa87` does the same with ML-DSA-87. Unset, the run is the one above.
It is a host test: no release image is signed this way.

- Four ML-DSA test SRKs join the four P-384 ones, and `key-set.py ... --pqc ...` checks the set. A curve
  other than `secp384r1`, or another ML-DSA key type, is refused before a key is made. Each table must hold
  four keys.
- A second `test-hsm.py` holds ML-DSA SRK 0. The second table and signer go into the configuration as
  `srk_table_#2` and `signer_#2`. This provider string has no `prehash`: the HSM is sent the signed
  bytes of the container, the header and image entries up to the first signature, and hashes them itself.
- The run also fails when the second HSM logged no sign request, or when
  [msg-sig-check.py](../../scripts/ahab/msg-sig-check.py), which reads the container without SPSDK's parser,
  does not accept both signatures against the two SRK 0 public keys.
- `--pqc-hsm-key <n>` puts another ML-DSA SRK in the second HSM and `--no-pqc-hsm` starts none. Both
  fail the export.

In the exported container the second signature starts where the first one ends, both cover the same bytes,
and the ML-DSA message is the digest of those bytes with the hash that the SRK record names: SHA-384 for
ML-DSA-65, SHA-512 for ML-DSA-87. The test HSM picks the hash by its key's parameter set.

With one byte of either signature flipped, `nxpimage ahab verify` of SPSDK 3.15.0 rejects the container,
and `msg-sig-check.py` exits 1 and names the signature, ECDSA or ML-DSA. `test/ahab_hsm_test.sh` checks
this for ML-DSA-65, and the ML-DSA signature for ML-DSA-87.

## External signer

`make boot-image` (`scripts/ahab/boot-image-sign.sh`) signs the boot image (V1, O1, O2, as
[boot-image.md](boot-image.md) lays it out) for a release: O1 and O2 are signed through an external
signer, never with a key file the build can read. Its settings come from the environment:

| Variable | Value |
|---|---|
| `BI_SIGNER` | an SPSDK 3.15.0 signature provider string, e.g. `type=proxy;host=<hsm-host>;port=<port>;url_prefix=api;prehash=sha384` for a P-384 SRK set (`prehash=sha256` for P-256); a `prehash=` other than the SRK set's is refused |
| `BI_SRK_PUBKEYS` | the four SRK public keys, space-separated, SRK 0 first (the one `BI_SIGNER` signs with) |
| `BI_POLICY` | the reviewed policy file `accept.sh` checks the image against; there is no default |
| `BI_OUT` | where the outputs go (Make default `out/boot-image`, git-ignored) |

The inputs are given as `boot-image-inputs.sh` options (`BI_PLATFORM_IMAGE`, `BI_M7`, `BI_ELE` through
Make, or any input option on the script's command line). V1, the vendor's ELE container, is included as
delivered; it is not re-signed.

The SRK type and the hash come from the key set, not from `scripts/ahab/boot-image.yaml`:
`scripts/ahab/key-set.py` reads `BI_SRK_PUBKEYS` before anything is signed, and its `hash_type`
(`sha256` for ECDSA P-256, `sha384` for P-384, `sha512` for P-521) goes into every image entry of O1
and O2 in the work copy of the configuration (the committed file keeps `sha384`; V1 is taken whole and
not touched).

The run refuses, before anything is signed:

- an unset `BI_SIGNER`, `BI_SRK_PUBKEYS`, `BI_POLICY` or `BI_OUT`, and a missing or unreadable policy file;
- a `BI_SIGNER` that names a file, one not of the form `type=<name>;<key>=<value>...`, a `type=file`
  provider, or a provider string that names a private
  key file or a file the check cannot read;
- a private key among `BI_SRK_PUBKEYS`, a file there the check cannot read, or other than four public
  keys;
- an SRK set `key-set.py` refuses: keys that differ in type or curve, or a key that is not ECDSA
  P-256, P-384 or P-521;
- a `prehash=` field in `BI_SIGNER` other than the key set's hash (a `BI_SIGNER` without one is passed
  as given);
- any input that `boot-image-inputs.sh --check --require-real` does not take as real and pinned (a
  stand-in is never signed);
- an SRK or an SRK table hash on the deny list (`scripts/ahab/srk-denylist.py`); there is no override.

A private key is one in PEM (any `BEGIN ... PRIVATE KEY` header), OpenSSH or DER (PKCS#8 or
traditional) form; a file the check cannot read fails it, never passes as holding no key. The whole
work directory, nested directories and dotfiles included, is checked before and after the export
(`--no-fuse-scripts`; a `.bcf` or a private key found there fails the run). After the export the image goes through `scripts/ahab/accept.sh` with `BI_POLICY`. A rejection at any stage, e.g. a
policy whose `SRK_TABLE_HASH` is not the signing table's (stage 2.2), writes nothing. Only on
`accept: OK` does `BI_OUT` get, in `BI_OUT/current/` (the path readers read; `current` is a link to
a version directory, replaced by one rename, the old one removed after; how to read one whole set
is in [boot-image.md](boot-image.md)):

- `boot-image.bin`;
- `srk-table-hash.txt`, the SRK table hash of the four public keys;
- `inputs.txt`, as `boot-image-inputs.sh --collect` wrote it;
- `record.txt`: the `nxpimage`, Python and SPSDK venv versions, the signer type (not its address), the
  SRK type and curve (`srk_type ecdsa <curve>`) and the hash (`hash_type <hash>`) of the key set, the
  digests of the configuration, manifest, policy, each SRK public key, each input and the image, and the
  SRK table hash;
- `SHA256SUMS` of the four files above.

No key, fuse script or policy value is written into the tree.

`make boot-image-sign-test` (`test/boot_image_sign_test.sh`) runs it with throwaway keys generated
outside the clone: a vendor-signed test V1, fixtures that the input check takes as real, and
`scripts/ahab/test-hsm.py` on loopback (ephemeral port) as the signer. A test-only policy comes from a
reference image (`boot-image.sh policy`). The test checks that the image is accepted, and that the
refusals above and a foreign `SRK_TABLE_HASH` write nothing. It has no case for a `BI_SIGNER` not of the
form above or for a key that is not ECDSA; `test/ahab_key_set_test.sh` tests the key set's refusals. A second run signs with a P-256 SRK set
(its own reference policy and test signer): `rm-layout-check.py` reads SHA-256 image hashes and 32-byte
signature coordinates in O1 and O2, and `msg-sig-check.py` accepts both signatures. Private keys (PEM, encrypted PEM,
OpenSSH and DER, in PKCS#8 and traditional form) and an unreadable file are planted in the work directory through a
`mktemp` shim, so the scan is tested on the real script path; the unreadable-file cases are skipped
when the test runs as root.

## Row end to end

`make integration-test-boot-container` runs the row's targets in order: `ahab-sign-test`,
`ahab-m7-test`, `ahab-hsm-test`, `ahab-policy-test` (with the `fuse_version` floor of the
anti-rollback check), `ahab-tamper-test`, `ahab-accept-test`, `ahab-wic-place-test`,
`boot-image-test`, `boot-image-sign-test` and `ele-event-codes-check`. It needs the pinned SPSDK, as the
toolchain image has it (`make docker-run CMD='make integration-test-boot-container'`) or as a host
installs it on the first run; the integration image has no SPSDK and checks only that the target
names those steps (`test/integration/make_targets_test.sh`).

## Policy check

```sh
scripts/ahab/policy-check.sh <container.bin> <policy file> [<manifest>]
```

This is the host side of the tamper cases that depend on the device's fuses: a container signed by a
wrong SRK table (C2), by a revoked key (C3) or with a lower anti-rollback version (C4). The script parses
the image with the pinned SPSDK and compares each container with the policy file and the manifest. It
touches no board, fuse or key, and deletes the `.bcf` files the parse writes unread.

For each container it prints one line per field: `policy: <field> OK`, or
`policy: <field> MISMATCH (container X, policy Y)`. Only a mismatch prints the values. The fields are the
SRK table hash, `used_srk_id`, `srk_revoke_mask`, `fuse_version` and `sw_version`. An OEM container also
gets a `pqc_srk_table_hash` line when the container or the policy has a second table hash, with `none` for
the side that lacks it. The last line is
`policy: OK` (exit 0) or `policy: FAILED` (exit 1). A missing, empty or unreadable policy file, a missing
field, or an image that does not parse fails; nothing is skipped.

The policy file is plain `KEY=VALUE` lines, parsed by the script and never sourced. `#` comments and
blank lines are allowed. An unknown key, a repeated key, an empty value, a missing mandatory key or a NUL
byte anywhere in the file is an error.

| Key | Value | Check |
|---|---|---|
| `SRK_TABLE_HASH` | hex | equal to the hash of every OEM container's first SRK table (case-insensitive, full length) |
| `PQC_SRK_TABLE_HASH` | optional; 128 hex digits (SHA-512) | the device's PQC SRK hash fuse: every OEM container must carry a second (ML-DSA) SRK table of this hash (case-insensitive). Without the key, the fuse is taken as not programmed, and an OEM container with a second table fails |
| `USED_SRK_ID` | integer | equal to every OEM container's `used_srk_id` |
| `SRK_REVOKE_MASK` | hex or integer | equal to every OEM container's `srk_revoke_mask`, compared numerically |
| `FUSE_VERSION_MIN` | integer | every OEM container's `fuse_version` is at or above it |
| `SW_VERSION_MIN` | integer | every OEM container's `sw_version` is at or above it |
| `NXP_CONTAINER_SHA256` | 64 hex, or the environment variable of that name | the pin an nxp manifest position says `policy` for |
| `NXP_SRK_TABLE_HASH`, `NXP_USED_SRK_ID`, `NXP_SRK_REVOKE_MASK`, `NXP_FUSE_VERSION`, `NXP_SW_VERSION` | as the OEM keys above | the vendor record, compared with the nxp containers only; all five are mandatory, and the two versions must be equal, not a floor |
| `<NAME>_IMAGE_SHA256`, `<NAME>_LOAD_ADDRESS`, `<NAME>_ENTRY_POINT` (e.g. `M7_IMAGE_SHA256`) | as the manifest names them | the values a manifest image entry names as `policy:<KEY>` (else the environment variable of that name) |

Numbers are decimal or hex (`0x..`) and are checked before any arithmetic; anything else is a policy
error (exit 1). The accepted ranges are:

| Keys | Range |
|---|---|
| `USED_SRK_ID`, `NXP_USED_SRK_ID` | 0..3 |
| `SRK_REVOKE_MASK`, `NXP_SRK_REVOKE_MASK` | 0..0xF |
| `FUSE_VERSION_MIN`, `NXP_FUSE_VERSION` | 0..255 |
| `SW_VERSION_MIN`, `NXP_SW_VERSION` | 0..65535 (the 16-bit `sw_version` field) |

`boot-image.sh` refuses a configuration whose container block lacks `fuse_version` or `sw_version` before
it signs anything, as SPSDK would take 0 for it.

The manifest (third argument, default
[boot-image-manifest.yaml](../../scripts/ahab/boot-image-manifest.yaml)) has one key, `containers:`, a list
in image order. Each entry has a `role`:

- An `nxp` entry has `sha256:`, 64 hex digits or `policy`. `policy` takes `NXP_CONTAINER_SHA256` from the
  policy file, else from the environment. The vendor binary is not in the repository.
- An `oem` entry has `images:`, the exact ordered image entries its container must carry. Each has
  `core_id` and `image_type` as SPSDK names them, `sha256` (64 hex digits, over the image bytes the
  container header references), `load_address` (a `0x` hex string) and, optionally, `entry_point`. Quote
  addresses in YAML: an unquoted number is refused. `sha256`, `load_address` and `entry_point` may name a
  policy value as `policy:<KEY>`.

The committed manifest holds only `policy` and `policy:<KEY>` references. The values are recorded
independently of the build and come from the release policy file or the environment.

Every container the image holds is accounted for, and the check fails closed:

- A missing, empty or malformed manifest fails. So does an image whose containers differ from the
  manifest in number, order or role. Adjacent nxp containers count as one position.
- A container with no SRK set (`srk_set: none`), or one the check cannot classify, fails.
- An image with no OEM container fails.
- Each OEM container is checked against the OEM keys of the policy. The hash of each SRK table is
  computed from the container's own table. An OEM container has one or two tables; any other number fails.
- Each SRK table hash file the parse writes must equal the computed hash of an OEM container. There must
  be one file per OEM container, or one in all. The files of the second table are held in the same way to
  the OEM containers that have a second table. A hash file that holds a NUL byte fails.
- The merged binary of an nxp position must have its pinned SHA-256, and each nxp container must match the
  vendor record. The OEM values are not applied to it.
- Each OEM container must carry exactly the image entries of its position. A substituted payload, a
  relocated image, another entry point, a missing M7 image or swapped OEM containers fail.
- Every non-zero byte of the image and of each nxp binary must lie in a parsed container's header,
  signature block or referenced image. Otherwise the check fails and names the offset.

No policy values are committed. The policy covers the container's version fields (IMX95RM §13.5); the real values
come from `oem-key-provisioning` and stay MISSING. `test/ahab_policy_test.sh` (`make ahab-policy-test`,
also in `make test`) writes a policy file from a test-PKI container's own parsed values in a temp
directory, and checks the passing and each failing case. It also checks hybrid containers, with and without
`PQC_SRK_TABLE_HASH`.

The real policy file is a reviewed file kept apart from the build that produces the image, and its absence
fails the check. Where it is kept is proposed, not decided: that needs the owner's approval.

## Acceptance

```sh
scripts/ahab/accept.sh [--stage <2.1|2.2|2.3>] <image> <policy file> [<manifest>]
```

`make ahab-accept-test` (`test/ahab_accept_test.sh`) runs it on every fixture of the
[negative-fixture matrix](architecture.md#negative-fixtures), built from the test PKI at run time.
Acceptance is the three host stages of [architecture.md](architecture.md), run in order and stopped
at the first rejection:

| Stage | Checks | Rejects |
|---|---|---|
| 2.1 | `nxpimage ahab verify` (structure, payload digests, each signature against the SRK table inside the image), and every container signed: an unsigned container passes `verify` and is refused here, and so is an OEM container with two SRK tables and fewer than two signatures. Both signatures of an OEM container with two SRK tables are checked a second time with `msg-sig-check.py`, against the public keys its tables hold | N1 (unsigned, `signature`), N3 (payload changed, `digest`), N4 and N5 (`signature`), N14 (ML-DSA signature changed, `signature`) |
| 2.2 | the trust anchor: each container against the anchor of its role (the OEM SRK table hash of the policy and, for the second SRK table, its `PQC_SRK_TABLE_HASH`; the vendor container's pin) and each OEM container's image entries against the manifest (`policy-check.sh`) | N2, N10, N15, N16 and N17 (`anchor`), N11, N12 (O1 without the Cortex-M7 image) and N13 (`contents`) |
| 2.3 | revocation and both version floors (`used_srk_id`, `srk_revoke_mask`, `fuse_version`, `sw_version` from `policy-check.sh`), and the used SRK index not revoked by the policy's own mask | N7, N8 and N9 (`policy`) |

Each stage prints one line, `stage 2.x: PASS` or `stage 2.x: REJECT <class>: <reason>`, the class one
of `structure`, `digest`, `signature`, `anchor`, `contents` or `policy`, so a rejection names its stage
and why; the evidence it rests on goes to standard error. Only when all three pass does the run end
with `accept: OK` (exit 0). A rejection exits 1; a usage error or a missing image, policy file or
manifest exits 2 before any stage runs. N6, P1 and P2 are accepted.

`--stage <id>` runs one stage alone, for diagnosis. It prints no `accept:` verdict, and its exit 0
is not acceptance: a stage alone leaves the other stages' checks undone (an image whose anchor fails
passes `--stage 2.3`). Only a run of all three stages accepts an image. Like the policy check, the
script touches no board, fuse or key.

## Tamper matrix

```sh
make ahab-tamper-test
```

`test/ahab_tamper_test.sh` (also in `make test`) builds one M7 test-PKI container in a temp
directory, writes a tampered copy per case and runs `scripts/ahab/sign-test.sh verify`
(`nxpimage ahab verify`, SPSDK 3.15.0) on it. It covers an SRK index that does not match the signing key (C2b), an image hash changed without
re-signing (C5b) and a truncated container (C6); a bad signature (C1) and a payload byte are in
`test/ahab_sign_test.sh`. Offsets are derived from the container: the signature block offset is the
u16 at byte 12, the SRK table array starts 16 bytes after it, the image entry's hash is found by
searching the entry for the `sha384sum` of the payload. Nothing is committed: no key, container or
policy.

| Case | Change | SPSDK 3.15.0 `verify` |
|---|---|---|
| C6a | truncated to half its size | rejected (exit 1), no traceback |
| C6b | truncated by one byte | rejected, no traceback |
| C6c | truncated to 0 bytes; to the header only | rejected, no traceback |
| C5b | one byte of the image entry's hash | rejected |
| C5b-ii | payload changed, entry hash recomputed, signature untouched | rejected |
| C2b | used SRK index in the SRK data record 0 to 1, signature untouched | rejected |
| C2b, header selector | used SRK index in the container header changed, SRK data record and signature untouched | rejected: the selected SRK record has no data, and the signature check is not reached |
| SRK table | one byte of the SRK table | rejected |

Not detected by verify: none observed in these cases. Except in the header-selector case, a rejection
says only that verify failed, not which check caught it, so these cases do not show that verify checks the signature cryptographically.
Release acceptance needs fixtures N4 and N5 rejected as signature failures at stage 2.1
([architecture.md](architecture.md#negative-fixtures)). Verify checks the container against its own SRK table, so it does not stand in
for the fuse and policy checks (`scripts/ahab/policy-check.sh`).

## MISSING

- The container's anti-rollback `fuse_version` and header version for a real device (IMX95RM §13.5), and a real
  device's SRK hash fuse values (IMX95RM §13.6.1.5) and the fuse words that hold them. The
  comment in `container.yaml` says that its `fuse_version` of 0 is for the test container only.
- The custody back end behind an HSM signer (go-xkms) and a cross-check with NXP's Code Signing Tool are
  out of scope here.

# device-lifecycle: endorse-01 evidence bundle

> **Status: NORMATIVE** · Scope: trusted-imx95 `device-lifecycle`, the bundle this repository's collector writes; a proposal to go-xkms and go-trusted-platform until they fix the format (#177) · Last verified: 2026-12-23
> Conflicts with this document are defects. Fix them here first.

This page defines the one evidence bundle the Cortex-A55 composes for go-xkms's endorse-01. The verifier (go-xkms#2656) and the wire format (go-trusted-platform#886) belong to those projects; the bundle is the device side's input to them. This repository ships no verifier: a test-only fixture helper (`test/device_lifecycle/bundle_fixture.py`) builds and checks synthetic bundles for its own tests and is not a command for users or for the provisioning station.

## Decision basis

go-xkms's endorse-01 requires an EdgeLock enclave attestation before it certifies the fTPM's endorsement key (EK), and the Cortex-A55 calls the enclave's key API ([architecture.md](architecture.md#decision)). That fixes the order and the caller, not the root or the wire encoding.

The bundle follows the [rules of the README](README.md#rules) (A3, B1, B3): the enclave attestation and the EK are carried as two independent items bound by the session; the nonce is the verifier's; response versions 2 and 3 and a 16-byte verifier nonce are accepted. That the 96-byte signature is ECDSA P-384 is an assumption, unconfirmed.

## Fields

A JSON object, UTF-8, keys sorted, compact separators, one trailing newline. Byte fields are unpadded base64url.

| Field | Type | Size | Meaning |
|---|---|---|---|
| `format` | string | | `trusted-imx95/endorse-evidence` |
| `version` | integer | | `1` |
| `ele_attestation.response_version` | integer | | `2` or `3`, the enclave response version |
| `ele_attestation.signed` | bytes | 1 or more, opaque | the signed region of the response, as the library returns it. The enclave client and the capture check refuse more than 512 bytes; the collector sets no upper limit |
| `ele_attestation.signature` | bytes | 96 | the response signature, read as ECDSA P-384 `r \|\| s` (unconfirmed) |
| `ele_attestation.verifier_nonce` | bytes | 16 | the nonce the verifier chose |
| `ftpm_ek.public` | bytes | 4 or more | a TPM2B_PUBLIC: 2-byte big-endian size, then the public area |
| `ftpm_ek.template` | string | 1 to 64 characters of `A-Z a-z 0-9 . _ -` | the name the operator gave the EK template; `rsa2048` for the production image's EK. Not checked against the key |
| `binding` | string | | `session`: two independent items bound by the session only |

No other key is allowed at any level.

## Order on the device

The enclave call comes first (the verifier's nonce in, the attestation response out), the EK read second (from `/dev/tpmrm0`), as [architecture.md](architecture.md#device-side-order) sets. The bundle holds both, in that order of production.

## Checks a verifier makes

These are the checks the proposal assumes a verifier makes; the verifier is go-xkms's endorse-01, and its rules are its own. The test-only fixture helper exercises them on synthetic bundles so the proposal is testable.

| Check | Basis |
|---|---|
| Exact key set at every level; `format`, `version`, `binding` | the fields above |
| `response_version` is 2 or 3; strict unpadded base64url | the fields above |
| `verifier_nonce` is 16 bytes and equals the verifier's own nonce | the nonce is the verifier's |
| The 16 bytes occur exactly once in `signed` | assumption: the nonce's position in the response is not public (RM00284 §3.12), so no offset is used |
| `signature` is 96 bytes and verifies over `signed` as ECDSA P-384 with SHA-384 against the enclave key | assumption: the algorithm is inferred, unconfirmed |
| `ftpm_ek.public` has a size field equal to the remaining length and type RSA (0x0001) or ECC (0x0023) | the fields above |
| `ftpm_ek.public` equals the EK read by the verifier, when it has one | proposed to go-xkms |

The signed region and the signature are treated as opaque bytes. The check does not say which root the enclave key chains to.

## Device collector

`scripts/device-lifecycle/collect-evidence.sh` composes the bundle on the Cortex-A55, in the order [architecture.md](architecture.md#device-side-order) sets. Its flags, variable, output and exit codes are in [cli.md](cli.md#collect-evidencesh).

1. It validates every argument and refuses before running anything else: the nonce (32 hex digits), the response version (2 or 3), the handle (persistent range 0x81000000 to 0x81FFFFFF), the template name, and an OUT that is a directory or a link to one.
2. It runs the enclave attestation: `$ELE_ATTEST_CMD NONCE_HEX SIGNED_OUT SIGNATURE_OUT`. The command is named by the environment variable, has no default, and must write the signed region and the signature to the two given paths and exit 0. The collector refuses to run without it. It also refuses an empty signed region, an empty signature and a signature that is not exactly 96 bytes. After any of these refusals the TPM is not read.
3. Only then it reads the EK public area with `tpm2_readpublic -c HANDLE -f tss -o FILE`, a read-only command. It refuses an EK file that is shorter than 4 bytes or whose first two bytes, big-endian, do not equal the remaining length.
4. It composes the JSON bundle, without verifying anything, into a temporary file in OUT's own directory, and renames that to OUT. A refusal or a failed step leaves no new OUT and an existing one unchanged.

The length checks look at the device's own collected output before it publishes; they are not verification of the evidence (no signature check, no nonce search, no type check), which stays with go-xkms and go-trusted-platform.

The collector never calls `tpm2_createek`, `tpm2_clear`, `tpm2_evictcontrol` or any NV-writing command. The handle and the template name are required arguments with no default. The production image's EK is RSA 2048 at 0x81010001 ([ftpm, EK lifecycle](../ftpm/README.md#ek-lifecycle)). The collector composes the bundle in shell and needs no interpreter; the template name is limited to characters that need no JSON escape.

### Run-time needs

- `bash` and coreutils (`base64`, `tr`, `stat`, `od`, `mktemp`, `mv`, `cat`, `rm`, `dirname`, `basename`).
- tpm2-tools, for `tpm2_readpublic`, and the TPM resource manager device `/dev/tpmrm0`.
- The enclave client behind `ELE_ATTEST_CMD`: `ELE_ATTEST_CMD="<path>/ele_client attest"` (see [client.md, Attestation](../secure-key-handling/client.md#attestation)). It needs the shared library `libele_hsm` and access to the enclave node, which only root and the group `xkmsd` have. No board run of it is recorded.

### Packaging

No image installs the collector by default: neither image recipe names it (the production image's package list starts at `platform-image/recipes-core/images/trusted-imx95-image.bb:49`). To opt in, a builder sets `CORE_IMAGE_EXTRA_INSTALL += "trusted-imx95-collect-evidence"`.

The recipe `platform-image/recipes-core/device-lifecycle/trusted-imx95-collect-evidence_1.0.bb` installs the script from this repository to `${sbindir}` at mode 0755, with no network fetch and no EULA. Its `RDEPENDS` are `bash`, `coreutils` and `tpm2-tools`; the enclave client is not one: it has its own opt-in recipe, `trusted-imx95-ele-client`, which brings the library ([client.md](../secure-key-handling/client.md#the-image-recipe)). `tpm2-tools` comes from the `meta-tpm` sublayer of the `meta-security` layer that `platform-image/manifest.lock` pins (commit `c0d1d6200e7a84c39fb940cb1f22aad4b0b3d808`); the sublayer must be in `bblayers.conf`. The production image already carries `tpm2-tools` through `trusted-imx95-ftpm-ek`. The recipe is checked statically (`test/platform_image_collector_test.sh`); no bitbake run has used it.

### What is tested

- Against doubles of the enclave call and the TPM: `test/device_lifecycle_collect_test.sh`.
- With the host-built enclave client over the library fake, through the stand-in control plane (`test/device_lifecycle/control_plane.py`, a test double that verifies no signature): `test/ele_client_test.sh`. A failed attestation writes no bundle and never reads the TPM, and a bundle made for an earlier nonce is refused.
- On the board: step D3 of [board-validation.md](board-validation.md), not yet recorded. `make device-lifecycle-capture-check DL_CAPTURE=<dir>` makes the key-free checks above on its capture, on a host.

The host tests show the order and the bundle's structure, not that go-xkms accepts the bundle.

## Test vectors (test-only)

The fixture helper's `vectors` subcommand writes labelled synthetic cases for this repository's own tests (`test/device_lifecycle_vectors_test.sh`). They are generated at test time and never committed: each run makes a fresh P-384 key in memory, writes only its public half, and signs synthetic regions with it. The real response layout is not public, so they prove the proposal's checks and nothing about the real enclave output. They are not a vector set offered to go-xkms, and not an interface of this repository.

The golden bundles under `test/fixtures/golden/evidence-bundle/v<version>/` are the other kind: they are committed. Each case is the collector's own output for patterned inputs, holds no key and no signature made with one (the 96-byte signature is a counter pattern), and `public-surface/surfaces.lock` names the version of the set (`evidence_bundle_version`). `test/public_surface_golden_test.sh` has the reader pass every case and the collector write each bundle byte for byte.

## Open items

| Item | Belongs to |
|---|---|
| The root the attestation chains to | go-xkms endorse-01 verifier (go-xkms#2656) |
| How the attestation binds the EK | go-xkms endorse-01 |
| The wire encoding and its carriage | go-trusted-platform#886; go-xkms#1573 (`hsm-device-protocol`) |

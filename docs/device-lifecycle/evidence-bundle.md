# device-lifecycle: endorse-01 evidence bundle

> **Status: PROPOSED, pending owner approval, go-xkms and go-trusted-platform** · Row: device-lifecycle · Issue: #177

This page proposes the one evidence bundle the Cortex-A55 hands to go-xkms for endorse-01. go-xkms's endorse-01 verifier and go-trusted-platform #884 (GitHub #886) own the real wire format and the verification; this is the device side's input to them, a proposal for go-xkms and go-trusted-platform, not an interface of this repository. This repository ships no verifier: a test-only fixture helper (`test/device_lifecycle/bundle_fixture.py`) builds and checks synthetic bundles for its own tests and is not a command for users or for the provisioning station. Everything below beyond the order and the caller is proposed, pending owner approval.

## Decision basis

The owner's decision, as recorded in [architecture.md](architecture.md#decision): go-xkms's endorse-01 requires an EdgeLock enclave attestation before it certifies the fTPM's endorsement key (EK), and the Cortex-A55 calls the enclave's key API; the sequence is endorse-01, enroll-01, device-attest-01 in the `tpm` format. That decision fixes only the order and the caller. It does not fix the root, the EK binding, the EK template or the wire encoding.

Provisional defaults followed here, pending the owner ([README](README.md#open-questions-for-the-owner) B1, B3 and A3): the enclave attestation and the EK are carried as two independent items bound by the session; the nonce stays the verifier's; response versions 2 and 3 and a 16-byte verifier nonce are accepted. That the 96-byte signature is ECDSA P-384 is an assumption, unconfirmed.

## Fields

A JSON object, UTF-8, keys sorted, compact separators, one trailing newline. Byte fields are unpadded base64url. Proposed, pending owner approval.

| Field | Type | Size | Meaning |
|---|---|---|---|
| `format` | string | | `trusted-imx95/endorse-evidence` |
| `version` | integer | | `1` |
| `ele_attestation.response_version` | integer | | `2` or `3`, the enclave response version |
| `ele_attestation.signed` | bytes | opaque | the signed region of the response, as the library returns it |
| `ele_attestation.signature` | bytes | 96 | the response signature, read as ECDSA P-384 `r \|\| s` (unconfirmed) |
| `ele_attestation.verifier_nonce` | bytes | 16 | the nonce the verifier chose |
| `ftpm_ek.public` | bytes | 4 or more | a TPM2B_PUBLIC: 2-byte big-endian size, then the public area |
| `ftpm_ek.template` | string | free | the EK template; free text because the template is open |
| `binding` | string | | `session`: option (d), two independent items bound by the session only |

No other key is allowed at any level.

## Order on the device

The enclave call comes first (the verifier's nonce in, the attestation response out), the EK read second (from `/dev/tpmrm0`), as [architecture.md](architecture.md#device-side-order) sets. The bundle holds both, in that order of production.

## Checks a verifier makes

These are the checks the proposal assumes a verifier makes; the verifier is go-xkms's endorse-01, and its rules are its own. The test-only fixture helper exercises them on synthetic bundles so the proposal is testable.

| Check | Status |
|---|---|
| Exact key set at every level; `format`, `version`, `binding` | proposed, pending owner approval |
| `response_version` is 2 or 3; strict unpadded base64url | proposed, pending owner approval |
| `verifier_nonce` is 16 bytes and equals the verifier's own nonce | follows the default: the nonce stays the verifier's |
| The 16 bytes occur exactly once in `signed` | assumption: the nonce's position in the response is not public (RM00284 §3.12), so no offset is used |
| `signature` is 96 bytes and verifies over `signed` as ECDSA P-384 with SHA-384 against the enclave key | assumption: the algorithm is inferred, unconfirmed |
| `ftpm_ek.public` has a size field equal to the remaining length and type RSA (0x0001) or ECC (0x0023) | proposed, pending owner approval |
| `ftpm_ek.public` equals the EK read by the verifier, when it has one | proposed, pending owner approval |

The signed region and the signature are treated as opaque bytes. The check does not say which root the enclave key chains to.

## Device collector

Proposed, pending owner approval. `scripts/device-lifecycle/collect-evidence.sh --nonce HEX --response-version N --ek-handle 0xHHHHHHHH --ek-template S -o OUT` composes the bundle on the Cortex-A55, in the order [architecture.md](architecture.md#device-side-order) sets:

1. It validates the nonce (32 hex digits), the response version (the decimal digit 2 or 3, as the Fields table allows) and the handle (persistent range 0x81000000 to 0x81FFFFFF) and refuses before running anything else.
2. It runs the enclave attestation: `$ELE_ATTEST_CMD NONCE_HEX SIGNED_OUT SIGNATURE_OUT`. The command is named by the environment variable, has no default, and must write the signed region and the signature to the two given paths and exit 0. The collector refuses to run without it.
   Proposed, pending owner approval: it then refuses (exit 2, no OUT, the TPM not read) when the signature file is not exactly 96 bytes.
3. Only if that succeeded, it reads the EK public area with `tpm2_readpublic -c HANDLE -f tss -o FILE`, a read-only command. Proposed, pending owner approval: it refuses (exit 2, no OUT) when the EK file is shorter than 4 bytes or its first two bytes, big-endian, do not equal the remaining length.
4. It composes the JSON bundle into a temporary file, without verifying anything, and copies it to OUT. OUT is written only when every step passed; a failed copy or move fails the collector.

The length checks look at the device's own collected output before it publishes; they are not verification of the evidence (no signature check, no nonce search, no type check), which stays with go-xkms and go-trusted-platform.

The collector never calls `tpm2_createek`, `tpm2_clear`, `tpm2_evictcontrol` or any NV-writing command. The handle is a required argument with no default because the EK template and handle are open. The collector composes the bundle in shell and needs no interpreter. Because shell cannot JSON-escape safely, `--ek-template` must match `^[A-Za-z0-9._-]{1,64}$`; anything else is refused with exit 2 before `ELE_ATTEST_CMD` runs (proposed, pending owner approval; the template stays open).

Run-time needs on the A55 (proposed, pending owner approval):

- `bash`, and coreutils: `base64`, `tr`, `stat`, `od`, `mktemp`, `mv -T`.
- tpm2-tools, for `tpm2_readpublic`, and the TPM resource manager device `/dev/tpmrm0`.
- The enclave client behind `ELE_ATTEST_CMD`: `ELE_ATTEST_CMD="<path>/ele_client attest"` (row 380), untested on a board.

Packaging (proposed, pending owner approval): the opt-in recipe `platform-image/recipes-core/device-lifecycle/trusted-imx95-collect-evidence_1.0.bb` installs `scripts/device-lifecycle/collect-evidence.sh` from this repository (a local file source through `FILESEXTRAPATHS`, no network fetch, no EULA) to `${sbindir}` at mode 0755. Its `RDEPENDS` are `bash`, `coreutils` and `tpm2-tools`; the enclave client (the `secure-key-handling` row) is not one, and `ELE_ATTEST_CMD` has no default. `tpm2-tools` comes from the `meta-security` layer that `platform-image/manifest.lock` pins (`layer_meta_security_path=sources/meta-security`, commit `c0d1d6200e7a84c39fb940cb1f22aad4b0b3d808`), in its `meta-tpm` sublayer, recipe `meta-tpm/recipes-tpm2/tpm2-tools/tpm2-tools_5.7.bb` at that commit (read from git.yoctoproject.org); the sublayer must be in `bblayers.conf`.

No image installs it by default: the production image's package list is `packagegroup-core-boot` only (`platform-image/recipes-core/images/trusted-imx95-image.bb:32`), and neither image recipe names the collector. To opt in, a builder sets `CORE_IMAGE_EXTRA_INSTALL += "trusted-imx95-collect-evidence"`. Making it a default waits for the image work of the `ftpm` row and the `secure-key-handling` row. Deleting the recipe reverses the change. The recipe is checked statically (`test/platform_image_collector_test.sh`); no bitbake run has used it.

It waits on two things: a board run of the enclave client's attestation command and the choice of EK template. The contract `ELE_ATTEST_CMD` has a binding, `ELE_ATTEST_CMD="<path>/ele_client attest"` (row 380, `secure-key-handling`; see "The `attest` command" in [client.md](../secure-key-handling/client.md)), still untested on a board. The collector is tested against doubles for both commands (`test/device_lifecycle_collect_test.sh`) and, with that binding, against the host-built client over the library fake (`test/ele_client_test.sh`); nothing here touches life cycle, which closes only at the provisioning station. That second test runs the whole order against the stand-in control plane (`test/device_lifecycle/control_plane.py`, a test double that verifies no signature): the nonce comes from its `nonce`, the collector's bundle is accepted by `endorse`, then `enroll` and `device-attest tpm` are accepted. With the fake's attestation call failing, the collector exits non-zero, writes no bundle and never runs `tpm2_readpublic`, and `endorse` refuses; a bundle made for an earlier nonce is refused after a new `nonce`. It shows the order and the bundle's structure on a host, not that go-xkms accepts the bundle.

The board run of the collector is step D3 of [board-validation.md](board-validation.md): the collector and the client from a tmpfs, a nonce chosen on the host, the TPM only read. `make device-lifecycle-capture-check DL_CAPTURE=<dir>` makes the key-free checks above on its capture, on a host; it verifies no signature.

## Test vectors (test-only)

The fixture helper's `vectors` subcommand writes labelled synthetic cases for this repository's own tests (`test/device_lifecycle_vectors_test.sh`). They are generated at test time and never committed: each run makes a fresh P-384 key in memory, writes only its public half, and signs synthetic regions with it. The real response layout is not public, so they prove the proposal's checks and nothing about the real enclave output. They are not a vector set offered to go-xkms, and not an interface of this repository.

## Golden bundles (test-only)

`test/golden/evidence-bundle/v1/` holds committed captures of step D3, one directory per case (`rsa-ek-v2`, `ecc-ek-v3`), for the version that `evidence_bundle_version` of `public-surface/surfaces.lock` lists ([public surface stability](../public-surface-stability/README.md)). Their bytes are synthetic and patterned: the signature is not a signature and the EK is no key. `test/public_surface_golden_test.sh` proves that `make device-lifecycle-capture-check` passes each case and that the collector, given the case's inputs, writes its `d3-bundle.json` byte for byte; a change to the fields breaks it. Like the vectors, the goldens prove nothing about the real enclave output and are not offered to go-xkms.

## Open items

| Item | Belongs to |
|---|---|
| The root the attestation chains to | go-xkms endorse-01 verifier; no issue exists yet |
| How the attestation binds the EK | go-xkms endorse-01; no issue exists yet |
| The EK template | go-xkms endorse-01, with the fTPM row ([ftpm](../ftpm/README.md)) |
| The wire encoding and its carriage | go-trusted-platform #884; go-xkms #1521 (GitHub #1573) (`hsm-device-protocol`) |

NXP documents (RM00284 §3.12) are cited by document and section only, never copied.

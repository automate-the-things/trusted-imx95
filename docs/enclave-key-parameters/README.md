# enclave-key-parameters

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-23
> Conflicts with this document are defects. Fix them here first.

This page says where a curve, a key size or an algorithm is chosen in the code today, and what is not built. The requirement and its acceptance are the `enclave-key-parameters` row of [SPEC.md](../SPEC.md); the slices and board steps are in [plan 764](../plans/764.md). The row is not complete.

## Where each parameter is chosen

### Enclave device keys

The caller names the key type on the `ele_client` command line, in `gen <key-params>`, `sign <key-params> <key-id> <msg-fd>` and `pub <key-params> <key-id>` ([client.md](../secure-key-handling/client.md)).

| Name | Key size | Signature | Result |
|---|---|---|---|
| `ecdsa-p256` | 256 bits | 64 bytes, ECDSA with SHA-256 | accepted |
| `ecdsa-p384` | 384 bits | 96 bytes, ECDSA with SHA-384 | accepted |
| `ml-dsa-44`, `ml-dsa-65`, `ml-dsa-87` | none | none | refused: `ele_client: unsupported <name>`, exit 4 |
| any other name | | | usage error, exit 2 |

- The table of names is `ele_key_table` in `secure-key-handling/client/ele_client.c`.
- The refusal is in `run_command` of `secure-key-handling/client/ele_client_cli.c`. It comes before any call to the enclave.
- The mapping to the enclave library's size, permitted algorithm and signature scheme is `gen_key_params` and `sign_key_params` in `secure-key-handling/client/ele_hsm_backend.c`.

`gen` also needs `--split-confirmed`; without it the client refuses to generate any key.

### EK of the firmware TPM

| Where | Accepts | Default |
|---|---|---|
| EK recipe, `TRUSTED_IMX95_FTPM_EK_ALG` (`platform-image/recipes-security/ftpm/trusted-imx95-ftpm-ek_1.0.bb:13`) | `rsa2048` or `ecc256` | `rsa2048` |
| Production image (`platform-image/recipes-core/images/trusted-imx95-image.bb:85`) | `rsa2048` only; any other value stops the build of that image | |

### AHAB signing keys

`scripts/ahab/key-set.py` reads the four SRK public keys and derives the SRK type, the curve and the hash from them (`scripts/ahab/key-set.py:58-62`):

| Curve of the key set | Hash |
|---|---|
| P-256 (`secp256r1`) | SHA-256 |
| P-384 (`secp384r1`) | SHA-384 |
| P-521 (`secp521r1`) | SHA-512 |

A set with mixed curves is refused. `scripts/ahab/boot-image-sign.sh:229` runs the script on `BI_SRK_PUBKEYS` before it signs anything, writes the hash into each image entry (`:312`) and records the type, curve and hash (`:364-365`).

The test key sets take their curve from `AHAB_TEST_CURVE`, `secp256r1` or `secp384r1`, default `secp384r1`. `boot-image.sh`, `sign-test.sh`, `hsm-sign-test.sh` and `srk-hash-check.sh` in `scripts/ahab/` read it.

## What is not built

| Missing | What blocks it |
|---|---|
| An `ecc256` EK in the production image | Nothing: the image check still takes `rsa2048` only, and slice 10 of [plan 764](../plans/764.md) makes it take the configured value |
| ML-DSA where the enclave firmware offers it. No code reads the firmware's version or its algorithm list, so ML-DSA is refused on every firmware, for `gen`, `sign` and `pub` | A confirmed list of the firmware versions that offer it |
| Key generation and signing through xkmsd, on any curve | go-xkms at the pinned tag has no enclave key-custody backend (`platform-image/recipes-security/xkmsd/files/xkmsd.yaml:10-12`), so xkmsd's key operations are unavailable. The shipped client also reports every persistent generate as failed until the counter split is shown on the board |
| Board evidence: steps K1, K2 and K3 of [plan 764](../plans/764.md) | No run is recorded. K3 generates a persistent key, so it needs the owner's explicit approval and is not scripted. It runs only on a board the owner assigns whose counter split is already configured. Configuring the split is a fuse write, which is irreversible and is not a step of the plan |

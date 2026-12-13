# enclave-key-parameters

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-10
> Conflicts with this document are defects. Fix them here first.

## Scope

Enclave device key curve, size and algorithm from the request.

## Acceptance

Enclave device keys take curve, size and algorithm from the request (P-256, P-384; ML-DSA where the ELE firmware lists it), the EK algorithm check accepts the configured EK (rsa2048 or ecc256), and the AHAB hash and SRK type come from the key set. Acceptance: an ELE key generated as P-384 signs and verifies through xkmsd; an ML-DSA request is refused with the typed unsupported error on firmware without it.

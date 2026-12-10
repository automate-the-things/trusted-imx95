# pq-ahab

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-10
> Conflicts with this document are defects. Fix them here first.

## Scope

Hybrid SRK signing of AHAB containers, blocked until the PQC SRK hash fuse at the v1 release candidate.

## Acceptance

AHAB containers are signed with a hybrid SRK set (ECDSA P-384 SRK table plus the ML-DSA SRK table the B0 PQC SRK hash fuse anchors) through the SPSDK signature provider pointed at go-xkms, once the PQC SRK hash fuse is programmed, which is deferred to the v1 release candidate, and no board is fused for it before then; until then images carry the classical set and the manifest states it. Acceptance, blocked until the PQC SRK hash fuse is programmed at the v1 release candidate: on the FRDM-i.MX95 B0 with ELE firmware 2.0.7 and both SRK hashes fused, a container signed with both sets boots, and one whose ML-DSA signature is altered is refused by the enclave.

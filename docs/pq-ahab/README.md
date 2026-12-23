# pq-ahab

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-23
> Conflicts with this document are defects. Fix them here first.

A hybrid SRK set gives an AHAB container two signatures, one classical and one post-quantum, each checked against its
own SRK table. The requirement and its acceptance are the `pq-ahab` row of [SPEC.md](../SPEC.md); the design, the
slices and the open questions are in [plan 763](../plans/763.md).

## What main does today

Nothing signs or checks a hybrid set. Every container is signed with one ECDSA key set, as
[signing-pipeline.md](../boot-container/signing-pipeline.md) describes. These files touch the hybrid set:

| File | What it does |
|---|---|
| `scripts/ahab/key-set.py` | reads the type, curve and hash of a key set; refuses an ML-DSA key and names this row |
| `test/ahab_key_set_test.sh` | holds that refusal |
| `scripts/ahab/rm-layout-check.py` | knows the SRK record algorithm `0xD2` as `ml-dsa`; it holds no hybrid rule |

`scripts/ahab/boot-image-sign.sh` runs `key-set.py` on its four public keys before it signs, so `make boot-image` cannot
sign with an ML-DSA key.

## What is not built

- a test signer that signs with ML-DSA (`scripts/ahab/test-hsm.py` serves ECDSA P-256 and P-384);
- the export, layout check, policy anchor and acceptance of a container with two SRK tables;
- the statement in a manifest of which SRK set an image carries;
- the check of a board capture.

## What blocks it

- The board acceptance needs both SRK hashes in the fuses. A fuse write is permanent: it needs the owner's approval,
  and no script or step of this repository makes it.
- Signing with real keys needs a go-xkms release that signs with an ML-DSA key through an SPSDK signature provider.
- Open: the manifest that states the SRK set, the ML-DSA parameter set of the real keys, how the signer reaches
  go-xkms, and what counts as a refusal by the enclave ([plan 763](../plans/763.md#open-questions)).
- Unconfirmed: the place of the second signature, how the post-quantum SRK hash is computed, and the fuse words that
  hold it. The i.MX 95 Security Reference Manual is not held.

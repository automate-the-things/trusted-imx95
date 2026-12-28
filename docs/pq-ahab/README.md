# pq-ahab

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

A hybrid SRK set gives an AHAB container two signatures, one classical and one post-quantum, each checked against its
own SRK table. The requirement and its acceptance are the `pq-ahab` row of [SPEC.md](../SPEC.md); the design, the
slices and the open questions are in [plan 763](../plans/763.md).

## What main does today

No release container is signed with a hybrid set. `rm-layout-check.py` checks the layout of one when it is given `--pqc-srk-hash`; no script gives it that option. Every other container is signed with one ECDSA key set;
two host tests sign hybrid containers with throwaway keys. `test/ahab_hsm_test.sh` signs through two test HSMs and checks both signatures
([signing-pipeline.md](../boot-container/signing-pipeline.md#hybrid-container)); `test/ahab_policy_test.sh` signs with key files and runs the policy check on the result. These files touch the hybrid set:

| File | What it does |
|---|---|
| `scripts/ahab/key-set.py` | reads the type, curve and hash of a key set. With `--pqc` it reads a hybrid set: ECDSA P-384 keys before the option, ML-DSA-65 or ML-DSA-87 keys after it, and it also prints the parameter set. Without `--pqc` it refuses an ML-DSA key. `hsm-sign-test.sh` passes `--pqc` when `AHAB_TEST_PQC` is set |
| `test/ahab_key_set_test.sh` | holds both: the hybrid sets it reads and the keys and sets it refuses |
| `scripts/ahab/test-hsm.py` | the test signer. With an ML-DSA key it signs whole data and refuses a pre-hashed digest; with an ECDSA P-256 or P-384 key it signs only a digest. It holds one key per process. `hsm-sign-test.sh` starts a second one with an ML-DSA key for the hybrid test container |
| `test/ahab_hsm_test.sh` | signs a plain message with an ML-DSA-65 and an ML-DSA-87 test key through SPSDK's `proxy` signature provider and verifies the signature; signs a hybrid test container with each and checks both of its signatures |
| `scripts/ahab/hsm-sign-test.sh` | with `AHAB_TEST_PQC=mldsa65` or `mldsa87`, signs a test container with two SRK tables through two test HSMs |
| `scripts/ahab/msg-sig-check.py` | with a third argument, checks the ECDSA and the ML-DSA signature of a container with two SRK tables |
| `scripts/ahab/rm-layout-check.py` | with `--pqc-srk-hash`, holds each OEM container to the hybrid shape: an ECDSA P-384 table first, an ML-DSA-65 or ML-DSA-87 table second, the hash of each table and the length of each signature. It verifies no signature. Without the option it refuses a container with two tables. A single ML-DSA table always fails. No script passes the option |
| `test/ahab_rm_layout_test.sh` | runs the layout check on hybrid fixtures it writes, good and bad. They hold no real signature |
| `scripts/ahab/policy-check.sh` | compares the hash of each OEM container's second SRK table with the optional policy key `PQC_SRK_TABLE_HASH`. With the key, every OEM container must have a second table of that hash; without it, a second table fails |
| `test/ahab_policy_test.sh` | runs the policy check on hybrid and classical test containers, with and without that key |
| `scripts/ahab/accept.sh` | rejects a mismatch of the second SRK table's hash at stage 2.2, class `anchor` |
| `test/ahab_accept_test.sh` | checks that a classical image under a policy with `PQC_SRK_TABLE_HASH` is rejected at stage 2.2 |
| `scripts/okp-record-check.py` | takes the optional `pqc_srk_hash` of a provisioning record (B0 only, [record-format.md](../oem-key-provisioning/record-format.md)) |

`scripts/ahab/boot-image-sign.sh` runs `key-set.py` on its four public keys, without `--pqc`, before it signs, so `make boot-image` cannot
sign with an ML-DSA key.

The provider string for an ML-DSA key has no `prehash`: with one, SPSDK sends a digest and the test signer refuses it.
SPSDK's ML-DSA key class hashes the data and signs that digest as the ML-DSA message: for a container with the hash the
SRK record names, SHA-384 for ML-DSA-65 and SHA-512 for ML-DSA-87. The key class's own default is SHA-384 for both. A check made without
SPSDK must hash the data the same way first.

## What is not built

- the export and the complete acceptance of a container with two SRK tables, and the layout check of one in `make boot-image`;
- the statement in a manifest of which SRK set an image carries;
- the check of a board capture.

## What blocks it

- The board acceptance needs both SRK hashes in the fuses. A fuse write is permanent: it needs the owner's approval,
  and no script or step of this repository makes it.
- Signing with real keys goes through go-xkms's PKCS#11 module, for both signatures. It needs a go-xkms release whose
  module signs with an ML-DSA key.
- Open: the manifest that states the SRK set, the ML-DSA parameter set of the real keys, and what counts as a refusal
  by the enclave ([plan 763](../plans/763.md#open-questions)).
- Not confirmed on a board: the place of the second signature, how the post-quantum SRK hash is computed, and the fuse
  words that hold it. The layout check takes the second signature to start where the first ends, as the pinned SPSDK
  3.15.0 writes it, and the hash to be the SHA-512 of the whole second table (IMX95RM §13.6.1.1, §13.6.1.3). The
  i.MX 95 Security Reference Manual is not held.

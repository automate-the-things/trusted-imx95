# Key chain from key exchange to import, against an enclave double

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

This page belongs to the `oem-key-provisioning` row of [SPEC.md](../SPEC.md). [cli.md](cli.md) lists the commands.

A host-side exercise of the whole chain: `make okp-chain-test` builds a `key_exchange_req` signed message and a
`key_import` blob for `mimx9596` (revision `b0`) with the pinned SPSDK 3.15.0 on throwaway keys, and a host-only enclave
double derives the master key on its own side and accepts the blob only if the key it unwraps is the test key.

**This proves nothing about a device.** The chain matches SPSDK with itself, not the vendor's specification of the
enclave: the double follows the SPSDK source, not an enclave description. Nothing is sent to a board, no fuse or
life-cycle step is involved, and this file gives no command to reach a device. The double is the only enclave.
`test/okp_host_only_test.sh` reads this exercise's scripts and fails on any device-transport tool or path in them.

## What the test does

`scripts/ahab/key-chain-test.sh` (run through `test/key_chain_test.sh`, which also checks that no 64-hex-digit run is in
the output and that the clone is unchanged), in a `mktemp -d` directory outside the clone, removed on exit:

1. Generates throwaway keys: an SRK set (P-384) that signs the message, the OEM exchange key (P-256), the double's own
   key (P-256, the stand-in for the device key) and a foreign P-256 key.
2. Builds the `key_exchange_req` with the OEM private key and the double's public key in the configuration, so SPSDK
   derives the master key while it loads the configuration (salt flag bit 0: the peer public key digest it writes into
   the message salts the derivation). SPSDK hands the master key back as the message object's `oem_import_mk_sk`
   attribute; the command-line export writes no key file. The script reads it by attribute name into the work
   directory, so a rename in another SPSDK release fails the test. `nxpimage -v` would log the secrets, so the test
   does not pass it.
3. Checks the message signature with `scripts/ahab/msg-sig-check.py`, independently of SPSDK.
4. Builds the `key_import` blob of a fresh random test key wrapped under that master key, and a second blob under the
   made-up master key of `scripts/ahab/key-import-test.sh` ([key-import-tlv.md](key-import-tlv.md)).
5. Runs `scripts/ahab/enclave-double.py` (the `cryptography` package only, no SPSDK import). It is given only its own
   private key, the message, the OEM public key, the blob and the SHA-256 of the expected key. It checks the message's
   algorithm, salt flags and user fixed info digest, checks the peer public key digest against the OEM public key before any derivation,
   checks that the blob's last two items carry the wrapped-key and signature tags, derives the master key (P-256 ECDH,
   then HKDF-SHA256), the wrapping and CMAC keys, checks the blob's CMAC, unwraps
   the key (RFC 3394) and compares its SHA-256. It prints no key: only that it accepted the blob, the
   name of the step that refused it, or why an input is unusable.

Six wrong inputs must each be refused:

| Wrong input | Refused at |
| --- | --- |
| A foreign key in the double's place | the CMAC check |
| A mismatched OEM public key | the digest check, before any derivation |
| A blob under the made-up master key | the CMAC check |
| The good blob with its signature item's tag changed | the tag check, before any derivation |
| One flipped byte of the signed message | step 3, the signature check |
| A message with a non-zero user fixed info digest | the message check, before any derivation |

The P-256 ECDH the double uses is checked against the published vector of RFC 5903 section 8.1 in
`test/fixtures/okp-kat/rfc-vectors.json` (`key-import-check.py kat`), with a negative that flips one byte.

## Sources

The double follows the SPSDK 3.15.0 source by file: `spsdk/image/ahab/signed_msg.py` (the key exchange payload and
the derivation), `spsdk/crypto/hkdf.py` and `spsdk/crypto/keys.py` (the public key digest). The vendor flow the row
plans is described in AN14861 Rev. 1.0 §2, §5.2 and §5.3 (written for the RT1180) and RM00284 Rev. 4.5 §3.20 and
§3.2.6.3; this exercise has not been checked against them. Primitives: RFC 5903 §8.1, RFC 5869, RFC 3394, RFC 4493.

## Provisional defaults

Each is the owner's to change.

- Salt flag bit 0 only. The double refuses a message with any other salt flag set, such as bit 1 (the SRK hash as
  salt): it holds no SRK hash.
- No user fixed info (a zero digest in the message; the derivation then uses empty info). The double refuses a
  non-zero digest: SPSDK 3.15.0 derives with the plaintext fixed info, which the message does not carry.
- Master key type `OEM_IMPORT_MK_SK`, volatile; the imported key as in [key-import-tlv.md](key-import-tlv.md).
- The imported key's lifetime in this exercise is `ELE_KEY_IMPORT_PERSISTENT`. On a device, a persistent import
  updates the enclave's key store, which is tied to the monotonic counter fuses (RM00284 Rev. 4.5 §2.4, §2.4.2). No
  device run is made with this template. No key exchange or import runs on a development board, not even a volatile one
  on throwaway keys, until a reader who holds RM00284 Rev. 4.5 confirms that such a run writes neither the key store's
  non-volatile storage nor a counter bit, and that it does not need the SRK hash fused
  ([architecture.md](architecture.md#order-of-the-steps)).

## Open

- Whether the i.MX 95 enclave derives the master key this way: needs the i.MX 95 Security Reference Manual and a
  device; not tested.

# Key-import TLV blob on test keys

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

This page belongs to the `oem-key-provisioning` row of [SPEC.md](../SPEC.md). [cli.md](cli.md) lists the commands.

A host-side exercise of the wrapped-key blob format. `make okp-import-tlv-test` builds a `key_import` TLV blob for
`mimx9596` (revision `b0`) with the pinned SPSDK 3.15.0 (`nxpimage signed-msg tlv export`) around a fresh throwaway
test key, then parses and verifies it.

**This proves nothing about a real device and documents no production import path.** A throwaway P-256 key stands in
for the device key-agreement key; the wrapping key is derived from it only for this test. Nothing is sent to a board,
no fuse or life-cycle step is involved, and this file gives no command to import a blob into a device. No key exchange
or import runs on a development board, not even a volatile one on throwaway keys, until a reader who holds
RM00284 Rev. 4.5 confirms that such a run writes neither the key store's non-volatile storage nor a counter bit, and
that it does not need the SRK hash fused ([architecture.md](architecture.md#order-of-the-steps)).

`test/okp_host_only_test.sh` reads this exercise's scripts and fails on any device-transport tool or path in them.
Keys that protect a fleet wait for the owner's key ceremony decisions; wrapping or import keys held in memory or in files are
acceptable only as disposable development keys, discarded after use.

## What the test does

`scripts/ahab/key-import-test.sh` (run through `test/key_import_test.sh`, which also checks the clone is unchanged):

1. In a `mktemp -d` directory outside the clone, generates two ECDSA P-256 keys (`device` stands in for the device
   key-agreement key, `oem` is the host side), a third foreign one, and a fresh 32-byte random test key. The directory,
   keys included, is removed on exit.
2. Derives a 32-byte test MK_SK from the ECDH of the two P-256 keys (HKDF-SHA256 over the shared secret), once from
   each side, and requires the two values to be equal. This derivation is a stand-in made up for the test, not the
   derivation of any real device.
3. Builds the blob from a configuration written from the template of
   `nxpimage signed-msg tlv get-template -t key_import` (AES key, 256 bits, RFC 3394 wrapping, CMAC), giving
   `import_key` and `oem_import_mk_sk_key`, so SPSDK wraps and signs it.
4. Parses and verifies the blob with SPSDK.
5. Checks the blob independently of SPSDK (`scripts/ahab/key-import-check.py`, the `cryptography` package): derives the
   wrapping and CMAC keys from the MK_SK with HKDF-SHA256 and the info strings the SPSDK source uses, checks the
   trailing 16-byte CMAC over everything before it, unwraps the wrapped key and compares it with the test key.
6. Flips one CMAC byte, one ciphertext byte (offsets from the blob layout, counted back from its end), and checks the
   blob under a different MK_SK: each is rejected by the independent check (exit 1).
7. Changes the tag of the signature TLV (0x5E), then the tag of the wrapped-key TLV (0x55): the independent check
   refuses each blob as unusable (exit 2).

## Findings with the pinned SPSDK 3.15.0

These hold for the version pinned in `scripts/ahab/requirements.txt` (SPSDK 3.15.0).

- `nxpimage signed-msg tlv verify` holds no key, so it checks structure and field values only. It accepts a blob with a
  flipped CMAC byte or a flipped ciphertext byte. The test therefore asserts those rejections with the independent
  check, and prints the SPSDK result as information only.
- The CMAC and the RFC 3394 unwrap of the checker follow the SPSDK source (salt: 32 zero bytes when no SRK hash is
  given; info strings `oemelefwkeyimportwrap256` and `oemelefwkeyimportcmac256`). That matches SPSDK with itself, not
  the vendor's specification of the enclave side. The section of the vendor reference that defines the key-import
  blob is to be cited here by the owner before this is relied on for anything else.

## Provisional defaults

Each may change.

- Key: AES 256, permitted algorithm CMAC, usage Cache and Sign message, persistent lifetime, life cycle CURRENT,
  key ID 0, MK_SK key ID 0.
- Wrapping RFC 3394, signing CMAC, no SRK hash (zero salt).
- The blob offsets the tamper step uses are those of this blob under SPSDK 3.15.0 (32-byte key, 40-byte wrapped value);
  a bump of the pin or another key size needs new ones.

## Production prerequisites

Two conditions must both hold before any production key is wrapped or imported. Until both are confirmed, there is
**no production import path**, and no fleet key is imported. These are this project's design constraints, not vendor
statements.

1. **The wrap runs in custody.** The key agreement, the key derivation, the wrap and the CMAC for a key that protects
   more than one device run inside the HSM or inside go-xkms custody, and the station receives only the wrapped blob.
   The import master key and the wrapping and CMAC keys derived from it are fleet secrets: in the flow of AN14861
   §5.2 the enclave side uses NXP's production key-agreement key, so every device with the same SRK hash derives the
   same keys. Host software that holds these keys in memory or in files, as this exercise does, is for disposable
   development keys only.
2. **The peer key is authenticated independently of the station.** Before wrapping, the HSM or go-xkms side checks
   the enclave's key-agreement public key itself. It checks the key against one of two things: an NXP key-agreement
   public key that it already trusts from an authenticated NXP source, or authenticated evidence that binds the peer
   key to the device, such as an enclave attestation that the HSM side checks against an NXP root it trusts. A key
   that the station relays, and that only the station checks, does not count. The key reaches the HSM side through
   the station, and signing the key-exchange request authenticates the OEM to the enclave, not the enclave's key to
   the HSM side. So a compromised station could substitute a public key whose private half it knows, derive the same
   wrapping keys, and unwrap the OEM key from the blob, even with every host secret kept inside the HSM.

## Open

- Which key a real import carries, how the MK_SK is agreed with the device (see
  [key-exchange-msg.md](key-exchange-msg.md)), is not settled. The SRK hash salts the derivation of a production
  import; the exercise uses none yet ([plan 381](../plans/381.md#slices), slice 7).
- Whether the enclave accepts this blob: not tested, needs a device.
- **Production blocker:** no held vendor document shows a way to authenticate the enclave's key-agreement public key
  independently of the station on the i.MX 95. NXP may publish or sign the production key-agreement public key
  through a channel the HSM side can verify, or the enclave's attestation may bind that key to the device; neither
  is confirmed. Until a vendor-documented mechanism is confirmed, production import stays blocked, even if the wrap
  itself runs inside the HSM (prerequisite 2).
- Whether go-xkms can perform the key agreement, derivation, wrap and CMAC inside its custody: not confirmed.
  Production import is blocked until it can (prerequisite 1).
- Whether a wrapped blob is bound to one device on the i.MX 95: not confirmed. Until it is, a blob is custodied as a
  reusable provisioning credential ([architecture.md](architecture.md#wrapped-blob-custody)).

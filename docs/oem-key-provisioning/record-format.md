# Station record format

> **Status: NORMATIVE** · Scope: trusted-imx95 station record (Status: proposed, pending owner approval) · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

This page is a station-side proposal. The record schema and the registry belong to go-trusted-platform
([SPEC.md](../SPEC.md), Boundaries). Nothing here is a device fact.

The provisioning station leaves one record per device. This page proposes the fields of that record
and what it must never hold. Until the owner answers, the checker uses these defaults for the record's open choices: the
enclave UID is the key, with the board serial alongside; only a hash of each wrapped blob is kept,
never the blob; the SRK lock state and the life-cycle state before and after are mandatory. They sit
in one table at the top of the test-only checker `test/okp/record-check.py`, so another owner answer is a one-line edit.

## Station signature

The station signs each record with a station key held in an HSM; that signature is the minimum protection of a
record and covers the whole record, every field below, not only any device evidence it carries
([architecture.md](architecture.md#the-station-record)). A record without a valid station signature is not a
provisioning record. The signature envelope is not chosen: it is go-trusted-platform's. The checker reads the
plain JSON payload and does not check the signature.

## Fields

JSON object. "Optional" marks a field the station may not be able to read back on every device.

| JSON name | Type | Required |
| --- | --- | --- |
| `device_uid` | string | yes |
| `board_serial` | string | yes |
| `soc_revision` | string (`A0`, `A1`, `B0`) | yes |
| `srk_hash_algorithm` | string | yes |
| `srk_hash` | hex string, 64 characters on A0/A1, 128 on B0 | yes |
| `pqc_srk_hash` | hex string, same width | optional (B0 only) |
| `srk_lock_states` | non-empty object, lock name to boolean (true locked) | yes |
| `life_cycle_before`, `life_cycle_after` | string | yes |
| `ahab_events` | list, expected empty | yes |
| `boot_image_digest` | lowercase hex string, 64 or 128 characters: the digest of the signed boot image this device loaded at the pre-close gate ([Boot image digest](#boot-image-digest)) | yes |
| `enclave_fw_version` | string | yes |
| `spsdk_version` | string | yes |
| `enclave_lib_version` | string | optional |
| `public_keys` | list of `{key_id, public_key_hash}` | yes |
| `key_policy` | list of `{key_id, algorithm, usage}` | optional |
| `monotonic_counter` | integer | yes |
| `step_times` | object, step name to RFC 3339 timestamp with a zone | yes |
| `station_id`, `operator_role` | string | yes |
| `outcome` | string | yes |
| `payload_hashes` | list of lowercase hex strings, 64 or 128 characters | optional |
| `secure_object_ids` | list of strings | optional |

The public-surface list holds this table's version (`station_record_version`); the record carries no version in
band. Three synthetic records under `test/fixtures/golden/station-record/v1/` (`after-a1`, `after-b0` and
`before-a1`, the last without `life_cycle_after`, `outcome` and `step_times`) show the table; their hashes are
patterned and their hash width follows the silicon revision.

Public keys are carried as a key ID and a hash, not as key material. A device ID that looks like
hex or base64 of 32 bytes or more is refused, so write the UID in its reported text form.

## Boot image digest

Pre-close gate item 7 ([architecture.md](architecture.md#pre-close-gate-and-the-close)) writes to these places:

- **Per device, in this record:** `boot_image_digest` holds the digest of the signed boot image this device
  loaded at the pre-close gate, read back from that boot. It is SHA-256 (64 characters) or SHA-512 (128
  characters) of the image as shipped, in lowercase hex. The checker refuses any other width and
  any upper-case digit. It accepts upper-case hex in the SRK hashes and the public key hashes only. A record
  without this field is refused. All of this holds in pre-close mode too.
- **Per release, outside the record:** the expected digest is one value per release, computed with the same
  algorithm over the signed image to be shipped. It is a station input that comes with the release image,
  not a per-device fact, so no record field holds it.
- **The comparison:** the station compares the two before the close. A mismatch stops the close, the gate
  runs again from a fresh boot, and the record's `outcome` names the failure. A record whose `outcome` is
  success states that its `boot_image_digest` equalled the release's expected digest. Anyone holding the
  release digest can repeat the comparison from the record alone.

## What the checker refuses

> **Internal and test-only.** The checker is a test helper under `test/okp/`: nothing installs it,
> no Makefile target runs it, and it is not a command of this repository yet. The record it reads is a public
> surface ([SPEC.md](../SPEC.md), row `public-surface-stability`), and the reader becomes a command
> ([plan 759](../plans/759.md), slice 15).
> `make test` runs it on the fixtures (test/okp_record_check_test.sh).

The checker reads one record and touches no device. It prints one line: `ok` for a valid record, or that the file is
not readable JSON. For a refused record it prints one line per problem, with the file and the JSON path and never the
value. The exit codes are 0 for a valid record, 1 for a refused one and 2 for a file that
is not readable JSON or a usage error. It refuses:

- a missing required field, or a value of the wrong type (a field the table does not name is accepted, and the secret
  checks below still read it);
- a silicon revision other than those in the table (case and surrounding whitespace are ignored);
- a PEM or OpenSSH private-key header in any string or key name;
- a key name that is itself plain hex or base64 of 32 bytes or more;
- a key name on the deny list: private key, secret, session key, wrapped key, blob, token, password,
  API key, secure-object contents, names for a station credential, and names for an operator's
  personal data (operator name, full name, email, phone; a value is never judged, so use a role). A term matches
  anywhere in the name; case and punctuation are ignored;
- a string of plain hex or base64 of 32 bytes or more outside the declared hash fields;
- an SRK hash that is not hex or whose width does not match the silicon revision (256-bit on A0/A1, 512-bit on B0),
  and a public key hash that is not hex of 64 or 128 characters. Upper case is accepted in these fields;
- a boot image digest that is not lowercase hex of 64 or 128 characters;
- malformed nested evidence: a lock state that is not true or false (or an empty lock object), a step
  time that is not an RFC 3339 timestamp with a zone, and a payload hash that is null, not a string, or
  not lowercase hex of 64 or 128 characters. Each is named by its path; the member's name and value are
  not printed.

It does not refuse a non-empty `ahab_events` list outside pre-close mode, or a `pqc_srk_hash` on A0 or A1.

## Device evidence in a record

If a record carries device-signed evidence, it counts only under two conditions:

- the nonce was generated for that one request by the verifier or the HSM side, not chosen by the station, and the
  evidence arrived within a response time that side bounds;
- the signature checks against an NXP root or attestation key that the verifier trusts independently of the
  station.

An attestation public key that the station itself puts in the record proves nothing about the device. Without
such evidence, a record is only as trustworthy as the station that wrote it.

## Pre-close mode

> **Internal and test-only.** A second mode of the same test helper, used only by tests
> (`test/okp_pre_close_test.sh`, `test/okp_record_check_test.sh` and `test/public_surface_golden_test.sh`), reads
> one JSON file and runs nothing against a device. It checks a
> record written before the irreversible step: `life_cycle_before` is OEM open (case and spacing
> ignored), `ahab_events` is an empty list, and `srk_hash`, `srk_lock_states`, `enclave_fw_version`,
> `spsdk_version`, `public_keys`, `soc_revision` and `boot_image_digest` are present. `life_cycle_after`, `outcome` and
> `step_times` are not required, since such a record cannot hold them. Every other required field of the table is
> still required, and the ordinary field, hash-width and secret checks still run.

A third mode, `--fields`, prints the field names of the table, one per line, for the public-surface list and reads no
record; `test/public_surface_golden_test.sh` uses it.

There is no public target and no public invocation of the checker yet.

## A public surface

The record is a public surface of this repository: the `public-surface-stability` row of [SPEC.md](../SPEC.md) names
it, `public-surface/surfaces.lock` holds its version, and three golden records guard its fields
([public-surface-stability](../public-surface-stability/README.md)). Its form is proposed: go-trusted-platform owns the
final schema and the signature envelope. Until the version 1 release-candidate freeze the fields may change, with the
list and the goldens in the same commit.

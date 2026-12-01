# Tamper-evident audit trail of key use and signing: survey

Row: secure-key-handling (#17). Issue: #82. Status: survey for the owner. Nothing here is a decision.

## 1. Question

The threat model (#48) asks how the board can show, after the fact, which key signed what, at whose request and when. This survey looks at ways the board could keep a tamper-evident record of each key use and signing operation, how that record leaves the board for go-trusted-platform or go-xkms to check, and what is left of it after a reboot, a power cut or a tamper response. It does not choose go-xkms's protocol (SPEC.md, `hsm-device-protocol` row). It does not run or script any fuse, life-cycle or provisioning step.

"Tamper-evident" here means that a verifier can detect a record that has been removed, reordered or changed. It does not mean the record cannot be destroyed. No design in this survey stops an attacker with root on the Linux side from deleting the log. The aim is that a deletion is visible to a verifier and cannot be hidden.

## 2. Sources surveyed

All sources are public. Versions are those fetched on 2026-11-12.

| # | Source | Version | URL |
|---|---|---|---|
| S1 | NXP `imx-secure-enclave` (ELE HSM API library, headers `include/hsm/`, README) | tag `lf-6.6.52-2.2.2`, `se_version.txt` 1.1.1 | https://github.com/nxp-imx/imx-secure-enclave |
| S2 | Schneier and Kelsey, "Secure Audit Logs to Support Computer Forensics", ACM TISSEC 2(2) | 1999 | https://www.schneier.com/academic/archives/1999/01/secure_audit_logs_to.html |
| S3 | Crosby and Wallach, "Efficient Data Structures for Tamper-Evident Logging", USENIX Security | 2009 | https://www.usenix.org/legacy/event/sec09/tech/full_papers/crosby.pdf |
| S4 | RFC 9162, Certificate Transparency Version 2.0 | RFC, December 2021 | https://www.rfc-editor.org/rfc/rfc9162 |
| S5 | OP-TEE documentation, "Secure storage" (REE FS and RPMB FS) | `latest` build of optee.readthedocs.io; newest optee_os tag at the time is 4.11.0 | https://optee.readthedocs.io/en/latest/architecture/secure_storage.html |
| S6 | Linux kernel documentation, "IMA Template Management Mechanism" | docs.kernel.org, built from 7.4.0-rc2 | https://docs.kernel.org/security/IMA-templates.html |
| S7 | systemd `journalctl(1)`, Forward Secure Sealing options | systemd 262 | https://www.freedesktop.org/software/systemd/man/latest/journalctl.html |
| S8 | go-trusted-platform README | `main` at 641fd51b21fa (newest tag `v0.1.0-alpha`) | https://github.com/jeremyhahn/go-trusted-platform |
| S9 | go-xkms README | `main` at d55b1b73c78f | https://github.com/jeremyhahn/go-xkms |
| S10 | RFC 9334, Remote ATtestation procedureS (RATS) Architecture | RFC, January 2023 | https://www.rfc-editor.org/rfc/rfc9334 |

S2's page on schneier.com returned 404; the paper's PDF at https://www.schneier.com/wp-content/uploads/2016/02/paper-auditlogs.pdf was reachable. The paper's scheme is summarised from the paper's well-known design; this survey did not re-read the PDF line by line (§8).

## 3. What an audit record must carry

The issue asks for "which key, which request, when". A record that answers that, and that a verifier can chain, needs at least:

- a sequence number that increases by one per record;
- the hash of the previous record (the chain link, §4.1);
- the key: its key store and key identifier in the enclave (S1 names keys by key store handle and a 32-bit key identifier), and, for a signing key, a digest of its public key so a verifier need not trust the identifier;
- the operation (generate, import, sign, verify, delete, key store update) and its result code;
- the request: a digest of the message or digest that was signed, and the identity of the caller (go-xkms's request identifier when one is given; the local process otherwise);
- the time: the board's clock at the time, and the boot counter (§6), because the board's clock is not trusted on its own (see the trusted-time survey, #77).

Whether the record should hold the signed digest itself or only a hash of it is a privacy question (Q4).

## 4. Building blocks on the device

### 4.1 Hash-chained and signed logs

Schneier and Kelsey (S2) describe a log on an untrusted machine in which each entry is chained to the one before it by a hash and authenticated by a MAC whose key is replaced by a one-way hash of itself after each entry. Because the old key is destroyed, an attacker who takes the machine later cannot forge or change entries written before the take-over; they can only cut the log short or stop writing it. A verifier that knows the first key can check the whole chain.

Crosby and Wallach (S3) replace the linear chain with a history tree, a Merkle tree that grows by appending. The logger publishes a signed commitment to the tree root after each append or batch. A verifier can then ask for a short proof that an entry is in the log and that a newer commitment extends an older one, without reading the whole log. Certificate Transparency (S4) standardises the same idea: a signed tree head over an append-only Merkle tree, with inclusion and consistency proofs, checked by independent monitors.

What this means for the board:

- A plain hash chain is enough to show reordering or editing. It shows a cut only if the verifier holds a later commitment (a chain head) than the one on the board. So the board must send chain heads off the board often (§5).
- The chain head is signed by an enclave key used only for audit (an ELE key whose usage is restricted to signing, S1 `hsm_key.h` key usage flags). A usage flag limits what the key may do, not which process may ask the enclave to do it: any caller with access to the key store session, a root-capable Linux process included, can have the enclave sign with it. The key not being extractable keeps it on the board, but it does not make the logger the key's only user, and it does not by itself make deletions visible. A root-capable attacker can drop the records written after the verifier's last accepted head, build a fabricated extension of that head, and have the enclave sign it; the §5 check that a new head extends the stored one passes on it.
- So, with a logger on Linux, a signed head protects only history already committed to an independent verifier (the heads it has accepted): editing, reordering or cutting that history is visible (S3, S4). Records after the last accepted head have no protection against Linux root. Protecting them needs a logger isolated from Linux root that holds exclusive authorization to use the audit key, for example an OP-TEE trusted application or the Cortex-M7 holding the only key store session that can use it. Whether the i.MX 95 enclave can restrict a key's use to one caller or one execution domain is **unconfirmed**: no source read here shows such a mechanism (§8).
- The forward-secure MAC of S2 needs a key that is destroyed after use. A key held by the Linux side and ratcheted in RAM gives that property only for entries written before the attacker arrived. An enclave key cannot be ratcheted in that way through the HSM API in S1, as far as this survey found (§8).

### 4.2 Anchoring in the enclave's monotonic counter

S1 exposes the monotonic counter in two places:

- `hsm_dev_mono_counter` partitions the counter's fuse words between the ELE HSM and the V2X HSM and SHE. The header says this can be issued once per device. If no partition has been written to the fuses, counter operations return a warning and give no rollback protection. This is a fuse step; this survey does not run or script it, and the owner's oem-key-provisioning row (SPEC.md) owns it.
- The key store flags: with the monotonic flag and the strict-operation flag set, a key store update completes only when the counter has been advanced (`hsm_key_store.h`). The header notes that newer ELE firmware renames strict to sync. Past the store's update cap, or with no partition written, updates are still accepted with a warning and no counter advance, so the caller must treat counter warnings as failures ([monotonic-counter-survey.md](monotonic-counter-survey.md) §3.1, §4).

S1 does not show an API that lets an application read or advance the counter for its own use, separate from a key store update (§8).

What this means for the board:

- The counter is made of fuse words, so each advance burns fuse bits, and the count of advances in the board's life is bounded. RM00284 Rev. 4.5 says Get Info reports a 16-bit chip monotonic counter and an HSM API splits the monotonic-counter fuse words among users (§3.19, p. 80; §3.24, pp. 102-103). The exact count each user gets needs the i.MX 95 Security Reference Manual, which is not yet available (§8). The counter cannot be advanced once per log record.
- The counter does **not**, on the sources read, anchor the audit chain. An earlier draft proposed writing the current chain head into the audit record of each strict key store update (key generate, import, delete). That record is a log entry outside the key store blob. The counter protects only the blob (and only while it is configured and still advancing, which the caller must confirm, treating any counter warning as a failure; [monotonic-counter-survey.md](monotonic-counter-survey.md) §4). Advancing it authenticates nothing outside the blob, so Linux can keep the current key store and still delete or replace the log history, head included. Signing does not update the key store, so it does not advance the counter either.
- The counter could anchor the head only through a mechanism that commits the head inside the protected store atomically with the store update, so that one counter advance covers both. No source read here documents such a mechanism. The data storage service below is a candidate, but whether a data object is committed in the same strict operation as a key change, and whether it is covered by the counter, is **unconfirmed** (§8).
- The key store blob itself is written by NXP's NVM daemon to a directory on the Linux file system (`/etc/ele/` for the ELE on i.MX 95, S1 README Table 2). The enclave encrypts and authenticates it; the counter guards it against rollback. The audit log would sit beside it, not inside it.

The enclave's data storage service (S1 `hsm_data_storage.h`) stores small data objects under the key store. Writing each chain head there would cost a key store write. Whether a data storage write advances the counter, needs a strict operation, or is committed together with a key change is not stated in the header, so its counter behaviour and its cost are **unknown** (§8).

The enclave also reports an event list: the events the firmware has raised since the last power cycle, each with a command id and response code (S1 `hsm_get_event.h`). The list is cleared by a power cycle, so it cannot carry a trail, but the logger can read it at start-up and log it.

The enclave's device attestation (S1 `hsm_dev_attest.h`) returns the SoC id and revision, the life cycle, the firmware hash, the OEM SRK hash and a nonce supplied by the caller, signed by the enclave. A verifier can use it to know the board's enclave firmware, life cycle and OEM SRK hash. It does not tie a chain head to the attestation (the head is signed by a different key), and it says nothing about the Linux image, the IMA list or the logger, so it does not show which software wrote or signed the head (§4.4, §5).

### 4.3 Anchoring in the eMMC RPMB

An eMMC's Replay Protected Memory Block is a small partition whose writes are authenticated by an HMAC under a key programmed once into the device, and carry a write counter kept by the eMMC, so an old write cannot be replayed (S5). OP-TEE uses it in two ways (S5):

- the RPMB file system (`CFG_RPMB_FS=y`) stores trusted application objects in the RPMB itself. OP-TEE states its rollback protection level as 1000 (hardware controlled by the TEE) with RPMB and 0 without it;
- with both the REE file system and RPMB enabled, OP-TEE keeps a hash of the REE file system's state in an RPMB file (`dirfile.db.hash`), so files kept in the Linux file system cannot be rolled back either.

S5 says a single-block RPMB write is atomic by the eMMC specification, and that OP-TEE updates a file's FAT entry last, so a file operation is atomic.

What this means for the board:

- A small trusted application could hold the audit chain's head (sequence number and head hash) in RPMB and update it on each record or each batch. Unlike the fuse counter, the RPMB write counter is not a fuse, but it is still finite: 2³² authenticated writes, about 1.36 years at 100 writes a second and about 50 days at 1,000, and one head update can take several writes ([monotonic-counter-survey.md](monotonic-counter-survey.md) §3.3). Per-record updates fit only if the signing rate, times the writes per update, times the product's service life stays inside that write budget; otherwise the head is raised per batch, with the batch size set from the audit rate. The audit rate, the batch size and the service life are not set, so whether per-record updates fit is **not confirmed**; eMMC wear and write latency are further limits (not quantified here, §8). The log body stays in a Linux file; the RPMB head makes a rollback or truncation of that file visible on the board itself, before any export.
- The RPMB key is written once to the eMMC. S5 describes OP-TEE deriving it from the eMMC serial number and the Hardware Unique Key, and warns that using RPMB before the board is secured can lock out later access once it is. This is a provisioning step that this survey does not run or script; the RPMB survey (#62) and the oem-key-provisioning row own it.
- Whether the FRDM-IMX95-PRO's boot medium has an RPMB partition that OP-TEE can reach, and whether NXP's OP-TEE for the i.MX 95 enables `CFG_RPMB_FS`, was not confirmed from public sources in this survey (§8).
- The Linux kernel has an RPMB subsystem in recent releases; its documentation page was not reachable from this survey (§8).

### 4.4 The Linux IMA measurement log

IMA appends a measurement entry for each file or buffer its policy selects; the template sets what each entry holds, from the file hash and name (`ima-ng`, the default) to its signature (`ima-sig`) or the buffer itself (`ima-buf`) (S6). On a board with a TPM each entry is also extended into a PCR, and a verifier checks the list against a TPM quote. go-trusted-platform is built around that TPM model (S8).

What this means for the board:

- IMA measures what the kernel loads or reads under policy, not application events. It is not a place to record key use or signing requests.
- The measurement list lives in kernel memory and starts again on each boot. Without a TPM it has no hardware anchor. SPEC.md does not list a TPM on the board; it lists the enclave and an SE051 secure element. Whether the SE051 could serve as an anchor is an open question in SPEC.md and is not taken up here.
- IMA can measure the audit logger's binary and configuration, but on this board that measurement is **not attested**. The enclave's device attestation (§4.2) covers the SoC id and revision, the life cycle, the enclave firmware hash, the OEM SRK hash and the caller's nonce. It does not cover the IMA list, the Linux image or the logger. A compromised kernel can present a substituted IMA list beside a perfectly valid attestation, and presenting the two together is not a TPM PCR quote: nothing binds the list to the signed evidence. So the logger's identity is not attested by any evidence surveyed here, and a verifier cannot learn from it which logger wrote the trail.
- That guarantee is unavailable until an isolated measurement path cryptographically binds the measurements into authenticated evidence: for example a component outside Linux's control that extends a register or counter the enclave signs over, or an enclave attestation call that takes caller-supplied measurement data. No such mechanism is shown for the i.MX 95 in the sources read here; any such mechanism is **unconfirmed** (§8).

### 4.5 Linux-only sealing (journald FSS)

systemd's journal can seal its files with Forward Secure Sealing: a sealing key kept on the host evolves at a set interval, and a verification key kept elsewhere checks the seals (S7, `--setup-keys` and `--verify-key`). It is the S2 idea applied to the journal. Its sealing key is a file on the host, so it protects only the entries sealed before an attacker gained root, and it does not use the enclave. It is the cheapest option and the weakest.

## 5. How the trail leaves the device

Neither go-trusted-platform's README (S8) nor go-xkms's README (S9) describes an intake for a device audit trail. go-xkms's README says that event systems are outside the library's scope and belong to consuming applications. The format below is therefore a proposal for the owner, not a protocol; the transport is go-xkms's to choose (SPEC.md `hsm-device-protocol` row).

A transport-neutral export bundle could carry:

1. the records after the sequence number the verifier last acknowledged;
2. a signed head over the chain (or tree root, S3, S4): sequence number, head hash, boot counter, board time, and a nonce the verifier sent, signed by the enclave audit key;
3. when the verifier asks, an enclave device attestation over the same nonce (S1 `hsm_dev_attest.h`), so the verifier knows the board's life cycle, enclave firmware hash and SRK hash at the time of the nonce. It does not attest the Linux image, the IMA list or the logger, so it is not evidence of which logger produced the head (§4.4). In RATS terms (S10) the board is the attester, the bundle is the evidence, and go-trusted-platform or go-xkms is the verifier.

The verifier keeps the newest head it has accepted. A later bundle must extend it: for a linear chain the verifier recomputes the chain from its stored head; for a tree, a consistency proof does the same with less data (S3, S4). A board that shows a shorter chain, or a head that does not extend the stored one, has lost or rewritten records. The check covers only history up to the stored head: if Linux root can use the audit key, a fabricated extension of the stored head passes it (§4.1).

The audit key's public key and an attestation are exported at enrolment, so heads can still be checked after the key is gone (§6). The public key reaches the verifier through Linux, so the verifier accepts it only if it is authenticated independently of Linux, for example by enclave evidence that binds that key to the device, checked against an NXP root the verifier trusts. The device attestation of §4.2 does not cover the audit key, and whether the i.MX 95 offers a key attestation that does is **unconfirmed** (§8); until then, an audit public key supplied by a compromised Linux at enrolment is the attacker's.

Pull (the verifier asks, with a nonce) gives freshness, if the verifier also bounds the time it waits for the answer. Push (the board sends after each signing) keeps the window between a signing and the verifier's copy small, but a pushed head carries no verifier nonce: its signature authenticates an old head as well as a current one, so the verifier treats it as "at least this far", never as the board's current state, until a nonce-bound pull confirms it. Q3 asks which.

## 6. What survives a reboot, a power cut or a tamper response

| Event | Lost | Kept | Source |
|---|---|---|---|
| Reboot | IMA list; enclave event list; records not yet written to storage | log file and key store blob on the file system; RPMB head; heads already exported | S1, S5, S6 |
| Power cut | the record being written, if it was not flushed, which may leave one structurally incomplete final frame (discarded and logged on recovery, not tampering); with batched commits, up to N − 1 flushed records past the head are kept but are promoted only if each passes the isolated logger's tag (below) | RPMB writes are atomic per block (S5); every record from the trusted starting point through the head, re-verified on recovery (below); the key store's state as of the last strict update (S1) | S1, S5 |
| Tamper response | not confirmed for the i.MX 95 (§8). If the response erases the enclave's keys, the audit key goes too, and no new head can be signed | heads and the audit public key already exported; the log file, if storage is not wiped | — |

To keep a power cut from looking like tampering, the logger writes and flushes the record first, then updates the head (RPMB or signed head). Write-then-flush orders the record before the head, but it does not make an append atomic: a power cut during a write can leave a partial record, or trailing bytes the file system has not filled, after the last complete one. The recovery rule below is a proposal for the owner; no source read here defines it.

- **Record framing.** Each record is a frame: a length field, the payload (sequence number, previous-record hash, event), and an authentication tag over the length and payload. The tag is a MAC under a key that only the isolated logger holds (in option B, a key the trusted application derives and never exports). Completeness is structural and does not depend on the tag: a frame is *structurally complete* when its length field is fully present, the length lies within fixed bounds (no shorter than an empty payload with its tag, no longer than the maximum record size), and every byte that length announces, tag included, is in the file. Whether the tag verifies is a separate check, made on every structurally complete frame.
- **Trusted starting point.** Verification starts from a point Linux cannot choose: the genesis record, with sequence number 0, a previous-record hash fixed at enrolment (for example a hash of the device identity and the audit public key) and its own tag. To spare recovery from re-reading the whole log, the owner may instead use a checkpoint: the sequence number and hash of an earlier record, which the isolated logger writes into the same rollback-protected store as the head (the RPMB head of option B) when it archives older records. A checkpoint held only in the log file, or anywhere else Linux can write, is not a trusted starting point. Records before a checkpoint are then protected only by heads already exported (§5).
- **Commit mode and the allowed tail.** The logger writes and flushes a record, then commits a head when its batch is full. With per-record commits (N = 1), the log is at most one record ahead of the head. With batched commits of a configured batch size N (§4.3), it is at most N records ahead, and only the last of them can be structurally incomplete, because it is the one being written when the power fails. N is part of the logger's protected configuration: if Linux could raise it, it could hide a truncation inside a longer allowed tail.
- **Recovery.** The logger runs four steps, in order, before it appends anything:
  1. *Verify the committed chain.* From the trusted starting point through the head, it parses every frame, checks every tag, checks that sequence numbers are consecutive, and recomputes every previous-record hash from the frame before. The frame at the head's sequence number must hash to the head's value. A structurally complete frame that fails its tag, a broken link or sequence, a structurally incomplete frame at or before the head, a hash that does not match the head, or a log that ends before the head, is tampering. Matching only the last committed record is not enough: Linux root could change an earlier record and leave the last one, with its stored previous-record hash, untouched.
  2. *Verify the tail.* After the head, it reads frame by frame with the same checks. Every structurally complete frame must pass its tag and chain from the one before, or it is tampering.
  3. *Classify what is left.* Parsing stops at the first point where the remaining bytes do not form a structurally complete frame: the length field is cut off, the length is outside its bounds (as with zero fill), or fewer bytes remain than the length announces. Those bytes run to the end of the file. If they are shorter than one maximum-size frame, they are a torn append: not tampering. The logger truncates the file to the end of the last structurally complete frame and records "torn append discarded" with the byte count in the boot record. Longer leftover bytes are tampering. A tail of more than N frames, counting a torn final frame, is tampering. A structurally complete frame whose tag fails is never a torn append, wherever it is.
  4. *Promote.* Only when steps 1 to 3 pass does the logger commit a head over the verified tail records. A power cut during recovery leaves either the old head, so recovery runs again with the same result, or a head that already covers the tail; RPMB writes are atomic per block (S5), provided the head fits in one block.
- **What a power cut can leave.** Because each frame is written and flushed before the head moves, a power cut leaves the committed chain intact and at most one structurally incomplete final frame after up to N − 1 complete ones, which recovery discards and logs. The rule assumes the file system never shows, after a power cut, a structurally complete frame whose bytes were not all written (for example a length field followed by stale or zero blocks of the announced size). If the board's file system can do that, a power cut is reported as tampering: a false alarm, never a missed forgery. Whether it can is **unconfirmed** (§8).
- **What the tag adds.** A length bound and an unkeyed hash chain do not show that the logger wrote a record: Linux root can keep the head, rewrite earlier records or append or replace up to N tail records with fabricated events, recompute the hash links and reboot before the next head is committed or exported. The MAC stops that only if Linux root cannot use the MAC key. That holds only for an isolated logger with exclusive use of its keys, which is **unconfirmed** on this device (§4.1, §8). With a logger on Linux (option A alone, or B fed by a Linux logger), root holds the MAC key, so steps 1 and 2 catch only accidental corruption: the tail cannot be authenticated, and recovery must not promote it under a trusted head. It records the tail as unverified, and the verifier treats it so; the committed chain is then protected only against heads already exported (§5).
- **What guarantee remains.** With option B and an isolated logger that has exclusive use of its MAC key, its audit key and the RPMB head (unconfirmed, §8): changing, removing, inserting or reordering any record from the trusted starting point through the committed head is detected on the board, because every tag and link is checked; replacing the log and the head together with an older pair is stopped by RPMB's replay protection (S5). Records after the head are not protected the same way: removing up to N of the latest records, the last of which may be torn, looks the same as a power cut and is **not detected**; with per-record commits that is the one record in flight. Linux root can therefore drop up to N of the latest records on any boot, but it cannot forge, alter or reorder records while the MAC key is exclusive to the isolated logger. With option A, or with a logger on Linux, none of this holds on the board, and history is protected only up to heads already exported (§5). The owner sets N against this loss as well as against the RPMB write budget (§4.3).

After recovery, the logger appends a "boot" record that carries the enclave's event list (S1 `hsm_get_event.h`) and a boot counter. A boot counter needs persistent, rollback-protected storage; the RPMB head of option B can carry it. Without B there is no such store: an enclave data object is not shown to be covered by the counter (§4.2), so the boot counter is then only as trustworthy as the log file.

What the enclave does on a tamper event on the i.MX 95, and what it erases, is in the Security Reference Manual, which is missing (SPEC.md). The hsm-self-defence tamper survey (#44) covers it; that file is not on main, so this survey does not depend on it.

## 7. Options

| Option | What it is | Detects | Needs | Cost |
|---|---|---|---|---|
| A | Hash-chained log file on Linux; heads signed by an enclave audit key; heads exported (§5) | edits, reordering and truncation of history already committed to the verifier (heads it accepted); nothing after the last accepted head if Linux root can use the audit key (§4.1) | one enclave signing key for audit | low |
| B | A, plus the head in RPMB through an OP-TEE trusted application | truncation and rollback on the board, before export, only if the trusted application itself is the logger with exclusive use of the audit key; a head fed by a Linux logger can be fed fabricated records | RPMB key programmed (provisioning); OP-TEE with RPMB on the i.MX 95 (unconfirmed); OP-TEE as the single RPMB owner, so not with NXP's SPL rollback index ([rpmb-survey.md](rpmb-survey.md) §7.3); exclusive key use by the TA (unconfirmed, §8) | medium |
| C | A, plus the head committed with each strict key store update | **unconfirmed**: nothing beyond A unless the head is committed inside the protected store atomically with the update (§4.2); a head in an audit record outside the blob is not authenticated by the counter, and Linux can delete or replace it | a documented mechanism that commits the head atomically with the store update (none found, §8); the counter fuse partition (provisioning); fuse wear | unknown (§8) |
| D | A or B with a Merkle tree (S3, S4) instead of a linear chain | the same as A or B | more code in the logger and the verifier | medium |
| E | journald Forward Secure Sealing only (S7) | edits before a compromise | nothing from the enclave | lowest; weakest |
| F | IMA as the trail | — (not fit: IMA does not record application events, S6) | — | — |

C's guarantees and cost are both unconfirmed. It is not an available anchor until a documented, confirmed mechanism commits the head atomically with the key store update, and its counter cost depends on how such a mechanism, for example the data storage service, uses the counter, which is unknown (§4.2, §8).

Recommendation, where the sources support one: start with A alone, with a linear chain, and claim for it only what it gives with a logger on Linux: protection of history already committed to the verifier. Protection of records after the last accepted head needs an isolated logger with exclusive use of the audit key (Q2), which is unconfirmed on this device (§8). Add B when the RPMB question (#62) is settled. Do not rely on C unless such a mechanism is confirmed (§4.2). IMA may measure the logger locally, but no evidence surveyed attests that measurement, so no claim about the logger's identity is made to a verifier (§4.4). Move to D if the trail grows large enough that sending the whole chain to the verifier is a problem.

## 8. What could not be confirmed

- The number of monotonic counter advances the i.MX 95's fuses allow, and whether `hsm_data_storage` advances the counter on each write: needs the i.MX 95 Security Reference Manual, which is not yet available (the counter width and fuse-word split are in RM00284 Rev. 4.5 §3.19, §3.24; see §3).
- Whether the i.MX 95 enclave can attest one of its own public keys (the audit key) so that a verifier can authenticate it independently of Linux, and which NXP root that evidence chains to (§5).
- Any mechanism that commits an audit chain head inside the protected key store atomically with a key store update, so that the counter covers it (option C, §4.2, §7). Neither the data storage header nor any other source read here documents one.
- Whether S1 has an application-usable counter read or increment apart from key store updates: none was found in the headers at `lf-6.6.52-2.2.2`.
- What the enclave erases on a tamper response on the i.MX 95.
- Whether NXP's OP-TEE for the i.MX 95 enables the RPMB file system, and whether the board's eMMC RPMB is reachable from OP-TEE.
- The Linux kernel RPMB subsystem documentation: the page https://docs.kernel.org/next/misc-devices/rpmb.html returned 404.
- RPMB write endurance and latency for the board's eMMC: the JEDEC eMMC specification is not public. The RPMB write budget (audit rate, batch size, authenticated writes per head update on NXP's OP-TEE, product service life) is not set, so whether the 32-bit write counter lasts the product's life is not confirmed ([monotonic-counter-survey.md](monotonic-counter-survey.md) §3.3).
- The audit record framing, the trusted starting point (genesis record or checkpoint), the recovery rule and the per-record MAC (§6) are proposals, not taken from any source. Whether an OP-TEE trusted application on the i.MX 95 can hold a MAC key that Linux root cannot use is unconfirmed, as is the logger's isolation (below). Whether the board's file system can show, after a power cut, a structurally complete frame whose bytes were not all written is not confirmed; if it can, a power cut is reported as tampering. Whether the head and any checkpoint fit in one RPMB block, so that each update is atomic, is not confirmed. The batch size N, which bounds the undetected tail truncation, and the maximum record size are not set.
- S2: the schneier.com archive page returned 404; the PDF was reachable but was not re-read in full for this survey.
- Whether the i.MX 95 enclave can limit the use of a key to one caller, one key store session or one execution domain (for example OP-TEE or the Cortex-M7), so that an isolated logger has exclusive use of the audit key. S1's key usage flags restrict operations, not callers; no source read here shows such a mechanism.
- Any mechanism on the i.MX 95 that cryptographically binds an IMA or logger measurement into authenticated evidence, outside Linux's control. The enclave's device attestation fields in S1 do not include such data (§4.2, §4.4).
- Any intake for an audit trail in go-trusted-platform or go-xkms: their READMEs (S8, S9) describe none; their source was not searched.

## 9. Questions for the owner

1. **Which audit design should the board use?** Options: A, A+C, A+B(+C), D, E (§7). Recommendation: A now, add B after #62 is settled; C only if a mechanism that commits the head atomically with the key store update is confirmed (§4.2, §8); not E alone, not F (IMA's measurement of the logger is not attested on this board, §4.4).
2. **Where does the logger run?** It must sit on the only path to the enclave's HSM API, so it follows SPEC.md's open question of which core calls that API. Options: (a) Cortex-A55 Linux, in the daemon that calls the HSM API; (b) the Cortex-M7, with the trail stored through Linux; (c) an OP-TEE trusted application. Recommendation: put the logger in the same component that holds the HSM session, whichever core the owner picks for it. With (a), the trail protects only history already committed to the verifier, because Linux root can use the audit key (§4.1); (b) or (c) protects later records only if that component has exclusive use of the audit key, which is unconfirmed on this device (§8).
3. **How does the trail leave the board?** Options: (a) the verifier pulls, with a nonce; (b) the board pushes after each signing; (c) both. Recommendation: (c), a push after each signing and a pull with a nonce for freshness (§5). The transport is go-xkms's decision.
4. **What does a signing record hold about the request?** Options: (a) the signed digest; (b) a hash of the signed digest; (c) only go-xkms's request identifier. Recommendation: (b) together with the request identifier when one is given, so that the trail does not hold the signed content but a verifier holding the request can still match it.
5. **What happens when the trail cannot be written?** For example: storage is full, or the RPMB head cannot be updated. Options: (a) refuse to sign (fail closed); (b) sign and raise an alarm (fail open). Recommendation: (a), because a signing with no record defeats the trail; no source decides this.
6. **Is a separate enclave key for audit acceptable?** Options: (a) a dedicated audit signing key in the enclave; (b) reuse the device identity or attestation key. Recommendation: (a), so that the audit key signs nothing but heads (S1 key usage flags) and its use can itself be logged. The usage flags do not restrict which caller uses the key (§4.1).
7. **After a tamper response, should the board start a new trail under a new audit key, or stay out of service until it is re-enrolled?** Recommendation: none until the i.MX 95 tamper behaviour is confirmed (§8, #44).

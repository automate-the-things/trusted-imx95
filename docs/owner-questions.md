# Owner questions

> **Status: REFERENCE** · Scope: questions about the trusted-imx95 device that wait for its owner · Last verified: 2026-12-23
> The stamp covers the names, paths and question numbers on this page. It does not cover the vendor facts, which are as they stood when each question was raised.

Each entry carries its own status. Where [SPEC.md](SPEC.md) states a rule on
the same subject, SPEC.md holds. A page that depends on an open question names
it here by number and states it as open. A recommendation is advice, not a
decision.

Each entry gives the question, its options, the recommendation if one was
made, and its source: a note, with its section and item number. The notes are
not in the tree; `git log --all -- <path>` finds each one in the history. Vendor documents are cited by document, revision and section only
([references/](references/README.md)).

## boot-container

1. **How is the boot container's anti-rollback floor implemented?** The SPEC
   rows require the floor to follow both the enclave's monotonic counter and
   the AHAB version field; the open part is how each is implemented. Options:
   the fuse version as a coarse security epoch raised only for security fixes;
   the SW version checked by SPL against RPMB as the per-release number, with
   the enclave counter (RM00284 Rev. 4.5 §3.24) joined to it in a way not yet
   chosen. Recommendation: both together, with the fuse version left at 0
   until the OEM floor's fuse word is confirmed (IMX95RM §13.5.1.1).
   Source: `docs/boot-container/anti-rollback-survey.md` §5 item 1. Status:
   open, the owner's: owner-queue item 470 (the Security Reference Manual:
   which fuse word holds the floor, and what enforces the SW version on the
   device). Until then `fuse_version` stays 0, numbered as question 3 says,
   and the host check holds both version fields. The floor is no index that
   SPL keeps in RPMB: OP-TEE alone owns RPMB (question 235).
2. **When, and by whom, is the fused floor raised (the enclave commit)?**
   Options: (a) a manual, owner-authorised step after a new image has booted
   and been confirmed good, outside this repository's scripts; (b)
   automatically by the boot firmware after a good boot. Recommendation: (a);
   (b) could brick a device whose recovery image is older than the new floor.
   Source: `docs/boot-container/anti-rollback-survey.md` §5 item 2. Status:
   answered, (a): a manual step with the owner's recorded approval, at the
   provisioning station only, after the new image has booted and been
   confirmed good; never scripted, and none before the version 1 candidate
   ([oem-key-provisioning/architecture.md](oem-key-provisioning/architecture.md),
   "Fuse writes and the SRK hash"; company ruling 1881).
3. **What numbering do the version fields follow?** Options: (a) fuse
   version as a security epoch, SW version as a monotonic release counter;
   (b) both equal to the release number. Recommendation: (a); per-release
   raises would exhaust the fused capacity. Source:
   `docs/boot-container/anti-rollback-survey.md` §5 item 3. Status:
   answered, (a): the fuse version is the security epoch, the SW version the
   release counter (company ruling 2306; the recommendation of
   [plan 376](plans/376.md), and fuse capacity cannot be recovered).
4. **Which tool writes the version fields?** Options: (a) imx-mkimage; (b)
   SPSDK's AHAB configuration. Recommendation: follow the signing-tool choice
   (question 62), and set both fields explicitly rather than rely on the
   default of 0. Source: `docs/boot-container/anti-rollback-survey.md` §5
   item 4. Status: answered, (b): SPSDK's AHAB configuration, with both
   fields written out in every container; a configuration without one is
   refused ([plan 376](plans/376.md), slice 1).
5. **Do the Cortex-M7 and Cortex-A55 containers share one version policy?**
   Options: (a) one policy and number for every OEM container; (b) a number
   per container. Recommendation: (a), until it is confirmed whether the
   enclave keeps one OEM floor or one per container. Source:
   `docs/boot-container/anti-rollback-survey.md` §5 item 5. Status:
   answered, (a): the same two floors apply to every OEM container
   ([plan 376](plans/376.md), slice 1).
6. **Must the unconfirmed fuse items be closed before a version policy is
   fixed?** Options: (a) yes, obtain the missing manuals first; (b) no, adopt
   the reversible SW-version numbering now and defer every fuse decision.
   Recommendation: (b) now, (a) before the first fuse commit on any device.
   Source: `docs/boot-container/anti-rollback-survey.md` §5 item 6. Status:
   answered, (b) now and (a) before the first fuse commit on any device: the
   SW version is numbered now, `fuse_version` stays 0 (company ruling 2306;
   question 3, and company ruling 1881 allows no fuse before the version 1
   candidate).
7. **Which host tool is pinned for loading and writing the board?** Options:
   (a) standalone uuu; (b) SPSDK's `nxpuuu`; (c) both, uuu as fallback.
   Recommendation: (b), with standalone uuu as an unpinned manual fallback.
   Source: `docs/boot-container/dev-boot-workflow-survey.md` §10 item 1.
   Status: answered, (b): `nxpuuu` of the pinned SPSDK; there is no unpinned
   fallback (company ruling 2306; the loader [plan 376](plans/376.md)
   recommends, and every tool is pinned).
8. **Which part and silicon revision is the board?** Options: (a) read the
   board manual (UM12527 Rev. 1.0) and marking and record it; (b) query it at
   first power-up with `nxpele get-info` in OEM open. Recommendation: (a),
   confirmed by (b) if (b) works. Source:
   `docs/boot-container/dev-boot-workflow-survey.md` §10 item 2. Status:
   answered, (b), by a read of the running board: the FRDM-IMX95-PRO carries
   an i.MX 95 of revision 2.0 (`B0`) ([plan 381](plans/381.md);
   [oem-key-provisioning/architecture.md](oem-key-provisioning/architecture.md),
   "Development board readings").
9. **Obtain the missing manuals?** Options: (a) request the reference and
   security reference manuals under NDA now; (b) test in OEM open only and
   defer every fuse question. Recommendation: (a). IMX95RM is held;
   the Security Reference Manual is not. Source:
   `docs/boot-container/dev-boot-workflow-survey.md` §10 item 3. Status:
   open, the owner's: owner-queue item 470. The reference manual is held;
   the Security Reference Manual is outstanding.
10. **How are the eMMC boot partitions laid out for recovery?** Options: (a)
    one boot partition, recovery by serial download only; (b) a known-good
    container in the second boot partition, switched with `mmc partconf`;
    (c) (a) plus a prepared SD card per board. Recommendation: (c) until the
    board confirms the ROM's partition behaviour (IMX95RM §13.12.2.2, §13.13.10),
    then reconsider (b). Source:
    `docs/boot-container/dev-boot-workflow-survey.md` §10 item 4. Status:
    answered, (b): `boot0` and `boot1` each hold one full container set, and
    an update writes only the copy the board did not start from; each first
    write needs the owner's approval, and none is made in the field before a
    test board has shown the ROM's fallback ([plan 204](plans/204.md), slice
    29).
11. **Is the diagnostic board run automated in the signing pipeline on a lab
    board?** Options: (a) yes, event output attached to every candidate as
    diagnostics; (b) manual for now. Recommendation: (a) once question 7 is
    settled; it never replaces the host-side acceptance. Source:
    `docs/boot-container/dev-boot-workflow-survey.md` §10 item 5. Status:
    answered, (b): board runs are manual; an automated board run is out of
    scope ([plan 376](plans/376.md), "Out of scope").
12. **How are fuse-capable tool commands kept out of the loop?** Options: (a)
    always suppress fuse-script output and wrap `nxpele` so only read
    commands run; (b) keep the fuse scripts, quarantined, as review material.
    Recommendation: (a). Source:
    `docs/boot-container/dev-boot-workflow-survey.md` §10 item 6. Status:
    answered, (a): every export passes `--no-fuse-scripts` and fails if a
    fuse script is left, and `scripts/ahab/nxpele-ro.sh` lets only read
    commands through ([plan 376](plans/376.md), slice 4).
13. **Where do the approved SRK hash and revocation and version policy come
    from, and how is a container's signature checked?** Options: (a) owner
    records kept in reviewed files outside the build, checked by
    `nxpimage ahab verify` plus anchor, role and policy checks once the
    negative fixtures behave as expected; (b) as (a) with a second,
    independent signature check; (c) rely on a board run in OEM open.
    Recommendation: (a), moving to (b) if `verify` does not reject bad
    signatures; never (c). Source:
    `docs/boot-container/dev-boot-workflow-survey.md` §10 item 7. Status:
    answered, (a): the policy file is a reviewed input with no default, and
    acceptance checks signature, anchor and policy in three stages
    ([plan 376](plans/376.md), slices 3 and 7); a hybrid container also gets
    the independent signature check of [plan 763](plans/763.md), slice 6.
14. **Where does the tooling read the enclave event log?** Options: (a)
    U-Boot's `ahab_status` on the console; (b) Linux through the secure
    enclave library; (c) both. Recommendation: (a) first. Source:
    `docs/boot-container/ele-event-log-survey.md` §8 item 1. Status:
    answered, (a): the decoder reads U-Boot's `ahab_status` output, and
    takes the raw words of `scripts/ahab/nxpele-ro.sh get-events` where
    U-Boot has no such command; Linux is not used (company ruling 2306;
    [plan 376](plans/376.md), slice 5 and board step B2).
15. **Which U-Boot release is pinned?** Options: (a) mainline `v2026.01` or
    later; (b) NXP `lf_v2025.04`; (c) the board BSP's. Recommendation: (a) or
    (b), following the platform image; not older mainline. Source:
    `docs/boot-container/ele-event-log-survey.md` §8 item 2. Status:
    answered, (b), at a later release: NXP's `lf_v2026.04` at the commit
    `boot-container/inputs.lock` pins, the U-Boot of the image's BSP release
    ([plan 900](plans/900.md), "Files").
16. **What is the source of truth for the event code tables?** Options: (a)
    U-Boot's tables at the pinned tag; (b) the enclave API manual; (c) (a)
    now, checked against (b) when obtained. Recommendation: (c). Source:
    `docs/boot-container/ele-event-log-survey.md` §8 item 3. Status:
    answered, (c): the tables come from U-Boot at the pinned commit
    ([plan 376](plans/376.md), slice 5) and are checked against RM00284 Rev.
    4.5, which is held (company ruling 2306; the vendor's document is the
    source for a vendor's code).
17. **What is the pass criterion before the SRK hash is fused?** Options: (a)
    host-side checks only; (b) accept exactly the event set a signed image
    reports on the unfused open board; (c) both. Recommendation: (c). Source:
    `docs/boot-container/ele-event-log-survey.md` §8 item 4. Status:
    answered, (c): the host acceptance passes, and the board reports exactly
    the event set recorded for a signed image on the unfused open board
    (company ruling 2306; it fails closed, and a board run never replaces
    the host acceptance).
18. **What is the pass criterion after the SRK hash is fused, before
    closing?** Options: (a) zero events; (b) zero events in the secure boot
    groups only. Recommendation: (a); the close stays a manual owner step.
    Source: `docs/boot-container/ele-event-log-survey.md` §8 item 5.
    Status: answered, (a): zero events, item 3 of the pre-close gate
    ([oem-key-provisioning/architecture.md](oem-key-provisioning/architecture.md),
    "Pre-close gate and the close"). The close stays a manual step with the
    owner's approval.
19. **Does the event decoder fail on an unknown code?** Options: (a) fail;
    (b) report and continue. Recommendation: (a) for pass/fail checks, (b)
    for display. Source: `docs/boot-container/ele-event-log-survey.md` §8
    item 6. Status: answered, (a) for a verdict and (b) for display:
    `--strict` fails on an unknown code, and without it the decoder reports
    the code raw ([plan 376](plans/376.md), slice 5).
20. **Obtain the non-public manuals for the event log?** Options: (a) request
    them; (b) use public sources and the board's output. Recommendation: (a).
    RM00284 Rev. 4.5 and IMX95RM are held; the Security Reference
    Manual is not. Source: `docs/boot-container/ele-event-log-survey.md` §8
    item 7. Status: open, the owner's: owner-queue item 470. RM00284 Rev.
    4.5 and the reference manual are held.
21. **How does the build obtain and pin the enclave firmware?** Options: (a)
    a text manifest of URL, version and digests, fetched at build time after
    licence acceptance and never committed; (b) commit the image or a private
    submodule; (c) build images without it. Recommendation: (a). Source:
    `docs/boot-container/ele-firmware-survey.md` §Questions for the owner,
    item 1. Status: answered, (a): `boot-container/inputs.lock` pins the
    version, the address and the digests; the container is taken only after
    the licence is accepted and is never committed
    ([plan 376](plans/376.md), slice 6).
22. **May a release publish a `flash.bin` that embeds the NXP firmware
    container?** Options: (a) yes, if the package licence allows it; (b) no,
    ship a script that fetches and assembles after the user accepts the
    licence; (c) ask NXP. Recommendation: (b) until the licence is read.
    Source: `docs/boot-container/ele-firmware-survey.md` §Questions for the
    owner, item 2. Status: answered: no. A release publishes the parts
    lists, digests and signatures, and the image and the boot container stay
    private; it ships no assembling script ([plan 885](plans/885.md),
    question 5).
23. **Which enclave firmware package version to start from?** Options: (a)
    2.0.7, as in NXP's current BSP; (b) 2.0.2, as in U-Boot's documentation.
    Recommendation: (a). Source: `docs/boot-container/ele-firmware-survey.md`
    §Questions for the owner, item 3. Status: answered, (a): 2.0.7
    ([SPEC.md](SPEC.md), row `pq-ahab`; pinned in
    `boot-container/inputs.lock`).
24. **B0 or B1 silicon?** Options: read the boot log, or carry both firmware
    containers and select at build time. Recommendation: carry both, select
    by a build variable, confirm from the boot log before the first signed
    image. Source: `docs/boot-container/ele-firmware-survey.md` §Questions
    for the owner, item 4. Status: answered: B0, read from the running board
    (question 8), so the build carries the B0 firmware container only
    ([plan 381](plans/381.md)).
25. **When may the anti-rollback commit run, and by whom?** Options: (a) only
    as a manual, documented step after a release has passed on that board;
    (b) automatically by the updater; (c) never on development boards.
    Recommendation: (a), and (c) on development boards. Source:
    `docs/boot-container/ele-firmware-survey.md` §Questions for the owner,
    item 5. Status: answered, (a) and (c): as question 2; never on a
    development board (company ruling 1881).
26. **Does each release record the enclave firmware package next to its fuse
    version?** Options: yes, in the release manifest; no. Recommendation:
    yes. Source: `docs/boot-container/ele-firmware-survey.md` §Questions for
    the owner, item 6. Status: answered, yes: the signing record of a
    release names the enclave firmware package and its digest beside the
    `fuse_version` and `sw_version` of each OEM container (company ruling
    2306; the record already names every input by digest,
    [plan 376](plans/376.md), slice 7).
27. **Does the first release encrypt any boot image?** Options: (a) no, sign
    only; (b) the U-Boot and TF-A container only; (c) two containers.
    Recommendation: (a). Source:
    `docs/boot-container/encrypted-boot-survey.md` §9 item 1. Status:
    answered, (a): sign only (company ruling 2306; as question 162 decides
    for update bundles, and the images carry no secret, question 28).
28. **Should the SPEC say that boot images carry no secret and no non-public
    code?** Options: (a) yes, as a boot-container requirement; (b) decide
    image by image. Recommendation: (a). Source:
    `docs/boot-container/encrypted-boot-survey.md` §9 item 2. Status:
    answered, (a): a requirement of the `boot-container` row (company ruling
    2306; it follows from question 27).
29. **Which signing tool, given AHAB 2.0 on B0?** Options: (a) SPSDK; (b) CST
    4.0.1 or later; (c) keep CST 3.1.0 only on an A1 part. Recommendation:
    (a). Source: `docs/boot-container/encrypted-boot-survey.md` §9 item 3.
    Status: answered, (a): SPSDK ([plan 376](plans/376.md), "Lower layers
    reused"; [SPEC.md](SPEC.md), row `pq-ahab`).
30. **How is the silicon revision confirmed?** Options: (a) the owner reads
    it from the board or its documentation; (b) from a boot log of the board
    as shipped. Recommendation: whichever comes first; both are reads only.
    Source: `docs/boot-container/encrypted-boot-survey.md` §9 item 4.
    Status: answered: read from the running board, revision B0 (question 8;
    [plan 381](plans/381.md)).
31. **If boot encryption is adopted later, how widely is one DEK shared?**
    Options: (a) one per release; (b) one per board; (c) one per batch.
    Recommendation: none. Source:
    `docs/boot-container/encrypted-boot-survey.md` §9 item 5. Status:
    answered: no DEK exists, as no boot image is encrypted (company ruling
    2306; it follows question 27). Adding encrypted boot is a new feature
    and the owner's to add.
32. **If boot encryption is adopted later, where is the DEK made and held?**
    Options: (a) inside the go-xkms HSM, exported only wrapped; (b) by the
    signing tool on an offline host in a key ceremony; (c) not adopted.
    Recommendation: none until the HSM route is answered. Source:
    `docs/boot-container/encrypted-boot-survey.md` §9 item 6. Status:
    answered, (c): not adopted (company ruling 2306; it follows question
    27).
33. **If boot encryption is adopted later, where are DEK blobs made?**
    Options: (a) at factory provisioning over the download link; (b) in
    U-Boot; (c) on the device at each update. Recommendation: (a). Source:
    `docs/boot-container/encrypted-boot-survey.md` §9 item 7. Status:
    answered: no DEK blob is made (company ruling 2306; it follows question
    27).
34. **Does the Linux side need confidentiality (kernel, root filesystem,
    xkmsd configuration)?** Options: (a) yes, study disk encryption keyed
    from the enclave; (b) no. Recommendation: (a) if any confidentiality is
    wanted. Source: `docs/boot-container/encrypted-boot-survey.md` §9
    item 8. Status: open, the owner's: in the company's owner queue. The kernel and
    the root file system carry no secret (question 28); open is whether the
    partitions that hold state are encrypted under a key the enclave keeps.
35. **Is a measured boot-time cost a gate before any encrypted release?**
    Options: (a) yes; (b) no. Recommendation: (a). Source:
    `docs/boot-container/encrypted-boot-survey.md` §9 item 9. Status:
    answered, (a): yes, a measured boot time gates any release with an
    encrypted boot image; none is planned (company ruling 2306; question 27,
    and a gate is never dropped).
36. **How many of the four SRKs are generated and held before the SRK hash is
    fused?** Options: (a) all four, each in its own custody, at least one
    offline; (b) all four in one HSM partition; (c) fewer, with placeholders.
    Recommendation: (a). Source: `docs/boot-container/key-rotation-survey.md`
    §9 item 1. Status: answered, (a): all four of each SRK table, the
    post-quantum table included, each in its own go-xkms custody and at
    least one offline (company ruling 2306; keys are go-xkms's, and a hybrid
    pair is the default, company rulings 2281 and 2213). Fusing the hash
    stays the owner's act.
37. **Do containers carry subordinate signing keys (SGK)?** Options: (a) an
    SGK under each SRK, SRKs used only to certify SGKs; (b) SRKs sign
    directly. Recommendation: (a). Source:
    `docs/boot-container/key-rotation-survey.md` §9 item 2. Status:
    answered, (a): an SGK under each SRK signs the images; an SRK signs
    certificates only (company ruling 2306; it follows question 36, and an
    offline SRK cannot sign every release).
38. **What triggers an SRK revocation?** Options: (a) only a confirmed or
    suspected compromise; (b) also scheduled retirement. Recommendation: (a);
    retirement is served by switching SRK index. Source:
    `docs/boot-container/key-rotation-survey.md` §9 item 3. Status:
    answered, (a): only a confirmed or suspected compromise; a planned
    retirement changes the SGK or the SRK index (company ruling 2306; a
    revocation is permanent, and company ruling 1881 allows no fuse before
    the version 1 candidate).
39. **Which software may send the enclave commit, and with which bits?**
    Options: (a) a dedicated owner-approved release step committing only the
    bits it names; (b) the normal boot path on every boot; (c) never in the
    field, only in service with `nxpele commit`. Recommendation: (a). Source:
    `docs/boot-container/key-rotation-survey.md` §9 item 4. Status:
    answered, (a): a manual step with the owner's approval for each commit,
    at the provisioning station, that names each bit; no boot path and no
    script sends it (company ruling 2306; it follows question 2).
40. **Which tool carries the revoke mask and SRK index?** Options: (a) CST
    with mkimage; (b) SPSDK's AHAB configuration. Recommendation: none; decide
    with the signing tool (question 62). Source:
    `docs/boot-container/key-rotation-survey.md` §9 item 5. Status:
    answered, (b): SPSDK's AHAB configuration, as question 62
    ([plan 376](plans/376.md), "Lower layers reused").
41. **Is the Security Reference Manual obtained before any SRK hash is
    fused?** Options: (a) yes, fusing waits for it; (b) no. Recommendation:
    (a). Source: `docs/boot-container/key-rotation-survey.md` §9 item 6.
    Status: answered, (a): fusing waits for the manual (company ruling 2306;
    a fuse cannot be undone, so it fails closed). Obtaining it is question
    9.
42. **Where does the M7 image run?** Options: (a) TCM, NXP's default; (b)
    DDR, larger but shared with other masters; (c) FlexSPI NOR XIP.
    Recommendation: (a), if trusted-firmware's M7 core fits. Source:
    `docs/boot-container/m7-load-path-survey.md` §10 item 1. Status:
    answered, (a): TCM, where `scripts/ahab/m7-container.yaml` places it and
    trusted-firmware links its boot-container image (company ruling 2306;
    the recommendation of [plan 376](plans/376.md)).
43. **Which agent loads the M7 image?** Options: (a) boot ROM and enclave in
    the first container, started by the System Manager; (b) U-Boot
    `bootaux`; (c) Linux remoteproc. Recommendation: (a), the only path where
    the M7 runs before any A55 code. Source:
    `docs/boot-container/m7-load-path-survey.md` §10 item 2. Status:
    answered, (a): the image is in O1, the set the boot ROM loads and the
    enclave verifies ([SPEC.md](SPEC.md), row `boot-container`;
    [plan 376](plans/376.md), slice 2), and the System Manager starts it.
44. **May the M7 be reloaded with a new image at run time?** Options: (a) no,
    only by replacing the boot image and rebooting; (b) yes, through U-Boot
    with a signed container; (c) yes, through Linux remoteproc.
    Recommendation: (a), with Linux given notify-only rights over the M7's
    logical machine. Source: `docs/boot-container/m7-load-path-survey.md`
    §10 item 3. Status: answered, (a): only by a new boot image and a
    reboot; outside development the M7 is closed to the A55 and remoteproc
    is not used ([plan 379](plans/379.md)).
45. **Which signing tool for the M7 container?** Options: (a) SPSDK; (b) CST
    4.0.1; (c) CST 3.1.0 as the SPEC names it. Recommendation: (a), with the
    HSM custody model (AN14471 Rev. 1.0) checked against SPSDK. Source:
    `docs/boot-container/m7-load-path-survey.md` §10 item 4. Status:
    answered, (a): SPSDK, as question 62 ([plan 376](plans/376.md), "Lower
    layers reused").
46. **How is the M7 container protected against rollback?** Options: (a) a
    fuse version on the first container; (b) a SW version plus a check that
    runs before the M7 executes; (c) the default version, leaving the M7
    unprotected. Recommendation: none until an enforcing mechanism is
    confirmed. Source: `docs/boot-container/m7-load-path-survey.md` §10
    item 5. Status: answered, (a): the image is in O1, so O1's fuse version
    is its security epoch and O1's SW version its release number (company
    ruling 2306; it follows questions 3 and 5). What enforces the floor on
    the device is question 1.
47. **Who owns the System Manager configuration of the M7's logical
    machine?** Options: (a) this repository's `system-manager-config` row,
    from the board's configuration file, with trusted-firmware declaring its
    needs; (b) trusted-firmware. Recommendation: (a). Source:
    `docs/boot-container/m7-load-path-survey.md` §10 item 6. Status:
    answered, (a): this repository's `system-manager-config` row
    ([SPEC.md](SPEC.md)); trusted-firmware states what its firmware needs.
48. **Which image format does trusted-firmware deliver for the M7?** Options:
    (a) raw binary only; (b) raw binary and an ELF with a resource table.
    Recommendation: (a), unless remoteproc is chosen (question 44). Source:
    `docs/boot-container/m7-load-path-survey.md` §10 item 7. Status:
    answered, (a): a raw binary; the boot-container image carries no
    remoteproc resource table ([plan 379](plans/379.md)).
49. **Which host verifier do the host tests run?** Options: (a) SPSDK
    `nxpimage ahab verify`, pinned; (b) a parser written here; (c) both.
    Recommendation: (a) to start. Source:
    `docs/boot-container/secure-boot-test-plan.md` §9 item 1. Status:
    answered, (a): the pinned `nxpimage ahab verify` at stage 2.1
    ([plan 376](plans/376.md), slice 3), with `msg-sig-check.py` beside it
    for a hybrid container ([plan 763](plans/763.md), slice 6).
50. **How are the keys for tampered test images made?** Options: (a) fresh
    per run and discarded; (b) a fixed test PKI kept outside the repository;
    (c) the HSM's test partition. Recommendation: (a). Source:
    `docs/boot-container/secure-boot-test-plan.md` §9 item 2. Status:
    answered, (a): made in a temporary directory outside the clone for each
    run, and removed ([plan 376](plans/376.md), "Risks").
51. **Where are the expected SRK hash, revoked SRKs and floor recorded for the
    policy checks?** Options: (a) a reviewed, versioned file kept apart from
    the image build; (b) the image's build configuration; (c) not until
    provisioning decides them. Recommendation: (a), with a missing file
    failing the check. Source: `docs/boot-container/secure-boot-test-plan.md`
    §9 item 3. Status: answered, (a): a reviewed, versioned file under
    `docs/boot-container/`, apart from the image build; a missing file fails
    the check (company ruling 2306; the recommendation of
    [plan 376](plans/376.md), whose slice 7 takes the file in `BI_POLICY`).
52. **Are manual OEM-open board tests run before the event codes are
    confirmed?** Options: (a) yes, recording raw event words; (b) wait for the
    Security Reference Manual. Recommendation: (b) for asserting results, (a)
    as observation only. Source: `docs/boot-container/secure-boot-test-plan.md`
    §9 item 4. Status: answered, (a) as observation only: raw event words
    are recorded, and nothing counts as a result before the manual is held
    (company ruling 2306; the rule [plan 204](plans/204.md) accepts for test
    images, owner question 4).
53. **Request the Security Reference Manual and reference manual under
    NDA?** Options: (a) yes; (b) no. Recommendation: (a). IMX95RM is
    held. Source: `docs/boot-container/secure-boot-test-plan.md` §9 item 5.
    Status: open, the owner's: owner-queue item 470. The reference manual is
    held.
54. **Do the tests target AHAB container v2 only, or v1 too?** Options: (a)
    v2 only; (b) both. Recommendation: (a) if the board carries B0 or later.
    Source: `docs/boot-container/secure-boot-test-plan.md` §9 item 6.
    Status: answered, (a): version 2 only, as the board is a B0 (company
    ruling 2306; it follows question 8).
55. **Classic SRK key type?** Options: (a) ECC P-384 with SHA-384; (b) ECC
    P-521; (c) RSA-4096 (PSS). Recommendation: (a). Source:
    `docs/boot-container/signing-pki-survey.md` §8 item 1. Status: answered,
    (a): ECDSA P-384 ([SPEC.md](SPEC.md), row `pq-ahab`), with the hash the
    key set gives (row `enclave-key-parameters`).
56. **PQC SRK table?** Options: (a) a second PQC table and double signing
    from the start; (b) classic now, PQC once revision and algorithm are
    confirmed; (c) classic only. Recommendation: (b). Source:
    `docs/boot-container/signing-pki-survey.md` §8 item 2. Status: answered,
    (b): the containers carry the classical table until the post-quantum SRK
    hash is programmed, no earlier than the version 1 candidate, and both
    tables from then on ([SPEC.md](SPEC.md), row `pq-ahab`).
57. **SGKs and where the SRKs live?** Options: (a) CA-flagged SRKs kept
    offline, four SGKs online in go-xkms; (b) all SRKs in go-xkms, no SGKs;
    (c) SRKs and SGKs both in go-xkms. Recommendation: (a). Source:
    `docs/boot-container/signing-pki-survey.md` §8 item 3. Status: answered,
    (a): the SRKs certify and stay offline, the SGKs sign online, all in
    go-xkms custody (company ruling 2306; it follows questions 36 and 37,
    and keys are go-xkms's, company ruling 2281).
58. **Signing tool for the PKI?** Options: (a) SPSDK with a signature
    provider into go-xkms; (b) CST's HSM back end over PKCS#11; (c) both.
    Recommendation: none. Source: `docs/boot-container/signing-pki-survey.md`
    §8 item 4. Status: answered, (a): SPSDK with a signature provider
    pointed at go-xkms ([SPEC.md](SPEC.md), row `pq-ahab`).
59. **Who owns AHAB signing support in go-xkms?** Options: (a) a go-xkms
    issue for an AHAB signing profile; (b) go-xkms's PKCS#11 module
    unchanged. Recommendation: (b) for a classic table, (a) only with a PQC
    table. Source: `docs/boot-container/signing-pki-survey.md` §8 item 5.
    Status: answered, (b): go-xkms gains no AHAB profile; its PKCS#11 module
    signs with both keys, and the container format stays here (company
    ruling 2306; go-xkms holds keys and no consumer's format, company ruling
    2281).
60. **How is a test-PKI image kept out of production?** Options: (a) naming,
    a committed deny-list of test SRK hashes and a build check; (b) naming
    only. Recommendation: (a). Source:
    `docs/boot-container/signing-pki-survey.md` §8 item 6. Status: answered,
    (a): the names, the deny-list and the build check (company ruling 2306;
    it fails closed). The keys of question 50 are new in each run, so the
    recorded production hash of question 61 is what refuses them.
61. **Where is the production SRK hash recorded for the build check?**
    Options: (a) committed here (it is public); (b) supplied by go-xkms at
    build time. Recommendation: (a). Source:
    `docs/boot-container/signing-pki-survey.md` §8 item 7. Status: answered,
    (a): committed here, in the policy file of question 51 (company ruling
    2306; the hash is public, and the record stays apart from the build).
62. **Which tool signs the boot container?** Options: (a) CST 3.1.0; (b)
    SPSDK `nxpimage`, pinned; (c) SPSDK signs and CST cross-checks a sample.
    Recommendation: (b). Source: `docs/boot-container/signing-tool-options.md`
    §Questions for the owner, item 1. Status: answered, (b): SPSDK, pinned;
    it is the only signer ([plan 376](plans/376.md), "Lower layers reused").
63. **Which SRK algorithm?** Options: (a) ECDSA P-384; (b) hybrid or PQC
    (ML-DSA); (c) RSA-PSS. Recommendation: (a), revisiting (b) once the HSM
    path supports ML-DSA. Source: `docs/boot-container/signing-tool-options.md`
    §Questions for the owner, item 2. Status: answered, (b): the hybrid set,
    ECDSA P-384 and ML-DSA, once the post-quantum SRK hash is programmed;
    ECDSA P-384 alone until then ([SPEC.md](SPEC.md), row `pq-ahab`).
64. **How does the signer reach go-xkms?** Options: (a) a go-xkms PKCS#11
    module; (b) a custom SPSDK signature-provider plugin; (c) SPSDK's HTTP
    proxy provider against a go-xkms service; (d) CST's HSM back end.
    Recommendation: (a) if go-xkms offers PKCS#11, else (b). Source:
    `docs/boot-container/signing-tool-options.md` §Questions for the owner,
    item 3. Status: answered, (a), for both
    signatures of a hybrid set ([plan 763](plans/763.md), slice 9).
65. **How is the signing tool version pinned and upgraded?** Options: (a)
    exact pins with hashes, upgraded by a reviewed change that re-signs and
    re-parses a reference image; (b) a compatible-release range.
    Recommendation: (a). Source: `docs/boot-container/signing-tool-options.md`
    §Questions for the owner, item 4. Status: answered, (a): exact pins with
    hashes, moved only by a reviewed change that signs and parses a
    reference image again (company ruling 2306; as
    `scripts/ahab/requirements.txt` is pinned and installed today).
66. **A0/A1 (container v1) or B0 (container v2) silicon?** No recommendation;
    the answer picks the container version and SRK hash fuse group. Source:
    `docs/boot-container/signing-tool-options.md` §Questions for the owner,
    item 5. Status: answered: B0, so container version 2 and the 512-bit SRK
    hash (question 8; [plan 381](plans/381.md)).
67. **What happens to the `CST_PATH` plumbing if SPSDK is chosen?** Options:
    (a) keep it as an optional path; (b) remove it later. Recommendation: (a)
    until questions 62 and 66 are answered. Source:
    `docs/boot-container/signing-tool-options.md` §Questions for the owner,
    item 6. Status: answered, (b): `CST_PATH` and `cst-check` are removed,
    as questions 62 and 66 are answered and no step runs the CST; the check
    that no CST is in the tree stays (company ruling 2306; only what is
    fully replaced is deleted).
68. **Obtain the Security Reference Manual and reference manual to settle the
    SRK hash digest, fuse map and version field?** Options: (a) request them
    under NDA; (b) rely on SPSDK's device database. Recommendation: (a).
    IMX95RM is held; the fuse words need the Security Reference
    Manual. Source: `docs/boot-container/signing-tool-options.md` §Questions
    for the owner, item 7. Status: open, the owner's: owner-queue item 470.
    The reference manual is held; no fuse word is taken from SPSDK's device
    database alone.
69. **Which method authenticates the kernel?** Options: (a) an AHAB OS
    container checked by the enclave; (b) a signed FIT with signed
    configurations, key in U-Boot's control DTB; (c) both; (d) UEFI secure
    boot. Recommendation: (b), anchored by AHAB through U-Boot, with the
    kernel command line taken only from authenticated data; the U-Boot
    mechanism that enforces that is unconfirmed. Source:
    `docs/boot-container/uboot-auth-survey.md` §8 item 1. Status: open, the
    owner's: in the company's owner queue.
70. **Is there a stored U-Boot environment on a closed device?** Options: (a)
    none (`ENV_IS_NOWHERE`); (b) stored, with a short writeable list; (c)
    stored and unrestricted. Recommendation: (a), unless the update design
    needs a variable, then (b). Source:
    `docs/boot-container/uboot-auth-survey.md` §8 item 2. Status: answered,
    (b): the environment stores the order of the two systems and the tries
    left for each, and nothing else can be written
    ([plan 204](plans/204.md), slice 27).
71. **Is there a U-Boot prompt on a closed device?** Options: (a) no command
    line (`CMDLINE` off); (b) command line kept with the countdown disabled;
    (c) a prompt behind a hashed stop string; (d) an open prompt.
    Recommendation: (a); (b) only as an interim build in which every failure
    path halts or resets. Whatever is chosen is checked on the closed build:
    no prompt on a key press, unreadable media, a missing or bad image, or a
    bad environment, and no tampered kernel command line accepted. Source:
    `docs/boot-container/uboot-auth-survey.md` §8 item 3. Status: answered,
    (a): no command line; (b) only as an interim build in which every
    failure halts or resets. The entry's checks on the closed build apply to
    both (company ruling 2306; the option with the least attack surface).
72. **Which boot paths stay in the closed U-Boot build?** Options: (a) one
    path only, with recovery, download, fuse, life-cycle, memory and `go`
    commands removed; (b) keep a USB recovery path in U-Boot; (c) the EVK's
    defaults. Recommendation: (a), recovery through the boot ROM's serial
    download (IMX95RM §13.3.4, §13.16.1). Source:
    `docs/boot-container/uboot-auth-survey.md` §8 item 4. Status: answered,
    (a): one path, to the two systems of [plan 204](plans/204.md), slice 27,
    with the listed commands removed; recovery is the boot ROM's serial
    download (company ruling 2306; it follows question 71).
73. **Which AHAB signing tool and version does the SPEC name?** Options: (a)
    CST 3.1.0, as today; (b) CST 4.0.1; (c) SPSDK. Recommendation: (c); the
    SPEC text is the owner's to change. Source:
    `docs/boot-container/uboot-auth-survey.md` §8 item 5. Status: answered,
    (c): SPSDK, at the release `scripts/ahab/requirements.txt` pins; the
    `boot-container` row is to name it alone (company ruling 2306; it
    follows question 62).
74. **Where is the boundary between the boot container and the platform
    image?** Options: (a) this row owns the method, U-Boot options and trusted
    key, the platform image owns the signed artefact and what Linux checks;
    (b) this row also builds and signs the kernel artefact; (c) the platform
    image also chooses the method. Recommendation: (a). Source:
    `docs/boot-container/uboot-auth-survey.md` §8 item 6. Status: answered,
    (a): this row owns the method, the U-Boot options and the trusted key;
    the platform image owns the signed artefact and what Linux checks
    (company ruling 2306; each subject has one owner). The method is
    question 69.
75. **Is post-quantum (hybrid) signing in scope for the next stage?**
    Options: (a) classic ECC only; (b) hybrid ECC and ML-DSA for AHAB
    containers; (c) decide later. Recommendation: (c). Source:
    `docs/boot-container/uboot-auth-survey.md` §8 item 7. Status: answered,
    (b): it is the `pq-ahab` row ([SPEC.md](SPEC.md);
    [plan 763](plans/763.md)).

## oem-key-provisioning

76. **Which silicon revision is on the board?** Options: (a) read it with a
    read-only command (`nxpele get-info` or the U-Boot banner); (b) ask NXP.
    Recommendation: (a) before any other step; the SRK hash width depends on
    it. Source: `docs/oem-key-provisioning/fuse-map-survey.md` §7 item 1.
    Status: answered, (a): read, revision 2.0 (`B0`), so the SRK hash is 512
    bits wide; the station reads each device again before any SRK hash write
    ([architecture](oem-key-provisioning/architecture.md#development-board-readings);
    [plan 381](plans/381.md#open-questions)).
77. **Which tool programs the fuses?** Options: (a) U-Boot `fuse prog` and
    the `ahab_*` commands; (b) SPSDK `nxpele` with its per-revision fuse map.
    Recommendation: (b), decided with the signing tool (question 62). Source:
    `docs/oem-key-provisioning/fuse-map-survey.md` §7 item 2. Status:
    answered, (b): the station's tool is the pinned SPSDK
    ([architecture](oem-key-provisioning/architecture.md#station-tooling);
    [plan 381](plans/381.md)). Each fuse write still needs the owner's
    explicit approval.
78. **On B0, is the PQC SRK hash programmed?** Options: (a) yes, with a PQC
    SRK table; (b) no, left blank. Recommendation: none until the Security
    Reference Manual is read. Source:
    `docs/oem-key-provisioning/fuse-map-survey.md` §7 item 3. Status: open,
    the owner's: in the company's owner queue. Row `pq-ahab` has the hash programmed at
    the version 1 release candidate and on no board before; the write itself
    needs the owner's approval ([plan 763](plans/763.md#open-questions), Q4),
    and what a blank hash means waits for the manual of owner-queue item 470.
79. **Are the SRK hash and other lock fields set?** Options: (a) set after
    verification; (b) rely on the close. Recommendation: defer until the
    Security Reference Manual is read. Source:
    `docs/oem-key-provisioning/fuse-map-survey.md` §7 item 4. Status: open,
    the owner's: owner-queue item 470, the manual that says which lock is
    needed. Until then no lock field is written.
80. **What is the debug policy?** Options: (a) debug left open on development
    boards; (b) disabled per domain; (c) disabled globally. Recommendation:
    (a) on development boards; (b) or (c) for production once authenticated
    debug (AN14579 Rev. 1.0) is studied. Source:
    `docs/oem-key-provisioning/fuse-map-survey.md` §7 item 5. Status: open,
    the owner's: in the company's owner queue, for production boards. Development
    boards keep debug open, since no fuse is written on them (company ruling
    1881).
81. **Boot from pins or from fuses?** Options: (a) keep the boot pins; (b)
    burn the boot configuration fuses (IMX95RM §13.3.3, §13.14).
    Recommendation: (a) on development boards; burning is a fuse write that
    needs owner approval. Source:
    `docs/oem-key-provisioning/fuse-map-survey.md` §7 item 6. Status: open,
    the owner's: in the company's owner queue, for production boards. Development
    boards keep the boot pins, since no fuse is written on them (company
    ruling 1881).
82. **Is OEM locked ever used?** Options: (a) stay OEM open; (b) OEM closed;
    (c) OEM locked. The SPEC row closes the life cycle only at the
    provisioning station, never on a development board; whether OEM locked
    is ever used is open. Recommendation: not (c) until a source explains
    what it adds and removes. Source:
    `docs/oem-key-provisioning/fuse-map-survey.md` §7 item 7. Status: open,
    the owner's: owner-queue item 470, the manual that says what OEM locked
    adds and removes. Until the owner decides, no device goes past OEM
    closed.
83. **What is the anti-rollback commit policy?** Options: (a) no commit
    during development; (b) commit OEM versions at each release; (c) also
    commit the NXP firmware version. Recommendation: (a) now, and a written
    version policy before the first release. Source:
    `docs/oem-key-provisioning/fuse-map-survey.md` §7 item 8. Status:
    answered, (a) until the version 1 release candidate, then (b) at a
    security release only, as question 119 has it; the NXP firmware version
    is committed only with a pinned and tested firmware package. Each commit
    needs the owner's explicit approval and follows a good boot of the new
    image (company ruling 2306; rulings 1881 and 2311, the same rule as
    trusted-firmware's).
84. **Which transport does the provisioning station use?** The SPEC row puts
    provisioning at the provisioning station; the original options were (a)
    the bench over the U-Boot console and (b) a factory station. Open: the
    station's transport (question 89). Source:
    `docs/oem-key-provisioning/fuse-map-survey.md` §7 item 9. Status: open,
    waits for the board: it follows question 89, whose run decides between
    U-Boot fastboot and the serial console.
85. **Is a spare board used for the first close?** Options: (a) yes; (b) no.
    Recommendation: (a), since a failed close may leave a board that cannot
    be recovered. The SPEC row allows no close on a development board, so
    this concerns the first station close. Source:
    `docs/oem-key-provisioning/fuse-map-survey.md` §7 item 10. Status:
    answered, (b): no spare board is bought (company ruling 1238). The first
    board set up at the station is the first one closed, after a passing
    pre-close gate and with the owner's approval of that close ([plan
    380](plans/380.md#owner-questions), Q4; [plan
    381](plans/381.md#open-questions), question 5; company ruling 1873).
86. **Which provisioning path for the OEM keys?** Options: (a) the enclave's
    own key exchange and key import, driven by a station under go-xkms
    custody; (b) EdgeLock 2GO; (c) both, 2GO for device credentials and (a)
    for OEM keys. No recommendation given. Source:
    `docs/oem-key-provisioning/key-ceremony-survey.md` §8 item 1.
    Status: answered, (a): key exchange, then the import of the wrapped key,
    at the station (row `oem-key-provisioning`), with the OEM keys in go-xkms
    custody ([import
    prerequisites](oem-key-provisioning/key-import-tlv.md#production-prerequisites)).
87. **Where do the ECDH, key derivation and wrap run?** Options: (a) inside
    go-xkms custody, only the wrapped blob returned; (b) in SPSDK on an
    offline station, keys in memory only; (c) in SPSDK with the keys in
    files. No recommendation given. Source:
    `docs/oem-key-provisioning/key-ceremony-survey.md` §8 item 2.
    Status: answered, (a): a production prerequisite; without it there is no
    production import ([import
    prerequisites](oem-key-provisioning/key-import-tlv.md#production-prerequisites)).
    (b) and (c) serve disposable test keys only.
88. **Are the derived import keys salted with the device SRK hash?** Options:
    (a) zero salt; (b) SRK hash salt. No recommendation given. Source:
    `docs/oem-key-provisioning/key-ceremony-survey.md` §8 item 3.
    Status: answered, (b): the SRK hash salts the derivation, so import keys
    that leak are of no use under another SRK set. An enclave that does not
    accept it stops the import; a production import never falls back to a
    zero salt (company ruling 2306; the most secure option, failing closed).
89. **How does the station reach the enclave?** Options: (a) `nxpele` over
    U-Boot fastboot; (b) `nxpele` over the U-Boot serial console; (c) an
    on-device application given the signed message and blob. No
    recommendation given. Source:
    `docs/oem-key-provisioning/key-ceremony-survey.md` §8 item 4.
    Status: open, waits for the board: the read-only `nxpele get-info` over
    U-Boot fastboot, with U-Boot loaded into RAM and the board in OEM open.
    If it answers, (a); if it does not, (b). Not (c), which would put the
    provisioning step in the device's own software.
90. **When in the station session is the life cycle closed?** Options: (a)
    straight after the pre-close checklist; (b) later, as a separate step;
    (c) never on development boards. The SPEC row already rules out a close
    on development boards; the timing at the station is open. Source:
    `docs/oem-key-provisioning/key-ceremony-survey.md` §8 item 5.
    Status: answered, (a): in the same station session, right after the
    pre-close gate passes, with the owner's approval of each close; never on
    a development board ([plan 381](plans/381.md#open-questions), question 5;
    company rulings 1234, 1873 and 1881).
91. **Who is present at a key ceremony?** Options: (a) one operator; (b) two
    people under dual control plus a witness who signs the log; (c) a
    scheduled ceremony with published agendas and named roles. No
    recommendation given. Source:
    `docs/oem-key-provisioning/key-ceremony-survey.md` §8 item 6.
    Status: open, the owner's: in the company's owner queue.
92. **What does a ceremony record, and where is it kept?** Options: (a) the
    per-device record, kept by the station; (b) (a) plus a ceremony log
    signed by those present, kept with go-xkms's audit log; (c) no formal
    record. No recommendation given. Source:
    `docs/oem-key-provisioning/key-ceremony-survey.md` §8 item 7.
    Status: answered, (b): the station's signed record for each device, and
    for each ceremony a log signed by those present, kept with go-xkms's
    audit log (company ruling 2306; the evidence PCI DSS, HIPAA and FedRAMP
    assessments ask for).
93. **Which life-cycle attribute do imported keys carry?** Options: (a)
    closed only; (b) open and closed; (c) closed and locked. No
    recommendation given. Source:
    `docs/oem-key-provisioning/key-ceremony-survey.md` §8 item 8.
    Status: answered, (a): a production key works in OEM closed only, and
    development keys are separate keys that allow OEM open. The pre-close
    gate checks that each key is present with its attributes, which needs no
    operation (company ruling 2306; the recommendation of question 200).
94. **Where does provisioning run, given power control?** The SPEC row puts it
    at the provisioning station; open is how the station controls the supply
    during the SRK hash writes and the close. Source:
    `docs/oem-key-provisioning/provisioning-failure-survey.md` §7 item 1.
    Status: answered: the station feeds the board from a supply it controls,
    holds it on through the SRK hash writes and the close, and power-cycles
    it for each read-back
    ([architecture](oem-key-provisioning/architecture.md#fuse-writes-and-the-srk-hash)).
95. **Is the close in the same station session or a later one?** Options: (a)
    the same session, after the pre-close gate passes after the last reset;
    (b) a later session, after burn-in. Recommendation: (a), with the owner's
    approval of each close. Source:
    `docs/oem-key-provisioning/provisioning-failure-survey.md` §7 item 2.
    Status: answered, (a): the same session, as the last step, after a gate
    on the same boot ([plan 381](plans/381.md#open-questions), question 5;
    company ruling 1873).
96. **Is a key imported before or after the close?** Options: (a) before, in
    OEM open; (b) after, in OEM closed; (c) the KEK before, operational keys
    after. Recommendation: none until the import application note and the
    Security Reference Manual are read. Source:
    `docs/oem-key-provisioning/provisioning-failure-survey.md` §7 item 3.
    Status: answered, (a): before, in OEM open, with every warning a failure;
    looked at again when the Security Reference Manual is held ([plan
    381](plans/381.md#open-questions), question 6; company ruling 1873).
97. **What happens to a part found in an unexpected state?** Options: (a)
    scrap and record; (b) keep as a marked engineering sample, never closed;
    (c) retry. Recommendation: (b). Source:
    `docs/oem-key-provisioning/provisioning-failure-survey.md` §7 item 4.
    Status: answered, (b): marked as an engineering sample, recorded and
    never closed; no ECC-protected fuse word is written a second time
    (company ruling 2306; it fails closed, as the station's fuse rules do).
98. **Obtain the non-public manuals for the fuse lock rules and an
    interrupted close?** Options: (a) yes, into the private reference store;
    (b) no. Recommendation: (a). IMX95RM is held (§5.1.1, §5.3); the
    security fuse words need the Security Reference Manual. Source:
    `docs/oem-key-provisioning/provisioning-failure-survey.md` §7 item 5.
    Status: open, the owner's: owner-queue item 470, for the Security
    Reference Manual. IMX95RM is held.
99. **How many monotonic-counter bits may provisioning spend per device?**
    Options: (a) one strict operation per key group, retries limited by the
    station, failing closed on any counter warning; (b) no limit.
    Recommendation: (a). Source:
    `docs/oem-key-provisioning/provisioning-failure-survey.md` §7 item 6.
    Status: answered, (a): one strict operation for each key group, no blind
    retry, and a counter warning stops the provisioning of that device
    (company ruling 2306; the key import rules of
    [architecture](oem-key-provisioning/architecture.md#key-import)).
100. **Is uuu taken through SPSDK's `libuuu` or as a standalone binary?**
     SPSDK at the existing pin is the provisioning host's tool. Options: (a)
     SPSDK only, uuu through `libuuu` and `nxpuuu`; (b) SPSDK plus the
     standalone uuu; (c) standalone uuu plus a separate `nxpele`.
     Recommendation: (a). Source:
     `docs/oem-key-provisioning/provisioning-host-survey.md` §8 item 1.
     Status: answered, (a): the pinned SPSDK with its `libuuu` and `nxpuuu`
     is the station's one tool set (company ruling 2306; built so in the lock
     file, and [plan 376](plans/376.md) loads with the same `nxpuuu`).
101. **If a standalone uuu is needed, how is it taken?** Options: (a) the
     release binary pinned by SHA-256; (b) built from the pinned source
     archive in the devcontainer. Recommendation: (b). Source:
     `docs/oem-key-provisioning/provisioning-host-survey.md` §8 item 2.
     Status: answered: none is needed (question 100). If one ever is, (b),
     from a source archive pinned by SHA-256 (company ruling 2306; every
     input is pinned and built from source where it can be).
102. **Is blhost in scope?** Options: (a) drop it from the i.MX 95 flow; (b)
     keep it listed. Recommendation: (a) (IMX95RM §13.3.4, §13.16.1). Source:
     `docs/oem-key-provisioning/provisioning-host-survey.md` §8 item 3.
     Status: answered, (a): the boot ROM speaks USB serial download, which
     `nxpuuu` serves (company ruling 2306; IMX95RM §13.3.4, §13.16.1).
103. **Where is the OEM key wrapped for the enclave?** Options: (a) a new
     go-xkms row producing the import blob inside go-xkms custody, after
     checking the enclave's key-agreement public key; (b) a generic go-xkms
     export reshaped on the host. Recommendation: (a). Source:
     `docs/oem-key-provisioning/provisioning-host-survey.md` §8 item 4.
     Status: answered, (a): go-xkms makes the blob inside its custody, after
     it has itself checked the enclave's key-agreement public key; no key
     material reaches the host (company ruling 2306; rulings 2281 and 2325,
     keys are go-xkms's).
104. **What identity does the provisioning host present to go-xkms?**
     Options: (a) a device-onboarding permission; (b) a dedicated
     provisioning-station service account. No recommendation. Source:
     `docs/oem-key-provisioning/provisioning-host-survey.md` §8 item 5.
     Status: answered, (b): a service principal of its own for each station,
     which the installer creates and which may ask for the wrap and nothing
     else; its credential is short-lived (company ruling 2306; ruling 2221).
     The device-onboarding permission stays for admitting a device to a
     tenant.
105. **How strict is the tool pin check?** Options: (a) hashes only; (b)
     hashes plus package provenance checked against the publisher.
     Recommendation: (b). Source:
     `docs/oem-key-provisioning/provisioning-host-survey.md` §8 item 6.
     Status: answered, (b): hashes always, and the publisher's provenance
     checked at each change of the pin (company ruling 2306; the most secure
     option).
106. **Is SPSDK 3.13.0 a floor as well as the pin?** Options: (a) 3.13.0;
     (b) an earlier release the owner has validated. Recommendation: (a).
     Source: `docs/oem-key-provisioning/provisioning-host-survey.md` §8
     item 7. Status: answered, neither: the release that the lock file pins
     is the floor and the pin in one, and no other release is accepted. It
     moves by a reviewed change that re-hashes the lock file and runs the
     signing tests again (company ruling 2306; rulings 2142 and 2294).
107. **Which device identifier keys the provisioning record?** Options: (a)
     the enclave-reported SoC UID; (b) the Linux SoC serial; (c) a board
     serial with the UID secondary. Recommendation: (a), with the board
     serial alongside. Source:
     `docs/oem-key-provisioning/provisioning-records-survey.md` §8 item 1.
     Status: answered, (a): the enclave's UID is the key, with the board
     serial as a required field beside it (company ruling 2306; the [record
     format](oem-key-provisioning/record-format.md) is written so).
108. **Does the record carry device-signed evidence?** Options: (a) station
     signature only; (b) plus an enclave attestation over life cycle,
     firmware version and public keys. Recommendation: (b), once the
     attestation fields are confirmed. Source:
     `docs/oem-key-provisioning/provisioning-records-survey.md` §8 item 2.
     Status: answered, (b): enclave evidence over a nonce that the verifier
     chose, checked by go-xkms's Verifier. A field the enclave does not sign
     is shown as the station's statement. The evidence is no condition of the
     close, and the station's signature stays required (company ruling 2306;
     ruling 2281; [record
     format](oem-key-provisioning/record-format.md#device-evidence-in-a-record)).
109. **Are wrapped key blobs retained anywhere?** Options: (a) never, the
     record holds a hash; (b) in go-xkms custody for recovery; (c) in the
     record. Recommendation: (a) or (b), never (c). Source:
     `docs/oem-key-provisioning/provisioning-records-survey.md` §8 item 3.
     Status: answered, (a): a blob is deleted once its import window ends,
     and the record keeps its hash
     ([architecture](oem-key-provisioning/architecture.md#wrapped-blob-custody)).
110. **Are the SRK fuse lock state and the before and after life cycle
     mandatory record fields?** Options: (a) yes; (b) optional.
     Recommendation: (a). Source:
     `docs/oem-key-provisioning/provisioning-records-survey.md` §8 item 4.
     Status: answered, (a): a record without them is refused (company ruling
     2306; the [record format](oem-key-provisioning/record-format.md#fields)
     and its checker are built so).
111. **How is the record protected after it leaves the station?** Options:
     (a) station signature only; (b) plus an RFC 3161 time-stamp; (c) plus
     an append-only transparency log. Recommendation: (c) if
     go-trusted-platform already runs a log, else (b). Source:
     `docs/oem-key-provisioning/provisioning-records-survey.md` §8 item 5.
     Status: answered, (c): the signed record is appended to go-qrdb's
     verifiable log, which go-trusted-platform re-exports (its row
     `sdk-verifiable-log`). The station's signature is the minimum at all
     times, and no outside time-stamp service is used (company ruling 2306;
     the most secure option, on a part the stack has).
112. **Which envelope format for the record?** Options: (a) COSE_Sign1 over
     CBOR; (b) JWS over JSON; (c) whatever go-trusted-platform's registry
     uses. Recommendation: (c). Source:
     `docs/oem-key-provisioning/provisioning-records-survey.md` §8 item 6.
     Status: answered, (c): a DSSE envelope, the stack's own for signed
     documents, over the JSON record. The algorithm is a parameter and the
     default is the hybrid pair (company ruling 2306; ruling 2213 and
     go-xkms's crypto-agility contract).
113. **Who owns record retention and access?** Options: (a)
     go-trusted-platform's registry, this repository proposing the station
     schema only; (b) a separate manufacturing archive. Recommendation: (a);
     the retention period is the owner's. Source:
     `docs/oem-key-provisioning/provisioning-records-survey.md` §8 item 7.
     Status: answered, (a): the registry is go-trusted-platform's
     ([SPEC.md](SPEC.md), Boundaries), and the retention period is a setting
     of that registry (company ruling 2306).
114. **Is EdgeLock 2GO in scope for the i.MX 95?** Options: (a) yes,
     investigate with NXP; (b) no, the OEM's own station only. No
     recommendation. Source:
     `docs/oem-key-provisioning/provisioning-records-survey.md` §8 item 8.
     Status: answered, (b): the station provisions with keys in go-xkms
     custody, and no outside service holds or makes a key (company ruling
     2306; ruling 2281).
115. **Which tool drives the one-time provisioning steps?** Options: (a)
     SPSDK `nxpele` on a host through U-Boot; (b) an on-device program on
     the secure enclave library; (c) an OP-TEE trusted application. No
     recommendation given. Source:
     `docs/oem-key-provisioning/public-flow-survey.md` §Questions for the
     owner, item 1. Status: answered, (a): the pinned SPSDK on the station's
     host
     ([architecture](oem-key-provisioning/architecture.md#station-tooling);
     [plan 381](plans/381.md)). The transport is question 89.
116. **Which key-exchange path?** Options: (a) the OEM's own signed key
     exchange request, the OEM side held in go-xkms custody; (b) EdgeLock
     2GO. No recommendation given. Source:
     `docs/oem-key-provisioning/public-flow-survey.md` §Questions for the
     owner, item 2. Status: answered, (a): as question 86 (row
     `oem-key-provisioning`).
117. **Is there field re-provisioning as well as the station?** Options: (a)
     factory station only; (b) in the field from go-trusted-platform's
     control plane; (c) one-time steps at the factory, re-provisioning in
     the field. No recommendation given. Source:
     `docs/oem-key-provisioning/public-flow-survey.md` §Questions for the
     owner, item 3. Status: answered, (a): provisioning runs at the station
     only (row `oem-key-provisioning`; company ruling 1234).
118. **When is the life cycle closed, and is OEM locked ever used?** Options:
     (a) close at the factory once a signed image boots in OEM open with no
     enclave events; (b) close at enrolment; (c) also move to OEM locked.
     No recommendation given. Source:
     `docs/oem-key-provisioning/public-flow-survey.md` §Questions for the
     owner, item 4. Status: answered, (a): at the station, in the session of
     the import, after the pre-close gate ([plan
     381](plans/381.md#open-questions), question 5; company rulings 1234 and
     1873). Whether OEM locked is ever used is question 82.
119. **When is the OEM firmware version committed to fuses?** Options: (a)
     at every release; (b) only at security-relevant releases; (c) never.
     No recommendation given. Source:
     `docs/oem-key-provisioning/public-flow-survey.md` §Questions for the
     owner, item 5. Status: answered, (b): only at a release marked as
     closing a security hole, after the new image has booted and been marked
     good, and with the owner's explicit approval of each commit; none before
     the version 1 release candidate (company ruling 2306; rulings 1881 and
     2311, the same rule as trusted-firmware's).
120. **Is an enclave key store on the Linux file system acceptable?**
     Options: (a) yes, on a protected partition; (b) no persistent OEM keys
     in the enclave key store, re-imported each boot from go-xkms (depends on
     an unconfirmed wrapped-key import service). No recommendation given.
     Source: `docs/oem-key-provisioning/public-flow-survey.md` §Questions for
     the owner, item 6. Status: answered, (a): a directory of its own on the
     `xkms-state` file system, readable only by the account the library's
     storage daemon runs as ([plan 380](plans/380.md#owner-questions), Q7 and
     Q11).
121. **Which silicon revision is the board in the kit, A0 or B0?**
     Recommendation: record it in [references/](references/README.md) before
     any provisioning design. Source:
     `docs/oem-key-provisioning/public-flow-survey.md` §Questions for the
     owner, item 7. Status: answered: revision 2.0 (`B0`), as question 76
     ([architecture](oem-key-provisioning/architecture.md#development-board-readings)).
122. **Can the import and key exchange application notes be cited
     publicly, and are the missing manuals added to the references?**
     Recommendation: confirm and add them. IMX95RM and RM00284
     Rev. 4.5 are listed; the Security Reference Manual is missing. Source:
     `docs/oem-key-provisioning/public-flow-survey.md` §Questions for the
     owner, item 8. Status: open, the owner's: owner-queue item 470, for the
     Security Reference Manual. The notes are cited by document, revision and
     section and never copied ([references/](references/README.md)).

## platform-image

123. **Production boot medium?** Options: (a) the eMMC boot partition
     `boot0`, the SPEC default; (b) microSD; (c) FlexSPI NOR. No
     recommendation given. Source: `docs/platform-image/boot-media-survey.md`
     §6 item 1. Status: answered, (a): the eMMC, with the boot container set
     in `boot0` and a second copy in `boot1`; each first write of the two
     needs the owner's explicit approval (row `platform-image`;
     [plan 204](plans/204.md), slice 29).
124. **Which tool builds `flash.bin`?** Options: (a) `imx-mkimage` through
     `meta-imx`; (b) mainline U-Boot's own build. No recommendation given.
     Source: `docs/platform-image/boot-media-survey.md` §6 item 2.
     Status: answered, neither for a release: the pinned SPSDK builds the
     signed set from the reviewed configuration, and the container that (a)
     assembles is the reference it is compared with and the unsigned one of a
     test image ([plan 376](plans/376.md), "Options not taken").
125. **Which `flash.bin` target?** Options: (a) `flash_all` (System Manager,
     M7 in TCM, A55); (b) `flash_all_ddr` (M7 in DDR); (c) `flash_a55`,
     the M7 started later. No recommendation given; see question 42.
     Source: `docs/platform-image/boot-media-survey.md` §6 item 3.
     Status: answered, (a) for the contents: System Manager, M7 in TCM and
     A55 in one set, as `scripts/ahab/boot-image.yaml` has it, while the M7
     image fits the TCM (company ruling 2306; it follows question 42 and row
     `boot-container`, which has the M7 image verified before it runs).
126. **Is there a redundant boot copy?** Options: (a) one `flash.bin` in
     `boot0`; (b) a second copy in `boot1`, switched during updates; (c) one
     copy, with USB serial download for recovery. No recommendation given;
     see question 10. Source: `docs/platform-image/boot-media-survey.md` §6
     item 4. Status: answered, (b): `boot0` and `boot1` each hold one full
     set, never both written in one update; no field update of them until a
     test board has shown the fallback ([plan 204](plans/204.md), slice 29).
127. **Is the anti-rollback version set in the TF-A and U-Boot container?**
     Options: (a) from the release version; (b) left unset for now. No
     recommendation given. Source: `docs/platform-image/boot-media-survey.md`
     §6 item 5. Status: answered, (a) in part: every container states both
     fields. `sw_version` is the release counter; `fuse_version` stays 0
     until the fuse word that holds the floor is known (company ruling 2306;
     it follows questions 1 and 3; company ruling 1881 allows no fuse before
     the version 1 candidate).
128. **Which factory flashing tool?** Options: (a) `uuu` pinned to a tag;
     (b) `dd` of the disk image to removable media and the eMMC written from
     a running system; (c) U-Boot fastboot driven by a project script. No
     recommendation given. Source: `docs/platform-image/boot-media-survey.md`
     §6 item 6. Status: answered, (a), taken as the `nxpuuu` of the SPSDK
     that is pinned by hash, so that the station has one tool; a write of the
     eMMC stays a step the owner approves (company ruling 2306; it follows
     the loader of [plan 376](plans/376.md#owner-questions) and question
     100).
129. **What U-Boot environment does the image keep?** Options: (a) NXP's
     writable environment in MMC; (b) moved elsewhere; (c) no writable
     environment in production. No recommendation given; see question 70.
     Source: `docs/platform-image/boot-media-survey.md` §6 item 7.
     Status: answered, (a) with one limit: the stored environment holds the
     order of the two systems and their tries, and `ENV_WRITEABLE_LIST` keeps
     every other variable at its built-in value ([plan 204](plans/204.md),
     slice 27).
130. **How are the board manual and reference manual made available?**
     Options: (a) the private vendor reference store; (b) a reachable copy;
     (c) accept the gaps. UM12527 Rev. 1.0 and IMX95RM are
     held. No recommendation given. Source:
     `docs/platform-image/boot-media-survey.md` §6 item 8. Status: answered,
     (a): both manuals are in the private vendor reference store and are
     cited by section only (company ruling 1624;
     [references/](references/README.md)).
131. **Which build system builds the platform image?** Options: (a) Yocto
     with NXP `meta-imx`; (b) Yocto with `meta-freescale` and an own machine;
     (c) Buildroot; (d) a Debian root filesystem with a separate kernel and
     boot chain. No recommendation given. Source:
     `docs/platform-image/build-system-options.md` §11 item 1. Status:
     answered, (a): Yocto with NXP's `meta-imx` (row `sbom`, which takes the
     image's SBOM from the Yocto build; the baseline accepted in
     [plan 377](plans/377.md#owner-questions)).
132. **Which BSP release is the baseline, and how is it pinned?** Options:
     (a) NXP's release manifest with every layer pinned to its commits; (b)
     the `meta-imx` release tag with own pins for the other layers; (c)
     follow the newest NXP release each quarter. No recommendation given.
     Source: `docs/platform-image/build-system-options.md` §11 item 2.
     Status: answered, (a): the release `lf-6.18.37-2.1.0`, every layer at
     its commit in `platform-image/manifest.lock`; a newer release is a
     reviewed change of the lock ([plan 377](plans/377.md#owner-questions)).
133. **Which distribution configuration?** Options: (a) an NXP `fsl-imx-*`
     distribution as is; (b) an own headless, hardened configuration derived
     from one; (c) `poky`. No recommendation given. Source:
     `docs/platform-image/build-system-options.md` §11 item 3. Status:
     answered, (b), based on `poky.conf` and not on an `fsl-imx-*`
     distribution: NXP's sets an option that the pinned release rejects
     (company ruling 2306; it follows question 131 and
     [build.md](platform-image/build.md#build-system-choices)).
134. **Where is the AHAB container signed?** Options: (a) inside the build;
     (b) a separate signing step after the build, using HSM-held keys. No
     recommendation given. Source:
     `docs/platform-image/build-system-options.md` §11 item 4. Status:
     answered, (b): signing and the placement of the signed set are steps
     after the build, with keys in the HSM ([plan 376](plans/376.md), slices
     7 and 8; row `boot-container`).
135. **What is the A55's measured-boot and attestation root?** Options: (a) a
     discrete TPM; (b) a firmware TPM under OP-TEE; (c) evidence rooted in the
     enclave or the SE051, with go-trusted-platform extended to accept it. No
     recommendation given. Source:
     `docs/platform-image/build-system-options.md` §11 item 5. Status:
     answered, (b): the firmware TPM under OP-TEE, whose endorsement key is
     certified only after an enclave attestation (rows `ftpm` and
     `device-lifecycle`).
136. **What reproducibility bar must the image meet?** Options: (a)
     bit-for-bit from pinned inputs, checked in CI; (b) pinned inputs only.
     No recommendation given; see question 150. Source:
     `docs/platform-image/build-system-options.md` §11 item 6. Status:
     answered, (a): a second machine builds each release from the same
     commit, and a difference stops it; the check runs at the release, not on
     a pull request ([plan 885](plans/885.md#open-questions), Q6 and slice
     12).
137. **Where do image builds run, and what may CI publish?** Options: (a)
     self-hosted runners with a persistent cache, images and caches private;
     (b) hosted runners with no persistent cache. No recommendation given.
     Source: `docs/platform-image/build-system-options.md` §11 item 7.
     Status: answered, (a): a self-hosted runner used for releases only.
     Images and caches stay private; a release publishes the SBOMs, the
     release statement and `SHA256SUMS`
     ([plan 885](plans/885.md#open-questions), Q5 and Q6).
138. **How is xkmsd built into the image?** Options: (a) from source in a
     recipe pinned to a go-xkms release tag; (b) a prebuilt, signed release
     binary. No recommendation given. Source:
     `docs/platform-image/build-system-options.md` §11 item 8. Status:
     answered, (a): the recipe names the release tag and its commit, and
     `make hdp-boundary-check` holds both to `public-surface/surfaces.lock`
     ([plan 759](plans/759.md), Q9; [plan 204](plans/204.md), slice 16).
139. **Kernel and U-Boot from NXP's forks or mainline?** Options: (a) NXP's
     `linux-imx` and `uboot-imx` at the BSP tag; (b) mainline releases that
     carry the board. No recommendation given. Source:
     `docs/platform-image/build-system-options.md` §11 item 9. Status:
     answered, (a): both at the commits of the pinned BSP release
     ([plan 377](plans/377.md#owner-questions), the baseline that every pin
     is for).
140. **Which kernel hardening baseline?** Options: (a) NXP's defconfig as is;
     (b) plus upstream hardening fragments; (c) (b) plus the rest of the KSPP
     low-cost options in a project fragment. Recommendation: (c), confirmed
     with a real cross build. Source: `docs/platform-image/hardening-survey.md`
     §10 item 1. Status: answered, (c): the fragments of
     `platform-image/recipes-kernel/linux/`. An option that depends on the
     toolchain joins them once a cross build shows it resolves; an option
     that breaks a driver on the board is removed alone and by name (company
     ruling 2306; the strictest option; [plan 204](plans/204.md) board steps
     B1 to B3 show the drivers).
141. **Kernel modules?** Options: (a) unsigned; (b) forced signatures and only
     the drivers the board uses; (c) no modules. Recommendation: (b). Source:
     `docs/platform-image/hardening-survey.md` §10 item 2. Status: answered,
     (b): an unsigned module is refused (company ruling 2306; the constraint
     in
     [architecture.md](platform-image/architecture.md#kernel-and-userspace-hardening);
     row `platform-image` has IMA measure the modules, so the image keeps
     them).
142. **Which module signing key?** Options: (a) a per-build key discarded
     after signing (which defeats reproducibility); (b) a long-lived project
     key held offline, its certificate a pinned build input, signing as a
     separate step. Recommendation: (b), if the separate signing step proves
     possible. Source: `docs/platform-image/hardening-survey.md` §10 item 3.
     Status: answered, (b), with the key in go-xkms and in no file: the
     modules are signed by digest after the build, the certificate is a
     pinned build input, and the reproducibility check compares the unsigned
     modules. The algorithm is a parameter, by default the strongest the
     pinned kernel verifies, shown as classical (company ruling 2306; it
     follows company ruling 2337).
143. **Kernel lockdown mode?** Options: (a) none; (b) integrity; (c)
     confidentiality, early. Recommendation: (c) for production, with a
     separate debug image. Source: `docs/platform-image/hardening-survey.md`
     §10 item 4. Status: answered, (c) in the production image, set in the
     kernel configuration so that no argument lowers it; the debug image is
     the separate one (company ruling 2306; the strictest option; the
     constraint in
     [architecture.md](platform-image/architecture.md#kernel-and-userspace-hardening)).
144. **`/dev/mem`, `/dev/port`, kexec, SysRq and oops behaviour?** Options:
     (a) NXP's defaults; (b) all disabled or restricted, panic on oops.
     Recommendation: (b). Source: `docs/platform-image/hardening-survey.md`
     §10 item 5. Status: answered, (b): no `/dev/mem`, `/dev/port`, kexec or
     crash dump, SysRq limited to sync, remount read-only and reboot, and a
     reset on an oops, as `hardening.cfg` has it (company ruling 2306; the
     strictest option).
145. **Are the machine-dependent hardening points re-checked against the
     board's machine file?** Recommendation: re-read the machine file before
     the first hardened build and keep those points unverified until then.
     Source: `docs/platform-image/hardening-survey.md` §10 item 6.
     Status: answered, yes: the machine file is read again before the first
     release and at each change of the BSP pin, and a point not yet read
     there stays marked unverified (company ruling 2306; the entry's
     recommendation, and no page states a fact that was not read).
146. **Which userspace image?** Options: (a) an NXP minimal distro image; (b)
     a project image from `core-image-minimal` with a separate debug image.
     Recommendation: (b). Source: `docs/platform-image/hardening-survey.md`
     §10 item 7. Status: answered, (b): `trusted-imx95-image` is the only one
     released, and `trusted-imx95-image-debug` is separate and holds
     development keys only ([plan 885](plans/885.md#open-questions), Q5;
     [plan 204](plans/204.md#owner-questions), question 8).
147. **How is xkmsd confined?** Options: (a) systemd sandboxing only; (b)
     plus Landlock and Yama; (c) plus SELinux or AppArmor. Recommendation:
     (b) now, (c) decided once xkmsd's device and network needs are stated.
     Source: `docs/platform-image/hardening-survey.md` §10 item 8.
     Status: answered, (b): the systemd sandbox of `xkmsd.service` with
     Landlock and Yama. (c) is decided when xkmsd's device and network needs
     on the enclave backend are known ([plan 204](plans/204.md), slice 16)
     (company ruling 2306; the entry's recommendation).
148. **SELinux or AppArmor, if question 147 takes (c)?** No recommendation.
     Source: `docs/platform-image/hardening-survey.md` §10 item 9.
     Status: answered, neither while question 147 stands at (b); the choice
     is made with (c) if that is taken (company ruling 2306; it follows
     question 147).
149. **Which build system, from the reproducibility side?** Options: (a)
     Yocto on NXP's release manifest; (b) Buildroot with own board support;
     (c) something else, studied first. No recommendation given; see
     question 131. Source: `docs/platform-image/reproducible-build-survey.md`
     §Questions for the owner, item 1. Status: answered, (a): it follows
     question 131 (row `sbom`; [plan 377](plans/377.md#owner-questions)).
150. **How much reproducibility is promised?** Options: (a) bit-for-bit for
     the whole release including the unsigned boot container; (b) root
     filesystem and kernel only, the boot container pinned by digest; (c)
     none for now. No recommendation given. Source:
     `docs/platform-image/reproducible-build-survey.md` §Questions for the
     owner, item 2. Status: answered, (a): the two builds of a release are
     compared as a whole, the unsigned boot container included; a signature
     is checked on its own, and a vendor binary that cannot be rebuilt is
     pinned by digest ([plan 885](plans/885.md#open-questions), Q6 and slice
     12;
     [architecture.md](platform-image/architecture.md#build-inputs-and-outputs)).
151. **How are NXP's inputs pinned?** Options: (a) NXP's manifest as is; (b)
     an own copy with every project pinned by commit. No recommendation
     given. Source: `docs/platform-image/reproducible-build-survey.md`
     §Questions for the owner, item 3. Status: answered, (b):
     `platform-image/manifest.lock` pins NXP's manifest and every project by
     commit, and the fetch refuses any other (company ruling 2306; the pin
     rule of
     [architecture.md](platform-image/architecture.md#build-inputs-and-outputs)).
152. **May a patch fix the System Manager's build date and time?** Options:
     (a) yes, derived from `SOURCE_DATE_EPOCH` and offered upstream; (b) no,
     the binary is a pinned input kept by digest. No recommendation given.
     Source: `docs/platform-image/reproducible-build-survey.md` §Questions for
     the owner, item 4. Status: answered, (a): the patches of the System
     Manager and OEI recipes print `SOURCE_DATE_EPOCH`. An offer to NXP is a
     step of its own that needs the owner's word (company ruling 2306; it
     follows question 150).
153. **Which SBOM format is published?** Options: (a) Yocto's default SPDX 3
     with NXP's BSP SBOM beside it; (b) SPDX 2.3 only; (c) CycloneDX. No
     recommendation given. Source:
     `docs/platform-image/reproducible-build-survey.md` §Questions for the
     owner, item 5. Status: answered, (c): CycloneDX JSON, derived from
     Yocto's SPDX 3 record (row `sbom`; [plan 885](plans/885.md), slice 4).
154. **What does the SBOM record?** Options: (a) kernel config, compiled
     sources, supplier and CI fields; (b) kernel config and supplier only. No
     recommendation given. Source:
     `docs/platform-image/reproducible-build-survey.md` §Questions for the
     owner, item 6. Status: answered, (a) without the CI fields: the SPDX
     record holds the kernel configuration, the compiled sources and the
     supplier; the release statement holds the build's provenance (company
     ruling 2306; the portfolio's release statement carries the provenance,
     and nothing is described twice).
155. **Is the SBOM attested with the image?** Options: (a) yes, signed and
     tied to the attested image digest; (b) a release artefact only. No
     recommendation given. Source:
     `docs/platform-image/reproducible-build-survey.md` §Questions for the
     owner, item 7. Status: answered, (a): each SBOM names the digest of its
     image, and the signed release statement names the digests of both.
     Matching the digest a board attests to a release is not part of the SBOM
     ([plan 885](plans/885.md), slices 7 and 11).
156. **Is vulnerability checking a release gate?** Options: (a) yes, fail on
     untriaged findings; (b) report only. No recommendation given. Source:
     `docs/platform-image/reproducible-build-survey.md` §Questions for the
     owner, item 8. Status: answered, (a): a release stops on a finding
     without a recorded assessment, which names the finding, the reason and
     an end date. The check reads its advisory data at the release and in the
     scheduled scan, never on a pull request (company ruling 2306; it follows
     the portfolio's scan of every image before it is published).
157. **Which update framework?** Options: (a) RAUC; (b) SWUpdate; (c)
     Mender; (d) OSTree. Recommendation: (a), with install-time downgrade
     refusal written as a hook. Source: `docs/platform-image/update-survey.md`
     §9 item 1. Status: answered, (a): RAUC, with the hook
     ([plan 204](plans/204.md), slice 25).
158. **Root filesystem layout on the eMMC?** Options: (a) A/B root partitions
     plus a shared data partition; (b) OSTree deployments; (c) one copy plus
     a rescue system. Recommendation: (a). Source:
     `docs/platform-image/update-survey.md` §9 item 2. Status: answered, (a)
     ([plan 204](plans/204.md), slice 24).
159. **Is the boot container updated in the field?** Options: (a) never; (b)
     through the eMMC boot partitions; (c) inside the OS update.
     Recommendation: (a) for now, (b) as the design target (IMX95RM
     §13.12.2, §13.13.10). Source: `docs/platform-image/update-survey.md` §9
     item 3. Status: answered, (b): in two copies, `boot0` and `boot1`; no
     field update of it until a test board has shown the fallback
     ([plan 204](plans/204.md), slice 29).
160. **When is the AHAB version committed to fuses?** Options: (a) only as an
     attended service step; (b) automatically after the new image is marked
     good; (c) at install time. Recommendation: never (c); no recommendation
     between (a) and (b). Source: `docs/platform-image/update-survey.md` §9
     item 4. Status: answered, (a): after the new image is marked good, by
     hand at the provisioning station, each time on the owner's explicit
     approval, and never before the version 1 candidate (company ruling 1881;
     [oem-key-provisioning/architecture.md](oem-key-provisioning/architecture.md);
     it follows question 2).
161. **Which key signs updates, and where is it held?** Options: (a) a
     dedicated update key in the go-xkms HSM through PKCS#11; (b) the SRK
     hierarchy; (c) a file key on the build host. Recommendation: (a). Source:
     `docs/platform-image/update-survey.md` §9 item 5. Status: answered, (a)
     ([plan 204](plans/204.md), slice 25).
162. **Are update bundles encrypted?** Options: (a) signed only; (b) signed
     and encrypted with a device key. Recommendation: (a) at first. Source:
     `docs/platform-image/update-survey.md` §9 item 6. Status: answered, (a)
     ([plan 204](plans/204.md), slice 25).
163. **Which software downgrade floor sits under the hardware floor?**
     Options: (a) an install-time hook with the floor on the data partition;
     (b) the AHAB floor only; (c) both; (d) a boot-time check against a floor
     in rollback-resistant state, plus the AHAB floor, with (a) as an extra.
     Recommendation: (d), open until the mechanism is named. Source:
     `docs/platform-image/update-survey.md` §9 item 7. Status: answered, (d):
     the floor lies in RPMB, in OP-TEE's own `ta/avb`, and U-Boot refuses a
     lower version; (a) as an extra ([plan 204](plans/204.md), slices 25 and
     28).
164. **Which signing tool for AHAB 2.0?** Options: (a) SPSDK only; (b) CST
     4.0.1 only; (c) both, one as cross-check. Recommendation: (a); see
     question 62. Source: `docs/platform-image/verified-boot-survey.md` §5
     item 1. Status: answered, (a): SPSDK at the pinned release
     ([plan 376](plans/376.md), "Options not taken").
165. **Which boot image layout?** Options: (a) mkimage's System Manager,
     M7 and A55 set in one authenticated image; (b) `flash_singleboot`; (c)
     containers built with SPSDK configuration. No recommendation. Source:
     `docs/platform-image/verified-boot-survey.md` §5 item 2. Status:
     answered, (c), with the contents of (a): the vendor's container, one
     with OEI, System Manager, M7 and SPL, and one with BL31, OP-TEE and
     U-Boot ([plan 376](plans/376.md), "Options not taken").
166. **TF-A and U-Boot sources?** Options: (a) NXP's forks at a pinned tag;
     (b) upstream; (c) NXP first, upstream once the board is complete there.
     Recommendation: (c). Source: `docs/platform-image/verified-boot-survey.md`
     §5 item 3. Status: answered, (a): TF-A is NXP's `imx-atf` and U-Boot
     NXP's fork, each at the commit of the pinned BSP release; a move
     upstream is a change of the row (row `secure-world`, company ruling
     1234; [plan 377](plans/377.md#owner-questions)).
167. **How is the kernel verified?** Options: (a) an AHAB OS container; (b)
     a signed FIT, key in U-Boot's authenticated device tree; (c) both.
     Recommendation: (b); see question 69. Source:
     `docs/platform-image/verified-boot-survey.md` §5 item 4. Status: open,
     the owner's: in the company's owner queue (it follows question 69).
168. **How is root filesystem integrity checked?** Options: (a) dm-verity on
     a read-only partition, root hash in the signed FIT; (b) the root
     filesystem inside the FIT; (c) dm-verity with a kernel root-hash
     signature; (d) none at boot, IMA at run time. Recommendation: (a).
     Source: `docs/platform-image/verified-boot-survey.md` §5 item 5.
     Status: answered, (a): dm-verity over the read-only root. The root hash
     is taken only from the signed object that verifies the kernel, which
     question 69 chooses (company ruling 2306; company ruling 2325 has the
     platform's images checked block by block under a signed root hash).
169. **How is U-Boot locked down in the product image?** Options: (a) a
     product configuration with AHAB boot, FIT signature checks, a fixed
     environment and no download, fuse or write commands, beside the
     development one; (b) NXP's configuration, protected by AHAB only.
     Recommendation: (a); see questions 70 to 72. Source:
     `docs/platform-image/verified-boot-survey.md` §5 item 6. Status:
     answered, (a). The product configuration keeps one boot path and no
     command line, and its environment holds only the two values of question
     129 (company ruling 2306; it follows questions 70 to 72 and
     [plan 204](plans/204.md), slice 27).
170. **SRK algorithm?** Options: (a) ECDSA P-384 only; (b) hybrid ECDSA and
     ML-DSA with both hash regions fused; (c) RSA. No recommendation. Source:
     `docs/platform-image/verified-boot-survey.md` §5 item 7. Status:
     answered, (b): a hybrid set of ECDSA P-384 and ML-DSA. Images carry the
     classical set, and the manifest says so, until the second hash is
     programmed, not before the version 1 candidate (row `pq-ahab`).
171. **Subordinate signing keys?** Options: (a) every container signed by an
     HSM-held SRK; (b) SRK offline, an SGK for routine signing. No
     recommendation. Source: `docs/platform-image/verified-boot-survey.md` §5
     item 8. Status: answered, (b): an SRK only certifies its SGK and is kept
     offline in hardware, and the SGK signs each release, all in go-xkms
     custody (company ruling 2306; it follows questions 37 and 57).
172. **Anti-rollback policy?** Options: (a) raise the fuse version every
     release; (b) only on security fixes, `sw_version` otherwise; (c) leave
     it at 0 until the fuse map is known. Recommendation: (c) now, then (b),
     plus a kernel and root filesystem rollback rule. Source:
     `docs/platform-image/verified-boot-survey.md` §5 item 9. Status:
     answered, (c) now, then (b): `sw_version` counts the releases, and
     `fuse_version` rises only for a security fix, on the owner's approval.
     The kernel and the root have the floor of question 163 (company ruling
     2306; it follows questions 1 and 3 and company ruling 1881).
173. **Who decides the enclave detector flags in the container?** Options:
     (a) the `hsm-self-defence` row; (b) NXP's defaults in the platform
     image. Recommendation: (a). Source:
     `docs/platform-image/verified-boot-survey.md` §5 item 10. Status:
     answered, (a): the container states each flag, and a flag that the row
     has not set fails the build's check rather than taking NXP's default
     (company ruling 2306; the constraint in
     [architecture.md](platform-image/architecture.md#boot-chain)).

## secure-key-handling

174. **Which classical signing algorithm for enclave-held device keys?**
     Options: (a) ECDSA P-256; (b) ECDSA P-384; (c) Ed25519. Recommendation:
     (b), falling back to (a) if the firmware rejects P-384. Source:
     `docs/secure-key-handling/algorithm-support-survey.md` §8 item 1.
     Status: answered, (a) and (b): no curve is fixed. The request names
     P-384 or P-256, and P-384 comes first where the board's firmware accepts
     it ([SPEC.md](SPEC.md), row `enclave-key-parameters`).
175. **Post-quantum signing?** Options: (a) classical only for now; (b) a
     hybrid ECDSA and ML-DSA pair once silicon and firmware support are
     confirmed; (c) ML-DSA only. Recommendation: (b). Source:
     `docs/secure-key-handling/algorithm-support-survey.md` §8 item 2.
     Status: answered, (b): a hybrid pair is the default, with the ML-DSA key
     in the enclave where its firmware offers ML-DSA
     ([plan 764](plans/764.md#open-questions), Q7).
176. **Is the SoC revision B0 or later?** Options: (a) the owner reads it
     from the board documentation or boot log; (b) it is read later from a
     boot log of a board the owner has booted. Recommendation: (a). Source:
     `docs/secure-key-handling/algorithm-support-survey.md` §8 item 3.
     Status: answered, (b): it is B0. The running Linux of the development
     board reports revision 2.0
     ([oem-key-provisioning](oem-key-provisioning/architecture.md#development-board-readings)).
     Every other board is read on its own.
177. **Which enclave firmware and library pair is pinned?** Options: (a)
     firmware 2.0.7 with the matching current library; (b) firmware 2.0.6
     with the older library, which lacks ML-DSA. Recommendation: (a). Source:
     `docs/secure-key-handling/algorithm-support-survey.md` §8 item 4.
     Status: answered, (a): the pinned pair
     ([plan 764](plans/764.md#open-questions), Q4).
178. **ML-KEM on the device?** Options: (a) ML-KEM in go-xkms on the A55,
     its private key sealed by an enclave key (which breaks the SPEC row's
     rule that keys never leave the enclave in the clear); (b) no key
     encapsulation on the device until enclave support is confirmed; (c)
     ML-KEM-512. Recommendation: (b); (a) needs an owner change to the SPEC
     row. Source: `docs/secure-key-handling/algorithm-support-survey.md` §8
     item 5. Status: answered, (b): the enclave's key store offers no key
     encapsulation until its firmware does, and a request for one is refused.
     When the firmware offers it, the key is used in a hybrid with a
     classical one (company ruling 2306; [SPEC.md](SPEC.md), row
     `secure-key-handling`, and company ruling 2213).
179. **Which integrity primitive replaces HMAC?** Options: (a) AES-256-GCM;
     (b) AES-CMAC; (c) HMAC computed outside the enclave. Recommendation: (a),
     to be confirmed on the board. Source:
     `docs/secure-key-handling/algorithm-support-survey.md` §8 item 6.
     Status: answered, (a): AES-256-GCM is the default and the algorithm
     stays a parameter. If the board's firmware refuses it, (b) with a
     256-bit key; never (c) (company ruling 2306; go-xkms row `imx-edgelock`
     seals with AES-GCM under an enclave key).
180. **Is the OEM key import a different enclave service from the
     unsupported HSM key import?** Options: (a) the owner confirms from
     RM00284 Rev. 4.5 that it is; (b) the provisioning row is revised to
     generate keys in the enclave only. No recommendation. Source:
     `docs/secure-key-handling/algorithm-support-survey.md` §8 item 7.
     Status: open, waits for the board: a volatile key exchange and import on
     throwaway keys, step B3 of [plan 381](plans/381.md#open-questions), once
     its question 2 allows the run. If the enclave takes the import, (a) and
     the row stands. If it does not, keys are generated in the enclave only,
     and the change of the row goes to the owner.
181. **Is a certification claim made for the device's keys?** Options: (a)
     none; (b) a certified module for the keys that need one; (c) ask NXP
     about plans. Recommendation: (a) now. Source:
     `docs/secure-key-handling/algorithm-support-survey.md` §8 item 8.
     Status: answered, (a): no claim is made until a certificate names this
     enclave. Paying for a certification is the owner's decision (company
     ruling 2306; no certificate that names the part is on record).
182. **Which audit design does the board use?** Options: the designs A,
     A+C, A+B(+C), D and E of the source. Recommendation: A now, B later, C
     only with an atomic commit of the head; not E alone. Source:
     `docs/secure-key-handling/audit-trail-survey.md` §9 item 1.
     Status: open, the owner's: in the company's owner queue. The base is there: xkmsd
     writes each key use to go-qrdb's hash-chained trail (go-xkms row
     `kms-key-use-audit`). The signed head of design A is a new feature.
183. **Where does the audit logger run?** Options: (a) A55 Linux, in the
     daemon holding the HSM session; (b) the M7; (c) an OP-TEE trusted
     application. Recommendation: the component that holds the HSM session.
     Source: `docs/secure-key-handling/audit-trail-survey.md` §9 item 2.
     Status: answered, (a): xkmsd, which holds the HSM session, writes the
     record (go-xkms row `kms-key-use-audit`).
184. **How does the audit trail leave the board?** Options: (a) the verifier
     pulls with a nonce; (b) the board pushes after each signing; (c) both.
     Recommendation: (c). Source:
     `docs/secure-key-handling/audit-trail-survey.md` §9 item 3.
     Status: open, the owner's: in the company's owner queue. It is one decision with
     question 182.
185. **What does a signing record hold about the request?** Options: (a) the
     signed digest; (b) a hash of it; (c) only the request identifier.
     Recommendation: (b) plus the identifier when given. Source:
     `docs/secure-key-handling/audit-trail-survey.md` §9 item 4.
     Status: answered, none of the three as written: go-xkms defines the
     record. It names the principal, the key, its version, the operation and
     the reason, and holds no message, digest or key material (go-xkms row
     `kms-key-use-audit`).
186. **What happens when the trail cannot be written?** Options: (a) refuse
     to sign; (b) sign and raise an alarm. Recommendation: (a). Source:
     `docs/secure-key-handling/audit-trail-survey.md` §9 item 5.
     Status: answered, (a): a key use whose record cannot be written fails
     (go-xkms row `kms-key-use-audit`).
187. **Is a separate enclave audit key acceptable?** Options: (a) a dedicated
     audit key; (b) reuse the identity or attestation key. Recommendation:
     (a). Source: `docs/secure-key-handling/audit-trail-survey.md` §9 item 6.
     Status: answered, (a): a key that signs the audit trail signs nothing
     else. Whether the trail is signed is question 182 (company ruling 2306;
     one usage and one algorithm for each key,
     [secure-key-handling](secure-key-handling/architecture.md#key-custody-and-use)).
188. **After a tamper response, does the board start a new trail under a new
     audit key, or stay out of service until re-enrolled?** No
     recommendation until the tamper behaviour is confirmed. Source:
     `docs/secure-key-handling/audit-trail-survey.md` §9 item 7.
     Status: answered, it stays out of service. Where the response erased the
     keys, the board is enrolled again with new keys and starts a new trail;
     where it only locked them, the signed unlock ends the lock and the same
     trail goes on (company ruling 2306; go-xkms row `hsm-self-defence`).
189. **Which side calls the enclave HSM API?** Options: (a) A55 Linux user
     space; (b) A55 OP-TEE; (c) the M7. No recommendation given; see
     question 197. Source: `docs/secure-key-handling/ele-hsm-api-survey.md`
     §8 item 1. The Cortex-A55 Linux side calls the HSM API; the Cortex-M7 does
     not ([SPEC.md](SPEC.md), `secure-key-handling` row). Status: answered.
190. **Which kernel carries the enclave driver?** Options: (a) NXP's
     `linux-imx` at the matching BSP branch; (b) mainline with NXP's patches;
     (c) wait for a mainline driver. No recommendation given. Source:
     `docs/secure-key-handling/ele-hsm-api-survey.md` §8 item 2.
     Status: answered, (a): NXP's kernel of the pinned BSP release
     ([plan 377](plans/377.md#owner-questions), the BSP baseline;
     `platform-image/manifest.lock`).
191. **Which enclave library version is pinned?** Options: (a) the current
     BSP tag with the same release's kernel; (b) track the latest BSP tag. No
     recommendation given. Source:
     `docs/secure-key-handling/ele-hsm-api-survey.md` §8 item 3.
     Status: answered, (a): the pinned pair, as in question 177
     ([plan 764](plans/764.md#open-questions), Q4;
     `secure-key-handling/ele-lib.lock`).
192. **Where does key-store blob storage live, and how is rollback handled?**
     Options: (a) the default directory on the root filesystem; (b) a
     dedicated partition, every update a strict operation, checked to have
     advanced the counter (RM00284 Rev. 4.5 §2.4.2); (c) what RM00284
     recommends. No recommendation given. Source:
     `docs/secure-key-handling/ele-hsm-api-survey.md` §8 item 4.
     Status: answered, a directory of its own on the persistent `xkms-state`
     file system, readable only by `xkmsd`
     ([plan 380](plans/380.md#owner-questions), Q7 and Q11). An update counts
     as rollback-protected only when the enclave acknowledges both flags
     ([SPEC.md](SPEC.md), row `secure-key-handling`).
193. **Which silicon revisions are targeted?** Options: (a) the board's
     confirmed revision only; (b) A1 and B1. No recommendation given.
     Source: `docs/secure-key-handling/ele-hsm-api-survey.md` §8 item 5.
     Status: answered, (a): B0, the revision question 176 gives. Another
     revision is supported once its own board run is recorded (company ruling
     2306; [SPEC.md](SPEC.md), row `pq-ahab`, names B0).
194. **May the Generic Crypto calls be used?** Options: (a) no; (b) yes. No
     recommendation given (RM00284 Rev. 4.5 §3.45). Source:
     `docs/secure-key-handling/ele-hsm-api-survey.md` §8 item 6.
     Status: answered, (a): they are not available on the i.MX 95
     ([SPEC.md](SPEC.md), row `secure-key-handling`).
195. **Does OP-TEE keep using the enclave for its HUK and RNG beside the
     Linux caller?** Options: (a) yes; (b) no; (c) defer to the secure-world
     row. No recommendation given. Source:
     `docs/secure-key-handling/ele-hsm-api-survey.md` §8 item 7.
     Status: answered, (a): the enclave derives OP-TEE's hardware unique key
     and gives the boot-time seed, and OP-TEE stops when the enclave does not
     answer. Its runtime generator is question 224 (company ruling 2306; the
     pinned build already does this, [ftpm](ftpm/README.md#nv-storage)).
196. **Obtain the documents that list the HSM API messages per revision and
     the messaging-unit assignment?** IMX95RM is held; the rest is
     missing. No recommendation given. Source:
     `docs/secure-key-handling/ele-hsm-api-survey.md` §8 item 8.
     Status: open, the owner's: owner-queue item 470.
197. **Which side calls the HSM API, from the key hierarchy view?** Options:
     (a) A55 Linux through the enclave library and NVM daemon; (b) the M7;
     (c) both, with separate key stores. Recommendation: (a). Source:
     `docs/secure-key-handling/key-hierarchy-survey.md` §7 item 1.
     The Cortex-A55 Linux side calls the HSM API; the Cortex-M7 does not, as in
     question 189. Status: answered.
198. **Which curve for the device identity key?** Options: (a) P-256; (b)
     P-384; (c) RSA-3072. Recommendation: follow go-trusted-platform's
     enrolment profile. Source:
     `docs/secure-key-handling/key-hierarchy-survey.md` §7 item 2.
     Status: answered, (b), and (a) where P-384 is not offered. The device's
     identity keys are the firmware TPM's, and the enrolment profile takes
     the first the device offers of P-384 and P-256 (company ruling 2306;
     go-xkms row `tpm-auto-configuration`).
199. **Is the identity key permanent?** Options: (a) persistent, replaceable
     at re-enrolment; (b) permanent for the device's life. Recommendation:
     (a). Source: `docs/secure-key-handling/key-hierarchy-survey.md` §7
     item 3. Status: answered, (a): no key carries the permanent attribute,
     and enrolling again replaces the identity key (company ruling 2306;
     [device-lifecycle](device-lifecycle/README.md#rules), B2 and B6).
200. **Which key life-cycle mask do production keys carry?** Options: (a)
     closed only; (b) open and closed; (c) closed-locked only.
     Recommendation: (a), with separate open-mask development keys. How
     the mask meets the pre-close check is question 303. Source:
     `docs/secure-key-handling/key-hierarchy-survey.md` §7 item 4.
     Status: answered, (a): production keys allow the closed state only, and
     development keys are separate keys with an open mask. Question 303 holds
     the pre-close check (company ruling 2306;
     [secure-key-handling](secure-key-handling/architecture.md#key-custody-and-use),
     separate masks).
201. **How are key groups and strict commits laid out?** Options: (a) one
     group per role with batched strict commits; (b) one group for
     everything; (c) one group per go-xkms tenant. Recommendation: (a),
     with (c) for client signing keys if go-xkms has tenants. Source:
     `docs/secure-key-handling/key-hierarchy-survey.md` §7 item 5.
     Status: answered, (a) with (c): one group for each role, and a tenant's
     client keys never share a group with another tenant's. go-xkms's backend
     assigns the groups and commits in batches (company ruling 2306; go-xkms
     row `imx-edgelock`).
202. **Where does the key store authentication nonce come from?** Options:
     (a) a constant in the signed image; (b) a value supplied at enrolment
     and kept by xkmsd; (c) none. No recommendation; go-xkms is asked.
     Source: `docs/secure-key-handling/key-hierarchy-survey.md` §7 item 6.
     Status: answered, (b), made on the device: a random value of its own for
     each board, drawn when the key store is created. xkmsd keeps it sealed
     under its barrier and never in the image (company ruling 2306; the rule
     of go-xkms row `backend-pin-strategy` for a backend's credential).
203. **What evidence does the board present at attestation?** Options: (a)
     the enclave's device attestation only; (b) an identity-key signature
     only; (c) both, the identity public key covered by the enclave
     attestation. Recommendation: (c). Source:
     `docs/secure-key-handling/key-hierarchy-survey.md` §7 item 7.
     Status: answered, both kinds: the enclave's attestation first, then the
     firmware TPM's quote and event log and the certificate of its
     endorsement key, all for one nonce ([SPEC.md](SPEC.md), row
     `manifest-board-layers`). The identity key is the firmware TPM's, tied
     to the chip by the factory's record
     ([device-lifecycle](device-lifecycle/README.md#rules), B1).
204. **Are the key store blobs backed up?** Options: (a) no, a lost store
     means re-enrolment; (b) an encrypted current-version snapshot for the
     same device, never a stale one; (c) a go-xkms backup of client keys by
     wrapped export. Recommendation: (b) conditionally, else (a). Source:
     `docs/secure-key-handling/key-hierarchy-survey.md` §7 item 8.
     Status: open, waits for the board: on the first board set up at the
     provisioning station, with the owner's approval of the run, the key
     store files are copied after the last committed update, removed and put
     back. If the store opens with its keys and refuses a copy one update
     older, (b): a snapshot retaken after each committed update, held as key
     material. If not, (a).
205. **Does the V2X HSM hold any key?** Options: (a) no, the enclave only;
     (b) yes, for high-rate signing. Recommendation: (a). Source:
     `docs/secure-key-handling/key-hierarchy-survey.md` §7 item 9.
     Status: answered, (a): the board's keys are held in the EdgeLock
     enclave's key store ([SPEC.md](SPEC.md), row `secure-key-handling`).
206. **Do HSM sessions run in FIPS mode?** Options: (a) always; (b) for
     production keys only; (c) no. Recommendation: (a) if the part reports
     FIPS-certified. Source:
     `docs/secure-key-handling/key-hierarchy-survey.md` §7 item 10.
     Status: open, waits for the board: the enclave's own report of its mode
     (RM00284 Rev. 4.5 §3.19). If it reports FIPS-approved operation, (a). If
     not, (c). Neither is a certification claim (question 181).
207. **Which key classes need a recovery path?** Options: (a) none; (b) only
     go-xkms's keys on the board, by wrapped re-import; (c) also the device
     identity keys. No recommendation given. Source:
     `docs/secure-key-handling/key-recovery-survey.md` §7 item 1.
     Status: answered, (a): none. No key outlives its device
     ([device-lifecycle](device-lifecycle/README.md#rules), E3).
208. **Does go-xkms hold an off-board master for the working keys it places
     on the board?** Options: (a) a master, imported wrapped; (b) generated
     on the board, lost on replacement; (c) generated on the board and
     replicated by go-xkms. No recommendation given. Source:
     `docs/secure-key-handling/key-recovery-survey.md` §7 item 2.
     Status: answered, (b): the key is generated in the enclave and is not
     exported, so it ends with its board (company ruling 2306; go-xkms row
     `imx-edgelock`, whose plan keeps export off, and question 207).
209. **Where does the enclave key store directory live relative to image
     updates?** Options: (a) on the root filesystem, replaced with it; (b) a
     separate persistent partition; (c) bind-mounted from one. No
     recommendation given. Source:
     `docs/secure-key-handling/key-recovery-survey.md` §7 item 3.
     Status: answered, (b): on the persistent `xkms-state` partition, which
     an image update never writes ([plan 380](plans/380.md#owner-questions),
     Q7;
     [platform image](platform-image/architecture.md#updates-and-rollback)).
210. **Is a same-board backup of the key store files made?** Options: (a)
     no; (b) a current-version snapshot retaken after every committed update.
     No recommendation given; see question 204. Source:
     `docs/secure-key-handling/key-recovery-survey.md` §7 item 4.
     Status: open, waits for the board: the run and the two outcomes of
     question 204.
211. **How are the open key store facts confirmed?** Options: (a) add the
     firmware API manual and Security Reference Manual to the private
     references; (b) ask NXP support; (c) design as if sealing were not
     chip-bound. No recommendation given. Source:
     `docs/secure-key-handling/key-recovery-survey.md` §7 item 5.
     Status: open, the owner's: owner-queue item 470. Until that manual is
     held, (c): every copy of the key store files is treated as key material.
212. **On board replacement, who retires the old identity?** Options: (a)
     go-trusted-platform's registry on an operator action; (b) automatically
     when the new board enrols. No recommendation given. Source:
     `docs/secure-key-handling/key-recovery-survey.md` §7 item 6.
     Status: answered, (a): an operator of the control plane revokes the old
     board's certificates and then its record
     ([decommission runbook](device-lifecycle/decommission-runbook.md#control-plane-steps),
     steps 4 and 5).
213. **Is EdgeLock 2GO import in scope for key provisioning?** Options: (a)
     no, OEM key exchange and wrapped import only; (b) yes, studied
     separately. No recommendation given. Source:
     `docs/secure-key-handling/key-recovery-survey.md` §7 item 7.
     Status: answered, (a): keys come through the row's own key exchange and
     wrapped import, under go-xkms custody, with no vendor service (company
     ruling 2306; [SPEC.md](SPEC.md), row `oem-key-provisioning`, and company
     rulings 2281 and 2325).
214. **How are the enclave counter fuse words split?** Options: (a) all to
     the enclave HSM; (b) some kept for V2X or SHE; (c) left unwritten (no
     key-store rollback protection). A one-time fuse step; no
     recommendation given. Source:
     `docs/secure-key-handling/monotonic-counter-survey.md` §7 item 1.
     Status: open, the owner's: in the company's owner queue. It is a fuse write, made
     once, at the provisioning station.
215. **When do key-store changes use strict operations?** Options: (a) every
     change; (b) once per session after a batch; (c) (b) plus an update cap
     at key-store creation. No recommendation given. Source:
     `docs/secure-key-handling/monotonic-counter-survey.md` §7 item 2.
     Status: answered, (c), as go-xkms's backend does it: every lasting
     change is committed strictly before it is reported, changes that arrive
     together share one commit, and past the reserve new keys are refused
     while deletions still work (company ruling 2306; go-xkms row
     `imx-edgelock`).
216. **How does firmware anti-rollback work?** Options: (a) fuse version
     committed every release; (b) fuse version for security fixes only, a
     software index every release; (c) a software index only. No
     recommendation given; see question 172. Source:
     `docs/secure-key-handling/monotonic-counter-survey.md` §7 item 3.
     Status: answered, (b), as question 172: the fuse version rises for
     security fixes only and the software version with every release. The
     fuse version stays 0 until the fuse word of the floor is confirmed, and
     each commit is made at the provisioning station with the owner's
     approval (company ruling 2306; it follows question 172).
217. **Where do audit records and other application counters live?**
     Options: (a) an RPMB-backed OP-TEE object; (b) tied to a strict
     key-store update; (c) off the board, ordered by the server. No
     recommendation given. Source:
     `docs/secure-key-handling/monotonic-counter-survey.md` §7 item 4.
     Status: answered, (c): audit records are in xkmsd's trail and are read
     from there. No application counter spends the enclave's counter, and
     RPMB holds only what question 228 names. Whether the trail's head is
     signed is question 182 (company ruling 2306; [SPEC.md](SPEC.md), row
     `ftpm`, and go-xkms row `audit-log`).
218. **Which OP-TEE does the board run?** Options: (a) NXP's
     `imx-optee-os`; (b) upstream. No recommendation given. Source:
     `docs/secure-key-handling/monotonic-counter-survey.md` §7 item 5.
     Status: answered, (a): the OP-TEE of the pinned BSP release
     ([SPEC.md](SPEC.md), row `secure-world`).
219. **What happens when a board is replaced?** Options: (a) a new device,
     the old one revoked; (b) carry state over. No recommendation given.
     Source: `docs/secure-key-handling/monotonic-counter-survey.md` §7
     item 6. Status: answered, (a): new keys and a new enrolment, and the
     old identity is revoked (company ruling 2306; it follows questions
     207 and 212).
220. **Request the non-public manuals to settle the counter fuse
     questions?** Options: (a) yes, under NDA; (b) no, design for the worst
     case. No recommendation given. Source:
     `docs/secure-key-handling/monotonic-counter-survey.md` §7 item 7.
     Status: open, the owner's: owner-queue item 470.
221. **Where do long-term board keys get their randomness?** Options: (a) the
     enclave's own key generation; (b) Linux `getrandom(2)` then import; (c)
     the SE051; (d) a mix. Recommendation: (a). Source:
     `docs/secure-key-handling/rng-survey.md` §10 item 1. Status: answered,
     (a): the board's keys are generated in the enclave ([SPEC.md](SPEC.md),
     row `secure-key-handling`).
222. **Is the Linux enclave driver built in or a module?** Options: (a)
     built in; (b) a module. Recommendation: (a). Source:
     `docs/secure-key-handling/rng-survey.md` §10 item 2. Status: answered,
     (a): `CONFIG_IMX_SEC_ENCLAVE=y`, which
     `platform-image/kernel-required.txt` requires ([plan 24](plans/24.md),
     slice 1).
223. **Does U-Boot pass an enclave-seeded KASLR seed to Linux?** Options: (a)
     enable U-Boot's enclave RNG; (b) leave the board default.
     Recommendation: (a), decided in the boot-container row. Source:
     `docs/secure-key-handling/rng-survey.md` §10 item 3. Status: answered,
     (a): U-Boot is built with the enclave's generator and gives Linux its
     KASLR seed (company ruling 2306; the more secure option, and U-Boot has
     ended before Linux uses the enclave).
224. **What is OP-TEE's runtime RNG?** Options: (a) the software PRNG, its
     seed source confirmed first; (b) the enclave RNG. Recommendation: (a)
     while Linux uses the enclave hwrng. Source:
     `docs/secure-key-handling/rng-survey.md` §10 item 4. Status: answered,
     (a): OP-TEE keeps its software generator while Linux uses the enclave's.
     The enclave seeds it once at boot, and OP-TEE stops when that fails
     (company ruling 2306; [secure-world](secure-world/build.md),
     `CFG_WITH_SOFTWARE_PRNG`).
225. **Is a certified entropy source required?** Options: (a) a certificate
     naming this enclave, blocking release until it exists; (b) other parts'
     certificates as indicative, the gap recorded; (c) none. No
     recommendation. Source: `docs/secure-key-handling/rng-survey.md` §10
     item 5. Status: answered, (b): the gap is recorded and a certificate of
     another part is named as that part's only. No claim is made for this one
     (company ruling 2306; it follows question 181).
226. **Does go-xkms generate secrets on the Linux side?** Options: (a) no,
     everything in the enclave; (b) yes, session or transport secrets. go-xkms
     decides; this repository states its RNG contract either way. Source:
     `docs/secure-key-handling/rng-survey.md` §10 item 6. Status: answered,
     (b), for session and transport secrets only, from blocking
     `getrandom(2)`. The board's keys are generated in the enclave (company
     ruling 2306;
     [secure-key-handling](secure-key-handling/architecture.md#randomness)).
227. **Ask NXP for the RNG documents?** Options: (a) request the Security
     Reference Manual and firmware release notes; (b) public sources only.
     Recommendation: (a). Source: `docs/secure-key-handling/rng-survey.md`
     §10 item 7. Status: open, the owner's: owner-queue item 470.
228. **Does the project use RPMB at all?** Options: (a) no; (b) as a
     rollback anchor for OP-TEE storage; (c) as OP-TEE's main store.
     Recommendation: (b) if OP-TEE holds state of its own, else (a). Source:
     `docs/secure-key-handling/rpmb-survey.md` §10 item 1. Status: answered,
     (b), on production devices only: through OP-TEE, RPMB holds the firmware
     TPM's NV, the hash that guards OP-TEE's files and the lowest system
     version allowed. A development board does not use it
     ([SPEC.md](SPEC.md), row `ftpm`; [ftpm](ftpm/README.md#nv-storage), and
     question 163).
229. **Who writes the RPMB key, and how?** Options: (a) OP-TEE on the
     device, pinned to the eMMC CID; (b) a factory tool with the key computed
     off the device. No firm recommendation; decide with provisioning.
     Source: `docs/secure-key-handling/rpmb-survey.md` §10 item 2.
     Status: open, the owner's: in the company's owner queue. The write is permanent,
     and no image of this repository makes it.
230. **Is the RPMB key written before or after the close?** Options: (a)
     after; (b) before. Recommendation: (a). Source:
     `docs/secure-key-handling/rpmb-survey.md` §10 item 3. Status: answered,
     (a): after the close, at the provisioning station ([SPEC.md](SPEC.md),
     row `ftpm`).
231. **Are the inputs to the RPMB key frozen?** Options: (a) settle the
     SE051's role, then freeze the OP-TEE options that feed the derivation;
     (b) leave them open. Recommendation: (a). Source:
     `docs/secure-key-handling/rpmb-survey.md` §10 item 4. Status: open.
232. **How do RPMB frames reach the eMMC?** Options: (a) the kernel's RPMB
     subsystem; (b) tee-supplicant; (c) also U-Boot. Recommendation: (a),
     adding (c) only if U-Boot needs rollback indexes. Source:
     `docs/secure-key-handling/rpmb-survey.md` §10 item 5. Status: answered,
     (a) under Linux, and (c) before Linux, because U-Boot measures into the
     firmware TPM and reads the lowest version allowed. Both only carry
     OP-TEE's frames; neither holds the key (company ruling 2306;
     [plan 761](plans/761.md), slice 11, and question 163).
233. **Is any enclave state kept in RPMB?** Options: (a) no, the enclave
     counter protects its store; (b) yes, under OP-TEE. Recommendation: (a),
     if the counter is confirmed to cover the store. Source:
     `docs/secure-key-handling/rpmb-survey.md` §10 item 6. Status: answered,
     (a): the key store files are on `xkms-state`
     ([plan 380](plans/380.md#owner-questions), Q7).
234. **Which OP-TEE board flavour?** OP-TEE comes from the NXP BSP on the
     A55, built here (SPEC.md, `secure-world` row). Options: (a) the EVK
     flavour with board changes; (b) a new board flavour. No recommendation.
     Source: `docs/secure-key-handling/rpmb-survey.md` §10 item 7.
     Status: answered, (a): the pinned tree has the `imx-mx95evk` flavour
     only, and this repository writes no OP-TEE code of its own (company
     ruling 2306; [SPEC.md](SPEC.md#boundaries), and
     [secure-world](secure-world/build.md)).
235. **Who owns the RPMB partition?** Options: (a) OP-TEE alone; (b) OP-TEE
     and a raw user sharing the key; (c) no owner; (d) NXP's SPL rollback
     index alone. Recommendation: (a). Source:
     `docs/secure-key-handling/rpmb-survey.md` §10 item 8. Status: answered,
     (a): OP-TEE alone writes RPMB, so SPL keeps no rollback index of its own
     there. The lowest version of question 163 lies in OP-TEE's own store
     (company ruling 2306; [SPEC.md](SPEC.md), row `ftpm`, and one key serves
     the whole partition).
236. **Does the SE051 hold any key?** Options: (a) no, unused; (b) one
     identity or attestation key separate from the enclave; (c) no keys, RNG
     or storage only. Recommendation: (a). Source:
     `docs/secure-key-handling/se051-options.md` §Questions for the owner,
     item 1. Status: open.
237. **If the SE051 is used, which side owns it?** Options: (a) OP-TEE; (b)
     Linux user space; (c) the M7. Recommendation: (a). Source:
     `docs/secure-key-handling/se051-options.md` §Questions for the owner,
     item 2. Status: open.
238. **Is an unused SE051 held disabled?** Options: (a) powered and idle;
     (b) disabled through its header or enable line, if the hardware allows
     (UM12527 Rev. 1.0); (c) its SCP03 keys rotated to secrets nobody holds.
     No recommendation yet. Source: `docs/secure-key-handling/se051-options.md`
     §Questions for the owner, item 3. Status: open.
239. **Who owns SCP03 key rotation, if the SE051 is used?** Options: (a) the
     provisioning row; (b) a separate step in this row. Recommendation: (a).
     Source: `docs/secure-key-handling/se051-options.md` §Questions for the
     owner, item 4. Status: open.
240. **Are the SE051 documents added to the references?** Options: (a) fetch
     them into the private vendor store; (b) decide question 236 without
     them. Recommendation: (a) if question 236 is (b) or (c). Source:
     `docs/secure-key-handling/se051-options.md` §Questions for the owner,
     item 5. Status: open.

## system-manager-config

241. **How does the System Manager react to a Cortex-M7 hang or lockup?**
     Options: (a) reset the M7 machine alone; (b) shut the M7 machine down
     until the next boot; (c) reset the whole board; (d) shut the whole
     board down until power is cycled. Recommendation: (c), or (d) if a
     restart loop is a concern; (a) and (b) leave the A55 running without the
     tamper responder. Source:
     `docs/system-manager-config/fault-recovery-survey.md` §10 item 1.
     Status: answered, (c): each Cortex-M7 fault that means the M7 has
     stopped resets the whole system
     ([plan 379](plans/379.md#open-questions), Q3).
242. **How does it react to a Cortex-A55 watchdog timeout?** Options: (a)
     reset the A55 machine; (b) shut it down; (c) let the M7 decide. The
     choice is written into this repository's configuration either way.
     Recommendation: (a). Source:
     `docs/system-manager-config/fault-recovery-survey.md` §10 item 2.
     Status: answered, (a): `FAULT_WDOG3` and `FAULT_WDOG4` reset the A55
     machine ([plan 379](plans/379.md#open-questions), Q3).
243. **How does the M7 tamper response reach the System Manager?** Options:
     (a) a software fault whose reaction is in this repository's
     configuration; (b) direct machine and system power requests; (c) both,
     (a) as the last resort. Recommendation: (c), not yet complete: no
     reaction is named for a System Manager that is alive but does not
     service the request. Source:
     `docs/system-manager-config/fault-recovery-survey.md` §10 item 3.
     Status: answered, (c): the M7 shuts the A55 machine down, or the
     system as the fallback, by direct requests, and its software fault
     `FAULT_SW1` resets the system as the last resort; a System Manager
     that is alive and does not answer stays the open finding of
     [system-manager-config/architecture.md](system-manager-config/architecture.md)
     ([plan 379](plans/379.md#open-questions), Q1 and Q4).
244. **Which system rights does the secure A55 agent keep?** Options: (a)
     keep the board file's grant; (b) notifications only, so only the M7 and
     the System Manager reset or power off the board. No recommendation;
     TF-A's needs are to be confirmed first. Source:
     `docs/system-manager-config/fault-recovery-survey.md` §10 item 4.
     Status: answered, (a): the secure agent keeps its right on the system
     power protocol as the reviewed list `system-manager/ap-s-grants.txt`
     has it, and every build checks the agent's grants against that list
     (company ruling 2306; as question 250).
245. **Where are reset records kept?** Options: (a) in the battery-backed
     registers only; (b) also forwarded to the M7 and kept in a signed log;
     (c) moved to secure storage in a custom board port. Recommendation:
     (b). Source: `docs/system-manager-config/fault-recovery-survey.md` §10
     item 5. Status: answered, (a): the record stays in the battery-backed
     registers, granted to no agent; the A55 detector records the reset
     reason where the kernel log of the boot gives it, and the M7 keeps no
     second log (company ruling 2306; [plan 26](plans/26.md), question 6,
     which accepts that detector's design, and question 266).
246. **Which software faults does the M7 own, with which reactions?**
     Options: (a) keep the board file's entries once read; (b) one software
     fault per tamper severity. Recommendation: (b), mapped with the
     trusted-firmware `hsm-self-defence` row. Source:
     `docs/system-manager-config/fault-recovery-survey.md` §10 item 6.
     Status: answered, (a): the M7 owns `FAULT_SW0`, with the
     functional-safety reaction, and `FAULT_SW1`, which resets the system;
     its firmware grades a tamper event and acts by direct requests, not by
     one fault for each severity ([plan 379](plans/379.md#open-questions),
     Q1 and Q4, and
     [fault-posture.md](system-manager-config/fault-posture.md)).
247. **Which imx-sm release is pinned, from the fault view?** Options: (a)
     the tag in the BSP the board ships with; (b) the latest tag at build
     time. Recommendation: (a). See questions 257, 268 and 293. Source:
     `docs/system-manager-config/fault-recovery-survey.md` §10 item 7.
     Status: answered, (a): the tag `lf-6.18.37-2.1.0` of the pinned BSP
     release, by commit, in `system-manager/sm.lock`
     ([plan 379](plans/379.md#open-questions), Q6).
248. **Which System Manager board configuration is the base?** Options: (a)
     NXP's `mx95frdm-pro.cfg` at a pinned tag, then reduced; (b) a new file
     written from scratch. Recommendation: (a). See questions 267, 282, 284
     and 295. Source: `docs/system-manager-config/low-power-survey.md` §8
     item 1. Status: answered, (a): NXP's `mx95frdm-pro.cfg` at the pinned
     commit, changed only by the reviewed patches of
     `system-manager/patches/` ([plan 379](plans/379.md#open-questions),
     Q1).
249. **Which low-power modes may the product use?** Options: (a) none, the
     board runs or is off; (b) suspend of the A55 machine with DDR kept, the
     M7 running whenever the A55 runs; (c) every mode the System Manager
     supports. Recommendation: (a) for an always-on HSM, or (b) if power
     saving is required; not (c) until the enclave's behaviour across power
     down is confirmed. Source: `docs/system-manager-config/low-power-survey.md`
     §8 item 2. Status: answered, (a): none; the board runs or is off, and
     no agent suspends a machine in a release (company ruling 2306; fail
     closed, and no row of [SPEC.md](SPEC.md) asks for a low-power mode).
250. **Which agents may set the system power state?** Options: (a) TF-A and
     the M7; (b) TF-A only; (c) the M7 only. Recommendation: (a). Source:
     `docs/system-manager-config/low-power-survey.md` §8 item 3.
     Status: answered, (a): TF-A and the M7 hold the system power protocol,
     and Linux holds notify only ([plan 379](plans/379.md#slices), slice
     13, and the reviewed lists `ap-s-grants.txt` and `m7-grants.txt`).
251. **Which wake sources are allowed?** Options: (a) the on/off button
     only; (b) button and RTC alarm; (c) also network wake; (d) every wake
     line the board file grants. Recommendation: (b) if low power is allowed
     at all; network wake only if remote wake is required. Source:
     `docs/system-manager-config/low-power-survey.md` §8 item 4.
     Status: answered, (a): the on/off button only, to start a board that
     is off; no RTC alarm, network, debug or removable-media wake, and
     `auto=` stays unset (company ruling 2306; it follows question 249,
     which allows no low-power mode).
252. **What happens when the M7 faults, from the power view?** Options: (a)
     reset the M7 machine only; (b) reset the whole SoC; (c) shut the SoC
     down. Recommendation: (b), or (c) if a reset loop is a concern. Same
     topic as question 241. Source:
     `docs/system-manager-config/low-power-survey.md` §8 item 5.
     Status: answered, (b): a system reset, as in question 241
     ([plan 379](plans/379.md#open-questions), Q3).
253. **Must secrets be cleared from DDR before suspend?** Options: (a) no,
     rely on the isolation rules while asleep; (b) yes, wiped and re-derived
     on resume; (c) forbid suspend. No recommendation until the enclave's
     behaviour is confirmed; (c) is the safe default. Source:
     `docs/system-manager-config/low-power-survey.md` §8 item 6.
     Status: answered, (c): suspend is forbidden, so no secret stays in DDR
     across one (company ruling 2306; fail closed, as question 249).
254. **Which tool builds the configuration: the System Manager's configtool
     or NXP's SMCT?** Recommendation: configtool, the only one surveyed. See
     question 269. Source: `docs/system-manager-config/low-power-survey.md`
     §8 item 7. Status: answered, configtool: `configs/configtool.pl` of
     the pinned imx-sm tree, which `make system-manager` runs
     ([plan 379](plans/379.md#lower-layers-reused)).
255. **How does the M7 take the network down on tamper?** Options: (a) shut
     down the A55 machine, dropping its votes on the network domain; (b)
     grant the M7 the network power domain (it cannot switch it off while
     Linux holds it on); (c) change the System Manager so M7 requests
     override other votes (SPEC.md keeps the System Manager NXP's code);
     (d) shut the whole system down. Recommendation: (a), with (d) as the
     fallback. Source: `docs/system-manager-config/m7-resource-map-survey.md`
     §9 item 1. Status: answered, (a): with (d) as the fallback; the M7
     holds `LMM_2 ALL` and `SYS ALL` for it
     ([plan 379](plans/379.md#open-questions), Q4).
256. **How are the PHYs themselves silenced?** Options: (a) leave them
     powered and rely on the network domain off; (b) give the M7 the PHY
     reset or enable lines; (c) give the M7 the MDIO bus and power the PHYs
     down. No recommendation until the board's PHY control lines are read
     (UM12527 Rev. 1.0). Source:
     `docs/system-manager-config/m7-resource-map-survey.md` §9 item 2.
     Status: answered, (a): the M7 holds no grant on a PHY; control of a
     PHY reset or enable pin stays conditional work that needs the owner's
     approval ([plan 379](plans/379.md#open-questions), Q5).
257. **Which imx-sm tag and board file are pinned, from the M7 view?**
     Options: (a) the latest tag with `mx95frdm-pro.cfg` copied here; (b)
     the tag the BSP release in use ships. Recommendation: (b), with
     `mx95frdm-pro.cfg` at that tag. See question 247. Source:
     `docs/system-manager-config/m7-resource-map-survey.md` §9 item 3.
     Status: answered, (b): the tag `lf-6.18.37-2.1.0` of the pinned BSP
     release, by commit, in `system-manager/sm.lock`, with
     `mx95frdm-pro.cfg` at that tag
     ([plan 379](plans/379.md#open-questions), Q6).
258. **Does the M7 hold whole-system rights?** Options: (a) yes, for the
     tamper shutdown; (b) notify only, shutdowns through machine control.
     Recommendation: (a). Source:
     `docs/system-manager-config/m7-resource-map-survey.md` §9 item 4.
     Status: answered, (a): `SYS ALL`, for the shutdown that is the
     fallback of the tamper response
     ([plan 379](plans/379.md#open-questions), Q4).
259. **Obtain the missing System Manager documents before changing the
     configuration?** Options: obtain them now, or proceed on public sources
     and mark the gaps. Recommendation: obtain them first. Source:
     `docs/system-manager-config/m7-resource-map-survey.md` §9 item 5.
     Status: answered, proceed: the four patches are accepted on the
     documents in hand, and what a missing document would give stays under
     Missing in
     [system-manager-config/architecture.md](system-manager-config/architecture.md)
     ([plan 379](plans/379.md#open-questions), Q1; company ruling 2111
     defers the Security Reference Manual).
260. **Which System Manager debug monitor mode do product images use?**
     Options: (a) `M=0` in every image that leaves the bench; (b) the BSP
     default `M=2` in development images only, `M=0` in release images, with
     separate build configurations; (c) keep `M=2` and rely on the UART
     being out of reach. Recommendation: (b), release images forced to
     `M=0` with a build check; (c) leaves a fuse-writing console one header
     away. See questions 270, 281 and 296. Source:
     `docs/system-manager-config/monitor-console-survey.md` §7 item 1.
     Status: answered, (b): mode 0 in the product image; mode 2 only in a
     development build, which is never signed with the production key
     ([plan 379](plans/379.md#open-questions), Q2).
261. **How does the build prove the monitor is gone?** Options: (a) trust
     the make variable; (b) check the compile flags and link map; (c) (b)
     plus symbol and string checks, the evidence kept with the release.
     Recommendation: (c). Source:
     `docs/system-manager-config/monitor-console-survey.md` §7 item 2.
     Status: answered, (c): every build runs `scripts/sm-monitor-check.py`
     on the map, the ELF, the image and the build log, and a release keeps
     the check's report with its build records (company ruling 2306; the
     check is [plan 379](plans/379.md#slices), slices 4 and 8, and the kept
     report is this entry's recommendation).
262. **Where is the System Manager built?** Options: (a) NXP's Yocto recipe
     with a bbappend pinning the monitor mode and adding the checks; (b) this
     repository from a pinned tag; (c) both. No recommendation; it depends on
     the build system choice. Source:
     `docs/system-manager-config/monitor-console-survey.md` §7 item 3.
     Status: answered, (c): both routes build the same commit, board file,
     patches and monitor mode, and a check compares them
     ([plan 379](plans/379.md#slices), slices 3 and 8).
263. **What does the System Manager print on its UART in production?**
     Options: (a) banner and reset records, the NXP default; (b) the same,
     with the UART unconnected on the product carrier; (c) a board-port
     change so release builds do not print. Recommendation: (b) as a
     minimum. Source: `docs/system-manager-config/monitor-console-survey.md`
     §7 item 4. Status: answered, (b): NXP's printing code is not changed,
     every build checks that the monitor is off, and a product carrier does
     not expose the UART; (c) would change NXP's code (company ruling 2306;
     [SPEC.md](SPEC.md), Boundaries, keeps the System Manager NXP's code).
264. **Which agents may read System Manager logs?** Options: (a) the board
     file's permissions; (b) only the agent that handles the tamper response;
     (c) also A55 Linux for field diagnostics. Recommendation: (b), with (c)
     only if needed. Source:
     `docs/system-manager-config/monitor-console-survey.md` §7 item 5.
     Status: answered, (b): the M7 only; no A55 agent's reviewed list holds
     a grant on the log, and a check of the production kernel's
     configuration refuses an interface that shows the log to Linux; the
     reset reason is not the log and stays readable (company ruling 2306;
     deny by default, as the agent rights of
     [system-manager-config/architecture.md](system-manager-config/architecture.md)).
265. **Is NXP's PRO configuration used as is or copied and owned here?**
     Options: (a) as is; (b) copied into this repository as the product
     configuration. Recommendation: (b). Source:
     `docs/system-manager-config/monitor-console-survey.md` §7 item 6.
     Status: answered, (b): the product configuration is owned here, as
     reviewed patches on NXP's file and with no copy of that file
     ([plan 379](plans/379.md#open-questions), Q1, and Options not taken).
266. **Persistent shutdown records in the battery-backed registers?**
     Options: (a) keep them; (b) keep them and confirm no other agent can
     read or write those registers. Recommendation: (b). Source:
     `docs/system-manager-config/monitor-console-survey.md` §7 item 7.
     Status: answered, (b): the records stay, and no agent holds a grant on
     the registers; the reviewed lists of the M7, of `AP-S` and, with
     [plan 379](plans/379.md#slices), slice 13, of `AP-NS` confirm it
     (company ruling 2306; deny by default, as the agent rights of
     [system-manager-config/architecture.md](system-manager-config/architecture.md)).
267. **What is the starting point for the System Manager configuration?**
     Options: (a) copy `mx95frdm-pro.cfg` from a pinned tag and keep a
     reviewed diff; (b) use NXP's file through the BSP; (c) write a new one.
     No recommendation given. Source:
     `docs/system-manager-config/public-source-survey.md` §Questions for the
     owner, item 1. Status: answered, (a): NXP's `mx95frdm-pro.cfg` at the
     pinned commit, changed only by the reviewed patches of
     `system-manager/patches/` ([plan 379](plans/379.md#open-questions),
     Q1).
268. **Which imx-sm version is pinned?** Options: (a) the tag the current
     BSP uses; (b) track `master`; (c) another tag. No recommendation given.
     Source: `docs/system-manager-config/public-source-survey.md` §Questions
     for the owner, item 2. Status: answered, (a): the tag
     `lf-6.18.37-2.1.0` of the pinned BSP release, by commit, in
     `system-manager/sm.lock` ([plan 379](plans/379.md#open-questions),
     Q6).
269. **Which tool generates the configuration headers?** Options: (a) the
     in-tree configtool; (b) imx-smct. No recommendation given. Source:
     `docs/system-manager-config/public-source-survey.md` §Questions for the
     owner, item 3. Status: answered, (a): `configs/configtool.pl` of the
     pinned imx-sm tree, which `make system-manager` runs
     ([plan 379](plans/379.md#lower-layers-reused)).
270. **Debug monitor in the board image?** Options: (a) always `M=0`; (b)
     `M=0` for release images, the BSP default for development images. No
     recommendation given; same topic as question 260. Source:
     `docs/system-manager-config/public-source-survey.md` §Questions for the
     owner, item 4. Status: answered, (b): mode 0 in the product image;
     mode 2 only in a development build, which is never signed with the
     production key ([plan 379](plans/379.md#open-questions), Q2).
271. **Does the M7 keep full control of the A55 machine?** Options: (a)
     keep it; (b) narrow it to what `hsm-self-defence` needs; (c) remove it.
     No recommendation given. Source:
     `docs/system-manager-config/public-source-survey.md` §Questions for the
     owner, item 5. Status: answered, (a): `LMM_2 ALL` stays, and a test
     requires it, because the tamper response acts through it
     ([plan 379](plans/379.md#open-questions), Q4, and slice 6).
272. **Add the NoC fault system-reset reactions that the newer 15x15 FRDM
     file has and the PRO file lacks?** Options: (a) add them; (b) leave them
     out. No recommendation given. Source:
     `docs/system-manager-config/public-source-survey.md` §Questions for the
     owner, item 6. Status: answered, (a): patch 0004 lists the three NoC
     faults with a system reset ([plan 379](plans/379.md#open-questions),
     Q3, and slice 1).
273. **Which board port?** Options: (a) accept the EVK port after checking
     the PRO schematics; (b) ask NXP about a PRO port; (c) keep a board port
     here (SM code, which SPEC.md keeps NXP's). No recommendation given.
     Source: `docs/system-manager-config/public-source-survey.md` §Questions
     for the owner, item 7. Status: answered, (a): the EVK port, which
     NXP's own configuration for this board names; the check against the
     board's design files is recorded before a release, and a difference
     goes to NXP, because this repository carries no System Manager code
     (company ruling 2306; [SPEC.md](SPEC.md), Boundaries).
274. **Add the System Manager and security reference manuals to the
     references?** IMX95RM is held; the security reference manual is
     still missing. No recommendation given. Source:
     `docs/system-manager-config/public-source-survey.md` §Questions for the
     owner, item 8. Status: open, the owner's: owner-queue item 470.
     IMX95RM and the System Manager documentation are in
     [references/](references/README.md); the Security Reference Manual is
     deferred (company ruling 2111).
275. **How many logical machines, with which cores?** Options: (a) NXP's
     three; (b) split the A55 into two machines; (c) fold the M7 into the
     A55 machine. No recommendation given. Source:
     `docs/system-manager-config/resource-isolation-survey.md` §Questions for
     the owner, item 1. Status: answered, (a): three: the System Manager,
     the M7 and the A55; a workload that needs a hardware boundary of its
     own gets a machine of its own
     ([plan 379](plans/379.md#open-questions), Q1, and
     [system-manager-config/architecture.md](system-manager-config/architecture.md)).
276. **Is the M7 the more privileged machine?** Options: (a) yes, it can
     stop, reset or power off the A55 side; (b) peers; (c) reversed. No
     recommendation given. Source:
     `docs/system-manager-config/resource-isolation-survey.md` §Questions for
     the owner, item 2. Status: answered, (a): the M7 stops, resets or
     powers off the A55 side, and no A55 agent controls the M7
     ([plan 379](plans/379.md#open-questions), Q4, and slice 13).
277. **Which power domains, resets and PHYs may the M7 cut?** Options: (a)
     a named list; (b) every A55-side power domain. No recommendation given.
     Source: `docs/system-manager-config/resource-isolation-survey.md`
     §Questions for the owner, item 3. Status: answered, (a):
     `system-manager/m7-grants.txt` is the list; it names no network domain
     and no PHY, and the M7 cuts the network by shutting the A55 machine
     down ([plan 379](plans/379.md#open-questions), Q4 and Q5, and slice
     6).
278. **What happens to the DDR window both the M7 and Linux can reach?**
     Options: (a) keep it as the only shared window with a defined protocol;
     (b) shrink it; (c) remove it and use messaging units only. No
     recommendation given. Source:
     `docs/system-manager-config/resource-isolation-survey.md` §Questions for
     the owner, item 4. Status: answered, (b): one shared window, cut to
     what the messages between the two sides need, never executed by the M7
     and never holding a secret, under the message rules of
     [secure-world/architecture.md](secure-world/architecture.md#security-constraints)
     (company ruling 2306; deny by default).
279. **Which side owns the enclave's messaging units?** Options: (a) both
     sides keep one; (b) the HSM API unit to one side only, removing units
     no boot stage needs; (c) remove every unit of the side that is not the
     HSM caller. No recommendation given; see question 189. Source:
     `docs/system-manager-config/resource-isolation-survey.md` §Questions for
     the owner, item 5. Status: answered, (b): only the Cortex-A55 Linux
     side opens key-store sessions, and the M7 keeps `MU_ELE5` and opens
     none; the secure agent keeps its units, every other enclave unit
     leaves Linux unless a check of the pinned boot sources finds a boot
     stage that uses it, and the reviewed grant lists hold the result
     (company ruling 2306; it follows question 189, answered in
     [SPEC.md](SPEC.md), `secure-key-handling` row).
280. **Are NXP's V2X and ISP domains kept as they are?** Options: (a) keep
     NXP's rules; (b) remove the V2X write window if V2X is unused. No
     recommendation given. Source:
     `docs/system-manager-config/resource-isolation-survey.md` §Questions for
     the owner, item 6. Status: answered, (b): patch 0003 takes the V2X
     write window away, with every V2X and enclave grant over the secure
     window; the ISP domain stays as NXP sets it
     ([plan 379](plans/379.md#open-questions), Q1 and Q7).
281. **Debug monitor and debug domain in the shipped System Manager?**
     Options: (a) `M=0` and no debug domain for anything beyond the bench;
     (b) NXP's defaults on development boards only. No recommendation given;
     same topic as question 260. Source:
     `docs/system-manager-config/resource-isolation-survey.md` §Questions for
     the owner, item 7. Status: answered, (a): mode 0, and no debug domain
     line in a production configuration (company ruling 2306; the mode is
     [plan 379](plans/379.md#open-questions), Q2, and the debug domain
     follows it).
282. **Where does the configuration live and start from?** Options: (a) a
     copy of `mx95frdm-pro.cfg` at a pinned tag, changed by review; (b) a
     file written from scratch. No recommendation given. Source:
     `docs/system-manager-config/resource-isolation-survey.md` §Questions for
     the owner, item 8. Status: answered, (a): NXP's `mx95frdm-pro.cfg` at
     the pinned commit, changed only by the reviewed patches of
     `system-manager/patches/` ([plan 379](plans/379.md#open-questions),
     Q1).
283. **Is the reference manual needed before any isolation rule changes?**
     Options: (a) yes, IMX95RM and the security reference manual first; (b)
     no, change only rules expressed through names NXP already defines. No
     recommendation given. Source:
     `docs/system-manager-config/resource-isolation-survey.md` §Questions for
     the owner, item 9. Status: answered, (b): the four patches are
     accepted without the Security Reference Manual, and a rule that rests
     on it waits for it ([plan 379](plans/379.md#open-questions), Q1;
     company ruling 2111).
284. **Which baseline for the SCMI grants?** Options: (a) copy
     `mx95frdm-pro.cfg` at a pinned tag and remove grants; (b) write from
     scratch. Recommendation: (a), after reading its grants. Source:
     `docs/system-manager-config/scmi-permissions-survey.md` §7 item 1.
     Status: answered, (a): NXP's `mx95frdm-pro.cfg` at the pinned commit,
     changed only by the reviewed patches of `system-manager/patches/`
     ([plan 379](plans/379.md#open-questions), Q1).
285. **Which peripherals does Linux own?** Options: (a) the reference
     file's list; (b) only what the product enables, keeping what every A55
     boot stage uses. Recommendation: (b). Source:
     `docs/system-manager-config/scmi-permissions-survey.md` §7 item 2.
     Status: answered, (b): only what the product enables, keeping every
     resource that an A55 boot stage uses (company ruling 2306; deny by
     default, held by the `AP-NS` list of [plan 379](plans/379.md#slices),
     slice 13).
286. **Who sets the time?** Options: (a) Linux keeps full RTC rights; (b)
     Linux reads only, the M7 or secure world sets time; (c) Linux keeps the
     SoC RTC and nothing security-relevant trusts it. Recommendation: (b) if
     the M7 uses time for a security decision, else (c). Source:
     `docs/system-manager-config/scmi-permissions-survey.md` §7 item 3.
     Status: answered, (b): Linux reads the RTC and does not set it, the M7
     refuses a request from Linux to set it, and no security decision
     trusts Linux's time (company ruling 2306; the trusted-time rules of
     [secure-world/architecture.md](secure-world/architecture.md#trusted-time)).
287. **What access does Linux have to the sensors the M7 watches?**
     Options: (a) the reference file's set rights; (b) read and notify only.
     Recommendation: (b), once the thermal driver is shown to work with it.
     Source: `docs/system-manager-config/scmi-permissions-survey.md` §7
     item 4. Status: answered, (b): read and notify, held by the reviewed
     grant list; a test of the thermal driver with these rights comes
     before the change, and if it cannot set its trip points the device
     tree has it poll the sensor, and the right is not widened (company
     ruling 2306; deny by default).
288. **Is the functional-safety machinery used?** Options: (a) yes, the M7
     keeps it; (b) no, drop the grants. No recommendation. Source:
     `docs/system-manager-config/scmi-permissions-survey.md` §7 item 5.
     Status: answered, (a): the M7 keeps `FUSA ALL`, and `FAULT_SW0` keeps
     its functional-safety reaction
     ([plan 379](plans/379.md#open-questions), Q1, and the reviewed list
     `m7-grants.txt`).
289. **Who owns the debug access pins in the field?** Options: (a) Linux;
     (b) the System Manager; (c) nobody in production. Recommendation: (b)
     or (c) for production builds, (a) for development builds. Source:
     `docs/system-manager-config/scmi-permissions-survey.md` §7 item 6.
     The System Manager or nobody in production; a development build may leave
     them with Linux ([SPEC.md](SPEC.md), `debug-port-pin-ownership` row).
     Status: answered.
290. **Does Linux keep its enclave and V2X access?** Options: (a) keep; (b)
     move to the M7 or secure world, once no non-secure boot stage is shown
     to need it. Decided together with question 189. Source:
     `docs/system-manager-config/scmi-permissions-survey.md` §7 item 7.
     Status: answered, (a): for the enclave units that carry the HSM API;
     the V2X units leave Linux unless a check of the pinned boot sources
     finds a boot stage that uses them, and the reviewed grant list holds
     the result (company ruling 2306; deny by default, and question 189,
     answered in [SPEC.md](SPEC.md), `secure-key-handling` row).
291. **What A55 performance rights do the A55 agents hold?** Options: (a)
     full for both; (b) privileged for the non-secure agent, privileged or
     none for the secure agent. Recommendation: (b). Source:
     `docs/system-manager-config/scmi-permissions-survey.md` §7 item 8.
     Status: answered, (b): privileged for the non-secure agent; none for
     the secure agent, unless a check of the pinned TF-A source finds a
     performance request, and then privileged; the reviewed grant lists
     hold both, and every build checks them (company ruling 2306; deny by
     default).
292. **How are the grants checked at build time?** Options: (a) a policy
     file and invariants sharing one configtool run with the isolation
     check; (b) a separate check; (c) manual review only. Recommendation:
     (a). Source: `docs/system-manager-config/scmi-permissions-survey.md` §7
     item 9. Status: answered, (a): reviewed lists for each agent, checked
     in every `make system-manager` build; the list of `AP-NS`, with
     refusals that no list can lift, is slice 13
     ([plan 379](plans/379.md#slices), slices 5 and 13).
293. **Which imx-sm release is pinned, from the build view?** Options: (a)
     the current BSP's tag, pinned by commit; (b) an older BSP's tag; (c)
     follow `master`. Recommendation: (a), moved only with a whole BSP
     release. Source: `docs/system-manager-config/sm-build-survey.md` §10
     item 1. Status: answered, (a): the tag `lf-6.18.37-2.1.0` of the
     pinned BSP release, by commit, in `system-manager/sm.lock`; it moves
     only with a whole BSP release
     ([plan 379](plans/379.md#open-questions), Q6).
294. **How is the configuration carried?** Options: (a) a `.cfg` plus a
     bbappend; (b) a fork of imx-sm; (c) a patch against NXP's file.
     Recommendation: (a). Source:
     `docs/system-manager-config/sm-build-survey.md` §10 item 2.
     Status: answered, (c): patches against NXP's file, which the image
     takes as byte-identical copies in a bbappend; imx-sm is not forked
     ([plan 379](plans/379.md#slices), slice 3, and Options not taken).
295. **Which base for the `.cfg`?** Options: (a) `mx95frdm-pro.cfg`; (b)
     `mx95evk.cfg`; (c) `mx95frdm.cfg`, a different board.
     Recommendation: (a). Source: `docs/system-manager-config/sm-build-survey.md`
     §10 item 3. Status: answered, (a): NXP's `mx95frdm-pro.cfg` at the
     pinned commit, changed only by the reviewed patches of
     `system-manager/patches/` ([plan 379](plans/379.md#open-questions),
     Q1).
296. **System Manager debug monitor in production, from the build view?**
     Options: (a) keep NXP's `M=2`; (b) `M=0`, no monitor; (c) `M=2` in
     development images only. Recommendation: (c), with `M=0` in signed
     release images; an inference, not a source's statement. Same topic as
     question 260. Source: `docs/system-manager-config/sm-build-survey.md`
     §10 item 4. Status: answered, (c): mode 0 in the product image; mode 2
     only in a development build, which is never signed with the production
     key ([plan 379](plans/379.md#open-questions), Q2).
297. **OEI debug build in production?** Options: (a) keep NXP's recipe; (b)
     override to a non-debug build. Recommendation: (b) for release images,
     once a non-debug OEI is shown to train the DDR. Source:
     `docs/system-manager-config/sm-build-survey.md` §10 item 5.
     Status: open, waits for the board: a container with an OEI built
     without `DEBUG=1` is loaded into RAM. If the DDR trains and Linux
     starts, release images take (b); if not, the debug build stays in
     development images and no release is made with it.
298. **Which signing tool, from the System Manager view?** Options: (a)
     SPSDK; (b) CST. Recommendation: (a). Same topic as question 62. Source:
     `docs/system-manager-config/sm-build-survey.md` §10 item 6.
     Status: answered, (a): SPSDK, which reaches the key through its
     signature provider
     ([boot-container/architecture.md](boot-container/architecture.md);
     company ruling 2316).
299. **Which boot device?** Options: (a) SD or eMMC; (b) FlexSPI NOR, once a
     target that includes the M7 image is found. No recommendation; a
     product decision. Source: `docs/system-manager-config/sm-build-survey.md`
     §10 item 7. Status: answered, (a): the eMMC is the default boot
     device; the microSD and the FlexSPI NOR are the alternatives of the
     boot switch ([SPEC.md](SPEC.md), `platform-image` row).
300. **Is the M7 image in the boot container or loaded later?** No
     recommendation; see question 42. Source:
     `docs/system-manager-config/sm-build-survey.md` §10 item 8.
     Status: answered, in the boot container: the first OEM container
     carries the Cortex-M7 image ([plan 376](plans/376.md), container
     roles).
301. **Is the M7's perf grant lowered below full?** The source proposed a
     privileged-only grant for the M7's performance domain. Options: (a)
     keep full; (b) privileged only. No recommendation beyond the proposal.
     Source: `docs/system-manager-config/scmi-permissions-survey.md` §8.5
     follow-up 1. Status: answered, (a): full, checked in every build,
     until board step B3 shows what the firmware uses
     ([plan 379](plans/379.md#open-questions), Q8).
302. **Does the M7 firmware need to change its performance level at all?**
     Options: (a) yes, keep a grant; (b) no, drop it. No recommendation.
     Source: `docs/system-manager-config/scmi-permissions-survey.md` §8.5
     follow-up 3. Status: open, waits for the board: board step B3 of
     [plan 379](plans/379.md#board-steps) runs the M7 firmware and shows
     whether it asks for a performance level. If it does, it keeps the
     lowest right that serves the request; if not, the grant goes.

## Across features

303. **How does a production key's life-cycle mask meet the pre-close
     check?** Before the close the device is in OEM open, so a key whose
     mask allows only the closed states cannot run an operation there.
     Options: (a) production keys also allow OEM open, and each key answers a
     test operation before the close; (b) production keys allow only the
     closed states, the pre-close gate checks each key's presence and
     attributes without using it, and each key answers a test operation
     after the close, before the device is accepted; (c) keys are imported
     after the close (question 96). No recommendation; it follows question
     200. Source: the key custody rules of
     `docs/secure-key-handling/architecture.md` §Key custody and use and the
     import rules of `docs/oem-key-provisioning/architecture.md` §Key import.
     Status: open, the owner's: in the company's owner queue. It depends on
     question 200, option (a), and on question 96, option (a): a production
     key allows the closed states only, so it answers no test operation
     before the close.

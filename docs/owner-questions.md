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
   Source: `docs/boot-container/anti-rollback-survey.md` §5 item 1. Status: open.
2. **When, and by whom, is the fused floor raised (the enclave commit)?**
   Options: (a) a manual, owner-authorised step after a new image has booted
   and been confirmed good, outside this repository's scripts; (b)
   automatically by the boot firmware after a good boot. Recommendation: (a);
   (b) could brick a device whose recovery image is older than the new floor.
   Source: `docs/boot-container/anti-rollback-survey.md` §5 item 2. Status: open.
3. **What numbering do the version fields follow?** Options: (a) fuse
   version as a security epoch, SW version as a monotonic release counter;
   (b) both equal to the release number. Recommendation: (a); per-release
   raises would exhaust the fused capacity. Source:
   `docs/boot-container/anti-rollback-survey.md` §5 item 3. Status: open.
4. **Which tool writes the version fields?** Options: (a) imx-mkimage; (b)
   SPSDK's AHAB configuration. Recommendation: follow the signing-tool choice
   (question 62), and set both fields explicitly rather than rely on the
   default of 0. Source: `docs/boot-container/anti-rollback-survey.md` §5
   item 4. Status: open.
5. **Do the Cortex-M7 and Cortex-A55 containers share one version policy?**
   Options: (a) one policy and number for every OEM container; (b) a number
   per container. Recommendation: (a), until it is confirmed whether the
   enclave keeps one OEM floor or one per container. Source:
   `docs/boot-container/anti-rollback-survey.md` §5 item 5. Status: open.
6. **Must the unconfirmed fuse items be closed before a version policy is
   fixed?** Options: (a) yes, obtain the missing manuals first; (b) no, adopt
   the reversible SW-version numbering now and defer every fuse decision.
   Recommendation: (b) now, (a) before the first fuse commit on any device.
   Source: `docs/boot-container/anti-rollback-survey.md` §5 item 6. Status: open.
7. **Which host tool is pinned for loading and writing the board?** Options:
   (a) standalone uuu; (b) SPSDK's `nxpuuu`; (c) both, uuu as fallback.
   Recommendation: (b), with standalone uuu as an unpinned manual fallback.
   Source: `docs/boot-container/dev-boot-workflow-survey.md` §10 item 1.
   Status: open.
8. **Which part and silicon revision is the board?** Options: (a) read the
   board manual (UM12527 Rev. 1.0) and marking and record it; (b) query it at
   first power-up with `nxpele get-info` in OEM open. Recommendation: (a),
   confirmed by (b) if (b) works. Source:
   `docs/boot-container/dev-boot-workflow-survey.md` §10 item 2. Status: open.
9. **Obtain the missing manuals?** Options: (a) request the reference and
   security reference manuals under NDA now; (b) test in OEM open only and
   defer every fuse question. Recommendation: (a). IMX95RM is held;
   the Security Reference Manual is not. Source:
   `docs/boot-container/dev-boot-workflow-survey.md` §10 item 3. Status: open.
10. **How are the eMMC boot partitions laid out for recovery?** Options: (a)
    one boot partition, recovery by serial download only; (b) a known-good
    container in the second boot partition, switched with `mmc partconf`;
    (c) (a) plus a prepared SD card per board. Recommendation: (c) until the
    board confirms the ROM's partition behaviour (IMX95RM §13.12.2.2, §13.13.10),
    then reconsider (b). Source:
    `docs/boot-container/dev-boot-workflow-survey.md` §10 item 4. Status: open.
11. **Is the diagnostic board run automated in the signing pipeline on a lab
    board?** Options: (a) yes, event output attached to every candidate as
    diagnostics; (b) manual for now. Recommendation: (a) once question 7 is
    settled; it never replaces the host-side acceptance. Source:
    `docs/boot-container/dev-boot-workflow-survey.md` §10 item 5. Status: open.
12. **How are fuse-capable tool commands kept out of the loop?** Options: (a)
    always suppress fuse-script output and wrap `nxpele` so only read
    commands run; (b) keep the fuse scripts, quarantined, as review material.
    Recommendation: (a). Source:
    `docs/boot-container/dev-boot-workflow-survey.md` §10 item 6. Status: open.
13. **Where do the approved SRK hash and revocation and version policy come
    from, and how is a container's signature checked?** Options: (a) owner
    records kept in reviewed files outside the build, checked by
    `nxpimage ahab verify` plus anchor, role and policy checks once the
    negative fixtures behave as expected; (b) as (a) with a second,
    independent signature check; (c) rely on a board run in OEM open.
    Recommendation: (a), moving to (b) if `verify` does not reject bad
    signatures; never (c). Source:
    `docs/boot-container/dev-boot-workflow-survey.md` §10 item 7. Status: open.
14. **Where does the tooling read the enclave event log?** Options: (a)
    U-Boot's `ahab_status` on the console; (b) Linux through the secure
    enclave library; (c) both. Recommendation: (a) first. Source:
    `docs/boot-container/ele-event-log-survey.md` §8 item 1. Status: open.
15. **Which U-Boot release is pinned?** Options: (a) mainline `v2026.01` or
    later; (b) NXP `lf_v2025.04`; (c) the board BSP's. Recommendation: (a) or
    (b), following the platform image; not older mainline. Source:
    `docs/boot-container/ele-event-log-survey.md` §8 item 2. Status: open.
16. **What is the source of truth for the event code tables?** Options: (a)
    U-Boot's tables at the pinned tag; (b) the enclave API manual; (c) (a)
    now, checked against (b) when obtained. Recommendation: (c). Source:
    `docs/boot-container/ele-event-log-survey.md` §8 item 3. Status: open.
17. **What is the pass criterion before the SRK hash is fused?** Options: (a)
    host-side checks only; (b) accept exactly the event set a signed image
    reports on the unfused open board; (c) both. Recommendation: (c). Source:
    `docs/boot-container/ele-event-log-survey.md` §8 item 4. Status: open.
18. **What is the pass criterion after the SRK hash is fused, before
    closing?** Options: (a) zero events; (b) zero events in the secure boot
    groups only. Recommendation: (a); the close stays a manual owner step.
    Source: `docs/boot-container/ele-event-log-survey.md` §8 item 5.
    Status: open.
19. **Does the event decoder fail on an unknown code?** Options: (a) fail;
    (b) report and continue. Recommendation: (a) for pass/fail checks, (b)
    for display. Source: `docs/boot-container/ele-event-log-survey.md` §8
    item 6. Status: open.
20. **Obtain the non-public manuals for the event log?** Options: (a) request
    them; (b) use public sources and the board's output. Recommendation: (a).
    RM00284 Rev. 4.5 and IMX95RM are held; the Security Reference
    Manual is not. Source: `docs/boot-container/ele-event-log-survey.md` §8
    item 7. Status: open.
21. **How does the build obtain and pin the enclave firmware?** Options: (a)
    a text manifest of URL, version and digests, fetched at build time after
    licence acceptance and never committed; (b) commit the image or a private
    submodule; (c) build images without it. Recommendation: (a). Source:
    `docs/boot-container/ele-firmware-survey.md` §Questions for the owner,
    item 1. Status: open.
22. **May a release publish a `flash.bin` that embeds the NXP firmware
    container?** Options: (a) yes, if the package licence allows it; (b) no,
    ship a script that fetches and assembles after the user accepts the
    licence; (c) ask NXP. Recommendation: (b) until the licence is read.
    Source: `docs/boot-container/ele-firmware-survey.md` §Questions for the
    owner, item 2. Status: open.
23. **Which enclave firmware package version to start from?** Options: (a)
    2.0.7, as in NXP's current BSP; (b) 2.0.2, as in U-Boot's documentation.
    Recommendation: (a). Source: `docs/boot-container/ele-firmware-survey.md`
    §Questions for the owner, item 3. Status: open.
24. **B0 or B1 silicon?** Options: read the boot log, or carry both firmware
    containers and select at build time. Recommendation: carry both, select
    by a build variable, confirm from the boot log before the first signed
    image. Source: `docs/boot-container/ele-firmware-survey.md` §Questions
    for the owner, item 4. Status: open.
25. **When may the anti-rollback commit run, and by whom?** Options: (a) only
    as a manual, documented step after a release has passed on that board;
    (b) automatically by the updater; (c) never on development boards.
    Recommendation: (a), and (c) on development boards. Source:
    `docs/boot-container/ele-firmware-survey.md` §Questions for the owner,
    item 5. Status: open.
26. **Does each release record the enclave firmware package next to its fuse
    version?** Options: yes, in the release manifest; no. Recommendation:
    yes. Source: `docs/boot-container/ele-firmware-survey.md` §Questions for
    the owner, item 6. Status: open.
27. **Does the first release encrypt any boot image?** Options: (a) no, sign
    only; (b) the U-Boot and TF-A container only; (c) two containers.
    Recommendation: (a). Source:
    `docs/boot-container/encrypted-boot-survey.md` §9 item 1. Status: open.
28. **Should the SPEC say that boot images carry no secret and no non-public
    code?** Options: (a) yes, as a boot-container requirement; (b) decide
    image by image. Recommendation: (a). Source:
    `docs/boot-container/encrypted-boot-survey.md` §9 item 2. Status: open.
29. **Which signing tool, given AHAB 2.0 on B0?** Options: (a) SPSDK; (b) CST
    4.0.1 or later; (c) keep CST 3.1.0 only on an A1 part. Recommendation:
    (a). Source: `docs/boot-container/encrypted-boot-survey.md` §9 item 3.
    Status: open.
30. **How is the silicon revision confirmed?** Options: (a) the owner reads
    it from the board or its documentation; (b) from a boot log of the board
    as shipped. Recommendation: whichever comes first; both are reads only.
    Source: `docs/boot-container/encrypted-boot-survey.md` §9 item 4.
    Status: open.
31. **If boot encryption is adopted later, how widely is one DEK shared?**
    Options: (a) one per release; (b) one per board; (c) one per batch.
    Recommendation: none. Source:
    `docs/boot-container/encrypted-boot-survey.md` §9 item 5. Status: open.
32. **If boot encryption is adopted later, where is the DEK made and held?**
    Options: (a) inside the go-xkms HSM, exported only wrapped; (b) by the
    signing tool on an offline host in a key ceremony; (c) not adopted.
    Recommendation: none until the HSM route is answered. Source:
    `docs/boot-container/encrypted-boot-survey.md` §9 item 6. Status: open.
33. **If boot encryption is adopted later, where are DEK blobs made?**
    Options: (a) at factory provisioning over the download link; (b) in
    U-Boot; (c) on the device at each update. Recommendation: (a). Source:
    `docs/boot-container/encrypted-boot-survey.md` §9 item 7. Status: open.
34. **Does the Linux side need confidentiality (kernel, root filesystem,
    xkmsd configuration)?** Options: (a) yes, study disk encryption keyed
    from the enclave; (b) no. Recommendation: (a) if any confidentiality is
    wanted. Source: `docs/boot-container/encrypted-boot-survey.md` §9
    item 8. Status: open.
35. **Is a measured boot-time cost a gate before any encrypted release?**
    Options: (a) yes; (b) no. Recommendation: (a). Source:
    `docs/boot-container/encrypted-boot-survey.md` §9 item 9. Status: open.
36. **How many of the four SRKs are generated and held before the SRK hash is
    fused?** Options: (a) all four, each in its own custody, at least one
    offline; (b) all four in one HSM partition; (c) fewer, with placeholders.
    Recommendation: (a). Source: `docs/boot-container/key-rotation-survey.md`
    §9 item 1. Status: open.
37. **Do containers carry subordinate signing keys (SGK)?** Options: (a) an
    SGK under each SRK, SRKs used only to certify SGKs; (b) SRKs sign
    directly. Recommendation: (a). Source:
    `docs/boot-container/key-rotation-survey.md` §9 item 2. Status: open.
38. **What triggers an SRK revocation?** Options: (a) only a confirmed or
    suspected compromise; (b) also scheduled retirement. Recommendation: (a);
    retirement is served by switching SRK index. Source:
    `docs/boot-container/key-rotation-survey.md` §9 item 3. Status: open.
39. **Which software may send the enclave commit, and with which bits?**
    Options: (a) a dedicated owner-approved release step committing only the
    bits it names; (b) the normal boot path on every boot; (c) never in the
    field, only in service with `nxpele commit`. Recommendation: (a). Source:
    `docs/boot-container/key-rotation-survey.md` §9 item 4. Status: open.
40. **Which tool carries the revoke mask and SRK index?** Options: (a) CST
    with mkimage; (b) SPSDK's AHAB configuration. Recommendation: none; decide
    with the signing tool (question 62). Source:
    `docs/boot-container/key-rotation-survey.md` §9 item 5. Status: open.
41. **Is the Security Reference Manual obtained before any SRK hash is
    fused?** Options: (a) yes, fusing waits for it; (b) no. Recommendation:
    (a). Source: `docs/boot-container/key-rotation-survey.md` §9 item 6.
    Status: open.
42. **Where does the M7 image run?** Options: (a) TCM, NXP's default; (b)
    DDR, larger but shared with other masters; (c) FlexSPI NOR XIP.
    Recommendation: (a), if trusted-firmware's M7 core fits. Source:
    `docs/boot-container/m7-load-path-survey.md` §10 item 1. Status: open.
43. **Which agent loads the M7 image?** Options: (a) boot ROM and enclave in
    the first container, started by the System Manager; (b) U-Boot
    `bootaux`; (c) Linux remoteproc. Recommendation: (a), the only path where
    the M7 runs before any A55 code. Source:
    `docs/boot-container/m7-load-path-survey.md` §10 item 2. Status: open.
44. **May the M7 be reloaded with a new image at run time?** Options: (a) no,
    only by replacing the boot image and rebooting; (b) yes, through U-Boot
    with a signed container; (c) yes, through Linux remoteproc.
    Recommendation: (a), with Linux given notify-only rights over the M7's
    logical machine. Source: `docs/boot-container/m7-load-path-survey.md`
    §10 item 3. Status: open.
45. **Which signing tool for the M7 container?** Options: (a) SPSDK; (b) CST
    4.0.1; (c) CST 3.1.0 as the SPEC names it. Recommendation: (a), with the
    HSM custody model (AN14471 Rev. 1.0) checked against SPSDK. Source:
    `docs/boot-container/m7-load-path-survey.md` §10 item 4. Status: open.
46. **How is the M7 container protected against rollback?** Options: (a) a
    fuse version on the first container; (b) a SW version plus a check that
    runs before the M7 executes; (c) the default version, leaving the M7
    unprotected. Recommendation: none until an enforcing mechanism is
    confirmed. Source: `docs/boot-container/m7-load-path-survey.md` §10
    item 5. Status: open.
47. **Who owns the System Manager configuration of the M7's logical
    machine?** Options: (a) this repository's `system-manager-config` row,
    from the board's configuration file, with trusted-firmware declaring its
    needs; (b) trusted-firmware. Recommendation: (a). Source:
    `docs/boot-container/m7-load-path-survey.md` §10 item 6. Status: open.
48. **Which image format does trusted-firmware deliver for the M7?** Options:
    (a) raw binary only; (b) raw binary and an ELF with a resource table.
    Recommendation: (a), unless remoteproc is chosen (question 44). Source:
    `docs/boot-container/m7-load-path-survey.md` §10 item 7. Status: open.
49. **Which host verifier do the host tests run?** Options: (a) SPSDK
    `nxpimage ahab verify`, pinned; (b) a parser written here; (c) both.
    Recommendation: (a) to start. Source:
    `docs/boot-container/secure-boot-test-plan.md` §9 item 1. Status: open.
50. **How are the keys for tampered test images made?** Options: (a) fresh
    per run and discarded; (b) a fixed test PKI kept outside the repository;
    (c) the HSM's test partition. Recommendation: (a). Source:
    `docs/boot-container/secure-boot-test-plan.md` §9 item 2. Status: open.
51. **Where are the expected SRK hash, revoked SRKs and floor recorded for the
    policy checks?** Options: (a) a reviewed, versioned file kept apart from
    the image build; (b) the image's build configuration; (c) not until
    provisioning decides them. Recommendation: (a), with a missing file
    failing the check. Source: `docs/boot-container/secure-boot-test-plan.md`
    §9 item 3. Status: open.
52. **Are manual OEM-open board tests run before the event codes are
    confirmed?** Options: (a) yes, recording raw event words; (b) wait for the
    Security Reference Manual. Recommendation: (b) for asserting results, (a)
    as observation only. Source: `docs/boot-container/secure-boot-test-plan.md`
    §9 item 4. Status: open.
53. **Request the Security Reference Manual and reference manual under
    NDA?** Options: (a) yes; (b) no. Recommendation: (a). IMX95RM is
    held. Source: `docs/boot-container/secure-boot-test-plan.md` §9 item 5.
    Status: open.
54. **Do the tests target AHAB container v2 only, or v1 too?** Options: (a)
    v2 only; (b) both. Recommendation: (a) if the board carries B0 or later.
    Source: `docs/boot-container/secure-boot-test-plan.md` §9 item 6.
    Status: open.
55. **Classic SRK key type?** Options: (a) ECC P-384 with SHA-384; (b) ECC
    P-521; (c) RSA-4096 (PSS). Recommendation: (a). Source:
    `docs/boot-container/signing-pki-survey.md` §8 item 1. Status: open.
56. **PQC SRK table?** Options: (a) a second PQC table and double signing
    from the start; (b) classic now, PQC once revision and algorithm are
    confirmed; (c) classic only. Recommendation: (b). Source:
    `docs/boot-container/signing-pki-survey.md` §8 item 2. Status: open.
57. **SGKs and where the SRKs live?** Options: (a) CA-flagged SRKs kept
    offline, four SGKs online in go-xkms; (b) all SRKs in go-xkms, no SGKs;
    (c) SRKs and SGKs both in go-xkms. Recommendation: (a). Source:
    `docs/boot-container/signing-pki-survey.md` §8 item 3. Status: open.
58. **Signing tool for the PKI?** Options: (a) SPSDK with a signature
    provider into go-xkms; (b) CST's HSM back end over PKCS#11; (c) both.
    Recommendation: none. Source: `docs/boot-container/signing-pki-survey.md`
    §8 item 4. Status: open.
59. **Who owns AHAB signing support in go-xkms?** Options: (a) a go-xkms
    issue for an AHAB signing profile; (b) go-xkms's PKCS#11 module
    unchanged. Recommendation: (b) for a classic table, (a) only with a PQC
    table. Source: `docs/boot-container/signing-pki-survey.md` §8 item 5.
    Status: open.
60. **How is a test-PKI image kept out of production?** Options: (a) naming,
    a committed deny-list of test SRK hashes and a build check; (b) naming
    only. Recommendation: (a). Source:
    `docs/boot-container/signing-pki-survey.md` §8 item 6. Status: open.
61. **Where is the production SRK hash recorded for the build check?**
    Options: (a) committed here (it is public); (b) supplied by go-xkms at
    build time. Recommendation: (a). Source:
    `docs/boot-container/signing-pki-survey.md` §8 item 7. Status: open.
62. **Which tool signs the boot container?** Options: (a) CST 3.1.0; (b)
    SPSDK `nxpimage`, pinned; (c) SPSDK signs and CST cross-checks a sample.
    Recommendation: (b). Source: `docs/boot-container/signing-tool-options.md`
    §Questions for the owner, item 1. Status: open.
63. **Which SRK algorithm?** Options: (a) ECDSA P-384; (b) hybrid or PQC
    (ML-DSA); (c) RSA-PSS. Recommendation: (a), revisiting (b) once the HSM
    path supports ML-DSA. Source: `docs/boot-container/signing-tool-options.md`
    §Questions for the owner, item 2. Status: open.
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
    §Questions for the owner, item 4. Status: open.
66. **A0/A1 (container v1) or B0 (container v2) silicon?** No recommendation;
    the answer picks the container version and SRK hash fuse group. Source:
    `docs/boot-container/signing-tool-options.md` §Questions for the owner,
    item 5. Status: open.
67. **What happens to the `CST_PATH` plumbing if SPSDK is chosen?** Options:
    (a) keep it as an optional path; (b) remove it later. Recommendation: (a)
    until questions 62 and 66 are answered. Source:
    `docs/boot-container/signing-tool-options.md` §Questions for the owner,
    item 6. Status: open.
68. **Obtain the Security Reference Manual and reference manual to settle the
    SRK hash digest, fuse map and version field?** Options: (a) request them
    under NDA; (b) rely on SPSDK's device database. Recommendation: (a).
    IMX95RM is held; the fuse words need the Security Reference
    Manual. Source: `docs/boot-container/signing-tool-options.md` §Questions
    for the owner, item 7. Status: open.
69. **Which method authenticates the kernel?** Options: (a) an AHAB OS
    container checked by the enclave; (b) a signed FIT with signed
    configurations, key in U-Boot's control DTB; (c) both; (d) UEFI secure
    boot. Recommendation: (b), anchored by AHAB through U-Boot, with the
    kernel command line taken only from authenticated data; the U-Boot
    mechanism that enforces that is unconfirmed. Source:
    `docs/boot-container/uboot-auth-survey.md` §8 item 1. Status: open.
70. **Is there a stored U-Boot environment on a closed device?** Options: (a)
    none (`ENV_IS_NOWHERE`); (b) stored, with a short writeable list; (c)
    stored and unrestricted. Recommendation: (a), unless the update design
    needs a variable, then (b). Source:
    `docs/boot-container/uboot-auth-survey.md` §8 item 2. Status: open.
71. **Is there a U-Boot prompt on a closed device?** Options: (a) no command
    line (`CMDLINE` off); (b) command line kept with the countdown disabled;
    (c) a prompt behind a hashed stop string; (d) an open prompt.
    Recommendation: (a); (b) only as an interim build in which every failure
    path halts or resets. Whatever is chosen is checked on the closed build:
    no prompt on a key press, unreadable media, a missing or bad image, or a
    bad environment, and no tampered kernel command line accepted. Source:
    `docs/boot-container/uboot-auth-survey.md` §8 item 3. Status: open.
72. **Which boot paths stay in the closed U-Boot build?** Options: (a) one
    path only, with recovery, download, fuse, life-cycle, memory and `go`
    commands removed; (b) keep a USB recovery path in U-Boot; (c) the EVK's
    defaults. Recommendation: (a), recovery through the boot ROM's serial
    download (IMX95RM §13.3.4, §13.16.1). Source:
    `docs/boot-container/uboot-auth-survey.md` §8 item 4. Status: open.
73. **Which AHAB signing tool and version does the SPEC name?** Options: (a)
    CST 3.1.0, as today; (b) CST 4.0.1; (c) SPSDK. Recommendation: (c); the
    SPEC text is the owner's to change. Source:
    `docs/boot-container/uboot-auth-survey.md` §8 item 5. Status: open.
74. **Where is the boundary between the boot container and the platform
    image?** Options: (a) this row owns the method, U-Boot options and trusted
    key, the platform image owns the signed artefact and what Linux checks;
    (b) this row also builds and signs the kernel artefact; (c) the platform
    image also chooses the method. Recommendation: (a). Source:
    `docs/boot-container/uboot-auth-survey.md` §8 item 6. Status: open.
75. **Is post-quantum (hybrid) signing in scope for the next stage?**
    Options: (a) classic ECC only; (b) hybrid ECC and ML-DSA for AHAB
    containers; (c) decide later. Recommendation: (c). Source:
    `docs/boot-container/uboot-auth-survey.md` §8 item 7. Status: open.

## oem-key-provisioning

76. **Which silicon revision is on the board?** Options: (a) read it with a
    read-only command (`nxpele get-info` or the U-Boot banner); (b) ask NXP.
    Recommendation: (a) before any other step; the SRK hash width depends on
    it. Source: `docs/oem-key-provisioning/fuse-map-survey.md` §7 item 1.
    Status: open.
77. **Which tool programs the fuses?** Options: (a) U-Boot `fuse prog` and
    the `ahab_*` commands; (b) SPSDK `nxpele` with its per-revision fuse map.
    Recommendation: (b), decided with the signing tool (question 62). Source:
    `docs/oem-key-provisioning/fuse-map-survey.md` §7 item 2. Status: open.
78. **On B0, is the PQC SRK hash programmed?** Options: (a) yes, with a PQC
    SRK table; (b) no, left blank. Recommendation: none until the Security
    Reference Manual is read. Source:
    `docs/oem-key-provisioning/fuse-map-survey.md` §7 item 3. Status: open.
79. **Are the SRK hash and other lock fields set?** Options: (a) set after
    verification; (b) rely on the close. Recommendation: defer until the
    Security Reference Manual is read. Source:
    `docs/oem-key-provisioning/fuse-map-survey.md` §7 item 4. Status: open.
80. **What is the debug policy?** Options: (a) debug left open on development
    boards; (b) disabled per domain; (c) disabled globally. Recommendation:
    (a) on development boards; (b) or (c) for production once authenticated
    debug (AN14579 Rev. 1.0) is studied. Source:
    `docs/oem-key-provisioning/fuse-map-survey.md` §7 item 5. Status: open.
81. **Boot from pins or from fuses?** Options: (a) keep the boot pins; (b)
    burn the boot configuration fuses (IMX95RM §13.3.3, §13.14).
    Recommendation: (a) on development boards; burning is a fuse write that
    needs owner approval. Source:
    `docs/oem-key-provisioning/fuse-map-survey.md` §7 item 6. Status: open.
82. **Is OEM locked ever used?** Options: (a) stay OEM open; (b) OEM closed;
    (c) OEM locked. The SPEC row closes the life cycle only at the
    provisioning station, never on a development board; whether OEM locked
    is ever used is open. Recommendation: not (c) until a source explains
    what it adds and removes. Source:
    `docs/oem-key-provisioning/fuse-map-survey.md` §7 item 7. Status: open.
83. **What is the anti-rollback commit policy?** Options: (a) no commit
    during development; (b) commit OEM versions at each release; (c) also
    commit the NXP firmware version. Recommendation: (a) now, and a written
    version policy before the first release. Source:
    `docs/oem-key-provisioning/fuse-map-survey.md` §7 item 8. Status: open.
84. **Which transport does the provisioning station use?** The SPEC row puts
    provisioning at the provisioning station; the original options were (a)
    the bench over the U-Boot console and (b) a factory station. Open: the
    station's transport (question 89). Source:
    `docs/oem-key-provisioning/fuse-map-survey.md` §7 item 9. Status: open.
85. **Is a spare board used for the first close?** Options: (a) yes; (b) no.
    Recommendation: (a), since a failed close may leave a board that cannot
    be recovered. The SPEC row allows no close on a development board, so
    this concerns the first station close. Source:
    `docs/oem-key-provisioning/fuse-map-survey.md` §7 item 10. Status: open.
86. **Which provisioning path for the OEM keys?** Options: (a) the enclave's
    own key exchange and key import, driven by a station under go-xkms
    custody; (b) EdgeLock 2GO; (c) both, 2GO for device credentials and (a)
    for OEM keys. No recommendation given. Source:
    `docs/oem-key-provisioning/key-ceremony-survey.md` §8 item 1.
    Status: open.
87. **Where do the ECDH, key derivation and wrap run?** Options: (a) inside
    go-xkms custody, only the wrapped blob returned; (b) in SPSDK on an
    offline station, keys in memory only; (c) in SPSDK with the keys in
    files. No recommendation given. Source:
    `docs/oem-key-provisioning/key-ceremony-survey.md` §8 item 2.
    Status: open.
88. **Are the derived import keys salted with the device SRK hash?** Options:
    (a) zero salt; (b) SRK hash salt. No recommendation given. Source:
    `docs/oem-key-provisioning/key-ceremony-survey.md` §8 item 3.
    Status: open.
89. **How does the station reach the enclave?** Options: (a) `nxpele` over
    U-Boot fastboot; (b) `nxpele` over the U-Boot serial console; (c) an
    on-device application given the signed message and blob. No
    recommendation given. Source:
    `docs/oem-key-provisioning/key-ceremony-survey.md` §8 item 4.
    Status: open.
90. **When in the station session is the life cycle closed?** Options: (a)
    straight after the pre-close checklist; (b) later, as a separate step;
    (c) never on development boards. The SPEC row already rules out a close
    on development boards; the timing at the station is open. Source:
    `docs/oem-key-provisioning/key-ceremony-survey.md` §8 item 5.
    Status: open.
91. **Who is present at a key ceremony?** Options: (a) one operator; (b) two
    people under dual control plus a witness who signs the log; (c) a
    scheduled ceremony with published agendas and named roles. No
    recommendation given. Source:
    `docs/oem-key-provisioning/key-ceremony-survey.md` §8 item 6.
    Status: open.
92. **What does a ceremony record, and where is it kept?** Options: (a) the
    per-device record, kept by the station; (b) (a) plus a ceremony log
    signed by those present, kept with go-xkms's audit log; (c) no formal
    record. No recommendation given. Source:
    `docs/oem-key-provisioning/key-ceremony-survey.md` §8 item 7.
    Status: open.
93. **Which life-cycle attribute do imported keys carry?** Options: (a)
    closed only; (b) open and closed; (c) closed and locked. No
    recommendation given. Source:
    `docs/oem-key-provisioning/key-ceremony-survey.md` §8 item 8.
    Status: open.
94. **Where does provisioning run, given power control?** The SPEC row puts it
    at the provisioning station; open is how the station controls the supply
    during the SRK hash writes and the close. Source:
    `docs/oem-key-provisioning/provisioning-failure-survey.md` §7 item 1.
    Status: open.
95. **Is the close in the same station session or a later one?** Options: (a)
    the same session, after the pre-close gate passes after the last reset;
    (b) a later session, after burn-in. Recommendation: (a), with the owner's
    approval of each close. Source:
    `docs/oem-key-provisioning/provisioning-failure-survey.md` §7 item 2.
    Status: open.
96. **Is a key imported before or after the close?** Options: (a) before, in
    OEM open; (b) after, in OEM closed; (c) the KEK before, operational keys
    after. Recommendation: none until the import application note and the
    Security Reference Manual are read. Source:
    `docs/oem-key-provisioning/provisioning-failure-survey.md` §7 item 3.
    Status: open.
97. **What happens to a part found in an unexpected state?** Options: (a)
    scrap and record; (b) keep as a marked engineering sample, never closed;
    (c) retry. Recommendation: (b). Source:
    `docs/oem-key-provisioning/provisioning-failure-survey.md` §7 item 4.
    Status: open.
98. **Obtain the non-public manuals for the fuse lock rules and an
    interrupted close?** Options: (a) yes, into the private reference store;
    (b) no. Recommendation: (a). IMX95RM is held (§5.1.1, §5.3); the
    security fuse words need the Security Reference Manual. Source:
    `docs/oem-key-provisioning/provisioning-failure-survey.md` §7 item 5.
    Status: open.
99. **How many monotonic-counter bits may provisioning spend per device?**
    Options: (a) one strict operation per key group, retries limited by the
    station, failing closed on any counter warning; (b) no limit.
    Recommendation: (a). Source:
    `docs/oem-key-provisioning/provisioning-failure-survey.md` §7 item 6.
    Status: open.
100. **Is uuu taken through SPSDK's `libuuu` or as a standalone binary?**
     SPSDK at the existing pin is the provisioning host's tool. Options: (a)
     SPSDK only, uuu through `libuuu` and `nxpuuu`; (b) SPSDK plus the
     standalone uuu; (c) standalone uuu plus a separate `nxpele`.
     Recommendation: (a). Source:
     `docs/oem-key-provisioning/provisioning-host-survey.md` §8 item 1.
     Status: open.
101. **If a standalone uuu is needed, how is it taken?** Options: (a) the
     release binary pinned by SHA-256; (b) built from the pinned source
     archive in the devcontainer. Recommendation: (b). Source:
     `docs/oem-key-provisioning/provisioning-host-survey.md` §8 item 2.
     Status: open.
102. **Is blhost in scope?** Options: (a) drop it from the i.MX 95 flow; (b)
     keep it listed. Recommendation: (a) (IMX95RM §13.3.4, §13.16.1). Source:
     `docs/oem-key-provisioning/provisioning-host-survey.md` §8 item 3.
     Status: open.
103. **Where is the OEM key wrapped for the enclave?** Options: (a) a new
     go-xkms row producing the import blob inside go-xkms custody, after
     checking the enclave's key-agreement public key; (b) a generic go-xkms
     export reshaped on the host. Recommendation: (a). Source:
     `docs/oem-key-provisioning/provisioning-host-survey.md` §8 item 4.
     Status: open.
104. **What identity does the provisioning host present to go-xkms?**
     Options: (a) a device-onboarding permission; (b) a dedicated
     provisioning-station service account. No recommendation. Source:
     `docs/oem-key-provisioning/provisioning-host-survey.md` §8 item 5.
     Status: open.
105. **How strict is the tool pin check?** Options: (a) hashes only; (b)
     hashes plus package provenance checked against the publisher.
     Recommendation: (b). Source:
     `docs/oem-key-provisioning/provisioning-host-survey.md` §8 item 6.
     Status: open.
106. **Is SPSDK 3.13.0 a floor as well as the pin?** Options: (a) 3.13.0;
     (b) an earlier release the owner has validated. Recommendation: (a).
     Source: `docs/oem-key-provisioning/provisioning-host-survey.md` §8
     item 7. Status: open.
107. **Which device identifier keys the provisioning record?** Options: (a)
     the enclave-reported SoC UID; (b) the Linux SoC serial; (c) a board
     serial with the UID secondary. Recommendation: (a), with the board
     serial alongside. Source:
     `docs/oem-key-provisioning/provisioning-records-survey.md` §8 item 1.
     Status: open.
108. **Does the record carry device-signed evidence?** Options: (a) station
     signature only; (b) plus an enclave attestation over life cycle,
     firmware version and public keys. Recommendation: (b), once the
     attestation fields are confirmed. Source:
     `docs/oem-key-provisioning/provisioning-records-survey.md` §8 item 2.
     Status: open.
109. **Are wrapped key blobs retained anywhere?** Options: (a) never, the
     record holds a hash; (b) in go-xkms custody for recovery; (c) in the
     record. Recommendation: (a) or (b), never (c). Source:
     `docs/oem-key-provisioning/provisioning-records-survey.md` §8 item 3.
     Status: open.
110. **Are the SRK fuse lock state and the before and after life cycle
     mandatory record fields?** Options: (a) yes; (b) optional.
     Recommendation: (a). Source:
     `docs/oem-key-provisioning/provisioning-records-survey.md` §8 item 4.
     Status: open.
111. **How is the record protected after it leaves the station?** Options:
     (a) station signature only; (b) plus an RFC 3161 time-stamp; (c) plus
     an append-only transparency log. Recommendation: (c) if
     go-trusted-platform already runs a log, else (b). Source:
     `docs/oem-key-provisioning/provisioning-records-survey.md` §8 item 5.
     Status: open.
112. **Which envelope format for the record?** Options: (a) COSE_Sign1 over
     CBOR; (b) JWS over JSON; (c) whatever go-trusted-platform's registry
     uses. Recommendation: (c). Source:
     `docs/oem-key-provisioning/provisioning-records-survey.md` §8 item 6.
     Status: open.
113. **Who owns record retention and access?** Options: (a)
     go-trusted-platform's registry, this repository proposing the station
     schema only; (b) a separate manufacturing archive. Recommendation: (a);
     the retention period is the owner's. Source:
     `docs/oem-key-provisioning/provisioning-records-survey.md` §8 item 7.
     Status: open.
114. **Is EdgeLock 2GO in scope for the i.MX 95?** Options: (a) yes,
     investigate with NXP; (b) no, the OEM's own station only. No
     recommendation. Source:
     `docs/oem-key-provisioning/provisioning-records-survey.md` §8 item 8.
     Status: open.
115. **Which tool drives the one-time provisioning steps?** Options: (a)
     SPSDK `nxpele` on a host through U-Boot; (b) an on-device program on
     the secure enclave library; (c) an OP-TEE trusted application. No
     recommendation given. Source:
     `docs/oem-key-provisioning/public-flow-survey.md` §Questions for the
     owner, item 1. Status: open.
116. **Which key-exchange path?** Options: (a) the OEM's own signed key
     exchange request, the OEM side held in go-xkms custody; (b) EdgeLock
     2GO. No recommendation given. Source:
     `docs/oem-key-provisioning/public-flow-survey.md` §Questions for the
     owner, item 2. Status: open.
117. **Is there field re-provisioning as well as the station?** Options: (a)
     factory station only; (b) in the field from go-trusted-platform's
     control plane; (c) one-time steps at the factory, re-provisioning in
     the field. No recommendation given. Source:
     `docs/oem-key-provisioning/public-flow-survey.md` §Questions for the
     owner, item 3. Status: open.
118. **When is the life cycle closed, and is OEM locked ever used?** Options:
     (a) close at the factory once a signed image boots in OEM open with no
     enclave events; (b) close at enrolment; (c) also move to OEM locked.
     No recommendation given. Source:
     `docs/oem-key-provisioning/public-flow-survey.md` §Questions for the
     owner, item 4. Status: open.
119. **When is the OEM firmware version committed to fuses?** Options: (a)
     at every release; (b) only at security-relevant releases; (c) never.
     No recommendation given. Source:
     `docs/oem-key-provisioning/public-flow-survey.md` §Questions for the
     owner, item 5. Status: open.
120. **Is an enclave key store on the Linux file system acceptable?**
     Options: (a) yes, on a protected partition; (b) no persistent OEM keys
     in the enclave key store, re-imported each boot from go-xkms (depends on
     an unconfirmed wrapped-key import service). No recommendation given.
     Source: `docs/oem-key-provisioning/public-flow-survey.md` §Questions for
     the owner, item 6. Status: open.
121. **Which silicon revision is the board in the kit, A0 or B0?**
     Recommendation: record it in [references/](references/README.md) before
     any provisioning design. Source:
     `docs/oem-key-provisioning/public-flow-survey.md` §Questions for the
     owner, item 7. Status: open.
122. **Can the import and key exchange application notes be cited
     publicly, and are the missing manuals added to the references?**
     Recommendation: confirm and add them. IMX95RM and RM00284
     Rev. 4.5 are listed; the Security Reference Manual is missing. Source:
     `docs/oem-key-provisioning/public-flow-survey.md` §Questions for the
     owner, item 8. Status: open.

## platform-image

123. **Production boot medium?** Options: (a) the eMMC boot partition
     `boot0`, the SPEC default; (b) microSD; (c) FlexSPI NOR. No
     recommendation given. Source: `docs/platform-image/boot-media-survey.md`
     §6 item 1. Status: open.
124. **Which tool builds `flash.bin`?** Options: (a) `imx-mkimage` through
     `meta-imx`; (b) mainline U-Boot's own build. No recommendation given.
     Source: `docs/platform-image/boot-media-survey.md` §6 item 2.
     Status: open.
125. **Which `flash.bin` target?** Options: (a) `flash_all` (System Manager,
     M7 in TCM, A55); (b) `flash_all_ddr` (M7 in DDR); (c) `flash_a55`,
     the M7 started later. No recommendation given; see question 42.
     Source: `docs/platform-image/boot-media-survey.md` §6 item 3.
     Status: open.
126. **Is there a redundant boot copy?** Options: (a) one `flash.bin` in
     `boot0`; (b) a second copy in `boot1`, switched during updates; (c) one
     copy, with USB serial download for recovery. No recommendation given;
     see question 10. Source: `docs/platform-image/boot-media-survey.md` §6
     item 4. Status: open.
127. **Is the anti-rollback version set in the TF-A and U-Boot container?**
     Options: (a) from the release version; (b) left unset for now. No
     recommendation given. Source: `docs/platform-image/boot-media-survey.md`
     §6 item 5. Status: open.
128. **Which factory flashing tool?** Options: (a) `uuu` pinned to a tag;
     (b) `dd` of the disk image to removable media and the eMMC written from
     a running system; (c) U-Boot fastboot driven by a project script. No
     recommendation given. Source: `docs/platform-image/boot-media-survey.md`
     §6 item 6. Status: open.
129. **What U-Boot environment does the image keep?** Options: (a) NXP's
     writable environment in MMC; (b) moved elsewhere; (c) no writable
     environment in production. No recommendation given; see question 70.
     Source: `docs/platform-image/boot-media-survey.md` §6 item 7.
     Status: open.
130. **How are the board manual and reference manual made available?**
     Options: (a) the private vendor reference store; (b) a reachable copy;
     (c) accept the gaps. UM12527 Rev. 1.0 and IMX95RM are
     held. No recommendation given. Source:
     `docs/platform-image/boot-media-survey.md` §6 item 8. Status: open.
131. **Which build system builds the platform image?** Options: (a) Yocto
     with NXP `meta-imx`; (b) Yocto with `meta-freescale` and an own machine;
     (c) Buildroot; (d) a Debian root filesystem with a separate kernel and
     boot chain. No recommendation given. Source:
     `docs/platform-image/build-system-options.md` §11 item 1. Status: open.
132. **Which BSP release is the baseline, and how is it pinned?** Options:
     (a) NXP's release manifest with every layer pinned to its commits; (b)
     the `meta-imx` release tag with own pins for the other layers; (c)
     follow the newest NXP release each quarter. No recommendation given.
     Source: `docs/platform-image/build-system-options.md` §11 item 2.
     Status: open.
133. **Which distribution configuration?** Options: (a) an NXP `fsl-imx-*`
     distribution as is; (b) an own headless, hardened configuration derived
     from one; (c) `poky`. No recommendation given. Source:
     `docs/platform-image/build-system-options.md` §11 item 3. Status: open.
134. **Where is the AHAB container signed?** Options: (a) inside the build;
     (b) a separate signing step after the build, using HSM-held keys. No
     recommendation given. Source:
     `docs/platform-image/build-system-options.md` §11 item 4. Status: open.
135. **What is the A55's measured-boot and attestation root?** Options: (a) a
     discrete TPM; (b) a firmware TPM under OP-TEE; (c) evidence rooted in the
     enclave or the SE051, with go-trusted-platform extended to accept it. No
     recommendation given. Source:
     `docs/platform-image/build-system-options.md` §11 item 5. Status: open.
136. **What reproducibility bar must the image meet?** Options: (a)
     bit-for-bit from pinned inputs, checked in CI; (b) pinned inputs only.
     No recommendation given; see question 150. Source:
     `docs/platform-image/build-system-options.md` §11 item 6. Status: open.
137. **Where do image builds run, and what may CI publish?** Options: (a)
     self-hosted runners with a persistent cache, images and caches private;
     (b) hosted runners with no persistent cache. No recommendation given.
     Source: `docs/platform-image/build-system-options.md` §11 item 7.
     Status: open.
138. **How is xkmsd built into the image?** Options: (a) from source in a
     recipe pinned to a go-xkms release tag; (b) a prebuilt, signed release
     binary. No recommendation given. Source:
     `docs/platform-image/build-system-options.md` §11 item 8. Status: open.
139. **Kernel and U-Boot from NXP's forks or mainline?** Options: (a) NXP's
     `linux-imx` and `uboot-imx` at the BSP tag; (b) mainline releases that
     carry the board. No recommendation given. Source:
     `docs/platform-image/build-system-options.md` §11 item 9. Status: open.
140. **Which kernel hardening baseline?** Options: (a) NXP's defconfig as is;
     (b) plus upstream hardening fragments; (c) (b) plus the rest of the KSPP
     low-cost options in a project fragment. Recommendation: (c), confirmed
     with a real cross build. Source: `docs/platform-image/hardening-survey.md`
     §10 item 1. Status: open.
141. **Kernel modules?** Options: (a) unsigned; (b) forced signatures and only
     the drivers the board uses; (c) no modules. Recommendation: (b). Source:
     `docs/platform-image/hardening-survey.md` §10 item 2. Status: open.
142. **Which module signing key?** Options: (a) a per-build key discarded
     after signing (which defeats reproducibility); (b) a long-lived project
     key held offline, its certificate a pinned build input, signing as a
     separate step. Recommendation: (b), if the separate signing step proves
     possible. Source: `docs/platform-image/hardening-survey.md` §10 item 3.
     Status: open.
143. **Kernel lockdown mode?** Options: (a) none; (b) integrity; (c)
     confidentiality, early. Recommendation: (c) for production, with a
     separate debug image. Source: `docs/platform-image/hardening-survey.md`
     §10 item 4. Status: open.
144. **`/dev/mem`, `/dev/port`, kexec, SysRq and oops behaviour?** Options:
     (a) NXP's defaults; (b) all disabled or restricted, panic on oops.
     Recommendation: (b). Source: `docs/platform-image/hardening-survey.md`
     §10 item 5. Status: open.
145. **Are the machine-dependent hardening points re-checked against the
     board's machine file?** Recommendation: re-read the machine file before
     the first hardened build and keep those points unverified until then.
     Source: `docs/platform-image/hardening-survey.md` §10 item 6.
     Status: open.
146. **Which userspace image?** Options: (a) an NXP minimal distro image; (b)
     a project image from `core-image-minimal` with a separate debug image.
     Recommendation: (b). Source: `docs/platform-image/hardening-survey.md`
     §10 item 7. Status: open.
147. **How is xkmsd confined?** Options: (a) systemd sandboxing only; (b)
     plus Landlock and Yama; (c) plus SELinux or AppArmor. Recommendation:
     (b) now, (c) decided once xkmsd's device and network needs are stated.
     Source: `docs/platform-image/hardening-survey.md` §10 item 8.
     Status: open.
148. **SELinux or AppArmor, if question 147 takes (c)?** No recommendation.
     Source: `docs/platform-image/hardening-survey.md` §10 item 9.
     Status: open.
149. **Which build system, from the reproducibility side?** Options: (a)
     Yocto on NXP's release manifest; (b) Buildroot with own board support;
     (c) something else, studied first. No recommendation given; see
     question 131. Source: `docs/platform-image/reproducible-build-survey.md`
     §Questions for the owner, item 1. Status: open.
150. **How much reproducibility is promised?** Options: (a) bit-for-bit for
     the whole release including the unsigned boot container; (b) root
     filesystem and kernel only, the boot container pinned by digest; (c)
     none for now. No recommendation given. Source:
     `docs/platform-image/reproducible-build-survey.md` §Questions for the
     owner, item 2. Status: open.
151. **How are NXP's inputs pinned?** Options: (a) NXP's manifest as is; (b)
     an own copy with every project pinned by commit. No recommendation
     given. Source: `docs/platform-image/reproducible-build-survey.md`
     §Questions for the owner, item 3. Status: open.
152. **May a patch fix the System Manager's build date and time?** Options:
     (a) yes, derived from `SOURCE_DATE_EPOCH` and offered upstream; (b) no,
     the binary is a pinned input kept by digest. No recommendation given.
     Source: `docs/platform-image/reproducible-build-survey.md` §Questions for
     the owner, item 4. Status: open.
153. **Which SBOM format is published?** Options: (a) Yocto's default SPDX 3
     with NXP's BSP SBOM beside it; (b) SPDX 2.3 only; (c) CycloneDX. No
     recommendation given. Source:
     `docs/platform-image/reproducible-build-survey.md` §Questions for the
     owner, item 5. Status: open.
154. **What does the SBOM record?** Options: (a) kernel config, compiled
     sources, supplier and CI fields; (b) kernel config and supplier only. No
     recommendation given. Source:
     `docs/platform-image/reproducible-build-survey.md` §Questions for the
     owner, item 6. Status: open.
155. **Is the SBOM attested with the image?** Options: (a) yes, signed and
     tied to the attested image digest; (b) a release artefact only. No
     recommendation given. Source:
     `docs/platform-image/reproducible-build-survey.md` §Questions for the
     owner, item 7. Status: open.
156. **Is vulnerability checking a release gate?** Options: (a) yes, fail on
     untriaged findings; (b) report only. No recommendation given. Source:
     `docs/platform-image/reproducible-build-survey.md` §Questions for the
     owner, item 8. Status: open.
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
     item 4. Status: open.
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
     item 1. Status: open.
165. **Which boot image layout?** Options: (a) mkimage's System Manager,
     M7 and A55 set in one authenticated image; (b) `flash_singleboot`; (c)
     containers built with SPSDK configuration. No recommendation. Source:
     `docs/platform-image/verified-boot-survey.md` §5 item 2. Status: open.
166. **TF-A and U-Boot sources?** Options: (a) NXP's forks at a pinned tag;
     (b) upstream; (c) NXP first, upstream once the board is complete there.
     Recommendation: (c). Source: `docs/platform-image/verified-boot-survey.md`
     §5 item 3. Status: open.
167. **How is the kernel verified?** Options: (a) an AHAB OS container; (b)
     a signed FIT, key in U-Boot's authenticated device tree; (c) both.
     Recommendation: (b); see question 69. Source:
     `docs/platform-image/verified-boot-survey.md` §5 item 4. Status: open.
168. **How is root filesystem integrity checked?** Options: (a) dm-verity on
     a read-only partition, root hash in the signed FIT; (b) the root
     filesystem inside the FIT; (c) dm-verity with a kernel root-hash
     signature; (d) none at boot, IMA at run time. Recommendation: (a).
     Source: `docs/platform-image/verified-boot-survey.md` §5 item 5.
     Status: open.
169. **How is U-Boot locked down in the product image?** Options: (a) a
     product configuration with AHAB boot, FIT signature checks, a fixed
     environment and no download, fuse or write commands, beside the
     development one; (b) NXP's configuration, protected by AHAB only.
     Recommendation: (a); see questions 70 to 72. Source:
     `docs/platform-image/verified-boot-survey.md` §5 item 6. Status: open.
170. **SRK algorithm?** Options: (a) ECDSA P-384 only; (b) hybrid ECDSA and
     ML-DSA with both hash regions fused; (c) RSA. No recommendation. Source:
     `docs/platform-image/verified-boot-survey.md` §5 item 7. Status: open.
171. **Subordinate signing keys?** Options: (a) every container signed by an
     HSM-held SRK; (b) SRK offline, an SGK for routine signing. No
     recommendation. Source: `docs/platform-image/verified-boot-survey.md` §5
     item 8. Status: open.
172. **Anti-rollback policy?** Options: (a) raise the fuse version every
     release; (b) only on security fixes, `sw_version` otherwise; (c) leave
     it at 0 until the fuse map is known. Recommendation: (c) now, then (b),
     plus a kernel and root filesystem rollback rule. Source:
     `docs/platform-image/verified-boot-survey.md` §5 item 9. Status: open.
173. **Who decides the enclave detector flags in the container?** Options:
     (a) the `hsm-self-defence` row; (b) NXP's defaults in the platform
     image. Recommendation: (a). Source:
     `docs/platform-image/verified-boot-survey.md` §5 item 10. Status: open.

## secure-key-handling

174. **Which classical signing algorithm for enclave-held device keys?**
     Options: (a) ECDSA P-256; (b) ECDSA P-384; (c) Ed25519. Recommendation:
     (b), falling back to (a) if the firmware rejects P-384. Source:
     `docs/secure-key-handling/algorithm-support-survey.md` §8 item 1.
     Status: open.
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
     Status: open.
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
     item 5. Status: open.
179. **Which integrity primitive replaces HMAC?** Options: (a) AES-256-GCM;
     (b) AES-CMAC; (c) HMAC computed outside the enclave. Recommendation: (a),
     to be confirmed on the board. Source:
     `docs/secure-key-handling/algorithm-support-survey.md` §8 item 6.
     Status: open.
180. **Is the OEM key import a different enclave service from the
     unsupported HSM key import?** Options: (a) the owner confirms from
     RM00284 Rev. 4.5 that it is; (b) the provisioning row is revised to
     generate keys in the enclave only. No recommendation. Source:
     `docs/secure-key-handling/algorithm-support-survey.md` §8 item 7.
     Status: open.
181. **Is a certification claim made for the device's keys?** Options: (a)
     none; (b) a certified module for the keys that need one; (c) ask NXP
     about plans. Recommendation: (a) now. Source:
     `docs/secure-key-handling/algorithm-support-survey.md` §8 item 8.
     Status: open.
182. **Which audit design does the board use?** Options: the designs A,
     A+C, A+B(+C), D and E of the source. Recommendation: A now, B later, C
     only with an atomic commit of the head; not E alone. Source:
     `docs/secure-key-handling/audit-trail-survey.md` §9 item 1.
     Status: open.
183. **Where does the audit logger run?** Options: (a) A55 Linux, in the
     daemon holding the HSM session; (b) the M7; (c) an OP-TEE trusted
     application. Recommendation: the component that holds the HSM session.
     Source: `docs/secure-key-handling/audit-trail-survey.md` §9 item 2.
     Status: open.
184. **How does the audit trail leave the board?** Options: (a) the verifier
     pulls with a nonce; (b) the board pushes after each signing; (c) both.
     Recommendation: (c). Source:
     `docs/secure-key-handling/audit-trail-survey.md` §9 item 3. Status: open.
185. **What does a signing record hold about the request?** Options: (a) the
     signed digest; (b) a hash of it; (c) only the request identifier.
     Recommendation: (b) plus the identifier when given. Source:
     `docs/secure-key-handling/audit-trail-survey.md` §9 item 4. Status: open.
186. **What happens when the trail cannot be written?** Options: (a) refuse
     to sign; (b) sign and raise an alarm. Recommendation: (a). Source:
     `docs/secure-key-handling/audit-trail-survey.md` §9 item 5. Status: open.
187. **Is a separate enclave audit key acceptable?** Options: (a) a dedicated
     audit key; (b) reuse the identity or attestation key. Recommendation:
     (a). Source: `docs/secure-key-handling/audit-trail-survey.md` §9 item 6.
     Status: open.
188. **After a tamper response, does the board start a new trail under a new
     audit key, or stay out of service until re-enrolled?** No
     recommendation until the tamper behaviour is confirmed. Source:
     `docs/secure-key-handling/audit-trail-survey.md` §9 item 7.
     Status: open.
189. **Which side calls the enclave HSM API?** Options: (a) A55 Linux user
     space; (b) A55 OP-TEE; (c) the M7. No recommendation given; see
     question 197. Source: `docs/secure-key-handling/ele-hsm-api-survey.md`
     §8 item 1. The Cortex-A55 Linux side calls the HSM API; the Cortex-M7 does
     not ([SPEC.md](SPEC.md), `secure-key-handling` row). Status: answered.
190. **Which kernel carries the enclave driver?** Options: (a) NXP's
     `linux-imx` at the matching BSP branch; (b) mainline with NXP's patches;
     (c) wait for a mainline driver. No recommendation given. Source:
     `docs/secure-key-handling/ele-hsm-api-survey.md` §8 item 2.
     Status: open.
191. **Which enclave library version is pinned?** Options: (a) the current
     BSP tag with the same release's kernel; (b) track the latest BSP tag. No
     recommendation given. Source:
     `docs/secure-key-handling/ele-hsm-api-survey.md` §8 item 3.
     Status: open.
192. **Where does key-store blob storage live, and how is rollback handled?**
     Options: (a) the default directory on the root filesystem; (b) a
     dedicated partition, every update a strict operation, checked to have
     advanced the counter (RM00284 Rev. 4.5 §2.4.2); (c) what RM00284
     recommends. No recommendation given. Source:
     `docs/secure-key-handling/ele-hsm-api-survey.md` §8 item 4.
     Status: open.
193. **Which silicon revisions are targeted?** Options: (a) the board's
     confirmed revision only; (b) A1 and B1. No recommendation given.
     Source: `docs/secure-key-handling/ele-hsm-api-survey.md` §8 item 5.
     Status: open.
194. **May the Generic Crypto calls be used?** Options: (a) no; (b) yes. No
     recommendation given (RM00284 Rev. 4.5 §3.45). Source:
     `docs/secure-key-handling/ele-hsm-api-survey.md` §8 item 6.
     Status: open.
195. **Does OP-TEE keep using the enclave for its HUK and RNG beside the
     Linux caller?** Options: (a) yes; (b) no; (c) defer to the secure-world
     row. No recommendation given. Source:
     `docs/secure-key-handling/ele-hsm-api-survey.md` §8 item 7.
     Status: open.
196. **Obtain the documents that list the HSM API messages per revision and
     the messaging-unit assignment?** IMX95RM is held; the rest is
     missing. No recommendation given. Source:
     `docs/secure-key-handling/ele-hsm-api-survey.md` §8 item 8.
     Status: open.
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
     Status: open.
199. **Is the identity key permanent?** Options: (a) persistent, replaceable
     at re-enrolment; (b) permanent for the device's life. Recommendation:
     (a). Source: `docs/secure-key-handling/key-hierarchy-survey.md` §7
     item 3. Status: open.
200. **Which key life-cycle mask do production keys carry?** Options: (a)
     closed only; (b) open and closed; (c) closed-locked only.
     Recommendation: (a), with separate open-mask development keys. How
     the mask meets the pre-close check is question 303. Source:
     `docs/secure-key-handling/key-hierarchy-survey.md` §7 item 4.
     Status: open.
201. **How are key groups and strict commits laid out?** Options: (a) one
     group per role with batched strict commits; (b) one group for
     everything; (c) one group per go-xkms tenant. Recommendation: (a),
     with (c) for client signing keys if go-xkms has tenants. Source:
     `docs/secure-key-handling/key-hierarchy-survey.md` §7 item 5.
     Status: open.
202. **Where does the key store authentication nonce come from?** Options:
     (a) a constant in the signed image; (b) a value supplied at enrolment
     and kept by xkmsd; (c) none. No recommendation; go-xkms is asked.
     Source: `docs/secure-key-handling/key-hierarchy-survey.md` §7 item 6.
     Status: open.
203. **What evidence does the board present at attestation?** Options: (a)
     the enclave's device attestation only; (b) an identity-key signature
     only; (c) both, the identity public key covered by the enclave
     attestation. Recommendation: (c). Source:
     `docs/secure-key-handling/key-hierarchy-survey.md` §7 item 7.
     Status: open.
204. **Are the key store blobs backed up?** Options: (a) no, a lost store
     means re-enrolment; (b) an encrypted current-version snapshot for the
     same device, never a stale one; (c) a go-xkms backup of client keys by
     wrapped export. Recommendation: (b) conditionally, else (a). Source:
     `docs/secure-key-handling/key-hierarchy-survey.md` §7 item 8.
     Status: open.
205. **Does the V2X HSM hold any key?** Options: (a) no, the enclave only;
     (b) yes, for high-rate signing. Recommendation: (a). Source:
     `docs/secure-key-handling/key-hierarchy-survey.md` §7 item 9.
     Status: open.
206. **Do HSM sessions run in FIPS mode?** Options: (a) always; (b) for
     production keys only; (c) no. Recommendation: (a) if the part reports
     FIPS-certified. Source: `docs/secure-key-handling/key-hierarchy-survey.md`
     §7 item 10. Status: open.
207. **Which key classes need a recovery path?** Options: (a) none; (b) only
     go-xkms's keys on the board, by wrapped re-import; (c) also the device
     identity keys. No recommendation given. Source:
     `docs/secure-key-handling/key-recovery-survey.md` §7 item 1.
     Status: open.
208. **Does go-xkms hold an off-board master for the working keys it places
     on the board?** Options: (a) a master, imported wrapped; (b) generated
     on the board, lost on replacement; (c) generated on the board and
     replicated by go-xkms. No recommendation given. Source:
     `docs/secure-key-handling/key-recovery-survey.md` §7 item 2.
     Status: open.
209. **Where does the enclave key store directory live relative to image
     updates?** Options: (a) on the root filesystem, replaced with it; (b) a
     separate persistent partition; (c) bind-mounted from one. No
     recommendation given. Source:
     `docs/secure-key-handling/key-recovery-survey.md` §7 item 3.
     Status: open.
210. **Is a same-board backup of the key store files made?** Options: (a)
     no; (b) a current-version snapshot retaken after every committed update.
     No recommendation given; see question 204. Source:
     `docs/secure-key-handling/key-recovery-survey.md` §7 item 4.
     Status: open.
211. **How are the open key store facts confirmed?** Options: (a) add the
     firmware API manual and Security Reference Manual to the private
     references; (b) ask NXP support; (c) design as if sealing were not
     chip-bound. No recommendation given. Source:
     `docs/secure-key-handling/key-recovery-survey.md` §7 item 5.
     Status: open.
212. **On board replacement, who retires the old identity?** Options: (a)
     go-trusted-platform's registry on an operator action; (b) automatically
     when the new board enrols. No recommendation given. Source:
     `docs/secure-key-handling/key-recovery-survey.md` §7 item 6.
     Status: open.
213. **Is EdgeLock 2GO import in scope for key provisioning?** Options: (a)
     no, OEM key exchange and wrapped import only; (b) yes, studied
     separately. No recommendation given. Source:
     `docs/secure-key-handling/key-recovery-survey.md` §7 item 7.
     Status: open.
214. **How are the enclave counter fuse words split?** Options: (a) all to
     the enclave HSM; (b) some kept for V2X or SHE; (c) left unwritten (no
     key-store rollback protection). A one-time fuse step; no
     recommendation given. Source:
     `docs/secure-key-handling/monotonic-counter-survey.md` §7 item 1.
     Status: open.
215. **When do key-store changes use strict operations?** Options: (a) every
     change; (b) once per session after a batch; (c) (b) plus an update cap
     at key-store creation. No recommendation given. Source:
     `docs/secure-key-handling/monotonic-counter-survey.md` §7 item 2.
     Status: open.
216. **How does firmware anti-rollback work?** Options: (a) fuse version
     committed every release; (b) fuse version for security fixes only, a
     software index every release; (c) a software index only. No
     recommendation given; see question 172. Source:
     `docs/secure-key-handling/monotonic-counter-survey.md` §7 item 3.
     Status: open.
217. **Where do audit records and other application counters live?**
     Options: (a) an RPMB-backed OP-TEE object; (b) tied to a strict
     key-store update; (c) off the board, ordered by the server. No
     recommendation given. Source:
     `docs/secure-key-handling/monotonic-counter-survey.md` §7 item 4.
     Status: open.
218. **Which OP-TEE does the board run?** Options: (a) NXP's
     `imx-optee-os`; (b) upstream. No recommendation given. Source:
     `docs/secure-key-handling/monotonic-counter-survey.md` §7 item 5.
     Status: open.
219. **What happens when a board is replaced?** Options: (a) a new device,
     the old one revoked; (b) carry state over. No recommendation given.
     Source: `docs/secure-key-handling/monotonic-counter-survey.md` §7
     item 6. Status: open.
220. **Request the non-public manuals to settle the counter fuse
     questions?** Options: (a) yes, under NDA; (b) no, design for the worst
     case. No recommendation given. Source:
     `docs/secure-key-handling/monotonic-counter-survey.md` §7 item 7.
     Status: open.
221. **Where do long-term board keys get their randomness?** Options: (a) the
     enclave's own key generation; (b) Linux `getrandom(2)` then import; (c)
     the SE051; (d) a mix. Recommendation: (a). Source:
     `docs/secure-key-handling/rng-survey.md` §10 item 1. Status: open.
222. **Is the Linux enclave driver built in or a module?** Options: (a)
     built in; (b) a module. Recommendation: (a). Source:
     `docs/secure-key-handling/rng-survey.md` §10 item 2. Status: open.
223. **Does U-Boot pass an enclave-seeded KASLR seed to Linux?** Options: (a)
     enable U-Boot's enclave RNG; (b) leave the board default.
     Recommendation: (a), decided in the boot-container row. Source:
     `docs/secure-key-handling/rng-survey.md` §10 item 3. Status: open.
224. **What is OP-TEE's runtime RNG?** Options: (a) the software PRNG, its
     seed source confirmed first; (b) the enclave RNG. Recommendation: (a)
     while Linux uses the enclave hwrng. Source:
     `docs/secure-key-handling/rng-survey.md` §10 item 4. Status: open.
225. **Is a certified entropy source required?** Options: (a) a certificate
     naming this enclave, blocking release until it exists; (b) other parts'
     certificates as indicative, the gap recorded; (c) none. No
     recommendation. Source: `docs/secure-key-handling/rng-survey.md` §10
     item 5. Status: open.
226. **Does go-xkms generate secrets on the Linux side?** Options: (a) no,
     everything in the enclave; (b) yes, session or transport secrets. go-xkms
     decides; this repository states its RNG contract either way. Source:
     `docs/secure-key-handling/rng-survey.md` §10 item 6. Status: open.
227. **Ask NXP for the RNG documents?** Options: (a) request the Security
     Reference Manual and firmware release notes; (b) public sources only.
     Recommendation: (a). Source: `docs/secure-key-handling/rng-survey.md`
     §10 item 7. Status: open.
228. **Does the project use RPMB at all?** Options: (a) no; (b) as a
     rollback anchor for OP-TEE storage; (c) as OP-TEE's main store.
     Recommendation: (b) if OP-TEE holds state of its own, else (a). Source:
     `docs/secure-key-handling/rpmb-survey.md` §10 item 1. Status: open.
229. **Who writes the RPMB key, and how?** Options: (a) OP-TEE on the
     device, pinned to the eMMC CID; (b) a factory tool with the key computed
     off the device. No firm recommendation; decide with provisioning.
     Source: `docs/secure-key-handling/rpmb-survey.md` §10 item 2.
     Status: open.
230. **Is the RPMB key written before or after the close?** Options: (a)
     after; (b) before. Recommendation: (a). Source:
     `docs/secure-key-handling/rpmb-survey.md` §10 item 3. Status: open.
231. **Are the inputs to the RPMB key frozen?** Options: (a) settle the
     SE051's role, then freeze the OP-TEE options that feed the derivation;
     (b) leave them open. Recommendation: (a). Source:
     `docs/secure-key-handling/rpmb-survey.md` §10 item 4. Status: open.
232. **How do RPMB frames reach the eMMC?** Options: (a) the kernel's RPMB
     subsystem; (b) tee-supplicant; (c) also U-Boot. Recommendation: (a),
     adding (c) only if U-Boot needs rollback indexes. Source:
     `docs/secure-key-handling/rpmb-survey.md` §10 item 5. Status: open.
233. **Is any enclave state kept in RPMB?** Options: (a) no, the enclave
     counter protects its store; (b) yes, under OP-TEE. Recommendation: (a),
     if the counter is confirmed to cover the store. Source:
     `docs/secure-key-handling/rpmb-survey.md` §10 item 6. Status: open.
234. **Which OP-TEE board flavour?** OP-TEE comes from the NXP BSP on the
     A55, built here (SPEC.md, `secure-world` row). Options: (a) the EVK
     flavour with board changes; (b) a new board flavour. No recommendation.
     Source: `docs/secure-key-handling/rpmb-survey.md` §10 item 7.
     Status: open.
235. **Who owns the RPMB partition?** Options: (a) OP-TEE alone; (b) OP-TEE
     and a raw user sharing the key; (c) no owner; (d) NXP's SPL rollback
     index alone. Recommendation: (a). Source:
     `docs/secure-key-handling/rpmb-survey.md` §10 item 8. Status: open.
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
     Status: open.
242. **How does it react to a Cortex-A55 watchdog timeout?** Options: (a)
     reset the A55 machine; (b) shut it down; (c) let the M7 decide. The
     choice is written into this repository's configuration either way.
     Recommendation: (a). Source:
     `docs/system-manager-config/fault-recovery-survey.md` §10 item 2.
     Status: open.
243. **How does the M7 tamper response reach the System Manager?** Options:
     (a) a software fault whose reaction is in this repository's
     configuration; (b) direct machine and system power requests; (c) both,
     (a) as the last resort. Recommendation: (c), not yet complete: no
     reaction is named for a System Manager that is alive but does not
     service the request. Source:
     `docs/system-manager-config/fault-recovery-survey.md` §10 item 3.
     Status: open.
244. **Which system rights does the secure A55 agent keep?** Options: (a)
     keep the board file's grant; (b) notifications only, so only the M7 and
     the System Manager reset or power off the board. No recommendation;
     TF-A's needs are to be confirmed first. Source:
     `docs/system-manager-config/fault-recovery-survey.md` §10 item 4.
     Status: open.
245. **Where are reset records kept?** Options: (a) in the battery-backed
     registers only; (b) also forwarded to the M7 and kept in a signed log;
     (c) moved to secure storage in a custom board port. Recommendation:
     (b). Source: `docs/system-manager-config/fault-recovery-survey.md` §10
     item 5. Status: open.
246. **Which software faults does the M7 own, with which reactions?**
     Options: (a) keep the board file's entries once read; (b) one software
     fault per tamper severity. Recommendation: (b), mapped with the
     trusted-firmware `hsm-self-defence` row. Source:
     `docs/system-manager-config/fault-recovery-survey.md` §10 item 6.
     Status: open.
247. **Which imx-sm release is pinned, from the fault view?** Options: (a)
     the tag in the BSP the board ships with; (b) the latest tag at build
     time. Recommendation: (a). See questions 257, 268 and 293. Source:
     `docs/system-manager-config/fault-recovery-survey.md` §10 item 7.
     Status: open.
248. **Which System Manager board configuration is the base?** Options: (a)
     NXP's `mx95frdm-pro.cfg` at a pinned tag, then reduced; (b) a new file
     written from scratch. Recommendation: (a). See questions 267, 282, 284
     and 295. Source: `docs/system-manager-config/low-power-survey.md` §8
     item 1. Status: open.
249. **Which low-power modes may the product use?** Options: (a) none, the
     board runs or is off; (b) suspend of the A55 machine with DDR kept, the
     M7 running whenever the A55 runs; (c) every mode the System Manager
     supports. Recommendation: (a) for an always-on HSM, or (b) if power
     saving is required; not (c) until the enclave's behaviour across power
     down is confirmed. Source: `docs/system-manager-config/low-power-survey.md`
     §8 item 2. Status: open.
250. **Which agents may set the system power state?** Options: (a) TF-A and
     the M7; (b) TF-A only; (c) the M7 only. Recommendation: (a). Source:
     `docs/system-manager-config/low-power-survey.md` §8 item 3.
     Status: open.
251. **Which wake sources are allowed?** Options: (a) the on/off button
     only; (b) button and RTC alarm; (c) also network wake; (d) every wake
     line the board file grants. Recommendation: (b) if low power is allowed
     at all; network wake only if remote wake is required. Source:
     `docs/system-manager-config/low-power-survey.md` §8 item 4.
     Status: open.
252. **What happens when the M7 faults, from the power view?** Options: (a)
     reset the M7 machine only; (b) reset the whole SoC; (c) shut the SoC
     down. Recommendation: (b), or (c) if a reset loop is a concern. Same
     topic as question 241. Source:
     `docs/system-manager-config/low-power-survey.md` §8 item 5.
     Status: open.
253. **Must secrets be cleared from DDR before suspend?** Options: (a) no,
     rely on the isolation rules while asleep; (b) yes, wiped and re-derived
     on resume; (c) forbid suspend. No recommendation until the enclave's
     behaviour is confirmed; (c) is the safe default. Source:
     `docs/system-manager-config/low-power-survey.md` §8 item 6.
     Status: open.
254. **Which tool builds the configuration: the System Manager's configtool
     or NXP's SMCT?** Recommendation: configtool, the only one surveyed. See
     question 269. Source: `docs/system-manager-config/low-power-survey.md`
     §8 item 7. Status: open.
255. **How does the M7 take the network down on tamper?** Options: (a) shut
     down the A55 machine, dropping its votes on the network domain; (b)
     grant the M7 the network power domain (it cannot switch it off while
     Linux holds it on); (c) change the System Manager so M7 requests
     override other votes (SPEC.md keeps the System Manager NXP's code);
     (d) shut the whole system down. Recommendation: (a), with (d) as the
     fallback. Source: `docs/system-manager-config/m7-resource-map-survey.md`
     §9 item 1. Status: open.
256. **How are the PHYs themselves silenced?** Options: (a) leave them
     powered and rely on the network domain off; (b) give the M7 the PHY
     reset or enable lines; (c) give the M7 the MDIO bus and power the PHYs
     down. No recommendation until the board's PHY control lines are read
     (UM12527 Rev. 1.0). Source:
     `docs/system-manager-config/m7-resource-map-survey.md` §9 item 2.
     Status: open.
257. **Which imx-sm tag and board file are pinned, from the M7 view?**
     Options: (a) the latest tag with `mx95frdm-pro.cfg` copied here; (b)
     the tag the BSP release in use ships. Recommendation: (b), with
     `mx95frdm-pro.cfg` at that tag. See question 247. Source:
     `docs/system-manager-config/m7-resource-map-survey.md` §9 item 3.
     Status: open.
258. **Does the M7 hold whole-system rights?** Options: (a) yes, for the
     tamper shutdown; (b) notify only, shutdowns through machine control.
     Recommendation: (a). Source:
     `docs/system-manager-config/m7-resource-map-survey.md` §9 item 4.
     Status: open.
259. **Obtain the missing System Manager documents before changing the
     configuration?** Options: obtain them now, or proceed on public sources
     and mark the gaps. Recommendation: obtain them first. Source:
     `docs/system-manager-config/m7-resource-map-survey.md` §9 item 5.
     Status: open.
260. **Which System Manager debug monitor mode do product images use?**
     Options: (a) `M=0` in every image that leaves the bench; (b) the BSP
     default `M=2` in development images only, `M=0` in release images, with
     separate build configurations; (c) keep `M=2` and rely on the UART
     being out of reach. Recommendation: (b), release images forced to
     `M=0` with a build check; (c) leaves a fuse-writing console one header
     away. See questions 270, 281 and 296. Source:
     `docs/system-manager-config/monitor-console-survey.md` §7 item 1.
     Status: open.
261. **How does the build prove the monitor is gone?** Options: (a) trust
     the make variable; (b) check the compile flags and link map; (c) (b)
     plus symbol and string checks, the evidence kept with the release.
     Recommendation: (c). Source:
     `docs/system-manager-config/monitor-console-survey.md` §7 item 2.
     Status: open.
262. **Where is the System Manager built?** Options: (a) NXP's Yocto recipe
     with a bbappend pinning the monitor mode and adding the checks; (b) this
     repository from a pinned tag; (c) both. No recommendation; it depends on
     the build system choice. Source:
     `docs/system-manager-config/monitor-console-survey.md` §7 item 3.
     Status: open.
263. **What does the System Manager print on its UART in production?**
     Options: (a) banner and reset records, the NXP default; (b) the same,
     with the UART unconnected on the product carrier; (c) a board-port
     change so release builds do not print. Recommendation: (b) as a
     minimum. Source: `docs/system-manager-config/monitor-console-survey.md`
     §7 item 4. Status: open.
264. **Which agents may read System Manager logs?** Options: (a) the board
     file's permissions; (b) only the agent that handles the tamper response;
     (c) also A55 Linux for field diagnostics. Recommendation: (b), with (c)
     only if needed. Source:
     `docs/system-manager-config/monitor-console-survey.md` §7 item 5.
     Status: open.
265. **Is NXP's PRO configuration used as is or copied and owned here?**
     Options: (a) as is; (b) copied into this repository as the product
     configuration. Recommendation: (b). Source:
     `docs/system-manager-config/monitor-console-survey.md` §7 item 6.
     Status: open.
266. **Persistent shutdown records in the battery-backed registers?**
     Options: (a) keep them; (b) keep them and confirm no other agent can
     read or write those registers. Recommendation: (b). Source:
     `docs/system-manager-config/monitor-console-survey.md` §7 item 7.
     Status: open.
267. **What is the starting point for the System Manager configuration?**
     Options: (a) copy `mx95frdm-pro.cfg` from a pinned tag and keep a
     reviewed diff; (b) use NXP's file through the BSP; (c) write a new one.
     No recommendation given. Source:
     `docs/system-manager-config/public-source-survey.md` §Questions for the
     owner, item 1. Status: open.
268. **Which imx-sm version is pinned?** Options: (a) the tag the current
     BSP uses; (b) track `master`; (c) another tag. No recommendation given.
     Source: `docs/system-manager-config/public-source-survey.md` §Questions
     for the owner, item 2. Status: open.
269. **Which tool generates the configuration headers?** Options: (a) the
     in-tree configtool; (b) imx-smct. No recommendation given. Source:
     `docs/system-manager-config/public-source-survey.md` §Questions for the
     owner, item 3. Status: open.
270. **Debug monitor in the board image?** Options: (a) always `M=0`; (b)
     `M=0` for release images, the BSP default for development images. No
     recommendation given; same topic as question 260. Source:
     `docs/system-manager-config/public-source-survey.md` §Questions for the
     owner, item 4. Status: open.
271. **Does the M7 keep full control of the A55 machine?** Options: (a)
     keep it; (b) narrow it to what `hsm-self-defence` needs; (c) remove it.
     No recommendation given. Source:
     `docs/system-manager-config/public-source-survey.md` §Questions for the
     owner, item 5. Status: open.
272. **Add the NoC fault system-reset reactions that the newer 15x15 FRDM
     file has and the PRO file lacks?** Options: (a) add them; (b) leave them
     out. No recommendation given. Source:
     `docs/system-manager-config/public-source-survey.md` §Questions for the
     owner, item 6. Status: open.
273. **Which board port?** Options: (a) accept the EVK port after checking
     the PRO schematics; (b) ask NXP about a PRO port; (c) keep a board port
     here (SM code, which SPEC.md keeps NXP's). No recommendation given.
     Source: `docs/system-manager-config/public-source-survey.md` §Questions
     for the owner, item 7. Status: open.
274. **Add the System Manager and security reference manuals to the
     references?** IMX95RM is held; the security reference manual is
     still missing. No recommendation given. Source:
     `docs/system-manager-config/public-source-survey.md` §Questions for the
     owner, item 8. Status: open.
275. **How many logical machines, with which cores?** Options: (a) NXP's
     three; (b) split the A55 into two machines; (c) fold the M7 into the
     A55 machine. No recommendation given. Source:
     `docs/system-manager-config/resource-isolation-survey.md` §Questions for
     the owner, item 1. Status: open.
276. **Is the M7 the more privileged machine?** Options: (a) yes, it can
     stop, reset or power off the A55 side; (b) peers; (c) reversed. No
     recommendation given. Source:
     `docs/system-manager-config/resource-isolation-survey.md` §Questions for
     the owner, item 2. Status: open.
277. **Which power domains, resets and PHYs may the M7 cut?** Options: (a)
     a named list; (b) every A55-side power domain. No recommendation given.
     Source: `docs/system-manager-config/resource-isolation-survey.md`
     §Questions for the owner, item 3. Status: open.
278. **What happens to the DDR window both the M7 and Linux can reach?**
     Options: (a) keep it as the only shared window with a defined protocol;
     (b) shrink it; (c) remove it and use messaging units only. No
     recommendation given. Source:
     `docs/system-manager-config/resource-isolation-survey.md` §Questions for
     the owner, item 4. Status: open.
279. **Which side owns the enclave's messaging units?** Options: (a) both
     sides keep one; (b) the HSM API unit to one side only, removing units
     no boot stage needs; (c) remove every unit of the side that is not the
     HSM caller. No recommendation given; see question 189. Source:
     `docs/system-manager-config/resource-isolation-survey.md` §Questions for
     the owner, item 5. Status: open.
280. **Are NXP's V2X and ISP domains kept as they are?** Options: (a) keep
     NXP's rules; (b) remove the V2X write window if V2X is unused. No
     recommendation given. Source:
     `docs/system-manager-config/resource-isolation-survey.md` §Questions for
     the owner, item 6. Status: open.
281. **Debug monitor and debug domain in the shipped System Manager?**
     Options: (a) `M=0` and no debug domain for anything beyond the bench;
     (b) NXP's defaults on development boards only. No recommendation given;
     same topic as question 260. Source:
     `docs/system-manager-config/resource-isolation-survey.md` §Questions for
     the owner, item 7. Status: open.
282. **Where does the configuration live and start from?** Options: (a) a
     copy of `mx95frdm-pro.cfg` at a pinned tag, changed by review; (b) a
     file written from scratch. No recommendation given. Source:
     `docs/system-manager-config/resource-isolation-survey.md` §Questions for
     the owner, item 8. Status: open.
283. **Is the reference manual needed before any isolation rule changes?**
     Options: (a) yes, IMX95RM and the security reference manual first; (b)
     no, change only rules expressed through names NXP already defines. No
     recommendation given. Source:
     `docs/system-manager-config/resource-isolation-survey.md` §Questions for
     the owner, item 9. Status: open.
284. **Which baseline for the SCMI grants?** Options: (a) copy
     `mx95frdm-pro.cfg` at a pinned tag and remove grants; (b) write from
     scratch. Recommendation: (a), after reading its grants. Source:
     `docs/system-manager-config/scmi-permissions-survey.md` §7 item 1.
     Status: open.
285. **Which peripherals does Linux own?** Options: (a) the reference
     file's list; (b) only what the product enables, keeping what every A55
     boot stage uses. Recommendation: (b). Source:
     `docs/system-manager-config/scmi-permissions-survey.md` §7 item 2.
     Status: open.
286. **Who sets the time?** Options: (a) Linux keeps full RTC rights; (b)
     Linux reads only, the M7 or secure world sets time; (c) Linux keeps the
     SoC RTC and nothing security-relevant trusts it. Recommendation: (b) if
     the M7 uses time for a security decision, else (c). Source:
     `docs/system-manager-config/scmi-permissions-survey.md` §7 item 3.
     Status: open.
287. **What access does Linux have to the sensors the M7 watches?**
     Options: (a) the reference file's set rights; (b) read and notify only.
     Recommendation: (b), once the thermal driver is shown to work with it.
     Source: `docs/system-manager-config/scmi-permissions-survey.md` §7
     item 4. Status: open.
288. **Is the functional-safety machinery used?** Options: (a) yes, the M7
     keeps it; (b) no, drop the grants. No recommendation. Source:
     `docs/system-manager-config/scmi-permissions-survey.md` §7 item 5.
     Status: open.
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
     Status: open.
291. **What A55 performance rights do the A55 agents hold?** Options: (a)
     full for both; (b) privileged for the non-secure agent, privileged or
     none for the secure agent. Recommendation: (b). Source:
     `docs/system-manager-config/scmi-permissions-survey.md` §7 item 8.
     Status: open.
292. **How are the grants checked at build time?** Options: (a) a policy
     file and invariants sharing one configtool run with the isolation
     check; (b) a separate check; (c) manual review only. Recommendation:
     (a). Source: `docs/system-manager-config/scmi-permissions-survey.md` §7
     item 9. Status: open.
293. **Which imx-sm release is pinned, from the build view?** Options: (a)
     the current BSP's tag, pinned by commit; (b) an older BSP's tag; (c)
     follow `master`. Recommendation: (a), moved only with a whole BSP
     release. Source: `docs/system-manager-config/sm-build-survey.md` §10
     item 1. Status: open.
294. **How is the configuration carried?** Options: (a) a `.cfg` plus a
     bbappend; (b) a fork of imx-sm; (c) a patch against NXP's file.
     Recommendation: (a). Source:
     `docs/system-manager-config/sm-build-survey.md` §10 item 2.
     Status: open.
295. **Which base for the `.cfg`?** Options: (a) `mx95frdm-pro.cfg`; (b)
     `mx95evk.cfg`; (c) `mx95frdm.cfg`, a different board.
     Recommendation: (a). Source: `docs/system-manager-config/sm-build-survey.md`
     §10 item 3. Status: open.
296. **System Manager debug monitor in production, from the build view?**
     Options: (a) keep NXP's `M=2`; (b) `M=0`, no monitor; (c) `M=2` in
     development images only. Recommendation: (c), with `M=0` in signed
     release images; an inference, not a source's statement. Same topic as
     question 260. Source: `docs/system-manager-config/sm-build-survey.md`
     §10 item 4. Status: open.
297. **OEI debug build in production?** Options: (a) keep NXP's recipe; (b)
     override to a non-debug build. Recommendation: (b) for release images,
     once a non-debug OEI is shown to train the DDR. Source:
     `docs/system-manager-config/sm-build-survey.md` §10 item 5.
     Status: open.
298. **Which signing tool, from the System Manager view?** Options: (a)
     SPSDK; (b) CST. Recommendation: (a). Same topic as question 62. Source:
     `docs/system-manager-config/sm-build-survey.md` §10 item 6.
     Status: open.
299. **Which boot device?** Options: (a) SD or eMMC; (b) FlexSPI NOR, once a
     target that includes the M7 image is found. No recommendation; a
     product decision. Source: `docs/system-manager-config/sm-build-survey.md`
     §10 item 7. Status: open.
300. **Is the M7 image in the boot container or loaded later?** No
     recommendation; see question 42. Source:
     `docs/system-manager-config/sm-build-survey.md` §10 item 8.
     Status: open.
301. **Is the M7's perf grant lowered below full?** The source proposed a
     privileged-only grant for the M7's performance domain. Options: (a)
     keep full; (b) privileged only. No recommendation beyond the proposal.
     Source: `docs/system-manager-config/scmi-permissions-survey.md` §8.5
     follow-up 1. Status: open.
302. **Does the M7 firmware need to change its performance level at all?**
     Options: (a) yes, keep a grant; (b) no, drop it. No recommendation.
     Source: `docs/system-manager-config/scmi-permissions-survey.md` §8.5
     follow-up 3. Status: open.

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
     Status: open.

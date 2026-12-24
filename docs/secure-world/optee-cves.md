# OP-TEE CVE state of the pinned tree (imx-optee-os, i.MX 95)

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-23
> Conflicts with this document are defects. Fix them here first.

Whether the pinned OP-TEE tree carries the fixes for the four OP-TEE CVEs [architecture.md](architecture.md) names in its
OP-TEE requirement. Every flag of the checker is in [cli.md](cli.md).

## 1. Result

All four CVEs are **open** in the pinned tree: none of the six fix patterns (three for CVE-2026-33317, one for
each other CVE) is in it.

```
FAIL open: CVE-2026-33317 3 of 3 fix components missing: ta/pkcs11/src/object.c lacks the fix pattern (fix e031c4e562023fd9f199e39fd2e85797e4cbdca9); ta/pkcs11/src/object.c lacks the fix pattern (fix 16926d5a46934c46e6656246b4fc18385a246900); ta/pkcs11/src/object.c lacks the fix pattern (fix 149e8d7ecc4ef8bb00ab4a37fd2ccede6d79e1ca)
FAIL open: CVE-2026-41434 ta/pkcs11/src/sanitize_object.c lacks the fix pattern (fix eb3145160d20a6a8b5673b461f0b1a1c0478cf36)
FAIL open: CVE-2026-42546 core/tee/entry_std.c lacks the fix pattern (fix 51d99cd247ec46fd72f8d9e25a7cbe28366af6ca)
FAIL open: CVE-2026-53763 core/crypto/aes-gcm.c lacks the fix pattern (fix 72139c5556772cf9049c6b5ea45860c1618a54e6)
SUMMARY optee-cves: fixed=0 open=4 unread=0
```

The finding stays open. It closes with the NXP release that carries OP-TEE 4.11.0, taken with the BSP baseline; no
private patch is carried ([architecture.md](architecture.md)).

## 2. What was read

- **Tree:** NXP `imx-optee-os` at `OPTEE_COMMIT` `99f40897dd1fc28b4c792773b167e3db629db2ff` from `OPTEE_REPO`, the
  commit [secure-world/bsp.lock](../../secure-world/bsp.lock) pins, fetched (depth 1, that one commit) into a
  temporary directory outside this repository and removed after the run; `git rev-parse HEAD` equalled the pin.
- **Command:**

  ```
  python3 scripts/optee-cve-check.py --tree <imx-optee-os tree> --table secure-world/optee-cves.txt
  ```

  It exited 0 (no `--strict`); section 1 quotes its whole output.
- **Table:** [secure-world/optee-cves.txt](../../secure-world/optee-cves.txt), one line per fix component: the CVE
  identifier, the upstream `OP-TEE/optee_os` commit that adds the fix pattern, the file that commit changes, and the
  pattern. A CVE whose fix is a series of commits has one line per commit.

## 3. Where each table line comes from

Each CVE's public advisory is a GitHub security advisory of `OP-TEE/optee_os`; every one names OP-TEE 4.11.0 as the
first fixed release. The table's commit is the upstream `OP-TEE/optee_os` commit (between tags `4.10.0` and `4.11.0`)
whose added lines equal the advisory's patch; its pattern is a run of those added lines.

| CVE | Advisory | Upstream commit, file |
|---|---|---|
| CVE-2026-33317 | GHSA-8cqw-mg7v-c9p9 | `e031c4e562023fd9f199e39fd2e85797e4cbdca9`, `16926d5a46934c46e6656246b4fc18385a246900`, `149e8d7ecc4ef8bb00ab4a37fd2ccede6d79e1ca`, all `ta/pkcs11/src/object.c` |
| CVE-2026-41434 | GHSA-wh38-23ff-grff | `eb3145160d20a6a8b5673b461f0b1a1c0478cf36`, `ta/pkcs11/src/sanitize_object.c` |
| CVE-2026-42546 | GHSA-c7j8-fgqw-rcgp | `51d99cd247ec46fd72f8d9e25a7cbe28366af6ca`, `core/tee/entry_std.c` |
| CVE-2026-53763 | GHSA-fcm8-vjhf-6vqh | `72139c5556772cf9049c6b5ea45860c1618a54e6`, `core/crypto/aes-gcm.c` |

- **CVE-2026-33317:** the advisory's patch is three commits on `ta/pkcs11/src/object.c`; their ids are not in
  upstream's history. Upstream carries the same added lines as `e031c4e562023fd9f199e39fd2e85797e4cbdca9`,
  `16926d5a46934c46e6656246b4fc18385a246900` and `149e8d7ecc4ef8bb00ab4a37fd2ccede6d79e1ca`. The table has one line per
  commit and all three are required: the output buffer size check (first), the bound on each attribute reference
  read from the client buffer (second), and `CK_UNAVAILABLE_INFORMATION` in the size of an attribute whose buffer is
  too small (third). A tree holding only part of the series reports the CVE open and names the missing commits.
- **CVE-2026-41434:** the advisory's commit id is not in upstream's history; upstream carries the same added lines
  (seven files under `ta/pkcs11/src/`) as `eb3145160d20a6a8b5673b461f0b1a1c0478cf36`. The table checks the depth
  bound in `sanitize_object.c`.
- **CVE-2026-42546:** the advisory names no commit; its attached patch equals upstream
  `51d99cd247ec46fd72f8d9e25a7cbe28366af6ca` (one line of `cleanup_shm_refs()`). The pattern takes in the loop head
  before it, because the same `switch` already appears once elsewhere in the file before the fix.
- **CVE-2026-53763:** the advisory names no commit; its inline patch equals upstream
  `72139c5556772cf9049c6b5ea45860c1618a54e6` (`core/crypto/aes-gcm.c` and `core/include/crypto/internal_aes-gcm.h`).
  The table checks the payload length bound in `aes-gcm.c`.

Each pattern was checked against upstream `OP-TEE/optee_os`: absent at tag `4.10.0` and at the parent of its commit,
present at its commit and at tag `4.11.0` (the checker on those trees: `fixed=0 open=4` at `4.10.0`, `fixed=4 open=0`
at `4.11.0`). For CVE-2026-33317 the checker on upstream `object.c` reports 3, 2 and 1 of 3 components missing at
`4.10.0` and at the first and second commits, and fixed at the third.

## 4. The checker

[scripts/optee-cve-check.py](../../scripts/optee-cve-check.py) (python3, stdlib, offline, read only):

```
python3 scripts/optee-cve-check.py --tree <imx-optee-os tree> [--table FILE] [--strict]
```

- `PASS fixed: <CVE> <file> contains the fix pattern (fix <commit>)`: the file is in the tree and holds the pattern.
- `FAIL open: <CVE> <file> lacks the fix pattern (fix <commit>)` or `... is absent from the tree (fix <commit>)`.
- A CVE with several components is fixed only when every component is present: `PASS fixed: <CVE> all <n> fix
  components present: ...`, else `FAIL open: <CVE> <k> of <n> fix components missing: <file> lacks the fix pattern
  (fix <commit>); ...`, naming each missing component (any `UNREAD` component makes the CVE unread instead).
- `FAIL unread: <CVE> <file>: <fields> not read from the advisory`: a table field is the word `UNREAD`. With
  several components: `FAIL unread: <CVE> <k> of <n> fix components unread: ...`.
- Last line `SUMMARY optee-cves: fixed=<n> open=<n> unread=<n>`.

The pattern is a fixed string without whitespace, matched against the file's text with every whitespace character
removed, so it may span lines and does not depend on indentation. A pattern is evidence of one fix's lines, not a
proof the tree is not vulnerable: a fix rewritten in another form reads as open, and the CVE line then needs a
pattern for that form.

Exit 0, or with `--strict` exit 1 when any CVE is open or unread. A table line without exactly four fields, an
identifier that is not `CVE-<yyyy>-<n>` (`<n>` has four digits or more), a duplicate component (same CVE, file and pattern), a commit that is neither 40 lower-case hex digits nor
`UNREAD`, a path that leaves the tree, a table without a CVE line, a table that is not UTF-8 or a missing table, a `--tree` that is not a
directory, a component path that cannot be examined or is not a regular file, and a component file in the tree that cannot be read exit 2, with no verdict printed. [test/optee_cve_check_test.sh](../../test/optee_cve_check_test.sh) covers each case on fixture
trees written at run time, and checks that the table lists exactly the CVEs `architecture.md` names.

## 5. In the build

`scripts/secure-world-build.sh` runs the checker on the fetched OP-TEE tree before it builds OP-TEE, prints its
lines, and writes `optee-cves: fixed=<n> open=<n> unread=<n> table-sha256=<SHA-256 of optee-cves.txt>` to
`build-info.txt`. An open or unread CVE does not stop the build: it is the open finding of
[architecture.md](architecture.md). A checker that cannot run (a missing or malformed table, a tree that is not a
directory) or that prints no summary line stops the build before anything is published. This page stays the result
for the pinned commit; rerun the command in section 2 when `OPTEE_COMMIT` changes.

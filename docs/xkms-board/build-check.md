# xkms-board: checking a built xkmsd against its manifest

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

This page belongs to row `xkms-board` of [docs/SPEC.md](../SPEC.md).

[`scripts/xkmsd-build-check.py`](../../scripts/xkmsd-build-check.py) reads a
build directory written by
[`scripts/xkms/xkmsd-build.sh`](../../scripts/xkms/xkmsd-build.sh)
(`build/xkms/<commit>/`, holding `xkmsd`, `xkmsctl`, `manifest.txt` and, with
`XKMSCTL_HOST=1`, `host/xkmsctl`) and checks that the bytes are what the
manifest says. It writes nothing, runs nothing and fetches nothing. Its test
is [`test/xkmsd_build_check_test.sh`](../../test/xkmsd_build_check_test.sh).

## Run it

```sh
python3 scripts/xkmsd-build-check.py build/xkms/<commit>
python3 scripts/xkmsd-build-check.py --repro <output root>
```

The first form checks one build. The second compares the two builds of
`xkmsd-build.sh --repro` ("Reproducible builds" below).

The `GOARM64` the board requires is the value its build environment sets in
`scripts/xkms/xkmsd-build.sh` of the checker's repository, read as text
(never run); no option names another script. A missing build script, or one
that sets no `GOARM64`, is an input the checker cannot judge (exit 2).
The script never stands in for a value the manifest lacks.

Each check prints one line, `OK|FAIL|INFO|UNBOUND <check> <binary>
got=<value> want=<value>`, then `SUMMARY xkmsd-build-check: <ok> ok, <f>
failed, <i> info, <u> unbound`. Exit 0: every check OK or INFO. Exit 1: a
check failed or the stamp is UNBOUND (below); no option turns either into
exit 0. Exit 2: a usage
error, a missing directory or file (one the manifest lists included), a missing
manifest key (`go-xkms-commit`, which is
40 hex digits, `version`, `go-pinned`, `go-version`, `env`, `flags`,
`sha256`), a manifest key on more than one line (or two `sha256` lines for
one file), equal or not, a manifest line the checker would not verify (below),
a checked file that resolves outside the build directory (`manifest.txt`,
`xkmsd`, `xkmsctl` or `host/xkmsctl` through a symbolic link, of the file or
of `host/`), a file that is not ELF, or a binary with no build information or
with a format the checker does not read (it says "unsupported" and does not
guess). On exit 2 it prints no check line.

The manifest holds only the lines `xkmsd-build.sh` writes, so a line nothing
checks cannot pass unseen. Each line is `key: value` with a known key
(`build-date`, `source`, `ui` and `host-xkmsctl` besides the required ones),
UTF-8, no control character but tab (so no CR). A `sha256:` line is exactly
`sha256: <64 lower-case hex>  <file>` (two spaces, `sha256sum`'s form), and
`<file>` is one of the files checked: `xkmsd`, `xkmsctl`, `host/xkmsctl`. A
blank or malformed line, an unknown key, or a `sha256:` line for any other
name (a misspelling, `./xkmsd`, `../xkmsd`, an absolute path) is exit 2. The
`env:` line is `NAME=value` words, each name once; in the `flags:` line,
`-tags`, `-ldflags` and `-trimpath` (also written `--tags` and so on, as the
go command reads them) appear at most once each, and `-tags` and `-ldflags`
carry a value; a `flags:` line without `-ldflags`, or one whose words do not
parse, is exit 2 too.

A `host/xkmsctl` that is present but not in the manifest is INFO. An ELF file
that is not 64-bit little-endian FAILs `elf`, `static` and `buildinfo`.

## What it checks

For `xkmsd` and for `xkmsctl`:

| Check | Rule | Source |
|---|---|---|
| `sha256` | the file's SHA-256 equals its `sha256:` manifest line (also `host/xkmsctl`, when the manifest lists it) | the manifest block of `xkmsd-build.sh` |
| `elf` | `e_ident[EI_CLASS]` (offset 4) is `ELFCLASS64` (2), `e_ident[EI_DATA]` (offset 5) is `ELFDATA2LSB` (1), `e_machine` (offset 18) is `EM_AARCH64` (183), `e_type` (offset 16) is `ET_EXEC` (2) | `Elf64_Ehdr` in `/usr/include/elf.h`; `ET_EXEC` because the default build mode is `exe` (below) and the build passes no `-buildmode=pie` |
| `static` | no program header of type `PT_INTERP` (3) or `PT_DYNAMIC` (2) | `Elf64_Phdr` in `/usr/include/elf.h`: `e_phoff` at 32, `e_phentsize` at 54, `e_phnum` at 56; `p_type` at 0 of each entry |
| `buildinfo-go` | the Go version of the build information equals `go-pinned` | `readRawBuildInfo` (below) |
| `buildinfo-tags` | the `-tags` build setting, split at commas, equals the `-tags` list of the manifest's `flags:` line, in order; a `flags:` line without `-tags` FAILs (`want=(not-in-manifest)`) | `pkg.go` 2493 records the tags joined by commas |
| `buildinfo-ldflags` | when recorded, the `-ldflags` build setting equals the manifest's `-ldflags` value; not recorded under `-trimpath` (INFO); missing without `-trimpath`: FAIL | `pkg.go` 2470-2481 (go.dev/issue/52372) |
| `buildinfo-stamp` | the manifest's `-ldflags` carries `-X main.GitCommit=<go-xkms-commit>` and `-X main.Version=<version>`, and so does the binary, each value bound to its variable and compared exactly (no prefix or substring passes): through the `-ldflags` setting when recorded, otherwise through the symbol table; a stripped binary is UNBOUND at best (below) | `xkmsd-build.sh` `ldflags=`; `addstrdata` in `src/cmd/link/internal/ld/data.go` |
| `buildinfo-env` | build settings `CGO_ENABLED`, `GOOS`, `GOARCH` and `GOARM64` each equal to the manifest's `env:` value, and `-trimpath` to the manifest's `flags:` line (`-trimpath` is `true`); a value the manifest does not record reads `(not-in-manifest)` and FAILs | `pkg.go` 2496 (`-trimpath`), 2505 (`CGO_ENABLED`), 2525-2526 (`GOOS`, the `GOARM64` architecture variable) |
| `buildinfo-vcs` | no `vcs` or `vcs.*` key; one present FAILs and is named (the build passes `-buildvcs=false`) | `pkg.go` 2626 and around it |

Once, for the manifest, `manifest-env`: the manifest's `env:` values of
`CGO_ENABLED`, `GOOS`, `GOARCH` and `GOARM64`, and `-trimpath` of its
`flags:` line, equal the board's required settings, `CGO_ENABLED=0`,
`GOOS=linux`, `GOARCH=arm64`, the build script's `GOARM64` and
`-trimpath=true`; a value it does not record reads `(absent)` and FAILs. With
`buildinfo-env`, this ties each binary to the board settings through the
manifest: a manifest that records another setting fails here even when the
binary matches it, and a binary that differs from its manifest fails there.

For `xkmsd` only, `ui`: the manifest's `ui:` line agrees with the `-tags` of its
`flags:` line. With the tag `webui` the line names a `<title>…</title>`, and that
title appears in the binary's bytes; `ui: none`, or no line, FAILs. Without the
tag the line is `ui: none`; a console line FAILs, and no line is INFO. The
manifest of a headless build names no title, so the checker cannot look for a
console in its binary: `xkmsd-build.sh` does that when it builds.

INFO lines per binary: `buildinfo-path` and `buildinfo-mod` (the `path` and
`mod` lines), `buildinfo-deps` (the number of `dep` lines) and
`buildinfo-where` (the section or segment the blob was found in).

## How the stamp is bound

Go does not record `-ldflags` under `-trimpath`, so for a normal build the
stamp is read from the binary itself. `-X name=value` makes the linker give
the string variable `name` a 16-byte header, a pointer and a length, that
points at the bytes of `value` in a read-only symbol `name.str` (`addstrdata`
in `src/cmd/link/internal/ld/data.go`, `go1.27.4`). The checker:

- with a symbol table (`SHT_SYMTAB`): finds the one symbol named
  `main.GitCommit` and the one named `main.Version`, reads the header at each
  symbol's address, then exactly `length` bytes at the pointer, and compares
  them with the manifest's values byte for byte. The line reads
  `got=symtab:GitCommit=<value>,Version=<value>`; a variable with no symbol
  reads `(absent)`, and `(ambiguous)`, `(empty)`, `(unmapped)`,
  `(not-a-string)`, `(bad-length)` or `(not-utf-8)` name the other ways a
  value cannot be read. Anything but an exact match of both is FAIL.
- without one (a build with `-s`, which drops the symbol table): no
  value can be bound to its variable. The checker looks for a necessary
  condition only, an 8-byte aligned header in a writable segment whose length
  is exactly the expected value's and whose pointer is an address of those
  bytes. `got=stripped:GitCommit=<mark>,Version=<mark>`, each mark
  `exact-header` or `(no-exact-header)`. A missing header proves the stamp
  wrong: FAIL. Both present is **UNBOUND**: consistent with the
  manifest, not proof of it, since another string variable with the expected
  value would make the same header.

UNBOUND counts in the `SUMMARY` line and makes the exit status 1, as a FAIL
does; it is never a pass, and no option makes it one. `xkmsd-build.sh` links
with `-w` and without `-s`: DWARF is dropped, the symbol table is kept, so the
stamps of its binaries are read through `symtab:` and bind.

## Formats read

ELF64, from `/usr/include/elf.h` (the System V gABI layout): `Elf64_Ehdr`
fields `e_ident` (magic at 0, class at 4, data at 5), `e_type` (16),
`e_machine` (18), `e_phoff` (32), `e_shoff` (40), `e_phentsize` (54),
`e_phnum` (56), `e_shentsize` (58), `e_shnum` (60), `e_shstrndx` (62);
`Elf64_Phdr` fields `p_type` (0), `p_flags` (4, `PF_W` = 2), `p_offset` (8),
`p_vaddr` (16), `p_filesz` (32), `p_memsz` (40), 56 bytes each;
`Elf64_Shdr` fields `sh_name` (0), `sh_type` (4, `SHT_SYMTAB` = 2),
`sh_addr` (16), `sh_offset` (24), `sh_size` (32), `sh_link` (40),
`sh_entsize` (56), 64 bytes each; `Elf64_Sym` fields `st_name` (0),
`st_value` (8), `st_size` (16), 24 bytes each.

Go build information, read at the release `go1.27.4` (commit
`7b2881024c95a11ddb86663a616340aa3a88b67f`, a `--filter=blob:none` clone at
the tag; the two files have the same blob IDs as the installed `go1.27.4`):

- `src/debug/buildinfo/buildinfo.go`:
  - 58-63: `buildInfoMagic` (14 bytes), `buildInfoAlign` (16),
    `buildInfoHeaderSize` (32);
  - 115-271, `readRawBuildInfo`: the flags byte at header offset 15; bit
    `0x2` set is the inline form of Go 1.18 and later, where the header is
    followed by two varint-prefixed strings, the Go version and the module
    string; the module string carries 16 framing bytes at each end, removed
    when the byte 17 from the end is a newline. Bit `0x2` clear is the
    older pointer form, which the checker refuses as unsupported;
  - 284-318, `decodeString`: the varint length, then the bytes;
  - 339-412, `searchMagic`: the first instance of the magic at a 16-byte
    aligned address;
  - 455-462, `elfExe.DataStart`: for ELF, the `.go.buildinfo` section.
- `src/runtime/debug/mod.go`:
  - 98-105, `quoteKey` and `quoteValue`: a key or value holding a space,
    tab, CR, LF, `"` or a backquote (a key also `=`, or empty) is written
    quoted;
  - 108-151, `BuildInfo.String`: the `path`, `mod`, `dep`, `=>` and
    `build` lines;
  - 159-297, `ParseBuildInfo`: the reverse; the checker follows its rules
    and undoes the quoting with `strconv.Unquote`'s escapes.
- `src/cmd/go/internal/load/pkg.go` (`Package.setBuildInfo`, from 2371):
  2453-2461 (the default build mode recorded as `exe`), 2470-2481
  (`-ldflags` omitted under `-trimpath`), 2493 (`-tags`), 2496
  (`-trimpath`), 2505 (`CGO_ENABLED`), 2525-2526 (`GOOS`, the architecture
  variable), 2626 (`vcs.revision`).

When an ELF file has no `.go.buildinfo` section (one without section
headers, for example), the checker searches the first
writable `PT_LOAD` segment for the aligned magic, as Go's reader did before
it looked only at the section. `go1.27.4`'s own reader
(`elfExe.DataStart`) would report such a file as having no build
information; the checker says where it found the blob in
`buildinfo-where`.

## What it proves, and what not

It proves, for one build directory, that the files hash as the manifest
says; that both binaries are 64-bit little-endian AArch64 executables with no
interpreter and no dynamic section (static); and that the Go build
information inside each was written by the Go the manifest's `go-pinned` line
names, with the manifest's
tags and the manifest's `CGO_ENABLED`, `GOOS`, `GOARCH`, `GOARM64` and
`-trimpath`, which are the board's (`CGO_ENABLED=0`, `GOOS=linux`,
`GOARCH=arm64`, the build script's `GOARM64`, `-trimpath`), with no VCS stamp, and, when the binary keeps its symbol table,
that `main.GitCommit` and `main.Version` hold exactly the go-xkms commit and
version the manifest names.

It does not prove:

- reproducibility: without `--repro` it reads one build directory.
  Comparing two builds of one commit byte for byte is `xkmsd-build.sh
  --repro`, then this checker's `--repro` ("Reproducible builds" below);
- that the source was the commit: the build information carries no VCS
  data (`-buildvcs=false`), and the stamp is whatever `-X` was given;
- the `-ldflags` of a `-trimpath` build: Go does not record them, so only
  the two `-X` values are read, through their variables;
- the stamp of a stripped build: UNBOUND at best (above);
- anything about `host/xkmsctl` beyond its hash;
- the `env:` line's other variables (`GOFLAGS`, `GOEXPERIMENT`, `GOPROXY`
  and so on), the `go-version:` line or the `build-date:` line.

## The real read

### Today's tags, with the console and headless

Run with `go version` exactly `go1.27.5` on a linux/amd64 build host, for
go-xkms commit `26fd9f3c8f4c0bdd89f69a57f152d240ab0285c8` (version
`sdk/go/v0.70.122-alpha-8-g26fd9f3c8f4c`), once with the default tags and once
headless, each into its own output root:

```sh
XKMS_OUT=<dir> scripts/xkms/xkmsd-build.sh --repro 26fd9f3c8f4c0bdd89f69a57f152d240ab0285c8
XKMSD_TAGS="codec_cbor codec_json codec_msgpack pkcs8 frost qrdb_vlog" XKMS_OUT=<dir> scripts/xkms/xkmsd-build.sh --repro 26fd9f3c8f4c0bdd89f69a57f152d240ab0285c8
```

Both exited 0 and ended `repro: OK: the two builds of
26fd9f3c8f4c0bdd89f69a57f152d240ab0285c8 are byte-identical`. The SHA-256
values, each the same in build 1 and build 2:

| Tags in the manifest | `ui:` line | File | SHA-256 |
|---|---|---|---|
| `codec_cbor codec_json codec_msgpack pkcs8 frost qrdb_vlog webui` | the console, `<title>xKMS Console</title>` | `xkmsd` | `1eeb42a657b92b3b32815590ed5506706027200145700cb3a247f629e0b6f700` |
| the same | the same | `xkmsctl` | `ada53aaea9ce2c70defa268389227cc026702a4c8e5e12597bd56605cb9c6065` |
| `codec_cbor codec_json codec_msgpack pkcs8 frost qrdb_vlog noui` | `none` | `xkmsd` | `05011e1d6c3d32143155fb8267f68fb1645692d6df47f4c035c760dd8afef293` |
| the same | the same | `xkmsctl` | `4bade435048407c9bb69275eb536d9be722f80d858a88386901d6e11cca7fb60` |

The checker exited 0 every time. For each output root, with `--repro`:

```text
SUMMARY xkmsd-build-check: 7 ok, 0 failed, 0 info, 0 unbound
```

For each of the four build directories:

```text
SUMMARY xkmsd-build-check: 18 ok, 0 failed, 10 info, 0 unbound
```

The `ui` line of the default build is
`OK ui xkmsd got=<title>xKMS Console</title> want=<title>xKMS Console</title>`,
that of the headless build `OK ui xkmsd got=none want=none`. No `host/xkmsctl`
was built. Nothing was deployed or run.

### The earlier tag set

The run below and the two under "Reproducible builds" are of the earlier tag
set, `codec_cbor codec_json codec_msgpack pkcs8 frost ui`, with the earlier
pin, `go1.27.4`. The manifest of such a build has a console line and no tag
`webui`, so today's checker FAILs its `ui` check; the output below is that of
the checker at the time.

Run with `go version` exactly `go1.27.4` on a
linux/amd64 build host, for go-xkms commit
`739da7b25db7fe9cc57945c134e8b801bd848d38`. Built with
`XKMS_OUT=<temp dir> XKMSCTL_HOST=1 scripts/xkms/xkmsd-build.sh <commit>`.
Nothing was deployed or run.

The build links with `-w` and no `-s` (above), so both binaries keep their
symbol table. Exit status 0. The checker's output, hashes shortened and the
`want=` of the `buildinfo-ldflags` INFO lines (the manifest's `-ldflags`)
left out:

```text
OK manifest-env manifest got=CGO_ENABLED=0 GOOS=linux GOARCH=arm64 GOARM64=v8.0 -trimpath=true want=CGO_ENABLED=0 GOOS=linux GOARCH=arm64 GOARM64=v8.0 -trimpath=true
OK sha256 xkmsd got=dbe7d2ed…98904 want=dbe7d2ed…98904
OK elf xkmsd got=class=2 data=1 machine=183 type=2 want=class=2 data=1 machine=183 type=2
OK static xkmsd got=none want=none
OK buildinfo-go xkmsd got=go1.27.4 want=go1.27.4
OK buildinfo-tags xkmsd got=codec_cbor,codec_json,codec_msgpack,pkcs8,frost,ui want=codec_cbor,codec_json,codec_msgpack,pkcs8,frost,ui
INFO buildinfo-ldflags xkmsd got=(not-recorded-under-trimpath)
OK buildinfo-stamp xkmsd got=symtab:GitCommit=739da7b25db7fe9cc57945c134e8b801bd848d38,Version=sdk/go/v0.65.0-alpha-40-g739da7b25db7 want=GitCommit=739da7b25db7fe9cc57945c134e8b801bd848d38,Version=sdk/go/v0.65.0-alpha-40-g739da7b25db7
OK buildinfo-env xkmsd got=CGO_ENABLED=0 GOOS=linux GOARCH=arm64 GOARM64=v8.0 -trimpath=true want=CGO_ENABLED=0 GOOS=linux GOARCH=arm64 GOARM64=v8.0 -trimpath=true
OK buildinfo-vcs xkmsd got=none want=none
INFO buildinfo-path xkmsd got=github.com/jeremyhahn/go-xkms/cmd/xkmsd want=-
INFO buildinfo-mod xkmsd got=github.com/jeremyhahn/go-xkms,(devel) want=-
INFO buildinfo-deps xkmsd got=120 want=-
INFO buildinfo-where xkmsd got=.go.buildinfo-section want=-
OK ui xkmsd got=<title>xKMS Console</title> want=<title>xKMS Console</title>
OK sha256 xkmsctl got=fa9f0010…1e51e want=fa9f0010…1e51e
(xkmsctl: the same elf, static, buildinfo-* lines as xkmsd, its stamp bound through symtab:, path …/cmd/xkmsctl, 120 deps)
OK sha256 host/xkmsctl got=8372918c…45c9c want=8372918c…45c9c
SUMMARY xkmsd-build-check: 19 ok, 0 failed, 10 info, 0 unbound
```

Cross-check with `go version -m` (go1.27.4) on the same two files: both
print `go1.27.4`, the same `path` and `mod` lines, 120 `dep` lines, and the
build settings `-buildmode=exe`, `-compiler=gc`,
`-tags=codec_cbor,codec_json,codec_msgpack,pkcs8,frost,ui`,
`-trimpath=true`, `CGO_ENABLED=0`, `GOARCH=arm64`, `GOOS=linux`,
`GOARM64=v8.0`; no `-ldflags` and no `vcs` setting, as the checker found.
The binaries also carry `=>` replacement lines (three each), which the
checker parses and does not report.

## Not confirmed

- That the Go linker writes `ET_EXEC` for every `-buildmode=exe` build on
  linux/arm64: read from the build mode recorded (`pkg.go` 2453-2461) and
  from the real read above (`type=2`), not from the linker's source.
- That the `-tags` order in the build information always follows the
  command line: `pkg.go` 2493 joins `BuildContext.BuildTags` as parsed; the
  parsing of `-tags` was not read. The real read kept the order.
- That every go-xkms commit and every build host give the same hashes. Each
  `--repro` run (above and below) built one commit twice on one linux/amd64 host and
  the bytes matched; none varied the host, the CPU count or the user.
  In the run of commit `739da7b25db7` the two builds shared one module
  download cache (verified against `go.sum`); in the runs of `c2c999f1f7dd` and
  `26fd9f3c8f4c` each build had its own, as the script requires.
- A real binary without section headers: only the fixture exercises the
  segment search.
- Build information written by a Go release other than `go1.27.4` and
  `go1.27.5`.

## Reproducible builds

`scripts/xkms/xkmsd-build.sh --repro [<commit>]` builds the one resolved
commit twice, each time in its own fresh checkout (a different directory)
with its own empty `GOCACHE`, its own empty `GOPATH` (so its own module
download cache) and its own Go home, all three removed before and after the
build, into `repro-1/<commit>/` and `repro-2/<commit>/`
under the output root, and exits 1 unless `xkmsd`, `xkmsctl` and, with
`XKMSCTL_HOST=1`, `host/xkmsctl` are byte-identical between the two (`cmp`,
and both SHA-256 values printed). One `--repro` run at a time is possible in
a clone; a second is refused.

`python3 scripts/xkmsd-build-check.py --repro <output root>` then checks
that output root offline. Each of `repro-1/` and `repro-2/` must hold exactly
one build directory (`repro-build`; a missing one, or two, FAILs, named). The
two manifests must be equal line for line, except that each build's `env:`
line names its own `GOCACHE` and `GOPATH` (`repro-manifest`; any other
difference FAILs, naming the keys, `env` for another `env:` word). The two
`GOCACHE` values must be present and distinct (`repro-gocache`), and so must
the two `GOPATH` values (`repro-gopath`). `xkmsd`, `xkmsctl` and any
`host/xkmsctl` in either build must have the same SHA-256 in both
(`repro-sha256`; a `host/xkmsctl` missing from one build FAILs). Exit 0 only when every
line is OK, 1 when one FAILs; there is no UNBOUND here. A manifest it cannot
parse, a build without `manifest.txt`, `xkmsd` or `xkmsctl`, or an output root
that is not a directory, is exit 2. The
binaries themselves are judged by the plain check of one build directory.

Run with `go version` exactly `go1.27.4` on a linux/amd64
build host, the same commit as the real read above,
`739da7b25db7fe9cc57945c134e8b801bd848d38`, as
`XKMS_OUT=<temp dir> XKMSCTL_HOST=1 scripts/xkms/xkmsd-build.sh --repro 739da7b25db7fe9cc57945c134e8b801bd848d38`
(exit 0):

| File | Build 1 SHA-256 | Build 2 SHA-256 |
|---|---|---|
| `xkmsd` | `dbe7d2ed846c1f2428df1e3c9674777fee4f0bd09da11455502b0429ce198904` | `dbe7d2ed846c1f2428df1e3c9674777fee4f0bd09da11455502b0429ce198904` |
| `xkmsctl` | `fa9f00106cf27644646f4823713dd46a32d3dea25a75c1f0276486c6be51e51e` | `fa9f00106cf27644646f4823713dd46a32d3dea25a75c1f0276486c6be51e51e` |
| `host/xkmsctl` | `8372918cd0cca770e383ec7d2d15c04b2471c5d750e6dd0010bbf10794745c9c` | `8372918cd0cca770e383ec7d2d15c04b2471c5d750e6dd0010bbf10794745c9c` |

The three hashes are also those of the single build of the same commit and
toolchain above, made in a separate run. The checker, run on the second build's directory, printed `19
ok, 0 failed, 10 info, 0 unbound`. Nothing was deployed or run.

A second run, with `go version` exactly `go1.27.4` on a linux/amd64 build
host, built go-xkms commit
`c2c999f1f7dd068c6c2a899d0b721d95acfe3434` (version
`sdk/go/v0.66.0-alpha-35-gc2c999f1f7dd`). The two builds used separate
module download caches: each manifest's `env:` line names its own
`GOPATH` (`build/go-xkms/gopath-repro-1`, `build/go-xkms/gopath-repro-2`)
and `GOCACHE`, the environment sets no `GOMODCACHE` (so each build's is
under its own `GOPATH`), and each build downloaded its modules afresh.
Built as
`XKMS_OUT=<temp dir> XKMSCTL_HOST=1 scripts/xkms/xkmsd-build.sh --repro c2c999f1f7dd068c6c2a899d0b721d95acfe3434`
(exit 0):

| File | Build 1 SHA-256 | Build 2 SHA-256 |
|---|---|---|
| `xkmsd` | `b05fc6c7e1a16f232f827f486d4b173c22b1cc46af428f13645b43dea1d0d02b` | `b05fc6c7e1a16f232f827f486d4b173c22b1cc46af428f13645b43dea1d0d02b` |
| `xkmsctl` | `798b7fad44b1ab3ecb3d6083c2f71de082127cfbe4e91717b87ad3efd5f1a87b` | `798b7fad44b1ab3ecb3d6083c2f71de082127cfbe4e91717b87ad3efd5f1a87b` |
| `host/xkmsctl` | `fbbcefa6d2695436a5a98102204d81ca9f80d7da0f4fcdb5a5463e76e3d43d30` | `fbbcefa6d2695436a5a98102204d81ca9f80d7da0f4fcdb5a5463e76e3d43d30` |

`python3 scripts/xkmsd-build-check.py --repro <temp dir>` then exited 0,
hashes shortened:

```text
OK repro-build repro-1 got=repro-1/c2c999f1f7dd068c6c2a899d0b721d95acfe3434 want=one build directory
OK repro-build repro-2 got=repro-2/c2c999f1f7dd068c6c2a899d0b721d95acfe3434 want=one build directory
OK repro-manifest manifest got=identical-but-GOCACHE-GOPATH want=identical-but-GOCACHE-GOPATH
OK repro-gocache manifest got=build/go-xkms/gocache-repro-1,build/go-xkms/gocache-repro-2 want=two-distinct-values
OK repro-gopath manifest got=build/go-xkms/gopath-repro-1,build/go-xkms/gopath-repro-2 want=two-distinct-values
OK repro-sha256 xkmsd got=b05fc6c7…0d02b want=b05fc6c7…0d02b
OK repro-sha256 xkmsctl got=798b7fad…1a87b want=798b7fad…1a87b
OK repro-sha256 host/xkmsctl got=fbbcefa6…43d30 want=fbbcefa6…43d30
SUMMARY xkmsd-build-check: 8 ok, 0 failed, 0 info, 0 unbound
```

The plain check on each of the two build directories exited 0 and printed
`19 ok, 0 failed, 10 info, 0 unbound`; both stamps bound through
`symtab:` to the commit and version above, and each binary lists 110 `dep`
lines. Nothing was deployed or run.

#!/usr/bin/env bash
# scripts/xkmsd-build-check.py: a build directory of scripts/xkms/xkmsd-build.sh
# checked offline against its manifest.txt (docs/xkms-board/build-check.md).
# The binaries are minimal ELF64 files written at run time by the generator
# below, with a .go.buildinfo blob in the go1.27.4 inline format; no Go, no
# network, nothing committed but this script.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

CHK="$ROOT/scripts/xkmsd-build-check.py"
BUILD="$ROOT/scripts/xkms/xkmsd-build.sh"
GEN="$TMP_ROOT/gen.py"

cat >"$GEN" <<'EOF'
"""Write a minimal ELF64 file with the headers xkmsd-build-check reads."""
import argparse, struct

ap = argparse.ArgumentParser()
ap.add_argument("out")
ap.add_argument("--machine", type=int, default=183)
ap.add_argument("--etype", type=int, default=2)
ap.add_argument("--interp", action="store_true")
ap.add_argument("--dynamic", action="store_true")
ap.add_argument("--no-section", action="store_true")
ap.add_argument("--no-buildinfo", action="store_true")
ap.add_argument("--old-format", action="store_true")
ap.add_argument("--go", default="go1.27.4")
ap.add_argument("--path", default="example.invalid/cmd/xkmsd")
ap.add_argument("--set", action="append", default=[])
ap.add_argument("--blob", action="append", default=[])
ap.add_argument("--var", action="append", default=[])
ap.add_argument("--drop-var", action="append", default=[])
ap.add_argument("--stripped", action="store_true")
a = ap.parse_args()
# Go string variables as the linker writes them for -X: a {pointer, length}
# header in the writable segment, the bytes in the read-only one, and (unless
# stripped) a symbol naming the header. A later --var of a name wins.
gvars = dict(kv.split("=", 1) for kv in a.var)
for name in a.drop_var:
    gvars.pop(name, None)

def quote(v):
    if not any(c in v for c in " \t\r\n\"`"):
        return v
    return '"' + v.replace("\\", "\\\\").replace('"', '\\"') + '"'

mod = "path\t%s\nmod\texample.invalid\t(devel)\t\n" % a.path
mod += "dep\texample.invalid/a\tv1.0.0\th1:x=\ndep\texample.invalid/b\tv1.0.0\th1:y=\n"
for kv in a.set:
    k, v = kv.split("=", 1)
    mod += "build\t%s=%s\n" % (k, quote(v))
frame = bytes(range(0x40, 0x50))
modb = frame + mod.encode() + frame

def uvarint(n):
    out = bytearray()
    while True:
        b = n & 0x7F
        n >>= 7
        out.append(b | (0x80 if n else 0))
        if not n:
            return bytes(out)

magic = b"\xff Go buildinf:"
flags = 0 if a.old_format else 2
blob = magic + bytes([8, flags]) + bytes(16)
if not a.old_format:
    blob += uvarint(len(a.go)) + a.go.encode() + uvarint(len(modb)) + modb

base = 0x400000
text_off, data_off = 0x200, 0x1000
text = b"/lib/ld-linux-aarch64.so.1\0" + b"\0".join(s.encode() for s in a.blob) + b"\0"
var_addr = {}
for name, value in gvars.items():
    var_addr[name] = (base + text_off + len(text), len(value.encode()))
    text += value.encode() + b"\0"
# data: a misaligned decoy magic, then the blob at an aligned offset
data = bytearray(b"\0" * 5 + magic + b"\0" * (0x20 - 5 - len(magic)))
blob_rel = len(data)
data += b"\0" * len(blob) if a.no_buildinfo else blob
data += b"\0" * 16
data += b"\0" * (-len(data) % 8)
syms = []
for name, (addr, n) in var_addr.items():
    syms.append((name, base + data_off + len(data)))
    data += struct.pack("<QQ", addr, n)
shstr = b"\0.go.buildinfo\0.shstrtab\0.symtab\0.strtab\0"
shstr_off = data_off + len(data)
strtab = bytearray(b"\0")
symtab = bytearray(bytes(24))
for name, value in syms:
    symtab += struct.pack("<IBBHQQ", len(strtab), 0x11, 0, 1, value, 16)
    strtab += name.encode() + b"\0"
symtab_off = (shstr_off + len(shstr) + 7) & ~7
strtab_off = symtab_off + len(symtab)
sh_off = (strtab_off + len(strtab) + 7) & ~7

phdrs = [(1, 5, 0, base, data_off), (1, 6, data_off, base + data_off, len(data))]
if a.interp:
    phdrs.append((3, 4, text_off, base + text_off, 27))
if a.dynamic:
    phdrs.append((2, 6, data_off, base + data_off, 16))
nsec = 0 if a.no_section else 3 if a.stripped else 5
eh = b"\x7fELF" + bytes([2, 1, 1]) + bytes(9)
eh += struct.pack("<HHIQQQIHHHHHH", a.etype, a.machine, 1, base, 64,
                  sh_off if nsec else 0, 0, 64, 56, len(phdrs), 64, nsec, 2 if nsec else 0)
f = bytearray(eh)
for t, fl, off, va, sz in phdrs:
    f += struct.pack("<IIQQQQQQ", t, fl, off, va, va, sz, sz, 0x1000)
f += b"\0" * (text_off - len(f)) + text
assert len(f) <= data_off, "text past the data segment"
f += b"\0" * (data_off - len(f)) + data + shstr
if nsec == 5:
    f += b"\0" * (symtab_off - len(f)) + symtab + strtab
if nsec:
    f += b"\0" * (sh_off - len(f))
    f += bytes(64)
    f += struct.pack("<IIQQQQIIQQ", 1, 1, 3, base + data_off + blob_rel, data_off + blob_rel, len(blob), 0, 0, 16, 0)
    f += struct.pack("<IIQQQQIIQQ", 15, 3, 0, 0, shstr_off, len(shstr), 0, 0, 1, 0)
if nsec == 5:
    f += struct.pack("<IIQQQQIIQQ", 25, 2, 0, 0, symtab_off, len(symtab), 4, 1, 8, 24)
    f += struct.pack("<IIQQQQIIQQ", 33, 3, 0, 0, strtab_off, len(strtab), 0, 0, 1, 0)
open(a.out, "wb").write(bytes(f))
EOF

commit=$(printf 'c%.0s' $(seq 40))
other=$(printf 'd%.0s' $(seq 40))
version=v0.0.0-test-$(printf 'e%.0s' $(seq 12))
tags="codec_cbor codec_json codec_msgpack pkcs8 frost qrdb_vlog webui"
ldflags="-w -X main.Version=$version -X main.GitCommit=$commit -X main.BuildDate=2026-01-01T00:00:00Z"
title="<title>xkms test console</title>"
envline="CGO_ENABLED=0 GOOS=linux GOARCH=arm64 GOAMD64=v1 GOARM64=v8.0 GOFLAGS= GOTOOLCHAIN=local"
good_env="CGO_ENABLED=0 GOOS=linux GOARCH=arm64 GOARM64=v8.0 -trimpath=true"
good_sets=(-buildmode=exe -compiler=gc "-tags=${tags// /,}" -trimpath=true CGO_ENABLED=0 GOARCH=arm64 GOARM64=v8.0 GOOS=linux)

# gen <file> [generator options...]: a binary with the good settings, the
# main.GitCommit and main.Version variables and the title bytes, unless the
# options add to or replace them (a later --set or --var wins). gen_blobs <file> <blob...>: the good settings, only these bytes.
gen() {
	local out=$1 s args=()
	shift
	for s in "${good_sets[@]}"; do args+=(--set="$s"); done
	python3 "$GEN" "$out" "${args[@]}" --var "main.GitCommit=$commit" --var "main.Version=$version" \
		--blob "$title" "$@"
}
gen_blobs() {
	local out=$1 s args=()
	shift
	for s in "${good_sets[@]}"; do args+=(--set="$s"); done
	for s in "$@"; do args+=(--blob "$s"); done
	python3 "$GEN" "$out" "${args[@]}"
}

# drop_line <file> <prefix> [replacement]: rewrite <file> without the lines
# starting with <prefix>, or with <replacement> in their place.
drop_line() {
	local f=$1 p=$2 l
	while IFS= read -r l; do
		case $l in "$p"*) [ $# -lt 3 ] || echo "$3" ;; *) echo "$l" ;; esac
	done <"$f" >"$f.new"
	mv "$f.new" "$f"
}

# manifest <dir> [extra lines...]: manifest.txt with the hashes of the files in <dir>.
manifest() {
	local d=$1 f
	shift
	{
		echo "go-xkms-commit: $commit"
		echo "version: $version"
		echo "build-date: 2026-01-01T00:00:00Z"
		echo "go-pinned: go1.27.4"
		echo "go-version: go version go1.27.4 linux/amd64"
		echo "env: $envline "
		echo "flags: -trimpath -buildvcs=false -tags '$tags' -ldflags '$ldflags'"
		[ $# -eq 0 ] || printf '%s\n' "$@"
		for f in xkmsd xkmsctl host/xkmsctl; do
			[ -f "$d/$f" ] && echo "sha256: $(sha256sum "$d/$f" | cut -d' ' -f1)  $f"
		done
	} >"$d/manifest.txt"
}

# case_dir <name> <gen options for xkmsd...>: a build directory with a good xkmsctl.
case_dir() {
	local d="$TMP_ROOT/$1"
	shift
	mkdir -p "$d"
	gen "$d/xkmsd" "$@"
	gen "$d/xkmsctl" --path example.invalid/cmd/xkmsctl
	manifest "$d" "ui: web/dist embedded in xkmsd ($title), served at /ui/"
	D=$d
}

# set_version <dir> <version>: the manifest of <dir> expects <version>.
set_version() {
	drop_line "$1/manifest.txt" "version:" "version: $2"
	drop_line "$1/manifest.txt" "flags:" "flags: -trimpath -buildvcs=false -tags '$tags' -ldflags '${ldflags/$version/$2}'"
}
abbrev=${commit:0:12}

case_dir good
run python3 "$CHK" "$D"
check "a good xkmsd and xkmsctl pass every check" 0 \
	"OK sha256 xkmsd got=" "OK elf xkmsd got=class=2 data=1 machine=183 type=2 want=class=2 data=1 machine=183 type=2" \
	"OK static xkmsd got=none want=none" "OK buildinfo-go xkmsd got=go1.27.4 want=go1.27.4" \
	"OK buildinfo-tags xkmsd got=codec_cbor,codec_json,codec_msgpack,pkcs8,frost,qrdb_vlog,webui" \
	"INFO buildinfo-ldflags xkmsd got=(not-recorded-under-trimpath)" \
	"OK buildinfo-stamp xkmsd got=symtab:GitCommit=$commit,Version=$version want=GitCommit=$commit,Version=$version" \
	"OK buildinfo-env xkmsd got=CGO_ENABLED=0 GOOS=linux GOARCH=arm64 GOARM64=v8.0 -trimpath=true" \
	"OK buildinfo-vcs xkmsd got=none want=none" "OK ui xkmsd got=$title" \
	"INFO buildinfo-path xkmsd got=example.invalid/cmd/xkmsd" "INFO buildinfo-deps xkmsd got=2" \
	"INFO buildinfo-where xkmsd got=.go.buildinfo-section" \
	"OK buildinfo-env xkmsctl got=" "INFO buildinfo-path xkmsctl got=example.invalid/cmd/xkmsctl" \
	"OK manifest-env manifest got=$good_env want=$good_env" \
	"SUMMARY xkmsd-build-check: 18 ok, 0 failed, 10 info, 0 unbound"
expect "the good case prints no FAIL line" test "${OUT/FAIL /}" = "$OUT"

# The board build: the ldflags xkmsd-build.sh itself sets, with this test's
# values put in. A -s among them strips the fixture as the linker would.
board_ldflags=$(while IFS= read -r l; do
	case $l in 'ldflags="'*) l=${l#ldflags=\"} && echo "${l%\"}" && break ;; esac
done <"$BUILD")
expect "xkmsd-build.sh sets its ldflags on one ldflags= line" test -n "$board_ldflags"
board_ldflags=${board_ldflags//\$version/$version}
board_ldflags=${board_ldflags//\$commit/$commit}
board_ldflags=${board_ldflags//\$bdate/2026-01-01T00:00:00Z}
board_strip=()
case " $board_ldflags " in *" -s "*) board_strip=(--stripped) ;; esac
case_dir board-flags "${board_strip[@]}"
drop_line "$D/manifest.txt" "flags:" "flags: -trimpath -buildvcs=false -tags '$tags' -ldflags '$board_ldflags'"
run python3 "$CHK" "$D"
check "a binary built with xkmsd-build.sh's ldflags binds its stamp and passes" 0 \
	"OK buildinfo-stamp xkmsd got=symtab:GitCommit=$commit,Version=$version want=GitCommit=$commit,Version=$version" \
	"SUMMARY xkmsd-build-check: 18 ok, 0 failed, 10 info, 0 unbound"
expect "xkmsd-build.sh's ldflags keep -w (no DWARF)" test "${board_ldflags#-w }" != "$board_ldflags"
expect "xkmsd-build.sh's ldflags keep the symbol table (no -s)" test "${#board_strip[@]}" = 0

case_dir ldflags-recorded --set="-ldflags=$ldflags"
run python3 "$CHK" "$D"
check "a recorded -ldflags equal to the manifest's, quoting undone, passes" 0 \
	"OK buildinfo-ldflags xkmsd got='$ldflags' want='$ldflags'" \
	"OK buildinfo-stamp xkmsd got=ldflags:GitCommit=$commit,Version=$version"

case_dir x86 --machine 62
run python3 "$CHK" "$D"
check "an x86-64 e_machine fails" 1 "FAIL elf xkmsd got=class=2 data=1 machine=62 type=2 want=class=2 data=1 machine=183 type=2"

case_dir pie --etype 3
run python3 "$CHK" "$D"
check "an ET_DYN (PIE) e_type fails" 1 "FAIL elf xkmsd got=class=2 data=1 machine=183 type=3"

case_dir interp --interp
run python3 "$CHK" "$D"
check "a PT_INTERP program header fails static" 1 "FAIL static xkmsd got=PT_INTERP want=none"

case_dir dynamic --dynamic
run python3 "$CHK" "$D"
check "a PT_DYNAMIC program header fails static" 1 "FAIL static xkmsd got=PT_DYNAMIC want=none"

case_dir cgo --set=CGO_ENABLED=1
run python3 "$CHK" "$D"
check "CGO_ENABLED=1 fails" 1 "FAIL buildinfo-env xkmsd got=CGO_ENABLED=1 GOOS=linux"

case_dir goarm --set=GOARM64=v9.0
run python3 "$CHK" "$D"
check "a GOARM64 other than the manifest's fails" 1 "FAIL buildinfo-env xkmsd got=CGO_ENABLED=0 GOOS=linux GOARCH=arm64 GOARM64=v9.0 -trimpath=true"

# The manifest's own env: and flags: values are checked against the board
# settings and are what the binary is compared with: each case below changes
# only the manifest, never the binary.
case_dir menv-same
drop_line "$D/manifest.txt" "env:" "env: $envline"
run python3 "$CHK" "$D"
check "a manifest env: equal to the board settings and the binary passes" 0 \
	"OK manifest-env manifest got=$good_env want=$good_env" "OK buildinfo-env xkmsd got=$good_env want=$good_env"

case_dir menv-cgo
drop_line "$D/manifest.txt" "env:" "env: ${envline/CGO_ENABLED=0/CGO_ENABLED=1}"
run python3 "$CHK" "$D"
check "a manifest with CGO_ENABLED=1 fails" 1 \
	"FAIL manifest-env manifest got=CGO_ENABLED=1 GOOS=linux" \
	"FAIL buildinfo-env xkmsd got=$good_env want=CGO_ENABLED=1 GOOS=linux"

case_dir menv-goos
drop_line "$D/manifest.txt" "env:" "env: ${envline/GOOS=linux/GOOS=windows}"
run python3 "$CHK" "$D"
check "a manifest with GOOS=windows fails" 1 \
	"FAIL manifest-env manifest got=CGO_ENABLED=0 GOOS=windows GOARCH=arm64" \
	"FAIL buildinfo-env xkmsd got=$good_env want=CGO_ENABLED=0 GOOS=windows"

case_dir menv-goarch
drop_line "$D/manifest.txt" "env:" "env: ${envline/GOARCH=arm64/GOARCH=amd64}"
run python3 "$CHK" "$D"
check "a manifest with GOARCH=amd64 fails" 1 \
	"FAIL manifest-env manifest got=CGO_ENABLED=0 GOOS=linux GOARCH=amd64" \
	"FAIL buildinfo-env xkmsd got=$good_env want=CGO_ENABLED=0 GOOS=linux GOARCH=amd64"

case_dir menv-nogoarm
drop_line "$D/manifest.txt" "env:" "env: ${envline/GOARM64=v8.0 /}"
run python3 "$CHK" "$D"
check "a manifest env: without GOARM64 fails" 1 \
	"FAIL manifest-env manifest got=CGO_ENABLED=0 GOOS=linux GOARCH=arm64 GOARM64=(absent) -trimpath=true" \
	"FAIL buildinfo-env xkmsd got=$good_env want=CGO_ENABLED=0 GOOS=linux GOARCH=arm64 GOARM64=(not-in-manifest) -trimpath=true"

case_dir menv-goarm
drop_line "$D/manifest.txt" "env:" "env: ${envline/GOARM64=v8.0/GOARM64=v9.0}"
run python3 "$CHK" "$D"
check "a manifest GOARM64 other than the build script's fails" 1 \
	"FAIL manifest-env manifest got=CGO_ENABLED=0 GOOS=linux GOARCH=arm64 GOARM64=v9.0 -trimpath=true want=$good_env"

case_dir mflags-notrimpath
drop_line "$D/manifest.txt" "flags:" "flags: -buildvcs=false -tags '$tags' -ldflags '$ldflags'"
run python3 "$CHK" "$D"
check "a manifest flags: without -trimpath fails" 1 \
	"FAIL manifest-env manifest got=CGO_ENABLED=0 GOOS=linux GOARCH=arm64 GOARM64=v8.0 -trimpath=(absent)" \
	"FAIL buildinfo-env xkmsd got=$good_env want=CGO_ENABLED=0 GOOS=linux GOARCH=arm64 GOARM64=v8.0 -trimpath=(not-in-manifest)"

case_dir mflags-notags
drop_line "$D/manifest.txt" "flags:" "flags: -trimpath -buildvcs=false -ldflags '$ldflags'"
run python3 "$CHK" "$D"
check "a manifest flags: without -tags fails" 1 \
	"FAIL buildinfo-tags xkmsd got=${tags// /,} want=(not-in-manifest)"

case_dir tag --set="-tags=codec_cbor,codec_json,codec_msgpack,pkcs8,qrdb_vlog,webui"
run python3 "$CHK" "$D"
check "one tag missing fails" 1 \
	"FAIL buildinfo-tags xkmsd got=codec_cbor,codec_json,codec_msgpack,pkcs8,qrdb_vlog,webui want=codec_cbor,codec_json,codec_msgpack,pkcs8,frost,qrdb_vlog,webui"

case_dir gover --go go1.27.3
run python3 "$CHK" "$D"
check "a different go line fails" 1 "FAIL buildinfo-go xkmsd got=go1.27.3 want=go1.27.4"

case_dir commit --set="-ldflags=${ldflags/$commit/$other}"
run python3 "$CHK" "$D"
check "a different commit in -X main.GitCommit fails" 1 \
	"FAIL buildinfo-stamp xkmsd got=ldflags:GitCommit=$other,Version=$version" "FAIL buildinfo-ldflags xkmsd"

d="$TMP_ROOT/nostamp"
mkdir -p "$d"
gen_blobs "$d/xkmsd" "$title"
gen "$d/xkmsctl"
manifest "$d"
run python3 "$CHK" "$d"
check "a -trimpath binary without the commit and version bytes fails the stamp" 1 \
	"FAIL buildinfo-stamp xkmsd got=symtab:GitCommit=(absent),Version=(absent)" "FAIL ui xkmsd got=(no-ui-line) want=<title>(tag-webui)"

# The stamp is bound to its variable: an expected value found only inside
# another string, or as the prefix of the stamped one, does not pass.
case_dir abbrev --drop-var main.Version
set_version "$D" "$abbrev"
run python3 "$CHK" "$D"
check "main.Version absent while main.GitCommit contains the expected abbreviated version fails" 1 \
	"FAIL buildinfo-stamp xkmsd got=symtab:GitCommit=$commit,Version=(absent) want=GitCommit=$commit,Version=$abbrev"

case_dir prefix --var "main.Version=$version-dirty"
run python3 "$CHK" "$D"
check "an expected version that is only a prefix of main.Version fails" 1 \
	"FAIL buildinfo-stamp xkmsd got=symtab:GitCommit=$commit,Version=$version-dirty want=GitCommit=$commit,Version=$version"

case_dir wrongver --var main.Version=v9.9.9 --blob "$version"
run python3 "$CHK" "$D"
check "a wrong main.Version fails though the expected bytes are elsewhere and the commit is right" 1 \
	"FAIL buildinfo-stamp xkmsd got=symtab:GitCommit=$commit,Version=v9.9.9 want=GitCommit=$commit,Version=$version"

# Stripped (-s): no symbols to bind the values, so at best UNBOUND, never OK.
case_dir stripped --stripped
run python3 "$CHK" "$D"
check "a stripped binary with exact string headers is UNBOUND and exits 1" 1 \
	"UNBOUND buildinfo-stamp xkmsd got=stripped:GitCommit=exact-header,Version=exact-header" \
	"SUMMARY xkmsd-build-check: 17 ok, 0 failed, 10 info, 1 unbound"

case_dir stripped-decoy --stripped --drop-var main.GitCommit --drop-var main.Version \
	--var "main.Decoy1=$commit" --var "main.Decoy2=$version"
run python3 "$CHK" "$D"
check "a stripped binary whose expected strings are only in unrelated variables is UNBOUND, not 0" 1 \
	"UNBOUND buildinfo-stamp xkmsd got=stripped:GitCommit=exact-header,Version=exact-header" \
	"0 failed, 10 info, 1 unbound"

# The option that once let an unbound stamp exit 0 is gone: an argument error.
removed_opt="--accept-unbound"
removed_opt+="-stamp"
run python3 "$CHK" "$removed_opt" "$D"
check "the removed option is an argument error" 2 "unrecognized arguments: $removed_opt"

case_dir stripped-abbrev --stripped --drop-var main.Version
set_version "$D" "$abbrev"
run python3 "$CHK" "$D"
check "a stripped binary with no exact header for the version fails" 1 \
	"FAIL buildinfo-stamp xkmsd got=stripped:GitCommit=exact-header,Version=(no-exact-header)"

case_dir stripped-prefix --stripped --var "main.Version=$version-dirty"
run python3 "$CHK" "$D"
check "a stripped binary whose version string only starts with the expected one fails" 1 \
	"FAIL buildinfo-stamp xkmsd got=stripped:GitCommit=exact-header,Version=(no-exact-header)"

case_dir vcs --set="vcs.revision=$commit"
run python3 "$CHK" "$D"
check "a vcs.revision key fails, named" 1 "FAIL buildinfo-vcs xkmsd got=vcs.revision want=none"

case_dir hash
printf 'x' >>"$D/xkmsctl"
run python3 "$CHK" "$D"
check "a hash mismatch fails" 1 "FAIL sha256 xkmsctl got="

case_dir notitle
gen_blobs "$D/xkmsd" "$commit" "$version"
manifest "$D" "ui: web/dist embedded in xkmsd ($title), served at /ui/"
run python3 "$CHK" "$D"
check "a ui line whose title is absent from xkmsd fails" 1 "FAIL ui xkmsd got=(absent) want=$title"

# The ui: line and the tag webui agree, in both directions.
case_dir uinone
manifest "$D" "ui: none"
run python3 "$CHK" "$D"
check "ui: none beside the tag webui fails" 1 "FAIL ui xkmsd got=none want=<title>(tag-webui)" ", 1 failed, "

alltags=$tags
tags="${alltags% webui} noui"
case_dir headless --set="-tags=${tags// /,}"
gen "$D/xkmsctl" --path example.invalid/cmd/xkmsctl --set="-tags=${tags// /,}"
manifest "$D" "ui: none"
run python3 "$CHK" "$D"
check "ui: none beside tags without webui passes" 0 "OK ui xkmsd got=none want=none" ", 0 failed, "
manifest "$D" "ui: web/dist embedded in xkmsd ($title), served at /ui/"
run python3 "$CHK" "$D"
check "a console line beside tags without webui fails" 1 \
	"FAIL ui xkmsd got=web/dist embedded in xkmsd ($title), served at /ui/ want=none(no-tag-webui)" ", 1 failed, "
manifest "$D"
run python3 "$CHK" "$D"
check "no ui: line beside tags without webui is INFO" 0 "INFO ui xkmsd got=(no-ui-line)"
tags=$alltags

case_dir nosection --no-section
run python3 "$CHK" "$D"
check "the blob is found by its aligned magic when the section header is absent" 1 \
	"INFO buildinfo-where xkmsd got=first-writable-PT_LOAD" "OK buildinfo-go xkmsd got=go1.27.4" \
	"UNBOUND buildinfo-stamp xkmsd got=stripped:" "0 failed, 10 info, 1 unbound"

case_dir hostctl
mkdir -p "$D/host"
gen "$D/host/xkmsctl" --machine 62
manifest "$D" "ui: web/dist embedded in xkmsd ($title), served at /ui/" \
	"host-xkmsctl: GOOS/GOARCH linux/amd64, CGO_ENABLED=0, same flags and ldflags"
run python3 "$CHK" "$D"
check "a listed host/xkmsctl with its hash passes" 0 "OK sha256 host/xkmsctl got="
printf 'x' >>"$D/host/xkmsctl"
run python3 "$CHK" "$D"
check "a listed host/xkmsctl with a wrong hash fails" 1 "FAIL sha256 host/xkmsctl got="

# The required GOARM64 comes from the build script beside the checker; a
# fixture tree (a copy of the checker and its own build script) is the only
# way to give it another one.
case_dir scriptgoarm
FX="$TMP_ROOT/fixture-repo"
mkdir -p "$FX/scripts/xkms"
cp "$CHK" "$FX/scripts/xkmsd-build-check.py"
printf '%s\n' 'GOARM64=v8.2' >"$FX/scripts/xkms/xkmsd-build.sh"
run python3 -I "$FX/scripts/xkmsd-build-check.py" "$D"
check "the required GOARM64 is the one the checker's build script sets" 1 \
	"FAIL manifest-env manifest got=$good_env want=CGO_ENABLED=0 GOOS=linux GOARCH=arm64 GOARM64=v8.2 -trimpath=true"
printf '%s\n' 'true' >"$FX/scripts/xkms/xkmsd-build.sh"
run python3 -I "$FX/scripts/xkmsd-build-check.py" "$D"
check "a build script that sets no GOARM64 exits 2" 2 "no GOARM64 in"
rm "$FX/scripts/xkms/xkmsd-build.sh"
run python3 -I "$FX/scripts/xkmsd-build-check.py" "$D"
check "a missing build script exits 2" 2 "cannot read build script"

# Inputs the checker cannot judge: exit 2, nothing on stdout.
case_dir nocommit
drop_line "$D/manifest.txt" "go-xkms-commit:"
run python3 "$CHK" "$D"
check "a manifest without go-xkms-commit exits 2, naming it" 2 "missing manifest key go-xkms-commit"

# A repeated key leaves no single value to check: exit 2, whichever line came first.
case_dir dupenv
drop_line "$D/manifest.txt" "env:" "env: $envline
env: ${envline/CGO_ENABLED=0/CGO_ENABLED=1}"
run python3 "$CHK" "$D"
check "a second, contradicting env: line exits 2, naming the key" 2 "repeated manifest key env"
expect "a repeated env: line prints no check or SUMMARY line" test "${OUT/SUMMARY /}" = "$OUT"

case_dir dupversion
drop_line "$D/manifest.txt" "version:" "version: $version
version: $version"
run python3 "$CHK" "$D"
check "a repeated version: line, even with the same value, exits 2" 2 "repeated manifest key version"

case_dir dupsha
echo "sha256: $(printf 'f%.0s' $(seq 64))  xkmsd" >>"$D/manifest.txt"
run python3 "$CHK" "$D"
check "a repeated sha256 line for one file exits 2, naming the file" 2 "repeated manifest sha256 line for xkmsd"

# Every manifest line is one the checker verifies; any other line would go unchecked,
# so the manifest is unusable: exit 2, nothing on stdout.
ff=$(printf 'f%.0s' $(seq 64))
unusable() { # unusable <case> <manifest line> <description> <message>
	case_dir "$1"
	printf '%s\n' "$2" >>"$D/manifest.txt"
	run python3 "$CHK" "$D"
	check "$3 exits 2" 2 "$4"
	expect "$3 prints no SUMMARY line" test "${OUT/SUMMARY /}" = "$OUT"
}
unusable shaextra "sha256: $ff  extra.bin" "a sha256 line for a file the checker does not verify" \
	"unsupported manifest sha256 entry 'extra.bin'"
unusable shahosttypo "sha256: $ff  host/xkmsct1" "a sha256 line for a misspelled host client" \
	"unsupported manifest sha256 entry 'host/xkmsct1'"
unusable shaup "sha256: $ff  ../xkmsd" "a sha256 line for a path above the build directory" \
	"unsupported manifest sha256 entry '../xkmsd'"
unusable shaabs "sha256: $ff  /bin/sh" "a sha256 line for an absolute path" \
	"unsupported manifest sha256 entry '/bin/sh'"
unusable shadot "sha256: $ff  ./xkmsd" "a sha256 line for ./xkmsd" \
	"unsupported manifest sha256 entry './xkmsd'"
unusable shashort "sha256: fff  xkmsctl" "a sha256 line with a short digest" "is not 'sha256: <64 hex>  <file>'"
unusable shaupper "sha256: ${ff^^}  xkmsctl" "a sha256 line with an upper-case digest" "is not 'sha256: <64 hex>  <file>'"
unusable shaonespace "sha256: $ff xkmsctl" "a sha256 line with one space before the name" "is not 'sha256: <64 hex>  <file>'"
unusable shathree "sha256: $ff  xkmsctl extra" "a sha256 line with a third field" "is not 'sha256: <64 hex>  <file>'"
unusable shanoname "sha256: $ff" "a sha256 line with no file name" "is not 'sha256: <64 hex>  <file>'"
unusable nocolon "sha256 $ff  xkmsctl" "a line without ': '" "is not 'key: value'"
unusable blank "" "a blank line" "is not 'key: value'"
unusable nokey ": value" "a line with an empty key" "is not 'key: value'"
unusable unknownkey "go-xkms-comit: $commit" "an unknown (misspelled) key" "unknown manifest key 'go-xkms-comit'"
unusable indented " version: $version" "an indented key" "unknown manifest key ' version'"

case_dir crlf
drop_line "$D/manifest.txt" "version:" "version: $version"$'\r'
run python3 "$CHK" "$D"
check "a line ending in CR LF exits 2" 2 "holds a control character"

case_dir notutf8
printf 'source: \377\n' >>"$D/manifest.txt"
run python3 "$CHK" "$D"
check "a manifest that is not UTF-8 exits 2" 2 "not UTF-8 text"

# The env: and flags: lines: every word is read, one value per name.
case_dir envdup
drop_line "$D/manifest.txt" "env:" "env: $envline CGO_ENABLED=1"
run python3 "$CHK" "$D"
check "an env: line naming CGO_ENABLED twice exits 2" 2 "manifest env: repeated CGO_ENABLED"

case_dir envword
drop_line "$D/manifest.txt" "env:" "env: $envline CGO_ENABLED"
run python3 "$CHK" "$D"
check "an env: word that is not NAME=value exits 2" 2 "manifest env: word 'CGO_ENABLED' is not NAME=value"

case_dir flagsdup
drop_line "$D/manifest.txt" "flags:" "flags: -trimpath -buildvcs=false -tags '$tags' -ldflags '$ldflags' --ldflags='-s'"
run python3 "$CHK" "$D"
check "a flags: line with -ldflags and --ldflags exits 2" 2 "manifest flags: repeated -ldflags"

case_dir flagstagsdup
drop_line "$D/manifest.txt" "flags:" "flags: -trimpath -buildvcs=false -tags=other -tags '$tags' -ldflags '$ldflags'"
run python3 "$CHK" "$D"
check "a flags: line with -tags twice exits 2" 2 "manifest flags: repeated -tags"

case_dir flagstrimdup
drop_line "$D/manifest.txt" "flags:" "flags: -trimpath -buildvcs=false -tags '$tags' -ldflags '$ldflags' -trimpath=false"
run python3 "$CHK" "$D"
check "a flags: line with -trimpath twice exits 2" 2 "manifest flags: repeated -trimpath"

case_dir flagsnovalue
drop_line "$D/manifest.txt" "flags:" "flags: -trimpath -buildvcs=false -ldflags '$ldflags' -tags"
run python3 "$CHK" "$D"
check "a flags: line ending in -tags with no value exits 2" 2 "manifest flags: -tags has no value"

case_dir flagsdashdash
drop_line "$D/manifest.txt" "flags:" "flags: --trimpath -buildvcs=false --tags '$tags' --ldflags='$ldflags'"
run python3 "$CHK" "$D"
check "a flags: line in the --name form is read as -name" 0 "SUMMARY"

# Checked files resolve inside the build directory: a symbolic link out of it is
# not the build output the manifest describes.
mkdir -p "$TMP_ROOT/elsewhere"
case_dir linkhost
gen "$TMP_ROOT/elsewhere/xkmsctl" --machine 62
ln -s "$TMP_ROOT/elsewhere" "$D/host"
manifest "$D" "host-xkmsctl: GOOS/GOARCH linux/amd64, CGO_ENABLED=0, same flags and ldflags"
run python3 "$CHK" "$D"
check "a host/ directory linked out of the build directory exits 2" 2 "resolves outside the build directory"

case_dir linkxkmsd
mv "$D/xkmsd" "$TMP_ROOT/elsewhere/xkmsd"
ln -s "$TMP_ROOT/elsewhere/xkmsd" "$D/xkmsd"
run python3 "$CHK" "$D"
check "an xkmsd linked out of the build directory exits 2" 2 "resolves outside the build directory"

case_dir linkmanifest
mv "$D/manifest.txt" "$TMP_ROOT/elsewhere/manifest.txt"
ln -s "$TMP_ROOT/elsewhere/manifest.txt" "$D/manifest.txt"
run python3 "$CHK" "$D"
check "a manifest.txt linked out of the build directory exits 2" 2 "resolves outside the build directory"

case_dir linkinside
mv "$D/xkmsctl" "$D/xkmsctl.real"
ln -s xkmsctl.real "$D/xkmsctl"
run python3 "$CHK" "$D"
check "an xkmsctl linked to a file inside the build directory is still checked" 0 "OK sha256 xkmsctl got="

case_dir notelf
printf 'not an executable\n' >"$D/xkmsd"
manifest "$D"
run python3 "$CHK" "$D"
check "a non-ELF xkmsd exits 2" 2 "is not an ELF file"

case_dir nobuildinfo --no-buildinfo
run python3 "$CHK" "$D"
check "a binary with no build information exits 2" 2 "no build information in the .go.buildinfo section"

case_dir oldformat --old-format
run python3 "$CHK" "$D"
check "the pre-Go 1.18 pointer format exits 2 as unsupported" 2 "unsupported build information format"

run python3 "$CHK" "$TMP_ROOT/does-not-exist"
check "a missing directory exits 2" 2 "is not a directory"

run python3 "$CHK" --frobnicate "$TMP_ROOT/good"
check "an unknown option exits 2" 2 "unrecognized arguments: --frobnicate"

run python3 "$CHK" --help
check "--help exits 0" 0 "usage: xkmsd-build-check"
case $OUT in
*"-script"*) fail "--help offers no option to replace the build script" ;;
*) pass "--help offers no option to replace the build script" ;;
esac

# The build script still writes what the checker reads (read-only grep).
for key in go-xkms-commit version go-pinned go-version env flags sha256; do
	expect "xkmsd-build.sh still writes the manifest key $key:" grep -qE "echo \"$key: " "$BUILD"
done
expect "xkmsd-build.sh still builds with -trimpath -buildvcs=false" \
	grep -qF "cleango build -trimpath -buildvcs=false -tags \"\$tags\"" "$BUILD"
expect "xkmsd-build.sh still records -trimpath -buildvcs=false in flags:" \
	grep -qF "echo \"flags: -trimpath -buildvcs=false -tags '\$tags' -ldflags '\$ldflags'\"" "$BUILD"
expect "xkmsd-build.sh still sets GOARM64 in buildenv" grep -qE '^[[:space:]]+GOAMD64=v1 GOARM64=' "$BUILD"

# --repro: the output root of xkmsd-build.sh --repro, repro-1/<commit> and
# repro-2/<commit>, each a build directory whose env: line names its own GOCACHE
# and GOPATH.
# repro_root <name>: two identical good builds; R is the root.
repro_root() {
	local n
	R="$TMP_ROOT/$1"
	case_dir "$1-src"
	for n in 1 2; do
		mkdir -p "$R/repro-$n"
		cp -R "$D" "$R/repro-$n/$commit"
		drop_line "$R/repro-$n/$commit/manifest.txt" "env:" "env: $envline GOPATH=build/go-xkms/gopath-repro-$n GOCACHE=build/go-xkms/gocache-repro-$n"
	done
}
repro_root repro-good
run python3 "$CHK" --repro "$R"
check "repro: two identical builds, GOCACHE and GOPATH apart, pass" 0 \
	"OK repro-build repro-1 got=repro-1/$commit want=one build directory" \
	"OK repro-build repro-2 got=repro-2/$commit" \
	"OK repro-manifest manifest got=identical-but-GOCACHE-GOPATH want=identical-but-GOCACHE-GOPATH" \
	"OK repro-gocache manifest got=build/go-xkms/gocache-repro-1,build/go-xkms/gocache-repro-2 want=two-distinct-values" \
	"OK repro-gopath manifest got=build/go-xkms/gopath-repro-1,build/go-xkms/gopath-repro-2 want=two-distinct-values" \
	"OK repro-sha256 xkmsd got=" "OK repro-sha256 xkmsctl got=" \
	"SUMMARY xkmsd-build-check: 7 ok, 0 failed, 0 info, 0 unbound"
expect "repro: the good pair prints no FAIL line" test "${OUT/FAIL /}" = "$OUT"

repro_root repro-hash
printf 'x' >>"$R/repro-2/$commit/xkmsctl"
manifest "$R/repro-2/$commit" "ui: web/dist embedded in xkmsd ($title), served at /ui/"
drop_line "$R/repro-2/$commit/manifest.txt" "env:" "env: $envline GOPATH=build/go-xkms/gopath-repro-2 GOCACHE=build/go-xkms/gocache-repro-2"
run python3 "$CHK" --repro "$R"
check "repro: a binary whose hash differs fails, named" 1 \
	"FAIL repro-sha256 xkmsctl got=$(sha256sum "$R/repro-2/$commit/xkmsctl" | cut -d' ' -f1) want=$(sha256sum "$R/repro-1/$commit/xkmsctl" | cut -d' ' -f1)" \
	"OK repro-sha256 xkmsd got=" "FAIL repro-manifest manifest got=differs:sha256"

repro_root repro-env
drop_line "$R/repro-2/$commit/manifest.txt" "env:" "env: ${envline/GOFLAGS=/GOFLAGS=-mod=mod} GOPATH=build/go-xkms/gopath-repro-2 GOCACHE=build/go-xkms/gocache-repro-2"
run python3 "$CHK" --repro "$R"
check "repro: an env: value other than GOCACHE and GOPATH that differs fails" 1 \
	"FAIL repro-manifest manifest got=differs:env want=identical-but-GOCACHE-GOPATH" "OK repro-sha256 xkmsd got="

repro_root repro-other
drop_line "$R/repro-2/$commit/manifest.txt" "build-date:" "build-date: 2026-02-02T00:00:00Z"
run python3 "$CHK" --repro "$R"
check "repro: any other manifest line that differs fails, named" 1 "FAIL repro-manifest manifest got=differs:build-date"

repro_root repro-samecache
drop_line "$R/repro-2/$commit/manifest.txt" "env:" "env: $envline GOPATH=build/go-xkms/gopath-repro-2 GOCACHE=build/go-xkms/gocache-repro-1"
run python3 "$CHK" --repro "$R"
check "repro: two builds that shared one GOCACHE fail" 1 \
	"FAIL repro-gocache manifest got=build/go-xkms/gocache-repro-1,build/go-xkms/gocache-repro-1 want=two-distinct-values" \
	"OK repro-gopath manifest got=build/go-xkms/gopath-repro-1,build/go-xkms/gopath-repro-2 want=two-distinct-values"

repro_root repro-samegopath
drop_line "$R/repro-2/$commit/manifest.txt" "env:" "env: $envline GOPATH=build/go-xkms/gopath-repro-1 GOCACHE=build/go-xkms/gocache-repro-2"
run python3 "$CHK" --repro "$R"
check "repro: two builds that shared one GOPATH fail" 1 \
	"FAIL repro-gopath manifest got=build/go-xkms/gopath-repro-1,build/go-xkms/gopath-repro-1 want=two-distinct-values" \
	"OK repro-gocache manifest got=build/go-xkms/gocache-repro-1,build/go-xkms/gocache-repro-2" \
	"OK repro-manifest manifest got=identical-but-GOCACHE-GOPATH"

repro_root repro-nogopath
drop_line "$R/repro-2/$commit/manifest.txt" "env:" "env: $envline GOCACHE=build/go-xkms/gocache-repro-2"
run python3 "$CHK" --repro "$R"
check "repro: a build whose env: has no GOPATH fails" 1 \
	"FAIL repro-gopath manifest got=build/go-xkms/gopath-repro-1,(absent) want=two-distinct-values"

repro_root repro-missing
rm -rf "$R/repro-2"
run python3 "$CHK" --repro "$R"
check "repro: a missing repro-2 fails, named" 1 \
	"OK repro-build repro-1 got=repro-1/$commit" "FAIL repro-build repro-2 got=(missing) want=one build directory" \
	"SUMMARY xkmsd-build-check: 1 ok, 1 failed, 0 info, 0 unbound"

repro_root repro-two
cp -R "$R/repro-2/$commit" "$R/repro-2/$other"
run python3 "$CHK" --repro "$R"
check "repro: a repro-2 with two build directories fails" 1 "FAIL repro-build repro-2 got=(2 build directories)"

repro_root repro-hostonly
mkdir -p "$R/repro-1/$commit/host"
gen "$R/repro-1/$commit/host/xkmsctl" --machine 62
run python3 "$CHK" --repro "$R"
check "repro: a host client in one build only fails" 1 "FAIL repro-sha256 host/xkmsctl got=(missing) want="

repro_root repro-nomanifest
rm "$R/repro-2/$commit/manifest.txt"
run python3 "$CHK" --repro "$R"
check "repro: a build without its manifest exits 2" 2 "missing manifest.txt in"

# The recorded --repro runs in build-check.md. A | File | Build 1 SHA-256 | Build 2 SHA-256 | table follows "(exit 0):" or "(exit 1):"; its two hashes differ only after (exit 1).
# A | Tags in the manifest | `ui:` line | File | SHA-256 | table holds one hash per row. Every hash is 64 lower-case hex in backquotes.
TABLES="$TMP_ROOT/hash_tables.py"
cat >"$TABLES" <<'EOF'
import re, sys

lines = open(sys.argv[1], encoding="utf-8").read().split("\n")
head = re.compile(r"^\| File \| Build 1 SHA-256 \| Build 2 SHA-256 \|$")
sep = re.compile(r"^\|(---\|){3}$")
tag_head = re.compile(r"^\| Tags in the manifest \| `ui:` line \| File \| SHA-256 \|$")
tag_sep = re.compile(r"^\|(---\|){4}$")
cell = re.compile(r"^`([0-9a-f]{64})`$")
bad, tables, rows = [], 0, 0
for i, line in enumerate(lines):
    if tag_head.match(line):
        if i + 1 >= len(lines) or not tag_sep.match(lines[i + 1]):
            bad.append(f"line {i + 2}: no separator row")
            continue
        k = i + 2
        while k < len(lines) and lines[k].startswith("|"):
            cells = [c.strip() for c in lines[k].strip()[1:-1].split("|")]
            if len(cells) != 4 or not cell.match(cells[3]):
                bad.append(f"line {k + 1}: not a 64 lower-case hex hash in the fourth of four cells")
            k += 1
        if k == i + 2:
            bad.append(f"line {i + 1}: table has no rows")
        continue
    if not head.match(line):
        continue
    tables += 1
    j = i - 1
    while j >= 0 and not lines[j].strip():
        j -= 1
    intro = lines[j].rstrip() if j >= 0 else ""
    if intro.endswith("(exit 0):"):
        recorded_fail = False
    elif intro.endswith("(exit 1):"):
        recorded_fail = True
    else:
        bad.append(f"line {i + 1}: table not introduced by '(exit 0):' or '(exit 1):'")
        continue
    if i + 1 >= len(lines) or not sep.match(lines[i + 1]):
        bad.append(f"line {i + 2}: no separator row")
        continue
    k, n = i + 2, 0
    while k < len(lines) and lines[k].startswith("|"):
        cells = [c.strip() for c in lines[k].strip()[1:-1].split("|")]
        hashes = [cell.match(c) for c in cells[1:]]
        if len(cells) != 3 or not all(hashes):
            bad.append(f"line {k + 1}: not two 64 lower-case hex hashes")
        elif hashes[0].group(1) != hashes[1].group(1) and not recorded_fail:
            bad.append(f"line {k + 1}: {cells[0]} differs in a run recorded as exit 0")
        n += 1
        k += 1
    if n == 0:
        bad.append(f"line {i + 1}: table has no rows")
    rows += n
if tables == 0:
    bad.append("no hash table")
for b in bad:
    print("BAD", b)
print(f"tables={tables} rows={rows}")
sys.exit(1 if bad else 0)
EOF
DOC="$ROOT/docs/xkms-board/build-check.md"
run python3 -I "$TABLES" "$DOC"
check "build-check.md: every recorded repro hash table is well formed and equal" 0 "tables="

D="$TMP_ROOT/doc-hash-changed.md"
python3 -I - "$DOC" "$D" <<'EOF'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
m = re.search(r"\| `[0-9a-f]{64}` \| `([0-9a-f]{63})([0-9a-f])` \|", text)
last = "0" if m.group(2) != "0" else "1"
text = text[:m.start(2)] + last + text[m.end(2):]
open(sys.argv[2], "w", encoding="utf-8").write(text)
EOF
run python3 -I "$TABLES" "$D"
check "build-check.md: a copy with one build 2 hash changed fails" 1 "differs in a run recorded as exit 0"

D="$TMP_ROOT/doc-hash-short.md"
python3 -I - "$DOC" "$D" <<'EOF'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
m = re.search(r"\| `([0-9a-f]{64})` \| `[0-9a-f]{64}` \|", text)
text = text[:m.start(1)] + m.group(1)[:63].upper() + text[m.end(1):]
open(sys.argv[2], "w", encoding="utf-8").write(text)
EOF
run python3 -I "$TABLES" "$D"
check "build-check.md: a copy with a short upper-case hash fails" 1 "not two 64 lower-case hex hashes"

D="$TMP_ROOT/doc-tag-hash-short.md"
python3 -I - "$DOC" "$D" <<'EOF'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
m = re.search(r"\| `xkmsd` \| `([0-9a-f]{64})` \|$", text, re.M)
text = text[:m.start(1)] + m.group(1)[:63].upper() + text[m.end(1):]
open(sys.argv[2], "w", encoding="utf-8").write(text)
EOF
run python3 -I "$TABLES" "$D"
check "build-check.md: a copy with a short upper-case hash in the tags table fails" 1 "not a 64 lower-case hex hash"

D="$TMP_ROOT/doc-no-exit.md"
python3 -I - "$DOC" "$D" <<'EOF'
import sys
text = open(sys.argv[1], encoding="utf-8").read()
open(sys.argv[2], "w", encoding="utf-8").write(text.replace("(exit 0):", "(exit unknown):"))
EOF
run python3 -I "$TABLES" "$D"
check "build-check.md: a table with no recorded exit status fails" 1 "table not introduced by"

D="$TMP_ROOT/doc-recorded-fail.md"
python3 -I - "$DOC" "$D" <<'EOF'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read().replace("(exit 0):", "(exit 1):")
m = re.search(r"\| `[0-9a-f]{64}` \| `([0-9a-f]{63})([0-9a-f])` \|", text)
last = "0" if m.group(2) != "0" else "1"
open(sys.argv[2], "w", encoding="utf-8").write(text[:m.start(2)] + last + text[m.end(2):])
EOF
run python3 -I "$TABLES" "$D"
check "build-check.md: differing hashes of a run recorded as a FAIL pass" 0 "tables="

finish

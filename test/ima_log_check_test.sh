#!/usr/bin/env bash
# scripts/ima-log-check.py: the offline IMA measurement list checker (#284,
# board validation item 4 of docs/hsm-self-defence/ima.md). A fake root file
# system and synthetic ima-ng lists in a temp dir; no board, no kernel.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

cd "$ROOT" || exit 1
CHK=scripts/ima-log-check.py
T=$TMP_ROOT

# The fake root file system: xkmsd, its config, a symlink, a path with a
# space, a fifo (skipped).
R=$T/rootfs
mkdir -p "$R/usr/bin" "$R/etc/xkms" "$R/usr/lib" "$R/usr/share/doc dir"
printf 'xkmsd binary\n' >"$R/usr/bin/xkmsd"
printf 'listen: 127.0.0.1\n' >"$R/etc/xkms/xkmsd.yaml"
printf 'lib\n' >"$R/usr/lib/libc.so.6"
printf 'doc\n' >"$R/usr/share/doc dir/read me"
ln -s xkmsd "$R/usr/bin/xkmsd-link"
ln -s ../usr "$R/etc/usr-link"
mkfifo "$R/usr/lib/fifo"

# The list generator, independent of the checker. Each entry argument:
#   boot_aggregate            the zero sha256 boot_aggregate
#   PATH=FILE                 PATH with the sha256 of FILE
#   PATH=sha1:FILE            PATH with the sha1 of FILE
# Options: --bank B, --template NAME@N, --pcr P@N, --bad-digest N, --truncate K
# (bytes cut off the binary form), --replay FILE (writes the replay value).
cat >"$T/gen.py" <<'EOF'
import argparse, hashlib, struct, sys
p = argparse.ArgumentParser()
p.add_argument("ascii"); p.add_argument("binary")
p.add_argument("--bank", default="sha1")
p.add_argument("--template", default="")
p.add_argument("--pcr", default="")
p.add_argument("--bad-digest", type=int, default=0)
p.add_argument("--truncate", type=int, default=0)
p.add_argument("--replay")
p.add_argument("entries", nargs="+")
a = p.parse_args()
def at(opt):
    v, _, n = opt.rpartition("@")
    return (v, int(n)) if opt else (None, 0)
tname, tn = at(a.template)
pcrv, pn = at(a.pcr)
asc, binv = [], b""
pcr = bytes(hashlib.new(a.bank).digest_size)
for i, spec in enumerate(a.entries, 1):
    if spec == "boot_aggregate":
        path, algo, fd = "boot_aggregate", "sha256", bytes(32)
    else:
        path, _, src = spec.partition("=")
        algo = "sha256"
        if src.startswith("sha1:"):
            algo, src = "sha1", src[5:]
        fd = hashlib.new(algo, open(src, "rb").read()).digest()
    d = algo.encode() + b":\0" + fd
    path = path.replace(" ", "_")  # the kernel writes a space as "_"
    n = path.encode() + b"\0"
    data = struct.pack("<I", len(d)) + d + struct.pack("<I", len(n)) + n
    td = hashlib.new(a.bank, data).digest()
    if i == a.bad_digest:
        td = bytes([td[0] ^ 1]) + td[1:]
    pcr = hashlib.new(a.bank, pcr + td).digest()
    name = tname if i == tn else "ima-ng"
    pc = int(pcrv) if i == pn else 10
    asc.append(f"{pc} {td.hex()} {name} {algo}:{fd.hex()} {path}\n")
    nb = name.encode()
    binv += struct.pack("<I", pc) + td + struct.pack("<I", len(nb)) + nb + struct.pack("<I", len(data)) + data
if a.truncate:
    binv = binv[:-a.truncate]
open(a.ascii, "w").write("".join(asc))
open(a.binary, "wb").write(binv)
if a.replay:
    open(a.replay, "w").write(pcr.hex())
EOF
gen() { python3 "$T/gen.py" "$@"; }

GOOD=(boot_aggregate "/usr/bin/xkmsd=$R/usr/bin/xkmsd" "/etc/xkms/xkmsd.yaml=$R/etc/xkms/xkmsd.yaml"
	"/usr/lib/libc.so.6=$R/usr/lib/libc.so.6" "/usr/share/doc dir/read me=$R/usr/share/doc dir/read me")
REQ=(--require /usr/bin/xkmsd --require /etc/xkms/xkmsd.yaml)

# --- manifest ---
sha() { python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$1"; }
want=$(printf 'sha256:%s %s\n' \
	"$(sha "$R/etc/xkms/xkmsd.yaml")" /etc/xkms/xkmsd.yaml \
	"$(sha "$R/usr/bin/xkmsd")" /usr/bin/xkmsd \
	"$(sha "$R/usr/lib/libc.so.6")" /usr/lib/libc.so.6 \
	"$(sha "$R/usr/share/doc dir/read me")" "/usr/share/doc dir/read me")
run python3 "$CHK" manifest "$R"
expect_rc "manifest: regular files only, sorted bytewise, symlinks and fifo skipped" 0 &&
	expect "manifest: regular files only, sorted bytewise, symlinks and fifo skipped" [ "$OUT" = "$want" ]
first=$OUT
run env LC_ALL=C TZ=UTC0 python3 "$CHK" manifest "$R"
expect "manifest: output is stable across runs and locale" [ "$OUT" = "$first" ]
printf '%s\n' "$first" >"$T/manifest"

# --- the same list, ascii and binary ---
gen "$T/good.txt" "$T/good.bin" --replay "$T/good.replay" "${GOOD[@]}"
rep=$(cat "$T/good.replay")
run python3 "$CHK" check --log "$T/good.txt" --manifest "$T/manifest" --expect-bypass "${REQ[@]}"
check "ascii list against the manifest passes, replay as computed independently" 0 \
	"note: replay of PCR 10 (sha1): $rep" "note: required /usr/bin/xkmsd: sha256 matches the manifest" \
	"note: required /etc/xkms/xkmsd.yaml: sha256 matches the manifest" "ima-log-check: OK (5 entries, replay $rep)"
asc_out=$OUT
run python3 "$CHK" check --log "$T/good.bin" --manifest "$T/manifest" --expect-bypass "${REQ[@]}"
check "binary list (auto-detected) passes with the same replay" 0 "binary list, 5 entries" \
	"ima-log-check: OK (5 entries, replay $rep)"
expect "ascii and binary give the same findings but the format note" \
	[ "${asc_out#*$'\n'}" = "${OUT#*$'\n'}" ]
run python3 "$CHK" check --log "$T/good.bin" --format binary --pcr10 "$rep"
check "--pcr10 equal to the replay passes" 0 "note: the replay equals PCR 10"

# A known replay value: boot_aggregate alone, worked out here by hand.
ba=$(python3 -c 'import hashlib,struct
d=b"sha256:\0"+bytes(32); n=b"boot_aggregate\0"
t=hashlib.sha1(struct.pack("<I",len(d))+d+struct.pack("<I",len(n))+n).digest()
print(hashlib.sha1(bytes(20)+t).hexdigest())')
gen "$T/ba.txt" "$T/ba.bin" boot_aggregate
for f in ba.txt ba.bin; do
	run python3 "$CHK" check --log "$T/$f" --expect-bypass --pcr10 0000000000000000000000000000000000000000
	check "$f: known replay value of boot_aggregate alone, PCR 10 zeros in bypass" 0 \
		"note: replay of PCR 10 (sha1): $ba" "note: PCR 10 is zeros, as in TPM-bypass"
done
run python3 "$CHK" check --log "$T/ba.txt" --pcr10 0000000000000000000000000000000000000000
check "without --expect-bypass a zero PCR 10 does not equal the replay" 1 \
	"fail: the replay $ba is not PCR 10 0000000000000000000000000000000000000000"
run python3 "$CHK" check --log "$T/ba.txt" --expect-bypass --pcr10 "$ba"
check "a non-zero PCR 10 in bypass: something else extended it" 1 \
	"fail: PCR 10 is $ba, not zeros: something else extended PCR 10"

# The sha256 bank (a per-bank file).
gen "$T/b256.txt" "$T/b256.bin" --bank sha256 --replay "$T/b256.replay" "${GOOD[@]}"
for f in "b256.txt" "b256.bin --bank sha256"; do
	# shellcheck disable=SC2086
	run python3 "$CHK" check --log "$T/"$f --manifest "$T/manifest" "${REQ[@]}"
	check "sha256 bank ($f)" 0 "in the sha256 bank" "replay of PCR 10 (sha256): $(cat "$T/b256.replay")"
done

# --- an independent fixture in the kernel's format ---
# Static bytes, written field by field from the record that the pinned
# linux-imx (lf-6.18.37-2.1.0, the kernel_commit of
# platform-image/manifest.lock) writes, as docs/hsm-self-defence/
# ima-log-layout.md records it; not from the checker or gen.py above.
# ima_measurements_show (security/integrity/ima/ima_fs.c) writes per entry
# the PCR (u32), the template digest in the file's bank (sha1 for
# binary_runtime_measurements), the template name length (u32) and name, the
# template data length (u32) and data; every u32 little-endian on arm64. The
# template data is each field as a u32 length then its bytes
# (ima_template_lib.c): ima-ng is d-ng|n-ng, ima-sig d-ng|n-ng|sig; d-ng is
# "<algo>:" NUL then the digest; n-ng the path then NUL, a space written as
# "_"; sig the file's IMA signature, else its portable EVM signature, else
# empty. The template digests
# and PCR 10 are worked out here with sha1sum.
hexbin() { local h=$1 i; for ((i = 0; i < ${#h}; i += 2)); do printf '%b' "\\x${h:i:2}"; done; }
sha1hex() { hexbin "$1" | sha1sum | cut -c1-40; }
le32() { printf '%02x%02x%02x%02x' $(($1 & 255)) $(($1 >> 8 & 255)) $(($1 >> 16 & 255)) $(($1 >> 24 & 255)); }
Z32=0000000000000000000000000000000000000000000000000000000000000000
ABC=ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad # sha256 of "abc"
NIL=e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855 # sha256 of ""
expect "fixture: the file digests are sha256sum's" \
	[ "$(printf abc | sha256sum | cut -c1-64) $(printf '' | sha256sum | cut -c1-64)" = "$ABC $NIL" ]
KBIN="" KMUT=() KTH=()
field() { # label hex: one field of the binary list; remember its first byte
	[ -n "$2" ] && KMUT+=("$((${#KBIN} / 2)) $1")
	KBIN+=$2
}
kentry() { # n name-length name data-length (label hex)...
	local n=$1 nlen=$2 name=$3 dlen=$4 data="" th i
	shift 4
	local -a parts=("$@")
	for ((i = 1; i < ${#parts[@]}; i += 2)); do data+=${parts[i]}; done
	expect "fixture entry $n: template data length $dlen is the data's" [ "$(le32 $((${#data} / 2)))" = "$dlen" ]
	th=$(sha1hex "$data")
	KTH+=("$th")
	field "entry $n PCR" 0a000000
	field "entry $n template digest" "$th"
	field "entry $n template name length" "$nlen"
	field "entry $n template name" "$name"
	field "entry $n template data length" "$dlen"
	for ((i = 0; i < ${#parts[@]}; i += 2)); do field "entry $n ${parts[i]}" "${parts[i + 1]}"; done
}
# 1: ima-ng, boot_aggregate of zeros (TPM-bypass).
kentry 1 06000000 696d612d6e67 3f000000 \
	"d-ng length" 28000000 "d-ng algo" 7368613235363a00 "d-ng digest" "$Z32" \
	"n-ng length" 0f000000 "n-ng path" 626f6f745f61676772656761746500
# 2: ima-sig, /usr/bin/xkmsd, a 12-byte signature (digsig v2 header, sha256).
kentry 2 07000000 696d612d736967 4f000000 \
	"d-ng length" 28000000 "d-ng algo" 7368613235363a00 "d-ng digest" "$ABC" \
	"n-ng length" 0f000000 "n-ng path" 2f7573722f62696e2f786b6d736400 \
	"sig length" 0c000000 "sig" 030204deadbeef0003010203
# 3: ima-sig, "/etc/a b" written /etc/a_b, no signature (an empty sig field).
kentry 3 07000000 696d612d736967 3d000000 \
	"d-ng length" 28000000 "d-ng algo" 7368613235363a00 "d-ng digest" "$NIL" \
	"n-ng length" 09000000 "n-ng path" 2f6574632f615f6200 \
	"sig length" 00000000 "sig" ""
hexbin "$KBIN" >"$T/k.bin"
# The ASCII form: a space before every field, the empty sig too.
{
	printf '10 %s ima-ng sha256:%s boot_aggregate\n' "${KTH[0]}" "$Z32"
	printf '10 %s ima-sig sha256:%s /usr/bin/xkmsd 030204deadbeef0003010203\n' "${KTH[1]}" "$ABC"
	printf '10 %s ima-sig sha256:%s /etc/a_b \n' "${KTH[2]}" "$NIL"
} >"$T/k.txt"
printf 'sha256:%s %s\n' "$NIL" "/etc/a b" "$ABC" /usr/bin/xkmsd >"$T/k.manifest"
kpcr=0000000000000000000000000000000000000000
for th in "${KTH[@]}"; do kpcr=$(sha1hex "$kpcr$th"); done
for f in k.bin k.txt; do
	run python3 "$CHK" check --log "$T/$f" --manifest "$T/k.manifest" --strict \
		--require /usr/bin/xkmsd --require "/etc/a b" --pcr10 "$kpcr"
	check "kernel-format fixture $f: accepted, PCR 10 as sha1sum replays it" 0 \
		"note: entry 1: boot_aggregate is zeros" "note: the replay equals PCR 10" \
		"note: required /usr/bin/xkmsd: sha256 matches the manifest" \
		"note: required /etc/a b: sha256 matches the manifest" "ima-log-check: OK (3 entries, replay $kpcr)"
done
for m in "${KMUT[@]}"; do
	off=${m%% *}
	cp "$T/k.bin" "$T/km.bin"
	b=$(od -An -tu1 -j "$off" -N1 "$T/k.bin" | tr -d ' ')
	printf '%b' "\\x$(printf %02x $((b ^ 1)))" | dd of="$T/km.bin" bs=1 seek="$off" conv=notrunc status=none
	run python3 "$CHK" check --log "$T/km.bin" --format binary --manifest "$T/k.manifest" --pcr10 "$kpcr"
	check "kernel-format fixture, one byte changed in ${m#* }: rejected" 1 "fail: "
done
# Entry 1's template name length starts after the PCR (4 bytes) and the sha1
# template digest (20 bytes): hex offset 48. Written big-endian, or as a u16,
# it is not the kernel's record and the list must not parse.
expect "fixture: entry 1's template name length is at byte 24" [ "${KBIN:48:8}" = 06000000 ]
hexbin "${KBIN:0:48}00000006${KBIN:56}" >"$T/kbe.bin"
run python3 "$CHK" check --log "$T/kbe.bin" --format binary
check "kernel-format fixture, template name length big-endian: rejected" 1 \
	"fail: parse: entry 1: short record: template name of 100663296 bytes"
hexbin "${KBIN:0:48}0600${KBIN:56}" >"$T/k16.bin"
run python3 "$CHK" check --log "$T/k16.bin" --format binary
check "kernel-format fixture, template name length as a u16: rejected" 1 \
	"fail: parse: entry 1: short record: template name of"
printf 'sha256:%s %s\n' "$NIL" "/etc/a b" "$NIL" /etc/a_b "$ABC" /usr/bin/xkmsd >"$T/k2.manifest"
run python3 "$CHK" check --log "$T/k.txt" --manifest "$T/k2.manifest"
check "two manifest paths that the kernel writes alike fail" 1 \
	"fail: entry 3: /etc/a_b: more than one manifest path reads so (a space is written as _)"

# A violation as the kernel stores it: no template hash (a zero digest in
# the list), a d-ng field of the algorithm prefix and zeros, and all-0xff
# extended into PCR 10 in its place.
vdata="280000007368613235363a00${Z32}090000002f6574632f615f6200"
expect "violation fixture: template data length 57 is the data's" [ $((${#vdata} / 2)) = 57 ]
hexbin "${KBIN}0a000000$(printf '00%.0s' {1..20})06000000696d612d6e6739000000$vdata" >"$T/kv.bin"
{
	cat "$T/k.txt"
	printf '10 %s ima-ng sha256:%s /etc/a_b\n' "$(printf '00%.0s' {1..20})" "$Z32"
} >"$T/kv.txt"
vpcr=$(sha1hex "$kpcr$(printf 'ff%.0s' {1..20})")
for f in kv.bin kv.txt; do
	run python3 "$CHK" check --log "$T/$f" --pcr10 "$vpcr"
	check "kernel-format violation $f: parsed, failed as a violation, 0xff in the replay" 1 \
		"fail: entry 4: violation (zero template digest) for /etc/a_b" \
		"note: the replay equals PCR 10" "ima-log-check: FAIL (1 failed, 4 entries, replay $vpcr)"
done

# --- tampering ---
printf 'xkmsd binary, changed\n' >"$T/xkmsd.changed"
gen "$T/fh.txt" "$T/fh.bin" boot_aggregate "/usr/bin/xkmsd=$T/xkmsd.changed" "/etc/xkms/xkmsd.yaml=$R/etc/xkms/xkmsd.yaml"
for f in fh.txt fh.bin; do
	run python3 "$CHK" check --log "$T/$f" --manifest "$T/manifest" --expect-bypass "${REQ[@]}"
	check "$f: a file hash that is not the manifest's fails" 1 \
		"fail: entry 2: /usr/bin/xkmsd: sha256 $(sha "$T/xkmsd.changed"), the manifest has $(sha "$R/usr/bin/xkmsd")" \
		"fail: required /usr/bin/xkmsd is in the list without the manifest's sha256" "ima-log-check: FAIL (2 failed"
done
gen "$T/td.txt" "$T/td.bin" --bad-digest 2 "${GOOD[@]}"
for f in td.txt td.bin; do
	run python3 "$CHK" check --log "$T/$f"
	check "$f: a template digest that is not the hash of its data fails" 1 \
		"fail: entry 2: template digest" "is not the sha1 of its template data"
done
gen "$T/ro.txt" "$T/ro.bin" --replay "$T/ro.replay" boot_aggregate \
	"/etc/xkms/xkmsd.yaml=$R/etc/xkms/xkmsd.yaml" "/usr/bin/xkmsd=$R/usr/bin/xkmsd" \
	"/usr/lib/libc.so.6=$R/usr/lib/libc.so.6" "/usr/share/doc dir/read me=$R/usr/share/doc dir/read me"
run python3 "$CHK" check --log "$T/ro.txt" --pcr10 "$rep"
check "reordered entries change the replay value" 1 "fail: the replay $(cat "$T/ro.replay") is not PCR 10 $rep"
expect "reordered replay differs from the original" [ "$(cat "$T/ro.replay")" != "$rep" ]

# --- parse failures, never skipped ---
gen "$T/tr.txt" "$T/tr.bin" --truncate 3 "${GOOD[@]}"
run python3 "$CHK" check --log "$T/tr.bin"
check "a truncated binary record fails naming the entry" 1 "fail: parse: entry 5: short record" \
	"the list does not parse"
cp "$T/good.bin" "$T/long.bin" && printf 'x' >>"$T/long.bin"
run python3 "$CHK" check --log "$T/long.bin" --format binary
check "trailing bytes after the last record fail" 1 "fail: parse: entry 6: short record"
python3 - "$T/good.txt" "$T/hex.txt" <<'EOF'
import sys
lines = open(sys.argv[1]).read().splitlines(True)
lines[2] = lines[2].replace(" sha256:", " sha256:zz", 1)[:-1]
open(sys.argv[2], "w").write("".join(lines))
EOF
run python3 "$CHK" check --log "$T/hex.txt"
check "bad hex in a file hash fails naming the entry" 1 "fail: parse: entry 3: bad hex in the file hash"
gen "$T/tn.txt" "$T/tn.bin" --template ima@2 "${GOOD[@]}"
for f in tn.txt tn.bin; do
	run python3 "$CHK" check --log "$T/$f"
	check "$f: a template other than ima-ng and ima-sig fails" 1 \
		"fail: parse: entry 2: template 'ima', only ima-ng and ima-sig are accepted"
done
gen "$T/pc.txt" "$T/pc.bin" --pcr 11@3 "${GOOD[@]}"
for f in pc.txt pc.bin; do
	run python3 "$CHK" check --log "$T/$f"
	check "$f: a PCR other than 10 fails" 1 "fail: parse: entry 3: PCR"
done

# --- boot_aggregate ---
gen "$T/nb.txt" "$T/nb.bin" "/usr/bin/xkmsd=$R/usr/bin/xkmsd"
run python3 "$CHK" check --log "$T/nb.txt" --expect-bypass
check "a list without boot_aggregate fails" 1 "fail: entry 1 is not boot_aggregate"
gen "$T/nz.txt" "$T/nz.bin" "boot_aggregate=$R/usr/bin/xkmsd"
run python3 "$CHK" check --log "$T/nz.bin" --expect-bypass
check "a non-zero boot_aggregate fails with --expect-bypass" 1 \
	"fail: entry 1: boot_aggregate is not zeros, but TPM-bypass is expected"
run python3 "$CHK" check --log "$T/nz.bin"
check "a non-zero boot_aggregate passes without --expect-bypass" 0 "ima-log-check: OK (1 entries"

# --- manifest coverage ---
printf 'other\n' >"$T/other"
gen "$T/req.txt" "$T/req.bin" boot_aggregate "/etc/xkms/xkmsd.yaml=$R/etc/xkms/xkmsd.yaml"
run python3 "$CHK" check --log "$T/req.txt" --manifest "$T/manifest" "${REQ[@]}"
check "--require of a path missing from the list fails" 1 "fail: required /usr/bin/xkmsd is not in the list"
run python3 "$CHK" check --log "$T/req.txt" --manifest "$T/manifest" --require /usr/bin/nothere
check "--require of a path not in the manifest fails" 1 "fail: required /usr/bin/nothere is not in the manifest"
gen "$T/un.txt" "$T/un.bin" "${GOOD[@]}" "/data/tool=$T/other"
run python3 "$CHK" check --log "$T/un.txt" --manifest "$T/manifest" "${REQ[@]}"
check "an unknown path is a note by default" 0 "note: entry 6: unknown /data/tool (not in the manifest)"
run python3 "$CHK" check --log "$T/un.txt" --manifest "$T/manifest" --strict "${REQ[@]}"
check "an unknown path fails with --strict" 1 "fail: entry 6: unknown /data/tool (not in the manifest)"
gen "$T/s1.txt" "$T/s1.bin" boot_aggregate "/usr/lib/libc.so.6=sha1:$R/usr/lib/libc.so.6"
run python3 "$CHK" check --log "$T/s1.bin" --manifest "$T/manifest"
check "a file hash that is not sha256 fails against a manifest" 1 \
	"fail: entry 2: /usr/lib/libc.so.6: file hash is sha1, not sha256"

# --- usage and unreadable input: exit 2 ---
run python3 "$CHK"
check "no subcommand exits 2" 2 "usage: ima-log-check.py"
run python3 "$CHK" check
check "check without --log exits 2" 2 "the following arguments are required: --log"
run python3 "$CHK" check --log "$T/missing.txt"
check "an unreadable list exits 2" 2 "missing.txt"
: >"$T/empty.txt"
for fmt in "" "--format ascii" "--format binary"; do
	# shellcheck disable=SC2086
	run python3 "$CHK" check --log "$T/empty.txt" $fmt
	check "an empty list exits 2 (${fmt:-format auto-detected})" 2 "empty.txt: the list is empty"
	expect "an empty list is a finding, not a traceback (${fmt:-format auto-detected})" \
		[ "$(grep -c Traceback <<<"$OUT")" = 0 ]
done
run python3 "$CHK" check --log "$T/good.txt" --require /usr/bin/xkmsd
check "--require without --manifest exits 2" 2 "--require needs --manifest"
run python3 "$CHK" check --log "$T/good.txt" --pcr10 xyz
check "a --pcr10 that is not hex exits 2" 2 "is not a hex digest"
run python3 "$CHK" check --log "$T/good.txt" --pcr10 "$(printf '0%.0s' {1..64})"
check "a --pcr10 of another bank's length exits 2" 2 "the sha1 bank has 20"
printf 'not a manifest\n' >"$T/bad.manifest"
run python3 "$CHK" check --log "$T/good.txt" --manifest "$T/bad.manifest"
check "a malformed manifest exits 2" 2 "bad.manifest:1: not a manifest line"
run python3 "$CHK" manifest "$T/nothere"
check "manifest of a missing directory exits 2" 2 "not a directory"

finish

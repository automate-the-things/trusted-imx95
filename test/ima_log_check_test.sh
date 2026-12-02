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
gen "$T/tn.txt" "$T/tn.bin" --template ima-sig@2 "${GOOD[@]}"
for f in tn.txt tn.bin; do
	run python3 "$CHK" check --log "$T/$f"
	check "$f: a template other than ima-ng fails" 1 "fail: parse: entry 2: template 'ima-sig', only ima-ng is accepted"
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

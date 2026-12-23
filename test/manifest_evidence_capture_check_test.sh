#!/usr/bin/env bash
# manifest_evidence_capture_check_test.sh: scripts/manifest-evidence-capture-check.py
# and make manifest-evidence-capture-check over the stored synthetic captures of
# test/fixtures/manifest-evidence, then over copies of the good one with one thing
# broken at test time. Every case pins the exact set of checks that fail. No board,
# no TPM, no enclave.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
# shellcheck source=test/lib.sh
source "$here/lib.sh"

before=$(cd "$ROOT" && git status --porcelain --ignored)
CHECK="$ROOT/scripts/manifest-evidence-capture-check.py"
FIXTURE="$ROOT/test/manifest_board_layers/capture_fixture.py"
STORED="$ROOT/test/fixtures/manifest-evidence"
W="$TMP_ROOT/w"
mkdir -p "$W"
ALL="files nonce hardware-nonce quote-nonce quote-registers fuses-unchanged"

# judged <name> <failing checks>: the last run printed one line for each check, in
# order, FAIL for exactly the named ones, then the summary, and exited to match.
judged() {
	local name=$1 failing=" $2 " want='' got='' verdict=PASS rc=0 c line
	[ -z "$2" ] || { verdict=FAIL rc=1; }
	for c in $ALL; do
		if [[ $failing == *" $c "* ]]; then want+="FAIL $c "; else want+="PASS $c "; fi
	done
	want+="SUMMARY manifest-evidence-capture-check $verdict"
	while IFS= read -r line; do
		if [[ $line == SUMMARY* ]]; then got+="${line/:/}"; else got+="${line%%:*} "; fi
	done <<<"$OUT"
	if [ "$RC" = "$rc" ] && [ "$got" = "$want" ]; then
		pass "$name"
	else
		fail "$name" "exit $RC, want $rc; want: $want; output: $OUT"
	fi
}

# The stored captures, through the script and through make.
stored=0
while read -r case failing; do
	stored=$((stored + 1))
	run python3 -I "$CHECK" "$STORED/$case"
	judged "$case: fails exactly: ${failing:-none}" "$failing"
	script_out=$OUT
	run make -s -C "$ROOT" manifest-evidence-capture-check MBL_CAPTURE="$STORED/$case"
	if [ -z "$failing" ]; then want=0; else want=nonzero; fi
	check "$case: make gives the same lines" "$want" "$script_out"
done <<'EOF'
good
quote-other-nonce quote-nonce
attestation-other-nonce hardware-nonce
registers-altered quote-registers
quote-truncated quote-nonce quote-registers
file-missing files
file-extra files
fuses-differ fuses-unchanged
EOF
dirs=("$STORED"/*)
expect "every stored capture is judged above" test "${#dirs[@]}" -eq "$stored"

# Usage, and make's variable as data.
run make -s -C "$ROOT" manifest-evidence-capture-check
check "make: no MBL_CAPTURE names the variable" 2 "set MBL_CAPTURE="
# shellcheck disable=SC2016 # the text must reach make unexpanded
run env MBL_CAPTURE='$(touch '"$W"'/ran)`touch '"$W"'/ran`' make -s -C "$ROOT" manifest-evidence-capture-check
check "make: MBL_CAPTURE is not a directory" 2 "is not a directory"
expect "make: MBL_CAPTURE is not run as shell" test ! -e "$W/ran"
# Make itself expands a command-line value, so one holding a dollar sign is refused.
# shellcheck disable=SC2016 # the text must reach make unexpanded
for value in '$(shell touch '"$W"'/ran)' '/x/a$b'; do
	run make -s -C "$ROOT" manifest-evidence-capture-check MBL_CAPTURE="$value"
	check "make: a command-line MBL_CAPTURE of $value is refused" 2 \
		"a command-line MBL_CAPTURE holding a dollar sign is refused" "set it in the environment instead"
done
expect "make: a command-line MBL_CAPTURE is not run by make" test ! -e "$W/ran"
run python3 -I "$CHECK"
check "no capture directory is a usage error" 2 "one capture directory expected"
run python3 -I "$CHECK" "$STORED/good/nonce.hex"
check "a file is not a capture directory" 2 "is not a directory"
run python3 -I "$CHECK" --help
check "the help says what is not judged" 0 "no signature is verified" "args.txt is not compared"

# The helper: the stored captures are its output, and an edited byte shows.
run python3 -I "$FIXTURE" check "$STORED"
check "the stored captures are the helper's output" 0
cp -R "$STORED" "$W/stored"
python3 -I - "$W/stored/good/quote.sig" <<'EOF'
import sys
data = bytearray(open(sys.argv[1], "rb").read())
data[-1] ^= 1
open(sys.argv[1], "wb").write(data)
EOF
run python3 -I "$FIXTURE" check "$W/stored"
check "one edited byte fails the helper's check" 1 "differs: good/quote.sig"
cp "$STORED/good/quote.sig" "$W/stored/good/quote.sig"
rm "$W/stored/good/ak.pub"
: >"$W/stored/good/more"
run python3 -I "$FIXTURE" check "$W/stored"
check "a missing and an extra file fail the helper's check" 1 "missing: good/ak.pub" "not built here: good/more"

# quote NONCE_HEX writes the triple to the current directory.
mkdir "$W/q"
quote_here() { (cd "$W/q" && python3 -I "$FIXTURE" quote "$1"); }
expect "quote: exits 0" quote_here f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff
for f in quote.msg quote.sig quote.pcrs; do
	expect "quote: $f is the stored one for that nonce" cmp "$W/q/$f" "$STORED/quote-other-nonce/$f"
done
run python3 -I "$FIXTURE" quote f0f1
check "quote: a short nonce is refused" 2 "usage:"

cat >"$W/mutate.py" <<'EOF'
import base64, hashlib, json, os, sys

d, case = sys.argv[1], sys.argv[2]
path = lambda n: os.path.join(d, n)
raw = lambda n: open(path(n), "rb").read()
put = lambda n, data: open(path(n), "wb").write(data)


def sub(name, old, new):
    data = raw(name)
    assert data.count(old) == 1, (name, old)
    put(name, data.replace(old, new))


def signed(data):
    doc = json.loads(raw("bundle.json"))
    doc["ele_attestation"]["signed"] = base64.urlsafe_b64encode(data).decode().rstrip("=")
    put("bundle.json", json.dumps(doc).encode())


nonce = bytes.fromhex(raw("nonce.hex").decode())
digest = hashlib.sha256(b"".join(bytes([0x40 + n]) * 32 for n in range(11))).digest()
selection = b"\x00\x00\x00\x01\x00\x0b\x03\xff\x07\x00"
if case == "nonce-uppercase":
    put("nonce.hex", raw("nonce.hex").upper())
elif case == "nonce-second-line":
    put("nonce.hex", raw("nonce.hex") + b"\n")
elif case == "nonce-symlink":
    os.rename(path("nonce.hex"), d + ".nonce")
    os.symlink(d + ".nonce", path("nonce.hex"))
elif case == "nonce-fifo":
    os.remove(path("nonce.hex"))
    os.mkfifo(path("nonce.hex"))
elif case == "ak-empty":
    put("ak.pub", b"")
elif case == "certificate-over-cap":
    put("ek-cert.der", bytes(64 * 1024 + 1))
elif case == "bundle-over-cap":
    put("bundle.json", raw("bundle.json") + b" " * 64 * 1024)
elif case == "name-with-newline":
    put("x\nPASS files", b"x")
elif case == "args-other-version":
    sub("args.txt", b"response_version=3", b"response_version=2")
elif case == "bundle-format":
    sub("bundle.json", b"endorse-evidence", b"other")
elif case == "bundle-nonce-twice":
    signed(nonce + bytes(8) + nonce)
elif case == "bundle-nonce-absent":
    signed(bytes(64))
elif case == "bundle-deep":
    # Nesting deeper than the decoder recurses, under the cap: an exception no rule expects.
    put("bundle.json", b"[" * 64 * 1024)
elif case == "quote-trailing":
    put("quote.msg", raw("quote.msg") + b"\0")
elif case == "quote-magic":
    sub("quote.msg", b"\xff\x54\x43\x47", b"\xff\x54\x43\x48")
elif case == "quote-type":
    sub("quote.msg", b"\x47\x80\x18", b"\x47\x80\x17")
elif case == "quote-nonce-longer":
    sub("quote.msg", b"\x00\x10" + nonce, b"\x00\x11" + nonce + b"\0")
elif case == "quote-no-register":
    sub("quote.msg", selection + b"\x00\x20" + digest, bytes(4) + b"\x00\x20" + hashlib.sha256().digest())
elif case == "quote-unknown-bank":
    sub("quote.msg", selection, b"\x00\x00\x00\x01\x00\x7f\x03\xff\x07\x00")
elif case == "quote-many-banks":
    sub("quote.msg", selection, b"\x00\x00\x00\x11" + selection[4:] + b"\x00\x0b\x03\x00\x00\x00" * 16)
elif case == "quote-bitmap-long":
    sub("quote.msg", selection, b"\x00\x00\x00\x01\x00\x0b\x05\xff\x07\x00\x00\x00")
elif case == "quote-bitmap-short":
    sub("quote.msg", selection, b"\x00\x00\x00\x01\x00\x0b\x02\xff\x07")
elif case == "sig-hash":
    sub("quote.sig", b"\x00\x18\x00\x0b", b"\x00\x18\x00\x0c")
elif case == "sig-scheme":
    sub("quote.sig", b"\x00\x18\x00\x0b", b"\x00\x05\x00\x0b")
elif case == "sig-trailing":
    put("quote.sig", raw("quote.sig") + b"\0")
elif case == "sig-rsa":
    put("quote.sig", b"\x00\x14\x00\x0b\x01\x00" + bytes(256))
elif case == "sha384":
    # A consistent quote whose signature and digest use SHA-384.
    values = b"".join(bytes([0x40 + n]) * 32 for n in range(11))
    sub("quote.sig", b"\x00\x18\x00\x0b", b"\x00\x18\x00\x0c")
    sub("quote.msg", b"\x00\x20" + digest, b"\x00\x30" + hashlib.sha384(values).digest())
elif case == "pcrs-selection":
    sub("quote.pcrs", b"\x0b\x00\x03\xff\x07", b"\x0b\x00\x03\xff\x0b")
elif case == "pcrs-bitmap-short":
    sub("quote.pcrs", b"\x0b\x00\x03\xff\x07", b"\x0b\x00\x02\xff\x07")
elif case == "pcrs-many-banks":
    put("quote.pcrs", b"\x11\0\0\0" + raw("quote.pcrs")[4:])
elif case == "pcrs-value-missing":
    sub("quote.pcrs", b"\x03\0\0\0\x20\0" + b"\x48" * 32, b"\x02\0\0\0\x20\0" + b"\x48" * 32)
elif case == "pcrs-value-short":
    sub("quote.pcrs", b"\x20\0" + b"\x4a" * 32, b"\x1f\0" + b"\x4a" * 32)
elif case == "pcrs-trailing":
    put("quote.pcrs", raw("quote.pcrs") + b"\0")
elif case == "pcrs-short":
    put("quote.pcrs", raw("quote.pcrs")[:-1])
elif case == "pcrs-many-lists":
    put("quote.pcrs", raw("quote.pcrs")[:132] + b"\xff" * 4 + raw("quote.pcrs")[136:])
else:
    sys.exit(f"unknown case {case}")
EOF

# broken CASE FAILING TEXT: the good capture with one thing changed fails exactly the
# checks FAILING ("-" for none), and the output holds TEXT.
broken() {
	local case=$1 failing=${2#-} text=$3
	rm -rf "$W/bad" "$W/bad.nonce"
	cp -R "$STORED/good" "$W/bad"
	python3 -I "$W/mutate.py" "$W/bad" "$case"
	run timeout 60 python3 -I "$CHECK" "$W/bad"
	judged "$case: fails exactly: ${failing:-none}" "$failing"
	expect_out "$case: names the reason" "$text" || true
}
NONCES="nonce hardware-nonce quote-nonce"
QUOTES="quote-nonce quote-registers"
broken nonce-uppercase "$NONCES" "FAIL nonce: nonce.hex: not 32 lowercase hex digits"
broken nonce-second-line "$NONCES" "FAIL nonce: nonce.hex: not 32 lowercase hex digits"
broken nonce-symlink "files $NONCES" "FAIL files: nonce.hex: not a regular file"
broken nonce-fifo "files $NONCES" "FAIL files: nonce.hex: not a regular file"
broken ak-empty files "FAIL files: ak.pub: empty"
broken certificate-over-cap files "FAIL files: ek-cert.der: over the cap of 65536 bytes"
broken bundle-over-cap "files hardware-nonce" "FAIL hardware-nonce: bundle.json: over the cap of 65536 bytes"
broken name-with-newline files "FAIL files: not a file of the capture: 'x\\nPASS files'"
broken args-other-version - "PASS hardware-nonce:"
broken bundle-format hardware-nonce "format \"trusted-imx95/other\""
broken bundle-nonce-twice hardware-nonce "the nonce occurs 2 times in the signed region, not once"
broken bundle-nonce-absent hardware-nonce "the nonce occurs 0 times in the signed region, not once"
broken bundle-deep hardware-nonce "FAIL hardware-nonce: unexpected RecursionError"
broken quote-trailing "$QUOTES" "quote.msg: 1 bytes after its end"
broken quote-magic "$QUOTES" "quote.msg: magic 0xff544348, not 0xff544347"
broken quote-type "$QUOTES" "quote.msg: type 0x8017, not a quote (0x8018)"
broken quote-nonce-longer quote-nonce "the extraData of quote.msg is not the nonce of nonce.hex"
broken quote-no-register quote-registers "the quote selects no register"
broken quote-unknown-bank "$QUOTES" "quote.msg: register bank 0x007f"
broken quote-many-banks "$QUOTES" "quote.msg: 17 banks, more than 16"
broken quote-bitmap-long "$QUOTES" "quote.msg: a selection of 5 bytes, not 3 to 4"
broken quote-bitmap-short "$QUOTES" "quote.msg: a selection of 2 bytes, not 3 to 4"
broken sig-hash quote-registers "is not the sha384 of the values"
broken sig-scheme quote-registers "quote.sig: scheme 0x0005"
broken sig-trailing quote-registers "quote.sig: 1 bytes after its end"
broken sig-rsa - "PASS quote-registers:"
broken sha384 - "is the sha384 of the 11 values"
broken pcrs-selection quote-registers "its selection is not the selection of quote.msg"
broken pcrs-bitmap-short quote-registers "quote.pcrs: a selection of 2 bytes, not 3 to 4"
broken pcrs-many-banks quote-registers "quote.pcrs: 17 banks, more than 16"
broken pcrs-value-missing quote-registers "quote.pcrs: 10 values for 11 registers"
broken pcrs-value-short quote-registers "quote.pcrs: register 10 of sha256 has 31 bytes"
broken pcrs-trailing quote-registers "quote.pcrs: 1 bytes after its end"
broken pcrs-short quote-registers "quote.pcrs: ends inside a list of values"
broken pcrs-many-lists quote-registers "quote.pcrs: ends inside a list of values"

# Quotes written by tpm2_quote itself (tpm2-tools 5.7, swtpm 0.7.1), over the nonce of
# good, with a throwaway key that was not kept. Registers 0 to 10 of both banks were
# first extended with tpm2_pcrextend, so that each value differs. For each selection:
#   tpm2_quote -c ak.ctx -l SELECTION -q 000102030405060708090a0b0c0d0e0f -g sha256 \
#     -m quote.msg -s quote.sig -o quote.pcrs -F serialized
#   eleven     sha256:0,1,2,3,4,5,6,7,8,9,10    two lists of values
#   two-banks  sha1:0,1,2+sha256:0,1,2          two selections, one list of values
for recorded in eleven two-banks; do
	rm -rf "$W/recorded"
	cp -R "$STORED/good" "$W/recorded"
	cp "$ROOT/test/testdata/manifest-evidence-quote/$recorded"/quote.* "$W/recorded/"
	run python3 -I "$CHECK" "$W/recorded"
	judged "recorded $recorded: every check passes" ""
	# Byte 142: after the selection (132), two counts (8) and a size (2), the first register value.
	python3 -I - "$W/recorded/quote.pcrs" <<'EOF'
import sys
data = bytearray(open(sys.argv[1], "rb").read())
data[142] ^= 1
open(sys.argv[1], "wb").write(data)
EOF
	run python3 -I "$CHECK" "$W/recorded"
	judged "recorded $recorded: one changed register byte fails exactly quote-registers" quote-registers
	expect_out "recorded $recorded: names the reason" "is not the sha256 of the values" || true
done

# A file replaced right after its first open: every check judges the bytes of that open.
cat >"$W/replace.py" <<'EOF'
import collections, importlib.util, os, shutil, sys

# other: the file to put in place, or "fifo"; report: where to write what was opened
script, capture, name, other, report = sys.argv[1:]
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("capture_check", script)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
target = os.path.join(capture, name)
# The replacement is made before the count starts, outside the capture.
if other == "fifo":
    os.mkfifo(capture + ".new")
else:
    shutil.copyfile(other, capture + ".new")
opened = collections.Counter()
real_open = os.open


def audit(event, args):
    # Sees os.open, open() and Path.read_bytes() alike; open() of a descriptor has no path.
    if event == "open" and not isinstance(args[0], int):
        path = os.fsdecode(args[0])
        if os.path.dirname(path) == capture:
            opened[os.path.basename(path)] += 1


def replacing_open(path, *args, **kwargs):
    fd = real_open(path, *args, **kwargs)
    if os.fspath(path) == target and opened[name] == 1:
        os.replace(capture + ".new", target)
    return fd


sys.addaudithook(audit)
os.open = replacing_open
rc = module.main([script, capture])
twice = sorted(n for n, count in opened.items() if count > 1)
with open(report, "w") as f:
    f.write(f"{name} opened {opened[name]} times; opened twice: {twice}\n")
sys.exit(rc)
EOF
run python3 -I "$CHECK" "$STORED/good"
untouched=$OUT
echo f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff >"$W/other-nonce"
while read -r name other; do
	rm -rf "$W/replaced" "$W/replaced.new" "$W/opened"
	cp -R "$STORED/good" "$W/replaced"
	run timeout 60 python3 -I "$W/replace.py" "$CHECK" "$W/replaced" "$name" "$other" "$W/opened"
	how="$name replaced by ${other##*/}"
	judged "$how: every check judges the first bytes" ""
	expect "$how: the lines are those of the untouched copy" test "$OUT" = "$untouched"
	if [ "$other" = fifo ]; then
		expect "$how: the replacement took place" test -p "$W/replaced/$name"
	else
		expect "$how: the replacement took place" cmp "$W/replaced/$name" "$other"
	fi
	# A run that was killed wrote no report.
	OUT=$(cat "$W/opened" 2>/dev/null) || OUT="no report"
	expect "$how: no file is opened twice" test "$OUT" = "$name opened 1 times; opened twice: []"
done <<EOF
nonce.hex fifo
nonce.hex $W/other-nonce
bundle.json fifo
bundle.json $STORED/attestation-other-nonce/bundle.json
EOF

after=$(cd "$ROOT" && git status --porcelain --ignored)
if [ "$before" = "$after" ]; then pass "the clone is unchanged"; else fail "the clone is unchanged" "$after"; fi
finish

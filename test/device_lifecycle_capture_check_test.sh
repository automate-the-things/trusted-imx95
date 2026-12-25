#!/usr/bin/env bash
# device_lifecycle_capture_check_test.sh: scripts/device-lifecycle-capture-check.py
# and make device-lifecycle-capture-check over captures of board step D3
# (docs/device-lifecycle/board-validation.md). The passing captures are written
# by the real collector against doubles of the enclave command and
# tpm2_readpublic, with the nonce from the stand-in control plane; every bundle
# the checker passes is then accepted by its endorse. Each refusal
# of the checker has a failing capture; one that breaks several checks compares
# the FAIL line of each. No board, no TPM, no enclave; synthetic bytes only, made
# at test time.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
# shellcheck source=test/lib.sh
source "$here/lib.sh"

before=$(cd "$ROOT" && git status --porcelain --ignored)
CHECK="$ROOT/scripts/device-lifecycle-capture-check.py"
COLLECT="$ROOT/scripts/device-lifecycle/collect-evidence.sh"
CP="$ROOT/test/device_lifecycle/control_plane.py"
W="$TMP_ROOT/w"
BIN="$W/bin"
mkdir -p "$BIN"
export CP_STATE="$W/cp-state.json"
HANDLE=0x81010001
TEMPLATE=test-template

# Doubles. The enclave double writes a signed region holding the nonce it is
# given once, and a 96-byte signature; the TPM double copies EK_FX to -o.
cat >"$BIN/ele-attest" <<'EOF'
#!/usr/bin/env bash
python3 -I -c '
import os, sys
nonce = bytes.fromhex(sys.argv[1])
open(sys.argv[2], "wb").write(bytes(40) + nonce + bytes(40))
open(sys.argv[3], "wb").write(os.urandom(96))
' "$1" "$2" "$3"
EOF
cat >"$BIN/tpm2_readpublic" <<'EOF'
#!/usr/bin/env bash
out=
while [ $# -gt 0 ]; do
	[ "$1" != -o ] || out=$2
	shift
done
cp "$EK_FX" "$out"
EOF
for n in tpm2_createek tpm2_clear tpm2_evictcontrol tpm2_nvwrite tpm2_nvdefine; do
	printf '#!/usr/bin/env bash\necho "FORBIDDEN %s" >&2\nexit 1\n' "$n" >"$BIN/$n"
done
chmod +x "$BIN"/*

# Synthetic TPM2B_PUBLIC areas: ECC (0x0023) and RSA (0x0001).
python3 -I -c '
import os, sys
for name, kind in (("ek-ecc.tss", b"\x00\x23"), ("ek-rsa.tss", b"\x00\x01")):
    body = kind + os.urandom(60)
    open(os.path.join(sys.argv[1], name), "wb").write(len(body).to_bytes(2, "big") + body)
' "$W"

# capture DIR VERSION EK: a D3 capture as board-validation.md has the operator
# make it, with the nonce from the stand-in's nonce verb.
capture() {
	local dir=$1 version=$2 ek=$3 nonce
	rm -rf "$dir"
	mkdir -p "$dir"
	nonce=$(python3 -I "$CP" nonce)
	printf '%s\n' "$nonce" >"$dir/d3-nonce.hex"
	printf 'response_version=%s\nek_handle=%s\nek_template=%s\n' "$version" "$HANDLE" "$TEMPLATE" >"$dir/d3-args.txt"
	PATH="$BIN:$PATH" EK_FX="$ek" ELE_ATTEST_CMD="$BIN/ele-attest" "$COLLECT" --nonce "$nonce" \
		--response-version "$version" --ek-handle "$HANDLE" --ek-template "$TEMPLATE" \
		-o "$dir/d3-bundle.json" >/dev/null
	PATH="$BIN:$PATH" EK_FX="$ek" tpm2_readpublic -c "$HANDLE" -f tss -o "$dir/d3-ek.tss"
	cp "$W/fuses.txt" "$dir/fuses-before.txt"
	cp "$W/fuses.txt" "$dir/fuses-after.txt"
}

# A synthetic fuse reading, random words made at test time; the capture carries it
# twice, before and after. The checker parses no layout, so the shape is free.
python3 -I -c '
import os, sys
with open(sys.argv[1], "w") as f:
    for word in range(8):
        f.write(f"word {word}: 0x{os.urandom(4).hex()}\n")
' "$W/fuses.txt"

GOOD="$W/good"
for case in "3 ek-ecc" "2 ek-rsa"; do
	read -r v ek <<<"$case"
	capture "$GOOD" "$v" "$W/$ek.tss"
	run python3 -I "$CHECK" "$GOOD"
	check "response version $v, $ek: the capture passes" 0 "PASS files:" "PASS bundle:" "PASS nonce:" \
		"PASS ek:" "PASS fuses-unchanged: fuses-before.txt and fuses-after.txt are equal, 8 lines" \
		"SUMMARY device-lifecycle-capture-check: PASS"
	run python3 -I "$CP" endorse "$GOOD/d3-bundle.json"
	check "response version $v, $ek: the stand-in's endorse accepts the bundle" 0 "endorse-01: EK certified"
done

run make -s -C "$ROOT" device-lifecycle-capture-check DL_CAPTURE="$GOOD"
check "make device-lifecycle-capture-check passes the capture" 0 "SUMMARY device-lifecycle-capture-check: PASS"
run make -s -C "$ROOT" device-lifecycle-capture-check
check "make device-lifecycle-capture-check: no DL_CAPTURE names the variable" 2 "set DL_CAPTURE="
run python3 -I "$CHECK"
check "no capture directory is a usage error" 2 "one capture directory expected"
run python3 -I "$CHECK" "$W/absent"
check "a missing capture directory is a usage error" 2 "is not a directory"

# Failing captures: each case copies the passing capture (version 2, RSA EK)
# and breaks one thing; the named checks fail, and only they.
cat >"$W/mutate.py" <<'EOF'
import base64, json, os, sys

d, case = sys.argv[1], sys.argv[2]
path = lambda n: os.path.join(d, n)
raw = lambda n: open(path(n), "rb").read()
put = lambda n, data: open(path(n), "wb").write(data)
unb = lambda s: base64.urlsafe_b64decode(s + "=" * (-len(s) % 4))
enc = lambda b: base64.urlsafe_b64encode(b).decode().rstrip("=")
b = json.loads(raw("d3-bundle.json"))
ele, ek = b["ele_attestation"], b["ftpm_ek"]
nonce = unb(ele["verifier_nonce"])
args = raw("d3-args.txt").decode()


def ek_both(data):
    ek["public"] = enc(data)
    put("d3-ek.tss", data)


if case == "extra-file":
    put("d3-extra.txt", b"x\n")
elif case == "missing-file":
    os.remove(path("d3-args.txt"))
elif case == "symlink":
    os.rename(path("d3-nonce.hex"), os.path.join(os.path.dirname(d), "nonce.hex"))
    os.symlink(os.path.join(os.path.dirname(d), "nonce.hex"), path("d3-nonce.hex"))
elif case == "format":
    b["format"] = "trusted-imx95/other"
elif case == "version-bool":
    b["version"] = True
elif case == "version-2":
    b["version"] = 2
elif case == "binding":
    b["binding"] = "signed"
elif case == "extra-key":
    ele["extra"] = ""
elif case == "ek-extra-key":
    ek["extra"] = ""
elif case == "top-extra-key":
    b["extra"] = ""
elif case == "ele-array":
    b["ele_attestation"] = []
elif case == "ek-array":
    b["ftpm_ek"] = []
elif case == "response-version-4":
    ele["response_version"] = 4
    args = args.replace("response_version=2", "response_version=4")
elif case == "response-version-passed":
    args = args.replace("response_version=2", "response_version=3")
elif case == "sig-95":
    ele["signature"] = enc(unb(ele["signature"])[:95])
elif case == "signed-513":
    ele["signed"] = enc(nonce + bytes(513 - len(nonce)))
elif case == "padded":
    ele["signature"] += "=="
elif case == "nonce-not-canonical":
    # The last of 22 characters carries four unused bits, zero in the canonical form.
    v = ele["verifier_nonce"]
    ele["verifier_nonce"] = v[:-1] + chr(ord(v[-1]) + 1)
elif case == "duplicate-key":
    put("d3-bundle.json", raw("d3-bundle.json").replace(b'"binding":"session"', b'"binding":"session","binding":"session"'))
elif case == "nonce-other":
    put("d3-nonce.hex", (bytes(b ^ 0xFF for b in nonce).hex() + "\n").encode())
elif case == "nonce-short":
    put("d3-nonce.hex", (nonce[:15].hex() + "\n").encode())
elif case == "nonce-twice":
    ele["signed"] = enc(nonce + bytes(8) + nonce)
elif case == "nonce-absent":
    ele["signed"] = enc(bytes(64))
elif case == "ek-differs":
    tss = bytearray(raw("d3-ek.tss"))
    tss[-1] ^= 1
    put("d3-ek.tss", bytes(tss))
elif case == "ek-type":
    ek_both(b"\x00\x04\x00\x08\x00\x00")
elif case == "ek-size":
    ek_both(b"\x00\x09\x00\x01\x00\x00")
elif case == "ek-handle":
    args = args.replace("ek_handle=0x81010001", "ek_handle=0x80000001")
elif case == "ek-template":
    args = args.replace("ek_template=test-template", "ek_template=other-template")
elif case == "ek-template-slash":
    ek["template"] = "test/template"
    args = args.replace("ek_template=test-template", "ek_template=test/template")
elif case == "truncated":
    data = raw("d3-bundle.json")
    put("d3-bundle.json", data[:len(data) // 2])
elif case == "not-utf8":
    put("d3-nonce.hex", b"\xff\xfe" + nonce.hex().encode()[2:] + b"\n")
elif case == "args-no-equals":
    args = args.replace("ek_template=test-template", "ek_template test-template")
elif case == "args-key-alone":
    args = args.replace("ek_template=test-template", "ek_template")
elif case == "args-unknown-key":
    args += "extra=1\n"
elif case == "args-key-twice":
    args += "ek_template=test-template\n"
elif case == "args-key-missing":
    args = args.replace("ek_template=test-template\n", "")
elif case == "nonce-two-lines":
    put("d3-nonce.hex", raw("d3-nonce.hex") * 2)
elif case == "nonce-not-hex":
    put("d3-nonce.hex", ("zz" * len(nonce) + "\n").encode())
elif case == "bundle-array":
    put("d3-bundle.json", b"[" + raw("d3-bundle.json").strip() + b"]\n")
elif case == "ek-3-bytes":
    ek_both(b"\x00\x01\x00")
elif case == "ek-directory":
    os.remove(path("d3-ek.tss"))
    os.mkdir(path("d3-ek.tss"))
elif case == "bundle-deep":
    # Nesting deeper than the decoder recurses: an exception no rule expects.
    put("d3-bundle.json", b"[" * 200000 + b"]" * 200000 + b"\n")
elif case == "fuses-differ":
    # Line 3 of the after reading changes; both values go to a file beside the
    # capture so the test can show the output names neither.
    lines = raw("fuses-after.txt").decode().splitlines(keepends=True)
    old = lines[2].split()[-1]
    new = "0x" + bytes(x ^ 0x5A for x in bytes.fromhex(old[2:])).hex()
    lines[2] = lines[2].replace(old, new)
    put("fuses-after.txt", "".join(lines).encode())
    open(os.path.join(os.path.dirname(d), "fuse-values"), "w").write(old + "\n" + new + "\n")
elif case == "fuses-before-missing":
    os.remove(path("fuses-before.txt"))
elif case == "fuses-after-missing":
    os.remove(path("fuses-after.txt"))
elif case == "fuses-empty":
    put("fuses-before.txt", b"")
elif case == "fuses-no-newline":
    put("fuses-after.txt", raw("fuses-after.txt").rstrip(b"\n"))
elif case == "fuses-not-ascii":
    for name in ("fuses-before.txt", "fuses-after.txt"):
        put(name, b"\xff" + raw(name))
else:
    sys.exit(f"unknown case {case}")
RAW = ("truncated", "not-utf8", "nonce-not-hex", "nonce-two-lines", "bundle-array", "ek-directory", "bundle-deep",
       "fuses-differ", "fuses-before-missing", "fuses-after-missing", "fuses-empty", "fuses-no-newline",
       "fuses-not-ascii")
if case not in ("duplicate-key", "extra-file", "missing-file", "symlink") + RAW:
    put("d3-bundle.json", (json.dumps(b, sort_keys=True, separators=(",", ":")) + "\n").encode())
    if os.path.exists(path("d3-args.txt")):
        put("d3-args.txt", args.encode())
EOF

# broken CASE CHECK TEXT [CHECK TEXT]...: the case fails each CHECK with its TEXT,
# and no other check fails. The checks are named in the order of the script.
broken() {
	local case=$1 names="" failed="" line
	local -a lines=()
	shift
	while [ $# -gt 0 ]; do
		names+=" $1"
		lines+=("FAIL $1: $2")
		shift 2
	done
	rm -rf "$W/bad" "$W/nonce.hex"
	cp -R "$GOOD" "$W/bad"
	python3 -I "$W/mutate.py" "$W/bad" "$case"
	run python3 -I "$CHECK" "$W/bad"
	check "$case: fails$names" 1 "${lines[@]}" "SUMMARY device-lifecycle-capture-check: FAIL"
	while IFS= read -r line; do
		[[ "$line" == "FAIL "* ]] || continue
		line=${line#FAIL }
		failed+=" ${line%%:*}"
	done <<<"$OUT"
	if [[ $OUT == *Traceback* ]]; then fail "$case: a traceback" "$OUT"; fi
	if [ "$failed" != "$names" ]; then
		fail "$case: the checks that fail are$failed, expected$names" "$OUT"
	elif [ "${#lines[@]}" -eq 1 ]; then
		pass "$case: no other check fails"
	else
		pass "$case: ${#lines[@]} checks fail, each with its own line"
	fi
}
broken extra-file files "not named by the procedure: d3-extra.txt"
broken missing-file files "missing: d3-args.txt" \
	bundle "d3-args.txt: No such file or directory" ek "d3-args.txt: No such file or directory"
broken symlink files "not a regular file: d3-nonce.hex"
broken format bundle "format \"trusted-imx95/other\""
broken version-bool bundle "version true, expected the integer 1"
broken version-2 bundle "version 2, expected the integer 1"
broken binding bundle "binding \"signed\""
broken extra-key bundle "ele_attestation keys"
broken ek-extra-key bundle "ftpm_ek keys"
broken top-extra-key bundle "keys ['binding', 'ele_attestation', 'extra'"
broken ele-array bundle "ele_attestation is not an object" nonce "the bundle has no ele_attestation object"
broken ek-array bundle "ftpm_ek is not an object" ek "the bundle has no ftpm_ek object"
broken response-version-4 bundle "response version 4, expected the integer 2 or 3"
broken response-version-passed bundle "response version 2, d3-args.txt passed '3'"
broken sig-95 bundle "the signature is 95 bytes, not 96"
broken signed-513 bundle "the signed region is 513 bytes, not 1 to 512"
broken padded bundle "ele_attestation.signature is not unpadded base64url"
broken duplicate-key bundle "d3-bundle.json is not a JSON object: key 'binding' appears twice" \
	nonce "d3-bundle.json is not a JSON object: key 'binding' appears twice" ek "d3-bundle.json is not a JSON object: key 'binding' appears twice"
broken nonce-not-canonical nonce "ele_attestation.verifier_nonce is not canonical unpadded base64url"
broken nonce-other nonce "verifier_nonce is not the nonce of d3-nonce.hex"
broken nonce-short nonce "d3-nonce.hex: 15 bytes, not 16"
broken nonce-twice nonce "the nonce occurs 2 times in the signed region, not once"
broken nonce-absent nonce "the nonce occurs 0 times in the signed region, not once"
broken ek-differs ek "ftpm_ek.public is not the EK of d3-ek.tss"
broken ek-type ek "ftpm_ek.public type 0x0008, not RSA (0x0001) or ECC (0x0023)"
broken ek-size ek "ftpm_ek.public is not a TPM2B_PUBLIC: its size field is not the remaining length"
broken ek-handle ek "d3-args.txt: ek_handle '0x80000001' is not a persistent handle"
broken ek-template ek "ftpm_ek.template \"test-template\", d3-args.txt passed 'other-template'"
broken ek-template-slash ek "d3-args.txt: ek_template 'test/template' is not one the collector takes"

# Malformed input: each is a FAIL line and exit 1, never a traceback. An exception
# no rule expects is the check's FAIL line naming only its type.
broken truncated bundle "d3-bundle.json is not a JSON object" \
	nonce "d3-bundle.json is not a JSON object" ek "d3-bundle.json is not a JSON object"
broken not-utf8 nonce "d3-nonce.hex: not UTF-8 text"
broken args-no-equals bundle "d3-args.txt: 'ek_template test-template' is not a" ek "d3-args.txt: 'ek_template test-template' is not a"
broken args-key-alone bundle "d3-args.txt: 'ek_template' is not a" ek "d3-args.txt: 'ek_template' is not a"
broken args-unknown-key bundle "d3-args.txt: 'extra=1' is not a" ek "d3-args.txt: 'extra=1' is not a"
broken args-key-twice bundle "d3-args.txt: ek_template appears twice" ek "d3-args.txt: ek_template appears twice"
broken args-key-missing bundle "d3-args.txt: no ek_template" ek "d3-args.txt: no ek_template"
broken nonce-not-hex nonce "d3-nonce.hex: not one line of hex"
broken nonce-two-lines nonce "d3-nonce.hex: not one line of hex"
broken bundle-array bundle "d3-bundle.json is not a JSON object" \
	nonce "d3-bundle.json is not a JSON object" ek "d3-bundle.json is not a JSON object"
broken ek-3-bytes ek "ftpm_ek.public is not a TPM2B_PUBLIC"
broken ek-directory files "not a regular file: d3-ek.tss" ek "d3-ek.tss: Is a directory"
broken bundle-deep bundle "unexpected RecursionError" \
	nonce "unexpected RecursionError" ek "unexpected RecursionError"

# The fuse readings: byte-equal, or the line that differs is named and no value printed.
broken fuses-differ fuses-unchanged "fuses-after.txt differs from fuses-before.txt at line 3"
leaked=
while IFS= read -r v; do
	[[ $OUT != *"$v"* ]] || leaked+=" $v"
done <"$W/fuse-values"
if [ -z "$leaked" ]; then pass "fuses-differ: the output holds no fuse value"
else fail "fuses-differ: the output holds a fuse value" "$OUT"; fi
broken fuses-before-missing files "missing: fuses-before.txt" \
	fuses-unchanged "fuses-before.txt: missing or not a regular file"
broken fuses-after-missing files "missing: fuses-after.txt" \
	fuses-unchanged "fuses-after.txt: missing or not a regular file"
broken fuses-empty fuses-unchanged "fuses-before.txt: empty"
broken fuses-no-newline fuses-unchanged "fuses-after.txt: the last line has no newline"
broken fuses-not-ascii fuses-unchanged "fuses-before.txt: not ASCII text"

run make -s -C "$ROOT" device-lifecycle-capture-check DL_CAPTURE="$W/bad"
check "make device-lifecycle-capture-check fails a broken capture" nonzero "SUMMARY device-lifecycle-capture-check: FAIL"

after=$(cd "$ROOT" && git status --porcelain --ignored)
if [ "$before" = "$after" ]; then pass "the clone is unchanged"; else fail "the clone is unchanged" "$after"; fi
finish

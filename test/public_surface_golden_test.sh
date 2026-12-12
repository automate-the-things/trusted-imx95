#!/usr/bin/env bash
# public_surface_golden_test.sh: the golden guard of the public-surface-stability
# row (docs/public-surface-stability/README.md). Every golden evidence bundle under
# test/golden/evidence-bundle/v<evidence_bundle_version>/ is a capture of board
# step D3 with synthetic, patterned bytes. Reader: make
# device-lifecycle-capture-check passes each case, and its bundle carries the
# format and version the list names. Writer: the current collector, given the
# case's nonce and arguments and doubles of the enclave command and
# tpm2_readpublic that return the case's own bytes, writes the case's
# d3-bundle.json byte for byte; from the freeze (public-surface/freeze.lock in
# the tree) the comparison is additive: every key and value of the golden is in
# the collector's bundle. Negatives: a golden with a key removed, renamed or
# added fails the reader; a collector that renames a key fails the writer
# comparison in both regimes; from the freeze a changed or removed key fails it
# and an added one passes. The golden provisioning records under
# test/golden/station-record/v<station_record_version>/ are read by
# test/okp/record-check.py, and their keys are the fields it knows (--fields).
# No board, no TPM, no enclave; writes only under $TMP_ROOT.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

before=$(cd "$ROOT" && git status --porcelain --ignored)
COLLECT="$ROOT/scripts/device-lifecycle/collect-evidence.sh"
LIST="$ROOT/public-surface/surfaces.lock"
W="$TMP_ROOT/w"
BIN="$W/bin"
mkdir -p "$BIN"

# listed <key>: the value of <key> in the surface list.
listed() {
	python3 -I -c 'import sys
for line in open(sys.argv[1], encoding="utf-8"):
    key, sep, value = line.strip().partition("=")
    if sep and key.strip() == sys.argv[2]:
        print(value.strip())
        break' "$LIST" "$1"
}
VERSION=$(listed evidence_bundle_version)
FORMAT=$(listed evidence_bundle_format)
expect "the list names the bundle's version ($VERSION) and format ($FORMAT)" test -n "$VERSION" -a -n "$FORMAT"
G="$ROOT/test/golden/evidence-bundle/v$VERSION"
CASES=()
for d in "$G"/*/; do
	[ -d "$d" ] && CASES+=("$(basename "$d")")
done
expect "the goldens of version $VERSION hold the cases rsa-ek-v2 and ecc-ek-v3" \
	test -d "$G/rsa-ek-v2" -a -d "$G/ecc-ek-v3"

# Doubles of the enclave command and tpm2_readpublic: each returns the bytes of
# the case named by $GOLDEN, and the enclave double refuses a nonce that is not
# the case's own.
cat >"$BIN/ele-attest" <<'EOF'
#!/usr/bin/env bash
exec python3 -I -c '
import base64, json, os, sys
case = os.environ["GOLDEN"]
nonce = open(os.path.join(case, "d3-nonce.hex")).read().strip()
if sys.argv[1] != nonce:
    sys.exit("ele-attest double: the nonce is not the case nonce")
ele = json.load(open(os.path.join(case, "d3-bundle.json")))["ele_attestation"]
unb = lambda s: base64.urlsafe_b64decode(s + "=" * (-len(s) % 4))
open(sys.argv[2], "wb").write(unb(ele["signed"]))
open(sys.argv[3], "wb").write(unb(ele["signature"]))
' "$@"
EOF
cat >"$BIN/tpm2_readpublic" <<'EOF'
#!/usr/bin/env bash
out=
while [ $# -gt 0 ]; do
	[ "$1" != -o ] || out=$2
	shift
done
cp "$GOLDEN/d3-ek.tss" "$out"
EOF
for n in tpm2_createek tpm2_clear tpm2_evictcontrol tpm2_nvwrite tpm2_nvdefine; do
	printf '#!/usr/bin/env bash\necho "FORBIDDEN %s" >&2\nexit 1\n' "$n" >"$BIN/$n"
done
chmod +x "$BIN"/*

# arg <case dir> <key>: a value of the case's d3-args.txt.
arg() {
	local line
	while IFS= read -r line; do
		[[ $line != "$2="* ]] || { printf '%s\n' "${line#*=}"; return; }
	done <"$1/d3-args.txt"
}

# write <case dir> <collector> <out>: run the collector as board step D3 did.
write() {
	local nonce
	nonce=$(tr -d '\n' <"$1/d3-nonce.hex")
	run env PATH="$BIN:$PATH" GOLDEN="$1" ELE_ATTEST_CMD="$BIN/ele-attest" "$2" --nonce "$nonce" \
		--response-version "$(arg "$1" response_version)" --ek-handle "$(arg "$1" ek_handle)" \
		--ek-template "$(arg "$1" ek_template)" -o "$3"
}

# writer_matches <root> <written> <golden>: before the freeze (no
# public-surface/freeze.lock under <root>) the written bundle is the golden byte
# for byte; from the freeze, every key and value of the golden is in it, so a
# key added by the collector passes and a key changed or gone fails.
writer_matches() {
	if [ ! -e "$1/public-surface/freeze.lock" ] && [ ! -L "$1/public-surface/freeze.lock" ]; then
		cmp -s "$2" "$3"
		return
	fi
	python3 -I -c 'import json, sys
def holds(out, gold):
    if isinstance(gold, dict):
        return isinstance(out, dict) and all(k in out and holds(out[k], v) for k, v in gold.items())
    return out == gold
with open(sys.argv[1]) as a, open(sys.argv[2]) as b:
    sys.exit(0 if holds(json.load(a), json.load(b)) else 1)' "$2" "$3"
}
FROZEN="$W/frozen"
mkdir -p "$FROZEN/public-surface"
printf 'release v1.0.0-rc1\n' >"$FROZEN/public-surface/freeze.lock"

for c in "${CASES[@]}"; do
	case_dir="$G/$c"
	# Reader.
	run make -s -C "$ROOT" device-lifecycle-capture-check DL_CAPTURE="$case_dir"
	check "reader: make device-lifecycle-capture-check passes the golden $c" 0 \
		"PASS files:" "PASS bundle:" "PASS nonce:" "PASS ek:" "PASS fuses-unchanged:" \
		"SUMMARY device-lifecycle-capture-check: PASS"
	run python3 -I -c 'import json, sys
b = json.load(open(sys.argv[1]))
print("format=%s version=%s" % (b["format"], b["version"]))' "$case_dir/d3-bundle.json"
	check "reader: the golden $c carries the format and version the list names" 0 \
		"format=$FORMAT version=$VERSION"
	# Writer.
	write "$case_dir" "$COLLECT" "$W/$c.json"
	check "writer: the collector runs on the inputs of $c" 0 "collect-evidence: wrote"
	expect "writer: the collector writes the d3-bundle.json of $c (byte for byte before the freeze)" \
		writer_matches "$ROOT" "$W/$c.json" "$case_dir/d3-bundle.json"
	expect "writer: from the freeze, the collector's bundle of $c holds every key and value of the golden" \
		writer_matches "$FROZEN" "$W/$c.json" "$case_dir/d3-bundle.json"
done

# Reader negatives: a copy of a golden whose bundle loses, renames or gains a key.
# mutate <case> <what>: a scratch copy of the case with its bundle changed.
mutate() {
	rm -rf "$W/bad"
	cp -R "$G/$1" "$W/bad"
	python3 -I -c 'import json, sys
path, what = sys.argv[1], sys.argv[2]
b = json.load(open(path))
if what == "removed":
    del b["binding"]
elif what == "renamed":
    b["ele_attestation"]["nonce"] = b["ele_attestation"].pop("verifier_nonce")
elif what == "added":
    b["issued_at"] = "2026-01-01T00:00:00Z"
elif what == "changed":
    b["ftpm_ek"]["template"] = b["ftpm_ek"]["template"] + "-changed"
open(path, "w").write(json.dumps(b, sort_keys=True, separators=(",", ":")) + "\n")' "$W/bad/d3-bundle.json" "$2"
}
mutate rsa-ek-v2 removed
run make -s -C "$ROOT" device-lifecycle-capture-check DL_CAPTURE="$W/bad"
check "reader negative: a golden without the key binding fails" nonzero \
	"FAIL bundle: keys ['ele_attestation', 'format', 'ftpm_ek', 'version']" "SUMMARY device-lifecycle-capture-check: FAIL"
mutate ecc-ek-v3 renamed
run make -s -C "$ROOT" device-lifecycle-capture-check DL_CAPTURE="$W/bad"
check "reader negative: a golden whose verifier_nonce is renamed fails" nonzero \
	"FAIL bundle: ele_attestation keys" "FAIL nonce: ele_attestation.verifier_nonce is not unpadded base64url" \
	"SUMMARY device-lifecycle-capture-check: FAIL"
mutate rsa-ek-v2 added
run make -s -C "$ROOT" device-lifecycle-capture-check DL_CAPTURE="$W/bad"
check "reader negative: a golden with an added key fails" nonzero \
	"FAIL bundle: keys ['binding', 'ele_attestation', 'format', 'ftpm_ek', 'issued_at', 'version']" \
	"SUMMARY device-lifecycle-capture-check: FAIL"

# Writer negative: a copy of the collector that renames verifier_nonce.
python3 -I -c 'import sys
src = open(sys.argv[1]).read()
key = chr(34) + "verifier_nonce" + chr(34)
assert src.count(key) == 1
open(sys.argv[2], "w").write(src.replace(key, chr(34) + "nonce" + chr(34)))' "$COLLECT" "$W/collect-renamed.sh"
chmod +x "$W/collect-renamed.sh"
write "$G/rsa-ek-v2" "$W/collect-renamed.sh" "$W/renamed.json"
check "writer negative: the renaming collector still runs" 0 "collect-evidence: wrote"
expect "writer negative: its bundle differs from the golden" \
	test -s "$W/renamed.json" -a "$(writer_matches "$ROOT" "$W/renamed.json" "$G/rsa-ek-v2/d3-bundle.json"; echo $?)" = 1
expect "writer negative from the freeze: its bundle lacks verifier_nonce, a key of the golden" \
	test -s "$W/renamed.json" -a "$(writer_matches "$FROZEN" "$W/renamed.json" "$G/rsa-ek-v2/d3-bundle.json"; echo $?)" = 1

# From the freeze the writer comparison is additive: a bundle with a key added
# matches the golden, a bundle with a key changed or removed does not. Before
# it, the added key fails too: the comparison is byte for byte.
mutate rsa-ek-v2 added
expect "writer from the freeze: a bundle with a key added passes" \
	writer_matches "$FROZEN" "$W/bad/d3-bundle.json" "$G/rsa-ek-v2/d3-bundle.json"
expect "writer before the freeze: a bundle with a key added fails" \
	test "$(writer_matches "$ROOT" "$W/bad/d3-bundle.json" "$G/rsa-ek-v2/d3-bundle.json"; echo $?)" = 1
for what in changed removed; do
	mutate ecc-ek-v3 "$what"
	expect "writer negative from the freeze: a bundle with a key $what fails" \
		test "$(writer_matches "$FROZEN" "$W/bad/d3-bundle.json" "$G/ecc-ek-v3/d3-bundle.json"; echo $?)" = 1
done

# The provisioning record: every golden under
# test/golden/station-record/v<station_record_version>/ is a synthetic record
# written to the Fields table of record-format.md. Reader: the record checker
# accepts each (a pre-close-* case in --pre-close mode). Fields: every top-level
# key of every golden is a field the checker knows (--fields), and the goldens
# together hold every field it knows. Negatives: a golden without a required
# field is refused; a checker copy without a field fails the comparison.
RCHK="$ROOT/test/okp/record-check.py"
RVERSION=$(listed station_record_version)
R="$ROOT/test/golden/station-record/v$RVERSION"
expect "the goldens of record version $RVERSION hold closed-a1, closed-b0 and pre-close-a1" \
	test -f "$R/closed-a1.json" -a -f "$R/closed-b0.json" -a -f "$R/pre-close-a1.json"
RCASES=()
for f in "$R"/*.json; do
	[ -f "$f" ] && RCASES+=("$(basename "$f" .json)")
done

for c in "${RCASES[@]}"; do
	flag=()
	[[ $c != pre-close-* ]] || flag=(--pre-close)
	run python3 -I "$RCHK" "${flag[@]}" "$R/$c.json"
	check "record reader: record-check.py accepts the golden $c${flag[*]:+ (${flag[*]})}" 0 "$c.json: ok"
done

# keys_of <file>...: the top-level keys of each record, one per line, sorted.
keys_of() {
	python3 -I -c 'import json, sys
keys = set()
for path in sys.argv[1:]:
    keys.update(json.load(open(path, encoding="utf-8")))
print("\n".join(sorted(keys)))' "$@"
}
# fields_gap <checker> <file>...: the golden keys the checker does not know,
# then the fields it knows that no golden holds; nothing when the two agree.
fields_gap() {
	local chk=$1 known held
	shift
	known=$(python3 -I "$chk" --fields | LC_ALL=C sort) || {
		echo "the checker printed no fields"
		return
	}
	held=$(keys_of "$@")
	LC_ALL=C comm -13 <(printf '%s\n' "$known") <(printf '%s\n' "$held") | sed 's/^/unknown key: /'
	LC_ALL=C comm -23 <(printf '%s\n' "$known") <(printf '%s\n' "$held") | sed 's/^/no golden holds: /'
}
RFILES=()
for c in "${RCASES[@]}"; do RFILES+=("$R/$c.json"); done
gap=$(fields_gap "$RCHK" "${RFILES[@]}")
if [ -z "$gap" ] && [ "${#RFILES[@]}" -gt 0 ]; then
	pass "record fields: the goldens' keys are the fields record-check.py --fields prints"
else
	fail "record fields: the goldens' keys are the fields record-check.py --fields prints" "$gap"
fi

# Record negatives.
python3 -I -c 'import json, sys
r = json.load(open(sys.argv[1], encoding="utf-8"))
del r["boot_image_digest"]
open(sys.argv[2], "w", encoding="utf-8").write(json.dumps(r, indent=2) + "\n")' "$R/closed-a1.json" "$W/no-digest.json"
run python3 -I "$RCHK" "$W/no-digest.json"
check "record reader negative: a golden without boot_image_digest is refused" 1 \
	"no-digest.json: \$.boot_image_digest: required field is missing"
run python3 -I "$RCHK" "$R/pre-close-a1.json"
check "record reader negative: the pre-close golden is refused outside --pre-close" 1 \
	"\$.life_cycle_after: required field is missing"
python3 -I -c 'import sys
src = open(sys.argv[1], encoding="utf-8").read()
row = "    (\"pqc_srk_hash\", str, False, \"SRK hash row: B0 only\"),\n"
assert src.count(row) == 1
open(sys.argv[2], "w", encoding="utf-8").write(src.replace(row, ""))' "$RCHK" "$W/record-check-short.py"
gap=$(fields_gap "$W/record-check-short.py" "${RFILES[@]}")
expect "record fields negative: a checker without pqc_srk_hash fails the comparison" \
	test "$gap" = "unknown key: pqc_srk_hash"

after=$(cd "$ROOT" && git status --porcelain --ignored)
if [ "$before" = "$after" ]; then pass "the clone is unchanged"; else fail "the clone is unchanged" "$after"; fi
finish

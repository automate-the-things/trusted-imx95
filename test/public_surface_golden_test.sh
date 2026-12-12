#!/usr/bin/env bash
# The golden evidence bundles of test/fixtures/golden/evidence-bundle/v1: the
# reader (device-lifecycle-capture-check) passes every case, the writer
# (collect-evidence.sh, fed doubles that return the case's own bytes) writes
# the case's bundle byte for byte, and a bundle whose key is removed, renamed
# or added, or a collector that renames a key, fails. No key, no board.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

GOLD="$ROOT/test/fixtures/golden/evidence-bundle"
COLLECT="$ROOT/scripts/device-lifecycle/collect-evidence.sh"
READER="$ROOT/scripts/device-lifecycle-capture-check.py"
CASES="rsa-ek-v2 ecc-ek-v3"
W="$TMP_ROOT/w"
BIN="$W/bin"
mkdir -p "$BIN"

# argval <case> <key>: a value of the case's d3-args.txt.
argval() {
	local line
	while IFS= read -r line || [ -n "$line" ]; do
		case $line in "$2="*) printf '%s' "${line#*=}" ;; esac
	done <"$GOLD/v1/$1/d3-args.txt"
}

# listing <dir>: the names in the directory, dot names included, sorted, each followed by a space.
listing() {
	local f
	for f in "$1"/* "$1"/.[!.]* "$1"/..?*; do
		[ -e "$f" ] || [ -L "$f" ] || continue
		printf '%s\n' "${f##*/}"
	done | LC_ALL=C sort | tr '\n' ' '
}

# doubles <case>: ele-attest and tpm2_readpublic return the case's own bytes.
doubles() {
	local c=$1
	cat >"$BIN/ele-attest" <<EOF
#!/usr/bin/env bash
cp "$GOLD/v1.inputs/$c/signed.bin" "\$2"
cp "$GOLD/v1.inputs/$c/sig.bin" "\$3"
EOF
	cat >"$BIN/tpm2_readpublic" <<EOF
#!/usr/bin/env bash
out=
while [ \$# -gt 0 ]; do
	[ "\$1" != -o ] || out=\$2
	shift
done
cp "$GOLD/v1/$c/d3-ek.tss" "\$out"
EOF
	chmod +x "$BIN/ele-attest" "$BIN/tpm2_readpublic"
}

# write_bundle <collector> <case> <out>: the collector's run on the case's inputs.
write_bundle() {
	local c=$2 nonce
	nonce=$(<"$GOLD/v1/$c/d3-nonce.hex")
	doubles "$c"
	run env PATH="$BIN:$PATH" ELE_ATTEST_CMD="$BIN/ele-attest" bash "$1" --nonce "$nonce" \
		--response-version "$(argval "$c" response_version)" --ek-handle "$(argval "$c" ek_handle)" \
		--ek-template "$(argval "$c" ek_template)" -o "$3"
}

# mutate <case> <dir> <mode>: a scratch copy of the case whose bundle has a key removed, renamed or added.
mutate() {
	cp -R "$GOLD/v1/$1" "$2"
	python3 -I - "$2/d3-bundle.json" "$3" <<'EOF'
import json, sys
path, mode = sys.argv[1], sys.argv[2]
with open(path) as fh:
    bundle = json.load(fh)
if mode == "removed":
    del bundle["binding"]
elif mode == "renamed":
    bundle["bindings"] = bundle.pop("binding")
else:
    bundle["extra"] = 1
with open(path, "w") as fh:
    json.dump(bundle, fh, separators=(",", ":"), sort_keys=True)
    fh.write("\n")
EOF
}

for c in $CASES; do
	expect "$c: the case directory holds exactly the six files" \
		test "$(listing "$GOLD/v1/$c")" = "d3-args.txt d3-bundle.json d3-ek.tss d3-nonce.hex fuses-after.txt fuses-before.txt "
	run make -C "$ROOT" device-lifecycle-capture-check DL_CAPTURE="$GOLD/v1/$c"
	check "$c: the reader passes the golden" 0 "SUMMARY device-lifecycle-capture-check: PASS"
done

for c in $CASES; do
	rm -f "$W/out.json"
	write_bundle "$COLLECT" "$c" "$W/out.json"
	check "$c: the collector runs on the case's inputs" 0 "wrote"
	expect "$c: the collector writes the golden bundle byte for byte" cmp -s "$W/out.json" "$GOLD/v1/$c/d3-bundle.json"
done

for mode in removed renamed added; do
	d="$TMP_ROOT/mut-$mode"
	mutate rsa-ek-v2 "$d" "$mode"
	run python3 -I "$READER" "$d"
	check "a golden copy with a key $mode fails the reader" 1 "FAIL bundle"
done

# a collector copy that renames a key writes a bundle that is not the golden
mkdir -p "$TMP_ROOT/coll"
body=$(<"$COLLECT")
printf '%s\n' "${body//\"binding\"/\"bindings\"}" >"$TMP_ROOT/coll/collect-evidence.sh"
expect "the collector copy differs from the collector" test "$(<"$TMP_ROOT/coll/collect-evidence.sh")" != "$body"
rm -f "$W/out.json"
write_bundle "$TMP_ROOT/coll/collect-evidence.sh" rsa-ek-v2 "$W/out.json"
check "a collector copy that renames a key still writes" 0 "wrote"
expect "a collector copy that renames a key fails the writer comparison" \
	test ! "$(cmp -s "$W/out.json" "$GOLD/v1/rsa-ek-v2/d3-bundle.json" && echo same)" = same

finish

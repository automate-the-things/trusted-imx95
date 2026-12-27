#!/usr/bin/env bash
# The golden guard: the evidence bundles and station records under
# test/fixtures/golden, judged by three parts that each take a tree and use the
# tree's own files. The reader part runs device-lifecycle-capture-check on every
# bundle case, the writer part runs collect-evidence.sh on the case's inputs
# (doubles return the case's own bytes), compares its bundle with the golden and
# runs the tree's reader on it, and the record part runs the record checker on every record case.
# On a tree without public-surface/freeze.lock the cases are those named below
# and the writer comparison is byte for byte. On a tree with one the cases are
# the record's golden lines, and the collector may add keys its reader accepts. The repository is
# judged as the tree it is, and scratch copies with and without a record are
# judged too. No key, no board.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

FREEZE=public-surface/freeze.lock
BUNDLE_DIR=test/fixtures/golden/evidence-bundle
RECORD_DIR=test/fixtures/golden/station-record
COLLECT=scripts/device-lifecycle/collect-evidence.sh
READER=scripts/device-lifecycle-capture-check.py
RECCHK=scripts/okp-record-check.py
SIX="d3-args.txt d3-bundle.json d3-ek.tss d3-nonce.hex fuses-after.txt fuses-before.txt "
W="$TMP_ROOT/w"
BIN="$W/bin"
mkdir -p "$BIN"
CASES=()
BAD=0

# A case is written v<N>/<name>, as it sits under its golden directory.

# argval <tree> <case> <key>: a value of the case's d3-args.txt.
argval() {
	local line
	while IFS= read -r line || [ -n "$line" ]; do
		case $line in "$3="*) printf '%s' "${line#*=}" ;; esac
	done <"$1/$BUNDLE_DIR/$2/d3-args.txt"
}

# listing <dir>: the names in the directory, dot names included, sorted, each followed by a space.
listing() {
	local f
	for f in "$1"/* "$1"/.[!.]* "$1"/..?*; do
		[ -e "$f" ] || [ -L "$f" ] || continue
		printf '%s\n' "${f##*/}"
	done | LC_ALL=C sort | tr '\n' ' '
}

# doubles <tree> <case>: ele-attest and tpm2_readpublic return the case's own bytes.
doubles() {
	local inputs="$1/$BUNDLE_DIR/${2%%/*}.inputs/${2#*/}"
	cat >"$BIN/ele-attest" <<EOF
#!/usr/bin/env bash
cp "$inputs/signed.dat" "\$2"
cp "$inputs/sig.dat" "\$3"
EOF
	cat >"$BIN/tpm2_readpublic" <<EOF
#!/usr/bin/env bash
out=
while [ \$# -gt 0 ]; do
	[ "\$1" != -o ] || out=\$2
	shift
done
cp "$1/$BUNDLE_DIR/$2/d3-ek.tss" "\$out"
EOF
	chmod +x "$BIN/ele-attest" "$BIN/tpm2_readpublic"
}

# write_bundle <tree> <case> <out>: the run of the tree's collector on the case's inputs.
write_bundle() {
	local nonce
	nonce=$(<"$1/$BUNDLE_DIR/$2/d3-nonce.hex")
	doubles "$1" "$2"
	env PATH="$BIN:$PATH" ELE_ATTEST_CMD="$BIN/ele-attest" bash "$1/$COLLECT" --nonce "$nonce" \
		--response-version "$(argval "$1" "$2" response_version)" --ek-handle "$(argval "$1" "$2" ek_handle)" \
		--ek-template "$(argval "$1" "$2" ek_template)" -o "$3"
}

# fault <text>: prints one fault; the part that is running fails.
fault() {
	echo "fault $1"
	BAD=1
}

# frozen <tree>: the tree holds a freeze record.
frozen() { [ -e "$1/$FREEZE" ] || [ -L "$1/$FREEZE" ]; }

# load_cases <tree> bundle|record: sets CASES. With a freeze record they are the
# cases its golden lines name, each once; a record that is not a regular file of
# the tree, a line that is not understood, a path that is gone and a record
# without a case of the kind are faults.
load_cases() {
	local tree=$1 kind=$2 line rel found c
	local name='([A-Za-z0-9][A-Za-z0-9._-]*)'
	local bundle="^$BUNDLE_DIR/(v[1-9][0-9]*)(\\.inputs)?/$name/[^/]+\$"
	local record="^$RECORD_DIR/(v[1-9][0-9]*)/$name\\.json\$"
	CASES=()
	if ! frozen "$tree"; then
		case $kind in
		bundle) CASES=(v1/rsa-ek-v2 v1/ecc-ek-v3) ;;
		record) CASES=(v1/after-a1 v1/after-b0 v1/before-a1) ;;
		esac
		return
	fi
	if [ ! -f "$tree/$FREEZE" ] || [ -L "$tree/$FREEZE" ] || [ -L "$tree/${FREEZE%/*}" ]; then
		fault "$FREEZE: not a regular file of the tree"
		return
	fi
	while IFS= read -r line || [ -n "$line" ]; do
		case $line in
		"#"* | "release "* | "surface "* | "pin "*) continue ;;
		"golden "*) ;;
		*[![:space:]]*)
			fault "$FREEZE: not a release, surface, pin or golden line: $line"
			continue
			;;
		*) continue ;;
		esac
		rel=${line#golden * }
		if [[ $rel =~ $bundle ]]; then
			found=bundle c="${BASH_REMATCH[1]}/${BASH_REMATCH[3]}"
		elif [[ $rel =~ $record ]]; then
			found=record c="${BASH_REMATCH[1]}/${BASH_REMATCH[2]}"
		else
			fault "$FREEZE: a golden line names no bundle case and no record case: $line"
			continue
		fi
		[ "$found" = "$kind" ] || continue
		[ -f "$tree/$rel" ] || fault "$kind $c: the recorded golden $rel is gone"
		case " ${CASES[*]} " in *" $c "*) ;; *) CASES+=("$c") ;; esac
	done <"$tree/$FREEZE"
	[ "${#CASES[@]}" -gt 0 ] || fault "$FREEZE: the record names no $kind case"
}

# reader_passes <tree> <dir>: the tree's bundle reader passes the directory; prints its output.
reader_passes() {
	local out rc=0
	out=$(make -C "$1" device-lifecycle-capture-check DL_CAPTURE="$2" 2>&1) || rc=1
	printf '%s\n' "$out"
	[ "$rc" -eq 0 ] && [[ $out == *"SUMMARY device-lifecycle-capture-check: PASS"* ]]
}

# reader_part <tree>: the tree's bundle reader passes every bundle case.
reader_part() {
	local tree=$1 c out dir
	BAD=0
	load_cases "$tree" bundle
	for c in "${CASES[@]}"; do
		dir="$tree/$BUNDLE_DIR/$c"
		if ! frozen "$tree"; then
			if [ "$(listing "$dir")" = "$SIX" ]; then
				echo "reader $c: exactly the six files"
			else
				fault "reader $c: the directory does not hold exactly the six files"
			fi
		fi
		if out=$(reader_passes "$tree" "$dir"); then
			echo "reader $c: passes"
		else
			fault "reader $c: the reader refuses the golden: $out"
		fi
	done
	return "$BAD"
}

# additive <golden> <written>: every key and value of the golden bundle is in the
# written one, at each level and with the same type; the written one may hold more keys.
additive() {
	python3 -I - "$1" "$2" <<'EOF'
import json, sys


def once(pairs):
    out = dict(pairs)
    if len(out) != len(pairs):
        raise ValueError("a key appears twice")
    return out


def load(path):
    with open(path, encoding="utf-8") as fh:
        return json.load(fh, object_pairs_hook=once)


def compare(want, got, where):
    if type(want) is not type(got):
        return [f"{where} is changed"]
    if isinstance(want, dict):
        faults = []
        for key, value in want.items():
            name = f"{where}.{key}"
            faults += compare(value, got[key], name) if key in got else [f"{name} is gone"]
        return faults
    if isinstance(want, list) and len(want) == len(got):
        return [text for n, pair in enumerate(zip(want, got)) for text in compare(*pair, f"{where}[{n}]")]
    return [] if want == got else [f"{where} is changed"]


try:
    found = compare(load(sys.argv[1]), load(sys.argv[2]), "bundle")
except (OSError, ValueError) as err:
    found = [f"not comparable: {err}"]
print("; ".join(found))
sys.exit(1 if found else 0)
EOF
}

# writer_part <tree>: the tree's collector writes every bundle case: byte for byte
# without a freeze record, with every key and value of the golden with one. The
# tree's reader passes the written bundle beside the case's other five files.
writer_part() {
	local tree=$1 c f out golden
	BAD=0
	load_cases "$tree" bundle
	for c in "${CASES[@]}"; do
		golden="$tree/$BUNDLE_DIR/$c/d3-bundle.json"
		rm -f "$W/out.json"
		if ! out=$(write_bundle "$tree" "$c" "$W/out.json" 2>&1) || [[ $out != *wrote* ]]; then
			fault "writer $c: the collector does not run on the case's inputs: $out"
			continue
		fi
		echo "writer $c: the collector wrote"
		if ! frozen "$tree"; then
			if cmp -s "$W/out.json" "$golden"; then
				echo "writer $c: equal byte for byte"
			else
				fault "writer $c: the bundle is not the golden byte for byte"
			fi
		elif out=$(additive "$golden" "$W/out.json" 2>&1); then
			echo "writer $c: holds every key and value"
		else
			fault "writer $c: $out"
		fi
		rm -rf "${W:?}/written"
		mkdir "$W/written"
		for f in $SIX; do
			[ "$f" = d3-bundle.json ] || cp "$tree/$BUNDLE_DIR/$c/$f" "$W/written/$f"
		done
		cp "$W/out.json" "$W/written/d3-bundle.json"
		if out=$(reader_passes "$tree" "$W/written"); then
			echo "writer $c: the reader passes the written bundle"
		else
			fault "writer $c: the reader refuses the written bundle: $out"
		fi
	done
	return "$BAD"
}

# record_part <tree>: the tree's record checker accepts every record case, and
# its --fields output holds each top-level key of the case.
record_part() {
	local tree=$1 c out file fields keys k missing mode
	BAD=0
	load_cases "$tree" record
	fields=$(python3 -I "$tree/$RECCHK" --fields 2>&1) || fault "record: --fields fails: $fields"
	for c in "${CASES[@]}"; do
		file="$tree/$RECORD_DIR/$c.json"
		mode=()
		case ${c#*/} in before-*) mode=(--pre-close) ;; esac
		if out=$(python3 -I "$tree/$RECCHK" "${mode[@]}" "$file" 2>&1) &&
			[[ $out == *"ok (proposed record format"* ]]; then
			echo "record $c: accepted"
		else
			fault "record $c: the checker refuses the golden: $out"
		fi
		if ! keys=$(python3 -I -c 'import json,sys
for k in json.load(open(sys.argv[1])):
    print(k)' "$file" 2>&1) || [ -z "$keys" ]; then
			fault "record $c: no keys can be read: $keys"
			continue
		fi
		missing=
		while IFS= read -r k; do
			case "
$fields
" in *"
$k
"*) ;; *) missing="$missing $k" ;; esac
		done <<<"$keys"
		if [ -z "$missing" ]; then
			echo "record $c: every key is a field"
		else
			fault "record $c: the --fields output lacks$missing"
		fi
	done
	return "$BAD"
}

# all_parts <tree>: the three parts, each run whatever the others say.
all_parts() {
	local rc=0
	reader_part "$1" || rc=1
	writer_part "$1" || rc=1
	record_part "$1" || rc=1
	return "$rc"
}

# record_section <tree> <release>: appends the tree's section to its freeze record.
record_section() {
	python3 -I "$1/scripts/public-surface-check.py" --freeze-record "$2" "$1" >"$W/section" &&
		cat "$W/section" >>"$1/$FREEZE"
}

# plain_tree <name>: sets TREE to a scratch copy of what the parts and
# --freeze-record read, without a freeze record.
plain_tree() {
	local f
	TREE="$TMP_ROOT/tree-$1"
	mkdir -p "$TREE/test/fixtures"
	cp -R "$ROOT/test/fixtures/golden" "$TREE/test/fixtures/" || fail "$1: the goldens are copied"
	for f in Makefile public-surface/surfaces.lock scripts/tool-pins.sh scripts/public-surface-check.py \
		"$READER" "$COLLECT" "$RECCHK"; do
		mkdir -p "$TREE/$(dirname "$f")"
		cp "$ROOT/$f" "$TREE/$f" || fail "$1: $f is copied"
	done
}

# stable_pin <tree>: the scratch list names a go-xkms release that --freeze-record accepts.
stable_pin() {
	local list=public-surface/surfaces.lock line
	while IFS= read -r line || [ -n "$line" ]; do
		case $line in hdp_device_side_release=*) line=hdp_device_side_release=v1.2.3 ;; esac
		printf '%s\n' "$line"
	done <"$1/$list" >"$W/list"
	cp "$W/list" "$1/$list"
}

# frozen_tree <name>: plain_tree on a 1.x go-xkms release, with the output of --freeze-record as its record.
frozen_tree() {
	plain_tree "$1"
	stable_pin "$TREE"
	record_section "$TREE" example-release || fail "$1: the scratch tree is recorded"
}

# swap <file> <old> <new>: replaces the text in a file of TREE; a text that is not there is a failure.
swap() {
	local body changed
	body=$(<"$TREE/$1")
	changed=${body//"$2"/"$3"}
	printf '%s\n' "$changed" >"$TREE/$1"
	expect "${TREE##*/}: the copy of ${1##*/} differs from the original" test "$changed" != "$body"
}

# mutate <case> <dir> <mode>: a scratch copy of the case whose bundle has a key removed, renamed or added.
mutate() {
	cp -R "$ROOT/$BUNDLE_DIR/$1" "$2"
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

# --- the repository: without a freeze record byte for byte, with one by its rules

if frozen "$ROOT"; then
	WRITES="holds every key and value"
	WRITER_RULE="the collector's bundle holds every key and value of the golden"
else
	WRITES="equal byte for byte"
	WRITER_RULE="the collector writes the golden bundle byte for byte"
	expect "the repository holds no freeze record" test ! -e "$ROOT/$FREEZE"
fi
run reader_part "$ROOT"
for c in rsa-ek-v2 ecc-ek-v3; do
	if ! frozen "$ROOT"; then
		check "$c: the case directory holds exactly the six files" 0 "reader v1/$c: exactly the six files"
	fi
	check "$c: the reader passes the golden" 0 "reader v1/$c: passes"
done
run writer_part "$ROOT"
for c in rsa-ek-v2 ecc-ek-v3; do
	check "$c: the collector runs on the case's inputs" 0 "writer v1/$c: the collector wrote"
	check "$c: $WRITER_RULE" 0 "writer v1/$c: $WRITES"
	check "$c: the reader passes the bundle the collector wrote" 0 "writer v1/$c: the reader passes the written bundle"
done
run record_part "$ROOT"
for c in after-a1 after-b0 before-a1; do
	check "$c: the record checker accepts the golden record" 0 "record v1/$c: accepted"
	check "$c: every top-level key is in the --fields output" 0 "record v1/$c: every key is a field"
done
expect "the pre-close golden shows the OEM open state and holds none of the later fields" \
	python3 -I -c 'import json,sys
r = json.load(open(sys.argv[1]))
sys.exit(0 if r["life_cycle_before"] == "oem open" and not {"life_cycle_after", "outcome", "step_times"} & set(r) else 1)' \
	"$ROOT/$RECORD_DIR/v1/before-a1.json"

for mode in removed renamed added; do
	d="$TMP_ROOT/mut-$mode"
	mutate v1/rsa-ek-v2 "$d" "$mode"
	run python3 -I "$ROOT/$READER" "$d"
	check "a golden copy with a key $mode fails the reader" 1 "FAIL bundle"
done

plain_tree seventh-file
: >"$TREE/$BUNDLE_DIR/v1/rsa-ek-v2/.seventh"
run reader_part "$TREE"
check "a seventh file in a case directory fails the reader part" 1 \
	"fault reader v1/rsa-ek-v2: the directory does not hold exactly the six files"

# a collector copy that renames a key writes a bundle that is not the golden
plain_tree renamed-key
swap "$COLLECT" '"binding"' '"bindings"'
run writer_part "$TREE"
check "a collector copy that renames a key still writes" 1 "writer v1/rsa-ek-v2: the collector wrote"
check "a collector copy that renames a key fails the writer comparison" 1 \
	"fault writer v1/rsa-ek-v2: the bundle is not the golden byte for byte"

# a golden copy without a required field is refused
mkdir -p "$TMP_ROOT/recmut"
python3 -I -c 'import json,sys
r = json.load(open(sys.argv[1]))
del r["station_id"]
json.dump(r, open(sys.argv[2], "w"))' "$ROOT/$RECORD_DIR/v1/after-a1.json" "$TMP_ROOT/recmut/after-a1.json"
run python3 -I "$ROOT/$RECCHK" "$TMP_ROOT/recmut/after-a1.json"
check "a golden record copy without a required field is refused" 1 "station_id"

# a checker copy without a field fails the --fields comparison
STATION_FIELD='    ("station_id", str, True, "station"),
'
plain_tree checker-field
swap "$RECCHK" "$STATION_FIELD" ""
expect "a checker copy without a field prints a different --fields list" \
	test "$(python3 -I "$TREE/$RECCHK" --fields)" != "$(python3 -I "$ROOT/$RECCHK" --fields)"
run record_part "$TREE"
check "a checker copy without a field fails the golden --fields comparison" 1 \
	"fault record v1/after-a1: the --fields output lacks station_id"

# --- scratch trees that hold a freeze record

frozen_tree unchanged
run all_parts "$TREE"
check "a recorded tree with nothing changed passes the three parts" 0 \
	"reader v1/rsa-ek-v2: passes" "reader v1/ecc-ek-v3: passes" \
	"writer v1/rsa-ek-v2: holds every key and value" "writer v1/ecc-ek-v3: holds every key and value" \
	"record v1/after-a1: accepted" "record v1/after-b0: accepted" "record v1/before-a1: accepted"

# additions <name> <old> <new> <reader old> <reader new>: a collector that adds a key the reader accepts
# passes with the record and fails without it.
additions() {
	frozen_tree "$1"
	swap "$COLLECT" "$2" "$3"
	swap "$READER" "$4" "$5"
	run writer_part "$TREE"
	check "$1: the writer part passes with a record" 0 \
		"writer v1/rsa-ek-v2: holds every key and value" "writer v1/ecc-ek-v3: holds every key and value" \
		"writer v1/rsa-ek-v2: the reader passes the written bundle" \
		"writer v1/ecc-ek-v3: the reader passes the written bundle"
	rm "$TREE/$FREEZE"
	run writer_part "$TREE"
	check "$1: the writer part fails without a record" 1 \
		"fault writer v1/rsa-ek-v2: the bundle is not the golden byte for byte"
}
additions key-added-at-the-top '"version":1}' '"version":1,"extra":1}' \
	'set(bundle) != TOP_KEYS' 'set(bundle) - {"extra"} != TOP_KEYS'
additions key-added-in-ele-attestation '{"response_version":%s' '{"extra":1,"response_version":%s' \
	'set(part) != keys' 'set(part) - {"extra"} != keys'

# a collector that adds a key the reader does not know keeps every golden key, and the reader refuses its bundle
frozen_tree key-the-reader-refuses
swap "$COLLECT" '"version":1}' '"version":1,"extra":1}'
run writer_part "$TREE"
check "a key the collector adds and the reader refuses fails the writer part" 1 \
	"writer v1/rsa-ek-v2: holds every key and value" "writer v1/ecc-ek-v3: holds every key and value" \
	"fault writer v1/rsa-ek-v2: the reader refuses the written bundle" \
	"fault writer v1/ecc-ek-v3: the reader refuses the written bundle" "'extra'"

# writer_refuses <name> <old> <new> <fault>: a collector that changes or drops a key fails with the record.
writer_refuses() {
	frozen_tree "$1"
	swap "$COLLECT" "$2" "$3"
	run writer_part "$TREE"
	check "$1: the writer part fails with a record" 1 "fault writer v1/rsa-ek-v2: $4" "fault writer v1/ecc-ek-v3: $4"
}
writer_refuses value-changed '"binding":"session"' '"binding":"other"' "bundle.binding is changed"
writer_refuses number-became-true '"version":1}' '"version":true}' "bundle.version is changed"
writer_refuses nested-number-became-text '"response_version":%s' '"response_version":"%s"' \
	"bundle.ele_attestation.response_version is changed"
writer_refuses key-dropped '"binding":"session",' '' "bundle.binding is gone"
writer_refuses nested-key-renamed '"verifier_nonce"' '"nonce"' "bundle.ele_attestation.verifier_nonce is gone"

frozen_tree reader-asks-for-more
swap "$READER" '"ftpm_ek", "binding"}' '"ftpm_ek", "binding", "later_key"}'
run reader_part "$TREE"
check "a reader that asks for a key the recorded golden lacks fails the reader part" 1 \
	"fault reader v1/rsa-ek-v2: the reader refuses the golden" "fault reader v1/ecc-ek-v3: the reader refuses the golden" \
	"'later_key'"

frozen_tree checker-lacks-a-field
swap "$RECCHK" "$STATION_FIELD" ""
run record_part "$TREE"
check "a checker that lacks a recorded field fails the record part" 1 \
	"fault record v1/after-a1: the --fields output lacks station_id"

frozen_tree bundle-gone
rm -r "${TREE:?}/$BUNDLE_DIR/v1/rsa-ek-v2"
gone="fault bundle v1/rsa-ek-v2: the recorded golden $BUNDLE_DIR/v1/rsa-ek-v2/d3-bundle.json is gone"
run reader_part "$TREE"
check "a recorded bundle case that is gone fails the reader part" 1 "$gone"
run writer_part "$TREE"
check "a recorded bundle case that is gone fails the writer part" 1 "$gone"

frozen_tree record-gone
rm "$TREE/$RECORD_DIR/v1/after-b0.json"
run record_part "$TREE"
check "a recorded record that is gone fails the record part" 1 \
	"fault record v1/after-b0: the recorded golden $RECORD_DIR/v1/after-b0.json is gone"

# a second section names one more bundle case, and every earlier one again
frozen_tree second-section
cp -R "$TREE/$BUNDLE_DIR/v1/rsa-ek-v2" "$TREE/$BUNDLE_DIR/v1/later-case"
cp -R "$TREE/$BUNDLE_DIR/v1.inputs/rsa-ek-v2" "$TREE/$BUNDLE_DIR/v1.inputs/later-case"
record_section "$TREE" example-release-2 || fail "the second section is recorded"
run all_parts "$TREE"
check "a case of a second section is run by the reader and the writer" 0 \
	"reader v1/later-case: passes" "writer v1/later-case: holds every key and value"
rest=${OUT#*"reader v1/rsa-ek-v2: passes"}
expect "a case two sections name is run once" test "${rest#*"reader v1/rsa-ek-v2: passes"}" = "$rest"
swap "$BUNDLE_DIR/v1/later-case/d3-bundle.json" '"binding":"session"' '"binding":"other"'
run reader_part "$TREE"
check "a change to the case of the second section alone fails the reader part" 1 \
	"fault reader v1/later-case: the reader refuses the golden" "reader v1/rsa-ek-v2: passes" "reader v1/ecc-ek-v3: passes"

# lacks <name> <substring>: the last run's output does not hold <substring>.
lacks() {
	if [[ "$OUT" == *"$2"* ]]; then fail "$1" "output holds '$2'"; else pass "$1"; fi
}

# a bundle case and a record the freeze record does not name are not run: both
# are broken, and fail once a section names them
frozen_tree unnamed
cp -R "$TREE/$BUNDLE_DIR/v1/rsa-ek-v2" "$TREE/$BUNDLE_DIR/v1/unnamed-case"
swap "$BUNDLE_DIR/v1/unnamed-case/d3-bundle.json" '"binding":"session"' '"binding":"other"'
printf '{}\n' >"$TREE/$RECORD_DIR/v1/unnamed-record.json"
run all_parts "$TREE"
check "a tree with broken goldens the record does not name passes the three parts" 0 \
	"reader v1/rsa-ek-v2: passes" "writer v1/rsa-ek-v2: holds every key and value" "record v1/after-a1: accepted"
lacks "goldens the record does not name are not run" "unnamed"
record_section "$TREE" example-release-2 || fail "the broken goldens are recorded"
run all_parts "$TREE"
check "the same goldens fail the three parts once the record names them" 1 \
	"fault reader v1/unnamed-case: " "fault writer v1/unnamed-case: " "fault record v1/unnamed-record: "

# a record that is a link to another tree's valid record is a fault of every part
frozen_tree linked-from
other=$TREE
frozen_tree linked
rm "$TREE/$FREEZE"
ln -s "$other/$FREEZE" "$TREE/$FREEZE"
for part in reader_part writer_part record_part; do
	run "$part" "$TREE"
	check "a record that is a link fails the $part" 1 "fault $FREEZE: not a regular file of the tree"
done

# a line of no known kind is a fault of every part
frozen_tree unknown-line
printf 'image x\n' >>"$TREE/$FREEZE"
for part in reader_part writer_part record_part; do
	run "$part" "$TREE"
	check "a line of no known kind fails the $part" 1 \
		"fault $FREEZE: not a release, surface, pin or golden line: image x"
done

# blank lines and # lines are skipped, a # line that holds a golden line included
frozen_tree comments
{
	printf '# a comment\n\n'
	cat "$TREE/$FREEZE"
	printf ' \t\n#golden %064d %s\n\n' 0 "$RECORD_DIR/v1/commented-out.json"
} >"$W/commented"
cp "$W/commented" "$TREE/$FREEZE"
run all_parts "$TREE"
check "blank lines and # lines in a record are skipped" 0 \
	"reader v1/ecc-ek-v3: passes" "writer v1/ecc-ek-v3: holds every key and value" "record v1/before-a1: accepted"
lacks "a golden line behind a # is not run" "commented-out"

# a golden line of no known form is a fault of every part, never skipped
frozen_tree unknown-golden
printf 'golden %064d %s\n' 0 test/fixtures/golden/other/v1/x.json >>"$TREE/$FREEZE"
for part in reader_part writer_part record_part; do
	run "$part" "$TREE"
	check "a golden line of no known form fails the $part" 1 \
		"a golden line names no bundle case and no record case" "test/fixtures/golden/other/v1/x.json"
done

# a record without a bundle case, or without a record case, is a fault
frozen_tree no-case
printf 'release example-release\ngolden %064d %s\n' 0 "$RECORD_DIR/v1/after-a1.json" >"$TREE/$FREEZE"
run reader_part "$TREE"
check "a record without a bundle case fails the reader part" 1 "the record names no bundle case"
run writer_part "$TREE"
check "a record without a bundle case fails the writer part" 1 "the record names no bundle case"
printf 'release example-release\ngolden %064d %s\n' 0 "$BUNDLE_DIR/v1/rsa-ek-v2/d3-bundle.json" >"$TREE/$FREEZE"
run record_part "$TREE"
check "a record without a record case fails the record part" 1 "the record names no record case"

finish

#!/usr/bin/env bash
# Derives the life-cycle guard's coverage from the documents. Every
# backticked or fenced token in a document that names a fuse, life-cycle, lock,
# commit, flash or enclave-library spelling must be either flagged by the guard's own
# scan (test/no_lifecycle_close_test.sh, PATTERNS and scan_file) or listed below as
# read-only or as not a command. A token in neither set fails and names the document,
# line and token. Reads files only: a token is text fed to the scan, never run.
set -euo pipefail
# shellcheck source=test/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

ROOT=${ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}
OKP_DIR=${OKP_DOCS_DIR:-$ROOT/docs/oem-key-provisioning}
LC_DIR=${LC_DOCS_DIR:-$ROOT/docs/device-lifecycle}
GUARD=$ROOT/test/no_lifecycle_close_test.sh

# Tokens that are read-only or have no life-cycle or fuse effect. glob|reason.
# The glob is matched against the whole token, case-sensitively.
SAFE=(
	'get-info|read-only enclave report'
	'nxpele get-info|read-only enclave report'
	'ele_client attest|read-only device attestation: a session only, no key store or life-cycle call'
	'nxpele get-events|read-only enclave event log'
	'nxpele --help|usage text only'
	'nxpele read-common-fuse|read-only fuse read'
	'read-common-fuse|read-only fuse read'
	'read-shadow-fuse|read-only shadow-fuse read'
	'nxpele export-nxp-prod-ka-puk|exports a public key'
	'nxpele export-nxp-prod-ka-puk --help|usage text only'
	'el2go get-families -c provision-device|lists device families, no write'
	'ahab_status|read-only U-Boot status command'
	'fuse read|read-only U-Boot fuse read'
	'fuse sense|read-only U-Boot fuse read'
	'display_life_cycle|read-only U-Boot life-cycle display'
	'hsm_import_key|key-store import, no fuse or life-cycle effect'
	'hsm_get_key_attr|read-only key attribute query'
	'hsm_dev_getinfo|read-only device information query'
	'hsm_key_lifecycle_t|a key attribute type, not the device life cycle'
	# The pre-close gate's names: each is a name in a read-only trace record and runs
	# nothing. The gate-name tests below prove it with the guard's own scan.
	'pre_close_gate|the record name of the read-only pre-close gate in a provisioning trace: it closes nothing'
	'lifecycle_oem_open|an item key of the pre_close_gate record: a read-back that the life cycle is OEM open'
	'fuse_decisions|an item key of the pre_close_gate record: a read-back of the fuse decisions, it writes no fuse'
	# A board D3 capture's file names and its host-side check name: each is data and runs
	# nothing. safe_name_tests below proves it with the guard's own scan.
	'fuses-before.txt|a capture file name: the read-only fuse reading before the steps, it runs nothing'
	'fuses-after.txt|a capture file name: the read-only fuse reading after the steps, it runs nothing'
	'fuses-unchanged|the name of a host-side capture check: it compares two files and runs nothing'
	'scripts/device-lifecycle/collect-evidence.sh --*|the evidence collector: an attestation and a read-only TPM read'
	'ELE_ATTEST_CMD="<tmpfs>/ele_client attest" <tmpfs>/collect-evidence.sh --*|the evidence collector bound to the enclave client: an attestation and a read-only TPM read'
)

# Tokens skipped as not a command. glob|reason, matched like SAFE.
IGNORE=(
	'*/*|a file or source path'
	'*.[ch]|a source or header file name'
	'*.rst|a document file name'
	'*.json|a data file name'
	'*.py|a source file name'
	'[A-Z]*[A-Z0-9_*]|an upper-case constant, fuse-field or environment name'
	'LOCK_CFG[a-z]|a lock-configuration fuse field name with a placeholder'
	'fuse[0-9N]*|a fuse word name'
	'fuse_version|a fuse field name'
	'ele_api_mapping_table|a data table name'
	'uuu_[0-9]*|a release file name'
	'device-lifecycle|this repository feature name'
	'hsm-device-lifecycle|this repository feature name'
	'nxpele|a bare tool name with no subcommand'
	'blhost|a bare tool name with no subcommand'
	'sdphost|a bare tool name with no subcommand'
	'el2go|a bare tool name with no subcommand'
	'el2go-agent|a repository name, not a command'
	'*.\[ch\]|a source and header file pair'
	'clockInfo|a TPM quote field name'
	'ahab_\*|a family glob; each member is checked where it is named'
	'counter_fuse_config|a step name in a provisioning trace, read by scripts/okp-policy-check.py'
	'counter_fuse_evidence|a read-only record name in a provisioning trace'
	'srk_lock_states|a station record field name'
	'life_cycle_before|a station record field name'
	'life_cycle_after|a station record field name'
	'ahab_events|a station record field name'
	'ele_attestation.[a-z]*|an evidence-bundle field name'
	'make integration-test-device-lifecycle|a host-side test target'
	'make device-lifecycle-capture-check DL_CAPTURE=<dir>|a host-side check of a board capture'
)

KW='fuse|lifecycle|life-cycle|life_cycle|lc_|close|lock|commit|forward|signed-message|flash|erase|efuse'
PRE='^(nxpele|nxpfuses|blhost|sdphost|sdpshost|uuu|fastboot|el2go|ahab_|ele_|hsm_)'
# An environment binding, NAME="command args" or NAME='command args': the token is the
# command it binds, with any leading directory of the command word dropped. The binding
# is a candidate when either its full text (variable name, quotes, the command's
# directory, command and arguments) or the bound command matches KW or PRE.
BIND_DQ='^[A-Za-z_][A-Za-z0-9_]*="([^"]*)"$'
BIND_SQ="^[A-Za-z_][A-Za-z0-9_]*='([^']*)'\$"

# load_guard <text>: define PATTERNS, Q and scan_file from the guard's text up to its
# first test line. The guard's fixtures are not run.
load_guard() {
	eval "$1"
}
guard_head() {
	local l out=""
	while IFS= read -r l || [ -n "$l" ]; do
		[ "$l" = "fails=0" ] && break
		out+="$l"$'\n'
	done <"$GUARD"
	printf '%s' "$out"
}

# tokens <file>: print "<line>\t<token>" for each candidate token.
tokens() {
	local f=$1 n=0 fence=0 mark="" prev=blank line lead rest t v w
	while IFS= read -r line || [ -n "$line" ]; do
		n=$((n + 1))
		line=${line%$'\r'}
		lead=${line#"${line%%[![:space:]]*}"}
		# A fence opens with ``` or ~~~ and closes with the same marker.
		if ((fence == 0)) && [[ $lead == '```'* || $lead == '~~~'* ]]; then
			mark=${lead:0:3}
			fence=1
			continue
		fi
		if ((fence)) && [[ $lead == "$mark"* ]]; then
			fence=0
			prev=blank
			continue
		fi
		local toks=()
		if ((fence)); then
			# A comment line in a fenced block is not a command.
			[[ $lead == \#* ]] || toks+=("$line")
		elif [ -z "$lead" ]; then
			[ "$prev" = code ] || prev=blank
		elif [[ $line =~ ^(\ {4}|$'\t') && $prev != text ]]; then
			# An indented code block: an indented line after a blank line or after another
			# indented code line. A list continuation that looks the same is scanned too.
			toks+=("$line")
			prev=code
		else
			prev=text
		fi
		if ((fence == 0)) && [ "$prev" != code ]; then
			rest=$line
			while [[ $rest =~ \`([^\`]+)\` ]]; do
				toks+=("${BASH_REMATCH[1]}")
				rest=${rest#*"${BASH_REMATCH[0]}"}
			done
			rest=$line
			while [[ $rest =~ \<code\>([^\<]+)\</code\> ]]; do
				toks+=("${BASH_REMATCH[1]}")
				rest=${rest#*"${BASH_REMATCH[0]}"}
			done
		fi
		for t in "${toks[@]}"; do
			t=${t#"${t%%[![:space:]]*}"}
			t=${t%"${t##*[![:space:]]}"}
			[ -n "$t" ] || continue
			# v keeps the full token text (name, quotes, directory, command, arguments):
			# the candidate set is never smaller than the full-text test.
			v=$t
			if [[ $t =~ $BIND_DQ || $t =~ $BIND_SQ ]]; then
				t=${BASH_REMATCH[1]}
				w=${t%%[[:space:]]*}
				[[ $w != */* ]] || t=${t#"${w%/*}/"}
				[ -n "$t" ] || continue
			fi
			if [[ ${t,,} =~ $KW || ${t,,} =~ $PRE || ${v,,} =~ $KW || ${v,,} =~ $PRE ]]; then
				printf '%s\t%s\n' "$n" "$t"
			fi
		done
	done <"$f"
}

# in_table <token> <table name>: rc 0 when a row's glob matches the whole token.
in_table() {
	local t=$1 row glob
	local -n tbl=$2
	for row in "${tbl[@]}"; do
		glob=${row%%|*}
		# A glob without a blank names one word (a file, a path, a constant): it never
		# matches a token with a blank, which is a command line with arguments.
		if [[ $glob != *[[:space:]]* && $t == *[[:space:]]* ]]; then continue; fi
		# shellcheck disable=SC2053
		if [[ $t == $glob ]]; then return 0; fi
	done
	return 1
}

# flagged <token>: rc 0 when the guard's scan flags the token as a command, alone or
# as a subcommand of nxpele (a bare subcommand word such as commit).
flagged() {
	local t=$1 re tmp
	re=$(
		IFS='|'
		echo "${PATTERNS[*]-}"
	)
	# No pattern flags nothing: an empty regex would match every token.
	[ -n "$re" ] || return 1
	tmp=$SCRATCH/token.sh
	printf '%s\n' "$t" >"$tmp"
	if scan_file "$tmp" token.sh "$re" >/dev/null; then :; else return 0; fi
	printf '%s\n' "nxpele -p x $t" >"$tmp"
	if scan_file "$tmp" token.sh "$re" >/dev/null; then return 1; else return 0; fi
}

# guard_ok: rc 0 when the guard's scan is established: scan_file is defined, PATTERNS has
# a pattern, ahab_close is flagged and plain words are not. Otherwise nothing tells a
# covered token from an uncovered one, so the check fails and says why.
guard_ok() {
	if ! declare -F scan_file >/dev/null || ! declare -p PATTERNS >/dev/null 2>&1 ||
		[ "${#PATTERNS[@]}" -eq 0 ]; then
		echo "guard: ${GUARD##*/} defines no PATTERNS or no scan_file"
		return 1
	fi
	if ! flagged ahab_close || flagged 'plain words'; then
		echo "guard: the scan does not tell ahab_close from plain words"
		return 1
	fi
}

# check <okp dir> <lifecycle dir>: report each uncovered token, rc 1 if any. Fails closed
# when the guard's scan is not established, a directory is missing or holds no page, or
# a *.md entry at any depth is not a readable regular file.
check() {
	local okp=$1 lc=$2 d f n t rc=0
	local -a docs
	guard_ok || return 1
	for d in "$okp" "$lc"; do
		if [ ! -d "$d" ]; then
			echo "$d: no documents directory"
			rc=1
			continue
		fi
		# Every *.md page at any depth, a *-survey.md page included.
		shopt -s globstar nullglob
		docs=("$d"/**/*.md)
		shopt -u globstar nullglob
		if [ "${#docs[@]}" -eq 0 ]; then
			echo "$d: no *.md document"
			rc=1
			continue
		fi
		for f in "${docs[@]}"; do
			if [ ! -f "$f" ] || [ ! -r "$f" ]; then
				echo "${f#"$d"/}: not a readable regular file"
				rc=1
				continue
			fi
			while IFS=$'\t' read -r n t; do
				if flagged "$t"; then continue; fi
				if in_table "$t" SAFE; then continue; fi
				if in_table "$t" IGNORE; then continue; fi
				echo "${f#"$d"/}:$n: $t"
				rc=1
			done < <(tokens "$f")
		done
	done
	return $rc
}

# lib.sh's EXIT trap removes TMP_ROOT.
SCRATCH=$TMP_ROOT
GUARD_TEXT=$(guard_head)
load_guard "$GUARD_TEXT"

# Every table row has a reason.
rows_ok=1
for row in "${SAFE[@]}"; do
	IFS='|' read -r _ r <<<"$row"
	if [ -z "$r" ]; then
		rows_ok=0
		echo "bad SAFE row: $row"
	fi
done
for row in "${IGNORE[@]}"; do
	[ -n "${row#*|}" ] || {
		rows_ok=0
		echo "bad IGNORE row: $row"
	}
done
if [ "$rows_ok" -eq 1 ]; then pass "every read-only and ignore row has a reason"
else fail "a SAFE or IGNORE row lacks a reason"; fi

if OUT=$(check "$OKP_DIR" "$LC_DIR"); then
	pass "every document token is flagged by the guard, read-only or not a command"
else
	fail "document tokens the guard neither flags nor lists" "$OUT"
fi

# Scratch copies of the documents, each with one scratch page to append to.
copy_docs() {
	mkdir -p "$1/okp" "$1/lc"
	cp "$OKP_DIR"/*.md "$1/okp/"
	cp "$LC_DIR"/*.md "$1/lc/"
	: >"$1/okp/scratch.md"
	: >"$1/lc/scratch.md"
}

# A made-up life-cycle verb named in backticks fails and is named.
S1=$SCRATCH/f1
copy_docs "$S1"
printf '%s\n' "The station runs \`hsm_lc_poke\` to move on." >>"$S1/okp/scratch.md"
if OUT=$(check "$S1/okp" "$S1/lc"); then
	fail "a made-up life-cycle verb in a document was not caught"
elif [[ $OUT == *"scratch.md:"*": hsm_lc_poke"* ]]; then
	pass "a made-up life-cycle verb fails and names document, line and token"
else
	fail "a made-up verb failed without naming document, line and token" "$OUT"
fi

# A new read-only spelling that is not in the table fails too.
S2=$SCRATCH/f2
copy_docs "$S2"
printf '%s\n' "Read it with \`nxpele read-quux-fuse\`." >>"$S2/lc/scratch.md"
if OUT=$(check "$S2/okp" "$S2/lc"); then
	fail "a new read-only spelling outside the table was not caught"
elif [[ $OUT == *"scratch.md:"*": nxpele read-quux-fuse"* ]]; then
	pass "a new read-only spelling outside the table fails and is named"
else
	fail "a new spelling failed without naming document, line and token" "$OUT"
fi

# An environment binding is classified by the command it binds: an unlisted one fails.
S2B=$SCRATCH/f2b
copy_docs "$S2B"
printf '%s\n' "Bind it: \`QUUX_CMD=\"<path>/ele_client frob-quux\"\`." >>"$S2B/lc/scratch.md"
if OUT=$(check "$S2B/okp" "$S2B/lc"); then
	fail "an unlisted command in an environment binding was not caught"
elif [[ $OUT == *"scratch.md:"*": ele_client frob-quux"* ]]; then
	pass "an unlisted command in an environment binding fails and is named"
else
	fail "the binding failed without naming the bound command" "$OUT"
fi

# A binding whose name names an irreversible operation is checked even when the
# command it binds has a neutral name: an unlisted one fails.
S2C=$SCRATCH/f2c
copy_docs "$S2C"
printf '%s\n' "Close it: \`LC_CLOSE_CMD=\"<path>/foo run\"\`." >>"$S2C/lc/scratch.md"
if OUT=$(check "$S2C/okp" "$S2C/lc"); then
	fail "a binding named for a life-cycle close with a neutral command was not caught"
elif [[ $OUT == *"scratch.md:"*": foo run"* ]]; then
	pass "a binding named for a life-cycle close fails and names the bound command"
else
	fail "the named binding failed without naming the bound command" "$OUT"
fi

# A binding whose command directory names an irreversible operation is checked even
# when its name and its command word are neutral: an unlisted one fails.
S2D=$SCRATCH/f2d
copy_docs "$S2D"
printf '%s\n' "Run it: \`RUN_CMD=\"/opt/fuse-tools/foo run\"\`." >>"$S2D/lc/scratch.md"
if OUT=$(check "$S2D/okp" "$S2D/lc"); then
	fail "a binding whose command directory names a fuse tool was not caught"
elif [[ $OUT == *"scratch.md:"*": foo run"* ]]; then
	pass "a binding whose command directory names a fuse tool fails and names the bound command"
else
	fail "the directory-named binding failed without naming the bound command" "$OUT"
fi

# A fenced line is a token as well.
S3=$SCRATCH/f3
copy_docs "$S3"
printf '%s\n' '```' 'nxpele -p x quux-fuse-all' '```' >>"$S3/okp/scratch.md"
if OUT=$(check "$S3/okp" "$S3/lc"); then
	fail "a fenced command outside the table was not caught"
else
	pass "a fenced command outside the table fails"
fi

# Every document is scanned, a *-survey.md page included: a made-up verb appended to
# one fails and names that page and line.
S5=$SCRATCH/f5
copy_docs "$S5"
SURVEY=
for f in "$S5"/okp/*-survey.md; do
	[ -f "$f" ] && SURVEY=$f && break
done
if [ -z "$SURVEY" ]; then
	SURVEY=$S5/okp/scratch-survey.md
	: >"$SURVEY"
fi
printf '%s\n' "The station runs \`hsm_lc_zap\` to move on." >>"$SURVEY"
SURVEY_LINE=0
while IFS= read -r l || [ -n "$l" ]; do SURVEY_LINE=$((SURVEY_LINE + 1)); done <"$SURVEY"
if OUT=$(check "$S5/okp" "$S5/lc"); then
	fail "a made-up verb in a survey page was not caught"
elif [[ $OUT == *"${SURVEY##*/}:$SURVEY_LINE: hsm_lc_zap"* ]]; then
	pass "a made-up verb in a survey page fails and names the page and line"
else
	fail "a made-up verb in a survey page failed without naming page and line" "$OUT"
fi

# The guard without its hsm_lc_update patterns misses a document line that names it.
S4=$SCRATCH/f4
copy_docs "$S4"
printf '%s\n' "The enclave call \`hsm_lc_update\` moves the life cycle." >>"$S4/okp/scratch.md"
if OUT=$(check "$S4/okp" "$S4/lc"); then
	pass "the guard flags a document line naming hsm_lc_update"
else
	fail "the guard does not flag a document line naming hsm_lc_update" "$OUT"
fi
MUT=
while IFS= read -r l; do
	case "$l" in
	*"hsm[-_ ]?lc"* | *"lc[-_ ]?update"*) continue ;;
	esac
	MUT+="$l"$'\n'
done <<<"$GUARD_TEXT"
if OUT=$(
	load_guard "$MUT"
	check "$S4/okp" "$S4/lc"
); then
	fail "dropping the hsm_lc_update patterns did not fail the check"
elif [[ $OUT == *"scratch.md:"*"hsm_lc_update"* ]]; then
	pass "a guard without the hsm_lc_update patterns fails on the document line naming it"
else
	fail "the mutated guard failed without naming hsm_lc_update" "$OUT"
fi

# expect_fail <name> <needle> <okp dir> <lc dir>: the check fails and its output names needle.
expect_fail() {
	local name=$1 needle=$2 out
	if out=$(check "$3" "$4"); then
		fail "$name: the check passed"
	elif [[ $out == *"$needle"* ]]; then
		pass "$name"
	else
		fail "$name: failed without naming $needle" "$out"
	fi
}

# A life-cycle survey page (decommission-survey.md) is scanned like any other page: a new
# destructive spelling documented there fails and names that page and line.
S6=$SCRATCH/f6
copy_docs "$S6"
printf '%s\n' 'Decommission notes.' '' "The station runs \`ahab_lc_rewind\` last." >"$S6/lc/decommission-survey.md"
expect_fail "a new spelling in the decommission survey fails and names page and line" \
	"decommission-survey.md:3: ahab_lc_rewind" "$S6/okp" "$S6/lc"

# The guard without its ahab_return_lifecycle patterns misses a decommission-survey.md line
# naming it, so the coverage check fails there.
S7=$SCRATCH/f7
copy_docs "$S7"
printf '%s\n' "Return the part with \`ahab_return_lifecycle\`." >"$S7/lc/decommission-survey.md"
if OUT=$(check "$S7/okp" "$S7/lc"); then
	pass "the guard flags a decommission-survey.md line naming ahab_return_lifecycle"
else
	fail "the guard does not flag ahab_return_lifecycle in the decommission survey" "$OUT"
fi
MUT=
while IFS= read -r l; do
	case "$l" in
	*"'ahab_return_lifecycle'"* | *"'return[-_ ]?life[-_ ]?cycle'"*) continue ;;
	esac
	MUT+="$l"$'\n'
done <<<"$GUARD_TEXT"
if OUT=$(
	load_guard "$MUT"
	check "$S7/okp" "$S7/lc"
); then
	fail "dropping the ahab_return_lifecycle pattern did not fail the check"
elif [[ $OUT == *"decommission-survey.md:1: ahab_return_lifecycle"* ]]; then
	pass "a guard without the ahab_return_lifecycle pattern fails on the decommission survey"
else
	fail "the mutated guard failed without naming the decommission survey line" "$OUT"
fi

# A page in a subdirectory is scanned.
S8=$SCRATCH/f8
copy_docs "$S8"
mkdir -p "$S8/lc/retired"
printf '%s\n' "Run \`hsm_lc_nudge\`." >"$S8/lc/retired/decommission-survey.md"
expect_fail "a page in a subdirectory is scanned" \
	"retired/decommission-survey.md:1: hsm_lc_nudge" "$S8/okp" "$S8/lc"

# A missing or empty documents directory fails instead of passing with nothing scanned.
expect_fail "a missing documents directory fails" "no documents directory" \
	"$SCRATCH/absent" "$S8/lc"
mkdir -p "$SCRATCH/empty"
expect_fail "a documents directory with no page fails" "no *.md document" \
	"$S8/okp" "$SCRATCH/empty"

# A *.md entry that is not a readable regular file fails and is named.
S9=$SCRATCH/f9
copy_docs "$S9"
ln -s "$SCRATCH/nowhere.md" "$S9/lc/dangling-survey.md"
expect_fail "a dangling *.md link fails" "dangling-survey.md: not a readable regular file" \
	"$S9/okp" "$S9/lc"
S10=$SCRATCH/f10
copy_docs "$S10"
mkdir -p "$S10/okp/odd.md"
expect_fail "a directory named *.md fails" "odd.md: not a readable regular file" \
	"$S10/okp" "$S10/lc"

# Code that is not in a ``` fence or backticks is scanned: a ~~~ fence, an indented code
# block, an HTML code span.
S11=$SCRATCH/f11
copy_docs "$S11"
printf '%s\n' 'Text.' '~~~' 'nxpele -p x quux-lc-all' '~~~' >>"$S11/okp/scratch.md"
expect_fail "a ~~~ fenced command outside the table fails" "scratch.md:3: nxpele -p x quux-lc-all" \
	"$S11/okp" "$S11/lc"
S12=$SCRATCH/f12
copy_docs "$S12"
printf '%s\n' 'Text.' '' '    nxpele -p x quux-lc-all' >>"$S12/okp/scratch.md"
expect_fail "an indented code-block command outside the table fails" \
	"scratch.md:3: nxpele -p x quux-lc-all" "$S12/okp" "$S12/lc"
S13=$SCRATCH/f13
copy_docs "$S13"
printf '%s\n' 'Run <code>hsm_lc_nudge</code> now.' >>"$S13/lc/scratch.md"
expect_fail "an HTML code span outside the table fails" "scratch.md:1: hsm_lc_nudge" \
	"$S13/okp" "$S13/lc"
# A # line in a ~~~ fence is a comment; text after the fence closes is prose again.
S14=$SCRATCH/f14
copy_docs "$S14"
printf '%s\n' '~~~' '# hsm_lc_nudge' '~~~' 'hsm_lc_nudge in prose.' >>"$S14/okp/scratch.md"
if OUT=$(check "$S14/okp" "$S14/lc"); then
	pass "a ~~~ fence comment and prose after the fence are not commands"
else
	fail "a ~~~ fence comment or prose after it was read as a command" "$OUT"
fi

# A one-word IGNORE glob (a path, a file name) does not hide a command line with arguments.
S15=$SCRATCH/f15
copy_docs "$S15"
printf '%s\n' "Run \`nxpele -p /dev/ele quux-lc-all\` and \`blhost quux-fuse cfg.json\`." \
	>>"$S15/lc/scratch.md"
expect_fail "a command with a path argument is not ignored as a path" \
	"scratch.md:1: nxpele -p /dev/ele quux-lc-all" "$S15/okp" "$S15/lc"
expect_fail "a command with a file argument is not ignored as a file name" \
	"scratch.md:1: blhost quux-fuse cfg.json" "$S15/okp" "$S15/lc"

# safe_name_tests <label> <data-file> <name>...: names that run nothing are SAFE rows,
# never IGNORE rows, and the guard's own scan_file shows each runs nothing: (a) the bare
# name is not flagged; (b) <data-file>, which uses the names as data, is not flagged,
# while a real close or fuse write appended to it still is, and is flagged alone; (c) a
# name with arguments is a command line its SAFE row does not cover, and without the
# SAFE rows the documents fail naming each name. One table of names per caller.
safe_name_tests() {
	local label=$1 data=$2 name cmd out re last n row
	shift 2
	local -a names=("$@") keep
	re=$(
		IFS='|'
		echo "${PATTERNS[*]}"
	)
	for name in "${names[@]}"; do
		if in_table "$name" SAFE && ! in_table "$name" IGNORE; then
			pass "$label: $name is a SAFE row with its reason, not an IGNORE row"
		else
			fail "$label: $name is not a SAFE row, or is still an IGNORE row"
		fi
		printf '%s\n' "$name" >"$SCRATCH/safe-name.sh"
		if out=$(scan_file "$SCRATCH/safe-name.sh" safe-name.sh "$re"); then
			pass "$label: the guard's scan does not flag the name $name"
		else
			fail "$label: the guard's scan flags the name $name" "$out"
		fi
	done
	if out=$(scan_file "$data" safe-names.sh "$re"); then
		pass "$label: the guard's scan passes a file that uses the names as data"
	else
		fail "$label: the guard's scan flags a file that uses the names as data" "$out"
	fi
	# A real close or fuse write next to the names is still flagged, and alone.
	mapfile -t keep <"$data"
	n=$((${#keep[@]} + 1))
	last=${names[${#names[@]} - 1]}
	for cmd in 'ahab_close' 'fuse prog 0 1 0x1' 'nxpele -p x write-fuse' "$last && ahab_close"; do
		cp "$data" "$SCRATCH/safe-names.sh"
		printf '%s\n' "$cmd" >>"$SCRATCH/safe-names.sh"
		if out=$(scan_file "$SCRATCH/safe-names.sh" safe-names.sh "$re"); then
			fail "$label: a real close or fuse write next to the names was not flagged: $cmd"
		elif [[ $out == "safe-names.sh:$n:$cmd" ]]; then
			pass "$label: a real close or fuse write next to the names is flagged alone: $cmd"
		else
			fail "$label: the scan next to the names did not flag $cmd alone" "$out"
		fi
	done
	# A SAFE row names the bare token only: the name with arguments is uncovered.
	rm -rf "$SCRATCH/safe-docs"
	copy_docs "$SCRATCH/safe-docs"
	# The backquotes are Markdown code spans, written as they stand.
	# shellcheck disable=SC2016
	{
		printf 'The names'
		printf ' `%s`' "${names[@]}"
		printf '.\n'
		printf 'Run `%s --quux-fuse` now.\n' "$last"
	} >>"$SCRATCH/safe-docs/okp/scratch.md"
	expect_fail "$label: a name with arguments is not covered by its SAFE row" \
		"scratch.md:2: $last --quux-fuse" "$SCRATCH/safe-docs/okp" "$SCRATCH/safe-docs/lc"
	if out=$(check "$SCRATCH/safe-docs/okp" "$SCRATCH/safe-docs/lc"); then :; fi
	if [[ $out == *"scratch.md:1:"* ]]; then
		fail "$label: the bare names on a document line were not covered" "$out"
	else
		pass "$label: the bare names on a document line are covered by their SAFE rows"
	fi
	# Without their SAFE rows the names in the documents are uncovered: the rows, and no
	# IGNORE row, are what covers them.
	if out=$(
		keep=()
		for row in "${SAFE[@]}"; do
			for name in "${names[@]}"; do
				if [[ ${row%%|*} == "$name" ]]; then continue 2; fi
			done
			keep+=("$row")
		done
		SAFE=("${keep[@]}")
		check "$OKP_DIR" "$LC_DIR"
	); then
		fail "$label: the documents pass without the names' SAFE rows"
	else
		for name in "${names[@]}"; do
			if [[ $out == *": $name"* ]]; then
				pass "$label: without its SAFE row $name in the documents fails and is named"
			else
				fail "$label: without the SAFE rows the check did not name $name" "$out"
			fi
		done
	fi
}

# The capture file names and the host-side check name of a board D3 capture
# (docs/device-lifecycle/board-validation.md): each is data, and runs nothing.
CAPTURE_DATA=$SCRATCH/capture-names.sh
# The data is shell text, written as it stands: nothing in it expands here.
# shellcheck disable=SC2016
printf '%s\n' \
	'before=$DL_CAPTURE/fuses-before.txt' \
	'after=$DL_CAPTURE/fuses-after.txt' \
	'cmp -s -- "$before" "$after" && echo "PASS fuses-unchanged"' \
	'check_line FAIL fuses-unchanged "line 3 differs"' \
	'files=(fuses-before.txt fuses-after.txt)' >"$CAPTURE_DATA"
safe_name_tests "capture names" "$CAPTURE_DATA" fuses-before.txt fuses-after.txt fuses-unchanged

# The pre-close gate's names (pre_close_gate, lifecycle_oem_open, fuse_decisions) are
# SAFE rows, not IGNORE rows: each runs nothing, and the guard's own scan shows it. A
# trace record and code that use them as record and item names are not flagged, while a
# real life-cycle close or fuse write next to them still is.
GATE_SRC=$SCRATCH/gate-names.sh
printf '%s\n' \
	'{"step":"pre_close_gate","status":"ok","boot":"boot-1","items":{"lifecycle_oem_open":"pass","fuse_decisions":"pass"}}' \
	'step=pre_close_gate' \
	'items[lifecycle_oem_open]=pass' \
	'items[fuse_decisions]=pass' \
	'record_item lifecycle_oem_open fuse_decisions' >"$GATE_SRC"
safe_name_tests "gate names" "$GATE_SRC" pre_close_gate lifecycle_oem_open fuse_decisions
# The record name chained to a real close is flagged too, and alone.
GATE_RE=$(
	IFS='|'
	echo "${PATTERNS[*]}"
)
cp "$GATE_SRC" "$SCRATCH/gate-chain.sh"
printf '%s\n' 'pre_close_gate && ahab_close' >>"$SCRATCH/gate-chain.sh"
if OUT=$(scan_file "$SCRATCH/gate-chain.sh" gate-chain.sh "$GATE_RE"); then
	fail "gate names: a close chained to pre_close_gate was not flagged"
elif [[ $OUT == "gate-chain.sh:6:pre_close_gate && ahab_close" ]]; then
	pass "gate names: a close chained to pre_close_gate is flagged alone"
else
	fail "gate names: the scan did not flag the close chained to pre_close_gate alone" "$OUT"
fi

# A guard whose scan is not established fails: no patterns, or a scan that flags anything.
if OUT=$(
	load_guard "$GUARD_TEXT"
	PATTERNS=()
	check "$OKP_DIR" "$LC_DIR"
); then
	fail "a guard with no patterns passed the check"
elif [[ $OUT == *"guard: "* ]]; then
	pass "a guard with no patterns fails the check"
else
	fail "a guard with no patterns failed without saying so" "$OUT"
fi
if OUT=$(
	load_guard "$GUARD_TEXT"
	PATTERNS=('.*')
	check "$OKP_DIR" "$LC_DIR"
); then
	fail "a guard that flags every token passed the check"
elif [[ $OUT == *"guard: the scan does not tell"* ]]; then
	pass "a guard that flags every token fails the check"
else
	fail "a guard that flags every token failed without saying so" "$OUT"
fi
if OUT=$(
	unset -f scan_file
	check "$OKP_DIR" "$LC_DIR"
); then
	fail "a guard with no scan_file passed the check"
elif [[ $OUT == *"guard: "* ]]; then
	pass "a guard with no scan_file fails the check"
else
	fail "a guard with no scan_file failed without saying so" "$OUT"
fi

finish

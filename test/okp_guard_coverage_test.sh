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
	'hsm_dev_attest|device attestation report, no fuse or life-cycle effect'
	'hsm_pub_key_attest|public key attestation, no fuse or life-cycle effect'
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
)

# Documents removed from docs/oem-key-provisioning (#365). Only these exact names are
# skipped; every document still in either directory is scanned, whatever its name.
REMOVED=(
	fuse-map-survey.md
	key-ceremony-survey.md
	provisioning-failure-survey.md
	provisioning-host-survey.md
	provisioning-records-survey.md
	public-flow-survey.md
)

KW='fuse|lifecycle|life-cycle|life_cycle|lc_|close|lock|commit|forward|signed-message|flash|erase|efuse'
PRE='^(nxpele|nxpfuses|blhost|sdphost|sdpshost|uuu|fastboot|el2go|ahab_|ele_|hsm_)'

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
	local f=$1 n=0 fence=0 line rest t
	while IFS= read -r line || [ -n "$line" ]; do
		n=$((n + 1))
		if [[ $line =~ ^[[:space:]]*\`\`\` ]]; then
			fence=$((1 - fence))
			continue
		fi
		local toks=()
		if ((fence)); then
			toks+=("$line")
		else
			rest=$line
			while [[ $rest =~ \`([^\`]+)\` ]]; do
				toks+=("${BASH_REMATCH[1]}")
				rest=${rest#*"${BASH_REMATCH[0]}"}
			done
		fi
		for t in "${toks[@]}"; do
			t=${t#"${t%%[![:space:]]*}"}
			t=${t%"${t##*[![:space:]]}"}
			[ -n "$t" ] || continue
			# A comment line in a fenced block is not a command.
			[[ $t == \#* ]] && continue
			if [[ ${t,,} =~ $KW || ${t,,} =~ $PRE ]]; then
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
		echo "${PATTERNS[*]}"
	)
	tmp=$SCRATCH/token.sh
	printf '%s\n' "$t" >"$tmp"
	if scan_file "$tmp" token.sh "$re" >/dev/null; then :; else return 0; fi
	printf '%s\n' "nxpele -p x $t" >"$tmp"
	if scan_file "$tmp" token.sh "$re" >/dev/null; then return 1; else return 0; fi
}

# check <okp dir> <lifecycle dir>: report each uncovered token, rc 1 if any.
check() {
	local okp=$1 lc=$2 f n t rc=0
	for f in "$okp"/*.md "$lc"/*.md; do
		[ -f "$f" ] || continue
		# A leftover copy of a removed document is not a document; every other file is scanned.
		if in_table "${f##*/}" REMOVED; then continue; fi
		while IFS=$'\t' read -r n t; do
			if flagged "$t"; then continue; fi
			if in_table "$t" SAFE; then continue; fi
			if in_table "$t" IGNORE; then continue; fi
			echo "${f##*/}:$n: $t"
			rc=1
		done < <(tokens "$f")
	done
	return $rc
}

SCRATCH=$(mktemp -d)
trap 'rm -rf "$SCRATCH"' EXIT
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

# A fenced line is a token as well.
S3=$SCRATCH/f3
copy_docs "$S3"
printf '%s\n' '```' 'nxpele -p x quux-fuse-all' '```' >>"$S3/okp/scratch.md"
if OUT=$(check "$S3/okp" "$S3/lc"); then
	fail "a fenced command outside the table was not caught"
else
	pass "a fenced command outside the table fails"
fi

# A retained document whose name ends in -survey.md is scanned: a new destructive
# spelling added to decommission-survey.md fails and is named.
S5=$SCRATCH/f5
copy_docs "$S5"
printf '%s\n' "Close it with \`hsm_lc_quux_close\`." >>"$S5/lc/decommission-survey.md"
if OUT=$(check "$S5/okp" "$S5/lc"); then
	fail "a new destructive spelling in decommission-survey.md was not caught"
elif [[ $OUT == *"decommission-survey.md:"*": hsm_lc_quux_close"* ]]; then
	pass "a new destructive spelling in decommission-survey.md fails and is named"
else
	fail "a new spelling in decommission-survey.md failed without naming it" "$OUT"
fi

# Only the removed names are skipped: a leftover copy of one is not scanned.
S6=$SCRATCH/f6
copy_docs "$S6"
printf '%s\n' "Close it with \`hsm_lc_quux_close\`." >>"$S6/okp/${REMOVED[0]}"
if OUT=$(check "$S6/okp" "$S6/lc"); then
	pass "a leftover copy of a removed document is not scanned"
else
	fail "a leftover copy of a removed document was scanned" "$OUT"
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

finish

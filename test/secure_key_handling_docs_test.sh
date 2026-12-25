#!/usr/bin/env bash
# The secure-key-handling row's text and its detail agree: docs/SPEC.md keeps
# every requirement the row states, and docs/secure-key-handling/
# architecture.md states the two-flag rule as a rule, not as a pending
# proposal, names the policy check, says that the Cortex-A55 Linux side calls
# the HSM API and what the SE051 holds, and, once the client traces data
# storage, says so in "The policy check".
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SPEC="$ROOT/docs/SPEC.md"
ARCH="$ROOT/docs/secure-key-handling/architecture.md"

row=""
while IFS= read -r line; do
	[[ "$line" == "| secure-key-handling |"* ]] && row=$line
done <"$SPEC"
expect "SPEC.md has the secure-key-handling row" test -n "$row"

for want in \
	"never leave it in the clear" "(RM00284 §2.4, §3.2)" \
	"RM00284 §3.4, §3.8, §3.12" "Generic Crypto APIs are not available on the i.MX 95 (RM00284 §3.45)" \
	"The Cortex-A55 Linux side calls the HSM API" "the Cortex-M7 does not." \
	"The board also carries an NXP SE051 secure element" "UM12527 §1.1" "Whether it holds any key, and its role beside the enclave, is an open question" \
	"(secure-key-handling/architecture.md)"; do
	expect "SPEC row states: $want" test "${row/"$want"/}" != "$row"
done

# states NAME TEXT REVERSED REGEX: TEXT matches REGEX, and its negative case: a
# copy of TEXT with REVERSED, the opposite, in place of every match does not.
states() {
	local name=$1 copy=$2 reversed=$3 re=$4 i
	if [[ $reversed =~ $re ]]; then
		fail "$name" "the pattern accepts its opposite: $reversed"
		return
	fi
	expect "$name" test -n "$([[ $copy =~ $re ]] && echo yes)"
	for ((i = 0; i < 20; i++)); do
		[[ $copy =~ $re ]] || break
		copy=${copy/"${BASH_REMATCH[0]}"/"$reversed"}
	done
	expect "negative: $name, reversed, is refused" test -z "$([[ $copy =~ $re ]] && echo yes)"
}
arch=$(tr -s '[:space:]' ' ' <"$ARCH") # the file wraps its lines; a phrase may span two
for want in "scripts/skh-policy-check.py" "make integration-test-secure-key-handling" "(RM00284 Rev. 4.5 §3.45)"; do
	expect "architecture.md names: $want" test "${arch/"$want"/}" != "$arch"
done
for page in "SPEC row|$row" "architecture.md|$arch"; do
	name=${page%%|*}
	text=${page#*|}
	states "$name asks for both flags acknowledged" "$text" \
		"acknowledges the strict-operation flag or the monotonic-counter flag" \
		"acknowledges both[^.]*strict-operation[^.]*monotonic-counter"
	states "$name says one flag alone is not rollback protection" "$text" \
		"only one of them is rollback-protected" \
		"only one [^.]*not rollback-protected"
done
states "architecture.md has the Linux side call the HSM API" "$arch" \
	"the Cortex-M7 calls the HSM API" "(A55|Linux)[^.]*calls the HSM API"
states "architecture.md says what the SE051 holds" "$arch" \
	"The SE051 is on the board." "SE051[^.]*(holds?|stores?|unused)[^.]*key|SE051[^.]*unused"
expect "architecture.md does not hold the two-flag rule as a pending proposal" \
	test "${arch/"Proposed SPEC change"/}" == "$arch"

# policy_section <architecture.md>: the text of its "The policy check" section,
# up to the next "## " heading, its lines joined with spaces.
policy_section() {
	local in=0 line out=""
	while IFS= read -r line; do
		if [[ "$line" == "## "* ]]; then
			in=0
			[[ "$line" == "## The policy check" ]] && in=1
			continue
		fi
		((in)) && out+="$line "
	done <"$1"
	printf '%s' "$out"
}
# data_storage_traced <architecture.md> <ele_trace.c>: the policy check section
# exists and names `data_storage`, and once the client's trace writer names
# data_storage the section no longer says data storage is not traced.
data_storage_traced() {
	local sec
	sec=$(policy_section "$1")
	[[ "$sec" == *"\`data_storage\`"* ]] || return 1
	if [[ "$(<"$2")" == *data_storage* ]]; then
		[[ "$sec" != *"Data storage is not traced"* ]] || return 1
	fi
	return 0
}
refused() { ! "$@"; }

TRACE_C="$ROOT/secure-key-handling/client/ele_trace.c"
trace=$(<"$TRACE_C")
expect "ele_trace.c names data_storage" test "${trace/data_storage/}" != "$trace"
expect "architecture.md's policy check names data_storage and does not say it is not traced" \
	data_storage_traced "$ARCH" "$TRACE_C"
old_arch="$TMP_ROOT/architecture-old.md"
old_line="status. Data storage is not traced yet: the client has no data-storage command."
while IFS= read -r line; do
	printf '%s\n' "$line"
	[[ "$line" == "## The policy check" ]] && printf '\n%s\n' "$old_line"
done <"$ARCH" >"$old_arch"
expect "a copy of architecture.md with the old data-storage sentence fails" \
	refused data_storage_traced "$old_arch" "$TRACE_C"
no_trace="$TMP_ROOT/ele_trace.c"
printf '%s\n' 'static const char *const names[] = { "sign" };' >"$no_trace"
no_ds_arch="$TMP_ROOT/architecture-no-ds.md"
while IFS= read -r line; do
	printf '%s\n' "${line//\`data_storage\`/data storage}"
done <"$ARCH" >"$no_ds_arch"
expect "a copy of architecture.md whose policy check does not name data_storage fails" \
	refused data_storage_traced "$no_ds_arch" "$no_trace"
expect "the old sentence passes only while the client traces no data storage" \
	data_storage_traced "$old_arch" "$no_trace"

# Every cite of RM00284 in the detail docs and the client sources names its
# revision: "RM00284 Rev. 4.5". A bare "RM00284 §", "RM00284," or "RM00284. "
# is a cite without it.
bare_cites() {
	local f n=0 line
	for f in "$ROOT"/docs/secure-key-handling/*.md "$ROOT"/secure-key-handling/client/*.[ch] \
		"$ROOT"/secure-key-handling/client/testdata/*.[ch]; do
		while IFS= read -r line; do
			if [[ "$line" =~ RM00284(\ §|,|\.(\ |$)) ]]; then
				echo "$f: $line"
				n=$((n + 1))
			fi
		done <"$f"
	done
	return $((n > 0))
}
expect "every RM00284 cite in secure-key-handling names Rev. 4.5" bare_cites

finish

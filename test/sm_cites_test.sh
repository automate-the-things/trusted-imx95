#!/usr/bin/env bash
# test/sm_cites_test.sh: the repo-script line cites of the PERF_M7 review
# (docs/system-manager-config/build.md) still point at the lines they name.
# Offline, no vendor source. One row per cite: the script, the first and last
# cited line (1-based), and the token the FIRST cited line must contain, so a
# line inserted above the cited code moves the token out of its line and fails.
# Change a row only together with the cite in the docs.
# shellcheck source=test/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# script|first|last|token on the first line
CITES=(
	"scripts/sm-perf-check.sh|21|21|want_perm=SM_SCMI_PERM_ALL"
	"scripts/sm-perf-check.sh|31|31|\"--want\""
	"scripts/sm-perf-check.sh|72|79|no M7 agent record"
	"scripts/sm-build.sh|149|160|The source"
	"scripts/sm-build.sh|156|159|git init"
	"scripts/sm-build.sh|181|182|clone"
	"scripts/sm-build.sh|216|217|scripts/sm-perf-check.sh"
	"scripts/sm-build.sh|240|240|h1=\$(build 1)"
	"scripts/sm-build.sh|242|242|h2=\$(build 2)"
	"scripts/sm-build.sh|245|245|reproducible=no"
	"scripts/sm-build.sh|252|252|m7_perf_m7=ALL"
	"scripts/sm-build.sh|258|258|reproducible=\$reproducible"
	"scripts/sm-build.sh|261|261|die \"not reproducible"
	"scripts/sm-perf-placement-check.sh|46|46|variant()"
	"scripts/sm-perf-placement-check.sh|83|95|run_one()"
	"scripts/sm-toolchain-check.sh|12|12|make system-manager"
	"scripts/sm-toolchain-check.sh|25|25|scripts/sm-perf-placement-check.sh"
)

# cite_ok <root> <script> <first> <last> <token>: the range exists and its
# first line contains the token. Prints the reason on failure.
cite_ok() {
	local root=$1 file=$2 first=$3 last=$4 token=$5
	local -a lines
	[ -f "$root/$file" ] || { echo "no such file $file"; return 1; }
	mapfile -t lines <"$root/$file"
	[ "$last" -le "${#lines[@]}" ] || { echo "$file has ${#lines[@]} lines, cite ends at $last"; return 1; }
	[[ ${lines[first - 1]} == *"$token"* ]] || { echo "$file:$first does not contain '$token'"; return 1; }
}

for row in "${CITES[@]}"; do
	IFS='|' read -r file first last token <<<"$row"
	name="cite $file:$first-$last"
	if why=$(cite_ok "$ROOT" "$file" "$first" "$last" "$token"); then
		pass "$name"
	else
		fail "$name" "$why"
	fi
done

# The test must be able to fail: a copy of sm-build.sh with one line inserted
# above the cited perf-check call no longer satisfies its row.
scratch="$TMP_ROOT/drift"
mkdir -p "$scratch/scripts"
mapfile -t src <"$ROOT/scripts/sm-build.sh"
{
	printf '%s\n' "${src[@]:0:190}"
	echo "# inserted"
	printf '%s\n' "${src[@]:190}"
} >"$scratch/scripts/sm-build.sh"
if cite_ok "$scratch" scripts/sm-build.sh 216 217 scripts/sm-perf-check.sh >/dev/null; then
	fail "a line inserted above sm-build.sh:216 is detected" "the cite still held"
else
	pass "a line inserted above sm-build.sh:216 is detected"
fi

# The System Manager scripts cite docs/system-manager-config/build.md, which a
# reader can open, and never the survey notes, which left the public docs.
SM_SCRIPTS=(scripts/sm-perf-placement-check.sh scripts/sm-toolchain-check.sh scripts/sm-build.sh scripts/sm-perf-check.sh)
BUILD_MD=docs/system-manager-config/build.md

# readable <file>: the path is a regular file this user can read.
readable() { [[ -f $1 && -r $1 ]]; }

# no_survey <file>: the file does not contain the word "survey" in any case.
# Returns 2 when the file cannot be read (missing, not a regular file, no read
# permission, or the read itself failed), so an unread file never passes.
no_survey() {
	local text
	readable "$1" || return 2
	text=$(<"$1") || return 2
	[[ ${text,,} != *survey* ]]
}

for file in "${SM_SCRIPTS[@]}"; do
	rc=0
	no_survey "$ROOT/$file" || rc=$?
	case $rc in
	0) pass "$file cites no survey" ;;
	2) fail "$file cites no survey" "cannot read $file" ;;
	*) fail "$file cites no survey" "it still names the survey" ;;
	esac
done

# The placement check's failure names the section that describes the placement.
placement_die=""
while IFS= read -r line; do
	[[ $line == *die\ \"the\ placement\ result\ differs* ]] && placement_die=$line
done <"$ROOT/scripts/sm-perf-placement-check.sh"
if [[ $placement_die == *"build.md section 5"* ]]; then
	pass "the placement die line names build.md section 5"
else
	fail "the placement die line names build.md section 5" "die line: ${placement_die:-none}"
fi

# section_ok <build.md> <n>: build.md has a "## <n>." heading.
section_ok() {
	local line
	while IFS= read -r line; do
		[[ $line == "## $2. "* ]] && return 0
	done <"$1"
	return 1
}

# Every "build.md section <n>" a script names is a heading of build.md, so a
# renumbered section fails here.
re='build\.md section ([0-9]+)'
for file in "${SM_SCRIPTS[@]}"; do
	if ! readable "$ROOT/$file"; then
		fail "$file: build.md sections are headings" "$file: cannot read"
		continue
	fi
	while IFS= read -r line; do
		rest=$line
		while [[ $rest =~ $re ]]; do
			n=${BASH_REMATCH[1]}
			if section_ok "$ROOT/$BUILD_MD" "$n"; then
				pass "$file: build.md section $n is a heading"
			else
				fail "$file: build.md section $n is a heading" "$BUILD_MD has no '## $n.' heading"
			fi
			rest=${rest#*"${BASH_REMATCH[0]}"}
		done
	done <"$ROOT/$file"
done

# The section check must be able to fail: build.md has no section 99.
if section_ok "$ROOT/$BUILD_MD" 99; then
	fail "a missing build.md section is detected" "section 99 was found"
else
	pass "a missing build.md section is detected"
fi

# The survey check must not pass a script it cannot read: a missing path, a
# directory and (unless running as root, which reads a mode-000 file) a file
# without read permission are each a failure, not "cites no survey".
unreadable="$TMP_ROOT/unreadable"
mkdir -p "$unreadable/dir"
if no_survey "$unreadable/missing.sh" 2>/dev/null; then
	fail "an unreadable script is not a pass: missing file" "no_survey returned 0"
else
	pass "an unreadable script is not a pass: missing file"
fi
if no_survey "$unreadable/dir" 2>/dev/null; then
	fail "an unreadable script is not a pass: directory" "no_survey returned 0"
else
	pass "an unreadable script is not a pass: directory"
fi
if [ "$(id -u)" != 0 ]; then
	echo "# no survey here" >"$unreadable/mode000.sh"
	chmod 000 "$unreadable/mode000.sh"
	if no_survey "$unreadable/mode000.sh" 2>/dev/null; then
		fail "an unreadable script is not a pass: mode 000" "no_survey returned 0"
	else
		pass "an unreadable script is not a pass: mode 000"
	fi
	chmod 600 "$unreadable/mode000.sh"
else
	echo "skip an unreadable script is not a pass: mode 000 (uid 0 reads a mode-000 file)"
fi

finish

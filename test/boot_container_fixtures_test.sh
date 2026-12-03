#!/usr/bin/env bash
# The release acceptance's negative fixture matrix (docs/boot-container/architecture.md,
# "Negative fixtures"): the table defines N1 to N13 and P1, each with a defect and the
# host stage (2.1, 2.2 or 2.3) that must reject it, or "none" for a control. Every other
# docs page that cites a fixture names one the table defines and links the matrix, so a
# release gate that cites a fixture can always find it. Reads files only.
set -euo pipefail
# shellcheck source=test/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

DOCS=${FIXTURE_DOCS_DIR:-$ROOT/docs}
ARCH_REL=boot-container/architecture.md
ANCHOR=negative-fixtures
# The fixtures the release acceptance requires.
REQUIRED=(N1 N2 N3 N4 N5 N6 N7 N8 N9 N10 N11 N12 N13 P1)
# A page that held the matrix before it moved; naming it points at nothing.
REMOVED=dev-boot-workflow-survey

trim() {
	local s=$1
	s=${s#"${s%%[![:space:]]*}"}
	printf '%s' "${s%"${s##*[![:space:]]}"}"
}

# matrix <architecture.md>: print "<id>\t<defect>\t<stage>" for each row of the table in
# the "Negative fixtures" section, or "!<message>" for a section or row it cannot read.
matrix() {
	local f=$1 line in=0 heads=0 id defect stage rest
	while IFS= read -r line || [ -n "$line" ]; do
		line=${line%$'\r'}
		if [[ $line =~ ^#+[[:space:]]+Negative\ fixtures[[:space:]]*$ ]]; then
			heads=$((heads + 1))
			in=1
			continue
		fi
		((in)) || continue
		[[ $line == \#* ]] && break
		[[ $line == \|* ]] || continue
		[[ $line =~ ^\|[-:\|[:space:]]+$ ]] && continue
		IFS='|' read -r _ id defect stage rest <<<"$line"
		id=$(trim "$id")
		[ "$id" = Fixture ] && continue
		if [ -n "$(trim "${rest:-}")" ]; then
			echo "!row $id: more than three cells"
			continue
		fi
		printf '%s\t%s\t%s\n' "$id" "$(trim "$defect")" "$(trim "$stage")"
	done <"$f"
	if ((heads == 0)); then echo "!no \"Negative fixtures\" section"; fi
	if ((heads > 1)); then echo "!$heads \"Negative fixtures\" sections"; fi
}

# check <docs dir>: report each defect of the matrix and its citations, rc 1 if any.
check() {
	local docs=$1 arch=$1/$ARCH_REL rc=0 id defect stage r f rel n line para start cites
	local target dir want content fdir
	local -A have=()
	local -a pages
	if [ ! -f "$arch" ] || [ ! -r "$arch" ]; then
		echo "$ARCH_REL: not a readable file"
		return 1
	fi
	while IFS=$'\t' read -r id defect stage; do
		if [[ $id == !* ]]; then
			echo "$ARCH_REL: ${id#!}"
			rc=1
			continue
		fi
		if [[ ! $id =~ ^[NP][0-9]+$ ]]; then
			echo "$ARCH_REL: fixture \"$id\" is not N<n> or P<n>"
			rc=1
			continue
		fi
		if [ -n "${have[$id]:-}" ]; then
			echo "$ARCH_REL: fixture $id defined twice"
			rc=1
		fi
		have[$id]=1
		if [ -z "$defect" ]; then
			echo "$ARCH_REL: fixture $id has no defect"
			rc=1
		fi
		# A control (defect "none") is accepted by every stage; any other fixture names
		# the stage that rejects it first.
		if [[ $defect == none* ]]; then
			if [[ $stage != none* ]]; then
				echo "$ARCH_REL: control $id names a rejecting stage: $stage"
				rc=1
			fi
		elif [[ ! $stage =~ ^2\.[123]([,[:space:]]|$) ]]; then
			echo "$ARCH_REL: fixture $id has no rejecting stage 2.1, 2.2 or 2.3: ${stage:-empty}"
			rc=1
		fi
	done < <(matrix "$arch")
	for id in "${REQUIRED[@]}"; do
		if [ -z "${have[$id]:-}" ]; then
			echo "$ARCH_REL: fixture $id missing from the matrix"
			rc=1
		fi
	done

	shopt -s globstar nullglob
	pages=("$docs"/**/*.md)
	shopt -u globstar nullglob
	want=$(cd "$(dirname "$arch")" && pwd)/${arch##*/}
	for f in "${pages[@]}"; do
		rel=${f#"$docs"/}
		if [ ! -f "$f" ] || [ ! -r "$f" ]; then
			echo "$rel: not a readable regular file"
			rc=1
			continue
		fi
		# A page that names no fixture and not the removed survey has nothing to check.
		content=""
		IFS= read -r -d '' content <"$f" || :
		[[ $content == *[Ff]ixture* || $content == *"$REMOVED"* ]] || continue
		fdir=$(dirname "$f")
		n=0
		para=""
		start=0
		while :; do
			line=""
			IFS= read -r line || [ -n "$line" ] || line=$'\x04'
			n=$((n + 1))
			line=${line%$'\r'}
			if [[ $line == *"$REMOVED"* ]]; then
				echo "$rel:$n: names $REMOVED, which no longer exists"
				rc=1
			fi
			if [[ $line == *[![:space:]]* && $line != $'\x04' ]]; then
				[ -n "$para" ] || start=$n
				para+="$line "
				continue
			fi
			# End of a paragraph: its fixture citations, outside the matrix's own page.
			if [ -n "$para" ] && [ "$rel" != "$ARCH_REL" ]; then
				cites=$para
				while [[ $cites =~ [Ff]ixtures?[[:space:]]+([NP][0-9]+) ]]; do
					id=${BASH_REMATCH[1]}
					cites=${cites#*"${BASH_REMATCH[0]}"}
					if [ -z "${have[$id]:-}" ]; then
						echo "$rel:$start: cites fixture $id, which the matrix does not define"
						rc=1
					fi
					r=$para
					target=""
					while [[ $r =~ \]\(([^\)]*#$ANCHOR)\) ]]; do
						target=${BASH_REMATCH[1]%#*}
						r=${r#*"${BASH_REMATCH[0]}"}
						dir=$(cd "$fdir" && cd "$(dirname "${target:-.}")" 2>/dev/null && pwd) || dir=""
						if [ -n "$target" ] && [ "$dir/${target##*/}" = "$want" ]; then
							target=ok
							break
						fi
					done
					if [ "$target" != ok ]; then
						echo "$rel:$start: cites fixture $id without a link to $ARCH_REL#$ANCHOR"
						rc=1
					fi
				done
			fi
			para=""
			[ "$line" != $'\x04' ] || break
		done <"$f"
	done
	return $rc
}

SCRATCH=$TMP_ROOT

if OUT=$(check "$DOCS"); then
	pass "the matrix defines N1 to N13 and P1 with stages, and every citation links it"
else
	fail "the fixture matrix or a citation of it is wrong" "$OUT"
fi

# The callers this check reads cite N12 today; a copy that drops them would make the
# citation cases below vacuous.
CALLERS=0
for f in "$DOCS"/system-manager-config/fault-recovery-survey.md \
	"$DOCS"/system-manager-config/sm-build-survey.md; do
	while IFS= read -r l || [ -n "$l" ]; do
		if [[ $l == *"fixture N12"* ]]; then
			CALLERS=$((CALLERS + 1))
			break
		fi
	done <"$f"
done
if [ "$CALLERS" -eq 2 ]; then pass "the two system-manager surveys cite fixture N12"
else fail "the system-manager surveys no longer cite fixture N12 ($CALLERS of 2)"; fi

# edit <file> <glob> [replacement]: rewrite file, each line matching glob dropped or replaced.
edit() {
	local f=$1 glob=$2 l out=""
	while IFS= read -r l || [ -n "$l" ]; do
		# shellcheck disable=SC2053
		if [[ $l == $glob ]]; then
			[ $# -lt 3 ] || out+="$3"$'\n'
			continue
		fi
		out+="$l"$'\n'
	done <"$f"
	printf '%s' "$out" >"$f"
}

# expect_fail <name> <needle> <docs dir>: the check fails and its output names needle.
expect_fail() {
	local out
	# shellcheck disable=SC2053
	if out=$(check "$3"); then
		fail "$1: the check passed"
	elif [[ $out == *$2* ]]; then
		pass "$1"
	else
		fail "$1: failed without naming $2" "$out"
	fi
}

fresh() {
	rm -rf "$SCRATCH/docs"
	cp -R "$DOCS" "$SCRATCH/docs"
	D=$SCRATCH/docs
	A=$D/$ARCH_REL
}

# The reported case: the matrix gone (the table deleted) while the surveys still cite N12.
fresh
edit "$A" '| [NP][0-9]*'
expect_fail "a deleted matrix fails" "fixture N12 missing from the matrix" "$D"
expect_fail "a deleted matrix fails at the fault-recovery survey's N12 citation" \
	'system-manager-config/fault-recovery-survey.md:*: cites fixture N12, which the matrix does not define' "$D"
expect_fail "a deleted matrix fails at the SM build survey's N12 citation" \
	'system-manager-config/sm-build-survey.md:*: cites fixture N12, which the matrix does not define' "$D"

# The section heading gone (the anchor the callers link).
fresh
edit "$A" '#### Negative fixtures'
expect_fail "a matrix without its section fails" "no \"Negative fixtures\" section" "$D"

# Each required fixture is in the matrix: one row dropped fails and names it.
fresh
edit "$A" '| N12 |*'
expect_fail "a dropped N12 row fails and is named" "fixture N12 missing from the matrix" "$D"

# A fixture without a rejecting stage, or with a stage that is not 2.1, 2.2 or 2.3.
fresh
edit "$A" '| N12 |*' '| N12 | as P1, built with flash_a55 | |'
expect_fail "an empty rejecting stage fails" "fixture N12 has no rejecting stage" "$D"
fresh
edit "$A" '| N7 |*' '| N7 | revoked key | 2.4 |'
expect_fail "an unknown rejecting stage fails" "fixture N7 has no rejecting stage" "$D"
fresh
edit "$A" '| N12 |*' '| N12 | missing M7 entry |'
expect_fail "a row without a stage cell fails" "fixture N12 has no rejecting stage" "$D"

# A control names no rejecting stage; a fixture with a defect is not a control.
fresh
edit "$A" '| P1 |*' '| P1 | none: the release flash.bin (control) | 2.2 |'
expect_fail "a control with a rejecting stage fails" "control P1 names a rejecting stage" "$D"
fresh
edit "$A" '| N3 |*' '| N3 | payload changed after signing | none |'
expect_fail "a defect accepted by every stage fails" "fixture N3 has no rejecting stage" "$D"

# A fixture defined twice, a row with an extra cell, an id that is not N<n> or P<n>.
fresh
edit "$A" '| N13 |*' '| N13 | O1 and O2 swapped | 2.2 |'$'\n''| N13 | again | 2.2 |'
expect_fail "a fixture defined twice fails" "fixture N13 defined twice" "$D"
fresh
edit "$A" '| N1 |*' '| N1 | unsigned container | 2.1 | extra |'
expect_fail "a row with an extra cell fails" "row N1: more than three cells" "$D"
fresh
edit "$A" '| N1 |*' '| X1 | unsigned container | 2.1 |'
expect_fail "a row id that is not N<n> or P<n> fails" "fixture \"X1\" is not N<n> or P<n>" "$D"

# A citation of a fixture the matrix does not define fails.
fresh
edit "$D/system-manager-config/sm-build-survey.md" '*fixture N12).*' '   fixture N14).'
expect_fail "a citation of an undefined fixture fails" "cites fixture N14, which the matrix does not define" "$D"

# A citation without a link to the matrix, or with a link to another page's anchor.
fresh
edit "$D/system-manager-config/fault-recovery-survey.md" '*architecture.md#negative-fixtures*' '(see the release acceptance,'
expect_fail "a citation without a link to the matrix fails" \
	'fault-recovery-survey.md:*: cites fixture N12 without a link' "$D"
fresh
edit "$D/system-manager-config/sm-build-survey.md" '*architecture.md#negative-fixtures*' \
	'   ([boot-image.md](../boot-container/boot-image.md#negative-fixtures),'
expect_fail "a citation linking another page's anchor fails" \
	'sm-build-survey.md:*: cites fixture N12 without a link' "$D"

# A page that names the removed survey, which held the matrix before it moved, fails.
fresh
printf '%s\n' '' 'See dev-boot-workflow-survey.md for the fixtures.' >>"$D/system-manager-config/sm-build-survey.md"
expect_fail "a page naming the removed survey fails" "names dev-boot-workflow-survey" "$D"

# The matrix page missing, or a *.md entry that is not a readable regular file, fails.
fresh
rm -f "$A"
expect_fail "a missing matrix page fails" "$ARCH_REL: not a readable file" "$D"
fresh
mkdir -p "$D/system-manager-config/odd.md"
expect_fail "a directory named *.md fails" "system-manager-config/odd.md: not a readable regular file" "$D"

finish

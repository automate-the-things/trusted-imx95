#!/usr/bin/env bash
# Structure test of docs/platform-image/emmc-layout.md (provisional, #14):
# required headings, the "Status: proposed" line, a source cell in every region table row, no closing keyword.
# A scratch copy with a heading removed must fail. It also holds the ROADMAP
# pointer: the platform-image entry names issue #204 and not "no issue yet", and
# names the RAM boot route of board-boot.md. architecture.md and the open
# questions of emmc-layout.md follow the tree (plan 204 slice 14).
set -euo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
export LC_ALL=C

doc=$ROOT/docs/platform-image/emmc-layout.md

# check_doc FILE: prints one line per problem.
check_doc() {
	local f=$1 h l in_regions=0 cells last
	for h in "## Scope" "## Sources" "## Regions" "### boot0 (hardware boot partition 1)" \
		"### boot1 (hardware boot partition 2)" "### RPMB" "### User area" \
		"## What is still missing" "## Open questions" "## Board steps"; do
		grep -qxF "$h" "$f" || echo "missing heading $h"
	done
	grep -qi 'Status: proposed' "$f" || echo "missing status 'Status: proposed'"
	if grep -Eqi '\b(closes|fixes|resolves) +#[0-9]' "$f"; then echo "closing keyword present"; fi
	while IFS= read -r l || [ -n "$l" ]; do
		case $l in
		'## Regions') in_regions=1 ;;
		'## '*) in_regions=0 ;;
		esac
		[ "$in_regions" -eq 1 ] || continue
		case $l in '|'*) ;; *) continue ;; esac
		case $l in '|--'*) continue ;; esac
		[[ $l == '| What |'* ]] && continue
		# The last cell is the source: non-empty.
		last=${l%|}
		last=${last##*|}
		cells=${last//[[:space:]]/}
		[ -n "$cells" ] || echo "region row without a source cell: $l"
	done <"$f"
}

run check_doc "$doc"
expect "the eMMC layout doc has no structure problem" test -z "$OUT"

# Every region has at least one table row with a source.
for r in boot0 boot1 RPMB "User area"; do
	expect "region $r has a table" grep -q "^### .*$r" "$doc"
done

scratch=$TMP_ROOT/scratch.md
cp "$doc" "$scratch"
rm -f "$scratch.n"
while IFS= read -r l || [ -n "$l" ]; do
	[ "$l" = "## Open questions" ] || printf '%s\n' "$l" >>"$scratch.n"
done <"$scratch"
run check_doc "$scratch.n"
expect "a scratch copy without the Questions heading is reported" test "${OUT##*missing heading ## Open questions*}" != "$OUT"

printf '%s\n' '| a thing | 0 | someone | |' >"$TMP_ROOT/row.md"
{ echo "## Regions"; cat "$TMP_ROOT/row.md"; } >"$TMP_ROOT/row2.md"
run check_doc "$TMP_ROOT/row2.md"
expect "a region row with an empty source cell is reported" test "${OUT##*region row without a source cell*}" != "$OUT"

# check_roadmap FILE: prints one line per problem in the top-level platform-image entry.
# check_roadmap, check_arch and check_emmc_questions exit 0 when they find
# nothing, 1 when they print a finding, and 2 when they cannot read FILE.
check_roadmap() {
	local f=$1 l entry='' n=0
	[ -f "$f" ] && [ -r "$f" ] || {
		echo "cannot read $f"
		return 2
	}
	while IFS= read -r l || [ -n "$l" ]; do
		case $l in '- **platform-image**'*) entry=$l ;; esac
	done <"$f" || return 2
	[ -n "$entry" ] || {
		echo "no platform-image entry"
		return 1
	}
	case $entry in *'issue #204'*) ;; *)
		echo "platform-image entry does not name issue #204"
		n=$((n + 1))
		;;
	esac
	case $entry in *'no issue yet'*)
		echo "platform-image entry says no issue yet"
		n=$((n + 1))
		;;
	esac
	case $entry in *'board-boot.md'* | *'RAM boot'*) ;; *)
		echo "platform-image entry names neither board-boot.md nor the RAM boot route"
		n=$((n + 1))
		;;
	esac
	[ "$n" -eq 0 ] || return 1
}

run check_roadmap "$ROOT/ROADMAP.md"
check "check_roadmap exits 0 on ROADMAP.md" 0
expect "the ROADMAP platform-image entry names issue #204" test -z "$OUT"

roadmap_copy=$TMP_ROOT/ROADMAP.md
rm -f "$roadmap_copy"
while IFS= read -r l || [ -n "$l" ]; do
	case $l in
	'- **platform-image**'*) l=${l/issue #204/no issue yet} ;;
	esac
	printf '%s\n' "$l" >>"$roadmap_copy"
done <"$ROOT/ROADMAP.md"
run check_roadmap "$roadmap_copy"
check "a ROADMAP copy with the pointer put back to no issue yet is reported (exit 1)" 1 "platform-image entry says no issue yet"

# check_results FILE: prints one line per problem with the real-build results a
# feature document carries. A document that still says its checker has not
# read a real build fails, and so does one that does not link the record of
# the results, real-build-checks.md.
check_results() {
	local f=$1
	if grep -Eqi 'not (been )?run on (a real build|a built image|real artefacts)|not yet read the sbom of a real build|size of a built .imx-boot\.tagged' "$f"; then
		echo "says the checker has not read a real build"
	fi
	grep -qF 'real-build-checks.md' "$f" || echo "no link to real-build-checks.md"
}

# without_link FILE OUT: OUT is FILE without the lines that name real-build-checks.md.
without_link() {
	local l
	rm -f "$2"
	: >"$2"
	while IFS= read -r l || [ -n "$l" ]; do
		case $l in *real-build-checks.md*) ;; *) printf '%s\n' "$l" >>"$2" ;; esac
	done <"$1"
}

stale_rootfs='**Not run on a real build yet.** It is proven against fixture archives only.'
stale_sbom='The checker has not yet read the SBOM of a real build.'
stale_build='The rootfs contents: [rootfs-audit.md](rootfs-audit.md) (#318), an offline audit not run on a real build yet.'
# shellcheck disable=SC2016 # Markdown code spans, not command substitution.
stale_emmc='- The size of a built `imx-boot.tagged`, and a `check` run on a built `.wic` (User area).'
stale_verify='# It has not been run on real artefacts: the EULA (#14) blocks the build.'
for entry in "rootfs-audit.md|$stale_rootfs" "sbom-check.md|$stale_sbom" "build.md|$stale_build" \
	"emmc-layout.md|$stale_emmc" "../../scripts/platform-image-verify.sh|$stale_verify"; do
	f=$ROOT/docs/platform-image/${entry%%|*}
	run check_results "$f"
	expect "${entry%%|*} states the real-build results with a link" test -z "$OUT"
	scratch=$TMP_ROOT/results-${f##*/}
	cp "$f" "$scratch"
	printf '%s\n' "${entry#*|}" >>"$scratch"
	run check_results "$scratch"
	expect "a copy of ${entry%%|*} that says the checker has not read a real build is reported" \
		test "${OUT##*says the checker has not read a real build*}" != "$OUT"
	without_link "$f" "$scratch.nolink"
	run check_results "$scratch.nolink"
	expect "a copy of ${entry%%|*} without the real-build-checks.md link is reported" \
		test "${OUT##*no link to real-build-checks.md*}" != "$OUT"
done

# The eMMC layout states the measured size of imx-boot.tagged, as recorded: the
# number is read from the record's wic layout check, so a new record needs the same
# number here.
size=$(sed -n '/--uboot-size [0-9]/{s/.*--uboot-size \([0-9][0-9]*\).*/\1/p;q;}' "$ROOT/docs/platform-image/real-build-checks.md")
expect "real-build-checks.md records the imx-boot.tagged size" test -n "$size"
expect "emmc-layout.md states the recorded imx-boot.tagged size" grep -qwF -e "${size:-no size recorded}" "$doc"
sed "s/${size:-no size recorded}/1${size}/g" "$doc" >"$TMP_ROOT/emmc-size.md"
run grep -wF -e "${size:-no size recorded}" "$TMP_ROOT/emmc-size.md"
check "an emmc-layout.md copy with another size is reported" 1

# section FILE HEADING: the lines of FILE under the level-2 HEADING, up to the
# next level-2 heading. Exits 2 when it cannot read FILE.
section() {
	local f=$1 h=$2 l in=0
	[ -f "$f" ] && [ -r "$f" ] || return 2
	while IFS= read -r l || [ -n "$l" ]; do
		case $l in
		"$h")
			in=1
			continue
			;;
		'## '*) in=0 ;;
		esac
		[ "$in" -eq 0 ] || printf '%s\n' "$l"
	done <"$f" || return 2
}

# insert_after FILE HEADING LINE OUT: OUT is FILE with LINE added right after HEADING.
insert_after() {
	local l
	rm -f "$4"
	while IFS= read -r l || [ -n "$l" ]; do
		printf '%s\n' "$l" >>"$4"
		[ "$l" != "$2" ] || printf '%s\n' "$3" >>"$4"
	done <"$1"
}

# check_arch FILE: architecture.md follows the tree. While board-boot.md exists,
# its Missing does not say that how the image is written to each boot device is
# given by no document, and the file links board-boot.md.
check_arch() {
	local f=$1 missing n=0 rc=0
	[ -f "$f" ] && [ -r "$f" ] || {
		echo "cannot read $f"
		return 2
	}
	missing=$(section "$f" '## Missing' | tr -s '[:space:]' ' ') || return 2
	[ -n "$missing" ] || {
		echo "architecture.md has no Missing section"
		n=$((n + 1))
	}
	if [ -f "$ROOT/docs/platform-image/board-boot.md" ]; then
		case ${missing,,} in
		*'written to each boot device'*)
			echo "Missing says no document gives how the image is written to each boot device"
			n=$((n + 1))
			;;
		esac
		grep -qF '](board-boot.md' "$f" || rc=$?
		case $rc in
		0) ;;
		1)
			echo "architecture.md does not link board-boot.md"
			n=$((n + 1))
			;;
		*)
			echo "cannot read $f"
			return 2
			;;
		esac
	fi
	[ "$n" -eq 0 ] || return 1
}

arch=$ROOT/docs/platform-image/architecture.md
run check_arch "$arch"
check "check_arch exits 0 on architecture.md" 0
expect "architecture.md follows the tree (Missing, board-boot.md link)" test -z "$OUT"

insert_after "$arch" '## Missing' '- **How the image is written to each boot device** is given by no document.' "$TMP_ROOT/arch-stale.md"
run check_arch "$TMP_ROOT/arch-stale.md"
check "an architecture.md copy whose Missing says no document gives the writing is reported (exit 1)" 1 \
	"how the image is written to each boot device"

rm -f "$TMP_ROOT/arch-nolink.md"
while IFS= read -r l || [ -n "$l" ]; do
	case $l in *'board-boot.md'*) continue ;; esac
	printf '%s\n' "$l" >>"$TMP_ROOT/arch-nolink.md"
done <"$arch"
expect "the architecture.md copy without the board-boot.md link exists and is not empty" test -s "$TMP_ROOT/arch-nolink.md"
run check_arch "$TMP_ROOT/arch-nolink.md"
check "an architecture.md copy without the board-boot.md link is reported (exit 1)" 1 "does not link board-boot.md"

# A FILE the check cannot read is a fault (exit 2), not a finding.
rm -f "$TMP_ROOT/no-such-arch.md"
run check_arch "$TMP_ROOT/no-such-arch.md"
check "check_arch on a missing path exits 2" 2 "cannot read" "$TMP_ROOT/no-such-arch.md"
run check_arch "$TMP_ROOT"
check "check_arch on a directory exits 2" 2 "cannot read"

# A readable copy without the heading is a finding (exit 1).
rm -f "$TMP_ROOT/arch-nomissing.md"
while IFS= read -r l || [ -n "$l" ]; do
	[ "$l" = '## Missing' ] || printf '%s\n' "$l" >>"$TMP_ROOT/arch-nomissing.md"
done <"$arch"
expect "the architecture.md copy without the Missing heading exists and is not empty" test -s "$TMP_ROOT/arch-nomissing.md"
run check_arch "$TMP_ROOT/arch-nomissing.md"
check "an architecture.md copy without the Missing heading is reported (exit 1)" 1 "has no Missing section"

# check_emmc_questions FILE: the open questions of emmc-layout.md wait on no
# merged pull request (#158 merged), and the page says that a boot of the
# test image does not write the eMMC boot partitions.
# One sentence, so a "nothing" or "never" elsewhere does not count.
EMMC_NO_WRITE_RE='(nothing|never|not |none )[^.]*(write|written)[^.]*boot partition'
check_emmc_questions() {
	local f=$1 q n=0
	[ -f "$f" ] && [ -r "$f" ] || {
		echo "cannot read $f"
		return 2
	}
	q=$(section "$f" '## Open questions' | tr -s '[:space:]' ' ') || return 2
	[ -n "$q" ] || {
		echo "emmc-layout.md has no Open questions section"
		n=$((n + 1))
	}
	case $q in *'#158'*)
		echo "Open questions wait on merged PR #158"
		n=$((n + 1))
		;;
	esac
	[[ $(tr -s '[:space:]' ' ' <"$f") =~ $EMMC_NO_WRITE_RE ]] || {
		echo "emmc-layout.md does not say that a test boot leaves the boot partitions unwritten"
		n=$((n + 1))
	}
	[ "$n" -eq 0 ] || return 1
}

run check_emmc_questions "$doc"
check "check_emmc_questions exits 0 on emmc-layout.md" 0
expect "emmc-layout.md's open questions wait on no merged PR, and a test boot writes no boot partition" test -z "$OUT"

insert_after "$doc" '## Open questions' '3. Waits on PR #158.' "$TMP_ROOT/emmc-158.md"
run check_emmc_questions "$TMP_ROOT/emmc-158.md"
check "an emmc-layout.md copy whose questions wait on PR #158 is reported (exit 1)" 1 "merged PR #158"

# The copy turns each sentence the check accepts into its opposite, whatever its words.
# The new text does not hold "boot partition", so the loop ends.
emmc=$(tr -s '[:space:]' ' ' <"$doc")
while [[ $emmc =~ $EMMC_NO_WRITE_RE ]]; do
	emmc=${emmc/"${BASH_REMATCH[0]}"/the test image writes boot0 and boot1}
done
printf '%s\n' "$emmc" >"$TMP_ROOT/emmc-writes.md"
run check_emmc_questions "$TMP_ROOT/emmc-writes.md"
check "an emmc-layout.md copy that lets a test image write the boot partitions is reported (exit 1)" 1 \
	"does not say that a test boot leaves the boot partitions unwritten"

rm -f "$TMP_ROOT/no-such-emmc.md"
run check_emmc_questions "$TMP_ROOT/no-such-emmc.md"
check "check_emmc_questions on a missing path exits 2" 2 "cannot read" "$TMP_ROOT/no-such-emmc.md"
run check_emmc_questions "$TMP_ROOT"
check "check_emmc_questions on a directory exits 2" 2 "cannot read"

rm -f "$TMP_ROOT/emmc-noquestions.md"
while IFS= read -r l || [ -n "$l" ]; do
	[ "$l" = '## Open questions' ] || printf '%s\n' "$l" >>"$TMP_ROOT/emmc-noquestions.md"
done <"$doc"
expect "the emmc-layout.md copy without the Open questions heading exists and is not empty" test -s "$TMP_ROOT/emmc-noquestions.md"
run check_emmc_questions "$TMP_ROOT/emmc-noquestions.md"
check "an emmc-layout.md copy without the Open questions heading is reported (exit 1)" 1 "has no Open questions section"

# The ROADMAP entry names the boot routes board-boot.md scripts.
rm -f "$TMP_ROOT/ROADMAP-noboot.md"
while IFS= read -r l || [ -n "$l" ]; do
	case $l in '- **platform-image**'*) l='- **platform-image** — the image — issue #204 — blocked: owner approval' ;; esac
	printf '%s\n' "$l" >>"$TMP_ROOT/ROADMAP-noboot.md"
done <"$ROOT/ROADMAP.md"
run check_roadmap "$TMP_ROOT/ROADMAP-noboot.md"
check "a ROADMAP copy whose platform-image entry names no boot route is reported (exit 1)" 1 \
	"names neither board-boot.md nor the RAM boot"

rm -f "$TMP_ROOT/no-such-roadmap.md"
run check_roadmap "$TMP_ROOT/no-such-roadmap.md"
check "check_roadmap on a missing path exits 2" 2 "cannot read" "$TMP_ROOT/no-such-roadmap.md"
run check_roadmap "$TMP_ROOT"
check "check_roadmap on a directory exits 2" 2 "cannot read"

# A readable ROADMAP copy without the platform-image entry is a finding (exit 1).
rm -f "$TMP_ROOT/ROADMAP-noentry.md"
while IFS= read -r l || [ -n "$l" ]; do
	case $l in '- **platform-image**'*) continue ;; esac
	printf '%s\n' "$l" >>"$TMP_ROOT/ROADMAP-noentry.md"
done <"$ROOT/ROADMAP.md"
expect "the ROADMAP copy without the platform-image entry exists and is not empty" test -s "$TMP_ROOT/ROADMAP-noentry.md"
run check_roadmap "$TMP_ROOT/ROADMAP-noentry.md"
check "a ROADMAP copy without the platform-image entry is reported (exit 1)" 1 "no platform-image entry"

finish

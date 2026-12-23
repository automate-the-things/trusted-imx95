#!/usr/bin/env bash
# The hsm-self-defence row end to end through make: the A55 detector and the
# IMA log are built here, the M7-facing parts are not. make
# hsm-self-defence-check passes on this tree and on the same tree with the row
# reworded, and fails on copies whose status disagrees between docs/SPEC.md and
# ROADMAP.md, that lose the row or its Cortex-M7 statement, or that build the
# blocked parts. Runs offline
# on a read-only root (make integration-test, make
# integration-test-hsm-self-defence); writes only under $TMP_ROOT.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

# tree <name>: a copy of the files the check reads, under $TMP_ROOT/<name>.
tree() {
	local t="$TMP_ROOT/$1"
	mkdir -p "$t/docs/references" "$t/scripts"
	cp "$ROOT/docs/SPEC.md" "$t/docs/SPEC.md"
	cp "$ROOT/docs/references/README.md" "$t/docs/references/README.md"
	cp "$ROOT/ROADMAP.md" "$ROOT/Makefile" "$t/"
	cp "$ROOT/scripts/hsm-self-defence-check.py" "$ROOT/scripts/tool-pins.sh" "$t/scripts/"
	cp -R "$ROOT/hsm-self-defence" "$t/"
	# The IMA log's fragment and policy (#284), which the check reads.
	mkdir -p "$t/platform-image/recipes-kernel/linux/files" "$t/platform-image/recipes-security/ima/files"
	cp "$ROOT/platform-image/recipes-kernel/linux/files/ima.cfg" "$t/platform-image/recipes-kernel/linux/files/"
	cp "$ROOT/platform-image/recipes-security/ima/files/ima-policy" "$t/platform-image/recipes-security/ima/files/"
	echo "$t"
}

# spec_cell <tree> <column> <text>: put the text in the row's cell of docs/SPEC.md
# (1 status, 2 requirements, 3 detail).
spec_cell() {
	python3 - "$@" <<'EOF'
import sys
f, col, text = sys.argv[1] + "/docs/SPEC.md", int(sys.argv[2]), sys.argv[3]
lines = open(f, encoding="utf-8").read().split("\n")
at = [i for i, l in enumerate(lines) if l.startswith("| hsm-self-defence |")]
assert len(at) == 1, f"{len(at)} rows"
cells = lines[at[0]].strip().strip("|").split("|")
cells[col] = f" {text} "
lines[at[0]] = "|" + "|".join(cells) + "|"
open(f, "w", encoding="utf-8").write("\n".join(lines))
EOF
}

# relist <file> <line start> [old new]: drop the one line that starts so, or
# replace old by new in it.
relist() {
	python3 - "$@" <<'EOF'
import sys
f, start = sys.argv[1:3]
lines = open(f, encoding="utf-8").read().split("\n")
at = [i for i, l in enumerate(lines) if l.startswith(start)]
assert len(at) == 1, f"{len(at)} lines start with {start!r}"
if len(sys.argv) == 3:
    del lines[at[0]]
else:
    old, new = sys.argv[3:5]
    assert not old or old in lines[at[0]], f"{old!r} is not in the line"
    lines[at[0]] = lines[at[0]].replace(old, new) if old else new
open(f, "w", encoding="utf-8").write("\n".join(lines))
EOF
}
ITEM="- **hsm-self-defence**"

run make -s -C "$ROOT" hsm-self-defence-check
check "make hsm-self-defence-check: this tree keeps the row" 0 \
	"SPEC.md: the row's status is a status word" "SPEC.md: the row says the Cortex-M7 parts are not built here" \
	"ROADMAP.md: the line's section agrees with the SPEC.md status" \
	"no target builds hsm-self-defence" "hsm-self-defence-check: OK ("

t=$(tree same)
run make -s -C "$ROOT" hsm-self-defence-check HSD_ROOT="$t"
check "make hsm-self-defence-check: an unchanged copy passes" 0 "hsm-self-defence-check: OK"

# The detector's command and snapshot collector (#297) are the detector's: in
# the tree, and a build file may name them.
t=$(tree slice3)
expect "make hsm-self-defence-check: the copy holds the detector's command and collector" \
	test -f "$t/hsm-self-defence/a55/detector_main.c" -a -f "$t/hsm-self-defence/a55/detector-collect.sh"
printf '\nhsd-a55-detect:\n\tcc -o /tmp/d hsm-self-defence/a55/detector_main.c\n\tsh hsm-self-defence/a55/detector-collect.sh\n' >>"$t/Makefile"
run make -s -C "$ROOT" hsm-self-defence-check HSD_ROOT="$t"
check "make hsm-self-defence-check: a build file naming the detector's command and collector passes" 0 \
	"hsm-self-defence-check: OK"

t=$(tree short)
spec_cell "$t" 2 "The A55 tamper detector and the IMA log are built here."
run make -s -C "$ROOT" hsm-self-defence-check HSD_ROOT="$t"
check "make hsm-self-defence-check: a row that lost its Cortex-M7 statement fails" nonzero \
	"SPEC.md: the row says the Cortex-M7 parts are not built here"
spec_cell "$t" 2 "The A55 tamper detector is built here; the Cortex-M7 parts are trusted-firmware's and are not built here."
relist "$t/ROADMAP.md" "$ITEM" "" "$ITEM — the HSM side of the tamper response — issue #26 — open"
run make -s -C "$ROOT" hsm-self-defence-check HSD_ROOT="$t"
check "make hsm-self-defence-check: one short sentence in the row and in the ROADMAP line passes" 0 "hsm-self-defence-check: OK"

t=$(tree status)
spec_cell "$t" 1 "future"
run make -s -C "$ROOT" hsm-self-defence-check HSD_ROOT="$t"
check "make hsm-self-defence-check: a status that disagrees with ROADMAP.md fails" nonzero \
	"ROADMAP.md: the line's section agrees with the SPEC.md status" "the status is 'future'"

t=$(tree statusword)
spec_cell "$t" 1 "nearly there"
run make -s -C "$ROOT" hsm-self-defence-check HSD_ROOT="$t"
check "make hsm-self-defence-check: a status that is no status word fails" nonzero "status is 'nearly there'"

t=$(tree unblocked)
spec_cell "$t" 2 "The A55 tamper detector, the IMA log and trusted-firmware's Cortex-M7 parts are built here."
run make -s -C "$ROOT" hsm-self-defence-check HSD_ROOT="$t"
check "make hsm-self-defence-check: a row that says the M7-facing parts are built here fails" nonzero \
	"SPEC.md: the row says the Cortex-M7 parts are not built here"

t=$(tree norow)
relist "$t/docs/SPEC.md" "| hsm-self-defence |"
run make -s -C "$ROOT" hsm-self-defence-check HSD_ROOT="$t"
check "make hsm-self-defence-check: a SPEC.md without the row fails" nonzero "SPEC.md: one hsm-self-defence row: found 0"

t=$(tree roadmap)
relist "$t/ROADMAP.md" "$ITEM"
run make -s -C "$ROOT" hsm-self-defence-check HSD_ROOT="$t"
check "make hsm-self-defence-check: a ROADMAP.md without the row's line fails" nonzero \
	"ROADMAP.md: one hsm-self-defence line: found 0"

t=$(tree refs)
relist "$t/docs/references/README.md" "| i.MX 95 Security Reference Manual" "hsm-self-defence" "another-row"
run make -s -C "$ROOT" hsm-self-defence-check HSD_ROOT="$t"
check "make hsm-self-defence-check: a document no longer listed for the row fails" nonzero \
	"'i.MX 95 Security Reference Manual' is listed for hsm-self-defence"

t=$(tree built)
printf '\nhsm-self-defence-image: ## build it\n\t@true\n' >>"$t/Makefile"
: >"$t/scripts/hsm-self-defence-build.sh"
: >"$t/hsm-self-defence/build.sh"
run make -s -C "$ROOT" hsm-self-defence-check HSD_ROOT="$t"
check "make hsm-self-defence-check: a target, script or source file that builds the row fails" nonzero \
	"targets hsm-self-defence-image" "found hsm-self-defence-build.sh" "found build.sh"

t=$(tree nofile)
rm "$t/hsm-self-defence/a55/quarantine.c"
run make -s -C "$ROOT" hsm-self-defence-check HSD_ROOT="$t"
check "make hsm-self-defence-check: a file of the #183 tree gone fails" nonzero \
	"the files #183 and the detector introduced are present" "missing a55/quarantine.c"

t=$(tree notree)
rm -r "$t/hsm-self-defence"
run make -s -C "$ROOT" hsm-self-defence-check HSD_ROOT="$t"
check "make hsm-self-defence-check: a tree without hsm-self-defence/ fails" nonzero \
	"the files #183 and the detector introduced are present" "missing a55/detector.c, a55/detector.h" "a55/tamper_event_test.c"

t=$(tree nospec)
rm "$t/docs/SPEC.md"
run make -s -C "$ROOT" hsm-self-defence-check HSD_ROOT="$t"
check "make hsm-self-defence-check: a tree without docs/SPEC.md fails" nonzero "docs/SPEC.md: unreadable"

run make -s -C "$ROOT" hsm-self-defence-check HSD_ROOT="$TMP_ROOT/absent"
check "make hsm-self-defence-check: a root that is not a directory is a usage error" nonzero "usage:"

# HSD_ROOT is a path, never shell source: a directory whose name holds a
# backtick command, a $( ) command and a space reaches the check literally and
# no command runs. The directory lives under $TMP_ROOT, never in the clone.
HSD_MARK="$TMP_ROOT/hsd-mark-backtick"
HSD_MARK2="$TMP_ROOT/hsd-mark-dollar"
export HSD_MARK HSD_MARK2
rm -f "$HSD_MARK" "$HSD_MARK2"
t=$(tree "inj/a \`touch \"\$HSD_MARK\"\` \$(touch \"\$HSD_MARK2\") b")
run env HSD_ROOT="$t" make -s -C "$ROOT" hsm-self-defence-check
check "make hsm-self-defence-check: a root path with a backtick, \$( ) and a space reaches the check literally" 0 \
	"hsm-self-defence-check: OK"
expect "make hsm-self-defence-check: no command in the root path ran" \
	test ! -e "$HSD_MARK" -a ! -e "$HSD_MARK2"
run make -s -C "$ROOT" hsm-self-defence-check HSD_ROOT="$t/none \`touch \"\$HSD_MARK\"\`"
check "make hsm-self-defence-check: a command-line path with a backtick and a dollar sign is refused, not run" 2 \
	"hsm-self-defence-check: a command-line HSD_ROOT holding a dollar sign is refused"
expect "make hsm-self-defence-check: the command-line backtick did not run" test ! -e "$HSD_MARK"

# Make runs a function in a command-line variable while it builds the recipe
# environment: a literal $(shell ...) on the command line is refused before it
# runs, and the same text in the environment reaches the check as a path that
# does not exist (usage error) with no command run.
HSD_MARK3="$TMP_ROOT/hsd-mark-shell-cmdline"
HSD_MARK4="$TMP_ROOT/hsd-mark-shell-env"
rm -f "$HSD_MARK3" "$HSD_MARK4"
run make -s -C "$ROOT" hsm-self-defence-check "HSD_ROOT=$TMP_ROOT/\$(shell touch $HSD_MARK3)"
check "make hsm-self-defence-check: a command-line \$(shell ...) HSD_ROOT is refused" 2 \
	"a command-line HSD_ROOT holding a dollar sign is refused"
expect "make hsm-self-defence-check: the command-line \$(shell ...) did not run" test ! -e "$HSD_MARK3"
run env HSD_ROOT="$TMP_ROOT/\$(shell touch $HSD_MARK4)" make -s -C "$ROOT" hsm-self-defence-check
check "make hsm-self-defence-check: an environment \$(shell ...) HSD_ROOT reaches the check literally, unreadable" nonzero \
	"usage:"
expect "make hsm-self-defence-check: the environment \$(shell ...) did not run" test ! -e "$HSD_MARK4"

finish

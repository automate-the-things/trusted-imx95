#!/usr/bin/env bash
# test/make_targets_test.sh: make clean, ci, all, coverage-report and the paths of
# the sm-console targets. ci and all are dry runs; the others run in scratch
# repositories only, the sm-console targets with stand-in scripts.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# --- make clean ---------------------------------------------------------------

REMOVED="out/system-manager .secure-world/out .ele-lib/out .platform-image/out .platform-image/out.repro-a .platform-image/out.repro-b .tools/bin"
KEPT="out/boot-image build/xkms build/go-xkms build/board-rescue"

# scratch <dir>: a git repository with the Makefile, the clean script and one
# file in every listed path, in every kept path and beside them.
scratch() {
	local p
	mkdir -p "$1/scripts"
	cp "$ROOT/Makefile" "$1/"
	cp "$ROOT/scripts/tool-pins.sh" "$ROOT/scripts/make-clean.sh" "$1/scripts/"
	git -C "$1" init -q
	git -C "$1" add -A
	for p in $REMOVED $KEPT .platform-image/other; do
		mkdir -p "$1/$p/sub"
		echo data >"$1/$p/sub/file"
	done
}

# all_there <dir> <path>...: every path still holds its file.
all_there() {
	local d=$1 p
	shift
	for p in "$@"; do [ -f "$d/$p/sub/file" ] || { echo "     $p is gone"; return 1; }; done
}

clean() { run make -s --no-print-directory -C "$1" clean; }

t="$TMP_ROOT/plain"
scratch "$t"
clean "$t"
check "clean: succeeds on a full tree" 0
for p in $REMOVED; do
	expect "clean: $p is removed" test ! -e "$t/$p"
	check "clean: $p is printed" 0 "clean: removed $p"$'\n'
done
for p in $KEPT; do
	expect "clean: $p is kept" all_there "$t" "$p"
	check "clean: $p is printed as kept" 0 "clean: kept $p: "
done
expect "clean: a path beside a listed one stays" all_there "$t" .platform-image/other
expect "clean: the tracked files stay" git -C "$t" diff --quiet
clean "$t"
check "clean: a second run succeeds with nothing to do" 0 "clean: nothing to remove"

# A listed path that is a link, and one whose parent is a link.
outside="$TMP_ROOT/outside"
mkdir -p "$outside/out/sub" "$outside/sub"
echo data >"$outside/out/sub/file"
echo data >"$outside/sub/file"
t="$TMP_ROOT/link"
scratch "$t"
rm -rf "$t/.ele-lib/out"
ln -s "$outside" "$t/.ele-lib/out"
clean "$t"
check "clean: a listed path that is a link is refused" nonzero "refused .ele-lib/out: .ele-lib/out is a symbolic link"
expect "clean: the link stays" test -L "$t/.ele-lib/out"
expect "clean: the target of the link survives" all_there "$TMP_ROOT" outside
expect "clean: a refusal removes no other path" all_there "$t" out/system-manager .tools/bin

t="$TMP_ROOT/parent"
scratch "$t"
rm -rf "$t/.secure-world"
ln -s "$outside" "$t/.secure-world"
clean "$t"
check "clean: a listed path below a link is refused" nonzero "refused .secure-world/out: .secure-world is a symbolic link"
expect "clean: the directory below the link survives" all_there "$TMP_ROOT" outside/out

t="$TMP_ROOT/tracked"
scratch "$t"
git -C "$t" add -f .tools/bin/sub/file
clean "$t"
check "clean: a path with a tracked file is refused" nonzero "refused .tools/bin: git tracks files under it"
expect "clean: the tracked file and the other paths survive" all_there "$t" .tools/bin out/system-manager

t="$TMP_ROOT/argument"
scratch "$t"
run "$t/scripts/make-clean.sh" out/boot-image
check "clean: the script takes no argument" nonzero "takes no argument"
expect "clean: an argument removes nothing" all_there "$t" out/boot-image out/system-manager

t="$TMP_ROOT/nogit"
scratch "$t"
rm -rf "$t/.git"
GIT_CEILING_DIRECTORIES="$TMP_ROOT" run "$t/scripts/make-clean.sh"
check "clean: a tree git cannot read is refused" nonzero "tracked files are unknown"
expect "clean: a tree git cannot read stays whole" all_there "$t" out/system-manager

t="$TMP_ROOT/outer/inner"
scratch "$t"
rm -rf "$t/.git"
git -C "$TMP_ROOT/outer" init -q
run "$t/scripts/make-clean.sh"
check "clean: a copy inside another work tree is refused" nonzero "is not the top of its git work tree"
expect "clean: a copy inside another work tree stays whole" all_there "$t" out/system-manager

# --- make ci, make all ----------------------------------------------------------

# steps <target> [<dir>]: the steps of its own recipe, in order; MAKE=: keeps the dry run out of each sub-make.
steps() {
	local line
	run make -n --no-print-directory -C "${2:-$ROOT}" MAKE=: "$1"
	STEPS=
	while IFS= read -r line; do
		case $line in
		*spec-roadmap-check.py) STEPS+="spec-roadmap-check " ;;
		': --no-print-directory '*) STEPS+="${line##*--no-print-directory } " ;;
		esac
	done <<<"$OUT"
}

steps ci
check "ci: the dry run succeeds" 0
expect "ci: the stages in the order of ci.yml (got: $STEPS)" \
	test "$STEPS" = "spec-roadmap-check lint security build coverage integration-test-local "
steps all
check "all: the dry run succeeds" 0
expect "all: build, lint, test in order (got: $STEPS)" test "$STEPS" = "build lint test "

# A Makefile whose ci lost the build step, while the step before it calls build.
lost="$TMP_ROOT/lost"
scratch "$lost"
in_ci=0
while IFS= read -r line; do
	case $line in
	ci:*) in_ci=1 ;;
	'') in_ci=0 ;;
	security:*) line+=$'\n\t@$(MAKE) --no-print-directory build' ;;
	esac
	[ "$in_ci" = 1 ] && [[ $line == *'--no-print-directory build' ]] && continue
	printf '%s\n' "$line"
done <"$ROOT/Makefile" >"$lost/Makefile"
steps ci "$lost"
check "ci: the dry run without the build step succeeds" 0
expect "ci: a lost step shows though a sub-make calls it (got: $STEPS)" \
	test "$STEPS" = "spec-roadmap-check lint security coverage integration-test-local "

run make -s --no-print-directory -C "$ROOT"
check "a bare make prints the target list" 0 "Targets:"
for p in clean ci all coverage-report; do check "make help lists $p" 0 $'\n'"  $p "; done

# --- make coverage-report ---------------------------------------------------------

t="$TMP_ROOT/coverage"
mkdir -p "$t/scripts" "$t/test"
cp "$ROOT/Makefile" "$t/"
cp "$ROOT/scripts/tool-pins.sh" "$ROOT/scripts/check-script-tests.sh" "$ROOT/scripts/check-tracked-cst.sh" "$t/scripts/"
printf '#!/usr/bin/env bash\ntrue\n' >"$t/scripts/used.sh"
cp "$t/scripts/used.sh" "$t/scripts/unused.sh"
printf '#!/usr/bin/env bash\nbash scripts/used.sh\n' >"$t/test/one_test.sh"
git -C "$t" init -q
git -C "$t" add -A
run make -s --no-print-directory -C "$t" coverage-report
check "coverage-report: lists each script and exits 0 below the threshold" 0 \
	"tested    scripts/used.sh" "untested  scripts/unused.sh" "check-script-tests: 1 of 4 scripts tested (25%)"
run make -s --no-print-directory -C "$t" coverage COVERAGE_THRESHOLD=100
check "coverage: the same tree still fails the threshold" nonzero \
	"scripts/unused.sh: no test under test/ runs it" "1 of 4 scripts tested (25%, threshold 100%)"
echo 'exit 1' >>"$t/test/one_test.sh"
run make -s --no-print-directory -C "$t" coverage-report
check "coverage-report: a failing test fails it" nonzero "test/one_test.sh failed"

# --- the values of the sm-console targets ---------------------------------------

t="$TMP_ROOT/console"
mkdir -p "$t/scripts"
cp "$ROOT/Makefile" "$t/"
cp "$ROOT/scripts/tool-pins.sh" "$t/scripts/"
# The stand-ins open nothing: they print the values they are given.
printf '%s\n' 'import sys' 'print("\n".join(sys.argv[1:]))' >"$t/scripts/sm-console-check.py"
cat >"$t/scripts/sm-console-capture.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$SM_CONSOLE_DEV" "$SM_AP_CONSOLE_DEV" "$SM_CONSOLE_CAPTURE" "$SM_CONSOLE_STEP" "$SM_CONSOLE_ROUTE" \
	"$SM_CONSOLE_SECONDS" "$SM_CONSOLE_BAUD" "$SM_AP_CONSOLE_BAUD"
EOF
chmod +x "$t/scripts/sm-console-capture.sh"
console=(env -u MAKEFLAGS -u MAKELEVEL SM_CONSOLE_STEP=b2 SM_CONSOLE_ROUTE=ram SM_CONSOLE_SECONDS=1 SM_CONSOLE_CAPTURE=/unit/capture
	SM_CONSOLE_DEV=/unit/sm SM_AP_CONSOLE_DEV=/unit/ap)
# The dollar sign must reach make as it is.
dollar='$'
for target in "sm-console-check SM_CONSOLE_STEP SM_CONSOLE_CAPTURE SM_CONSOLE_IMAGE_OUT SM_CONSOLE_PROOF SM_CONSOLE_TRANSCRIPT SM_CONSOLE_CONFIG" \
	"sm-console-capture SM_CONSOLE_DEV SM_AP_CONSOLE_DEV SM_CONSOLE_CAPTURE SM_CONSOLE_STEP SM_CONSOLE_ROUTE SM_CONSOLE_SECONDS SM_CONSOLE_BAUD SM_AP_CONSOLE_BAUD"; do
	read -r -a names <<<"$target"
	for name in "${names[@]:1}"; do
		value="/unit/$dollar(shell touch $t/ran)$dollar{HOME}x"
		run "${console[@]}" make -s --no-print-directory -C "$t" "${names[0]}" "$name=$value"
		check "${names[0]}: a command-line $name with a dollar sign is refused" 2 \
			"a command-line $name holding a dollar sign is refused"
		run "${console[@]}" "$name=$value" make -s --no-print-directory -C "$t" "${names[0]}"
		check "${names[0]}: $name from the environment stays literal" 0 "$value"
		run "${console[@]}" make -s --no-print-directory -C "$t" "${names[0]}" "$name=/unit/plain"
		check "${names[0]}: a plain command-line $name is passed on" 0 "/unit/plain"
	done
done
if [ -e "$t/ran" ]; then fail "no value of a variable is run"; else pass "no value of a variable is run"; fi

finish

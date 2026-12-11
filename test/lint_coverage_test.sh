#!/usr/bin/env bash
# test/lint_coverage_test.sh: make lint-files (the SH_SCRIPTS and PY_SCRIPTS
# lists lint-shell and lint-python check) names every shell and Python script
# git tracks, and no file git does not track. A shell script is a .sh file or a
# file whose #! line names sh, bash or dash; a Python script is a .py file or a
# file whose #! line names python. On scratch repositories it also checks that
# the Makefile's lists follow git ls-files, that a list dropping one tracked
# script is reported, and that the lint targets fail without git. Offline; temp
# files only.
set -euo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# excluded <path>: the tracked file is left out on purpose. One case per entry,
# each with its reason; nothing else is excluded.
excluded() {
	case $1 in
	# Workflows and their config: make lint-workflows (actionlint, which shellchecks every run step) covers them.
	.github/*) return 0 ;;
	esac
	return 1
}

# kind <file>: prints SH for a shell script, PY for a Python script, and
# nothing for any other file.
kind() {
	local f=$1 line='' interp
	local -a words
	case $f in
	*.sh) echo SH; return 0 ;;
	*.py) echo PY; return 0 ;;
	esac
	[ -f "$f" ] || return 0
	IFS= read -r line <"$f" || [ -n "$line" ] || return 0
	case $line in
	'#!'*) ;;
	*) return 0 ;;
	esac
	read -r -a words <<<"${line#\#!}" || true
	[ "${#words[@]}" -gt 0 ] || return 0
	interp=${words[0]##*/}
	if [ "$interp" = env ]; then
		interp=
		local w
		for w in "${words[@]:1}"; do
			case $w in
			-* | *=*) continue ;;
			esac
			interp=${w##*/}
			break
		done
	fi
	case $interp in
	sh | bash | dash) echo SH ;;
	python | python[0-9] | python[0-9].*) echo PY ;;
	esac
	return 0
}

# tracked_scripts <repo>: "SH <path>" or "PY <path>" for each script git tracks
# in <repo> that is not excluded, sorted.
tracked_scripts() {
	local repo=$1 f k
	git -C "$repo" ls-files -z | while IFS= read -r -d '' f; do
		if excluded "$f"; then continue; fi
		k=$(kind "$repo/$f")
		[ -z "$k" ] || printf '%s %s\n' "$k" "$f"
	done | LC_ALL=C sort -u
}

# coverage_gaps <repo> <expected> <listed>: one line per tracked script that
# <listed> lacks ("missing: SH <path>") and per listed path git does not track
# in <repo> ("not tracked: <path>"). <expected> and <listed> are files of
# "KIND <path>" lines.
coverage_gaps() {
	local repo=$1 expected=$2 listed=$3 l
	LC_ALL=C sort -u "$listed" >"$listed.sorted"
	LC_ALL=C comm -23 "$expected" "$listed.sorted" | while IFS= read -r l; do
		echo "missing: $l"
	done
	git -C "$repo" ls-files | LC_ALL=C sort -u >"$listed.tracked"
	while IFS= read -r l; do echo "${l#* }"; done <"$listed.sorted" | LC_ALL=C sort -u |
		LC_ALL=C comm -23 - "$listed.tracked" | while IFS= read -r l; do
		echo "not tracked: $l"
	done
}

# shebang_modes <repo> <dir>: one "not executable: <path>" line for each regular
# file git tracks under <dir> in <repo> whose first two bytes are #! and whose
# index mode is not 100755. It reads the mode from the index (git ls-files -s),
# not the file system: CI checks the tree out as another user. Symlinks and
# submodules are not files and are skipped. It fails closed: a failed
# git ls-files prints "git ls-files -s failed in <repo>", a file it cannot open
# prints "cannot read: <path>", and either returns non-zero.
shebang_modes() {
	local repo=$1 dir=$2 list entry mode path first rc=0
	list=$(mktemp) || return 1
	if ! git -C "$repo" ls-files -s -z -- "$dir" >"$list"; then
		printf 'git ls-files -s failed in %s\n' "$repo"
		rm -f "$list"
		return 1
	fi
	while IFS= read -r -d '' entry; do
		mode=${entry%% *}
		path=${entry#*$'\t'}
		case $mode in 100755 | 120000 | 160000) continue ;; esac
		[ -f "$repo/$path" ] || continue
		first=
		# The redirect is on the group, so a file that cannot be opened fails
		# the group; inside it, "|| :" only covers read hitting EOF in a file
		# shorter than two bytes. No "if !" here: bash does not negate the
		# status of a compound command whose redirect failed.
		if { LC_ALL=C IFS= read -r -n 2 first || :; } <"$repo/$path"; then
			[ "$first" != '#!' ] || printf 'not executable: %s\n' "$path"
		else
			printf 'cannot read: %s\n' "$path"
			rc=1
		fi
	done <"$list"
	rm -f "$list"
	return "$rc"
}

# --- the real tree -----------------------------------------------------------
top=$(git -C "$ROOT" rev-parse --show-toplevel 2>/dev/null || true)
if [ -z "$top" ] || [ "$(cd "$top" && pwd -P)" != "$ROOT" ]; then
	fail "the tree is a git work tree" "$ROOT is not the top of a git work tree: this test lists the tracked scripts with git ls-files, so it cannot run in an exported tree"
	finish
fi
pass "the tree is a git work tree"

expected=$TMP_ROOT/expected
listed=$TMP_ROOT/listed
tracked_scripts "$ROOT" >"$expected"
if make -s --no-print-directory -C "$ROOT" lint-files >"$listed" 2>"$TMP_ROOT/make.err"; then
	pass "make lint-files runs"
else
	fail "make lint-files runs" "$(<"$TMP_ROOT/make.err")"
fi

bad=
while IFS= read -r l; do
	case $l in
	'SH '?* | 'PY '?*) ;;
	*) bad+="'$l' " ;;
	esac
done <"$listed"
if [ -z "$bad" ]; then pass "make lint-files prints only SH and PY lines"; else fail "make lint-files prints only SH and PY lines" "other lines: $bad"; fi

gaps=$(coverage_gaps "$ROOT" "$expected" "$listed")
if [ -z "$gaps" ]; then
	pass "make lint-files names every tracked script, and only tracked files"
else
	fail "make lint-files names every tracked script, and only tracked files" "$(printf '%s\n' "$gaps" "(the Makefile's LINT_CLASSIFY and kind() here disagree: fix the one that is wrong, or add the file to excluded() here and to LINT_CLASSIFY with its reason)")"
fi

# The scripts #342 found unlinted are listed.
for want in 'SH platform-image/recipes-security/optee/trusted-imx95-tee-nv/tee-data-mount' \
	'SH platform-image/recipes-security/xkmsd/files/xkmsd-build.sh' \
	'SH scripts/device-lifecycle/collect-evidence.sh' 'SH hsm-self-defence/a55/detector-collect.sh' \
	'PY scripts/ahab/srk-hash.py' 'PY test/ci-proven-sim.py' \
	'PY test/device_lifecycle/bundle_fixture.py' 'PY test/testdata/runner-select-tests.py'; do
	found=
	while IFS= read -r l; do [ "$l" != "$want" ] || found=1; done <"$listed"
	if [ -n "$found" ]; then pass "listed: $want"; else fail "listed: $want"; fi
done

# Every file under scripts/ with a #! line is executable in git (#578 review):
# the Makefile runs some through python3, but nothing else should depend on that.
if ! modes=$(shebang_modes "$ROOT" scripts); then
	fail "every #! file under scripts/ is 100755" "$modes"
elif [ -z "$modes" ]; then
	pass "every #! file under scripts/ is 100755"
else
	fail "every #! file under scripts/ is 100755" "$(printf '%s\n' "$modes" "(git update-index --chmod=+x <path> and chmod 755 <path>, or drop the #! line)")"
fi

# --- the classifier on a scratch repository ----------------------------------
s=$TMP_ROOT/scratch
mkdir -p "$s/tools/new" "$s/bin" "$s/etc/default" "$s/.github/scripts" "$s/lib" "$s/py"
printf 'echo new\n' >"$s/tools/new/thing.sh"
printf '#!/bin/sh\necho rescue\n' >"$s/bin/rescue"
printf '# tee-supplicant options\nOPTARGS="--fs-parent-path /data/tee"\n' >"$s/etc/default/tee-supplicant"
printf '#!/bin/sh\necho excluded\n' >"$s/.github/scripts/helper.sh"
printf '#!/usr/bin/env bash\necho run\n' >"$s/lib/run"
printf '#!/bin/dash -e\necho dash\n' >"$s/lib/dashy"
printf '#!/usr/bin/env -S python3 -I\nprint(1)\n' >"$s/py/tool"
printf 'print(2)\n' >"$s/py/mod.py"
printf '#!/usr/bin/perl\nprint 3;\n' >"$s/bin/perlish"
printf '#!/bin/bashful\n' >"$s/bin/notbash"
printf 'not a script\n' >"$s/README"
printf '#!/bin/sh\necho untracked\n' >"$s/bin/untracked"
git -C "$s" init -q
git -C "$s" add tools bin/rescue bin/perlish bin/notbash etc .github lib py README

tracked_scripts "$s" >"$TMP_ROOT/scratch.expected"
printf '%s\n' 'PY py/mod.py' 'PY py/tool' 'SH bin/rescue' 'SH lib/dashy' 'SH lib/run' 'SH tools/new/thing.sh' |
	LC_ALL=C sort >"$TMP_ROOT/scratch.want"
if cmp -s "$TMP_ROOT/scratch.expected" "$TMP_ROOT/scratch.want"; then
	pass "the classifier finds the scratch tree's scripts, and only them"
else
	fail "the classifier finds the scratch tree's scripts, and only them" "got: $(tr '\n' ',' <"$TMP_ROOT/scratch.expected")"
fi

# A list as the old Makefile globs would give it: lib/ and py/*.py only, plus a
# path git does not track.
printf '%s\n' 'SH lib/run' 'SH lib/dashy' 'PY py/mod.py' 'PY py/tool' 'SH bin/untracked' >"$TMP_ROOT/scratch.listed"
gaps=$(coverage_gaps "$s" "$TMP_ROOT/scratch.expected" "$TMP_ROOT/scratch.listed")
for want in 'missing: SH tools/new/thing.sh' 'missing: SH bin/rescue' 'not tracked: bin/untracked'; do
	if [[ $'\n'"$gaps"$'\n' == *$'\n'"$want"$'\n'* ]]; then pass "reported: $want"; else fail "reported: $want" "gaps: $gaps"; fi
done
for unwanted in etc/default/tee-supplicant .github/scripts/helper.sh bin/perlish bin/notbash README lib/run; do
	if [[ "$gaps" == *"$unwanted"* ]]; then fail "not reported: $unwanted" "gaps: $gaps"; else pass "not reported: $unwanted"; fi
done
count=0
while IFS= read -r l; do [ -z "$l" ] || count=$((count + 1)); done <<<"$gaps"
if [ "$count" -eq 3 ]; then pass "exactly three gaps in the scratch tree"; else fail "exactly three gaps in the scratch tree" "gaps: $gaps"; fi

# --- the Makefile's own lists on a scratch repository --------------------------
# The same scratch scripts, with this Makefile and the pin file it includes:
# make lint-files must name exactly what the classifier above finds, a new
# directory and a #! script without a suffix included, with no list to edit.
s2=$TMP_ROOT/scratch-make
cp -R "$s" "$s2"
rm -rf "$s2/.git"
mkdir -p "$s2/scripts"
cp "$ROOT/Makefile" "$s2/Makefile"
cp "$ROOT/scripts/tool-pins.sh" "$s2/scripts/tool-pins.sh"
git -C "$s2" init -q
git -C "$s2" add Makefile scripts tools bin/rescue bin/perlish bin/notbash etc .github lib py README
tracked_scripts "$s2" >"$TMP_ROOT/s2.expected"
if make -s --no-print-directory -C "$s2" lint-files >"$TMP_ROOT/s2.listed" 2>"$TMP_ROOT/s2.err"; then
	pass "make lint-files runs on the scratch repository"
else
	fail "make lint-files runs on the scratch repository" "$(<"$TMP_ROOT/s2.err")"
fi
LC_ALL=C sort "$TMP_ROOT/s2.listed" >"$TMP_ROOT/s2.listed.sorted"
if cmp -s "$TMP_ROOT/s2.expected" "$TMP_ROOT/s2.listed.sorted"; then
	pass "the Makefile lists the scratch repository's scripts, and only them"
else
	fail "the Makefile lists the scratch repository's scripts, and only them" "listed: $(tr '\n' ',' <"$TMP_ROOT/s2.listed.sorted") expected: $(tr '\n' ',' <"$TMP_ROOT/s2.expected")"
fi
for want in 'SH bin/rescue' 'SH tools/new/thing.sh' 'PY py/tool'; do
	found=
	while IFS= read -r l; do [ "$l" != "$want" ] || found=1; done <"$TMP_ROOT/s2.listed"
	if [ -n "$found" ]; then pass "the Makefile lists: $want"; else fail "the Makefile lists: $want"; fi
done

# A list that drops one tracked script (lib/run, through a command-line
# SH_SCRIPTS) is caught, and nothing else is reported.
drop=
while IFS= read -r l; do
	case $l in 'SH lib/run') ;; 'SH '*) drop+="${l#SH } " ;; esac
done <"$TMP_ROOT/s2.listed"
make -s --no-print-directory -C "$s2" lint-files SH_SCRIPTS="$drop" >"$TMP_ROOT/s2.dropped" 2>&1 || true
gaps=$(coverage_gaps "$s2" "$TMP_ROOT/s2.expected" "$TMP_ROOT/s2.dropped")
if [ "$gaps" = 'missing: SH lib/run' ]; then
	pass "a list that drops a tracked script is reported"
else
	fail "a list that drops a tracked script is reported" "gaps: $gaps"
fi

# Without git (an exported tree), the lint targets fail; they never lint nothing.
s3=$TMP_ROOT/scratch-export
cp -R "$s2" "$s3"
rm -rf "$s3/.git"
for t in lint-files lint-shell lint-python; do
	if GIT_CEILING_DIRECTORIES=$TMP_ROOT make -s --no-print-directory -C "$s3" "$t" >"$TMP_ROOT/s3.out" 2>&1; then
		fail "make $t fails in an exported tree" "$(<"$TMP_ROOT/s3.out")"
	elif [[ "$(<"$TMP_ROOT/s3.out")" == *"git cannot list the tracked files"* ]]; then
		pass "make $t fails in an exported tree"
	else
		fail "make $t fails in an exported tree" "other failure: $(<"$TMP_ROOT/s3.out")"
	fi
done

# --- #! modes on a scratch repository -----------------------------------------
# A 100644 #! file under scripts/ is reported, even when it is executable on
# disk (the index mode counts) and its path has a space; a file without #!, a
# 100755 #! file, a symlink to a #! file, a one-byte file and a #! file outside
# scripts/ are not.
s4=$TMP_ROOT/scratch-modes
mkdir -p "$s4/scripts/sub" "$s4/other"
printf '#!/usr/bin/env python3\nprint(1)\n' >"$s4/scripts/tool.py"
printf '#!/bin/sh\necho spaced\n' >"$s4/scripts/a b"
printf 'print(2)\n' >"$s4/scripts/mod.py"
printf '#' >"$s4/scripts/short"
printf '#!/bin/sh\necho ok\n' >"$s4/scripts/sub/run.sh"
printf '#!/bin/sh\necho other\n' >"$s4/other/outside"
ln -s tool.py "$s4/scripts/link"
chmod 755 "$s4/scripts/tool.py" "$s4/scripts/sub/run.sh"
git -C "$s4" init -q
git -C "$s4" add scripts other
git -C "$s4" update-index --chmod=-x scripts/tool.py
git -C "$s4" update-index --chmod=+x scripts/sub/run.sh
modes=$(shebang_modes "$s4" scripts)
want=$(printf '%s\n' 'not executable: scripts/a b' 'not executable: scripts/tool.py')
if [ "$modes" = "$want" ]; then
	pass "shebang_modes reports exactly the 100644 #! files under scripts/"
else
	fail "shebang_modes reports exactly the 100644 #! files under scripts/" "got: $modes"
fi
git -C "$s4" update-index --chmod=+x scripts/tool.py "scripts/a b"
modes=$(shebang_modes "$s4" scripts)
if [ -z "$modes" ]; then pass "shebang_modes is quiet once the modes are 100755"; else fail "shebang_modes is quiet once the modes are 100755" "got: $modes"; fi

# The fault paths fail closed: a directory git does not track lists nothing,
# and a #! file that cannot be opened is not read as "no #! line".
s5=$TMP_ROOT/not-a-repo
mkdir -p "$s5/scripts"
printf '#!/bin/sh\necho untracked\n' >"$s5/scripts/tool"
rc=0
modes=$(GIT_CEILING_DIRECTORIES=$TMP_ROOT shebang_modes "$s5" scripts 2>/dev/null) || rc=$?
if [ "$rc" -ne 0 ] && [[ "$modes" == *"git ls-files -s failed in $s5"* ]]; then
	pass "shebang_modes fails outside a git work tree"
else
	fail "shebang_modes fails outside a git work tree" "rc=$rc got: $modes"
fi
# An unreadable #! file, for every uid: the index keeps scripts/locked at
# 100644 while the work tree holds a symlink to a sysctl file of mode 0200.
# A mode 000 file is no test under root, which reads it anyway; a directory or
# a symlink loop is not a regular file, so shebang_modes skips it. The kernel
# checks a sysctl file's mode for every uid, root too (no CAP_DAC_OVERRIDE),
# so opening drop_caches for reading fails whoever runs this. If that cannot
# be set up here, the case fails: it is never skipped.
unreadable=/proc/sys/vm/drop_caches
printf '#!/bin/sh\necho locked\n' >"$s4/scripts/locked"
git -C "$s4" add scripts/locked
rm -f "$s4/scripts/locked"
ln -s "$unreadable" "$s4/scripts/locked"
if ! [ -f "$s4/scripts/locked" ] || { : <"$s4/scripts/locked"; } 2>/dev/null; then
	fail "shebang_modes fails on a #! file it cannot read" "cannot set up: $unreadable is not a regular file that refuses a read here"
else
	rc=0
	modes=$(shebang_modes "$s4" scripts 2>/dev/null) || rc=$?
	if [ "$rc" -ne 0 ] && [ "$modes" = "cannot read: scripts/locked" ]; then
		pass "shebang_modes fails on a #! file it cannot read"
	else
		fail "shebang_modes fails on a #! file it cannot read" "rc=$rc got: $modes"
	fi
fi
# The same path made readable: no "cannot read" line, only its mode finding.
rm -f "$s4/scripts/locked"
printf '#!/bin/sh\necho locked\n' >"$s4/scripts/locked"
rc=0
modes=$(shebang_modes "$s4" scripts 2>/dev/null) || rc=$?
if [ "$rc" -eq 0 ] && [ "$modes" = "not executable: scripts/locked" ]; then
	pass "shebang_modes reads the same #! path once it is readable"
else
	fail "shebang_modes reads the same #! path once it is readable" "rc=$rc got: $modes"
fi
git -C "$s4" rm -q --cached scripts/locked
rm -f "$s4/scripts/locked"
# The one-byte file (scripts/short) reaches EOF inside read: not a fault.
rc=0
modes=$(shebang_modes "$s4" scripts) || rc=$?
if [ "$rc" -eq 0 ] && [ -z "$modes" ]; then
	pass "shebang_modes reads a one-byte file without failing"
else
	fail "shebang_modes reads a one-byte file without failing" "rc=$rc got: $modes"
fi

# A tree that is not a git work tree makes tracked_scripts fail, not pass empty.
mkdir -p "$TMP_ROOT/export"
if (tracked_scripts "$TMP_ROOT/export" >/dev/null 2>&1); then
	fail "an exported tree is not read as empty"
else
	pass "an exported tree is not read as empty"
fi

finish

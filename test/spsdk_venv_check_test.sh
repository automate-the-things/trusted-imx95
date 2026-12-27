#!/usr/bin/env bash
# scripts/ahab/spsdk-venv.sh installs the lock as listed (--no-deps) and then
# trusts pip check only for SPSDK's caps on the packages the lock overrides
# (cryptography, filelock). Every other pip check finding (a dependency the
# lock lacks, a cap on another package) fails the build and removes the venv.
# Runs against a stand-in python3 on PATH: no network, no pip, no SPSDK.
set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
script="$ROOT/scripts/ahab/spsdk-venv.sh"
pin=3.15.0
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fails=0
ok() { echo "ok   $1"; }
bad() {
	echo "FAIL $1"
	fails=$((fails + 1))
}

# The stand-in python3: pip --version, venv, pip install (logged; the lock's
# install leaves an nxpimage reporting the pin) and pip check (prints
# $FAKE_CHECK, exits 1 when it holds anything, or exits $FAKE_CHECK_RC when
# set). The nxpimage it leaves exits $FAKE_NXP_RC. Both run $bin/hook first.
bin="$work/bin"
mkdir -p "$bin"
kept="$work/kept"
: >"$kept"
# hook STEP: logs an open lock file, then stops at STEP when $GATE names it: it
# reports the caller to $EVENTS and waits for a line of $GO.
cat >"$bin/hook" <<'EOF'
#!/usr/bin/env bash
set -eu
for fd in /proc/$$/fd/*; do
	[ "$(readlink "$fd")" != "$(realpath -m "$SPSDK_VENV").lock" ] || echo "$1" >>"$FAKE_KEPT"
done
[ ! -e "$SPSDK_VENV/.spsdk-venv-complete" ] || echo "$1" >>"$FAKE_LOG.marked"
[ "${GATE:-}" = "$1" ] || exit 0
echo "$CALLER at $1" >"$EVENTS"
read -r _ <"$GO"
EOF
# The stand-in flock reports whether the caller got the lock at once or waits.
real_flock=$(command -v flock) || { echo "FAIL flock is not available" >&2; exit 1; }
cat >"$bin/flock" <<EOF
#!/usr/bin/env bash
[ -n "\${EVENTS:-}" ] || exec "$real_flock" "\$@"
"$real_flock" -n "\$@" && { echo "\$CALLER locked" >"\$EVENTS"; exit 0; }
echo "\$CALLER waits" >"\$EVENTS"
exec "$real_flock" "\$@"
EOF
cat >"$bin/python3" <<'EOF'
#!/usr/bin/env bash
set -eu
case "$2" in venv) step=venv ;; *) case "$3" in --version) step=pip ;; *) step=$5 ;; esac ;; esac
"$(dirname "$0")/hook" "$step"
[ "$1 $2" = "-m pip" ] || [ "$1 $2" = "-m venv" ] || { echo "fake python3: $*" >&2; exit 2; }
if [ "$2" = venv ]; then
	mkdir -p "${!#}/bin"
	: >"${!#}/pyvenv.cfg"
	exit 0
fi
[ "$3" != --version ] || exit 0
[ "$3" = --python ] || { echo "fake pip: $*" >&2; exit 2; }
venv=$(dirname "$(dirname "$4")")
case "$5" in
install)
	echo "${*:5}" >>"$FAKE_LOG"
	case "${!#}" in
	*/requirements.txt)
		printf '#!/bin/sh\n"%s" nxpimage\necho "nxpimage, version %s"\nexit %s\n' \
			"$(dirname "$0")/hook" "$FAKE_PIN" "$FAKE_NXP_RC" >"$venv/bin/nxpimage"
		chmod +x "$venv/bin/nxpimage"
		;;
	esac
	;;
check)
	if [ -n "$FAKE_CHECK_RC" ]; then
		[ -z "$FAKE_CHECK" ] || printf '%s\n' "$FAKE_CHECK"
		exit "$FAKE_CHECK_RC"
	fi
	[ -n "$FAKE_CHECK" ] || { echo "No broken requirements found."; exit 0; }
	printf '%s\n' "$FAKE_CHECK"
	exit 1
	;;
*) echo "fake pip: $*" >&2; exit 2 ;;
esac
EOF
chmod +x "$bin/python3" "$bin/hook" "$bin/flock"

run() { # run NAME CHECK-OUTPUT [CHECK-STATUS [NXPIMAGE-STATUS [NXPIMAGE-VERSION]]]: build a venv named NAME with pip check printing CHECK-OUTPUT
	venv="$work/venv-$1"
	log="$work/${1//\//-}.log"
	: >"$log"
	out=$(PATH="${run_path:-$bin:$PATH}" SPSDK_VENV="$venv" FAKE_KEPT="$kept" FAKE_LOG="$log" FAKE_PIN="${5:-$pin}" FAKE_CHECK="$2" \
		FAKE_CHECK_RC="${3:-}" FAKE_NXP_RC="${4:-0}" bash "$script" 2>&1)
	rc=$?
}
expect_ok() {
	if [ "$rc" != 0 ] || [ "$out" != "$(realpath -m "$venv")" ]; then
		bad "$1: rc=$rc out=$out"
	elif [ ! -x "$venv/bin/nxpimage" ]; then
		bad "$1: the venv was not kept"
	else
		ok "$1"
	fi
}
expect_fail() { # expect_fail NAME WORD: rc 1, output names WORD, venv removed
	if [ "$rc" != 1 ]; then
		bad "$1: rc=$rc want 1: $out"
	elif [[ $out != *"$2"* ]]; then
		bad "$1: output lacks '$2': $out"
	elif [ -e "$venv" ]; then
		bad "$1: the failed venv was left at $venv"
	else
		ok "$1"
	fi
}
expect_refused() { # expect_refused NAME WORD FILE: rc 1, output names WORD, FILE is kept and pip installed nothing
	if [ "$rc" != 1 ]; then
		bad "$1: rc=$rc want 1: $out"
	elif [[ $out != *"$2"* ]]; then
		bad "$1: output lacks '$2': $out"
	elif [ ! -e "$3" ]; then
		bad "$1: $3 was removed"
	elif [ -s "$log" ]; then
		bad "$1: pip installed into $venv"
	else
		ok "$1"
	fi
}

cap_crypto="spsdk $pin has requirement cryptography<50,>=48.0.1, but you have cryptography 50.0.2."
cap_filelock="spsdk $pin has requirement filelock<4,>=3, but you have filelock 4.2.12."

run clean ""
expect_ok "a clean pip check keeps the venv"
reqline=""
while IFS= read -r l; do
	case "$l" in *requirements.txt) [[ $l == */build-requirements.txt ]] || reqline=$l ;; esac
done <"$log"
if [[ $reqline == *--no-deps* && $reqline == *--require-hashes* ]]; then
	ok "the lock installs as listed (--no-deps) with --require-hashes"
else
	bad "the lock's install line lacks --no-deps or --require-hashes: '$reqline'"
fi

if [ -f "$venv/.spsdk-venv-complete" ] && [ ! -e "$log.marked" ]; then
	ok "a build writes the marker after every check"
else
	bad "a build writes the marker after every check: marker $(ls "$venv/.spsdk-venv-complete" 2>&1), there before: $(cat "$log.marked" 2>&1)"
fi
run clean ""
expect_ok "a finished venv passes again"
if [ -s "$log" ]; then bad "a finished venv is not built again: $(cat "$log")"; else ok "a finished venv is not built again"; fi

run overrides "$cap_crypto"$'\n'"$cap_filelock"
expect_ok "SPSDK's caps on cryptography and filelock are the overrides the lock makes"

run missing "$cap_crypto"$'\n'"spsdk $pin requires zipp, which is not installed."
expect_fail "a dependency the lock lacks fails and is named" "zipp, which is not installed"

run othercap "spsdk $pin has requirement platformdirs<5,>=3.9.1, but you have platformdirs 5.0.0."
expect_fail "a cap on a package the lock does not override fails" "platformdirs"

run otherpkg "bincopy 20.1.1 has requirement cryptography<40, but you have cryptography 50.0.2."
expect_fail "a cap another package sets on cryptography fails" "bincopy"

run otherpin "spsdk 3.16.0 has requirement filelock<4,>=3, but you have filelock 4.2.12."
expect_fail "a cap from another SPSDK version fails" "spsdk 3.16.0"

# pip check's own status: 0 is clean, 1 lists broken requirements; anything
# else, or a 1 naming nothing, means pip check did not finish.
run killed "" 137
expect_fail "pip check killed before it reports fails" "exited 137: no output"

run silent "" 1
expect_fail "pip check exiting 1 with no output fails" "without naming a broken requirement"

run status2 "$cap_crypto" 2
expect_fail "an allowed finding under an unexpected status fails" "exited 2"

run mixed "$cap_filelock"$'\n'"spsdk $pin has requirement click<9, but you have click 9.1.0." 1
expect_fail "an allowed finding plus a disallowed line under status 1 fails" "click"

run cleanone "No broken requirements found." 1
expect_fail "a clean report under status 1 fails" "exited 1: No broken requirements found."

run capsone "$cap_crypto" 1
expect_ok "an allowed finding under status 1 keeps the venv"

run nxpfail "" "" 3
expect_fail "nxpimage --version exiting nonzero fails and removes the fresh venv" "exited 3"

run nxpother "" "" 0 3.14.0
expect_fail "nxpimage reporting another version fails and removes the fresh venv" "reports 'nxpimage, version 3.14.0'"

# A finished venv is only checked: a wrong nxpimage is named and the venv stays.
existing() { # existing NAME VERSION STATUS: a finished venv whose nxpimage reports VERSION and exits STATUS
	mkdir -p "$work/venv-$1/bin"
	printf '#!/bin/sh\necho "nxpimage, version %s"\nexit %s\n' "$2" "$3" >"$work/venv-$1/bin/nxpimage"
	chmod +x "$work/venv-$1/bin/nxpimage"
	: >"$work/venv-$1/pyvenv.cfg"
	: >"$work/venv-$1/.spsdk-venv-complete"
}
unfinished() { # unfinished NAME: a venv with a working nxpimage and no marker
	existing "$1" "$pin" 0
	rm -f "${work:?}/venv-$1/.spsdk-venv-complete"
}
existing oldfail "$pin" 4
run oldfail ""
expect_refused "an existing venv whose nxpimage exits nonzero is refused and kept" "exited 4" "$venv/bin/nxpimage"
existing oldother 3.14.0 0
run oldother ""
expect_refused "an existing venv with another SPSDK version is refused and kept" \
	"reports 'nxpimage, version 3.14.0'" "$venv/bin/nxpimage"

# A venv without the marker is not finished: it is removed and built again.
unfinished stopped
: >"$work/venv-stopped/left"
run stopped ""
expect_ok "a venv with nxpimage and no marker is built again"
if [ -s "$log" ] && [ ! -e "$venv/left" ] && [ -f "$venv/.spsdk-venv-complete" ]; then
	ok "the rebuild starts from an empty directory and writes the marker"
else
	bad "the rebuild starts from an empty directory and writes the marker: $(ls -A "$venv") log: $(cat "$log")"
fi
unfinished stopfail
run stopfail "" 137
expect_fail "a failed rebuild leaves no venv" "exited 137"
unfinished notvenv
rm -f "${work:?}/venv-notvenv/pyvenv.cfg"
run notvenv ""
expect_refused "a directory with nxpimage that is no Python venv is refused and kept" "is no Python venv" "$venv/bin/nxpimage"

# A directory that is no venv is refused and left as it is.
mkdir "$work/venv-foreign"
: >"$work/venv-foreign/keep"
run foreign ""
expect_refused "a directory that holds something else is refused and kept" "exists but holds no nxpimage" "$venv/keep"
if [ "$(id -u)" = 0 ]; then
	echo "skip: a directory that cannot be listed (root lists every directory)"
else
	mkdir "$work/venv-unlisted"
	: >"$work/venv-unlisted/keep"
	chmod 000 "$work/venv-unlisted"
	run unlisted ""
	chmod 700 "$work/venv-unlisted"
	expect_refused "a directory that cannot be listed is refused and kept" "cannot list $venv" "$venv/keep"
fi

# Two callers of one venv. The first stops at a step with the lock held; the
# second starts then, and its first event says whether it waits for the lock.
caller() { # caller NAME [GATE [CHECK-STATUS]]: one background caller; its last event is "NAME ended"
	(
		rc=0
		PATH="$bin:$PATH" SPSDK_VENV="$venv" FAKE_KEPT="$kept" FAKE_LOG="$log" FAKE_PIN=$pin FAKE_CHECK="" \
			FAKE_CHECK_RC="${3:-}" FAKE_NXP_RC=0 CALLER="$1" GATE="${2:-}" EVENTS="$events" GO="$go" \
			bash "$script" >"$case_dir/$1.out" 2>"$case_dir/$1.err" || rc=$?
		echo "$rc" >"$case_dir/$1.rc"
		echo "$1 ended" >"$events"
	) &
}
event() { # event WANT...: the next events are WANT, in this order
	local want got
	for want in "$@"; do
		read -r got <&7
		[ "$got" = "$want" ] || { why="${why:+$why; }event '$got', want '$want'"; return 1; }
	done
}
pair() { # pair NAME GATE FIRST-STATUS FIRST-RC INSTALLS: two callers, the first held at GATE
	local n f build_installs=0 closure_installs=0
	case_dir="$work/pair-$1"
	venv="$case_dir/venv"
	log="$case_dir/log"
	events="$case_dir/events"
	go="$case_dir/go"
	why=
	mkdir "$case_dir"
	: >"$log"
	mkfifo "$events" "$go"
	# Read-write, so that no writer or reader waits for the other end.
	exec 7<>"$events" 8<>"$go"
	caller first "$2" "$3"
	if event "first locked" "first at $2"; then
		caller second
		event "second waits"
	fi
	echo go >&8
	wait
	exec 7>&- 8>&-
	[ -n "$why" ] || {
		[ "$(cat "$case_dir/first.rc")" = "$4" ] || why="first: rc=$(cat "$case_dir/first.rc") want $4: $(cat "$case_dir/first.err")"
		[ "$(cat "$case_dir/second.rc")" = 0 ] || why="$why second: $(cat "$case_dir/second.err")"
		for n in first second; do
			[ "$n$4" != first1 ] || continue
			[ "$(cat "$case_dir/$n.out")" = "$(realpath -m "$venv")" ] || why="$why $n printed: $(cat "$case_dir/$n.out")"
		done
		while IFS= read -r f; do
			case "$f" in */build-requirements.txt) build_installs=$((build_installs + 1)) ;; */requirements.txt) closure_installs=$((closure_installs + 1)) ;; esac
		done <"$log"
		[ "$build_installs $closure_installs" = "$5 $5" ] || why="$why installs: $build_installs and $closure_installs, want $5 of each lock file"
		[ -x "$venv/bin/nxpimage" ] || why="$why no venv is left"
		[ -f "$venv.lock" ] || why="$why the lock file is gone"
	}
}
pair_ok() { if [ -z "$why" ]; then ok "$1"; else bad "$1: $why"; fi; }
pair empty venv "" 0 1
pair_ok "two callers on an empty path give one build and the same path"
pair unproven check "" 0 1
pair_ok "a caller waits while nxpimage is there and pip check has not ended"
pair version nxpimage "" 0 1
pair_ok "a caller waits until the version check of the builder has ended"
pair failed check 137 1 2
pair_ok "after a failed build the waiting caller builds"

# A directory in the place of the lock file: no user can open it.
mkdir "$work/venv-nolock.lock"
run nolock ""
expect_refused "a build whose lock file cannot be opened is refused" "cannot open the lock file $venv.lock" "$venv.lock"
unfinished nolock
run nolock ""
expect_refused "an unfinished venv whose lock file cannot be opened is refused and kept" "cannot open the lock file" "$venv/bin/nxpimage"
existing nolock "$pin" 0
run nolock ""
expect_ok "a finished venv whose lock file cannot be opened passes"

# A PATH with the tools of the script but without flock.
run_path="$work/noflock"
mkdir "$run_path"
for tool in bash env cat sha256sum realpath dirname ls mkdir rm readlink; do
	ln -s "$(command -v "$tool")" "$run_path/$tool"
done
printf '#!/usr/bin/env bash\nexec "%s" "$@"\n' "$bin/python3" >"$run_path/python3"
chmod +x "$run_path/python3"
run noflock ""
expect_refused "a build without flock is refused" "flock is not available" "$work"
existing noflock "$pin" 0
run noflock ""
expect_ok "a finished venv passes without flock"
run_path=

if [ -s "$kept" ]; then
	bad "the lock file is open in: $(sort -u "$kept" | tr '\n' ' ')"
else
	ok "python3, pip and nxpimage run without the lock file open"
fi

# The script refuses a venv inside its own clone; the clone here is a scratch copy.
clone="$work/venv-clone"
mkdir -p "$clone/scripts"
cp -R "$ROOT/scripts/ahab" "$clone/scripts/ahab"
script="$clone/scripts/ahab/spsdk-venv.sh"
run clone/inside ""
expect_refused "a venv inside the clone is refused" "is inside the clone" "$script"
if [ -e "$venv" ]; then
	bad "a refused venv inside the clone is not created: $venv exists"
else
	ok "a refused venv inside the clone is not created"
fi

[ "$fails" -eq 0 ] || {
	echo "$fails failure(s)"
	exit 1
}
echo "all passed"

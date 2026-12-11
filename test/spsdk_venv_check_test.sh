#!/usr/bin/env bash
# scripts/ahab/spsdk-venv.sh installs the lock as listed (--no-deps) and then
# trusts pip check only for SPSDK's caps on the packages the lock overrides
# (cryptography, filelock). Every other pip check finding (a dependency the
# lock lacks, a cap on another package) fails the build and removes the venv.
# Runs against a stand-in python3 on PATH: no network, no pip, no SPSDK.
set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
script="$ROOT/scripts/ahab/spsdk-venv.sh"
pin=3.14.1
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
# set). The nxpimage it leaves exits $FAKE_NXP_RC.
bin="$work/bin"
mkdir -p "$bin"
cat >"$bin/python3" <<'EOF'
#!/usr/bin/env bash
set -eu
[ "$1 $2" = "-m pip" ] || [ "$1 $2" = "-m venv" ] || { echo "fake python3: $*" >&2; exit 2; }
if [ "$2" = venv ]; then
	mkdir -p "${!#}/bin"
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
		printf '#!/bin/sh\necho "nxpimage, version %s"\nexit %s\n' "$FAKE_PIN" "$FAKE_NXP_RC" >"$venv/bin/nxpimage"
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
chmod +x "$bin/python3"

run() { # run NAME CHECK-OUTPUT [CHECK-STATUS [NXPIMAGE-STATUS]]: build a venv named NAME with pip check printing CHECK-OUTPUT
	venv="$work/venv-$1"
	log="$work/$1.log"
	: >"$log"
	out=$(PATH="$bin:$PATH" SPSDK_VENV="$venv" FAKE_LOG="$log" FAKE_PIN="$pin" FAKE_CHECK="$2" \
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

run overrides "$cap_crypto"$'\n'"$cap_filelock"
expect_ok "SPSDK's caps on cryptography and filelock are the overrides the lock makes"

run missing "$cap_crypto"$'\n'"spsdk $pin requires zipp, which is not installed."
expect_fail "a dependency the lock lacks fails and is named" "zipp, which is not installed"

run othercap "spsdk $pin has requirement platformdirs<5,>=3.9.1, but you have platformdirs 5.0.0."
expect_fail "a cap on a package the lock does not override fails" "platformdirs"

run otherpkg "bincopy 20.1.1 has requirement cryptography<40, but you have cryptography 50.0.2."
expect_fail "a cap another package sets on cryptography fails" "bincopy"

run otherpin "spsdk 3.15.0 has requirement filelock<4,>=3, but you have filelock 4.2.12."
expect_fail "a cap from another SPSDK version fails" "spsdk 3.15.0"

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

[ "$fails" -eq 0 ] || {
	echo "$fails failure(s)"
	exit 1
}
echo "all passed"

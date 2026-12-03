#!/usr/bin/env bash
# scripts/ahab/spsdk-venv.sh installs the lock as listed (--no-deps) and then
# trusts pip check only for SPSDK's caps on the packages the lock overrides
# (cryptography, filelock). Every other pip check finding (a dependency the
# lock lacks, a cap on another package) fails the build and removes the venv.
# Runs against a stand-in python3 on PATH: no network, no pip, no SPSDK.
set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
script="$ROOT/scripts/ahab/spsdk-venv.sh"
pin=3.14.0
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
# $FAKE_CHECK, exits 1 when it holds anything).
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
		printf '#!/bin/sh\necho "nxpimage, version %s"\n' "$FAKE_PIN" >"$venv/bin/nxpimage"
		chmod +x "$venv/bin/nxpimage"
		;;
	esac
	;;
check)
	[ -n "$FAKE_CHECK" ] || { echo "No broken requirements found."; exit 0; }
	printf '%s\n' "$FAKE_CHECK"
	exit 1
	;;
*) echo "fake pip: $*" >&2; exit 2 ;;
esac
EOF
chmod +x "$bin/python3"

run() { # run NAME CHECK-OUTPUT: build a venv named NAME with pip check printing CHECK-OUTPUT
	venv="$work/venv-$1"
	log="$work/$1.log"
	: >"$log"
	out=$(PATH="$bin:$PATH" SPSDK_VENV="$venv" FAKE_LOG="$log" FAKE_PIN="$pin" FAKE_CHECK="$2" \
		bash "$script" 2>&1)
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

[ "$fails" -eq 0 ] || {
	echo "$fails failure(s)"
	exit 1
}
echo "all passed"

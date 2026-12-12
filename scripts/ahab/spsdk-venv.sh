#!/usr/bin/env bash
# spsdk-venv.sh prints the path of a venv holding the pinned SPSDK (SPSDK_VENV, default under the user cache), creating it with hash-checked installs; an existing venv is only checked.
set -euo pipefail

SPSDK_PIN=3.14.1
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
root=$(cd "$here/../.." && pwd -P)
req="$here/requirements.txt"
breq="$here/build-requirements.txt"

die() {
	echo "spsdk-venv: $*" >&2
	exit 1
}

if [ -z "${SPSDK_VENV:-}" ]; then
	sum=$(cat "$breq" "$req" | sha256sum)
	SPSDK_VENV="${XDG_CACHE_HOME:-$HOME/.cache}/trusted-imx95/spsdk-$SPSDK_PIN-${sum:0:12}"
fi
venv=$(realpath -m "$SPSDK_VENV")
case "$venv/" in "$root"/*) die "SPSDK_VENV=$SPSDK_VENV is inside the clone; it must live outside it" ;; esac

if [ ! -x "$venv/bin/nxpimage" ]; then
	if [ -e "$venv" ]; then
		entries=$(ls -A "$venv") || die "cannot list $venv; remove it or point SPSDK_VENV elsewhere"
		[ -z "$entries" ] ||
			die "$venv exists but holds no nxpimage; remove it or point SPSDK_VENV elsewhere"
	fi
	python3 -m pip --version >/dev/null 2>&1 || die "python3 -m pip is not available; it installs the pinned closure"
	mkdir -p "$venv"
	trap 'rm -rf "$venv"' EXIT
	python3 -m venv --without-pip "$venv"
	pip=(python3 -m pip --python "$venv/bin/python" install --quiet --no-cache-dir
		--disable-pip-version-check --require-hashes)
	"${pip[@]}" -r "$breq" >&2
	# The lock is the whole closure, so pip installs it as listed (--no-deps)
	# and does not resolve: SPSDK caps cryptography and filelock below the
	# releases that fix known vulnerabilities, and the lock overrides those
	# two caps (requirements.txt). pip check then proves the closure: it exits
	# 0 on a clean closure and 1 when it lists broken requirements, and its
	# only finding may be SPSDK's cap on one of the overridden packages. Any
	# other status, or a 1 that names no finding, means pip check did not
	# finish, so the closure is unproven and the venv goes.
	"${pip[@]}" --no-deps --no-build-isolation -r "$req" >&2
	st=0
	check=$(python3 -m pip --python "$venv/bin/python" check --disable-pip-version-check 2>&1) || st=$?
	case "$st" in
	0 | 1) ;;
	*) die "pip check on $venv exited $st: ${check:-no output}" ;;
	esac
	found=0
	while IFS= read -r line; do
		case "$line" in
		"") ;;
		"No broken requirements found.")
			[ "$st" = 0 ] || die "pip check on $venv exited $st: $line"
			;;
		"spsdk $SPSDK_PIN has requirement cryptography"[\<\>=!]*", but you have cryptography "*) found=1 ;;
		"spsdk $SPSDK_PIN has requirement filelock"[\<\>=!]*", but you have filelock "*) found=1 ;;
		*) die "pip check on $venv: $line" ;;
		esac
	done <<<"$check"
	[ "$st" = 0 ] || [ "$found" = 1 ] ||
		die "pip check on $venv exited $st without naming a broken requirement"
fi

# stdout only: SPSDK logs cache warnings to stderr on a first run. A venv
# built above is still removed on exit until nxpimage reports the pin.
got=$("$venv/bin/nxpimage" --version 2>/dev/null) ||
	die "$venv/bin/nxpimage --version exited $?; the pin is SPSDK $SPSDK_PIN ($req)"
[ "$got" = "nxpimage, version $SPSDK_PIN" ] ||
	die "$venv/bin/nxpimage reports '$got'; the pin is SPSDK $SPSDK_PIN ($req)"
trap - EXIT
echo "$venv"

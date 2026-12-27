#!/usr/bin/env bash
# spsdk-venv.sh prints the path of a venv holding the pinned SPSDK (SPSDK_VENV, default under the user cache), creating it with hash-checked installs; a finished venv is only checked, an unfinished one is built again. Callers take turns through the lock file <venv>.lock.
set -euo pipefail

SPSDK_PIN=3.15.0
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

# pip writes nxpimage before the closure is proven, so the lock is held until this script ends.
# Every python3 and nxpimage below runs with descriptor 9 closed, so none can keep the lock.
lock="$venv.lock"
unlocked=
if ! command -v flock >/dev/null; then
	unlocked="flock is not available; building $venv needs it"
elif { mkdir -p "$(dirname "$venv")" && exec 9>>"$lock"; } 2>/dev/null; then
	flock -x 9 || die "cannot lock $lock"
else
	unlocked="cannot open the lock file $lock"
fi

# The marker is written last, so a venv without it is not finished.
marker="$venv/.spsdk-venv-complete"
if [ ! -x "$venv/bin/nxpimage" ] || [ ! -f "$marker" ]; then
	[ -z "$unlocked" ] || die "$unlocked"
	if [ -e "$venv" ]; then
		entries=$(ls -A "$venv") || die "cannot list $venv; remove it or point SPSDK_VENV elsewhere"
		if [ -n "$entries" ]; then
			[ -x "$venv/bin/nxpimage" ] ||
				die "$venv exists but holds no nxpimage; remove it or point SPSDK_VENV elsewhere"
			[ -f "$venv/pyvenv.cfg" ] ||
				die "$venv has no ${marker##*/} and is no Python venv; remove it or point SPSDK_VENV elsewhere"
		fi
	fi
	python3 -m pip --version >/dev/null 2>&1 9>&- || die "python3 -m pip is not available; it installs the pinned closure"
	rm -f "${marker:?}"
	rm -rf "${venv:?}" || die "cannot remove the unfinished $venv"
	mkdir -p "$venv"
	trap 'rm -rf "$venv"' EXIT
	python3 -m venv --without-pip "$venv" 9>&-
	pip=(python3 -m pip --python "$venv/bin/python" install --quiet --no-cache-dir
		--disable-pip-version-check --require-hashes)
	"${pip[@]}" -r "$breq" >&2 9>&-
	# The lock is the whole closure, so pip installs it as listed (--no-deps)
	# and does not resolve: SPSDK caps cryptography and filelock below the
	# releases that fix known vulnerabilities, and the lock overrides those
	# two caps (requirements.txt). pip check then proves the closure: it exits
	# 0 on a clean closure and 1 when it lists broken requirements, and its
	# only finding may be SPSDK's cap on one of the overridden packages. Any
	# other status, or a 1 that names no finding, means pip check did not
	# finish, so the closure is unproven and the venv goes.
	"${pip[@]}" --no-deps --no-build-isolation -r "$req" >&2 9>&-
	st=0
	check=$(python3 -m pip --python "$venv/bin/python" check --disable-pip-version-check 2>&1 9>&-) || st=$?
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
got=$("$venv/bin/nxpimage" --version 2>/dev/null 9>&-) ||
	die "$venv/bin/nxpimage --version exited $?; the pin is SPSDK $SPSDK_PIN ($req)"
[ "$got" = "nxpimage, version $SPSDK_PIN" ] ||
	die "$venv/bin/nxpimage reports '$got'; the pin is SPSDK $SPSDK_PIN ($req)"
[ -f "$marker" ] || : >"${marker:?}"
trap - EXIT
echo "$venv"

#!/usr/bin/env bash
# make-clean.sh: removes the build output a make target can make again, from a fixed list under this repository; takes no argument.
# Every path is checked before the first one is removed: a symbolic link in a
# path, or a file git tracks under it, stops the run with nothing removed.
set -euo pipefail

die() {
	echo "clean: $*" >&2
	exit 1
}

[ "$#" -eq 0 ] || die "takes no argument"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
cd "$root"

# The default output directory of a make target, one per line.
remove=(
	out/system-manager           # make system-manager
	.secure-world/out            # make secure-world
	.ele-lib/out                 # make ele-lib
	.platform-image/out          # make platform-image
	.platform-image/out.repro-a  # make platform-image ARGS=--repro
	.platform-image/out.repro-b  # make platform-image ARGS=--repro
	.tools/bin                   # make tools
)
# <path>|<why it stays>
keep=(
	"out/boot-image|can hold an image signed by an external signer"
	"build/xkms|no make target builds it"
	"build/go-xkms|no make target builds it"
	"build/board-rescue|no make target builds it"
)

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
top=$(git rev-parse --show-toplevel 2>/dev/null) || die "git cannot read $root: tracked files are unknown, nothing removed"
[ "$top" = "$root" ] || die "$root is not the top of its git work tree, nothing removed"

# link_in <path>: prints the first part of the path that is a symbolic link.
link_in() {
	local part at=
	local -a parts
	IFS=/ read -r -a parts <<<"$1"
	for part in "${parts[@]}"; do
		at=${at:+$at/}$part
		if [ -L "$at" ]; then
			echo "$at"
			return
		fi
	done
}

refused=0
for p in "${remove[@]}"; do
	link=$(link_in "$p")
	if [ -n "$link" ]; then
		echo "clean: refused $p: $link is a symbolic link" >&2
		refused=1
		continue
	fi
	tracked=$(git ls-files -- "$p") || die "git cannot list the tracked files under $p, nothing removed"
	if [ -n "$tracked" ]; then
		echo "clean: refused $p: git tracks files under it" >&2
		refused=1
	fi
done
[ "$refused" = 0 ] || die "nothing removed"

n=0
for p in "${remove[@]}"; do
	[ -e "$p" ] || continue
	rm -rf -- "$p"
	echo "clean: removed $p"
	n=$((n + 1))
done
for k in "${keep[@]}"; do
	if [ -e "${k%%|*}" ] || [ -L "${k%%|*}" ]; then
		echo "clean: kept ${k%%|*}: ${k#*|}"
	fi
done
[ "$n" -gt 0 ] || echo "clean: nothing to remove"

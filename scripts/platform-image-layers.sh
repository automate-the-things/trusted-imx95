# shellcheck shell=bash
# Sourced by platform-image-parse.sh and platform-image-build.sh (not run on
# its own): the clean-up of the files bitbake generates into the layer
# checkouts, which would otherwise fail the next fetch (a layer with ignored
# files is refused). The caller sets phys (the physical checkout directory)
# and defines die. Each function takes HINT, text the caller appends to its
# refusal message (empty for none).
: "${phys:?platform-image-layers.sh: the caller sets phys}"

# pyshtables_clean HINT: bitbake's generated, git-ignored pyshtables.py is
# removed only when git reports exactly that path as an ignored, untracked file
# of the bitbake checkout; anything else fails closed.
pyshtables_clean() {
	local bb=$phys/sources/bitbake pysh=lib/bb/pysh/pyshtables.py top st
	if [ -e "$bb/$pysh" ] || [ -L "$bb/$pysh" ]; then
		top=$(git -C "$bb" rev-parse --show-toplevel 2>/dev/null || true)
		st=$(git -C "$bb" status --porcelain --ignored --untracked-files=all -- "$pysh" 2>/dev/null || true)
		{ [ "$top" = "$bb" ] && [ "$st" = "!! $pysh" ]; } ||
			die "$bb/$pysh is not an ignored, untracked generated file of the bitbake checkout; not removing it$1"
		rm -f "$bb/$pysh"
	fi
}

# pycache_clean LOCK HINT: the Python byte-code caches bitbake writes into the
# layer checkouts would fail the next fetch too: in every layer checkout LOCK
# names, a file whose path has a __pycache__ component is removed only when git
# reports exactly that path as ignored and untracked. One that git tracks, or
# does not ignore, stops the run with its name before anything is removed;
# other ignored files are kept.
pycache_clean() {
	local lp d st line p bad=() rmv=()
	while IFS= read -r lp; do
		[[ $lp =~ ^sources/[A-Za-z0-9._-]+$ ]] || die "unexpected layer path $lp in $1"
		d=$phys/$lp
		# A missing or non-top-level layer directory is skipped: platform-image-fetch.sh refuses it afterwards.
		[ -d "$d" ] || continue
		[ "$(git -C "$d" rev-parse --show-toplevel 2>/dev/null || true)" = "$d" ] || continue
		st=$(git -C "$d" status --porcelain --ignored --untracked-files=all) || die "cannot read the status of $d"
		while IFS= read -r line; do
			p=${line:3}
			[[ /$p/ == */__pycache__/* ]] || continue
			if [[ ${line:0:3} == '!! ' && $p != \"* && $p != */ ]]; then rmv+=("$d/$p"); else bad+=("$d/$p"); fi
		done <<<"$st"
		st=$(git -C "$d" ls-files -- ':(glob)**/__pycache__/**') || die "cannot list the files of $d"
		while IFS= read -r p; do
			[ -z "$p" ] || bad+=("$d/$p")
		done <<<"$st"
	done < <(sed -n 's/^layer_[A-Za-z0-9_]*_path=//p' "$1")
	[ "${#bad[@]}" -eq 0 ] ||
		die "not an ignored, untracked __pycache__ file of its layer checkout; not removing it: ${bad[*]}$2"
	for p in ${rmv[@]+"${rmv[@]}"}; do
		rm -f -- "$p"
		p=${p%/*}
		while [[ /${p#"$phys"/}/ == */__pycache__/* ]] && rmdir -- "$p" 2>/dev/null; do
			p=${p%/*}
		done
	done
}

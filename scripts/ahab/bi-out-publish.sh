# shellcheck shell=bash
# bi-out-publish.sh: the publish of a boot image set into BI_OUT. Sourced, not
# run, by scripts/ahab/boot-image-sign.sh (make boot-image) and
# scripts/ahab/boot-image.sh (make boot-image-test), so both targets write one
# layout.
#
# The files of a set are published as one set by exactly one rename(2), so a
# reader never sees a partial or mixed set. They live in a version directory,
# BI_OUT/v.XXXXXX, named by the symlink BI_OUT/current: readers read
# BI_OUT/current/. A new BI_OUT is staged beside itself (version directory and
# link) and renamed whole. Into an existing BI_OUT the new version directory is
# written inside BI_OUT, a new link to it is made in it, and that link is renamed
# over BI_OUT/current: the one rename that publishes. Only after it are the old
# version directory and a flat set left by the layout before this one removed;
# a failure to remove them fails the run, with the new set left published. A
# failure before the rename removes the new directory (the EXIT trap) and leaves
# the old set untouched.
# Why a link and not renameat2(RENAME_EXCHANGE) of a staging directory with
# BI_OUT: the exchange needs coreutils 9.5 (mv --exchange), which the BusyBox
# tools CI runs do not have, and a file system that supports it, and it would
# swap out everything else BI_OUT holds (inputs/ from make boot-image-inputs).
# Renaming one link over another is plain POSIX rename(2) on any file system.
#
# The caller defines die (prints its message and exits non-zero) and py (a
# Python 3 interpreter), calls bi_out_cleanup from its EXIT trap, and then:
#   bi_out_stage <BI_OUT>   makes the new version directory, $bi_ver
#   ...                     writes its files into "$bi_ver"
#   bi_out_publish          the one rename, then the removal of the old set

bi_name=  # BI_OUT as given, for messages
bi_out=   # BI_OUT without a trailing slash
bi_stage= # what the EXIT trap removes unless it is the published set
bi_ver=   # the new version directory
bi_old=   # the version directory BI_OUT/current named before

# bi_rename <from> <to>: one rename(2) by the caller's interpreter py; a
# caller that has not set py fails here, before anything moves.
bi_rename() {
	py=${py:?bi-out-publish.sh: py is not set}
	"$py" -I -c 'import os, sys; os.rename(sys.argv[1], sys.argv[2])' "$1" "$2"
}

# bi_out_cleanup: the EXIT trap's part. It removes the staging directory unless
# that is the published set, and decides by what the file system holds, not by
# a variable cleared after the rename: a signal that lands between the rename
# and the clearing would otherwise remove the set BI_OUT/current names.
bi_out_cleanup() {
	[ -n "$bi_stage" ] || return 0
	if [ "$bi_ver" = "$bi_stage" ]; then
		# into an existing BI_OUT: published once current names the version directory
		[ "$(readlink "$bi_out/current" 2>/dev/null)" != "${bi_stage##*/}" ] || return 0
	fi
	# a new BI_OUT: the rename moves the staging directory to BI_OUT, so once
	# published nothing is left under the staging name to remove
	rm -rf "$bi_stage"
}

# bi_out_stage <BI_OUT>: makes the version directory the new set is written to
# ($bi_ver) and records the old one.
bi_out_stage() {
	bi_name=$1
	bi_out=${1%/}
	[ -n "$bi_out" ] || bi_out=/
	bi_old=
	if [ -e "$bi_out" ] || [ -L "$bi_out" ]; then
		[ -d "$bi_out" ] || die "BI_OUT is not a directory: $bi_name"
		if [ -L "$bi_out/current" ]; then
			bi_old=$(readlink "$bi_out/current") || die "cannot read the link $bi_name/current: nothing written"
		elif [ -e "$bi_out/current" ]; then
			die "$bi_name/current is not a symlink: nothing written"
		fi
		bi_stage=$(mktemp -d "$bi_out/v.XXXXXX") || die "cannot make a version directory in $bi_name: nothing written"
		bi_ver=$bi_stage
	else
		mkdir -p "$(dirname -- "$bi_out")" || die "cannot make the parent of $bi_name: nothing written"
		bi_stage=$(mktemp -d "$bi_out.tmp.XXXXXX") || die "cannot make a staging directory beside $bi_name: nothing written"
		bi_ver=$(mktemp -d "$bi_stage/v.XXXXXX") || die "cannot make a version directory beside $bi_name: nothing written"
	fi
}

# bi_out_publish: publishes $bi_ver by one rename, then removes the old version
# directory and a flat set (the files of a set written straight into BI_OUT by
# the layout before this one). A failed removal fails the run; the new set stays
# published.
bi_out_publish() {
	local f flat=
	if [ "$bi_ver" = "$bi_stage" ]; then
		ln -s "${bi_ver##*/}" "$bi_ver/.current" || die "cannot make the new link: nothing written to $bi_name"
		bi_rename "$bi_ver/.current" "$bi_out/current" || die "cannot rename the new link over $bi_name/current: nothing written"
		# published: only now does the old set go
		case "$bi_old" in
		*/* | '') ;;
		v.*) rm -rf "${bi_out:?}/$bi_old" || die "published $bi_name/current, but cannot remove the old set $bi_name/$bi_old" ;;
		esac
		for f in boot-image.bin record.txt; do
			if [ -f "$bi_out/$f" ] && [ ! -L "$bi_out/$f" ]; then flat=1; fi
		done
		if [ -n "$flat" ]; then
			rm -f "$bi_out/boot-image.bin" "$bi_out/srk-table-hash.txt" "$bi_out/inputs.txt" "$bi_out/record.txt" "$bi_out/SHA256SUMS" ||
				die "published $bi_name/current, but cannot remove the old flat set in $bi_name"
		fi
	else
		ln -s "${bi_ver##*/}" "$bi_stage/current" || die "cannot make the link: nothing written to $bi_name"
		bi_rename "$bi_stage" "$bi_out" || die "cannot rename the staging directory to $bi_name: nothing written"
	fi
	bi_stage=
}

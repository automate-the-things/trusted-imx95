#!/bin/sh
# secure-world-board-capture.sh: step (c)'s capture of a booted board, read
# only (docs/secure-world/board-check.md). Runs on the board with the tools of
# a stock BSP image (POSIX sh, mkdir, cp, ls, tar, rm, dmesg; with --ta also
# pkcs11-tool and tpm2-tools). It copies the kernel log, /proc/cmdline,
# /proc/config.gz, /sys/firmware/fdt and /sys/firmware/devicetree/base and
# lists /dev/tee0, /dev/teepriv0 and /dev/tpmrm0 into one working directory on
# tmpfs, writes that directory as one tar stream to standard output and
# removes it. procfs files report no size, so they are copied, never archived
# in place. Nothing is written anywhere else.
#
# By default it opens no session with a trusted application. --ta adds
# 'pkcs11-tool --list-slots' and two TPM reads (random bytes, a capability
# read); a first session can create objects in secure storage, so --ta is
# refused unless the booted build's build-info.txt (--build-info) records
# 'ftpm-nv: reefs' (an image with secure storage on RPMB, an unreadable file or
# one without the line is refused) and tee-supplicant's storage directory is
# on tmpfs. It never runs xtest, a token initialisation, or a TPM command that
# defines or writes.
#
# usage: secure-world-board-capture.sh [--root DIR] [--work DIR] [--ta]
#            [--tee-storage DIR] [--build-info FILE] > capture.tar
#   --root DIR         the root the read paths and the mount table
#                      (DIR/proc/mounts) are read under (default /)
#   --work DIR         where the working directory is made; must be on tmpfs
#                      (default /run)
#   --ta               add the trusted-application reads
#   --tee-storage DIR  tee-supplicant's storage directory (default /data/tee)
#   --build-info FILE  the booted build's build-info.txt, read under --root;
#                      --ta needs it (no default)
# Exit 0 on a capture, 1 when tar fails (the stream may be incomplete), 2 on a
# usage error, a refusal or a working directory it cannot make (no tar stream
# then) and on an INT or TERM signal.
set -u

usage() {
	echo "usage: secure-world-board-capture.sh [--root DIR] [--work DIR] [--ta] [--tee-storage DIR] [--build-info FILE] > capture.tar" >&2
	exit 2
}
refuse() {
	echo "secure-world-board-capture: $*" >&2
	exit 2
}

root=/
work_parent=/run
ta=
storage=/data/tee
build_info=
while [ $# -gt 0 ]; do
	case "$1" in
	--root)
		[ $# -ge 2 ] || usage
		root=$2
		shift 2
		;;
	--work)
		[ $# -ge 2 ] || usage
		work_parent=$2
		shift 2
		;;
	--tee-storage)
		[ $# -ge 2 ] || usage
		storage=$2
		shift 2
		;;
	--build-info)
		[ $# -ge 2 ] || usage
		build_info=$2
		shift 2
		;;
	--ta)
		ta=1
		shift
		;;
	*) usage ;;
	esac
done

# R prefixes every read path: empty for the board's own root.
R=${root%/}
mounts="$R/proc/mounts"
[ -r "$mounts" ] || refuse "cannot read $mounts"
[ -t 1 ] && refuse "standard output is a terminal; redirect the tar stream to a file"

# fstype <dir>: the file system type of the mount holding <dir>, from the
# longest mount point of the mount table that is a prefix of its real path.
fstype() {
	dir=$(cd "$1" 2>/dev/null && pwd -P) || return 1
	best='' type=''
	while read -r _dev point fs _rest; do
		case "$dir/" in
		"${point%/}/"*)
			if [ ${#point} -ge ${#best} ]; then
				best=$point
				type=$fs
			fi
			;;
		esac
	done <"$mounts"
	[ -n "$type" ] || return 1
	echo "$type"
}

[ "$(fstype "$work_parent")" = tmpfs ] ||
	refuse "the working directory's parent $work_parent is not on tmpfs (or does not exist)"
if [ -n "$ta" ]; then
	# With the fTPM NV store on RPMB, secure storage is RPMB: a first session
	# could program its key or write objects there, so --ta needs a build that
	# records the REE FS. Fail closed on anything else.
	[ -n "$build_info" ] ||
		refuse "--ta needs --build-info FILE, the booted build's build-info.txt (its ftpm-nv: line must be reefs)"
	bi="$R$build_info"
	if [ ! -f "$bi" ] || [ ! -r "$bi" ]; then
		refuse "--ta: cannot read $bi"
	fi
	nv=''
	while read -r key value _rest; do
		[ "$key" = "ftpm-nv:" ] && nv=$value
	done <"$bi"
	case "$nv" in
	reefs) ;;
	rpmb) refuse "--ta: $bi records ftpm-nv: rpmb; secure storage is RPMB, so a session is not read only" ;;
	'') refuse "--ta: $bi has no ftpm-nv: line" ;;
	*) refuse "--ta: $bi records ftpm-nv: $nv, not reefs" ;;
	esac
	[ "$(fstype "$storage")" = tmpfs ] ||
		refuse "--ta: tee-supplicant's storage directory $storage is not on tmpfs (or does not exist); a first session can create objects in secure storage"
fi

work="$work_parent/secure-world-capture.$$"
mkdir -m 700 "$work" || refuse "cannot make $work"
trap 'rm -rf "$work"' EXIT
trap 'exit 2' INT TERM
out="$work/secure-world-capture"
mkdir "$out" || exit 2

copy() {
	if [ -e "$1" ]; then
		cp -R "$1" "$out/$2" || echo "secure-world-board-capture: could not copy $1" >&2
	else
		echo "secure-world-board-capture: $1 is absent" >&2
	fi
}

dmesg >"$out/dmesg.txt" 2>&1 || echo "secure-world-board-capture: dmesg failed" >&2
copy "$R/proc/cmdline" cmdline
copy "$R/proc/config.gz" config.gz
copy "$R/sys/firmware/fdt" fdt
copy "$R/sys/firmware/devicetree/base" devicetree

# step <command...>: the command after a '$ ' prompt line, its output, and an
# 'exit status: <n>' line, appended to the runtime transcript.
step() {
	echo "\$ $*"
	"$@" 2>&1
	echo "exit status: $?"
}
{
	step ls -l "$R/dev/tee0" "$R/dev/teepriv0" "$R/dev/tpmrm0"
	if [ -n "$ta" ]; then
		step pkcs11-tool --module "$R/usr/lib/libckteec.so.0" --list-slots
		step tpm2_getrandom -T "device:$R/dev/tpmrm0" --hex 16
		step tpm2_getcap -T "device:$R/dev/tpmrm0" properties-fixed
	fi
} >"$out/runtime.txt"

tar -C "$work" -cf - secure-world-capture || exit 1

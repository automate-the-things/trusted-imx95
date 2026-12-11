#!/usr/bin/env bash
# Board side of the IMA capture (#284, slice 3 of docs/plans/284.md). It reads
# the board's IMA state over ssh into a capture directory on this host, the
# files of the table in ima.md ("Checking a capture"), for
# scripts/ima-capture-check.py to judge (make ima-capture-check).
#
#   IMA_TARGET_HOST      ssh destination of a booted image, as root (required,
#                        no default; refused when empty, an option or spaced)
#   IMA_CAPTURE          the capture directory: new, or existing and empty
#   IMA_TARGET_SSH_OPTS  extra ssh options (for example "-i key -p 2222")
#
# Every remote step is POSIX sh fed to `sh -s` on standard input: the image
# has no bash. Each file is one ssh call, so a step that fails leaves out its
# own file only; the script then names it and exits 1. Every step only reads,
# except one, in RAM: the edited run copies one small program from the root to
# a tmpfs mount that permits exec, appends one byte, runs it, records its path,
# sha256 and exit status in edited-run and removes the copy. With no such tmpfs
# it writes no edited-run. Nothing is written to eMMC, RPMB or any persistent
# store, nothing is remounted and no service is restarted.
#
# The lists are read after the edited run, so they hold it: the count, the
# ASCII list, the binary list and the count again, up to TRIES times until the
# two counts agree (the list grows while it is read).
set -u

PROG=ima-capture
SEC=/sys/kernel/security/ima
TRIES=5

die() {
	echo "$PROG: $*" >&2
	exit 2
}

host=${IMA_TARGET_HOST:-}
case $host in
'' | -* | *[[:space:]]*) die "set IMA_TARGET_HOST to the ssh destination of a booted image (not an option, no spaces)" ;;
esac
cap=${IMA_CAPTURE:-}
[ -n "$cap" ] || die "set IMA_CAPTURE to a new or empty directory"
if [ -e "$cap" ] || [ -L "$cap" ]; then
	if ! [ -d "$cap" ] || [ -L "$cap" ]; then die "IMA_CAPTURE=$cap is not a directory"; fi
	[ -z "$(ls -A "$cap")" ] || die "IMA_CAPTURE=$cap is not empty: a capture is never mixed with an older one"
else
	mkdir -p "$cap" || die "cannot create IMA_CAPTURE=$cap"
fi
sshopts=()
if [ -n "${IMA_TARGET_SSH_OPTS:-}" ]; then read -r -a sshopts <<<"$IMA_TARGET_SSH_OPTS"; fi

# rssh SCRIPT: run SCRIPT in `sh -s` on the target; its output on stdout, its
# status returned (255 when ssh itself fails).
rssh() {
	printf '%s\n' "$1" | ssh -o BatchMode=yes -o ConnectTimeout=15 ${sshopts[@]+"${sshopts[@]}"} -- "$host" sh -s
}

left=()
# leave FILE WHY: FILE is not written.
leave() {
	echo "$PROG: $1 left out: $2" >&2
	left+=("$1")
}
# fetch FILE SCRIPT: SCRIPT's output into FILE.part; returns its status, and 1
# when it printed nothing.
fetch() {
	local rc
	rssh "$2" >"$cap/$1.part"
	rc=$?
	if [ "$rc" -eq 0 ] && ! [ -s "$cap/$1.part" ]; then rc=1; fi
	return "$rc"
}
# grab FILE SCRIPT: FILE holds SCRIPT's output, or is left out.
grab() {
	local rc=0
	fetch "$1" "$2" || rc=$?
	if [ "$rc" -eq 0 ]; then
		mv "$cap/$1.part" "$cap/$1"
	else
		rm -f "$cap/$1.part"
		leave "$1" "the remote step exited $rc or printed nothing"
	fi
}

# pcr BANK BYTES: PCR 10 of BANK as one line of lowercase hex, from the TPM's
# sysfs PCR file, else from tpm2_pcrread (the debug image); returns 1 when
# neither answers with BYTES bytes of hex.
pcr() {
	local out line v=''
	if ! out=$(rssh "cat /sys/class/tpm/tpm0/pcr-$1/10") || [ -z "$out" ]; then
		out=$(rssh "tpm2_pcrread $1:10") || return 1
	fi
	while IFS= read -r line; do
		line=${line//[[:space:]]/}
		case $line in
		10:*) v=${line#10:} ;;
		*) [[ $line =~ ^(0x)?[0-9A-Fa-f]+$ ]] && v=$line ;;
		esac
	done <<<"$out"
	v=${v#0x}
	v=${v,,}
	[[ $v =~ ^[0-9a-f]+$ ]] && [ "${#v}" -eq $(($2 * 2)) ] || return 1
	printf '%s\n' "$v" >"$cap/pcr10-$1"
}

# --- the reads before the edited run ---------------------------------------
grab config "gzip -dc /proc/config.gz"
grab dmesg "dmesg"
grab policy "cat $SEC/policy"
grab journal "journalctl -b --no-pager _PID=1"
grab boot-time "systemd-analyze time"
# The firmware TPM may have no sha1 bank: then the file is left out on purpose
# and the check judges the lists without it.
pcr sha1 20 || echo "$PROG: note: no PCR 10 value of a sha1 bank; pcr10-sha1 not written" >&2
pcr sha256 32 || leave pcr10-sha256 "no PCR 10 value of the sha256 bank (no sysfs PCR file, no tpm2_pcrread)"

# --- the one write, in RAM: the edited run ---------------------------------
# The copy lives in a fresh directory on a tmpfs mount that is neither noexec
# nor read-only, and is removed before the step ends. A mount point holding a
# /proc/mounts octal escape (\040 for a space) is skipped. The step is sh source for
# the board: its variables expand there, not here.
# shellcheck disable=SC2016
grab edited-run '# ima-capture: the edited run, in RAM only
d=
while read -r _ m t o _; do
	[ "$t" = tmpfs ] || continue
	case ",$o," in *,noexec,* | *,ro,*) continue ;; esac
	case $m in *\\*) continue ;; esac
	d=$m
	break
done </proc/mounts
[ -n "$d" ] || { echo "no tmpfs permits exec" >&2; exit 3; }
p=/bin/true
[ -x "$p" ] || p=/usr/bin/true
w=$(mktemp -d "$d/ima-edit.XXXXXX") || exit 4
if cp "$p" "$w/true" && printf "\n" >>"$w/true"; then
	"$w/true" </dev/null
	s=$?
	h=$(sha256sum "$w/true")
	rm -rf "$w"
	printf "path=%s\nsha256=%s\nstatus=%s\n" "$w/true" "${h%% *}" "$s"
else
	rm -rf "$w"
	exit 5
fi'

# --- the lists, read until the count holds still ---------------------------
count_now() {
	local c
	c=$(rssh "cat $SEC/runtime_measurements_count") || return 1
	c=${c//[[:space:]]/}
	[[ $c =~ ^[0-9]+$ ]] || return 1
	printf '%s' "$c"
}
try=0 c1='' c2='' listed=0
while [ "$try" -lt "$TRIES" ]; do
	try=$((try + 1))
	c1=$(count_now) || c1=''
	fetch ascii_runtime_measurements "cat $SEC/ascii_runtime_measurements" || { listed=1 && break; }
	fetch binary_runtime_measurements "cat $SEC/binary_runtime_measurements" || { listed=2 && break; }
	c2=$(count_now) || c2=''
	[ -z "$c1" ] || [ "$c1" != "$c2" ] || break
done
for f in ascii_runtime_measurements binary_runtime_measurements; do
	if [ "$listed" = 0 ] && [ -s "$cap/$f.part" ]; then
		mv "$cap/$f.part" "$cap/$f"
	else
		rm -f "$cap/$f.part"
		leave "$f" "the remote read failed"
	fi
done
if [ "$listed" != 0 ]; then
	leave count "the lists were not read"
elif [ -z "$c2" ]; then
	leave count "runtime_measurements_count did not read as a number"
elif [ "$c1" != "$c2" ]; then
	printf '%s\n' "$c2" >"$cap/count"
	echo "$PROG: the count moved on each of $TRIES reads (last $c1, then $c2): capture again" >&2
	left+=("(count moved)")
else
	printf '%s\n' "$c2" >"$cap/count"
fi

# --- after the lists -------------------------------------------------------
grab violations "cat $SEC/violations"
grab uptime "cat /proc/uptime"

if [ "${#left[@]}" -ne 0 ]; then
	echo "$PROG: incomplete capture in $cap: ${left[*]}" >&2
	exit 1
fi
echo "$PROG: wrote the capture to $cap; judge it with make ima-capture-check IMA_CAPTURE=$cap IMA_MANIFEST=<manifest.txt>"

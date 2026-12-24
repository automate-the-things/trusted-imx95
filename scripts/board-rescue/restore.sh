#!/usr/bin/env bash
# Restore (or verify) the board's stock eMMC image from a backup directory by
# kexec-ing the board's own kernel with the rescue initramfs (README.md).
#
# usage: restore.sh <board ssh target> <backup dir> [--verify-only]
#                   [--ip <addr/prefix> --gw <gw>] [--if <iface>]
#                   [--manifest <file>] [--cpio <rescue.cpio.gz>] [--no-kexec]
#                   [--key-file <file>] [--rehearse] [--net-wait <seconds>]
#                   [--deadline <seconds>] [--idle <seconds>]
#
# The rescue system feeds the board's hardware watchdog (watchdog0) and stops
# feeding it, so the watchdog resets the board into its own system, once
# --deadline (600 to 86400) seconds have passed since it started
# (rescue.deadline), or, until the first chunk is written to the eMMC, once
# nothing has happened for --idle (300 to 21600, default 1800) seconds
# (rescue.idle): no network, no command, no chunk (README.md, "Hardware
# watchdog"). The deadline must cover the restore's estimate (the dumps'
# bytes written at 2 MB/s and read back at 20 MB/s, the network wait and a
# margin): a lower --deadline is refused, and without --deadline it is the
# estimate, at least 28800. Before the kexec the board's running kernel must
# show a watchdog0 whose driver is built into it: a driver that is a
# loadable module, or no watchdog0, refuses the kexec, since the rescue system
# loads no watchdog module and nothing could then reset a rescue system that
# hangs.
#
# Before the kexec the board collects the kernel modules that drive the
# rescue system's network interface (its device's and its PHY's drivers and
# every driver above them in sysfs, with their modules.dep dependencies) and
# appends them to the initramfs; the rescue system loads them before the
# network. --net-wait (30 to 3600, default 600) bounds the rescue system's
# network wait (rescue.netwait): past it, with no network, the board reboots
# into its own system, nothing written (README.md, "Rescue protocol").
#
# --rehearse runs the whole restore against RAM stand-ins of the three devices
# (README.md, "Rehearsal"): the kexec carries rescue.rehearse=<user MiB>,<boot
# MiB>, the rescue system must answer `mode` with rehearsal before each
# command that reads or writes a device (so before the first), every hash and write line carries the
# token "rehearsal", the board-size check is skipped, and only a manifest that
# mk-rehearsal-backup.sh marked (its "rehearsal-only" line) is taken. Without
# --rehearse the rescue system must answer emmc and a marked manifest is
# refused. --rehearse with --no-kexec is refused.
#
# The backup dir holds the three dumps and a manifest (default manifest.txt):
#   <dev> <file> <raw bytes> <sha256 of the raw bytes>      one line per device,
# for mmcblk0, mmcblk0boot0 and mmcblk0boot1; '#' starts a comment. <file> is
# relative to the backup dir and is zstd compressed.
#
# --verify-only hashes the three devices from the rescue system and writes
# nothing. --no-kexec skips the preflight and the kexec: the board is already in
# the rescue system (a retry after a failed write); --ip is then its address.
# Without --ip the board's current address, gateway and interface are reused.
# Every rescue command is authenticated with a per-session key the board
# generates over ssh before the kexec (README.md, "Rescue protocol"); the key
# is kept in --key-file (mode 0600, default <backup dir>/rescue-session.key)
# for a --no-kexec retry and deleted when the board is back in its own system.
# Either way the script ends by rebooting the board into its own system.
#
# Environment: RESTORE_SSH_OPTS (default BatchMode, ConnectTimeout=10),
# RESCUE_PORT (7777), RESTORE_WAIT (seconds to wait for the rescue port and for
# ssh after the reboot, 240), RESTORE_IO_TIMEOUT (seconds to wait for the reply
# to a hash or write command, up to 86400; default the restore's estimate, at
# least 7200; a value below the estimate is refused). The rescue system drops a
# connection after the same estimate, at least 21600 s (rescue.life).
#
# Before the first ssh call each dump is decompressed and its byte count and
# SHA-256 are compared with the manifest, the three side by side; a dump that
# differs stops the restore with nothing written. --verify-only reads no dump
# and skips this.
# Prints paths, sizes, hashes, step names, the restore's time estimate, the
# board's watchdog driver name and timeout, and ERR text from the board
# verbatim (the board's refusals); reads nothing from the board but its size,
# boot files, network setup, its network drivers' modules and its running
# kernel's watchdog driver.
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
root=$(cd "$here/../.." && pwd -P)

usage() {
	echo "usage: restore.sh <board ssh target> <backup dir> [--verify-only] [--ip <addr/prefix> --gw <gw>]"
	echo "                  [--if <iface>] [--manifest <file>] [--cpio <rescue.cpio.gz>] [--no-kexec]"
	echo "                  [--key-file <file>] [--rehearse] [--net-wait <seconds>]"
	echo "                  [--deadline <seconds>] [--idle <seconds>]"
	echo "see scripts/board-rescue/README.md"
}

die() {
	echo "restore: $*" >&2
	exit 1
}

step() { echo "restore: step $*"; }

verify_only=0
nokexec=0
rehearse=0
ip=""
gw=""
ifc=""
manifest=""
cpio=$root/build/board-rescue/rescue.cpio.gz
keyfile=""
# The rescue system's network wait (rescue.netwait, init's NETWAIT_* bounds).
netwait=600
# The hardware watchdog's deadlines (rescue.deadline, rescue.idle, init's
# DEADLINE_* and IDLE_* bounds). deadline_set is 1 when --deadline was given:
# without it the deadline is the restore's estimate (est_secs), at least
# 28800.
deadline=28800
deadline_set=0
idle=1800
# The rates the estimate assumes, in bytes per second: a slow eMMC write
# (the chunks) and a slow read (the read-back hash of each device).
EST_WRITE_RATE=2000000
EST_READ_RATE=20000000
# The estimate's margin for the port wait, the upload and the reboot.
EST_MARGIN=900
pos=()
while [ $# -gt 0 ]; do
	case $1 in
	-h | --help) usage; exit 0 ;;
	--verify-only) verify_only=1 ;;
	--no-kexec) nokexec=1 ;;
	--rehearse) rehearse=1 ;;
	--ip) [ $# -ge 2 ] || die "--ip needs a value"; ip=$2; shift ;;
	--gw) [ $# -ge 2 ] || die "--gw needs a value"; gw=$2; shift ;;
	--if) [ $# -ge 2 ] || die "--if needs a value"; ifc=$2; shift ;;
	--manifest) [ $# -ge 2 ] || die "--manifest needs a value"; manifest=$2; shift ;;
	--cpio) [ $# -ge 2 ] || die "--cpio needs a value"; cpio=$2; shift ;;
	--key-file) [ $# -ge 2 ] || die "--key-file needs a value"; keyfile=$2; shift ;;
	--net-wait) [ $# -ge 2 ] || die "--net-wait needs a value"; netwait=$2; shift ;;
	--deadline) [ $# -ge 2 ] || die "--deadline needs a value"; deadline=$2; deadline_set=1; shift ;;
	--idle) [ $# -ge 2 ] || die "--idle needs a value"; idle=$2; shift ;;
	-*) die "unknown option $1" ;;
	*) pos+=("$1") ;;
	esac
	shift
done
case $netwait in
'' | 0* | *[!0-9]*) die "--net-wait must be a number of seconds from 30 to 3600, not '$netwait'" ;;
esac
{ [ "${#netwait}" -le 4 ] && [ "$netwait" -ge 30 ] && [ "$netwait" -le 3600 ]; } || die "--net-wait must be a number of seconds from 30 to 3600, not '$netwait'"
# bounded <option> <value> <min> <max>: refuses a value that is not a plain
# decimal number of seconds within the bounds (no leading zero, no sign).
bounded() {
	local msg="$1 must be a number of seconds from $3 to $4, not '$2'"
	case $2 in '' | 0* | *[!0-9]*) die "$msg" ;; esac
	{ [ "${#2}" -le "${#4}" ] && [ "$2" -ge "$3" ] && [ "$2" -le "$4" ]; } || die "$msg"
}
bounded --deadline "$deadline" 600 86400
bounded --idle "$idle" 300 21600
[ "${#pos[@]}" -eq 2 ] || { usage >&2; exit 2; }
target=${pos[0]}
backup=${pos[1]}
[ -d "$backup" ] || die "no backup directory $backup"
[ -n "$manifest" ] || manifest=$backup/manifest.txt
[ -f "$manifest" ] || die "no manifest $manifest"
[ -n "$keyfile" ] || keyfile=$backup/rescue-session.key
# A rehearsal is decided at the kexec (rescue.rehearse); a board already in
# a rescue system may be in either mode.
[ "$rehearse" -eq 0 ] || [ "$nokexec" -eq 0 ] || die "--rehearse with --no-kexec is refused: the rehearsal is set at the kexec"
[ -z "$gw" ] || [ -n "$ip" ] || die "--gw needs --ip"
[ "$nokexec" -eq 0 ] || [ -n "$ip" ] || die "--no-kexec needs --ip (the rescue address)"
if [ -n "$ip" ]; then
	case $ip in */*) ;; *) die "--ip must be <addr>/<prefix>" ;; esac
fi
[ "$nokexec" -eq 1 ] || [ -f "$cpio" ] || die "no $cpio (run scripts/board-rescue/build-initramfs.sh)"
command -v zstd >/dev/null || die "zstd not found"
command -v sha256sum >/dev/null || die "sha256sum not found"

port=${RESCUE_PORT:-7777}
# The rescue system's chunk size (RESCUE_CHUNK in init): part of the protocol.
rescue_chunk=1048576
wait_s=${RESTORE_WAIT:-240}
# The reply limit and the connection lifetime: with no value given each is the
# restore's estimate (est_secs), at least these.
IO_MIN=7200
LIFE_MIN=21600
io_s=${RESTORE_IO_TIMEOUT:-}
[ -z "$io_s" ] || bounded RESTORE_IO_TIMEOUT "$io_s" 1 86400
# shellcheck disable=SC2206 # word splitting of the option list is the point
ssh_opts=(${RESTORE_SSH_OPTS:--o BatchMode=yes -o ConnectTimeout=10})

# shellcheck disable=SC2029 # the remote command is composed here on purpose
board() { ssh "${ssh_opts[@]}" "$target" "$@"; }

devs=(mmcblk0 mmcblk0boot0 mmcblk0boot1)
declare -A m_file m_bytes m_sha

# --- manifest ---------------------------------------------------------------
marked=0
while read -r d f b s extra; do
	case $d in '' | '#'*) continue ;; esac
	if [ "$d" = rehearsal-only ]; then
		[ -z "$f$b$s$extra" ] || die "manifest: the rehearsal-only line has extra fields"
		marked=1
		continue
	fi
	[ -z "$extra" ] || die "manifest line for $d has extra fields"
	case $d in mmcblk0 | mmcblk0boot0 | mmcblk0boot1) ;; *) die "manifest names a device this tool does not write: $d" ;; esac
	case $b in '' | *[!0-9]*) die "manifest: bad byte count for $d" ;; esac
	case $s in *[!0-9a-f]* | '') die "manifest: bad sha256 for $d" ;; esac
	[ "${#s}" -eq 64 ] || die "manifest: bad sha256 for $d"
	case $f in /* | *..*) die "manifest: file for $d must be inside the backup dir" ;; esac
	m_file[$d]=$f m_bytes[$d]=$b m_sha[$d]=$s
done <"$manifest"
for d in "${devs[@]}"; do
	[ -n "${m_file[$d]:-}" ] || die "manifest lacks $d"
	[ "${m_bytes[$d]}" -gt 0 ] || die "manifest: zero size for $d"
	[ -f "$backup/${m_file[$d]}" ] || die "missing dump $backup/${m_file[$d]}"
	echo "restore: dump $d $backup/${m_file[$d]} ${m_bytes[$d]} bytes sha256 ${m_sha[$d]}"
done
# est_secs: the seconds a restore of every dump may take in the rescue system,
# from its start: the network wait, each byte written at EST_WRITE_RATE and
# read back at EST_READ_RATE, and EST_MARGIN. The hardware watchdog's
# rescue.deadline counts from the same start and resets the board when it
# passes, whatever has been written: a deadline below the estimate would reset
# a board with a half-written eMMC, so it is refused, and the default deadline
# is raised to the estimate.
est_bytes=0
for d in "${devs[@]}"; do
	[ "${#m_bytes[$d]}" -le 15 ] || die "manifest: bad byte count for $d"
	est_bytes=$((est_bytes + m_bytes[$d]))
done
est_secs=$((netwait + EST_MARGIN + (est_bytes + EST_WRITE_RATE - 1) / EST_WRITE_RATE + (est_bytes + EST_READ_RATE - 1) / EST_READ_RATE))
if [ "$deadline_set" -eq 1 ]; then
	[ "$deadline" -ge "$est_secs" ] || die "--deadline $deadline is below the restore's estimate of $est_secs s ($est_bytes bytes at $EST_WRITE_RATE B/s written, $EST_READ_RATE B/s read back, --net-wait $netwait, $EST_MARGIN s margin): the watchdog would reset the board partway through the write"
elif [ "$deadline" -lt "$est_secs" ]; then
	deadline=$est_secs
fi
[ "$deadline" -le 86400 ] || die "the restore's estimate of $est_secs s ($est_bytes bytes) exceeds the watchdog's 86400 s deadline bound"
# One command may be nearly the whole restore (the write and read-back of
# mmcblk0), so the wait for its reply (io_s) and the lifetime the rescue system
# gives its connection (rescue.life, init's LIFE_* bounds) each cover the
# estimate: a shorter one would cut the write partway.
if [ -z "$io_s" ]; then
	io_s=$IO_MIN
	[ "$io_s" -ge "$est_secs" ] || io_s=$est_secs
fi
[ "$io_s" -ge "$est_secs" ] || die "RESTORE_IO_TIMEOUT $io_s is below the restore's estimate of $est_secs s ($est_bytes bytes): the reply limit would cut the restore partway through the write"
life=$LIFE_MIN
[ "$life" -ge "$est_secs" ] || life=$est_secs
echo "restore: reply limit $io_s s per command"
if [ "$nokexec" -eq 0 ]; then
	echo "restore: estimate $est_secs s for $est_bytes bytes; rescue.deadline $deadline s"
	echo "restore: connection lifetime rescue.life $life s"
else
	echo "restore: estimate $est_secs s for $est_bytes bytes; --no-kexec: the rescue system's rescue.deadline was set at its kexec and counts from its start, so this retry has only what is left of it (--deadline does not change it)"
fi
if [ "$rehearse" -eq 1 ]; then
	[ "$marked" -eq 1 ] || die "--rehearse takes only a manifest marked by mk-rehearsal-backup.sh (its rehearsal-only line)"
	# The RAM devices' sizes, in whole MiB, hold the rehearsal images.
	mib=1048576
	r_user=$(((m_bytes[mmcblk0] + mib - 1) / mib))
	r_boot=$(((m_bytes[mmcblk0boot0] + mib - 1) / mib))
	b1=$(((m_bytes[mmcblk0boot1] + mib - 1) / mib))
	[ "$b1" -le "$r_boot" ] || r_boot=$b1
	tok=" rehearsal"
	want_mode=rehearsal
	echo "restore: rehearsal: RAM devices of $r_user MiB and 2 x $r_boot MiB; the eMMC is not written"
else
	[ "$marked" -eq 0 ] || die "the manifest is a rehearsal's (rehearsal-only line, mk-rehearsal-backup.sh): it restores nothing to an eMMC; use --rehearse"
	tok=""
	want_mode=emmc
fi

# --- dump check -------------------------------------------------------------
# dump_sum <dev>: decompresses the dump once and prints one line, "<dev>
# <bytes> <sha256>", or "<dev> failed" when zstd or a reader failed.
dump_sum() {
	local out a b n="" h=""
	# The bytes go to sha256sum on stdin and to wc on fd 3; both results
	# come out on fd 4, in either order (sha256sum's line ends in "-").
	out=$({ { zstd -dc -- "$backup/${m_file[$1]}" | tee /dev/fd/3 | sha256sum >&4; } 3>&1 | wc -c; } 4>&1) || { echo "$1 failed"; return; }
	while read -r a b; do
		if [ "$b" = - ]; then h=$a; else n=$a; fi
	done <<<"$out"
	echo "$1 $n $h"
}

# check_dumps: every dump against its manifest line, side by side, so the step
# takes as long as the largest dump. The board's read-back finds a damaged dump
# too, but only once the eMMC holds it.
check_dumps() {
	local d n h f sums bad=0
	local -A got_n=() got_h=()
	sums=$(
		for d in "${devs[@]}"; do dump_sum "$d" & done
		wait
	)
	while read -r d n h; do
		[ -z "$d" ] || got_n[$d]=$n got_h[$d]=$h
	done <<<"$sums"
	for d in "${devs[@]}"; do
		f=$backup/${m_file[$d]} n=${got_n[$d]:-failed} h=${got_h[$d]:-}
		if [ "$n" = failed ]; then
			echo "restore: dump $f cannot be decompressed" >&2
		elif [ "$n" != "${m_bytes[$d]}" ]; then
			echo "restore: dump $f holds $n bytes, the manifest says ${m_bytes[$d]}" >&2
		elif [ "$h" != "${m_sha[$d]}" ]; then
			echo "restore: dump $f has SHA-256 $h, the manifest says ${m_sha[$d]}" >&2
		else
			echo "restore: dump $d matches the manifest"
			continue
		fi
		bad=1
	done
	[ "$bad" -eq 0 ] || die "the backup is damaged: nothing was written by this run"
}

# --verify-only compares the board with the manifest and never opens a dump.
if [ "$verify_only" -eq 0 ]; then
	step "check dumps"
	check_dumps
fi

# --- rescue protocol --------------------------------------------------------
rescue_host=""
key=""

is_hex64() {
	case $1 in '' | *[!0-9a-f]*) return 1 ;; esac
	[ "${#1}" -eq 64 ]
}

# save_key: keeps the session key for a --no-kexec retry, readable by the
# operator only. The key itself is never printed.
save_key() {
	rm -f -- "$keyfile" || return 1
	(umask 077 && printf '%s\n' "$key" >"$keyfile")
}

load_key() {
	[ -r "$keyfile" ] || return 1
	read -r key <"$keyfile" || return 1
	is_hex64 "$key"
}

# sha_with <prefix> <file>: the SHA-256 of the prefix and then the file's
# bytes; printf is a builtin, so the key in the prefix is in no argument list.
sha_with() {
	local h
	h=$({ printf '%s' "$1"; cat -- "$2"; } | sha256sum) || return 1
	echo "${h%% *}"
}

# reply_mac <nonce> <reply>: the MAC the rescue system puts on a reply
# (init's header).
reply_mac() {
	local h LC_ALL=C
	h=$(printf '%s:%s:b:1:%s:%s' "$key" "$1" "${#2}" "$2" | sha256sum) || return 1
	echo "${h%% *}"
}

# send_chunks <nonce> <bytes> <scratch file>: reads the image from stdin and
# sends its first <bytes> as the rescue system's chunks (init's header):
# "chunk <k> <mac>" and then the chunk's bytes, each MAC binding the session
# key, the nonce, the chunk's place, the total and the chunk's bytes.
send_chunks() {
	local nonce=$1 total=$2 t=$3 k=0 off=0 len n mac
	while [ "$off" -lt "$total" ]; do
		len=$((total - off))
		[ "$len" -le "$rescue_chunk" ] || len=$rescue_chunk
		dd of="$t" bs="$len" count=1 iflag=fullblock 2>/dev/null || return 1
		n=$(($(wc -c <"$t")))
		[ "$n" -gt 0 ] || return 1
		mac=$(sha_with "$key:$nonce:c:$((k + 1)):$k:$total:$n:" "$t") || return 1
		printf 'chunk %s %s\n' "$k" "$mac"
		cat -- "$t" || return 1
		[ "$n" -eq "$len" ] || return 1
		off=$((off + len))
		k=$((k + 1))
	done
}

# rescue_cmd <command line> [dump file]: one connection: reads the board's
# nonce, sends "auth <mac> <command line>" (the MAC binds the session key, the
# nonce and the line; README.md), then streams the dump in authenticated
# chunks when given; prints the reply when its MAC is right for this key and
# this nonce. Anything else, a board that sends no nonce, a reply without a
# MAC or with a wrong one (forged, or replayed from another connection), is
# printed as "UNAUTHENTICATED <what came>", which no caller takes for OK or
# for a digest.
rescue_cmd() {
	local line=$1 dump=${2:-}
	(
		exec 3<>"/dev/tcp/$rescue_host/$port" || exit 1
		read -r -t 60 w nonce <&3 || exit 1
		if [ "$w" != nonce ] || ! is_hex64 "$nonce"; then
			printf 'UNAUTHENTICATED %s\n' "$w $nonce"
			exit 0
		fi
		mac=$(printf '%s:%s:%s' "$key" "$nonce" "$line" | sha256sum) || exit 1
		printf 'auth %s %s\n' "${mac%% *}" "$line" >&3
		sender="" t=""
		if [ -n "$dump" ]; then
			read -r _ _ total _ <<<"$line"
			t=$(mktemp "${TMPDIR:-/tmp}/rescue-chunk.XXXXXX") || exit 1
			trap '[ -z "$sender" ] || kill "$sender" 2>/dev/null; rm -f "$t"' EXIT
			# The reply is read while the chunks are still going out: a board
			# that aborts the write answers at once and closes.
			zstd -dc -- "$dump" | send_chunks "$nonce" "$total" "$t" >&3 &
			sender=$!
		fi
		read -r -t "$io_s" w rmac reply <&3 || exit 1
		if [ "$w" = reply ] && is_hex64 "$rmac" && [ "$rmac" = "$(reply_mac "$nonce" "$reply")" ]; then
			printf '%s\n' "$reply"
		else
			printf 'UNAUTHENTICATED %s\n' "$w $rmac $reply"
		fi
	)
}

wait_port() {
	local n=0
	while ! (exec 3<>"/dev/tcp/$rescue_host/$port") 2>/dev/null; do
		n=$((n + 1))
		[ "$n" -lt "$wait_s" ] || return 1
		sleep 1
	done
}

wait_ssh() {
	local n=0
	while ! board true >/dev/null 2>&1; do
		n=$((n + 1))
		[ "$n" -lt "$wait_s" ] || return 1
		sleep 1
	done
}

# The newc writer the board scripts of the modules and session-key steps share:
# each appends one newc cpio archive to the initramfs, 4-byte aligned as the
# kernel's initramfs unpacker requires. zeros <n>: n NUL bytes; entry <name>
# <mode, decimal> <size>: a newc header and the name, padded; size_of <file>.
newc_sh=$(
	cat <<'EOS'
zeros() {
	i=0
	while [ "$i" -lt "$1" ]; do printf '\000' || return 1; i=$((i + 1)); done
}
entry() {
	ns=$((${#1} + 1))
	printf '070701%08X%08X%08X%08X%08X%08X%08X%08X%08X%08X%08X%08X%08X' 1 "$2" 0 0 1 0 "$3" 0 0 0 0 "$ns" 0 || return 1
	printf '%s\000' "$1" || return 1
	zeros $(((4 - (110 + ns) % 4) % 4))
}
size_of() {
	n=$(wc -c <"$1") || return 1
	set -- $n
	echo "$1"
}
EOS
)

# --- board preflight and kexec ---------------------------------------------
if [ "$nokexec" -eq 0 ]; then
	step preflight
	pre=$(board 'sh -s' <<'EOS'
command -v kexec >/dev/null || { echo "ERR no kexec"; exit 0; }
[ -f /boot/Image ] || { echo "ERR no /boot/Image"; exit 0; }
[ -r /sys/block/mmcblk0/size ] || { echo "ERR no mmcblk0"; exit 0; }
read -r sectors </sys/block/mmcblk0/size
echo "bytes=$((sectors * 512))"
route=$(ip -4 route show default 2>/dev/null | head -n 1)
set -- $route
gw=""; dev=""
while [ $# -gt 0 ]; do
	case $1 in via) gw=$2 ;; dev) dev=$2 ;; esac
	shift
done
echo "gw=$gw"
echo "if=$dev"
[ -z "$dev" ] || echo "ip=$(ip -4 -o addr show dev "$dev" | head -n 1 | { read -r _ _ _ a _; echo "$a"; })"
EOS
	) || die "preflight ssh failed"
	b_bytes="" b_gw="" b_if="" b_ip=""
	while IFS= read -r l; do
		case $l in
		ERR*) die "board preflight: ${l#ERR }" ;;
		bytes=*) b_bytes=${l#bytes=} ;;
		gw=*) b_gw=${l#gw=} ;;
		if=*) b_if=${l#if=} ;;
		ip=*) b_ip=${l#ip=} ;;
		esac
	done <<<"$pre"
	echo "restore: board mmcblk0 $b_bytes bytes, backup ${m_bytes[mmcblk0]} bytes"
	[ "$rehearse" -eq 1 ] || [ "$b_bytes" = "${m_bytes[mmcblk0]}" ] || die "the board's mmcblk0 is $b_bytes bytes, the backup's is ${m_bytes[mmcblk0]}"
	if [ -z "$ip" ]; then
		[ -n "$b_ip" ] || die "cannot read the board's address; pass --ip and --gw"
		ip=$b_ip gw=$b_gw
		[ -n "$ifc" ] || ifc=$b_if
		echo "restore: reusing the board's address $ip gw ${gw:-none} on ${ifc:-eth0}"
	fi
	rescue_host=${ip%%/*}

	step watchdog
	# The rescue system runs the board's own kernel and loads only network
	# driver modules: its hardware watchdog (init's --wdog-feed) is there
	# only when watchdog0's driver is built into that kernel. Built in: no
	# module link under the driver, a module link to a /sys/module entry
	# without initstate, or (a link that does not resolve) the driver named
	# in modules.builtin. Anything else refuses the kexec, naming what is
	# missing; nothing on the board changes.
	wdout=$(board 'sh -s -- rescue-wdog' <<'EOS'
sys=${RESCUE_MOD_SYS:-/sys}
lib=${RESCUE_MOD_LIB:-/lib/modules}
w=$sys/class/watchdog/watchdog0
d=$w/device/driver
[ -e "$w" ] || { echo "ERR no hardware watchdog: $w is missing"; exit 0; }
drv=$(cd "$d" 2>/dev/null && pwd -P) || { echo "ERR watchdog0 has no driver: $d is missing"; exit 0; }
drv=${drv##*/}
t=""
[ ! -r "$w/timeout" ] || read -r t <"$w/timeout" || t=""
ok() { echo "driver=$drv timeout=${t:-unknown}"; exit 0; }
[ -e "$d/module" ] || [ -L "$d/module" ] || ok
if m=$(cd "$d/module" 2>/dev/null && pwd -P); then
	[ -e "$m/initstate" ] || ok
	echo "ERR watchdog0's driver $drv is the loadable module ${m##*/}, not built into the kernel"
	exit 0
fi
rel=$(uname -r) || { echo "ERR watchdog0's driver $drv: its module link does not resolve and uname -r failed"; exit 0; }
b=$lib/$rel/modules.builtin
[ -r "$b" ] || { echo "ERR watchdog0's driver $drv: its module link does not resolve and there is no $b"; exit 0; }
# The name becomes a case pattern below: one with a glob character (or
# anything else no driver name has) could match another entry, so it is
# refused.
case $drv in
'' | *[!A-Za-z0-9_.,:+-]*) echo "ERR watchdog0's driver name is not a plain driver name"; exit 0 ;;
esac
pat=""
r=$drv
while [ -n "$r" ]; do
	c=${r%"${r#?}"}
	r=${r#?}
	case $c in _ | -) pat="$pat[-_]" ;; *) pat="$pat$c" ;; esac
done
while IFS= read -r l; do
	l=${l##*/}
	# shellcheck disable=SC2254 # $pat is the pattern
	case ${l%%.ko*} in $pat) ok ;; esac
done <"$b"
echo "ERR watchdog0's driver $drv: its module link does not resolve and $b does not list it"
EOS
	) || die "watchdog step failed"
	wd_drv="" wd_t=""
	while IFS= read -r l; do
		case $l in
		ERR*) die "board watchdog: ${l#ERR }: the rescue system could not reset a hung board; refusing the kexec" ;;
		driver=*) read -r wd_drv wd_t <<<"$l" ;;
		esac
	done <<<"$wdout"
	[ -n "$wd_drv" ] || die "the board's watchdog step gave no driver"
	echo "restore: watchdog0 ${wd_drv#driver=} built in, ${wd_t#timeout=} s timeout; rescue.deadline $deadline s (estimate $est_secs s), rescue.idle $idle s"

	step upload
	want=$(sha256sum "$cpio") || die "cannot hash $cpio"
	want=${want%% *}
	board 'cat >/tmp/rescue.cpio.gz' <"$cpio" || die "upload failed"
	have=$(board 'sha256sum /tmp/rescue.cpio.gz') || die "cannot hash the upload"
	have=${have%% *}
	[ "$have" = "$want" ] || die "uploaded initramfs has SHA-256 $have, want $want"
	echo "restore: /tmp/rescue.cpio.gz $want"

	step modules
	# The rescue system runs this kernel (/boot/Image), so this system's own
	# modules match it: the board collects the modules that drive the
	# interface the rescue system will use (the device's and the PHY's drivers,
	# every driver above them in sysfs and every driver of their suppliers,
	# with their modules.dep dependencies) and appends them to a copy of the
	# initramfs as one more newc archive under lib/modules/rescue, with an
	# order file (dependencies first) that init's load_modules follows. Every
	# driver of net-drivers.txt must be in the running kernel, built in or as
	# a module that is carried whether or not it is bound. A driver that is
	# built in has no module: nothing to carry, and zero modules appends
	# nothing. It refuses an interface without a PHY attached, a listed driver
	# the kernel lacks and a needed module it cannot carry (no modules.dep for
	# this kernel, a compressed file without its decompressor), so the kexec
	# never starts a rescue system that cannot reach the network for want of a
	# driver.
	mod_if=${ifc:-${b_if:-eth0}}
	case $mod_if in '' | *[!A-Za-z0-9_.:@-]*) die "bad interface name '$mod_if'" ;; esac
	nd_file=$here/net-drivers.txt
	[[ -f $nd_file && -r $nd_file ]] || die "cannot read $nd_file"
	nd_list=""
	while IFS= read -r nd_l || [[ -n $nd_l ]]; do
		case $nd_l in '' | '#'*) continue ;; esac
		nd_s="" nd_m="" nd_x=""
		read -r nd_s nd_m nd_x <<<"$nd_l"
		[[ $nd_s =~ ^[A-Z0-9_]+$ && $nd_m =~ ^([a-z0-9_]+|-)$ && -z $nd_x ]] || die "bad line in $nd_file: $nd_l"
		[[ $nd_m == - ]] || nd_list="$nd_list $nd_s:$nd_m"
	done <"$nd_file"
	[[ -n $nd_list ]] || die "$nd_file names no driver"
	modout=$({
		printf '%s\n' "$newc_sh"
		printf "drivers='%s'\n" "${nd_list# }"
		cat <<'EOS'
set -f
umask 077
sys=${RESCUE_MOD_SYS:-/sys}
lib=${RESCUE_MOD_LIB:-/lib/modules}
in=/tmp/rescue.cpio.gz
out=/tmp/rescue-modules.img
work=/tmp/rescue-modules.d
cfgtmp=/tmp/rescue-modules.config
ifc=$2
err() { echo "ERR $*"; rm -rf "$out" "$work" "$cfgtmp"; exit 0; }
rm -rf "$out" "$work" "$cfgtmp"
[ -e "$sys/class/net/$ifc" ] || err "no network interface $ifc on the running system: cannot tell which drivers the rescue system needs"
[ -e "$sys/class/net/$ifc/phydev" ] || err "$ifc has no phydev link on the running system: no PHY is attached to it, so its PHY driver cannot be checked"
sysr=$(cd "$sys" && pwd -P) || err "cannot read $sys"
rel=$(uname -r) || err "uname -r failed"
dir=$lib/$rel
need="" seen=""
# need_add <module name>: one more module to carry, once.
need_add() { case " $need " in *" $1 "*) ;; *) need="$need $1" ;; esac; }
# walk <sysfs path>...: the loadable module of every driver bound to each
# device, to every device above it up to $sys/devices, and the same for every
# supplier of those devices (the supplier end of their supplier:* device
# links: clock, reset, PHY and power-domain providers). A driver whose module
# link leads to a /sys/module entry without initstate is built in.
walk() {
	wq=$*
	while [ -n "$wq" ]; do
		set -- $wq
		wx=$1
		shift
		wq=$*
		p=$(cd "$wx" 2>/dev/null && pwd -P) || continue
		while :; do
			case $p in "$sysr"/devices/*) ;; *) break ;; esac
			case " $seen " in *" $p "*) break ;; esac
			seen="$seen $p"
			if wm=$(cd "$p/driver/module" 2>/dev/null && pwd -P) && [ -e "$wm/initstate" ]; then
				need_add "${wm##*/}"
			fi
			set +f
			for ws in "$p"/supplier:*; do
				[ -d "$ws/supplier" ] && wq="$wq $ws/supplier"
			done
			set -f
			p=${p%/*}
		done
	done
}
walk "$sys/class/net/$ifc/device" "$sys/class/net/$ifc/phydev"
# key_in <file> <module name>: the key (a path under $dir) of the module in a
# modules.dep or modules.builtin file; a module name has _ where its file name
# may have -.
key_in() {
	pat="" r=$2
	while [ -n "$r" ]; do
		c=${r%"${r#?}"}
		r=${r#?}
		case $c in _) pat="$pat[-_]" ;; *) pat="$pat$c" ;; esac
	done
	while IFS= read -r l; do
		k=${l%%:*}
		b=${k##*/}
		# shellcheck disable=SC2254 # $pat is the pattern
		case ${b%%.ko*} in $pat) echo "$k"; return 0 ;; esac
	done <"$1"
	return 1
}
key_of() { key_in "$dir/modules.dep" "$1"; }
# The drivers of net-drivers.txt ($drivers, SYMBOL:module words): each is
# =y or =m in the running kernel's config (/proc/config.gz, else
# /boot/config-<release>); an =m module is carried. Without a config,
# modules.builtin says what is built in and modules.dep what is a module.
cfg=${RESCUE_MOD_CONFIG:-}
if [ -z "$cfg" ]; then
	if [ -e /proc/config.gz ]; then cfg=/proc/config.gz; else cfg=/boot/config-$rel; fi
fi
bltin=${RESCUE_MOD_BUILTIN:-$dir/modules.builtin}
havecfg=0
if [ -f "$cfg" ]; then
	case $cfg in
	*.gz)
		command -v gzip >/dev/null || err "the running kernel's config is $cfg and the board has no gzip to read it"
		gzip -dc "$cfg" >"$cfgtmp" || err "cannot read $cfg"
		;;
	*) cat "$cfg" >"$cfgtmp" || err "cannot read $cfg" ;;
	esac
	havecfg=1
elif [ ! -f "$bltin" ]; then
	err "neither the running kernel's config ($cfg) nor $bltin is readable: cannot tell whether the kernel has the rescue system's network drivers"
fi
for d in $drivers; do
	s=${d%%:*} m=${d#*:} v=""
	if [ "$havecfg" = 1 ]; then
		while IFS= read -r l; do
			case $l in "CONFIG_$s="*) v=${l#*=} ;; esac
		done <"$cfgtmp"
		case $v in
		y) echo "driver=CONFIG_$s=y built in" ;;
		m)
			echo "driver=CONFIG_$s=m module $m"
			need_add "$m"
			;;
		*) err "the running kernel lacks CONFIG_$s (${v:-not set} in $cfg): the rescue system would have no $m driver" ;;
		esac
	elif key_in "$bltin" "$m" >/dev/null; then
		echo "driver=CONFIG_$s $m built in ($bltin)"
	elif [ -f "$dir/modules.dep" ] && key_of "$m" >/dev/null; then
		echo "driver=CONFIG_$s $m module ($dir/modules.dep)"
		need_add "$m"
	else
		err "the running kernel lacks CONFIG_$s: no $cfg, and $m is in neither $bltin nor $dir/modules.dep"
	fi
done
rm -f "$cfgtmp"
if [ -z "$need" ]; then
	echo "modules=0"
	exit 0
fi
[ -f "$dir/modules.dep" ] || err "the drivers of $ifc need modules (${need# }) and there is no $dir/modules.dep"
# deps_of <key>: its dependencies' keys; status 1 when the key has no line.
deps_of() {
	while IFS= read -r l; do
		case $l in "$1:"*) echo "${l#*:}"; return 0 ;; esac
	done <"$dir/modules.dep"
	return 1
}
all="" todo=""
for m in $need; do
	k=$(key_of "$m") || err "module $m drives $ifc but is not in $dir/modules.dep"
	todo="$todo $k"
done
while :; do
	set -- $todo
	[ "$#" -gt 0 ] || break
	k=$1
	shift
	todo=$*
	case " $all " in *" $k "*) continue ;; esac
	all="$all $k"
	d=$(deps_of "$k") || err "$k is not in $dir/modules.dep"
	todo="$todo $d"
done
# Dependencies first: a module goes in once every one of its dependencies has.
set -- $all
order="" left=$*
while [ -n "$left" ]; do
	next="" moved=0
	for k in $left; do
		ready=1
		for d in $(deps_of "$k"); do
			case " $order " in *" $d "*) ;; *) ready=0 ;; esac
		done
		if [ "$ready" = 1 ]; then order="$order $k" moved=1; else next="$next $k"; fi
	done
	[ "$moved" = 1 ] || err "a dependency cycle in $dir/modules.dep:$next"
	set -- $next
	left=$*
done
mkdir "$work" || err "cannot create $work"
cnt=0 list=""
for k in $order; do
	cnt=$((cnt + 1))
	f=$dir/$k
	b=${k##*/}
	case $b in
	*.ko) n=${b%.ko} dec="" ;;
	*.ko.xz) n=${b%.ko.xz} dec=xz ;;
	*.ko.zst) n=${b%.ko.zst} dec=zstd ;;
	*.ko.gz) n=${b%.ko.gz} dec=gzip ;;
	*) err "$k is not a kernel module file this step can carry" ;;
	esac
	[ -f "$f" ] || err "module $n: no $f"
	[ -z "$dec" ] || command -v "$dec" >/dev/null || err "module $n is $f and the board has no $dec to decompress it"
	fn=$cnt-$n.ko
	[ "$cnt" -ge 10 ] || fn=0$fn
	if [ -z "$dec" ]; then cat "$f"; else "$dec" -dc "$f"; fi >"$work/$fn" || err "cannot read $f"
	h=$(sha256sum "$work/$fn") || err "cannot hash $fn"
	echo "module=$n ${h%% *}"
	list="$list $fn"
done
printf '%s\n' $list >"$work/order"
sz=$(size_of "$in")
# Every step is checked: a failed step, not only the last one, fails the
# archive.
(
	cat "$in" || exit 1
	zeros $(((4 - sz % 4) % 4)) || exit 1
	entry lib 16877 0 || exit 1
	entry lib/modules 16877 0 || exit 1
	entry lib/modules/rescue 16877 0 || exit 1
	for fn in $list order; do
		fs=$(size_of "$work/$fn") || exit 1
		entry "lib/modules/rescue/$fn" 33024 "$fs" || exit 1
		cat "$work/$fn" || exit 1
		zeros $(((4 - fs % 4) % 4)) || exit 1
	done
	entry 'TRAILER!!!' 0 0 || exit 1
) >"$out" || err "cannot write $out: a step of the modules archive failed"
rm -rf "$work"
echo "modules=$cnt"
EOS
	} | board "sh -s -- rescue-modules $mod_if") || die "modules step failed"
	nmods=""
	while IFS= read -r l; do
		case $l in
		ERR*) die "board modules: ${l#ERR }" ;;
		driver=*) echo "restore: driver ${l#driver=}" ;;
		module=*) echo "restore: module ${l#module=}" ;;
		modules=*) nmods=${l#modules=} ;;
		esac
	done <<<"$modout"
	[[ $nmods =~ ^[0-9]+$ ]] || die "the board's module step gave no module count"
	echo "restore: $nmods driver module(s) for $mod_if carried to the rescue system"

	step session-key
	# The board generates the key and appends it to the initramfs as one more
	# newc cpio archive holding /rescue.key, 4-byte aligned as the kernel's
	# initramfs unpacker requires. The key comes back over this ssh session
	# only; it is not printed here.
	keyout=$({
		printf '%s\n' "$newc_sh"
		cat <<'EOS'
set -e
umask 077
in=/tmp/rescue.cpio.gz
# The modules step's result, when it carried any: the key archive stays last.
[ ! -f /tmp/rescue-modules.img ] || in=/tmp/rescue-modules.img
out=/tmp/rescue-initrd.img
k=$(head -c 32 /dev/urandom | sha256sum)
k=${k%% *}
[ "${#k}" -eq 64 ] || { echo "ERR no random key"; exit 0; }
sz=$(size_of "$in")
rm -f "$out"
# Every step is checked (set -e does not reach into a tested list): a failed
# step, not only the last one, fails the archive.
if ! (
	cat "$in" || exit 1
	zeros $(((4 - sz % 4) % 4)) || exit 1
	entry rescue.key 33024 65 || exit 1
	printf '%s\n' "$k" || exit 1
	zeros 3 || exit 1
	entry 'TRAILER!!!' 0 0 || exit 1
) >"$out"; then
	rm -f "$out"
	echo "ERR cannot write $out: a step of the session key archive failed"
	exit 0
fi
echo "key=$k"
EOS
	} | board 'sh -s -- rescue-key') || die "session key step failed"
	key=""
	while IFS= read -r l; do
		case $l in
		ERR*) die "board session key: ${l#ERR }" ;;
		key=*) key=${l#key=} ;;
		esac
	done <<<"$keyout"
	keyout=""
	is_hex64 "$key" || die "the board returned no session key"
	save_key || die "cannot write the session key file $keyfile"
	echo "restore: session key kept in $keyfile (mode 0600)"

	step kexec-load
	append="console=ttyLP0,115200 rescue.ip=$ip rescue.port=$port rescue.life=$life"
	[ -z "$gw" ] || append="$append rescue.gw=$gw"
	# The interface whose drivers the modules step carried.
	append="$append rescue.if=$mod_if"
	[ "$rehearse" -eq 0 ] || append="$append rescue.rehearse=$r_user,$r_boot"
	append="$append rescue.netwait=$netwait rescue.deadline=$deadline rescue.idle=$idle"
	board "kexec -l /boot/Image --initrd=/tmp/rescue-initrd.img --append='$append'" || die "kexec -l failed"

	step kexec-exec
	# The session dies with the old kernel, so the call is bounded and its
	# status is not an answer.
	timeout 60 ssh "${ssh_opts[@]}" "$target" 'systemctl stop xkmsd; sync; sleep 1; kexec -e' >/dev/null 2>&1 || true
else
	rescue_host=${ip%%/*}
	load_key || die "no session key in $keyfile: the rescue system refuses every command without the key of the session that started it"
fi

step wait-rescue
if ! wait_port; then
	remain=$((netwait + 120 - wait_s))
	[ "$remain" -ge 0 ] || remain=0
	[ "$nokexec" -eq 1 ] || die "the rescue port $rescue_host:$port did not open in ${wait_s}s: when the rescue system has no network it reboots the board into its own system after its network wait of $netwait s (nothing written); wait $remain s more before ssh-ing back to $target"
	die "the rescue port $rescue_host:$port did not open in ${wait_s}s"
fi

# check_mode <dev>: asks the rescue system's mode before the command that
# reads or writes <dev>, and stops unless it is $want_mode. The reply is
# authenticated like every other: an on-path host cannot turn one mode into
# the other, and an initramfs that does not know `mode` answers "ERR unknown
# command", which is refused here too.
check_mode() {
	local got
	got=$(rescue_cmd mode) || die "mode before $1: no answer"
	echo "restore: rescue system mode: $got (before $1)"
	[ "$got" = "$want_mode" ] || die "$1 $got: the rescue system's mode is '$got', not $want_mode: nothing written (board stays in the rescue system)"
}

# --- per device -------------------------------------------------------------
rc=0
for d in "${devs[@]}"; do
	step "mode $d"
	check_mode "$d"
	if [ "$verify_only" -eq 1 ]; then
		step "verify $d"
		got=$(rescue_cmd "hash $d ${m_bytes[$d]}$tok") || die "hash $d: no answer"
		if [ "$got" = "${m_sha[$d]}" ]; then
			echo "restore: $d MATCH $got"
		else
			echo "restore: $d DIFFERS board $got backup ${m_sha[$d]}"
			rc=1
		fi
	else
		step "write $d"
		got=$(rescue_cmd "write $d ${m_bytes[$d]} ${m_sha[$d]}$tok" "$backup/${m_file[$d]}") || die "write $d: no answer"
		echo "restore: $d $got"
		[ "$got" = OK ] || die "write $d did not verify (board stays in the rescue system; retry with --no-kexec --ip $ip --key-file $keyfile)"
	fi
done

if [ "$rc" -ne 0 ] && [ "$verify_only" -eq 0 ]; then
	die "a device failed"
fi

step reboot
rescue_cmd reboot >/dev/null || true
wait_ssh || die "ssh did not return in ${wait_s}s after the reboot"
step "board answers"
sleep "${RESTORE_SETTLE:-0}"
# shellcheck disable=SC2016 # expands on the board
rootdev=$(board 'for w in $(cat /proc/cmdline); do case $w in root=*) echo "${w#root=}" ;; esac; done; findmnt -n -o SOURCE / 2>/dev/null || true') || die "board does not answer after the reboot"
echo "restore: board root device: $(echo "$rootdev" | tr '\n' ' ')"
[ -n "$rootdev" ] || die "the board reported no root device"
# The rescue session is over: its key opens nothing any more.
rm -f -- "$keyfile" || echo "restore: cannot remove $keyfile" >&2
if [ "$rc" -ne 0 ]; then
	echo "restore: verify-only: the board differs from the backup" >&2
fi
exit "$rc"

#!/usr/bin/env bash
# Restore (or verify) the board's stock eMMC image from a backup directory by
# kexec-ing the board's own kernel with the rescue initramfs (README.md).
#
# usage: restore.sh <board ssh target> <backup dir> [--verify-only]
#                   [--ip <addr/prefix> --gw <gw>] [--if <iface>]
#                   [--manifest <file>] [--cpio <rescue.cpio.gz>] [--no-kexec]
#                   [--key-file <file>] [--rehearse] [--net-wait <seconds>]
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
# ssh after the reboot, 240), RESTORE_IO_TIMEOUT (seconds per hash or write
# command, 7200).
# Prints only paths, sizes, hashes and step names; reads nothing from the board
# but its size, boot files and network setup.
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
root=$(cd "$here/../.." && pwd -P)

usage() {
	echo "usage: restore.sh <board ssh target> <backup dir> [--verify-only] [--ip <addr/prefix> --gw <gw>]"
	echo "                  [--if <iface>] [--manifest <file>] [--cpio <rescue.cpio.gz>] [--no-kexec]"
	echo "                  [--key-file <file>] [--rehearse] [--net-wait <seconds>]"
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
	-*) die "unknown option $1" ;;
	*) pos+=("$1") ;;
	esac
	shift
done
case $netwait in
'' | 0* | *[!0-9]*) die "--net-wait must be a number of seconds from 30 to 3600, not '$netwait'" ;;
esac
{ [ "${#netwait}" -le 4 ] && [ "$netwait" -ge 30 ] && [ "$netwait" -le 3600 ]; } || die "--net-wait must be a number of seconds from 30 to 3600, not '$netwait'"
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
io_s=${RESTORE_IO_TIMEOUT:-7200}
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

	step upload
	want=$(sha256sum "$cpio") || die "cannot hash $cpio"
	want=${want%% *}
	board 'cat >/tmp/rescue.cpio.gz' <"$cpio" || die "upload failed"
	have=$(board 'sha256sum /tmp/rescue.cpio.gz') || die "cannot hash the upload"
	have=${have%% *}
	[ "$have" = "$want" ] || die "uploaded initramfs has SHA-256 $have, want $want"
	echo "restore: /tmp/rescue.cpio.gz $want"

	step session-key
	# The board generates the key and appends it to the initramfs as one more
	# newc cpio archive holding /rescue.key, 4-byte aligned as the kernel's
	# initramfs unpacker requires. The key comes back over this ssh session
	# only; it is not printed here.
	keyout=$(board 'sh -s -- rescue-key' <<'EOS'
set -e
umask 077
in=/tmp/rescue.cpio.gz
out=/tmp/rescue-initrd.img
k=$(head -c 32 /dev/urandom | sha256sum)
k=${k%% *}
[ "${#k}" -eq 64 ] || { echo "ERR no random key"; exit 0; }
zeros() {
	i=0
	while [ "$i" -lt "$1" ]; do printf '\000'; i=$((i + 1)); done
}
entry() { # entry <name> <mode, decimal> <size>: a newc header and the name
	ns=$((${#1} + 1))
	printf '070701%08X%08X%08X%08X%08X%08X%08X%08X%08X%08X%08X%08X%08X' 1 "$2" 0 0 1 0 "$3" 0 0 0 0 "$ns" 0
	printf '%s\000' "$1"
	zeros $(((4 - (110 + ns) % 4) % 4))
}
set -- $(wc -c <"$in")
sz=$1
rm -f "$out"
{
	cat "$in"
	zeros $(((4 - sz % 4) % 4))
	entry rescue.key 33024 65
	printf '%s\n' "$k"
	zeros 3
	entry 'TRAILER!!!' 0 0
} >"$out"
echo "key=$k"
EOS
	) || die "session key step failed"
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
	append="console=ttyLP0,115200 rescue.ip=$ip rescue.port=$port"
	[ -z "$gw" ] || append="$append rescue.gw=$gw"
	[ -z "$ifc" ] || append="$append rescue.if=$ifc"
	[ "$rehearse" -eq 0 ] || append="$append rescue.rehearse=$r_user,$r_boot"
	append="$append rescue.netwait=$netwait"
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
	[ "$nokexec" -eq 1 ] || die "the rescue port $rescue_host:$port did not open in ${wait_s}s: when the rescue system has no network it reboots the board into its own system after its network wait of $netwait s (nothing written); wait $((netwait + 120 - wait_s)) s more before ssh-ing back to $target"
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

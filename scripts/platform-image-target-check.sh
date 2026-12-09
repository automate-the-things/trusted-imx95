#!/usr/bin/env bash
# On-target check of a booted platform image (row #204, docs/plans/204.md slice
# 12). It runs over ssh against a board that runs the image; the destination
# is PI_TARGET_HOST (required, no default) and the ssh user must be root.
# Nothing here boots, builds, flashes or reboots anything.
#
# Usage:
#   PI_TARGET_HOST=DEST make platform-image-target-check [ARGS="OPTIONS"]
#   PI_TARGET_HOST=DEST scripts/platform-image-target-check.sh [--bounded-restart] [--persist write|verify]
#
# It fails closed. Each property below must hold, or the script prints a FAIL
# line; a missing or unreadable ssh answer is a FAIL, never a skip.
#   1. The root file system is the partition labelled `root` (the wks layout,
#      platform-image/files/wic/trusted-imx95.wks.in), mounted read-only:
#      nothing the image runs can change the system it booted.
#   2. The writable mounts backed by a block device are exactly /var/lib/xkms
#      (label xkms-state) and /data (GPT name tee-data): xkmsd's state and the
#      secure world's storage are the only persistent writable places. A
#      /boot mount must be the vfat partition labelled boot, mounted
#      read-only (the wks gives it --fsoptions ro). The device the root lies
#      on (the boot medium) is printed as INFO.
#   3. xkmsd.service matches SYSTEMD_AUTO_ENABLE in
#      platform-image/recipes-security/xkmsd/xkmsd_git.bb, read at run time:
#      with `disable` the unit is installed, not enabled and not active (the
#      image does not start the daemon behind the recipe's back); with
#      `enable` it is enabled and scripts/platform-image-xkmsd-target-check.sh
#      runs against the same host and its result is this check's result.
# Options (each runs only when 1 to 3 passed, except the read-back and removal
# of --persist verify, which always runs when a write is recorded so the
# marker never stays):
#   --bounded-restart  needs the unit disabled. One start of xkmsd.service must
#      end in the `failed` state by its start limit (Result=start-limit-hit)
#      within StartLimitIntervalSec of the recipe's xkmsd.service (300 s): a
#      daemon that fails closed cannot restart for ever. The failed state is
#      then reset. This step starts the unit; it runs only on a disabled unit.
#      Before the start it reads, over ssh, the configuration file the
#      board's unit runs (the --config path of its ExecStart) and starts
#      nothing when that file sets key custody (default_backend, backends,
#      ca or a keystore key), has a top-level line other than a bare 'key:'
#      the shipped xkmsd.yaml writes, cannot be read, or the unit's ExecStart or
#      environment could supply another: repeated starts against a key-store
#      backend may consume one-time-programmable counters.
#   --persist write    writes a marker made at run time under /var/lib/xkms and
#      one in /tmp (volatile). Each is a new file under a random name made on
#      this host, created exclusively: an existing entry of any kind at the
#      name (such as a symlink the daemon's account planted, whatever it
#      points to) is refused before the create, left as it is and never
#      written through, and the create itself uses noclobber. It records the names, values and the boot id on this host
#      (PI_TARGET_PERSIST_FILE, default under XDG_CACHE_HOME), and prints the
#      one command the operator runs before the second phase (a reboot). It
#      runs nothing of that command itself.
#   --persist verify   after that reboot, at the recorded names only: the boot
#      id changed, the /var/lib/xkms marker is a regular file (a symlink is
#      refused, not read) and reads back unchanged, the /tmp marker is gone;
#      both are removed from the board. The record is created exclusively
#      before any marker: while one is pending, a new write is refused (run
#      --persist verify first). It is removed only once the board confirms
#      both markers are gone; on an ssh failure, another destination, no
#      reboot (the markers are then left in place) or a failed removal it is
#      kept, so --persist verify can run again.
#
# The script writes nothing persistent on the board except the --persist
# marker, which verify removes. It never writes a boot partition or an RPMB
# node and touches no fuse, life cycle or zone. It prints no secret.
#
# PI_TARGET_SSH_OPTS: extra ssh options (for example "-i key -p 2222"); they
# are passed on to the xkmsd check as XKMSD_TARGET_SSH_OPTS.
# Exit: 0 pass, 1 fail, 2 usage error. Last line on 0 and 1:
# `SUMMARY platform-image-target-check: PASS|FAIL`.
set -u

me=platform-image-target-check
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
recipe=${PI_TARGET_RECIPE:-$root/platform-image/recipes-security/xkmsd/xkmsd_git.bb}
unitfile=${recipe%/*}/files/xkmsd.service
xkmsd_check=$root/scripts/platform-image-xkmsd-target-check.sh

usage() {
	echo "$me: $*" >&2
	echo "usage: PI_TARGET_HOST=DEST $0 [--bounded-restart] [--persist write|verify]" >&2
	exit 2
}

bounded=0
persist=
while [ "$#" -gt 0 ]; do
	case $1 in
	--bounded-restart) bounded=1 ;;
	--persist)
		[ "$#" -ge 2 ] || usage "--persist takes write or verify"
		case $2 in write | verify) persist=$2 ;; *) usage "--persist takes write or verify, not '$2'" ;; esac
		shift
		;;
	*) usage "unknown argument '$1'" ;;
	esac
	shift
done

host=${PI_TARGET_HOST:-}
case $host in
'' | -* | *[[:space:]]*)
	echo "$me: set PI_TARGET_HOST to the ssh destination of a booted image (not an option, no spaces)" >&2
	exit 2
	;;
esac
sshopts=()
if [ -n "${PI_TARGET_SSH_OPTS:-}" ]; then read -r -a sshopts <<<"$PI_TARGET_SSH_OPTS"; fi

nfail=0
ok() { printf 'ok   %s\n' "$*"; }
info() { printf 'INFO %s\n' "$*"; }
bad() {
	printf 'FAIL: %s\n' "$*"
	nfail=$((nfail + 1))
}
summary() {
	if [ "$nfail" -ne 0 ]; then
		echo "SUMMARY $me: FAIL"
		exit 1
	fi
	echo "SUMMARY $me: PASS"
	exit 0
}
shown() { if [ -n "$1" ]; then printf '%s' "$1"; else printf "''"; fi; }

# rssh SCRIPT: run SCRIPT in `sh -s` on the target; prints its output, returns
# its status (255 when ssh itself fails).
rssh() {
	printf '%s\n' "$1" | ssh -o BatchMode=yes -o ConnectTimeout=15 ${sshopts[@]+"${sshopts[@]}"} -- "$host" sh -s
}
# answer WHAT SCRIPT: rssh into ANS; a failed or empty answer is a FAIL.
ANS=
answer() {
	local rc
	ANS=$(rssh "$2")
	rc=$?
	if [ "$rc" -ne 0 ] || [ -z "$ANS" ]; then
		bad "cannot read $1 over ssh (status $rc)"
		ANS=
		return 1
	fi
}

declare -A P=()
# load TEXT: the KEY=VALUE lines of TEXT in P (the first of a repeated key wins).
load() {
	local l
	P=()
	while IFS= read -r l; do
		case $l in
		*=*) [ -n "${P[${l%%=*}]+x}" ] || P[${l%%=*}]=${l#*=} ;;
		esac
	done <<<"$1"
}
is() { [ -n "${P[$1]+x}" ] && [ "${P[$1]}" = "$2" ]; }
# field LINE NAME: the value of NAME="..." in a findmnt -P line.
field() {
	if [[ " $1" =~ \ $2=\"([^\"]*)\" ]]; then printf '%s' "${BASH_REMATCH[1]}"; fi
}
hasopt() { case ",$1," in *,"$2",*) return 0 ;; esac; return 1; }

# --- The recipe's switch and the unit's start limit, from the repository -----
want_enable=
n=0
if [ -r "$recipe" ]; then
	while IFS= read -r l; do
		if [[ $l =~ ^SYSTEMD_AUTO_ENABLE(:\$\{PN\}|:xkmsd)?[[:space:]]*[?]{0,2}=[[:space:]]*\"([^\"]*)\" ]]; then
			want_enable=${BASH_REMATCH[2]}
			n=$((n + 1))
		fi
	done <"$recipe"
fi
if [ "$n" != 1 ] || { [ "$want_enable" != enable ] && [ "$want_enable" != disable ]; }; then
	bad "${recipe#"$root"/} does not set SYSTEMD_AUTO_ENABLE once to enable or disable ($n assignments, value $(shown "$want_enable"))"
	want_enable=
fi
limit=
if [ -r "$unitfile" ]; then
	while IFS= read -r l; do
		[[ $l =~ ^StartLimitIntervalSec=([0-9]+)$ ]] && limit=${BASH_REMATCH[1]}
	done <"$unitfile"
fi

# --- 1. The root is the root partition, read-only ----------------------------
if answer "the mount table" "findmnt -n -P -o TARGET,SOURCE,FSTYPE,LABEL,PARTLABEL,OPTIONS"; then
	mounts=$ANS
	rootline=
	while IFS= read -r l; do
		if [ "$(field "$l" TARGET)" = / ]; then rootline=$l; fi
	done <<<"$mounts"
	if [ -z "$rootline" ]; then
		bad "the mount table has no / entry"
	else
		rsrc=$(field "$rootline" SOURCE)
		rlabel=$(field "$rootline" LABEL)
		ropts=$(field "$rootline" OPTIONS)
		r_bad=0
		if [ "$rlabel" != root ]; then
			bad "/ is $(shown "$rsrc") labelled $(shown "$rlabel"), not the partition labelled root"
			r_bad=1
		fi
		if ! hasopt "$ropts" ro; then
			bad "/ is mounted read-write (options $(shown "$ropts"))"
			r_bad=1
		fi
		[ "$r_bad" = 1 ] || ok "/ is the partition labelled root, mounted read-only ($rsrc)"
		# The boot medium, for the record.
		if [[ $rsrc =~ ^/dev/[A-Za-z0-9._-]+$ ]] && answer "the root's disk" "pk=\$(lsblk -dn -o PKNAME $rsrc); echo \"PKNAME=\$pk\"; echo \"TYPE=\$(cat /sys/block/\$pk/device/type 2>/dev/null)\"; echo \"REMOVABLE=\$(cat /sys/block/\$pk/removable 2>/dev/null)\""; then
			load "$ANS"
			info "the root lies on $rsrc, disk $(shown "${P[PKNAME]:-}") (device type $(shown "${P[TYPE]:-}"), removable $(shown "${P[REMOVABLE]:-}"))"
		else
			info "the root lies on $(shown "$rsrc") (disk unknown)"
		fi
	fi

	# --- 2. The writable block mounts are exactly xkms-state and tee-data ----
	w_bad=0 seen_state=0 seen_data=0
	while IFS= read -r l; do
		[ -n "$l" ] || continue
		t=$(field "$l" TARGET) s=$(field "$l" SOURCE) o=$(field "$l" OPTIONS)
		case $s in /dev/*) ;; *) continue ;; esac
		if [ "$t" = /boot ]; then
			# The vfat boot partition, which the image mounts read-only.
			if [ "$(field "$l" LABEL)" != boot ] || [ "$(field "$l" FSTYPE)" != vfat ]; then
				bad "/boot is $s labelled $(shown "$(field "$l" LABEL)") ($(shown "$(field "$l" FSTYPE)")), not the vfat partition labelled boot"
				w_bad=1
			elif ! hasopt "$o" ro; then
				bad "/boot is mounted read-write (options $o): the image mounts it read-only"
				w_bad=1
			fi
			continue
		fi
		hasopt "$o" rw || continue
		case $t in
		/var/lib/xkms)
			if [ "$(field "$l" LABEL)" = xkms-state ]; then seen_state=1; else
				bad "/var/lib/xkms is $s labelled $(shown "$(field "$l" LABEL)"), not xkms-state"
				w_bad=1
			fi
			;;
		/data)
			if [ "$(field "$l" PARTLABEL)" = tee-data ]; then seen_data=1; else
				bad "/data is $s with GPT name $(shown "$(field "$l" PARTLABEL)"), not tee-data"
				w_bad=1
			fi
			;;
		*)
			bad "a writable block mount outside the layout: $t on $s (options $o)"
			w_bad=1
			;;
		esac
	done <<<"$mounts"
	if [ "$seen_state" != 1 ]; then
		bad "no writable mount of xkms-state on /var/lib/xkms"
		w_bad=1
	fi
	if [ "$seen_data" != 1 ]; then
		bad "no writable mount of tee-data on /data"
		w_bad=1
	fi
	[ "$w_bad" = 1 ] || ok "the writable block mounts are exactly /var/lib/xkms (xkms-state) and /data (tee-data)"
fi

# --- 3. xkmsd.service as the recipe says --------------------------------------
if [ -n "$want_enable" ] && answer "the state of xkmsd.service" "systemctl show xkmsd.service -p LoadState -p UnitFileState -p ActiveState"; then
	load "$ANS"
	u_bad=0
	if ! is LoadState loaded; then
		bad "xkmsd.service is not installed (LoadState $(shown "${P[LoadState]:-}"))"
		u_bad=1
	fi
	if [ "$want_enable" = disable ]; then
		if ! is UnitFileState disabled; then
			bad "xkmsd.service is $(shown "${P[UnitFileState]:-}"), but the recipe says disable"
			u_bad=1
		fi
		if ! is ActiveState inactive; then
			bad "xkmsd.service is $(shown "${P[ActiveState]:-}"), not inactive, but the recipe says disable"
			u_bad=1
		fi
		[ "$u_bad" = 1 ] || ok "xkmsd.service is installed, not enabled and not active, as the recipe says (disable)"
	else
		if ! is UnitFileState enabled; then
			bad "xkmsd.service is $(shown "${P[UnitFileState]:-}"), but the recipe says enable"
			u_bad=1
		fi
		if [ "$u_bad" = 0 ]; then
			echo "--- scripts/platform-image-xkmsd-target-check.sh"
			XKMSD_TARGET_HOST=$host XKMSD_TARGET_SSH_OPTS=${PI_TARGET_SSH_OPTS:-} bash "$xkmsd_check"
			xrc=$?
			if [ "$xrc" = 0 ]; then
				ok "xkmsd.service is enabled, as the recipe says (enable), and the xkmsd target check passed"
			else
				bad "the xkmsd target check failed (status $xrc)"
			fi
		fi
	fi
fi
gate=$nfail

# custody_free: 0 when the configuration xkmsd.service runs on the board (read
# over ssh at the path its ExecStart names) sets no key custody and nothing
# else can supply one; otherwise a FAIL and 1. Repeated starts against a
# key-store backend, such as one in the EdgeLock enclave, may consume
# one-time-programmable counters, so such a unit is never started here. The
# keys are those go-xkms's configuration takes for custody: default_backend,
# backends and ca (test/platform_image_xkmsd_test.sh custody_ok), and any key
# named keystore. The file is judged by an allowlist, not a YAML parser: any
# top-level line but a bare 'key:' naming a key the shipped files/xkmsd.yaml
# writes is refused, with its line number.
custody_free() {
	local why="the bounded-restart check did not start xkmsd.service:" ex cfg out body l s k
	local re_exec='^\{ path=[^;]* ; argv\[\]=([^;]*) ; [^{}]*\}$'
	local re_argv='^/[^[:space:]]+[[:space:]]+--config(=|[[:space:]]+)(/[A-Za-z0-9._/-]+)$'
	load "$(rssh "systemctl show xkmsd.service -p ExecStart -p Environment -p EnvironmentFiles")"
	if [ -z "${P[ExecStart]+x}" ] || [ -z "${P[Environment]+x}" ] || [ -z "${P[EnvironmentFiles]+x}" ]; then
		bad "$why cannot read its ExecStart and environment over ssh"
		return 1
	fi
	ex=${P[ExecStart]}
	if ! [[ $ex =~ $re_exec ]] || ! [[ ${BASH_REMATCH[1]} =~ $re_argv ]]; then
		bad "$why its ExecStart is not '<binary> --config <file>' (ExecStart=$(shown "$ex"))"
		return 1
	fi
	cfg=${BASH_REMATCH[2]}
	if [[ ${P[Environment]} == *XKMS_* ]] || [ -n "${P[EnvironmentFiles]}" ]; then
		if [ -n "${P[EnvironmentFiles]}" ]; then s="EnvironmentFiles=${P[EnvironmentFiles]}"; else s="Environment=${P[Environment]}"; fi
		bad "$why its environment can override the configuration ($s)"
		return 1
	fi
	out=$(rssh "f='$cfg'
if [ -f \"\$f\" ] && c=\$(cat -- \"\$f\"); then echo CONFIG_READ=ok; printf '%s\\n' \"\$c\"; else echo CONFIG_READ=fail; fi") || out=
	case $out in
	CONFIG_READ=ok) body= ;;
	CONFIG_READ=ok$'\n'*) body=${out#*$'\n'} ;;
	*)
		bad "$why cannot read its configuration $cfg over ssh"
		return 1
		;;
	esac
	# Fail closed: a top-level line passes only as a bare 'key:' (no value,
	# no quotes, no space before the colon) naming a key the shipped
	# files/xkmsd.yaml writes; anything else is refused, so no spelling of a
	# custody key, no second document, anchor, alias, merge key or flow
	# collection can bring one in. The custody keys are named as such.
	local re_top='^([A-Za-z_][A-Za-z0-9_]*):([[:space:]].*)?$' n=0 why2 top=
	local re_ref='(^|[[:space:]])[&*!][^[:space:]]'
	why2="$why $cfg line"
	while IFS= read -r l; do
		n=$((n + 1))
		s=${l#"${l%%[![:space:]]*}"}
		case $s in '#'* | '') continue ;; esac
		case $l in
		[[:space:]]*)
			if [[ ${l%%[![:space:]]*} == *[!\ ]* ]]; then
				bad "$why2 $n refused: indented with a tab or other non-space ($(shown "$l"))"
				return 1
			fi
			if [ -z "$top" ]; then
				bad "$why2 $n refused: indented content before the first top-level key ($(shown "$l"))"
				return 1
			fi
			if [[ $s == '<<'* || $s == '?'* || $s == *[{}]* || $s =~ $re_ref ]]; then
				bad "$why2 $n refused: an anchor, alias, merge key, tag, complex key or flow mapping ($(shown "$l"))"
				return 1
			fi
			k=${s#- }
			k=${k%%:*}
			k=${k//[\"\']/}
			case ${k,,} in keystore*) ;; *) continue ;; esac
			;;
		*)
			if ! [[ $l =~ $re_top ]]; then
				case $l in
				[\"\']*) s="a quoted key" ;;
				---* | ...*) s="a document marker" ;;
				'{'* | '['*) s="a flow collection" ;;
				[\&\*\!]* | '<<'*) s="an anchor, alias, merge key or tag" ;;
				[A-Za-z_]*[[:space:]]:*) s="a space before the colon" ;;
				*) s="not a bare top-level key" ;;
				esac
				bad "$why2 $n refused: $s ($(shown "$l"))"
				return 1
			fi
			k=${BASH_REMATCH[1]}
			s=${BASH_REMATCH[2]}
			case $k in
			default_backend | backends | ca) ;;
			server | protocols | unix | logging | tls | auth | barrier | ratelimit | metrics | health | datastore | rng)
				if [ -n "${s//[[:space:]]/}" ]; then
					bad "$why2 $n refused: a value on the top-level line of $k ($(shown "$l"))"
					return 1
				fi
				top=1
				continue
				;;
			*)
				bad "$why2 $n refused: unknown top-level key $k ($(shown "$l"))"
				return 1
				;;
			esac
			;;
		esac
		bad "$why $cfg enables key custody ($k): repeated starts against a key-store backend may consume one-time-programmable counters"
		return 1
	done <<<"$body"
}

# --- 4. A failing start ends at the start limit -------------------------------
if [ "$bounded" = 1 ]; then
	if [ "$gate" -ne 0 ]; then
		bad "the bounded-restart check did not run: an earlier check failed"
	elif [ "$want_enable" != disable ]; then
		bad "the bounded-restart check needs the unit disabled (the recipe says $want_enable)"
	elif ! [[ $limit =~ ^[1-9][0-9]*$ ]]; then
		bad "${unitfile#"$root"/} has no StartLimitIntervalSec"
	elif ! custody_free; then
		: # custody_free printed the FAIL; the unit was not started
	elif answer "the bounded-restart run" "u=xkmsd.service
systemctl reset-failed \$u 2>/dev/null
systemctl start --no-block \$u && echo START=ok || echo START=fail
t=0 s=
while [ \$t -lt $limit ]; do
	s=\$(systemctl show -p ActiveState --value \$u)
	[ \"\$s\" = failed ] && break
	sleep 1
	t=\$((t + 1))
done
echo \"FINAL_STATE=\$s\"
echo \"RESULT=\$(systemctl show -p Result --value \$u)\"
echo \"ELAPSED=\$t\"
[ \"\$s\" = failed ] || { systemctl stop \$u && echo STOPPED=ok || echo STOPPED=fail; }
systemctl reset-failed \$u && echo RESET=ok || echo RESET=fail
echo \"AFTER_STATE=\$(systemctl show -p ActiveState --value \$u)\""; then
		load "$ANS"
		b_bad=0
		if ! is START ok; then
			bad "xkmsd.service could not be started for the bounded-restart check"
			b_bad=1
		elif ! is FINAL_STATE failed; then
			bad "xkmsd.service did not reach failed within ${limit} s (state $(shown "${P[FINAL_STATE]:-}")): its restarts are not bounded"
			b_bad=1
		elif ! is RESULT start-limit-hit; then
			bad "xkmsd.service failed with Result $(shown "${P[RESULT]:-}"), not start-limit-hit"
			b_bad=1
		fi
		if is STOPPED fail; then
			bad "xkmsd.service did not stop after the bounded-restart check: stop it by hand on the board"
			b_bad=1
		fi
		if ! is RESET ok || ! is AFTER_STATE inactive; then
			bad "the failed state of xkmsd.service was not reset (state $(shown "${P[AFTER_STATE]:-}"))"
			b_bad=1
		fi
		[ "$b_bad" = 1 ] || ok "one start of xkmsd.service ends failed at its start limit (${P[ELAPSED]:-?} s of ${limit} s), and the failed state was reset"
	fi
fi

# --- 5. Persistent state survives a reboot, volatile state does not -----------
pfile=${PI_TARGET_PERSIST_FILE:-${XDG_CACHE_HOME:-$HOME/.cache}/trusted-imx95/platform-image-target-check.persist}
marker_paths() { # PNAME VNAME: the remote paths of the two markers (hex names)
	printf 'P=/var/lib/xkms/.platform-image-target-check.%s\nV=/tmp/.platform-image-target-check.%s\nB=/proc/sys/kernel/random/boot_id' "$1" "$2"
}
randhex() {
	local v
	v=$(od -An -tx1 -N16 /dev/urandom) || return 1
	v=${v//[[:space:]]/}
	[[ $v =~ ^[0-9a-f]{32}$ ]] || return 1
	printf '%s' "$v"
}
record() { # BOOT: the host record of this write (BOOT empty until the board answers)
	printf 'host=%s\nboot=%s\npersist=%s\nvolatile=%s\npersist_name=%s\nvolatile_name=%s\n' "$host" "$1" "$pv" "$vv" "$pn" "$vn"
}
create_fault() { # KIND STATUS: the FAIL for a marker create the board reported as STATUS
	case $2 in
	ok) ;;
	exists) bad "an existing entry at the $1 marker name was refused; nothing was written through it" ;;
	fail) bad "the $1 marker could not be created and written" ;;
	*) bad "the board did not report the create of the $1 marker (status $(shown "$2"))" ;;
	esac
}
if [ "$persist" = write ]; then
	if [ "$gate" -ne 0 ]; then
		bad "the persist write did not run: an earlier check failed"
	elif ! pv=$(randhex) || ! vv=$(randhex) || ! pn=$(randhex) || ! vn=$(randhex); then
		bad "cannot make a marker value from /dev/urandom"
	elif ! mkdir -p "${pfile%/*}"; then
		bad "cannot make the directory of $pfile: no marker written"
	elif ! (umask 077 && set -C && record "" >"$pfile") 2>/dev/null; then
		# The record is reserved, new, before any marker exists on the board:
		# a pending record is never overwritten, so its markers stay named.
		if [ -e "$pfile" ] || [ -L "$pfile" ]; then
			bad "a persist write is already recorded in $pfile: run --persist verify first; no new marker was written"
		else
			bad "cannot record the markers in $pfile: no marker written"
		fi
	elif ! answer "the persist write" "$(marker_paths "$pn" "$vn")
echo PERSIST_PHASE=write
echo \"BOOT_ID=\$(cat \"\$B\")\"
if [ -e \"\$P\" ] || [ -L \"\$P\" ]; then wp=exists; else ( umask 077; set -C; printf '%s\n' $pv >\"\$P\" ) 2>/dev/null && wp=ok || wp=fail; fi
if [ -e \"\$V\" ] || [ -L \"\$V\" ]; then wv=exists; else ( umask 077; set -C; printf '%s\n' $vv >\"\$V\" ) 2>/dev/null && wv=ok || wv=fail; fi
sync
echo \"WRITE_PERSIST=\$wp\"
echo \"WRITE_VOLATILE=\$wv\"
if [ \"\$wp\" = ok ]; then
	if [ -L \"\$P\" ] || [ ! -f \"\$P\" ]; then echo READ_PERSIST_REFUSED=1; else echo \"READ_PERSIST=\$(cat \"\$P\")\"; fi
fi
if [ \"\$wp\$wv\" != okok ]; then
	r=ok
	if [ \"\$wp\" != exists ]; then
		rm -f \"\$P\"
		if [ -e \"\$P\" ] || [ -L \"\$P\" ]; then r=fail; fi
	fi
	if [ \"\$wv\" != exists ]; then
		rm -f \"\$V\"
		if [ -e \"\$V\" ] || [ -L \"\$V\" ]; then r=fail; fi
	fi
	echo \"REMOVED=\$r\"
fi"; then
		# Whether a marker was made is unknown: the record keeps their names.
		echo "  the record in $pfile is kept: it names the markers this write may have made; run --persist verify to remove them"
	else
		load "$ANS"
		bid=${P[BOOT_ID]:-}
		if ! is WRITE_PERSIST ok || ! is WRITE_VOLATILE ok; then
			# A refused existing entry, or a failed create or write: the board
			# removed the names it created (an existing entry is not its own and
			# stays). The record goes only once it confirms none is left.
			create_fault persistent "${P[WRITE_PERSIST]:-}"
			create_fault volatile "${P[WRITE_VOLATILE]:-}"
			if is REMOVED ok; then
				rm -f "$pfile"
			else
				echo "  the record in $pfile is kept: the board did not confirm the markers are removed; run --persist verify to remove them"
			fi
		elif ! is READ_PERSIST "$pv"; then
			[[ $bid =~ ^[0-9a-f-]+$ ]] && (umask 077 && record "$bid" >|"$pfile")
			bad "the marker under /var/lib/xkms did not read back as written; the record in $pfile is kept: run --persist verify to remove the markers"
		elif ! [[ $bid =~ ^[0-9a-f-]+$ ]]; then
			bad "cannot read the boot id of the board; the record in $pfile is kept: run --persist verify to remove the markers"
		elif ! (umask 077 && record "$bid" >|"$pfile"); then
			bad "cannot record the boot id in $pfile; it still names the markers: run --persist verify to remove them"
		else
			ok "markers written under /var/lib/xkms and /tmp; recorded in $pfile"
			echo "NEXT: reboot the board; this script does not. Run:"
			printf '  ssh %s-- %s reboot\n' "${PI_TARGET_SSH_OPTS:+$PI_TARGET_SSH_OPTS }" "$host"
			echo "then, once it is up again: PI_TARGET_HOST=$host make platform-image-target-check ARGS='--persist verify'"
		fi
	fi
elif [ "$persist" = verify ]; then
	declare -A R=()
	if [ -r "$pfile" ]; then
		while IFS= read -r l; do
			case $l in *=*) R[${l%%=*}]=${l#*=} ;; esac
		done <"$pfile"
	fi
	# The record goes only once the board confirms both markers are gone; on
	# any other outcome it stays, so a later --persist verify can retry.
	kept="the record in $pfile is kept: run --persist verify again"
	if ! [[ ${R[persist]:-} =~ ^[0-9a-f]{32}$ && ${R[persist_name]:-} =~ ^[0-9a-f]{32}$ && ${R[volatile_name]:-} =~ ^[0-9a-f]{32}$ && ${R[boot]:-} =~ ^[0-9a-f-]*$ ]]; then
		bad "no persist write for $host is recorded in $pfile: run --persist write first"
	elif [ "${R[host]:-}" != "$host" ]; then
		bad "the persist write recorded in $pfile is for $(shown "${R[host]:-}"), not $host: the record is kept; run --persist verify with that destination"
	elif ! answer "the persist read-back" "$(marker_paths "${R[persist_name]}" "${R[volatile_name]}")
echo PERSIST_PHASE=verify
b=\$(cat \"\$B\")
echo \"BOOT_ID=\$b\"
if [ -n \"${R[boot]}\" ] && [ \"\$b\" = \"${R[boot]}\" ]; then echo REMOVED=kept; exit 0; fi
if [ -L \"\$P\" ]; then echo READ_PERSIST_SYMLINK=1; elif [ -f \"\$P\" ]; then echo \"READ_PERSIST=\$(cat \"\$P\")\"; else echo READ_PERSIST_MISSING=1; fi
if [ -e \"\$V\" ] || [ -L \"\$V\" ]; then echo VOLATILE_PRESENT=1; else echo VOLATILE_PRESENT=0; fi
rm -f \"\$P\" \"\$V\"
if [ -e \"\$P\" ] || [ -L \"\$P\" ] || [ -e \"\$V\" ] || [ -L \"\$V\" ]; then echo REMOVED=fail; else echo REMOVED=ok; fi"; then
		echo "  $kept"
	else
		load "$ANS"
		p_bad=0
		if is REMOVED kept; then
			# Not rebooted: the markers stay on the board for the retry.
			bad "the board did not reboot since the persist write (boot id $(shown "${P[BOOT_ID]:-}")); the markers are left in place and $kept after a reboot"
		else
			if ! [[ ${P[BOOT_ID]:-} =~ ^[0-9a-f-]+$ ]]; then
				bad "cannot read the boot id of the board: a reboot cannot be confirmed"
				p_bad=1
			elif [ -z "${R[boot]:-}" ]; then
				bad "the boot id at the persist write was not recorded: a reboot cannot be confirmed"
				p_bad=1
			fi
			if is READ_PERSIST_SYMLINK 1; then
				bad "the marker under /var/lib/xkms is a symlink: refused, not read"
				p_bad=1
			elif is READ_PERSIST_MISSING 1; then
				bad "the marker under /var/lib/xkms is lost after the reboot"
				p_bad=1
			elif ! is READ_PERSIST "${R[persist]}"; then
				bad "the marker under /var/lib/xkms changed across the reboot"
				p_bad=1
			fi
			if ! is VOLATILE_PRESENT 0; then
				bad "the marker in /tmp survived the reboot: /tmp is not volatile"
				p_bad=1
			fi
			if is REMOVED ok; then
				rm -f "$pfile"
				[ "$p_bad" = 1 ] || ok "the /var/lib/xkms marker read back unchanged after a reboot, the /tmp marker is gone; both removed"
			else
				bad "the markers were not removed from the board (/var/lib/xkms/.platform-image-target-check.${R[persist_name]}); $kept"
			fi
		fi
	fi
fi

summary

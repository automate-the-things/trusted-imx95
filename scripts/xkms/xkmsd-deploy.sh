#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2153,SC2012,SC2029 # the r_* functions run on the board: their variables come from the header board() sends; the client-side expansion in the upload is intended
# Deploy an xkmsd build to the board with a backup, a health check and an
# automatic rollback.
#
#   scripts/xkms/xkmsd-deploy.sh [--dry-run] [--unseal-file <file>] <ssh target> <build dir>
#   scripts/xkms/xkmsd-deploy.sh --rollback <stamp> [--dry-run] <ssh target>
#   scripts/xkms/xkmsd-deploy.sh --unseal-only --unseal-file <file> [--dry-run] <ssh target>
#   scripts/xkms/xkmsd-deploy.sh --barrier-status [--dry-run] <ssh target>
#
# Runs from a host that can ssh to the board as root. The board-side steps
# are the r_* functions below: they are sent over ssh on stdin, so nothing
# needs installing on the board. They print paths, hashes and reasons only:
# no configuration, key or unseal material is ever read out or printed.
#
# The health check follows the ui: line of the build's manifest.txt: a build
# with the console must serve it at /ui/, one with ui: none must answer 404
# there to the admin client certificate. A sealed daemon may answer 503, and
# the console is then not checked. After a rollback the answer of /ui/ is printed and not judged.
#
# Environment (all optional):
#   XKMS_SSH_OPTS     ssh options, in place of the default ones
#                     (-o BatchMode=yes -o ConnectTimeout=10)
#   XKMS_KEEP         backups to keep (default 5)
#   XKMS_HEALTH_WAIT  seconds to wait for the unit and its listener (30)
#   XKMS_SETTLE       seconds the unit must stay up after the check (3)
#   XKMS_MIN_FREE_KB  free space to leave after the backup, in KiB (51200)
#   XKMS_PORT         TCP port of the daemon's HTTPS REST listener (default
#                     8443; never the gRPC one, 9443); the board needs one of
#                     ss, netstat or /proc/net/tcp{,6}
#   XKMS_UI_HOST      host the probes use instead of the listener's own address
#   XKMS_STAMP        backup name (default: the UTC time now); tests set it
#   XKMS_FAKE_ROOT    prefix for every board path; tests only, empty on a board
set -uo pipefail

usage() {
	cat <<'EOF'
usage: xkmsd-deploy.sh [--dry-run] [--unseal-file <file>] <ssh target> <build dir>
       xkmsd-deploy.sh --rollback <stamp> [--dry-run] <ssh target>
       xkmsd-deploy.sh --unseal-only --unseal-file <file> [--dry-run] <ssh target>
       xkmsd-deploy.sh --barrier-status [--dry-run] <ssh target>

Install build/xkms/<commit>/xkmsd on the board. Its manifest.txt must hold the
commit, the hash and one ui: line, else nothing is sent:
  1. preflight: board reachable, unit exists, enough disk
  2. upload the binary beside the old one; check its hash and --version
  3. stop xkmsd; back up /usr/local/bin/xkmsd, /etc/xkms and /var/lib/xkms
     to /var/backups/xkms/<UTC stamp>/ with a SHA256SUMS list
  4. install the new binary and start the unit
  5. health check: unit active, a listener owned by the daemon, the version
     names the build's go-xkms commit, and the unit stays up; then, on the
     listener's own address (not loopback), GET /v1/barrier/status (every
     restart re-seals: with --unseal-file the passphrase is POSTed to
     /v1/barrier/unseal with the board's admin client certificate, and a
     failed unseal rolls back; without --unseal-file a sealed barrier is
     reported, not a failure) and GET /ui/ must answer 200 with a <title>
     for a build with the console, or 404 for a headless one, whose manifest
     says ui: none. The request for a headless build carries the admin client
     certificate. While the barrier is sealed 503 passes too, for both kinds,
     and the console is reported as not checked. The probes go to the REST
     listener, XKMS_PORT (default 8443), not the gRPC one. Every request
     checks the server, never skipping the check: while the barrier is sealed xkmsd serves its
     persisted self-signed bootstrap certificate, so the sealed-window
     requests (barrier status, unseal) pin that certificate,
     /var/lib/xkms/storage/unified-tls/cert.pem. That certificate names the
     board (its subject CN, or a SAN DNS name), not an address, so those
     requests go to https://<that name>:<port>/ with curl --resolve to the
     listener's address (openssl on the board reads the name; a certificate
     without a usable name is refused, the passphrase unsent); once it answers
     "sealed":false every request (the status re-check, /ui/) checks against
     the board's CA bundle, /var/lib/xkms/storage/unified-tls/ca-bundle.pem.
     On freshly initialised data (after xkmsd init) the CA bundle appears
     only after the first unseal: the sealed window pins the bootstrap
     certificate, the unseal waits for the CA bundle, and a sealed barrier
     without it is reported with /ui/ checked through the bootstrap pin.
     With neither file
     nothing is sent and the deploy rolls back
  6. a failure or an interruption (Ctrl-C, a lost terminal, a TERM signal)
     from the install on restores the backup and restarts xkmsd; an earlier
     one installs nothing, and starts xkmsd again if it was stopped. The
     step running on the board ends first, which can take a while. Once step
     5 has passed, an interruption changes nothing: the deploy finishes.
     The restored build is checked by its unit, listener and version; its
     answer to GET /ui/ is printed and not judged, with --rollback too,
     because a backup does not say whether its build has the console
Exit status: 0 done, 1 a failure, 2 usage; after an interruption 129 (HUP),
130 (INT, Ctrl-C) or 143 (TERM), whether or not the restore worked: read the
last lines. KILL, a lost network or a power cut cannot be caught: the board
stays as it was at that moment, and --rollback <stamp> is then the way back.
The newest XKMS_KEEP backups are kept, 5 by default. xkmsd has no config
validate mode: the config is checked by the start itself, and a bad one fails
step 5.

  --unseal-file <f>   a local file (mode 600, yours) whose first line is the
                      barrier passphrase (the SO PIN); curl on the board sends
                      it from the ssh session's stdin, never from argv or a file
  --rollback <stamp>  restore that backup and restart; no build dir needed
  --unseal-only       with --unseal-file: unseal the running daemon (step 5's
                      unseal and barrier check only; no stop, install or
                      backup); exit 0 when the barrier ends unsealed
  --barrier-status    print the barrier status (sealed or unsealed); exit 0
                      on an answer, 1 on none; sends nothing else
  --dry-run           print the plan; contact nothing

XKMS_UI_HOST replaces the address the probes use, whatever address the daemon
listens on. An address literal of a family the listener does not accept (IPv6
for an IPv4-only listener, or the reverse) is refused, and that check fails.
EOF
}

die() {
	echo "xkmsd-deploy: $*" >&2
	exit 1
}

usage_err() {
	echo "xkmsd-deploy: $1 (see --help)" >&2
	exit 2
}

# ---------------------------------------------------------------------------
# Board side. Sent over ssh; keep to POSIX tools a board has.
# ---------------------------------------------------------------------------

r_init() {
	BIN="$R/usr/local/bin/xkmsd"
	NEWBIN="$R/usr/local/bin/.xkmsd.new"
	ETC="$R/etc/xkms"
	VAR="$R/var/lib/xkms"
	BK="$R/var/backups/xkms"
	ADMINCERT="$R/var/lib/xkms/storage/admin-cert.pem"
	ADMINKEY="$R/var/lib/xkms/storage/admin-key.pem"
	# the board's own CA bundle (the served certificate chains to it once the
	# barrier is unsealed), the CA board-ctl.sh trusts
	TLSCA="$R/var/lib/xkms/storage/unified-tls/ca-bundle.pem"
	# while sealed, xkmsd serves its persisted self-signed bootstrap
	# certificate, which does not chain to the bundle: the sealed-window
	# requests pin that certificate itself
	BOOTCA="$R/var/lib/xkms/storage/unified-tls/cert.pem"
	umask 077
}

r_sums() { # r_sums <dir>: the per-file SHA-256 list of a tree, sorted by path
	(cd "$1" && find . -type f -exec sha256sum {} + | LC_ALL=C sort --key=2)
}

r_treesum() { r_sums "$1" | sha256sum | cut -d' ' -f1; }

r_fs() { df -Pk "$1" | tail -n 1 | tr -s ' ' | cut -d' ' -f6; } # r_fs <path>: its mount point

r_free() { df -Pk "$1" | tail -n 1 | tr -s ' ' | cut -d' ' -f4; } # r_free <path>: KiB free there

r_mounts() { # every mount point on the board, one per line
	if command -v findmnt >/dev/null 2>&1; then
		findmnt -rn -o TARGET
	else
		local _a _b _c _d mp _e
		while read -r _a _b _c _d mp _e; do printf '%s\n' "$mp"; done </proc/self/mountinfo
	fi
}

r_mounted() { # r_mounted <path>...: prints each mount point at or under a path; fails if none
	local m p hit=1
	while IFS= read -r m; do
		for p in "$@"; do
			case $m in "$p" | "$p"/*)
				echo "$m"
				hit=0
				break
				;;
			esac
		done
	done < <(r_mounts)
	return "$hit"
}

r_mountcheck() { # r_mountcheck <who>: refuse when a path a rollback swaps is or holds a mount point
	local m
	# The mount table holds resolved paths, so each path is checked as given
	# and resolved.
	m=$(r_mounted "$BIN" "$ETC" "$VAR" "$(r_real "$BIN")" "$(r_real "$ETC")" "$(r_real "$VAR")") || return 0
	echo "$1: ${m//$'\n'/, } is a mount point at or under $BIN, $ETC or $VAR. A rollback replaces those whole and cannot replace a mount point; move the state off the mount (or unmount it) first. xkmsd was not stopped."
	return 1
}

r_real() { # r_real <path>: the path with every symlink resolved, or as given when that fails
	readlink -f -- "$1" 2>/dev/null || printf '%s\n' "$1"
}

r_links() { # r_links <path>...: prints each symlink that is a path, a directory above it (below $R) or inside it; fails if none
	local p q hit=1
	for p in "$@"; do
		q=$p
		while [ -n "$q" ] && [ "$q" != "$R" ]; do
			if [ -L "$q" ]; then
				echo "$q"
				hit=0
			fi
			q=${q%/*}
		done
		if [ -d "$p" ] && [ ! -L "$p" ]; then
			while IFS= read -r q; do
				echo "$q"
				hit=0
			done < <(find "$p" -type l)
		fi
	done
	return "$hit"
}

r_linkcheck() { # r_linkcheck <who>: refuse when a path a rollback swaps is, sits under or holds a symlink
	local l
	l=$(r_links "$BIN" "$ETC" "$VAR") || return 0
	echo "$1: ${l//$'\n'/, } is a symlink at, above or inside $BIN, $ETC or $VAR. The backup would copy the link and not what it points to, and a rollback would put back only the link; replace it with the real file or directory first. xkmsd was not stopped."
	return 1
}

r_stop() { # r_stop <who>: stop the unit, then prove nothing of it still runs
	local p c
	systemctl stop "$UNIT" || { echo "$1: systemctl stop $UNIT failed"; return 1; }
	if systemctl is-active --quiet "$UNIT"; then
		echo "$1: $UNIT still active after stop"
		return 1
	fi
	p=$(systemctl show -p MainPID --value "$UNIT" 2>/dev/null)
	[ "${p:-0}" = 0 ] || { echo "$1: $UNIT still has MainPID $p after stop"; return 1; }
	for p in "$R"/proc/[0-9]*/comm; do
		[ -r "$p" ] || continue
		read -r c <"$p" 2>/dev/null || continue
		[ "$c" != xkmsd ] || { echo "$1: an xkmsd process (pid $(basename "${p%/comm}")) still runs after stop"; return 1; }
	done
}

r_preflight() { # r_preflight <new binary KiB>
	r_init
	command -v systemctl >/dev/null || { echo "board: no systemctl"; return 1; }
	type ss >/dev/null 2>&1 || type netstat >/dev/null 2>&1 || [ -r "$R/proc/net/tcp" ] || [ -r "$R/proc/net/tcp6" ] ||
		{ echo "board: none of ss, netstat or /proc/net/tcp{,6}, cannot check the listener"; return 1; }
	systemctl cat "$UNIT" >/dev/null 2>&1 || { echo "board: unit $UNIT does not exist"; return 1; }
	[ -x "$BIN" ] || { echo "board: $BIN is missing"; return 1; }
	[ -d "$ETC" ] || { echo "board: $ETC is missing"; return 1; }
	[ -d "$VAR" ] || { echo "board: $VAR is missing"; return 1; }
	r_linkcheck "board: refusing to deploy" || return 1
	r_mountcheck "board: refusing to deploy" || return 1
	mkdir -p "$BK" && chmod 700 "$BK" || { echo "board: cannot create $BK"; return 1; }
	# What each filesystem must hold at once: the backup copy in $BK; the staged
	# binary beside $BIN; and the copy of each tree that a rollback makes beside
	# the live one before it swaps them (the live tree still exists then).
	local kb ke kv reqs fs want f k
	kb=$(du -sk "$BIN" | cut -f1) ke=$(du -sk "$ETC" | cut -f1) kv=$(du -sk "$VAR" | cut -f1)
	reqs="$(r_fs "$BK") $((kb + ke + kv))
$(r_fs "$BIN") $(($1 + kb))
$(r_fs "$ETC") $ke
$(r_fs "$VAR") $kv"
	for fs in $(printf '%s\n' "$reqs" | cut -d' ' -f1 | LC_ALL=C sort -u); do
		want=0
		while read -r f k; do [ "$f" != "$fs" ] || want=$((want + k)); done <<<"$reqs"
		free=$(r_free "$fs")
		[ "${free:-0}" -ge $((want + MINKB)) ] || {
			echo "board: $free KiB free on $fs, need $((want + MINKB)) KiB (backup, staged binary and the copies a rollback makes)"
			return 1
		}
		echo "board: $fs has $free KiB free, $want KiB reserved for backup, install and rollback"
	done
	echo "board: preflight ok"
}

r_stage() { # r_stage <sha256> <go-xkms commit>: the uploaded binary is what we meant
	r_init
	got=$(sha256sum "$NEWBIN" | cut -d' ' -f1)
	[ "$got" = "$1" ] || { rm -f "$NEWBIN"; echo "board: upload hash $got, expected $1"; return 1; }
	chmod 755 "$NEWBIN"
	v=$("$NEWBIN" --version 2>&1) || { rm -f "$NEWBIN"; echo "board: the new binary does not run here"; return 1; }
	case $v in
	*"$2"*) ;;
	*) rm -f "$NEWBIN"; echo "board: the new binary's version does not name $2"; return 1 ;;
	esac
	echo "board: staged $NEWBIN sha256 $got"
}

r_unstage() { r_init; rm -f "$NEWBIN" || { echo "board: cannot remove the staged $NEWBIN"; return 1; }; }

r_backup() { # r_backup <stamp>: with xkmsd stopped
	r_init
	d="$BK/$1"
	[ ! -e "$d" ] || { echo "board: backup $d already exists"; return 1; }
	if systemctl is-active --quiet "$UNIT"; then was=active; else was=inactive; fi
	"$BIN" --version >"$BK/.version.$$" 2>&1 || true
	r_stop board || { rm -f "$BK/.version.$$"; return 1; }
	mkdir "$d" && cp -a "$BIN" "$d/xkmsd" && cp -a "$ETC" "$d/etc-xkms" &&
		cp -a "$VAR" "$d/var-lib-xkms" || {
		echo "board: backup copy failed (disk?)"
		rm -rf "$d" "$BK/.version.$$"
		return 1
	}
	mv "$BK/.version.$$" "$d/VERSION"
	echo "$was" >"$d/WAS_ACTIVE"
	{
		(cd "$d" && sha256sum xkmsd)
		(cd "$d" && find etc-xkms var-lib-xkms -type f -exec sha256sum {} + | LC_ALL=C sort --key=2)
	} >"$d/SHA256SUMS"
	(cd "$d" && sha256sum -c --quiet SHA256SUMS) || {
		echo "board: backup does not verify"
		rm -rf "$d"
		return 1
	}
	echo "board: backup $d ($(wc -l <"$d/SHA256SUMS") files, list $d/SHA256SUMS)"
}

r_install() {
	r_init
	mv -f "$NEWBIN" "$BIN" || { echo "board: cannot install $BIN"; return 1; }
	echo "board: installed $BIN sha256 $(sha256sum "$BIN" | cut -d' ' -f1)"
}

r_start() { systemctl start "$UNIT" || { echo "board: systemctl start $UNIT failed"; return 1; }; }

r_sockaddr() { # r_sockaddr <pid>: local address of pid's first LISTEN socket (on port $PORT when set), from ss, then netstat
	local p=$1 line a
	if type ss >/dev/null 2>&1; then
		while read -r line; do
			[[ $line == *"pid=$p,"* ]] || continue
			[ -z "${PORT:-}" ] || [[ $line == *":$PORT "* ]] || continue
			read -r _ _ _ a _ <<<"$line"
			echo "$a"
			return 0
		done < <(ss -ltnp 2>/dev/null)
	fi
	if type netstat >/dev/null 2>&1; then
		while read -r line; do
			[[ $line == *" $p/"* ]] || continue
			[ -z "${PORT:-}" ] || [[ $line == *":$PORT "* ]] || continue
			read -r _ _ _ a _ <<<"$line"
			echo "$a"
			return 0
		done < <(netstat -ltnp 2>/dev/null)
	fi
	return 1
}

r_listening() { # r_listening <pid>: a LISTEN socket owned by pid (on port $PORT when set)
	local p=$1 t la st ino hp
	r_sockaddr "$p" >/dev/null && return 0
	hp=""
	[ -z "${PORT:-}" ] || hp=$(printf '%04X' "$PORT")
	for t in tcp tcp6; do
		[ -r "$R/proc/net/$t" ] || continue
		while read -r _ la _ st _ _ _ _ _ ino _; do
			[ "$st" = 0A ] || continue
			[ -z "$hp" ] || [ "${la##*:}" = "$hp" ] || continue
			r_owns "$p" "$ino" && return 0
		done <"$R/proc/net/$t"
	done
	return 1
}

r_owns() { # r_owns <pid> <inode>: the socket inode is one of pid's open files
	local f
	[ -n "$2" ] && [ "$2" != 0 ] || return 1
	for f in "$R/proc/$1/fd/"*; do
		[ "$(readlink "$f" 2>/dev/null)" = "socket:[$2]" ] && return 0
	done
	return 1
}

r_curl() { # r_curl <curl args>: HTTPS to xkmsd, the server checked against CURLCA (default the CA bundle); the check is never skipped
	local ca n x hp h port path
	local -a pin=() uargs=()
	r_init
	ca=${CURLCA:-$TLSCA}
	[ -s "$ca" ] || return 77
	if [ "$ca" = "$BOOTCA" ]; then
		# the bootstrap certificate names the board, not its address: the
		# URL carries that name and curl connects it to the listener's
		# address, so the name check still runs against the pinned cert
		n=$(r_bootname "$ca") || return 78
		for x in "$@"; do
			case $x in
			https://*)
				hp=${x#https://}
				hp=${hp%%/*}
				path=${x#"https://$hp"}
				port=${hp##*:}
				h=${hp%:*}
				case $h in
				"$n") ;;                                            # already the name
				\[*\]) pin=(--resolve "$n:$port:$h") ;;            # an IPv6 literal
				*[!0-9.]*) pin=(--connect-to "$n:$port:$h:$port") ;; # another host name
				*) pin=(--resolve "$n:$port:$h") ;;                # an IPv4 literal
				esac
				x="https://$n:$port$path"
				;;
			esac
			uargs+=("$x")
		done
		set -- "${uargs[@]}"
	fi
	# xkmsd is probed by its own address: a proxy in the environment is never used
	# -q, which curl honours only as the first argument: no default curl configuration file is read
	curl -q -s --noproxy '*' --cacert "$ca" "${pin[@]}" "$@"
}

r_bootname() { # r_bootname <cert>: the host name the cert proves (first SAN DNS name, else the subject CN); 1 when it has none
	local n="" line
	type openssl >/dev/null 2>&1 || { echo "the bootstrap certificate needs openssl on the board to read its name" >&2; return 1; }
	while IFS= read -r line; do
		line=${line//[[:space:]]/}
		case $line in DNS:*) n=${line#DNS:}; n=${n%%,*}; break ;; esac
	done < <(openssl x509 -in "$1" -noout -ext subjectAltName 2>/dev/null | tr ',' '\n')
	if [ -z "$n" ]; then
		while IFS= read -r line; do
			case $line in *commonName*=*) n=${line#*=}; n=${n//[[:space:]]/}; break ;; esac
		done < <(openssl x509 -in "$1" -noout -subject -nameopt multiline 2>/dev/null)
	fi
	# a name curl can check: letters, digits, dots and hyphens only
	case $n in "" | *[!A-Za-z0-9.-]* | .* | -*)
		echo "the bootstrap certificate $1 has no host name to check the server against" >&2
		return 1 ;;
	esac
	echo "$n"
}

r_health() { # r_health [<go-xkms commit>]
	r_init
	i=0
	pid=0
	while [ "$i" -lt "$WAIT" ]; do
		if systemctl is-active --quiet "$UNIT"; then
			pid=$(systemctl show -p MainPID --value "$UNIT" 2>/dev/null)
			if [ "${pid:-0}" != 0 ]; then
				r_listening "$pid" && break
			fi
		fi
		pid=0
		i=$((i + 1))
		sleep 1
	done
	if [ "$pid" = 0 ]; then
		systemctl is-active --quiet "$UNIT" || { echo "health: $UNIT is not active"; return 1; }
		echo "health: $UNIT is active but no listener of its own after ${WAIT}s"
		return 1
	fi
	echo "health: $UNIT active, listener owned by pid $pid"
	if [ -n "${1:-}" ]; then
		v=$("$BIN" --version 2>&1) || { echo "health: $BIN --version failed"; return 1; }
		case $v in
		*"$1"*) echo "health: version names $1" ;;
		*) echo "health: installed binary does not report $1"; return 1 ;;
		esac
	fi
	sleep "$SETTLE"
	systemctl is-active --quiet "$UNIT" || { echo "health: $UNIT died within ${SETTLE}s"; return 1; }
	[ "$(systemctl show -p MainPID --value "$UNIT")" = "$pid" ] || {
		echo "health: $UNIT restarted within ${SETTLE}s (crash loop)"
		return 1
	}
	echo "health: ok"
}

r_addr() { # r_addr: host:port the daemon's listener binds (UIHOST overrides the host)
	local p a="" la st hx port h ino t fam=""
	p=$(systemctl show -p MainPID --value "$UNIT" 2>/dev/null)
	[ "${p:-0}" != 0 ] || return 1
	a=$(r_sockaddr "$p") || a=""
	for t in tcp tcp6; do
		[ -z "$a" ] && [ -r "$R/proc/net/$t" ] || continue
		while read -r _ la _ st _ _ _ _ _ ino _; do
			[ "$st" = 0A ] || continue
			hx=${la%%:*}
			port=$((16#${la##*:}))
			[ -z "${PORT:-}" ] || [ "$port" = "$PORT" ] || continue
			[ ${#hx} = 8 ] || [ ${#hx} = 32 ] || continue
			# only a socket xkmsd holds open, never another daemon's listener
			r_owns "$p" "$ino" || continue
			a="$(r_hexaddr "$hx"):$port"
			break
		done <"$R/proc/net/$t"
	done
	if [ -z "$a" ]; then
		# nothing found: XKMS_UI_HOST with XKMS_PORT still names the listener
		# r_health already saw
		[ -n "${UIHOST:-}" ] && [ -n "${PORT:-}" ] || return 1
		echo "$(r_uihost):$PORT"
		return 0
	fi
	port=${a##*:}
	h=${a%:*}
	# the listener's address family: 4, 6, or 46/64 (either, the first one
	# preferred). ss prints a dual-stack wildcard as * and an IPV6_V6ONLY one
	# as [::]; netstat and /proc show both as ::, so those prefer IPv6, which
	# either kind accepts.
	case $h in
	"*") fam=46 ;;
	"[::]") fam=6 ;;
	"::" | "") fam=64 ;;
	esac
	h=${h#\[}
	h=${h%\]}
	case $h in ::ffff:*.*) h=${h#::ffff:} ;; esac # an IPv4-mapped bind is IPv4
	[ -n "$fam" ] || case $h in *:*) fam=6 ;; *) fam=4 ;; esac
	case $h in
	"0.0.0.0" | "*" | "::" | "")
		# a wildcard bind: the board's first address of the listener's family
		case $fam in
		4) h=$(r_hostaddr 4) || h="" ;;
		46) h=$(r_hostaddr "4 6") || h="[::1]" ;;
		6) h=$(r_hostaddr 6) || h="[::1]" ;;
		*) h=$(r_hostaddr "6 4") || h="[::1]" ;;
		esac
		;;
	*:*) h="[$h]" ;; # an IPv6 literal goes in brackets in a URL
	esac
	if [ -n "${UIHOST:-}" ]; then
		# an address literal must be one the listener accepts
		case $fam:$UIHOST in
		4:*:*) echo "XKMS_UI_HOST $UIHOST is IPv6; the listener is IPv4 only" >&2; return 1 ;;
		6:*[!0-9.]*) ;;
		6:*) echo "XKMS_UI_HOST $UIHOST is IPv4; the listener is IPv6 only" >&2; return 1 ;;
		esac
		h=$(r_uihost)
	fi
	[ -n "$h" ] || return 1
	echo "$h:$port"
}
r_hostaddr() { # r_hostaddr "<families>": the board's first global address of family 4 or 6, tried in the order given; IPv6 bracketed
	local f x all
	all=$(hostname -I 2>/dev/null) || all="" # BusyBox hostname has no -I
	for f in $1; do
		for x in $all; do
			case $f:$x in
			4:*:*) ;;
			4:*.*) echo "$x"; return 0 ;;
			6:[Ff][Ee]80:*) ;; # link-local needs a zone; never in a URL
			6:*:*) echo "[$x]"; return 0 ;;
			esac
		done
		type ip >/dev/null 2>&1 || continue
		x=""
		read -r _ _ _ x _ < <(ip -"$f" -o addr show scope global 2>/dev/null) || :
		x=${x%/*}
		[ -n "$x" ] || continue
		if [ "$f" = 6 ]; then echo "[$x]"; else echo "$x"; fi
		return 0
	done
	return 1
}
r_uihost() { # r_uihost: UIHOST for a URL (an IPv6 literal in brackets)
	case $UIHOST in *:*) echo "[$UIHOST]" ;; *) echo "$UIHOST" ;; esac
}
r_hexaddr() { # r_hexaddr <hex>: a /proc/net/tcp{,6} local address as text
	local hx=$1 w i g=""
	if [ ${#hx} = 8 ]; then
		echo "$((16#${hx:6:2})).$((16#${hx:4:2})).$((16#${hx:2:2})).$((16#${hx:0:2}))"
		return
	fi
	# tcp6: four 32-bit words, each in host (little-endian) byte order
	case $hx in
	00000000000000000000000000000000) echo "::"; return ;;
	0000000000000000FFFF0000*) echo "::ffff:$(r_hexaddr "${hx:24:8}")"; return ;;
	esac
	for i in 0 8 16 24; do
		w=${hx:i:8}
		w=${w:6:2}${w:4:2}${w:2:2}${w:0:2}
		g="$g:$(printf '%x' "$((16#${w:0:4}))"):$(printf '%x' "$((16#${w:4:4}))")"
	done
	echo "${g#:}"
}

r_sealed() { # r_sealed <addr>: prints "false", or "true <CA file that verified the server>"; 1 on no answer, 2 (reason printed) when the bootstrap cert names no host
	local s ca rc
	r_init
	# the status answers 401 without the admin client certificate. A transfer
	# curl did not finish, or any code but 200, is no answer. The CA bundle is
	# tried first; a sealed daemon serves its bootstrap certificate instead,
	# and only a "sealed":true is taken through that pin.
	for ca in "$TLSCA" "$BOOTCA"; do
		s=$(CURLCA=$ca r_curl --max-time 5 -w '\n%{http_code}' --cert "$ADMINCERT" --key "$ADMINKEY" "https://$1/v1/barrier/status" 2>/dev/null) || {
			rc=$?
			[ "$rc" = 78 ] || continue
			# shellcheck disable=SC2069 # the reason (stderr) is the output; stdout is dropped
			r_bootname "$ca" 2>&1 >/dev/null
			return 2
		}
		[ "${s##*$'\n'}" = 200 ] || continue
		s=${s%$'\n'*}
		s=${s//[[:space:]]/}
		case $ca:$s in
		*'"sealed":true'*) echo "true $ca"; return 0 ;;
		"$TLSCA":*'"sealed":false'*) echo false; return 0 ;;
		esac
	done
	return 1
}

r_unseal() { # r_unseal: the passphrase is the next line of this session's stdin
	local pp a i s code rc why=""
	IFS= read -r pp || [ -n "$pp" ] || { echo "unseal: failed (no passphrase on stdin)"; return 1; }
	r_init
	# fail closed: the passphrase goes only to a server its certificate
	# proves, the CA bundle or, while sealed, the pinned bootstrap
	# certificate (r_sealed). Freshly initialised data has no CA bundle
	# until the first unseal: the bootstrap pin is then the only anchor.
	[ -s "$TLSCA" ] || [ -s "$BOOTCA" ] || {
		pp=""
		echo "unseal: failed (no bootstrap certificate at /var/lib/xkms/storage/unified-tls/cert.pem and no board CA bundle at /var/lib/xkms/storage/unified-tls/ca-bundle.pem; the passphrase was not sent)"
		return 1
	}
	[ -s "$TLSCA" ] || why="no board CA bundle at /var/lib/xkms/storage/unified-tls/ca-bundle.pem; "
	a=$(r_addr) || { echo "unseal: failed (no listener address for $UNIT)"; return 1; }
	i=0
	while [ "$i" -lt "$WAIT" ]; do
		s=$(r_sealed "$a") && break
		[ $? = 2 ] && { pp=""; echo "unseal: failed ($s; ${why}the passphrase was not sent)"; return 1; }
		i=$((i + 1))
		sleep 1
	done
	case ${s:-} in
	false) echo "unseal: barrier already unsealed"; return 0 ;;
	"true "?*) ;;
	*) pp=""; echo "unseal: failed (no barrier status from https://$a after ${WAIT}s; ${why}the passphrase was not sent)"; return 1 ;;
	esac
	# go-xkms takes {"secret":"<base64 of the passphrase>"} from the admin
	# client. printf is a builtin: the passphrase and the body reach base64
	# and curl on pipes, never in an argv. The POST pins the certificate the
	# sealed status was verified against (the bootstrap one while sealed).
	code=$( { printf '{"secret":"'; printf '%s' "$pp" | base64 -w0; printf '"}'; } |
		CURLCA=${s#true } r_curl --max-time 10 --cert "$ADMINCERT" --key "$ADMINKEY" -o /dev/null -w '%{http_code}' \
			-H 'Content-Type: application/json' --data-binary @- "https://$a/v1/barrier/unseal" 2>/dev/null) ||
		{ rc=$?; pp=""; echo "unseal: failed (curl exit $rc${code:+, http $code})"; return 1; }
	pp=""
	case $code in 2??) ;; *) echo "unseal: failed (${code:-no answer})"; return 1 ;; esac
	i=0
	while [ "$i" -lt "$WAIT" ]; do
		[ "$(r_sealed "$a")" = false ] && { echo "unseal: barrier unsealed"; return 0; }
		i=$((i + 1))
		sleep 1
	done
	# the "sealed":false is only taken through the CA bundle, which freshly
	# initialised data gains at the first unseal
	[ -s "$TLSCA" ] || { echo "unseal: failed (no board CA bundle at /var/lib/xkms/storage/unified-tls/ca-bundle.pem ${WAIT}s after the unseal)"; return 1; }
	echo "unseal: failed (barrier still sealed ${WAIT}s after the unseal)"
	return 1
}

r_barrier() { # r_barrier <1 when unsealed by this run|0>: the barrier part of r_probe; sets the caller's a and s
	local why=""
	r_init
	# the CA bundle, or the bootstrap certificate the sealed window pins:
	# freshly initialised data has no CA bundle until the first unseal
	[ -s "$TLSCA" ] || [ -s "$BOOTCA" ] || { echo "health: no board CA bundle at /var/lib/xkms/storage/unified-tls/ca-bundle.pem and no bootstrap certificate at /var/lib/xkms/storage/unified-tls/cert.pem to check the server against"; return 1; }
	[ -s "$TLSCA" ] || why=" (no board CA bundle at /var/lib/xkms/storage/unified-tls/ca-bundle.pem)"
	a=$(r_addr) || { echo "health: no listener address for $UNIT"; return 1; }
	s=$(r_sealed "$a") || {
		[ $? = 2 ] && { echo "health: $s$why"; return 1; }
		echo "health: no barrier status from https://$a/v1/barrier/status$why"
		return 1
	}
	if [ "$s" != false ]; then
		[ "$1" = 0 ] || { echo "health: barrier still sealed after the unseal"; return 1; }
		echo "health: barrier sealed; unseal with --unseal-file or the UI"
	else
		echo "health: barrier unsealed"
	fi
}

r_unseal_only() { # r_unseal_only: r_unseal (the passphrase is the next stdin line), then the barrier check
	local a s
	r_unseal && r_barrier 1
}

r_probe() { # r_probe <1 when unsealed by this deploy|0> <console|none>: barrier status and /ui/, by the build's kind
	local a s out code rc ca
	local -a auth=()
	r_barrier "$1" || return 1
	# a transfer curl did not finish is a failed check, whatever arrived
	# first. A sealed daemon still serves its bootstrap certificate, so the UI
	# check pins the one the status was verified against; once unsealed it is
	# the CA bundle.
	[ "$s" = false ] && ca=$TLSCA || ca=${s#true }
	# without the admin client certificate an unsealed daemon answers 401, not
	# 404, on a route it does not have
	[ "$2" != none ] || auth=(--cert "$ADMINCERT" --key "$ADMINKEY")
	out=$(CURLCA=$ca r_curl --max-time 10 -w '\n%{http_code}' ${auth[@]+"${auth[@]}"} "https://$a/ui/" 2>/dev/null) ||
		{ rc=$?; echo "health: GET /ui/ failed (curl exit $rc)"; return 1; }
	code=${out##*$'\n'}
	if [ "$s" != false ] && [ "$code" = 503 ]; then
		echo "health: console not checked, the barrier is sealed (GET /ui/ answered 503)"
		return 0
	fi
	if [ "$2" = none ]; then
		[ "$code" = 404 ] || { echo "health: GET /ui/ answered ${code:-nothing}, not 404 (the manifest says ui: none)"; return 1; }
		echo "health: headless build, no console"
		return 0
	fi
	[ "$code" = 200 ] || { echo "health: GET /ui/ answered ${code:-nothing}, not 200 (built without the ui tag?)"; return 1; }
	case $out in *"<title>"*) ;; *) echo "health: GET /ui/ has no <title>"; return 1 ;; esac
	echo "health: /ui/ serves the console"
}

r_restored_ui() { # r_restored_ui: print the restored build's answer to GET /ui/; never a failure
	local a ca code rc why="no certificate to check the server against"
	r_init
	a=$(r_addr) || { echo "restored build: GET /ui/ got no answer (no listener address for $UNIT); not judged"; return 0; }
	# the CA bundle, or the bootstrap certificate a sealed daemon serves
	for ca in "$TLSCA" "$BOOTCA"; do
		code=$(CURLCA=$ca r_curl --max-time 10 -o /dev/null -w '%{http_code}' "https://$a/ui/" 2>/dev/null) && {
			echo "restored build: GET /ui/ answered ${code:-nothing}; not judged"
			return 0
		}
		rc=$?
		# 77 and 78 are r_curl's own: no such certificate, or none with a usable name
		case $rc in 77 | 78) ;; *) why="curl exit $rc" ;; esac
	done
	echo "restored build: GET /ui/ got no answer ($why); not judged"
}

r_restore() { # r_restore <stamp>
	r_init
	local d="$BK/$1" t done_="" u
	[ -d "$d" ] || { echo "restore: no backup $d"; return 1; }
	(cd "$d" && sha256sum -c --quiet SHA256SUMS) || { echo "restore: backup $d fails its SHA256SUMS; touching nothing"; return 1; }
	# The swap below renames $ETC, $VAR and $BIN; a mount point cannot be
	# renamed, and rm -rf would empty it and then fail. Refuse before stopping.
	r_mountcheck "restore: refusing; live tree untouched, the backup is in $d" || return 1
	# A symlink in the live tree would be swapped as a link; one in the
	# backup (made before deploys refused them) would be restored as one.
	r_linkcheck "restore: refusing; live tree untouched, the backup is in $d" || return 1
	t=$(find "$d" -type l)
	[ -z "$t" ] || { echo "restore: backup $d holds symlinks (${t//$'\n'/, }), not the data they point to; touching nothing"; return 1; }
	rm -rf "$ETC.restore" "$VAR.restore" "$BIN.restore" "$ETC.old" "$VAR.old" "$BIN.old" || {
		echo "restore: cannot clear leftovers beside $ETC, $VAR or $BIN; live tree untouched; the backup is in $d"
		return 1
	}
	# Never replace live state under a running daemon: it would write into the
	# restored tree or keep stale handles. Stop it and prove it is gone first.
	r_stop restore || { echo "restore: refusing to touch $ETC, $VAR or $BIN while xkmsd may run; live tree untouched"; return 1; }
	cp -a "$d/etc-xkms" "$ETC.restore" && cp -a "$d/var-lib-xkms" "$VAR.restore" &&
		cp -a "$d/xkmsd" "$BIN.restore" || {
		rm -rf "$ETC.restore" "$VAR.restore" "$BIN.restore"
		echo "restore: copy from $d failed (disk?); live data untouched; the backup is in $d"
		return 1
	}
	# The swap: each live item is renamed aside before its restored copy takes
	# its place, so nothing live is deleted until the restored tree verifies,
	# and a failed step puts back what was already swapped.
	for t in "$ETC" "$VAR" "$BIN"; do
		if mv "$t" "$t.old"; then
			if mv "$t.restore" "$t"; then
				done_="$t $done_"
				continue
			fi
			mv "$t.old" "$t" || echo "restore: cannot put $t.old back as $t"
		fi
		echo "restore: swapping $t failed; the backup is in $d"
		for u in $done_; do
			mv "$u" "$u.restore" && mv "$u.old" "$u" || echo "restore: cannot put $u.old back as $u"
		done
		echo "restore: stopped with xkmsd stopped; the backup $d is intact"
		return 1
	done
	if [ "$(r_treesum "$ETC")" = "$(r_treesum "$d/etc-xkms")" ] &&
		[ "$(r_treesum "$VAR")" = "$(r_treesum "$d/var-lib-xkms")" ] &&
		[ "$(sha256sum "$BIN" | cut -d' ' -f1)" = "$(sha256sum "$d/xkmsd" | cut -d' ' -f1)" ]; then
		echo "restore: $d restored, hashes match"
	else
		echo "restore: restored tree does not match $d; the replaced state is in $ETC.old, $VAR.old and $BIN.old; the backup is in $d"
		return 1
	fi
	rm -rf "$ETC.old" "$VAR.old" "$BIN.old" || {
		echo "restore: restored and verified, but cannot remove $ETC.old, $VAR.old or $BIN.old; xkmsd left stopped; the backup is in $d"
		return 1
	}
	if [ "$(cat "$d/WAS_ACTIVE")" = active ]; then
		systemctl start "$UNIT" || { echo "restore: restart failed"; return 1; }
	else
		echo "restore: $UNIT was not active at backup time; left stopped"
	fi
}

r_backup_commit() { # the go-xkms commit the backed-up binary reported, if any
	r_init
	while IFS= read -r l; do
		case $l in
		*"Git Commit:"*)
			l=${l#*Git Commit:}
			echo "${l# }"
			return 0
			;;
		esac
	done <"$BK/$1/VERSION" 2>/dev/null
	return 0
}

r_prune() {
	r_init
	n=0
	for s in $(ls -1 "$BK" 2>/dev/null | LC_ALL=C sort -r); do
		case $s in
		[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]T[0-9][0-9][0-9][0-9][0-9][0-9]Z) ;;
		*) continue ;;
		esac
		n=$((n + 1))
		if [ "$n" -gt "$KEEP" ]; then
			rm -rf "${BK:?}/$s"
			echo "board: pruned backup $s"
		fi
	done
}

# ---------------------------------------------------------------------------
# Host side.
# ---------------------------------------------------------------------------

dry=0
unseal_file=""
rollback=""
only=""
pos=()
while [ $# -gt 0 ]; do
	case $1 in
	-h | --help)
		usage
		exit 0
		;;
	--dry-run) dry=1 ;;
	--unseal-only) only=unseal ;;
	--barrier-status) only=status ;;
	--unseal-file)
		[ $# -ge 2 ] && [ -n "$2" ] || usage_err "--unseal-file needs a file"
		unseal_file=$2
		shift
		;;
	--rollback)
		[ $# -ge 2 ] && [ -n "$2" ] || usage_err "--rollback needs a stamp"
		rollback=$2
		shift
		;;
	-*) usage_err "unknown option $1" ;;
	*) pos+=("$1") ;;
	esac
	shift
done

if [ -n "$only" ]; then
	[ -z "$rollback" ] || usage_err "--unseal-only and --barrier-status refuse --rollback"
	[ "$only" = status ] || [ -n "$unseal_file" ] || usage_err "--unseal-only needs --unseal-file"
	[ ${#pos[@]} -eq 1 ] || usage_err "--unseal-only and --barrier-status take the ssh target only, no build dir"
elif [ -n "$rollback" ]; then
	[ ${#pos[@]} -eq 1 ] || { usage >&2; exit 2; }
else
	[ ${#pos[@]} -eq 2 ] || { usage >&2; exit 2; }
	builddir=${pos[1]}
fi
target=${pos[0]}
case $target in -* | *[[:space:]]*) usage_err "bad ssh target" ;; esac

stamp=${XKMS_STAMP:-$(date -u +%Y%m%dT%H%M%SZ)}
case $stamp in
[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]T[0-9][0-9][0-9][0-9][0-9][0-9]Z) ;;
*) usage_err "stamp must look like 20261124T120000Z" ;;
esac
[ -z "$rollback" ] || stamp=$rollback
case $rollback in "" | [0-9]*T*Z) ;; *) usage_err "bad stamp" ;; esac

keep=${XKMS_KEEP:-5}
wait_s=${XKMS_HEALTH_WAIT:-30}
settle=${XKMS_SETTLE:-3}
minkb=${XKMS_MIN_FREE_KB:-51200}
fake=${XKMS_FAKE_ROOT:-}
for v in "$keep" "$wait_s" "$settle" "$minkb"; do
	case $v in '' | *[!0-9]*) usage_err "numeric option expected, got '$v'" ;; esac
done
port=${XKMS_PORT:-8443}
# the form and the length first: a long number would overflow the comparison
case $port in 0* | *[!0-9]* | ??????*) usage_err "XKMS_PORT must be a port, 1 to 65535" ;; esac
[ "$port" -le 65535 ] || usage_err "XKMS_PORT must be a port, 1 to 65535"
case ${XKMS_UI_HOST:-} in *[!A-Za-z0-9.:-]*) usage_err "bad XKMS_UI_HOST" ;; esac

# The unseal file holds the barrier passphrase: a regular file of the
# caller's, mode 600. It is read here and sent only on the ssh session's stdin.
if [ -n "$unseal_file" ]; then
	[ -f "$unseal_file" ] && [ ! -L "$unseal_file" ] || die "--unseal-file $unseal_file is not a regular file"
	[ "$(stat -c %a "$unseal_file")" = 600 ] || die "--unseal-file $unseal_file must be mode 600"
	[ "$(stat -c %u "$unseal_file")" = "$(id -u)" ] || die "--unseal-file $unseal_file must be owned by the caller"
	[ -s "$unseal_file" ] || die "--unseal-file $unseal_file is empty"
	# the same first line unseal_body sends; never print it
	p=""
	IFS= read -r p <"$unseal_file" || [ -n "$p" ] || true
	p=${p%$'\r'}
	[ -n "$p" ] || die "--unseal-file $unseal_file: the first line (the passphrase) is empty"
	p=""
fi

if [ "$dry" = 1 ]; then
	if [ "$only" = unseal ]; then
		echo "plan: ssh $target: no stop, install or backup; wait for the barrier status, then curl on the board POSTs {\"secret\":<base64 of the passphrase from $unseal_file>} to /v1/barrier/unseal with the admin client cert (sent on the ssh stdin, never in argv); require \"sealed\":false (an unsealed barrier is left alone)"
	elif [ "$only" = status ]; then
		echo "plan: ssh $target: GET /v1/barrier/status with the admin client cert; print sealed or unsealed; change nothing"
	elif [ -n "$rollback" ]; then
		echo "plan: ssh $target: verify backup $stamp, stop xkmsd, restore binary, /etc/xkms and /var/lib/xkms, start, health check (unit, listener, version)"
		echo "plan: UI: GET https://<listener address>/ui/ of the restored build is printed, not judged"
	else
		echo "plan: read $builddir/manifest.txt; check $builddir/xkmsd against its SHA-256; refuse a manifest without exactly one ui: line"
		echo "plan: ssh $target: preflight (unit, disk), upload the binary, check its hash and --version"
		echo "plan: ssh $target: stop xkmsd, back up to /var/backups/xkms/$stamp/, install, start"
		echo "plan: health check: unit active, listener, version names the commit, stays up ${settle}s"
		if [ -n "$unseal_file" ]; then
			echo "plan: unseal: wait for the sealed barrier, then curl on the board POSTs {\"secret\":<base64 of the passphrase from $unseal_file>} to /v1/barrier/unseal with the admin client cert (sent on the ssh stdin, never in argv); require \"sealed\":false; a failed unseal rolls back"
		else
			echo "plan: barrier: GET /v1/barrier/status; a sealed barrier is reported, not a failure (no --unseal-file)"
		fi
		echo "plan: UI: GET https://<listener address>/ui/ must answer 200 with a <title> for a build with the console, or 404 for a headless one (ui: none in the manifest; asked with the admin client certificate); while the barrier is sealed 503 passes and the console is not checked; else roll back"
		echo "plan: REST listener: port $port (XKMS_PORT), never the gRPC one"
		echo "plan: TLS: the server is always checked; while sealed the requests pin the bootstrap certificate /var/lib/xkms/storage/unified-tls/cert.pem and reach the listener by the name it holds (curl --resolve), once unsealed they check /var/lib/xkms/storage/unified-tls/ca-bundle.pem (freshly initialised data gains it at the first unseal); with neither file nothing is sent and the deploy rolls back"
		echo "plan: on failure restore /var/backups/xkms/$stamp and restart, then print the restored build's answer to GET /ui/ without judging it; keep the newest $keep backups"
	fi
	exit 0
fi

# shellcheck disable=SC2206 # word splitting of the option string is intended
ssh_opts=(${XKMS_SSH_OPTS:--o BatchMode=yes -o ConnectTimeout=10})

# board <action> [arg...]: run r_<action> on the board. With shield=1 the whole
# pipeline ignores INT, TERM and HUP: Ctrl-C reaches every process of the
# group, and a step cut off here could still be running on the board while the
# trap acts. bash runs the trap when the step has ended. The keepalive ends a
# step whose connection is dead; ssh keeps the first value it is given, so the
# user's own options win.
shield=0
keepalive=()
board() {
	if [ "$shield" = 0 ]; then
		board_send "$@"
		return
	fi
	keepalive=(-o ServerAliveInterval=15 -o ServerAliveCountMax=4)
	(
		trap '' INT TERM HUP
		board_send "$@"
	)
}

# board_held <action> [arg...]: board, its output printed only once the step
# has ended, so a closed output cannot stop the step half-way.
board_held() {
	local out rc=0
	out=$(board "$@" 2>&1) || rc=$?
	[ -z "$out" ] || printf '%s\n' "$out"
	return "$rc"
}

# board_send <action> [arg...]: send r_<action> and the shared header over ssh.
board_send() {
	local action=$1 args=""
	shift
	[ $# -eq 0 ] || args=$(printf '%q ' "$@")
	{
		printf 'R=%q; UNIT=xkmsd; KEEP=%q; WAIT=%q; SETTLE=%q; MINKB=%q; PORT=%q; UIHOST=%q\n' "$fake" "$keep" "$wait_s" "$settle" "$minkb" "$port" "${XKMS_UI_HOST:-}"
		declare -f r_init r_sums r_treesum r_fs r_free r_mounts r_mounted r_mountcheck r_real r_links r_linkcheck r_stop r_preflight r_stage r_unstage r_backup r_install r_start \
			r_sockaddr r_listening r_owns r_curl r_bootname r_health r_addr r_hostaddr r_hexaddr r_uihost r_sealed r_unseal r_barrier r_unseal_only r_probe r_restored_ui r_restore r_backup_commit r_prune
		# the action line ends the remote shell with the action's status:
		# nothing later on its stdin is ever run as a command
		printf 'r_%s %s; exit $?\n' "$action" "$args"
		# r_unseal reads its request body as the line after its own command
		case $action in unseal | unseal_only) unseal_body ;; esac
	} | ssh "${ssh_opts[@]}" "${keepalive[@]}" "$target" "bash -s"
}

# unseal_body: the first line of the unseal file (the passphrase), on stdout
# (the ssh pipe) only; r_unseal builds the request on the board.
unseal_body() {
	local p=""
	IFS= read -r p <"$unseal_file" || [ -n "$p" ] || true
	printf '%s\n' "${p%$'\r'}"
}

# --unseal-only: the deploy's own unseal and barrier check on a running
# daemon; nothing is stopped, installed or backed up. --barrier-status: the
# barrier check alone, which never sends anything but the status request.
case $only in
unseal) board unseal_only && exit 0 || exit 1 ;;
status) board barrier 0 && exit 0 || exit 1 ;;
esac

# restored_ui: the restored build's answer to GET /ui/, printed and not judged.
restored_ui() {
	board_held restored_ui || echo "restored build: GET /ui/ got no answer (the board did not run the request); not judged"
}

if [ -n "$rollback" ]; then
	echo "xkmsd-deploy: rolling back to $stamp"
	# a restore, once begun, is finished: nothing interrupts it
	trap '' INT TERM HUP PIPE
	shield=1
	board_held restore "$stamp" || die "rollback to $stamp failed; the backup is in /var/backups/xkms/$stamp"
	want=$(board backup_commit "$stamp")
	healthy=1
	board_held health "$want" || healthy=0
	restored_ui
	[ "$healthy" = 1 ] || die "rolled back to $stamp but the health check failed"
	echo "xkmsd-deploy: rolled back to $stamp, healthy"
	exit 0
fi

[ -f "$builddir/manifest.txt" ] && [ -f "$builddir/xkmsd" ] || die "$builddir has no manifest.txt and xkmsd"
commit=""
want_sha=""
ui=""
uilines=0
while IFS= read -r l || [ -n "$l" ]; do
	case $l in
	"go-xkms-commit: "*) commit=${l#go-xkms-commit: } ;;
	"sha256: "*"  xkmsd") want_sha=${l#sha256: }; want_sha=${want_sha%%  *} ;;
	"ui:"*)
		uilines=$((uilines + 1))
		ui=${l#ui:}
		ui=${ui#"${ui%%[![:space:]]*}"}
		ui=${ui%"${ui##*[![:space:]]}"}
		;;
	esac
done <"$builddir/manifest.txt"
[ -n "$commit" ] && [ -n "$want_sha" ] || die "manifest.txt lacks the commit or the xkmsd hash"
[ "$uilines" = 1 ] || die "manifest.txt has $uilines ui: lines, not one; it must say whether the build has the console"
[ -n "$ui" ] || die "manifest.txt has an empty ui: line; it must say whether the build has the console"
[ "$ui" = none ] || ui=console
have_sha=$(sha256sum "$builddir/xkmsd" | cut -d' ' -f1)
[ "$have_sha" = "$want_sha" ] || die "$builddir/xkmsd does not match its manifest hash"
kib=$(($(wc -c <"$builddir/xkmsd") / 1024 + 1))
echo "xkmsd-deploy: go-xkms $commit, xkmsd sha256 $have_sha"

board preflight "$kib" || die "preflight failed"

# not_installed: undo a deploy that stopped before the install. The backup may
# be missing or incomplete, so it is never restored from here.
not_installed() {
	shield=1
	board unstage >/dev/null 2>&1 || echo "xkmsd-deploy: could not remove the staged binary /usr/local/bin/.xkmsd.new" >&2
	[ "$phase" = backup ] || return 0
	board start >/dev/null 2>&1 ||
		echo "xkmsd-deploy: START FAILED: xkmsd may be stopped; the old binary and data are in place; backup $stamp, if it was made, is in /var/backups/xkms/$stamp" >&2
}

# rollback_now <why> [<exit status>]: restore the backup and exit. Nothing
# interrupts it, and a closed output does not stop it.
rollback_now() {
	trap '' INT TERM HUP PIPE
	echo "xkmsd-deploy: FAILED: $1; restoring backup $stamp" >&2
	board unstage >/dev/null 2>&1 || echo "xkmsd-deploy: could not remove the staged binary; restoring anyway" >&2
	if board_held restore "$stamp"; then
		board_held health "$(board backup_commit "$stamp")" || echo "xkmsd-deploy: restored, but the old build is unhealthy too" >&2
		restored_ui
		echo "xkmsd-deploy: restored the previous state from $stamp" >&2
	else
		echo "xkmsd-deploy: RESTORE FAILED: the backup is in /var/backups/xkms/$stamp; do not delete it" >&2
	fi
	exit "${2:-1}"
}

# on_signal <name> <exit status>: what an interruption undoes depends on how
# far the deploy got.
on_signal() {
	trap '' INT TERM HUP PIPE
	case $phase in
	upload)
		echo "xkmsd-deploy: interrupted by $1 before backup $stamp; the old xkmsd was never stopped" >&2
		not_installed
		;;
	backup)
		echo "xkmsd-deploy: interrupted by $1 during backup $stamp; nothing was installed; starting the old xkmsd" >&2
		not_installed
		;;
	*) rollback_now "interrupted by $1" "$2" ;;
	esac
	exit "$2"
}

phase=upload
trap 'on_signal INT 130' INT
trap 'on_signal TERM 143' TERM
trap 'on_signal HUP 129' HUP

# The upload is not shielded: Ctrl-C ends it at once.
if ! ssh "${ssh_opts[@]}" "$target" "umask 077; cat > '$fake/usr/local/bin/.xkmsd.new'" <"$builddir/xkmsd"; then
	not_installed
	die "upload failed"
fi
shield=1
board stage "$have_sha" "$commit" || die "staging failed; the board still runs the old binary"

# From here the daemon may be stopped. With `| tee log`, Ctrl-C kills tee
# first: a closed output must not end this script before it has cleaned up.
phase=backup
trap '' PIPE
board backup "$stamp" || {
	not_installed
	die "backup failed; nothing was installed"
}
phase=install
board install || rollback_now "install failed"
board start || rollback_now "start failed"
board health "$commit" || rollback_now "health check failed"
# Without --unseal-file a sealed barrier is normal after a restart; an
# attempted unseal that fails (a wrong passphrase, no board CA bundle, an
# HTTP error) is a failed check and rolls back like any other.
unsealed=0
if [ -n "$unseal_file" ]; then
	board unseal || rollback_now "unseal failed"
	unsealed=1
fi
board probe "$unsealed" "$ui" || rollback_now "health check failed"
# The new build is good: a signal from here on does not undo it.
trap '' INT TERM HUP
board prune
# a closed output does not make a good deploy a failed one
echo "xkmsd-deploy: deployed go-xkms $commit; backup $stamp" || true

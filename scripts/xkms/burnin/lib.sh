#!/usr/bin/env bash
# Shared helpers of the xkmsd burn-in scripts (sourced, never run).
#
# The scripts run on a host on the board's LAN. They drive xkmsd through the
# go-xkms client `xkmsctl` (a native build of the same go-xkms commit: see
# docs/xkms-board/burn-in.md) and, where a test needs the board's own view
# (RSS, descriptors, restarts, disk), through ssh to root on the board.
#
# Environment, overridden by the common options:
#   XKMS_CTL        xkmsctl binary                     (--ctl)
#   XKMS_CTL_ARGS   extra xkmsctl arguments, split on spaces, such as
#                   "--transport rest --tls-ca ca.pem --tls-cert c.pem --tls-key c.key"
#                                                      (--ctl-args)
#   XKMS_SERVER     xkmsd URL                          (--server)
#   XKMS_BOARD      ssh target of the board            (the one positional argument)
#   XKMS_WORK       scratch directory (default: a new temp dir; never inside the repo)
#   XKMS_UNSEAL_FILE  the barrier passphrase file, as xkmsd-deploy.sh's
#                   --unseal-file (mode 600, yours)      (--unseal-file)
#   XKMS_READY_WAIT seconds a restarted xkmsd has to answer (default 120)
#   XKMS_DEPLOY     xkmsd-deploy.sh (default: the one beside this directory)
#
# Every xkmsd start re-seals the barrier, and a sealed node refuses every key
# request. With an unseal file, each proven restart is followed by
# `xkmsd-deploy.sh --unseal-only`, which sends the passphrase to the board on
# the ssh session's stdin; this file never reads the passphrase.
#
# Nothing here prints key material: only key ids, hashes and verdicts.
# shellcheck disable=SC2034

BI_CTL=${XKMS_CTL:-xkmsctl}
BI_UNSEAL=${XKMS_UNSEAL_FILE:-}
BI_UNSEAL_CHECKED=""
BI_READY_WAIT=${XKMS_READY_WAIT:-120}
BI_DEPLOY=${XKMS_DEPLOY:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/xkmsd-deploy.sh}
BI_SERVER=${XKMS_SERVER:-}
BI_BOARD=${XKMS_BOARD:-}
BI_WORK=${XKMS_WORK:-}
BI_UNIT=xkmsd
BI_ROOT=${XKMS_FAKE_ROOT:-}         # prefix of the board's /proc paths; tests only, empty on a board
BI_KILL_WAIT=${XKMS_KILL_WAIT:-3}   # seconds after a kill -9 before xkmsd is started if still down
BI_BOOT_WAIT=${XKMS_REBOOT_WAIT:-15} # seconds after sysrq b before the board is polled
BI_DRY=0
BI_N=0
BI_CHECKS=0
BI_FAILED=0
BI_CRIT=0
read -r -a BI_CTL_ARGS <<<"${XKMS_CTL_ARGS:-}"
# env(1) arguments of every xkmsctl call: the caller's proxy variables never
# send a call to another host (netface.sh appends its own local relay)
BI_CTL_ENV=(-u HTTPS_PROXY -u https_proxy -u HTTP_PROXY -u http_proxy
	-u ALL_PROXY -u all_proxy -u NO_PROXY -u no_proxy)

bi_die() {
	echo "$(basename "$0"): $*" >&2
	exit 2
}

# bi_common_opt "$@": consume one common option; BI_N is the words used (0: not ours).
bi_common_opt() {
	BI_N=0
	case ${1:-} in
	--dry-run) BI_DRY=1; BI_N=1 ;;
	--server | --ctl | --ctl-args | --work | --unseal-file)
		[ $# -ge 2 ] || bi_die "$1 needs a value"
		case $1 in
		--server) BI_SERVER=$2 ;;
		--ctl) BI_CTL=$2 ;;
		--ctl-args) read -r -a BI_CTL_ARGS <<<"$2" ;;
		--work) BI_WORK=$2 ;;
		--unseal-file) BI_UNSEAL=$2; bi_unseal_check ;;
		esac
		BI_N=2
		;;
	-*) ;;
	?*) BI_BOARD=$1; BI_N=1 ;;
	esac
}

bi_common_usage() {
	cat <<'EOF'

Common options:
  --server <url>      xkmsd URL (or XKMS_SERVER)
  --ctl <path>        the xkmsctl binary (or XKMS_CTL; default xkmsctl)
  --ctl-args "<..>"   extra xkmsctl arguments: transport, TLS files (XKMS_CTL_ARGS)
  --work <dir>        scratch directory (XKMS_WORK; default a new temp dir)
  --unseal-file <f>   the barrier passphrase file (XKMS_UNSEAL_FILE; mode 600,
                      yours, checked before any board contact): every xkmsd
                      start re-seals the barrier, so each proven restart is
                      followed by xkmsd-deploy.sh --unseal-only
  --dry-run           print the plan; touch neither the board nor the server
  --help              this text
<board>              ssh target of the board, as root (or XKMS_BOARD)
Exit status: 0 PASS, 1 FAIL or any CRITICAL finding, 2 usage, 130 interrupted
(see docs/xkms-board/cli.md).
EOF
}

bi_plan() { echo "plan: $*"; }

bi_ctl() {
	local a=("${BI_CTL_ARGS[@]}")
	[ -z "$BI_SERVER" ] || a+=(--server "$BI_SERVER")
	# --foreground keeps xkmsctl in the caller's process group, so stopping a
	# writer's group (bi_stop_writers) reaches it. BI_CTL_KILL: seconds after
	# the timeout's TERM until a KILL, for a caller that ignores TERM, as its
	# clients then do too (functional.sh's cleanup).
	env "${BI_CTL_ENV[@]}" timeout --foreground ${BI_CTL_KILL:+-k "$BI_CTL_KILL"} "${BI_CTL_TIMEOUT:-60}" "$BI_CTL" "${a[@]}" "$@"
}

# bi_no_answer <rc> <text>: succeed when the end of a failed call says nothing
# about the thing asked for: no answer in time, a client that did not run, or a
# text about the connection or the login. The caller removes its own names from
# the text, as they can hold any of these words.
bi_no_answer() {
	case $1 in 124 | 125 | 126 | 127 | 137 | 255) return 0 ;; esac
	case $2 in
	*[Cc]onnect* | *[Dd]ial* | *[Rr]efused* | *[Tt]imed\ out* | *[Uu]nauthori* | *[Dd]enied* | *[Tt][Ll][Ss]* | *[Cc]ertificate* | *[Nn]o\ such\ key\ file*) return 0 ;;
	esac
	return 1
}

# bi_other_name <text> <id>: succeed when the text holds a longer name with <id> in it.
bi_other_name() {
	[ -n "$2" ] || return 1
	case $1 in *[[:alnum:]_-]"$2"* | *"$2"[[:alnum:]_-]*) return 0 ;; esac
	return 1
}

# bi_key_answer <rc> <text> <id>: what the end of a `key get <id>` says. Status
# 0: the server says the key does not exist, 3: the key exists, 2: no answer in
# time, 1: anything else (connection, login, server, a client that did not run,
# an answer about a longer name).
bi_key_answer() {
	local t=$2 re='(^|[^[:alnum:]_-])[Kk]ey {1,2}([Nn]ot [Ff]ound|does not exist)|(^|[^[:alnum:]_-])[Nn]o such key($|[^[:alnum:]_-])'
	case $1 in
	0) return 3 ;;
	124 | 137) return 2 ;;
	esac
	! bi_other_name "$t" "$3" || return 1
	# the place of the id keeps two spaces
	[ -z "$3" ] || t=${t//"$3"/}
	! bi_no_answer "$1" "$t" || return 1
	[[ $t =~ $re ]]
}

# bi_key_absent <id>: succeed only when xkmsctl answers that the key does not
# exist. A key that is still there fails, and so does any other error
# (connection, auth, server, timeout): that is no answer about the key, so the
# error text is printed and the check fails closed.
bi_key_absent() {
	local out
	out=$(bi_ctl key get "$1" 2>&1)
	bi_key_answer "$?" "$out" "$1"
	case $? in
	0) return 0 ;;
	3)
		echo "key $1 still exists"
		return 1
		;;
	esac
	echo "no not-found answer for $1 (an error is not proof the key is gone): ${out:-no output}"
	return 1
}

bi_board() {
	ssh -o BatchMode=yes -o ConnectTimeout=10 "$BI_BOARD" "$@"
}

# bi_unseal_check: the unseal file passes the deploy's own checks (a regular
# file, not a symlink, mode 600, the caller's, a non-empty first line). The
# deploy's --dry-run contacts nothing; the passphrase is never read here.
bi_unseal_check() {
	local err
	[ "$BI_UNSEAL_CHECKED" != "$BI_UNSEAL" ] || return 0
	err=$("$BI_DEPLOY" --dry-run --unseal-only --unseal-file "$BI_UNSEAL" "${BI_BOARD:-board}" 2>&1 >/dev/null) ||
		bi_die "the unseal file is refused: ${err:-xkmsd-deploy.sh failed}"
	BI_UNSEAL_CHECKED=$BI_UNSEAL
}

# bi_unseal: xkmsd-deploy.sh --unseal-only on the board. A daemon not yet
# listening, or not yet answering the status, is waited for up to
# BI_READY_WAIT seconds; any other failure (a wrong passphrase) fails at once.
bi_unseal() {
	# retries only while xkmsd is not up yet, until BI_READY_WAIT seconds have
	# passed: one deadline for the whole unseal, not a count of attempts.
	# Every attempt runs under timeout with the whole seconds left, so none
	# runs past the deadline (a slow status loop on the board, a stalled
	# ssh). No --foreground: timeout then signals the attempt's whole process
	# group, its ssh too; with --foreground only the deploy script would die
	# and its ssh would hold the output pipe, and this function, open. The
	# board-side wait (XKMS_HEALTH_WAIT, an iteration count there) is cut to
	# the time left as well. The passphrase stays in the file the deploy
	# reads: timeout only wraps the same argv.
	local out rc left hw deadline=$((SECONDS + BI_READY_WAIT))
	local gave="the unseal gave up: xkmsd did not unseal within ${BI_READY_WAIT}s after the restart"
	while :; do
		left=$((deadline - SECONDS))
		[ "$left" -gt 0 ] || left=1
		hw=$left
		[ "$hw" -lt "${XKMS_HEALTH_WAIT:-30}" ] || hw=${XKMS_HEALTH_WAIT:-30}
		out=$(XKMS_HEALTH_WAIT=$hw timeout -k 2 "$left" "$BI_DEPLOY" --unseal-only --unseal-file "$BI_UNSEAL" "$BI_BOARD" 2>&1)
		rc=$?
		case $rc in
		0)
			[ "$SECONDS" -gt "$deadline" ] || { printf '%s\n' "$out"; return 0; }
			out="${out:+$out$'\n'}$gave (its success came after the deadline and is rejected)"
			break
			;;
		124 | 137)
			out="${out:+$out$'\n'}$gave (the attempt was stopped at the deadline)"
			break
			;;
		esac
		case $out in *"no listener address"* | *"no barrier status"*) ;; *) break ;; esac
		[ $((SECONDS + 1)) -lt "$deadline" ] || {
			out="$out"$'\n'"$gave"
			break
		}
		sleep 1
	done
	printf '%s\n' "$out"
	return 1
}

# bi_sealed: the board answers that the barrier is sealed (the deploy's
# --barrier-status, which sends nothing but the status request).
bi_sealed() {
	local out
	out=$("$BI_DEPLOY" --barrier-status "$BI_BOARD" 2>/dev/null) || return 1
	case $out in *"health: barrier sealed"*) return 0 ;; esac
	return 1
}

bi_need() { # bi_need ctl|board|work
	local what
	[ -z "$BI_UNSEAL" ] || bi_unseal_check
	for what in "$@"; do
		case $what in
		ctl) command -v "$BI_CTL" >/dev/null 2>&1 || bi_die "xkmsctl not found ($BI_CTL); see docs/xkms-board/burn-in.md" ;;
		board) [ -n "$BI_BOARD" ] || bi_die "this test needs the board's ssh target as an argument" ;;
		work)
			# without a directory here, "$BI_WORK/<file>" would be a path in /
			if [ -z "$BI_WORK" ]; then
				BI_WORK=$(mktemp -d "${TMPDIR:-/tmp}/xkms-burnin.XXXXXX") || bi_die "cannot make a work directory in ${TMPDIR:-/tmp}"
			fi
			mkdir -p "$BI_WORK" || bi_die "cannot make the work directory $BI_WORK"
			[ -n "$BI_WORK" ] && [ -d "$BI_WORK" ] || bi_die "no work directory ('$BI_WORK')"
			;;
		esac
	done
}

# bi_check <name> <command...>: record PASS or FAIL. The output goes to a new
# file that is removed once it is open, so a signal inside the command leaves
# none. Without that file the command does not run, and the check is a FAIL.
bi_check() {
	local name=$1 bi_f bi_w="" bi_r
	shift
	BI_CHECKS=$((BI_CHECKS + 1))
	if ! { bi_f=$(mktemp "${BI_WORK:-/tmp}/.check.XXXXXX") && [ -n "$bi_f" ] && exec {bi_w}>"$bi_f" && exec {bi_r}<"$bi_f"; } 2>/dev/null; then
		[ -z "$bi_w" ] || exec {bi_w}>&-
		[ -z "$bi_f" ] || rm -f "${bi_f:?}"
		BI_FAILED=$((BI_FAILED + 1))
		echo "FAIL $name: not run, cannot make a file for its output in ${BI_WORK:-/tmp}"
		return 0
	fi
	rm -f "${bi_f:?}"
	if "$@" >&"$bi_w" 2>&1; then
		echo "PASS $name"
	else
		BI_FAILED=$((BI_FAILED + 1))
		echo "FAIL $name: $(head -c 300 <&"$bi_r" | tr '\n' ' ')"
	fi
	exec {bi_w}>&- {bi_r}<&-
}

bi_fail() { # a failure found by the script's own logic
	BI_CHECKS=$((BI_CHECKS + 1))
	BI_FAILED=$((BI_FAILED + 1))
	echo "FAIL $*"
}

# bi_wfail: a write that was refused. BI_WRITE_FAIL_OK=1 (disk-full, load) makes it a note:
# a refused write was never acknowledged, so it is not in the ledger and nothing is owed for it.
# BI_REFUSED counts the main process only: a writer in a subshell has its own count.
bi_wfail() {
	BI_REFUSED=$((${BI_REFUSED:-0} + 1))
	if [ "${BI_WRITE_FAIL_OK:-0}" = 1 ]; then return 0; fi
	bi_fail "$@"
}

bi_crit() { # an acknowledged write lost or corrupted
	BI_CRIT=$((BI_CRIT + 1))
	echo "CRITICAL: $*"
}

# bi_summary <name>: the refused writes of the main process when there are any,
# then the PASS/FAIL line, and the exit status
bi_summary() {
	local v=PASS
	[ "${BI_REFUSED:-0}" -eq 0 ] || echo "refused writes: $BI_REFUSED"
	if [ "$BI_FAILED" -ne 0 ] || [ "$BI_CRIT" -ne 0 ]; then v=FAIL; fi
	echo "SUMMARY $1: $v checks=$BI_CHECKS failed=$BI_FAILED critical=$BI_CRIT"
	[ "$v" = PASS ]
}

# bi_jget <json> <field>: a string or number field of flat JSON, no jq needed.
bi_jget() {
	local re="\"$2\"[[:space:]]*:[[:space:]]*(\"([^\"]*)\"|([0-9.]+))"
	[[ $1 =~ $re ]] || return 1
	printf '%s' "${BASH_REMATCH[2]:-${BASH_REMATCH[3]}}"
}

# bi_pct_x100 <percent>: the hundredths of a percent, for whole-number
# arithmetic. It fails on all but digits with at most two decimals.
bi_pct_x100() {
	local a b
	[[ $1 =~ ^[0-9]+(\.[0-9]{1,2})?$ ]] || return 1
	IFS=. read -r a b <<<"$1"
	b=${b}00
	echo $((10#$a * 100 + 10#${b:0:2}))
}

# bi_rate_within <errors> <calls> <limit>: the limit in hundredths of a percent.
# Nothing is divided, so nothing is rounded.
bi_rate_within() { [ $(($1 * 10000)) -le $(($3 * $2)) ]; }

bi_sha() { sha256sum | cut -d' ' -f1; }

# bi_plain_is <decrypt output> <plaintext>: true only when the output is
# exactly the plaintext or exactly its standard base64 encoding (xkmsctl over
# xkmsd's unix socket prints the plaintext base64-encoded). A trailing newline
# is dropped by the caller's $(...); anything else, a substring of either form
# included, is a mismatch.
bi_plain_is() {
	[ "$1" = "$2" ] && return 0
	[ -n "$1" ] && [ "$1" = "$(printf '%s' "$2" | base64 | tr -d '\n')" ]
}

# bi_ready [<seconds>]: xkmsd answers a key list.
bi_ready() {
	local i=0 max=${1:-90}
	while [ "$i" -lt "$max" ]; do
		if BI_CTL_TIMEOUT=5 bi_ctl key list >/dev/null 2>&1; then return 0; fi
		i=$((i + 1))
		sleep 1
	done
	return 1
}

bi_mainpid() { bi_board "systemctl show -p MainPID --value $BI_UNIT"; } # 0 when xkmsd is down
bi_bootid() { bi_board "cat $BI_ROOT/proc/sys/kernel/random/boot_id"; }   # new on every boot

# bi_restart graceful|kill9|hard: restart the named way and prove it happened:
# a graceful or kill -9 restart must change xkmsd's MainPID, a hard reboot the
# board's boot_id. Any failed step, or no proof, fails; then xkmsd must answer.
bi_restart() {
	local pid0 pid1 boot0 boot1 i=0
	case $1 in
	graceful | kill9)
		pid0=$(bi_mainpid) || pid0=""
		case $pid0 in '' | 0 | *[!0-9]*) echo "$BI_UNIT is not running before the $1 restart (MainPID '$pid0')"; return 1 ;; esac
		if [ "$1" = graceful ]; then
			bi_board "systemctl restart $BI_UNIT" || { echo "systemctl restart $BI_UNIT failed"; return 1; }
		else
			bi_board "systemctl kill -s KILL --kill-whom=main $BI_UNIT" || { echo "systemctl kill -s KILL $BI_UNIT failed"; return 1; }
			sleep "$BI_KILL_WAIT"
			bi_board "systemctl is-active --quiet $BI_UNIT || systemctl start $BI_UNIT" ||
				{ echo "$BI_UNIT is not active after the kill -9 and a start"; return 1; }
		fi
		pid1=$(bi_mainpid) || pid1=""
		case $pid1 in '' | 0 | *[!0-9]*) echo "$BI_UNIT has no MainPID after the $1 restart ('$pid1')"; return 1 ;; esac
		[ "$pid1" != "$pid0" ] || { echo "$BI_UNIT MainPID is still $pid0: the $1 restart did not happen"; return 1; }
		echo "$BI_UNIT restarted ($1): MainPID $pid0 -> $pid1"
		;;
	hard)
		boot0=$(bi_bootid) || boot0=""
		[ -n "$boot0" ] || { echo "cannot read the board's boot_id before the reboot"; return 1; }
		# the connection drops with the board, so this exit status means nothing
		bi_board "echo 1 > $BI_ROOT/proc/sys/kernel/sysrq; echo b > $BI_ROOT/proc/sysrq-trigger" || true
		sleep "$BI_BOOT_WAIT"
		while [ "$i" -lt 60 ]; do
			if bi_board true 2>/dev/null; then break; fi
			i=$((i + 1))
			sleep 5
		done
		[ "$i" -lt 60 ] || { echo "the board did not come back within 5 minutes"; return 1; }
		boot1=$(bi_bootid) || boot1=""
		[ -n "$boot1" ] || { echo "cannot read the board's boot_id after the reboot"; return 1; }
		[ "$boot1" != "$boot0" ] || { echo "boot_id is still $boot0: the board did not reboot"; return 1; }
		echo "board rebooted: boot_id $boot0 -> $boot1"
		;;
	*)
		echo "bi_restart: unknown mode '$1'"
		return 1
		;;
	esac
	# every start re-seals the barrier: unseal before asking for keys
	if [ -n "$BI_UNSEAL" ]; then
		bi_unseal || { echo "the unseal after the $1 restart failed"; return 1; }
	fi
	bi_ready "$BI_READY_WAIT" && return 0
	if [ -z "$BI_UNSEAL" ] && bi_sealed; then
		echo "xkmsd is sealed after the $1 restart: pass --unseal-file"
		return 1
	fi
	echo "xkmsd does not answer after the $1 restart"
	return 1
}

# --- the durability ledger: every acknowledged write is recorded, then re-checked ----------
# A ledger line is: kind|id|a|b|c|d. A try is written before the create is sent;
# every other kind only after xkmsctl reported success.
# kinds: try (key id), ack (key id, its create was acknowledged),
#        sym (key id, ciphertext, nonce, tag, plaintext), sig (key id, signature, message),
#        meta (key id, sha256 of the key's metadata), cert (cert id, PEM sha256, PEM file).

bi_ledger() { echo "$BI_WORK/ledger.${1:-main}"; }

# bi_ack <ledger> <id>: xkmsd acknowledged the create of <id>; from now the key
# is owed. Record it before any follow-up call, so a failed or skipped read
# (BI_WRITE_FAIL_OK included) can never drop it from the verification.
bi_ack() { echo "ack|$2||||" >>"$1"; }

# bi_prove <ledger> <id>: right after the acknowledged create of the symmetric
# key <id>, have xkmsd encrypt a fixed per-key challenge and record the answer
# in the ledger (a sym line). The ciphertext and its tag are bound to the key
# material, so bi_verify_set decrypting it later detects a key replaced by
# another one that keeps the same metadata, which an ack or a metadata
# fingerprint alone cannot. It fails (and records nothing) when the proof
# cannot be made: the caller must treat that as a failure, never skip it.
bi_prove() {
	local L=$1 id=$2 j ct nonce tag
	j=$(bi_ctl -o json key encrypt "$id" "proof-$id" 2>/dev/null) || return 1
	ct=$(bi_jget "$j" ciphertext) nonce=$(bi_jget "$j" nonce) tag=$(bi_jget "$j" tag)
	[ -n "$ct" ] && [ -n "$nonce" ] && [ -n "$tag" ] || return 1
	echo "sym|$id|$ct|$nonce|$tag|proof-$id" >>"$L"
}

# bi_write_set <name> <count> <prefix>: write count keys, a signature or ciphertext each, and a certificate.
bi_write_set() {
	local name=$1 n=$2 pfx=$3 i id j ct nonce tag sig L
	L=$(bi_ledger "$name")
	for ((i = 0; i < n; i++)); do
		id="$pfx-$i"
		# A create that never got an answer (failed, or cut off) is unknown:
		# bi_verify_set reports it and owes it nothing.
		echo "try|$id||||" >>"$L"
		if [ $((i % 2)) -eq 0 ]; then
			bi_ctl key generate "$id" --key-type symmetric --algorithm aes-256-gcm --key-size 256 >/dev/null 2>&1 || {
				bi_wfail "write $id: generate"
				continue
			}
			bi_ack "$L" "$id"
			j=$(bi_ctl -o json key encrypt "$id" "plain-$id" 2>/dev/null) || { bi_wfail "write $id: encrypt after an acknowledged create"; continue; }
			ct=$(bi_jget "$j" ciphertext) nonce=$(bi_jget "$j" nonce) tag=$(bi_jget "$j" tag)
			echo "sym|$id|$ct|$nonce|$tag|plain-$id" >>"$L"
		else
			bi_ctl key generate "$id" --key-algorithm ecdsa --curve P-256 --key-type signing >/dev/null 2>&1 || {
				bi_wfail "write $id: generate"
				continue
			}
			bi_ack "$L" "$id"
			j=$(bi_ctl -o json key sign "$id" "msg-$id" 2>/dev/null) || { bi_wfail "write $id: sign after an acknowledged create"; continue; }
			sig=$(bi_jget "$j" signature)
			echo "sig|$id|$sig|msg-$id||" >>"$L"
		fi
		j=$(bi_ctl -o json key get "$id" 2>/dev/null) || { bi_wfail "write $id: get after an acknowledged create"; continue; }
		echo "meta|$id|$(printf '%s' "$j" | bi_sha)|||" >>"$L"
	done
	[ "${BI_WRITE_CERT:-1}" = 1 ] || return 0
	# one certificate object per set. Nothing reads the CA's private key, so it
	# goes at once, with one an earlier run left in this directory.
	if [ ! -f "$BI_WORK/$name.ca.crt" ]; then
		bi_ctl cert generate-ca --cn "burnin-$name" --output "$BI_WORK/$name.ca.crt" --key-output "$BI_WORK/$name.ca.key" >/dev/null 2>&1 || {
			rm -f "$BI_WORK/$name.ca.key"
			bi_wfail "write $name: generate-ca"
			return 0
		}
	fi
	rm -f "$BI_WORK/$name.ca.key"
	if bi_ctl cert save "$pfx-cert" "$BI_WORK/$name.ca.crt" >/dev/null 2>&1; then
		echo "cert|$pfx-cert|$(bi_sha <"$BI_WORK/$name.ca.crt")|$BI_WORK/$name.ca.crt||" >>"$L"
	else
		bi_wfail "write $pfx-cert: cert save"
	fi
}

# Background writers. Each creates keys into ledger <name>, one bi_write_set at
# a time, and looks at the stop flag only between those: a request it started
# runs to its answer, so a create xkmsctl acknowledged is always in the ledger
# before the writer exits. Each writer is its own process group (with its
# xkmsctl, see bi_ctl), which bi_stop_writers kills only as a last resort.
BI_WRITERS=()
BI_STOP_FLAG=""

# bi_spawn_writer <name> <id prefix>: starts one writer; appends its PID to BI_WRITERS.
bi_spawn_writer() {
	[ -n "$BI_STOP_FLAG" ] || {
		BI_STOP_FLAG=$BI_WORK/.stop-writers.$$
		rm -f "$BI_STOP_FLAG"
		trap 'bi_stop_writers 0' EXIT
		trap 'exit 130' INT TERM
	}
	set -m
	(
		set +m
		BI_WRITE_FAIL_OK=1 BI_WRITE_CERT=0
		i=0
		while [ ! -e "$BI_STOP_FLAG" ]; do
			bi_write_set "$1" 1 "$2-$i"
			i=$((i + 1))
		done
	) </dev/null >/dev/null 2>&1 &
	BI_WRITERS+=($!)
	set +m
}

# bi_stop_writers [<secs>]: sets the stop flag and waits up to <secs> (default
# BI_DRAIN_SECS, else three xkmsctl timeouts plus 10) for every writer to finish
# its request and exit. A writer still running then is killed with its whole
# process group; its last request stays unknown (a try with no ack), never absent.
bi_stop_writers() {
	local secs=${1:-${BI_DRAIN_SECS:-$((3 * ${BI_CTL_TIMEOUT:-60} + 10))}} p t=0 left running
	[ "${#BI_WRITERS[@]}" -gt 0 ] || return 0
	: >"$BI_STOP_FLAG"
	while :; do
		# jobs -r: the background jobs still running (an exited writer is
		# not, though kill -0 would still find its zombie)
		running=" $(jobs -rp | tr '\n' ' ') "
		left=()
		for p in "${BI_WRITERS[@]}"; do
			case $running in *" $p "*) left+=("$p") ;; esac
		done
		[ "${#left[@]}" -gt 0 ] && [ "$t" -lt "$secs" ] || break
		sleep 1
		t=$((t + 1))
	done
	for p in "${left[@]}"; do
		echo "writer $p still in a request after ${secs}s: killing its process group; that request is unknown"
		kill -KILL -- "-$p" 2>/dev/null
	done
	for p in "${BI_WRITERS[@]}"; do wait "$p" 2>/dev/null; done
	BI_WRITERS=()
	rm -f "$BI_STOP_FLAG"
}

# bi_verify_set <name>: every ledger entry must still hold; a miss is CRITICAL.
bi_verify_set() {
	local name=$1 L kind id a b c d j n=0 bad=0 out ok
	L=$(bi_ledger "$name")
	[ -s "$L" ] || { bi_fail "verify $name: empty ledger"; return 0; }
	local -A open=()
	while IFS='|' read -r kind id a b c d; do
		[ "$kind" != try ] || { open[$id]=1; continue; }
		n=$((n + 1))
		case $kind in
		ack)
			unset "open[$id]"
			if ! bi_ctl key get "$id" >/dev/null 2>&1; then
				bi_crit "acknowledged key $id does not exist"
				bad=$((bad + 1))
			fi
			;;
		meta)
			if ! j=$(bi_ctl -o json key get "$id" 2>/dev/null); then
				bi_crit "acknowledged key $id is gone"
				bad=$((bad + 1))
			elif [ "$(printf '%s' "$j" | bi_sha)" != "$a" ]; then
				bi_crit "key $id changed: metadata fingerprint differs"
				bad=$((bad + 1))
			fi
			;;
		sym)
			# only a decrypt that succeeds and returns exactly the plaintext
			# (or exactly its base64) passes: an error, a timeout, a wrong key
			# or other bytes is a failure, never a pass
			ok=0
			if out=$(bi_ctl key decrypt "$id" "$a" --nonce "$b" --tag "$c" 2>/dev/null); then
				! bi_plain_is "$out" "$d" || ok=1
			fi
			[ "$ok" = 1 ] || { bi_crit "key $id: acknowledged ciphertext no longer decrypts to its plaintext"; bad=$((bad + 1)); }
			;;
		sig)
			if ! bi_ctl key verify "$id" "$b" "$a" >/dev/null 2>&1; then
				bi_crit "key $id: acknowledged signature no longer verifies (key lost or changed)"
				bad=$((bad + 1))
			fi
			;;
		cert)
			# the text, with or without its last newline, must have the hash
			# that the ledger took when the certificate was saved
			ok=0
			if out=$(bi_ctl cert get "$id" 2>/dev/null) && [ -n "$out" ]; then
				if [ "$(printf '%s\n' "$out" | bi_sha)" = "$a" ] || [ "$(printf '%s' "$out" | bi_sha)" = "$a" ]; then ok=1; fi
			fi
			[ "$ok" = 1 ] || { bi_crit "certificate $id lost or changed"; bad=$((bad + 1)); }
			;;
		esac
	done <"$L"
	# Never absent, never owed: the request failed or was cut off, so whether
	# xkmsd kept it is unknown.
	[ "${#open[@]}" -eq 0 ] || echo "verify $name: ${#open[@]} create(s) never acknowledged (failed or in flight at a stop or cut): unknown, not checked"
	[ "$n" -gt 0 ] || { bi_fail "verify $name: no acknowledged write in the ledger"; return 0; }
	BI_CHECKS=$((BI_CHECKS + 1))
	if [ "$bad" -eq 0 ]; then
		echo "PASS verify $name: $n ledger entries intact"
	else
		BI_FAILED=$((BI_FAILED + 1))
		echo "FAIL verify $name: $bad of $n ledger entries lost or changed"
	fi
}

# bi_proc_sample: the daemon's RSS in KiB and open descriptors, "rss fds", from
# the board. Without both numbers, each above 0, it prints nothing and fails.
# BusyBox ls prints the rest and fails when a descriptor closes during the
# listing, so only an empty listing is refused, not the status of ls.
bi_proc_sample() {
	local out
	out=$(bi_board "p=\$(systemctl show -p MainPID --value $BI_UNIT)
case \$p in '' | 0* | *[!0-9]*) exit 1 ;; esac
r=\$(awk '/^VmRSS:/{print \$2}' $BI_ROOT/proc/\$p/status)
f=\$(ls $BI_ROOT/proc/\$p/fd)
[ -n \"\$f\" ] || exit 1
echo \"rss=\$r fds=\$(echo \"\$f\" | wc -l)\"" 2>/dev/null) || return 1
	[[ $out =~ ^rss=([1-9][0-9]*)\ fds=\ *([1-9][0-9]*)$ ]] || return 1
	echo "${BASH_REMATCH[1]} ${BASH_REMATCH[2]}"
}

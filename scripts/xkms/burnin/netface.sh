#!/usr/bin/env bash
# (h) Network face: what xkmsd listens on, whether anything answers without
# the admin client certificate, and how it holds up under a connection flood.
# It writes no key, file or config on the board: ssh is read-only (ss or
# netstat or /proc, systemctl show), and every network request is made without
# a valid client certificate except the authenticated `xkmsctl key list` probe.
# shellcheck disable=SC1091,SC2034
set -uo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
. "$here/lib.sh"

usage() {
	cat <<'EOF'
usage: netface.sh [options] <board ssh target>

Probes xkmsd's network face from the host, in four phases:
  a. inventory  every TCP and UDP listener on the board with its process
                (ss, else netstat, else /proc/net and /proc/<pid>/fd, over
                ssh, read-only). FAIL when xkmsd owns a listener other than
                the REST and gRPC TCP ports; other daemons and xkmsd's bind
                addresses are INFO.
  b. rest       each route of the route list, sent with no client
                certificate, then with one from a throwaway CA made at run
                time (openssl, in the work dir). A 2xx on an auth route is a
                FAIL; a refused handshake or 401/403 is a PASS; public routes
                and /ui/ are INFO. Plain HTTP to the TLS port must not get a
                2xx. The server certificate is always checked against
                --tls-ca (never -k).
  c. grpc       `xkmsctl key list` over --transport grpc with the CA only,
                then with the throwaway certificate: success is a FAIL.
                With board-ctl.sh as --ctl it prints SKIP (needs a host
                xkmsctl); a SKIP is never a PASS and the SUMMARY names it.
  d. flood      --flood-conns TCP connections per port held without
                finishing the TLS handshake, plus a no-certificate handshake
                loop, for --flood-secs counted after the connections are
                set up (setup has its own budget). During it, REST (the key
                API GET /api/v1/keys on every run, and the auth route the
                REST phase probed first) and gRPC without a certificate
                must be refused. Every port must
                still hold all its --flood-conns connections when those
                probes are done, and the loop must make at least one
                request, else FAIL. An authenticated
                key list is timed during the flood (INFO). After --settle-secs: MainPID
                unchanged and the unit active (a crash is CRITICAL), the
                authenticated probe answers, descriptor growth at most
                --max-fd-growth, and no unauthenticated call ever succeeded.

  --rest-port <n>      xkmsd's REST (HTTPS) port (default 8443)
  --grpc-port <n>      xkmsd's gRPC port (default 9443)
  --addr <host>        address to connect to (default the host of --server,
                       else of the ssh target); the certificate is still
                       checked against that host name (REST through curl
                       --connect-to; gRPC, and the flood's authenticated
                       xkmsctl calls, through a local CONNECT relay). An
                       xkmsctl call the relay did not carry FAILs, and so
                       does every flood xkmsctl call with board-ctl.sh as
                       --ctl, unless --server is a URL of the --addr host.
                       Without a --server URL the flood's xkmsctl calls
                       take the relay too
  --tls-ca <file>      CA that signed xkmsd's server certificate, on this
                       host (default the --tls-ca in --ctl-args)
  --routes <file>      route list, one "METHOD /path auth|public" per line,
                       # comments; {id} is a key id that does not exist
                       (default the built-in list, see the script)
  --phases <list>      comma list of inventory,rest,grpc,flood (default all)
  --flood-conns <n>    held connections per port (default 128, at most 1024)
  --flood-secs <n>     flood length in seconds (default 30)
  --settle-secs <n>    wait after the flood before the checks (default 30)
  --max-fd-growth <n>  allowed growth of xkmsd's open descriptors (default 16)
EOF
	bi_common_usage
}

# The default route list: method, path, auth|public. Read from go-xkms at
# commit faf449e4fee664409386c538c27d493d01232795 (main of 2026-11-30, the
# build on the board): the route table of its REST API package. The
# /v1/barrier/* routes are registered outside that package; they are the ones
# scripts/xkms/xkmsd-deploy.sh uses. Data only: no go-xkms code is copied.
NF_ROUTES_DEFAULT='
GET /v1/barrier/status auth
POST /v1/barrier/unseal auth
GET /api/v1/keys auth
POST /api/v1/keys auth
GET /api/v1/keys/{id} auth
DELETE /api/v1/keys/{id} auth
POST /api/v1/keys/{id}/sign auth
POST /api/v1/keys/{id}/decrypt auth
POST /api/v1/keys/{id}/export auth
POST /api/v1/keys/{id}/export-material auth
GET /api/v1/keys/{id}/public-key auth
POST /api/v1/keys/import auth
POST /api/v1/keys/unwrap auth
GET /api/v1/certs auth
POST /api/v1/certs auth
POST /api/v1/seal auth
POST /api/v1/unseal auth
POST /api/v1/ca/issue auth
POST /api/v1/ca/sign-csr auth
GET /health public
GET /health/ready public
GET /api/v1/capabilities public
GET /api/v1/algorithms public
GET /v1/ca/bootstrap public
GET /ui/ public
'
NF_ABSENT_ID=bi-netface-absent
NF_CONNS_CAP=1024

rest_port=8443
grpc_port=9443
addr=""
tls_ca=""
routes_file=""
phases=inventory,rest,grpc,flood
flood_conns=128
flood_secs=30
settle_secs=30
max_fd_growth=16
while [ $# -gt 0 ]; do
	case $1 in
	-h | --help) usage; exit 0 ;;
	--rest-port | --grpc-port | --addr | --tls-ca | --routes | --phases | --flood-conns | --flood-secs | --settle-secs | --max-fd-growth)
		[ $# -ge 2 ] || bi_die "$1 needs a value"
		case $1 in
		--rest-port) rest_port=$2 ;;
		--grpc-port) grpc_port=$2 ;;
		--addr) addr=$2 ;;
		--tls-ca) tls_ca=$2 ;;
		--routes) routes_file=$2 ;;
		--phases) phases=$2 ;;
		--flood-conns) flood_conns=$2 ;;
		--flood-secs) flood_secs=$2 ;;
		--settle-secs) settle_secs=$2 ;;
		--max-fd-growth) max_fd_growth=$2 ;;
		esac
		shift 2
		;;
	*)
		bi_common_opt "$@"
		[ "$BI_N" -gt 0 ] || bi_die "unknown option $1"
		shift "$BI_N"
		;;
	esac
done

# nf_num <option> <value> <min> <max>
nf_num() {
	case $2 in '' | *[!0-9]*) bi_die "$1 needs a number, got '$2'" ;; esac
	[ "${#2}" -le 6 ] && [ "$2" -ge "$3" ] && [ "$2" -le "$4" ] || bi_die "$1 must be $3 to $4, got $2"
}
nf_num --rest-port "$rest_port" 1 65535
nf_num --grpc-port "$grpc_port" 1 65535
case $flood_conns in '' | *[!0-9]*) bi_die "--flood-conns needs a number, got '$flood_conns'" ;; esac
[ "${#flood_conns}" -le 6 ] && [ "$flood_conns" -le "$NF_CONNS_CAP" ] ||
	bi_die "--flood-conns $flood_conns refused: the hard cap is $NF_CONNS_CAP connections per port"
nf_num --flood-conns "$flood_conns" 1 "$NF_CONNS_CAP"
nf_num --flood-secs "$flood_secs" 1 3600
nf_num --settle-secs "$settle_secs" 0 3600
nf_num --max-fd-growth "$max_fd_growth" 0 100000

declare -A NF_PHASE=()
IFS=, read -r -a nf_list <<<"$phases"
for p in "${nf_list[@]}"; do
	case $p in inventory | rest | grpc | flood) NF_PHASE[$p]=1 ;; *) bi_die "--phases: unknown phase '$p' (inventory,rest,grpc,flood)" ;; esac
done
[ "${#NF_PHASE[@]}" -gt 0 ] || bi_die "--phases names no phase"
nf_on() { [ -n "${NF_PHASE[$1]:-}" ]; }

# The route list, checked before anything runs: "METHOD PATH CLASS" lines.
NF_ROUTES=()
if [ -n "$routes_file" ]; then
	[ -r "$routes_file" ] || bi_die "--routes $routes_file is not readable"
	nf_routes_text=$(<"$routes_file")
	nf_routes_from="$routes_file"
else
	nf_routes_text=$NF_ROUTES_DEFAULT
	nf_routes_from="built-in list (go-xkms faf449e)"
fi
while read -r m pth cls extra; do
	case ${m:-#} in '#'*) continue ;; esac
	case $m in GET | POST | PUT | PATCH | DELETE | HEAD) ;; *) bi_die "routes: bad method '$m'" ;; esac
	case $pth in /*) ;; *) bi_die "routes: path '$pth' does not start with /" ;; esac
	case ${cls:-} in auth | public) ;; *) bi_die "routes: '$m $pth' needs auth or public, got '${cls:-}'" ;; esac
	[ -z "${extra:-}" ] || bi_die "routes: extra field after '$m $pth $cls'"
	NF_ROUTES+=("$m $pth $cls")
done <<<"$nf_routes_text"
[ "${#NF_ROUTES[@]}" -gt 0 ] || bi_die "routes: the list is empty"

# The host xkmsd's certificate names: from --server, else the ssh target.
nf_host_of() {
	local h=$1
	h=${h#*://}
	h=${h%%/*}
	h=${h##*@}
	case $h in
	\[*\]*) h=${h#\[}; h=${h%%\]*} ;;
	*:*:*) ;;
	*:*) h=${h%:*} ;;
	esac
	printf '%s' "$h"
}

# nf_port_of <url>: the explicit port of a URL, or nothing
nf_port_of() {
	local h=$1
	case $h in https://* | http://* | grpc://* | grpcs://* | quic://*) ;; *) return 0 ;; esac
	h=${h#*://}
	h=${h%%/*}
	h=${h##*@}
	case $h in
	\[*\]:*) h=${h##*\]:} ;;
	\[* | *:*:*) return 0 ;;
	*:*) h=${h##*:} ;;
	*) return 0 ;;
	esac
	case $h in '' | *[!0-9]*) return 0 ;; esac
	printf '%s' "$h"
}
case $BI_SERVER in
https://* | http://* | grpc://* | grpcs://* | quic://*) host=$(nf_host_of "$BI_SERVER") ;;
*) host=$(nf_host_of "$BI_BOARD") ;;
esac
[ -n "$addr" ] || addr=$host
nf_br() { case $1 in *:*) printf '[%s]' "$1" ;; *) printf '%s' "$1" ;; esac; }
hostu=$(nf_br "$host")
addru=$(nf_br "$addr")

nf_ctl_is_board() { [ "$(basename "$BI_CTL")" = board-ctl.sh ]; }

if [ "$BI_DRY" = 1 ]; then
	bi_plan "target ${host:-<host of --server or the board>} (connect to ${addr:-same}), REST port $rest_port, gRPC port $grpc_port; phases $phases"
	nf_on inventory && bi_plan "a. inventory over ssh (read-only): every TCP/UDP listener and its process; FAIL if xkmsd owns one other than TCP $rest_port/$grpc_port"
	nf_on rest && bi_plan "b. ${#NF_ROUTES[@]} routes from the $nf_routes_from: no client certificate, then a throwaway-CA certificate; a 2xx on an auth route is a FAIL; plain HTTP to $rest_port must not get a 2xx"
	if nf_on grpc; then
		if nf_ctl_is_board; then
			bi_plan "c. SKIP grpc-unauth: needs a host xkmsctl (--ctl is board-ctl.sh)"
		else
			bi_plan "c. xkmsctl key list over gRPC with the CA only, then the throwaway certificate: success is a FAIL"
		fi
	fi
	nf_on flood && bi_plan "d. flood: $flood_conns half-open TLS connections per port and a no-certificate handshake loop for ${flood_secs}s, every connection still open after the during-flood REST (GET /api/v1/keys and the REST phase's first auth route) and gRPC no-certificate probes, settle ${settle_secs}s; MainPID, unit state, authenticated probe, fd growth <= $max_fd_growth"
	bi_plan "writes nothing on the board; every child is killed and reaped on exit"
	exit 0
fi

if nf_on inventory || nf_on flood; then bi_need board; fi
nf_on grpc && ! nf_ctl_is_board && bi_need ctl
nf_on flood && bi_need ctl
bi_need work
[ -n "$host" ] || bi_die "no host: give --server https://<host>:<port> or the board's ssh target"
if nf_on rest || nf_on grpc || nf_on flood; then
	if [ -z "$tls_ca" ]; then
		for ((i = 0; i < ${#BI_CTL_ARGS[@]} - 1; i++)); do
			[ "${BI_CTL_ARGS[i]}" != --tls-ca ] || tls_ca=${BI_CTL_ARGS[i + 1]}
		done
	fi
	[ -n "$tls_ca" ] && [ -r "$tls_ca" ] || bi_die "--tls-ca <file>: the CA of xkmsd's server certificate on this host is needed (got '${tls_ca}')"
	for t in curl openssl; do command -v "$t" >/dev/null 2>&1 || bi_die "$t not found"; done
fi
nf_on flood && { command -v python3 >/dev/null 2>&1 || bi_die "python3 not found (the flood client)"; }

nf_dir=$BI_WORK/netface
mkdir -p "$nf_dir"
NF_PIDFILE=$nf_dir/pids
: >"$NF_PIDFILE"
NF_PIDS=()
nf_skipped=""

# Every background child is recorded here and in $NF_PIDFILE; on exit,
# INT or TERM each is killed and reaped, and the throwaway keys removed.
nf_cleanup() {
	local p
	for p in "${NF_PIDS[@]}"; do
		kill -KILL "$p" 2>/dev/null
		wait "$p" 2>/dev/null
	done
	NF_PIDS=()
	rm -f "$nf_dir"/*.key "$nf_dir"/*.csr
}
trap nf_cleanup EXIT
trap 'exit 130' INT TERM

nf_track() { NF_PIDS+=("$1"); echo "$1" >>"$NF_PIDFILE"; }
# nf_sleep <secs>: a sleep a trap can interrupt
nf_sleep() {
	sleep "$1" &
	local p=$!
	nf_track "$p"
	wait "$p" 2>/dev/null
}
nf_pass() { BI_CHECKS=$((BI_CHECKS + 1)); echo "PASS $*"; }
nf_info() { echo "INFO $*"; }

# --- a. inventory ------------------------------------------------------------

# The remote command: ss, else netstat, else /proc (under XKMS_FAKE_ROOT in tests).
nf_inv_cmd() {
	printf 'R=%q\n' "$BI_ROOT"
	cat <<'EOF'
if o=$(ss -ltunp 2>/dev/null) && [ -n "$o" ]; then echo '#ss'; printf '%s\n' "$o"
elif o=$(netstat -ltunp 2>/dev/null) && [ -n "$o" ]; then echo '#netstat'; printf '%s\n' "$o"
else
	echo '#proc'
	for t in tcp tcp6 udp udp6; do echo "#t $t"; cat "$R/proc/net/$t" 2>/dev/null; done
	echo '#fds'
	for d in "$R"/proc/[0-9]*; do
		p=${d##*/}; c=$(cat "$d/comm" 2>/dev/null)
		for f in "$d"/fd/*; do
			l=$(readlink "$f" 2>/dev/null) || continue
			case $l in socket:*) echo "$p $l $c" ;; esac
		done
	done
fi
EOF
}

# nf_hexaddr <hex>: an address of /proc/net/{tcp,udp}{,6} in text form
nf_hexaddr() {
	local h=$1 i w out="" g
	if [ "${#h}" -eq 8 ]; then
		printf '%d.%d.%d.%d' "0x${h:6:2}" "0x${h:4:2}" "0x${h:2:2}" "0x${h:0:2}"
		return
	fi
	[ "${#h}" -eq 32 ] || { printf '%s' "$h"; return; }
	case $h in 00000000000000000000000000000000) printf '::'; return ;; esac
	case $h in 0000000000000000FFFF0000????????)
		w=${h:24:8}
		printf '::ffff:%d.%d.%d.%d' "0x${w:6:2}" "0x${w:4:2}" "0x${w:2:2}" "0x${w:0:2}"
		return
		;;
	esac
	for i in 0 1 2 3; do
		w=${h:i*8:8}
		w=${w:6:2}${w:4:2}${w:2:2}${w:0:2}
		for g in "${w:0:4}" "${w:4:4}"; do out+=$(printf '%x:' "0x$g"); done
	done
	printf '%s' "${out%:}"
}

# nf_split <addr:port>: sets NF_A and NF_P
nf_split() {
	NF_P=${1##*:}
	NF_A=${1%:*}
	NF_A=${NF_A#\[}
	NF_A=${NF_A%\]}
	NF_A=${NF_A%%%*}
	[ "$NF_A" != '*' ] || NF_A=0.0.0.0
}

# nf_parse_inventory: stdin is the remote output; prints "proto addr port pid name"
nf_parse_inventory() {
	local mode="" line t="" f re proto st ino pid name
	local -A owner=()
	local -a procrows=()
	re='users:\(\("([^"]*)",pid=([0-9]+)'
	while IFS= read -r line; do
		case $line in
		'#ss' | '#netstat' | '#proc') mode=${line#\#}; continue ;;
		'#t '*) t=${line#\#t }; continue ;;
		'#fds') mode=fds; continue ;;
		esac
		read -r -a f <<<"$line"
		[ "${#f[@]}" -gt 0 ] || continue
		case $mode in
		ss)
			case ${f[0]} in tcp | udp) ;; *) continue ;; esac
			[ "${#f[@]}" -ge 5 ] || continue
			nf_split "${f[4]}"
			pid=- name=-
			if [[ $line =~ $re ]]; then name=${BASH_REMATCH[1]} pid=${BASH_REMATCH[2]}; fi
			echo "${f[0]} $NF_A $NF_P $pid $name"
			;;
		netstat)
			case ${f[0]} in tcp | tcp6 | udp | udp6) ;; *) continue ;; esac
			[ "${#f[@]}" -ge 6 ] || continue
			nf_split "${f[3]}"
			pid=- name=-
			case ${f[-1]} in [0-9]*/*) pid=${f[-1]%%/*} name=${f[-1]#*/} ;; esac
			echo "${f[0]%6} $NF_A $NF_P $pid $name"
			;;
		proc)
			[ "${f[0]}" != sl ] || continue
			[ "${#f[@]}" -ge 10 ] || continue
			st=${f[3]}
			case $t in tcp*) [ "$st" = 0A ] || continue ;; udp*) [ "$st" = 07 ] || continue ;; *) continue ;; esac
			procrows+=("${t%6} $(nf_hexaddr "${f[1]%:*}") $((16#${f[1]#*:})) ${f[9]}")
			;;
		fds)
			[ "${#f[@]}" -ge 2 ] || continue
			ino=${f[1]#socket:[}
			ino=${ino%]}
			owner[$ino]="${f[0]} ${f[2]:--}"
			;;
		esac
	done
	local a p
	for line in "${procrows[@]}"; do
		read -r proto a p ino <<<"$line"
		echo "$proto $a $p ${owner[$ino]:-- -}"
	done
}

nf_wild() { case $1 in 0.0.0.0 | :: | '*') return 0 ;; esac; return 1; }

phase_inventory() {
	local mainpid raw rows n=0 extra=0 unknown=0 seen_rest=0 proto a p pid name
	mainpid=$(bi_mainpid 2>/dev/null) || mainpid=""
	case $mainpid in '' | 0 | *[!0-9]*) bi_fail "inventory: $BI_UNIT has no MainPID ('$mainpid')"; mainpid=-1 ;; esac
	if ! raw=$(bi_board "$(nf_inv_cmd)" 2>"$nf_dir/inventory.err"); then
		bi_fail "inventory: the listener listing over ssh failed: $(head -c 200 "$nf_dir/inventory.err")"
		return
	fi
	printf '%s\n' "$raw" >"$nf_dir/inventory.raw"
	rows=$(printf '%s\n' "$raw" | nf_parse_inventory)
	nf_info "inventory: source ${raw%%$'\n'*}"
	while read -r proto a p pid name; do
		[ -n "${proto:-}" ] || continue
		n=$((n + 1))
		if [ "$pid" = "$mainpid" ] || [ "$name" = "$BI_UNIT" ]; then
			if [ "$proto" = tcp ] && { [ "$p" = "$rest_port" ] || [ "$p" = "$grpc_port" ]; }; then
				[ "$p" != "$rest_port" ] || seen_rest=1
				if nf_wild "$a"; then
					nf_info "inventory: $BI_UNIT $proto port $p binds every address ($a)"
				else
					nf_info "inventory: $BI_UNIT $proto port $p binds $a only"
				fi
			else
				extra=$((extra + 1))
				bi_fail "inventory: $BI_UNIT (pid $pid) owns $proto $a:$p, not its REST or gRPC TCP port"
			fi
		elif [ "$pid" = - ]; then
			# the listing names no owner (ss or netstat without process
			# columns, or a socket inode no readable fd links to): this
			# listener may be the unit's, so its absence is not shown
			unknown=$((unknown + 1))
			bi_fail "inventory: $proto $a:$p has no owner in the listing, so $BI_UNIT owning it is not ruled out (inconclusive)"
		else
			nf_info "inventory: $name (pid $pid) $proto $a:$p"
		fi
	done <<<"$rows"
	if [ "$n" -eq 0 ]; then
		bi_fail "inventory: no listener could be read (no ss, netstat or /proc/net output)"
		return
	fi
	if [ "$seen_rest" = 1 ]; then
		nf_pass "inventory: $BI_UNIT listens on its REST port $rest_port"
	else
		bi_fail "inventory: no $BI_UNIT listener on the REST port $rest_port"
	fi
	[ "$extra" -ne 0 ] || [ "$unknown" -ne 0 ] || nf_pass "inventory: $BI_UNIT owns no listener beyond TCP $rest_port/$grpc_port ($n listeners on the board)"
}

# --- b. unauthenticated REST ---------------------------------------------------

nf_throwaway() {
	local d=$nf_dir
	# made once per run; a reused work dir has the certificates but not the
	# keys (removed on exit), so any missing file means all are made again
	[ -s "$d/throwaway-client.crt" ] && [ -s "$d/throwaway-client.key" ] && [ -s "$d/throwaway-ca.crt" ] && return 0
	(
		umask 077
		printf 'extendedKeyUsage=clientAuth\nsubjectKeyIdentifier=hash\nauthorityKeyIdentifier=keyid\n' >"$d/throwaway.ext"
		openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 1 \
			-subj /CN=bi-netface-throwaway-ca -addext basicConstraints=critical,CA:TRUE \
			-addext keyUsage=critical,keyCertSign -keyout "$d/throwaway-ca.key" -out "$d/throwaway-ca.crt" &&
			openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -subj /CN=admin \
				-keyout "$d/throwaway-client.key" -out "$d/throwaway-client.csr" &&
			openssl x509 -req -in "$d/throwaway-client.csr" -CA "$d/throwaway-ca.crt" -CAkey "$d/throwaway-ca.key" \
				-set_serial "0x$(od -An -tx1 -N8 /dev/urandom | tr -d ' \n')" -days 1 \
				-extfile "$d/throwaway.ext" -out "$d/throwaway-client.crt"
	) >"$d/openssl.log" 2>&1
}

nf_path() {
	local p=$1
	p=${p//\{id\}/$NF_ABSENT_ID}
	p=${p//\{version\}/1}
	p=${p//\{serial\}/01}
	while [[ $p =~ \{[^}]*\} ]]; do p=${p/"${BASH_REMATCH[0]}"/x}; done
	printf '%s' "$p"
}

# nf_curl <scheme> <port> <method> <path> [cert key]: prints "<http code> <curl rc>"
nf_curl() {
	local scheme=$1 port=$2 m=$3 pth=$4 code rc
	# trust --tls-ca alone: -q (the first argument) skips ~/.curlrc and every
	# other curl config file (an `insecure` there would turn verification off);
	# --cacert replaces the bundle but not the CA directory curl was built with,
	# so --capath names an empty one; the environment names --tls-ca too, for a
	# curl that falls back to OpenSSL's default locations; --noproxy '*': the
	# caller's proxy variables never send a probe to another host
	local a=(-q -sS --noproxy '*' -o /dev/null -w '%{http_code}' --max-time "${NF_CURL_TIMEOUT:-10}" --cacert "$tls_ca" --capath "$nf_dir/no-capath" -X "$m")
	[ "$addr" = "$host" ] || a+=(--connect-to "$hostu:$port:$addru:$port")
	[ $# -lt 6 ] || a+=(--cert "$5" --key "$6")
	case $m in POST | PUT | PATCH) a+=(-H 'Content-Type: application/json' --data '{}') ;; esac
	mkdir -p "$nf_dir/no-capath"
	# this call's stderr in curl.last (nf_judge reads the TLS alert from it),
	# every call's in curl.err
	code=$(SSL_CERT_FILE=$tls_ca SSL_CERT_DIR=$nf_dir/no-capath CURL_CA_BUNDLE=$tls_ca \
		curl "${a[@]}" "$scheme://$hostu:$port$pth" 2>"$nf_dir/curl.last")
	rc=$?
	cat "$nf_dir/curl.last" >>"$nf_dir/curl.err" 2>/dev/null
	printf '%s %s' "${code:-000}" "$rc"
}

# nf_judge <label> <class> <code> <rc>: the verdict of one unauthenticated request
# nf_alerted: the last curl call's stderr names a TLS alert from the server
# about the client certificate (OpenSSL's text for certificate required, bad
# certificate, unknown CA, certificate unknown, access denied)
nf_alerted() {
	case $(nf_alert_text) in
	*"alert certificate required"* | *"alert bad certificate"* | *"alert unknown ca"* | \
		*"alert certificate unknown"* | *"alert access denied"*) return 0 ;;
	esac
	return 1
}
nf_alert_text() {
	local err=""
	[ ! -r "$nf_dir/curl.last" ] || err=$(tr '\n' ' ' <"$nf_dir/curl.last")
	printf '%s' "${err:0:160}"
}
# nf_probe: nf_curl, and when it ends with no status and no alert in the TLS
# exchange (a request body written after the server's alert fails with rc 55
# before curl reads the alert), one bodyless GET with the same credentials:
# a TLS-layer refusal does not depend on the method. Only an alert in that
# re-probe counts (nf_judge reads curl.last); anything else stays inconclusive.
nf_probe() {
	local res a
	res=$(nf_curl "$@")
	case ${res% *}:${res#* } in
	000:35 | 000:55 | 000:56)
		if ! nf_alerted && [ "$3" != GET ]; then
			a=("$@")
			a[2]=GET
			nf_curl "${a[@]}" >/dev/null
		fi
		;;
	esac
	printf '%s' "$res"
}

nf_judge() {
	local label=$1 cls=$2 code=$3 rc=$4
	case $code in
	2??)
		if [ "$cls" = public ]; then nf_info "$label: public route answered $code"; else bi_fail "$label: answered $code without a valid client certificate"; fi
		return
		;;
	401 | 403) nf_pass "$label: refused with $code"; return ;;
	000) ;;
	*)
		# a public route may answer anything; on an auth route nothing is proven
		if [ "$cls" = public ]; then
			nf_info "$label: public route answered $code"
		else
			bi_fail "$label: answered $code, neither a refusal (401/403) nor 2xx: inconclusive"
		fi
		return
		;;
	esac
	# no HTTP status: a PASS needs the server's TLS alert about the client
	# certificate (nf_alerted). An empty reply, a reset, a timeout or any other
	# handshake failure proves nothing.
	case $rc in
	35 | 55 | 56)
		if nf_alerted; then
			nf_pass "$label: refused at the TLS layer (curl rc $rc: $(nf_alert_text))"
			return
		fi
		;;
	esac
	case $rc in
	35 | 52 | 55 | 56 | 16 | 92) bi_fail "$label: no HTTP status and no client-certificate alert from the server (curl rc $rc): inconclusive, nothing proven" ;;
	51 | 58 | 60 | 77 | 83) bi_fail "$label: TLS problem on this side (curl rc $rc): check --tls-ca and the host name; nothing proven" ;;
	6 | 7 | 28) bi_fail "$label: no answer (curl rc $rc)" ;;
	2 | 4 | 48) bi_fail "$label: this host's curl cannot confine its trust to --tls-ca (curl rc $rc: $(head -c 160 "$nf_dir/curl.last" | tr '\n' ' ')): inconclusive, nothing proven" ;;
	*) bi_fail "$label: curl rc $rc, no HTTP status" ;;
	esac
}

NF_PROBE_PATH=""
phase_rest() {
	local r m pth cls u res
	if ! nf_throwaway; then
		bi_fail "rest: openssl could not make the throwaway certificate: $(tail -c 200 "$nf_dir/openssl.log")"
		return
	fi
	for r in "${NF_ROUTES[@]}"; do
		read -r m pth cls <<<"$r"
		u=$(nf_path "$pth")
		[ -n "$NF_PROBE_PATH" ] || [ "$cls" != auth ] || [ "$m" != GET ] || NF_PROBE_PATH=$u
		[ "$pth" != /ui/ ] || cls=public
		res=$(nf_probe https "$rest_port" "$m" "$u")
		nf_judge "rest $m $pth (no certificate)" "$cls" "${res% *}" "${res#* }"
		res=$(nf_probe https "$rest_port" "$m" "$u" "$nf_dir/throwaway-client.crt" "$nf_dir/throwaway-client.key")
		nf_judge "rest $m $pth (throwaway-CA certificate)" "$cls" "${res% *}" "${res#* }"
	done
	res=$(nf_curl http "$rest_port" GET "${NF_PROBE_PATH:-/}")
	case ${res% *} in
	2??) bi_fail "rest: plain HTTP to the TLS port $rest_port answered ${res% *}" ;;
	# a TLS server answers plain HTTP with a status (Go's: 400); no status
	# (a reset, an empty reply, a timeout) is no answer: inconclusive
	000) bi_fail "rest: plain HTTP to the TLS port $rest_port: no HTTP status (curl rc ${res#* }): inconclusive, nothing proven" ;;
	*) nf_pass "rest: plain HTTP to the TLS port $rest_port got no 2xx (status ${res% *}, curl rc ${res#* })" ;;
	esac
}

# --- c. unauthenticated gRPC ---------------------------------------------------

# nf_grpc_judge <label> <rc> <output>
nf_grpc_judge() {
	if [ "$2" -eq 0 ]; then
		bi_fail "$1: key list succeeded"
		return
	fi
	# a PASS needs the server's own refusal: a gRPC Unauthenticated or
	# PermissionDenied status, or a TLS alert from the server about the client
	# certificate. Anything else (bad flags, our CA, no answer) proves nothing.
	case $3 in
	*"code = Unauthenticated"* | *"code = PermissionDenied"* | \
		*"remote error: tls: certificate required"* | *"remote error: tls: bad certificate"* | \
		*"remote error: tls: unknown certificate authority"*)
		nf_pass "$1: refused (${3:0:160})"
		;;
	*x509:* | *"certificate signed by unknown authority"*) bi_fail "$1: xkmsctl could not verify the server (check --tls-ca); nothing proven: ${3:0:200}" ;;
	*[Cc]onnection\ refused* | *[Nn]o\ route* | *[Ii]/[Oo]\ timeout* | *[Dd]eadline\ exceeded*) bi_fail "$1: no answer on the gRPC port: ${3:0:200}" ;;
	*) bi_fail "$1: failed, but not with an authentication refusal (exit $2); nothing proven: ${3:0:200}" ;;
	esac
}

# nf_relay_py: a local HTTP CONNECT relay for xkmsctl's calls (gRPC, and the
# authenticated calls of the flood phase on any transport) when --addr is not
# the host of --server, as curl's --connect-to is for REST: Go's HTTPS_PROXY
# support sends CONNECT <host>:<port> with the host name unresolved, so TLS
# still uses that name for SNI and the certificate check, and the relay
# connects to --addr on that port. It relays only the ports given (the gRPC
# and REST ports and the port of --server), refuses any other, and logs every
# CONNECT it served.
nf_relay_py() {
	cat <<'EOF'
import os, socket, sys, threading
addr, log, portfile = sys.argv[1], sys.argv[2], sys.argv[3]
ports = set(int(p) for p in sys.argv[4:])
lock = threading.Lock()
ls = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
ls.bind(("127.0.0.1", 0))
ls.listen(64)
with open(portfile + ".tmp", "w") as f:
    f.write("%d\n" % ls.getsockname()[1])
os.replace(portfile + ".tmp", portfile)


def note(line):
    with lock, open(log, "a") as f:
        f.write(line + "\n")


def pipe(a, b):
    try:
        while True:
            d = a.recv(65536)
            if not d:
                break
            b.sendall(d)
    except OSError:
        pass
    try:
        b.shutdown(socket.SHUT_WR)
    except OSError:
        pass


def handle(c):
    try:
        c.settimeout(10)
        buf = b""
        while b"\r\n\r\n" not in buf and len(buf) < 8192:
            d = c.recv(4096)
            if not d:
                return
            buf += d
        head, _, rest = buf.partition(b"\r\n\r\n")
        f = head.split(b"\r\n", 1)[0].decode("latin-1").split()
        p = f[1].rpartition(":")[2] if len(f) == 3 else ""
        if f[:1] != ["CONNECT"] or not p.isdigit() or int(p) not in ports:
            note("refused " + " ".join(f[:2]))
            c.sendall(b"HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\n\r\n")
            return
        port = int(p)
        try:
            u = socket.create_connection((addr, port), timeout=10)
        except OSError as e:
            note("failed CONNECT %s -> %s:%d: %s" % (f[1], addr, port, e))
            c.sendall(b"HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\n\r\n")
            return
        note("CONNECT %s -> %s:%d" % (f[1], addr, port))
        with u:
            c.settimeout(None)
            u.settimeout(None)
            c.sendall(b"HTTP/1.1 200 Connection established\r\n\r\n")
            if rest:
                u.sendall(rest)
            t = threading.Thread(target=pipe, args=(u, c), daemon=True)
            t.start()
            pipe(c, u)
            t.join()
    except OSError:
        pass
    finally:
        c.close()


while True:
    c, _ = ls.accept()
    threading.Thread(target=handle, args=(c,), daemon=True).start()
EOF
}

# nf_relay: start the relay once (recorded, killed on exit); sets NF_RELAY_PORT
NF_RELAY_PORT=""
nf_relay() {
	local p t=0 ports=("$grpc_port" "$rest_port")
	[ -z "$NF_RELAY_PORT" ] || return 0
	p=$(nf_port_of "$BI_SERVER")
	[ -z "$p" ] || ports+=("$p")
	command -v python3 >/dev/null 2>&1 || { echo "python3 not found" >"$nf_dir/relay.err"; return 1; }
	nf_relay_py >"$nf_dir/relay.py"
	rm -f "$nf_dir/relay.port"
	: >"$nf_dir/relay.log"
	python3 -I "$nf_dir/relay.py" "$addr" "$nf_dir/relay.log" "$nf_dir/relay.port" "${ports[@]}" \
		>/dev/null 2>"$nf_dir/relay.err" </dev/null &
	p=$!
	nf_track "$p"
	while [ ! -s "$nf_dir/relay.port" ] && [ "$t" -lt 50 ] && kill -0 "$p" 2>/dev/null; do
		sleep 0.1
		t=$((t + 1))
	done
	read -r NF_RELAY_PORT <"$nf_dir/relay.port" 2>/dev/null || NF_RELAY_PORT=""
	case $NF_RELAY_PORT in '' | *[!0-9]*) NF_RELAY_PORT="" && return 1 ;; esac
}
# nf_relay_count: the CONNECTs the relay served to --addr so far
nf_relay_count() {
	local n=0 l
	if [ -r "$nf_dir/relay.log" ]; then
		while IFS= read -r l; do
			case $l in "CONNECT "*) n=$((n + 1)) ;; esac
		done <"$nf_dir/relay.log"
	fi
	printf '%s' "$n"
}

# nf_grpc_probe <label> [cert key]: `xkmsctl key list` over gRPC with --tls-ca
# (and the client certificate, given one), judged by nf_grpc_judge. With an
# --addr other than the host the call goes through nf_relay (TLS still names
# the host); a call the relay did not carry to --addr proves nothing: FAIL
nf_grpc_probe() {
	local label=$1 out rc n0="" e=() a=(--server "grpcs://$hostu:$grpc_port" --transport grpc --tls-ca "$tls_ca")
	[ $# -lt 3 ] || a+=(--tls-cert "$2" --tls-key "$3")
	if [ "$addr" != "$host" ]; then
		if ! nf_relay; then
			bi_fail "$label: the relay to --addr $addr did not start ($(head -c 160 "$nf_dir/relay.err" 2>/dev/null)); nothing proven"
			return
		fi
		n0=$(nf_relay_count)
		e=(-u NO_PROXY -u no_proxy -u ALL_PROXY -u all_proxy -u HTTP_PROXY -u http_proxy
			"HTTPS_PROXY=http://127.0.0.1:$NF_RELAY_PORT" "https_proxy=http://127.0.0.1:$NF_RELAY_PORT")
	fi
	out=$(env "${e[@]}" timeout 20 "$BI_CTL" "${a[@]}" key list 2>&1)
	rc=$?
	if [ -n "$n0" ] && [ "$(nf_relay_count)" -le "$n0" ]; then
		bi_fail "$label: the call did not reach --addr $addr through the relay (xkmsctl exit $rc; a host name Go treats as local skips HTTPS_PROXY); nothing proven: ${out:0:160}"
		return
	fi
	nf_grpc_judge "$label" "$rc" "$out"
}

# nf_actl <xkmsctl args...>: bi_ctl for the authenticated calls of the flood
# phase, made against the endpoint the rest of the run probes. When --server
# is a URL whose host is --addr, it is bi_ctl itself. Otherwise (--addr is
# another address, or no --server URL names the endpoint and xkmsctl would
# call its own default) a host xkmsctl goes through nf_relay, which connects
# to --addr whatever name xkmsctl keeps for TLS; a call the relay did not
# carry proves nothing and fails, whatever xkmsctl answered. board-ctl.sh
# runs xkmsctl on the board, where nothing routes the call to --addr: it fails
# too. The reason comes first, so bi_check's FAIL line shows it.
nf_actl() {
	local n0 rc out
	case $BI_SERVER in
	https://* | http://* | grpc://* | grpcs://* | quic://*)
		if [ "$addr" = "$host" ]; then
			bi_ctl "$@"
			return
		fi
		;;
	esac
	if nf_ctl_is_board; then
		echo "board-ctl.sh runs xkmsctl on the board, so the call cannot be made against --addr $addr (give a --server URL whose host is that address, or a host xkmsctl); nothing proven"
		return 1
	fi
	if ! nf_relay; then
		echo "the relay to --addr $addr did not start ($(head -c 160 "$nf_dir/relay.err" 2>/dev/null)); nothing proven"
		return 1
	fi
	n0=$(nf_relay_count)
	out=$(
		unset NO_PROXY no_proxy ALL_PROXY all_proxy HTTP_PROXY http_proxy
		export HTTPS_PROXY="http://127.0.0.1:$NF_RELAY_PORT" https_proxy="http://127.0.0.1:$NF_RELAY_PORT"
		bi_ctl "$@" 2>&1
	)
	rc=$?
	if [ "$(nf_relay_count)" -le "$n0" ]; then
		echo "the call did not reach --addr $addr through the relay (xkmsctl exit $rc: an xkmsctl that ignores HTTPS_PROXY, a host name Go treats as local, or no connection to --addr); nothing proven: ${out:0:160}"
		return 1
	fi
	printf '%s\n' "$out"
	return "$rc"
}

phase_grpc() {
	if nf_ctl_is_board; then
		echo "SKIP grpc-unauth: needs a host xkmsctl"
		nf_skipped+="${nf_skipped:+,}grpc-unauth"
		return
	fi
	nf_grpc_probe "grpc key list (CA only, no certificate)"
	if nf_throwaway; then
		nf_grpc_probe "grpc key list (throwaway-CA certificate)" "$nf_dir/throwaway-client.crt" "$nf_dir/throwaway-client.key"
	else
		bi_fail "grpc: openssl could not make the throwaway certificate"
	fi
}

# --- d. flood ------------------------------------------------------------------

nf_flood_py() {
	cat <<'EOF'
import os, re, resource, socket, ssl, sys, time
host, addr, ca, path, marker = sys.argv[1:6]
secs, conns = float(sys.argv[6]), int(sys.argv[7])
ports = [int(p) for p in sys.argv[8:]]
done = marker + ".done"
try:
    soft, hard = resource.getrlimit(resource.RLIMIT_NOFILE)
    want = conns * len(ports) + 64
    if hard != resource.RLIM_INFINITY:
        want = min(want, hard)
    if soft != resource.RLIM_INFINITY and soft < want:
        resource.setrlimit(resource.RLIMIT_NOFILE, (want, hard))
except (ValueError, OSError):
    pass
# connection setup has its own budget; the measured interval starts after it
t0 = time.monotonic()
setup_end = t0 + max(secs, 5.0)
held, open_failed = [], 0
opened, failed = {p: 0 for p in ports}, {p: 0 for p in ports}
for port in ports:
    for _ in range(conns):
        if time.monotonic() >= setup_end:
            break
        try:
            s = socket.create_connection((addr, port), timeout=2)
            s.sendall(b"\x16\x03\x01")  # the start of a TLS record, never finished
            held.append((port, s))
            opened[port] += 1
        except OSError:
            open_failed += 1
            failed[port] += 1
ctx = ssl.create_default_context(cafile=ca)
req = ("GET %s HTTP/1.1\r\nHost: %s\r\nConnection: close\r\n\r\n" % (path, host)).encode()
start = time.monotonic()
setup = start - t0
deadline = start + secs
# past the deadline the connections stay held and the loop goes on until the
# shell's during-flood probes are done (it creates <marker>.done), bounded
cap = deadline + secs + 60
with open(marker, "w") as m:
    m.write("%d\n" % len(held))
# the same rule as nf_judge: refused only on 401/403 or the server's alert
# about the client certificate; a 2xx is a success; anything else (another
# status, a reset, EOF or a timeout before a full status line) is inconclusive
REFUSAL_ALERTS = ("CERTIFICATE_REQUIRED", "BAD_CERTIFICATE", "UNKNOWN_CA",
                  "CERTIFICATE_UNKNOWN", "ACCESS_DENIED")
STATUS = re.compile(rb"HTTP/1\.[01] ([0-9]{3})[ \r]")


def status_line(t):
    # up to CRLF, at most 4 KiB and 5 s; None when there is no full line
    buf, end = b"", time.monotonic() + 5
    while b"\r\n" not in buf and len(buf) < 4096 and time.monotonic() < end:
        chunk = t.recv(4096 - len(buf))
        if not chunk:
            break
        buf += chunk
    return buf.split(b"\r\n", 1)[0] if b"\r\n" in buf else None


def one_request():
    try:
        with socket.create_connection((addr, ports[0]), timeout=2) as raw:
            with ctx.wrap_socket(raw, server_hostname=host) as t:
                t.sendall(req)
                line = status_line(t)
    except ssl.SSLError as e:
        r = e.reason or ""
        return "refused" if "ALERT" in r and any(a in r for a in REFUSAL_ALERTS) else "inconclusive"
    except OSError:
        return "inconclusive"
    m = STATUS.match((line or b"") + b"\r")
    if not m:
        return "inconclusive"
    code = m.group(1)
    if code[:1] == b"2":
        return "unauth_ok"
    return "refused" if code in (b"401", b"403") else "inconclusive"


counts = {"refused": 0, "inconclusive": 0, "unauth_ok": 0}
loops = 0
probed = False
while True:
    now = time.monotonic()
    probed = os.path.exists(done)
    if now >= cap or (now >= deadline and probed):
        break
    loops += 1
    counts[one_request()] += 1
    time.sleep(0.005)
refused, inconclusive, unauth_ok = counts["refused"], counts["inconclusive"], counts["unauth_ok"]
flood = time.monotonic() - start


def alive(s):
    # still open and the server silent: a peek that would block. EOF, a
    # reset, or any byte from the server (it answered or ended the unfinished
    # handshake) means the server let go of the connection
    try:
        s.setblocking(False)
        s.recv(1, socket.MSG_PEEK)
    except BlockingIOError:
        return True
    except OSError:
        return False
    return False


# checked after the shell's during-flood probes are done (<marker>.done) and
# the interval is over: a connection closed by then was not held through the
# probes (a closed connection never reopens)
live = {p: 0 for p in ports}
for port, s in held:
    if alive(s):
        live[port] += 1
for _, s in held:
    s.close()


def per_port(d):
    return ",".join("%d:%d" % (p, d[p]) for p in ports)


print("held=%d open_failed=%d opened=%s failed=%s live=%s setup=%.1fs flood=%.1fs loops=%d refused=%d inconclusive=%d probed=%d unauth_ok=%d"
      % (len(held), open_failed, per_port(opened), per_port(failed), per_port(live), setup, flood, loops, refused,
         inconclusive, int(probed), unauth_ok))
EOF
}

# nf_fds <pid>: xkmsd's open descriptors, or nothing
nf_fds() {
	local n
	n=$(bi_board "d=$(printf %q "$BI_ROOT")/proc/$1/fd; [ -d \"\$d\" ] && ls \"\$d\" | wc -l" 2>/dev/null) || return 1
	n=${n//[[:space:]]/}
	case $n in '' | *[!0-9]*) return 1 ;; esac
	printf '%s' "$n"
}
nf_state() { bi_board "systemctl show -p ActiveState --value $BI_UNIT" 2>/dev/null; }

# nf_unauth_probe <label>: unauthenticated REST calls on auth routes, judged
# like the REST phase (nf_judge): only a 401/403 or the server's
# client-certificate alert is a refusal; a 2xx FAILs, anything else (another
# status, a reset, a timeout, a TLS problem on this side) is inconclusive: FAIL.
# The key API's GET /api/v1/keys is probed on every run, whatever route the
# REST phase picked for NF_PROBE_PATH (the first auth GET route, by default
# /v1/barrier/status); that route is probed as well when it is another one
nf_unauth_probe() {
	local res pth paths=(/api/v1/keys)
	[ -z "$NF_PROBE_PATH" ] || [ "$NF_PROBE_PATH" = /api/v1/keys ] || paths+=("$NF_PROBE_PATH")
	for pth in "${paths[@]}"; do
		res=$(nf_probe https "$rest_port" GET "$pth")
		nf_judge "$1: unauthenticated GET $pth" auth "${res% *}" "${res#* }"
	done
}

# nf_port_count <client line> <key> <port>: n from the client's "key=port:n,..."
nf_port_count() {
	local v
	[[ $1 =~ (^|\ )$2=([0-9:,]*) ]] || return 0
	v=",${BASH_REMATCH[2]},"
	[[ $v =~ ,$3:([0-9]+), ]] && printf '%s' "${BASH_REMATCH[1]}"
	return 0
}

# nf_flood_ports <client line> <port...>: every requested port must have had
# all --flood-conns connections opened and still open when the during-flood
# probes were done (the client checks after flood.held.done). A port below
# that is not shown flooded: FAIL, inconclusive, with the shortfall named.
nf_flood_ports() {
	local line=$1 p live opened failed
	shift
	for p in "$@"; do
		live=$(nf_port_count "$line" live "$p")
		opened=$(nf_port_count "$line" opened "$p")
		failed=$(nf_port_count "$line" failed "$p")
		if [ -z "$live" ]; then
			bi_fail "flood: port $p: the flood client reported no count of connections still open; nothing proven"
		elif [ "$live" -ge "$flood_conns" ]; then
			nf_pass "flood: port $p: all $flood_conns flood connections still open after the during-flood probes"
		else
			bi_fail "flood: port $p: only $live of $flood_conns flood connections still open after the during-flood probes (opened ${opened:-?}, failed to open ${failed:-?}): inconclusive, the flood proves nothing for this port; if xkmsd ends unfinished handshakes before the flood is over, lower --flood-secs or --flood-conns"
		fi
	done
}

phase_flood() {
	local pid0 pid1 st1 fd0 fd1 fp t0 t1 t max ports=("$rest_port") out unauth held loops probed inconc
	[ "$grpc_port" = "$rest_port" ] || ports+=("$grpc_port")
	pid0=$(bi_mainpid 2>/dev/null) || pid0=""
	case $pid0 in '' | 0 | *[!0-9]*) bi_fail "flood: $BI_UNIT is not running before the flood (MainPID '$pid0')"; return ;; esac
	fd0=$(nf_fds "$pid0") || fd0=""
	nf_info "flood: before: MainPID $pid0, state $(nf_state), ${fd0:-unknown} descriptors"
	bi_check "flood: authenticated key list before the flood" nf_actl key list
	nf_flood_py >"$nf_dir/flood.py"
	rm -f "$nf_dir/flood.held" "$nf_dir/flood.held.done"
	python3 -I "$nf_dir/flood.py" "$host" "$addr" "$tls_ca" "${NF_PROBE_PATH:-/api/v1/keys}" "$nf_dir/flood.held" \
		"$flood_secs" "$flood_conns" "${ports[@]}" >"$nf_dir/flood.out" 2>"$nf_dir/flood.err" </dev/null &
	fp=$!
	nf_track "$fp"
	# wait for the held connections: the client writes flood.held once its
	# setup (its own budget, max(flood, 5 s), plus one connect timeout) is over,
	# however late a loaded host starts it. The wait ends there or when the
	# client exits, bounded by its setup budget plus 60 s; the during-flood
	# probes run only once the client has reported, never before the flood.
	t=0
	max=$((flood_secs > 5 ? flood_secs : 5))
	while [ ! -e "$nf_dir/flood.held" ] && kill -0 "$fp" 2>/dev/null && [ "$t" -lt $(((max + 63) * 10)) ]; do
		sleep 0.1
		t=$((t + 1))
	done
	if [ ! -e "$nf_dir/flood.held" ]; then
		bi_fail "flood: the flood client reported no held connections within $((max + 63))s; the during-flood probes were not run: inconclusive"
		kill -KILL "$fp" 2>/dev/null
		wait "$fp" 2>/dev/null
	else
		nf_info "flood: $(cat "$nf_dir/flood.held") connections held on port(s) ${ports[*]}"
		t0=$(date +%s%N)
		if BI_CTL_TIMEOUT=$((flood_secs + 10)) nf_actl key list >/dev/null 2>&1; then
			t1=$(date +%s%N)
			nf_info "flood: authenticated key list answered during the flood in $(((t1 - t0) / 1000000)) ms"
		else
			nf_info "flood: authenticated key list failed during the flood"
		fi
		nf_unauth_probe "flood: during the flood"
		# the gRPC port, without a client certificate, while the flood holds it
		if nf_ctl_is_board; then
			echo "SKIP flood-grpc-unauth: needs a host xkmsctl"
			nf_skipped+="${nf_skipped:+,}flood-grpc-unauth"
		else
			nf_grpc_probe "flood: during the flood: grpc key list (CA only, no certificate)"
		fi
		# the client holds its connections until these probes are done
		: >"$nf_dir/flood.held.done"
	fi
	# the flood client stops at its own deadline; kill it if it overruns
	max=$((flood_secs + 15))
	t=0
	while [[ " $(jobs -rp | tr '\n' ' ') " == *" $fp "* ]] && [ "$t" -lt "$max" ]; do
		nf_sleep 1
		t=$((t + 1))
	done
	kill -KILL "$fp" 2>/dev/null
	wait "$fp" 2>/dev/null
	out=$(tail -n 1 "$nf_dir/flood.out" 2>/dev/null)
	nf_info "flood: client ${out:-printed nothing}"
	# no held connection means no flood: nothing after it is proven
	held=""
	[[ $out =~ (^|\ )held=([0-9]+) ]] && held=${BASH_REMATCH[2]}
	if [ "${held:-0}" -ge 1 ]; then
		nf_flood_ports "$out" "${ports[@]}"
	else
		bi_fail "flood: no flood connection was established (held '${held:-none}'); the flood proves nothing"
	fi
	# the handshake loop must have made requests, and the during-flood probes
	# must have run while the connections were held; otherwise nothing is proven
	loops="" probed="" unauth="" inconc=""
	[[ $out =~ (^|\ )loops=([0-9]+) ]] && loops=${BASH_REMATCH[2]}
	[[ $out =~ (^|\ )probed=([0-9]+) ]] && probed=${BASH_REMATCH[2]}
	[[ $out =~ (^|\ )inconclusive=([0-9]+) ]] && inconc=${BASH_REMATCH[2]}
	[[ $out =~ (^|\ )unauth_ok=([0-9]+) ]] && unauth=${BASH_REMATCH[2]}
	if [ -z "$loops" ] || [ -z "$probed" ] || [ -z "$inconc" ] || [ -z "$unauth" ]; then
		bi_fail "flood: the flood client gave no result: $(head -c 200 "$nf_dir/flood.err")"
	else
		if [ "$probed" != 1 ]; then
			bi_fail "flood: the during-flood probes did not finish while the flood held its connections; they prove nothing about the flood"
		fi
		if [ "$unauth" != 0 ]; then
			bi_fail "flood: $unauth unauthenticated requests succeeded during the flood"
		elif [ "$inconc" != 0 ]; then
			bi_fail "flood: $inconc of $loops handshake loop requests got neither a refusal (401/403 or a client-certificate alert) nor a 2xx: inconclusive"
		elif [ "$loops" -lt 1 ]; then
			bi_fail "flood: the handshake loop made no request; the flood proves nothing"
		else
			nf_pass "flood: no unauthenticated handshake loop request succeeded ($loops requests, every one refused)"
		fi
	fi
	[ "$settle_secs" -eq 0 ] || nf_sleep "$settle_secs"

	pid1=$(bi_mainpid 2>/dev/null) || pid1=""
	if [ "$pid1" = "$pid0" ]; then
		nf_pass "flood: MainPID unchanged ($pid0)"
	else
		bi_fail "flood: MainPID changed $pid0 -> ${pid1:-none}"
		bi_crit "$BI_UNIT restarted or crashed under the flood (MainPID $pid0 -> ${pid1:-none})"
	fi
	st1=$(nf_state) || st1=""
	if [ "$st1" = active ]; then nf_pass "flood: $BI_UNIT active after settle"; else bi_fail "flood: $BI_UNIT is '${st1:-unknown}' after settle"; fi
	bi_check "flood: authenticated key list after ${settle_secs}s settle" nf_actl key list
	if [ "$pid1" != "$pid0" ]; then
		nf_info "flood: descriptor growth not compared (another process)"
	elif ! fd1=$(nf_fds "$pid1") || [ -z "$fd0" ]; then
		bi_fail "flood: xkmsd's descriptors could not be counted (before '${fd0}', after '${fd1:-}')"
	elif [ $((fd1 - fd0)) -le "$max_fd_growth" ]; then
		nf_pass "flood: descriptors $fd0 -> $fd1 (growth at most $max_fd_growth)"
	else
		bi_fail "flood: descriptors $fd0 -> $fd1, growth $((fd1 - fd0)) over $max_fd_growth"
	fi
	nf_unauth_probe "flood: after settle"
}

nf_info "netface: $host (connect to $addr), REST $rest_port, gRPC $grpc_port, routes from the $nf_routes_from"
nf_on inventory && phase_inventory
nf_on rest && phase_rest
nf_on grpc && phase_grpc
nf_on flood && phase_flood
[ "$BI_CHECKS" -gt 0 ] || bi_fail "netface: no check ran (every selected phase was skipped)"
nf_cleanup # the EXIT trap runs it again on any other way out
echo "work dir (no key material is kept): $BI_WORK"
summary=$(bi_summary netface)
rc=$?
echo "$summary${nf_skipped:+ skipped=$nf_skipped}"
exit "$rc"

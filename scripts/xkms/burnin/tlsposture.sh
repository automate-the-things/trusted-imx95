#!/usr/bin/env bash
# (k) TLS posture of xkmsd's network face: protocol floor, cipher suites,
# server certificate, ALPN on gRPC and the UI's security headers on REST.
# Host side only (openssl s_client, curl); nothing is written on the board.
# shellcheck disable=SC1091,SC2034
set -uo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
. "$here/lib.sh"

usage() {
	cat <<'EOF'
usage: tlsposture.sh [options] [<board ssh target, unused>]

Measures how xkmsd's REST and gRPC ports set up TLS, from this host over the
network only (openssl s_client and curl; no ssh, nothing written anywhere).
For each port:
  1. protocol floor: a handshake forced to TLS 1.0 and to TLS 1.1 must be
     refused (FAIL if accepted); TLS 1.2 and 1.3 are INFO. A version this
     host's openssl cannot offer is a SKIP, never a PASS
  2. TLS 1.2 cipher suites from a fixed list: an accepted forbidden suite
     (CBC, RSA key exchange, 3DES, RC4, NULL, EXPORT, anonymous) is FAIL;
     the accepted allowed ones (ECDHE with AES-GCM or ChaCha20-Poly1305) are INFO
  3. server certificate: chains to --tls-ca alone (this host's default CA
     certificates are not trusted), EC >= 256 bits on P-256/P-384/P-521 or
     RSA >= 2048 bits, signed with a known strong algorithm (RSA-PSS judged by
     its hash and MGF1 hash; SHA-1, MD5 or an unreadable algorithm FAILs; so
     does any intermediate the server sends), valid for more than --min-days, a SAN
     covering --addr (no CN fallback); TLS compression off; a client-initiated
     TLS 1.2 renegotiation that succeeds is FAIL, and so is one the server
     does not refuse with an alert (a timeout, reset or EOF is inconclusive;
     the secure-renegotiation flag is INFO)
  4. gRPC port: ALPN h2 negotiated (INFO)
  5. REST port: GET /ui/ with the client certificate, trusting --tls-ca alone
     (a certificate that does not verify against it FAILs; a curl that cannot
     be confined to it is inconclusive); Strict-Transport-Security,
     X-Content-Type-Options: nosniff, a frame restriction and a versioned
     Server header are INFO only
Client-certificate and unauthenticated-route checks are netface.sh's.
The SUMMARY line names every SKIP.

  --addr <host>       address to probe (default: the host of --server)
  --rest-port <n>     REST port (default 8443)
  --grpc-port <n>     gRPC port (default 9443)
  --min-days <n>      a server certificate expiring sooner is FAIL (default 30)
  --tls-ca <file>     the board CA bundle (required; default: --tls-ca in --ctl-args)
  --tls-cert <file>   client certificate (default: --tls-cert in --ctl-args)
  --tls-key <file>    client key (default: --tls-key in --ctl-args)
  --openssl <path>    the openssl binary (or XKMS_TLS_OPENSSL; default openssl)
EOF
	bi_common_usage
}

rest_port=8443
grpc_port=9443
addr=""
min_days=30
tls_ca=""
tls_cert=""
tls_key=""
ossl=${XKMS_TLS_OPENSSL:-openssl}
hs_timeout=${XKMS_TLS_TIMEOUT:-15}
while [ $# -gt 0 ]; do
	case $1 in
	-h | --help) usage; exit 0 ;;
	--rest-port | --grpc-port | --addr | --min-days | --tls-ca | --tls-cert | --tls-key | --openssl)
		[ $# -ge 2 ] || bi_die "$1 needs a value"
		case $1 in
		--rest-port) rest_port=$2 ;;
		--grpc-port) grpc_port=$2 ;;
		--addr) addr=$2 ;;
		--min-days) min_days=$2 ;;
		--tls-ca) tls_ca=$2 ;;
		--tls-cert) tls_cert=$2 ;;
		--tls-key) tls_key=$2 ;;
		--openssl) ossl=$2 ;;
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
for v in "$rest_port" "$grpc_port" "$min_days"; do
	case $v in '' | *[!0-9]*) bi_die "numeric option expected, got '$v'" ;; esac
done

# The TLS files the other burn-in scripts hand xkmsctl, when not given here.
prev=""
for a in "${BI_CTL_ARGS[@]}"; do
	case $prev in
	--tls-ca) [ -n "$tls_ca" ] || tls_ca=$a ;;
	--tls-cert) [ -n "$tls_cert" ] || tls_cert=$a ;;
	--tls-key) [ -n "$tls_key" ] || tls_key=$a ;;
	esac
	prev=$a
done

# tp_server_host <url>: the host part of a URL (brackets of an IPv6 literal removed).
tp_server_host() {
	local h=${1#*://}
	h=${h%%/*}
	h=${h##*@}
	case $h in
	\[*\]*) h=${h#\[}; h=${h%%\]*} ;;
	*:*:*) ;;
	*:*) h=${h%:*} ;;
	esac
	printf '%s' "$h"
}
[ -n "$addr" ] || [ -z "$BI_SERVER" ] || addr=$(tp_server_host "$BI_SERVER")

if [ "$BI_DRY" = 1 ]; then
	bi_plan "probe ${addr:-<host of --server>} on REST port $rest_port and gRPC port $grpc_port from this host with $ossl s_client and curl; no ssh, nothing written"
	bi_plan "each port: TLS 1.0 and 1.1 must be refused (SKIP where this host cannot offer them), TLS 1.2/1.3 INFO"
	bi_plan "each port: TLS 1.2 suites tried one by one; an accepted CBC, RSA-kx, 3DES, RC4, NULL, EXPORT or anonymous suite is FAIL"
	bi_plan "each port: the server certificate chains to ${tls_ca:-<--tls-ca>}, EC>=256 (P-256/384/521)/RSA>=2048, signed (leaf and intermediates; RSA-PSS by its hash and MGF1 hash) with no SHA-1/MD5 or unknown algorithm, more than $min_days days left, SAN covers the address; compression off; client renegotiation refused"
	bi_plan "gRPC port: ALPN h2 (INFO); REST port: GET /ui/ security headers (INFO)"
	exit 0
fi

[ -n "$addr" ] || bi_die "no address: give --addr or --server"
[ -n "$tls_ca" ] || bi_die "--tls-ca is required: the board CA bundle the server certificate must chain to"
[ -r "$tls_ca" ] || bi_die "cannot read the CA bundle $tls_ca"
if [ -n "$tls_cert" ] || [ -n "$tls_key" ]; then
	[ -r "$tls_cert" ] && [ -r "$tls_key" ] || bi_die "--tls-cert and --tls-key go together and must be readable"
fi
command -v "$ossl" >/dev/null 2>&1 || bi_die "openssl not found ($ossl)"
command -v curl >/dev/null 2>&1 || bi_die "curl not found"
bi_need work

# Trust --tls-ca alone. OpenSSL 1.0.x s_client loads this host's default CA
# file and directory even with -CAfile, so a server certificate from any CA
# there would verify as chaining to --tls-ca; -no-CAfile, -no-CApath (1.1.0)
# and -no-CAstore (3.0) rule that out, and they spare each probe without
# -CAfile the load of the system bundle. noca_off names the exclusions this
# host's openssl lacks: then no certificate is shown to chain to --tls-ca alone.
noca=() noca_off=()
h=$("$ossl" s_client -help 2>&1) || true
for f in -no-CAfile -no-CApath -no-CAstore; do
	# an openssl with no CA store at all (1.1.1) has none to exclude
	case $h in *" $f "*) noca+=("$f") ;; *) [ "$f" = -no-CAstore ] && [[ $h != *" -CAstore "* ]] || noca_off+=("$f") ;; esac
done

# Suites tried under TLS 1.2 (OpenSSL names). Allowed: ECDHE with an AEAD.
TP_ALLOWED="ECDHE-ECDSA-AES128-GCM-SHA256 ECDHE-ECDSA-AES256-GCM-SHA384 ECDHE-ECDSA-CHACHA20-POLY1305
ECDHE-RSA-AES128-GCM-SHA256 ECDHE-RSA-AES256-GCM-SHA384 ECDHE-RSA-CHACHA20-POLY1305"
# Forbidden: CBC, RSA key exchange, 3DES, RC4, NULL, EXPORT, anonymous.
TP_FORBIDDEN="ECDHE-ECDSA-AES128-SHA ECDHE-ECDSA-AES256-SHA ECDHE-ECDSA-AES128-SHA256 ECDHE-ECDSA-AES256-SHA384
ECDHE-RSA-AES128-SHA ECDHE-RSA-AES256-SHA ECDHE-RSA-AES128-SHA256 ECDHE-RSA-AES256-SHA384
DHE-RSA-AES128-SHA DHE-RSA-AES256-SHA256
AES128-GCM-SHA256 AES256-GCM-SHA384 AES128-SHA AES256-SHA AES128-SHA256 AES256-SHA256
DES-CBC3-SHA ECDHE-RSA-DES-CBC3-SHA ECDHE-ECDSA-DES-CBC3-SHA
RC4-SHA RC4-MD5 ECDHE-RSA-RC4-SHA ECDHE-ECDSA-RC4-SHA
NULL-SHA NULL-SHA256 ECDHE-RSA-NULL-SHA ECDHE-ECDSA-NULL-SHA
EXP-RC4-MD5 EXP-DES-CBC-SHA EXP-EDH-RSA-DES-CBC-SHA
ADH-AES128-GCM-SHA256 ADH-AES256-GCM-SHA384 AECDH-AES128-SHA AECDH-AES256-SHA"
# In neither list (finite-field DHE with an AEAD): INFO when accepted.
TP_OTHER="DHE-RSA-AES128-GCM-SHA256 DHE-RSA-AES256-GCM-SHA384 DHE-RSA-CHACHA20-POLY1305"

TP_SKIPS=()
tp_skip() { # tp_skip <name> <why>: never a PASS; the SUMMARY names it
	TP_SKIPS+=("$1")
	echo "SKIP $1: $2"
}
tp_info() { echo "INFO $*"; }
tp_pass() {
	BI_CHECKS=$((BI_CHECKS + 1))
	echo "PASS $*"
}

# tp_match <file> <ERE with one group>: print the group of the first matching line.
tp_match() {
	local line re=$2
	while IFS= read -r line || [ -n "$line" ]; do
		line=${line%$'\r'}
		if [[ $line =~ $re ]]; then
			printf '%s\n' "${BASH_REMATCH[1]}"
			return 0
		fi
	done <"$1"
	return 1
}
tp_has() { tp_match "$1" "($2)" >/dev/null; }

tp_hostport() { # tp_hostport <port>
	case $addr in *:*) printf '[%s]:%s' "$addr" "$1" ;; *) printf '%s:%s' "$addr" "$1" ;; esac
}

# tp_hs <out> <port> <s_client args...>: one handshake, the transcript in <out>.
# Sends nothing after the handshake. The client certificate goes with every
# handshake so a server that requires one still answers.
tp_hs() {
	local out=$1 port=$2
	shift 2
	local cc=()
	[ -z "$tls_cert" ] || cc=(-cert "$tls_cert" -key "$tls_key")
	# no command substitution: this runs for every probe
	local hp=$addr:$port
	case $addr in *:*) hp="[$addr]:$port" ;; esac
	timeout "$hs_timeout" "$ossl" s_client -connect "$hp" "${noca[@]}" "${cc[@]}" "$@" </dev/null >"$out" 2>&1
}
# tp_cipher <out>: the suite the server chose, empty when there was none.
tp_cipher() {
	local c
	c=$(tp_match "$1" '^New, [^,]+, Cipher is ([^ ]+)') || return 0
	[ "$c" = "(NONE)" ] || printf '%s' "$c"
}
tp_proto() { tp_match "$1" '^New, ([^,]+), Cipher is' || true; }

# What this host's openssl can offer at all.
legacy_off=()
for v in 1.0 1.1; do
	f=tls1
	[ "$v" = 1.0 ] || f=tls1_1
	o=$("$ossl" ciphers -s "-$f" 'ALL:@SECLEVEL=0' 2>/dev/null) || o=""
	[ -n "$o" ] || legacy_off+=("TLS $v")
done
[ "${#legacy_off[@]}" -eq 0 ] || tp_skip proto-legacy "host openssl cannot offer it (${legacy_off[*]})"
cipher_off=()
tp_offerable() {
	local o
	o=$("$ossl" ciphers -s -tls1_2 "$1:@SECLEVEL=0" 2>/dev/null) || return 1
	[ "$o" = "$1" ]
}
allowed=() forbidden=() other=()
for s in $TP_ALLOWED; do if tp_offerable "$s"; then allowed+=("$s"); else cipher_off+=("$s"); fi; done
for s in $TP_FORBIDDEN; do if tp_offerable "$s"; then forbidden+=("$s"); else cipher_off+=("$s"); fi; done
for s in $TP_OTHER; do if tp_offerable "$s"; then other+=("$s"); else cipher_off+=("$s"); fi; done
[ "${#cipher_off[@]}" -eq 0 ] || tp_skip cipher-unofferable "host openssl cannot offer it (${cipher_off[*]})"

W=$BI_WORK
# tp_cc13 results are cached for this run only: a result from an earlier run
# with the same --work may be from another server or certificate
rm -f "$W"/cc13.*
# tp_cc13 <port>: "ok" when the server is shown to accept this tool's client
# certificate on the highest protocol it offers (a session ticket, or a 2xx
# HTTP answer, after the handshake, and no fatal alert); otherwise the reason
# it is not. TLS 1.3 is asked first; only a server that answers it with its
# protocol_version alert (TLS 1.2 only) is asked on TLS 1.2. A 401 or 403 may
# be the server refusing that certificate, so it is no proof. Cached per port
# for this run. A TLS 1.3 server sends its verdict on the client certificate
# only after the client's Finished, so the probe keeps the session open a
# moment.
tp_cc13() {
	local f=$W/cc13.$1 out rc a v
	if [ ! -e "$f" ]; then
		if [ -z "$tls_cert" ]; then
			echo "no client certificate was given (--tls-cert/--tls-key)" >"$f"
		else
			# the highest protocol the server offers: TLS 1.3, or TLS 1.2 when
			# the server answers a TLS 1.3-only hello with its protocol_version
			# alert (a TLS 1.2-only server). Any other answer is judged at TLS 1.3.
			for v in 1.3 1.2; do
				out=$W/cc13.$1.$v.out
				# -ign_eof: the end of the request on stdin does not end the
				# session; s_client reads the answer until the server closes the
				# connection (an HTTP/1.0 HEAD), bounded by the probe timeout,
				# so a slow answer is judged like a quick one and no answer is
				# "no answer within" (inconclusive)
				printf 'HEAD / HTTP/1.0\r\n\r\n' |
					timeout "$hs_timeout" "$ossl" s_client -connect "$(tp_hostport "$1")" "-tls${v/./_}" -msg -ign_eof \
						"${noca[@]}" -CAfile "$tls_ca" -cert "$tls_cert" -key "$tls_key" >"$out" 2>&1
				rc=${PIPESTATUS[1]}
				if [ "$v" = 1.3 ] && [ "$rc" != 124 ] && tp_has "$out" '^<<< .*Alert \[[^]]*\], fatal protocol_version$'; then
					continue
				fi
				break
			done
			# TLS 1.3 and 1.2 alike: a session ticket or a 2xx comes only after
			# the server has taken the client certificate
			if a=$(tp_match "$out" '^<<< .*Alert \[[^]]*\], (fatal .*)$'); then
				echo "the client certificate is refused at TLS $v (the server's alert: $a)" >"$f"
			elif tp_has "$out" '^<<< .*NewSessionTicket|^HTTP/[0-9.]+ 2[0-9]{2}([^0-9]|$)'; then
				echo ok >"$f"
			elif a=$(tp_match "$out" '^(HTTP/[0-9.]+ [0-9]{3})'); then
				echo "the client certificate is not shown accepted at TLS $v (no session ticket, and the HTTP answer $a is not a 2xx)" >"$f"
			else
				echo "the client certificate is not shown accepted at TLS $v (no session ticket or 2xx HTTP answer: $(tp_why "$out" "$rc"))" >"$f"
			fi
		fi
	fi
	local r
	# the cached reason is one line (an echo); a fork-free cat
	IFS= read -r r <"$f" || true
	printf '%s\n' "$r"
}

# tp_outcome <out> <rc> [<port>]: what one probe handshake (tp_hs, exit
# status rc) shows. accepted: a cipher was agreed. local: this host's openssl
# could not offer what was asked (a SKIP). refused: the server answered with
# a TLS alert refusing the version or suite. protocol version and
# insufficient security name the version or suite. A handshake failure
# counts only when the server is shown to accept the client certificate the
# probe presented (tp_cc13 on <port>), because a server that needs a client
# certificate answers a probe without an accepted one the same way.
# inconclusive: anything else (a timeout, a reset, an EOF, a local error, an
# unexplained handshake failure): it proves nothing about the server.
tp_outcome() {
	if [ -n "$(tp_cipher "$1")" ]; then
		echo accepted
	elif tp_has "$1" 'no protocols available|no ciphers available|no cipher match'; then
		echo local
	elif [ "$2" != 124 ] && tp_has "$1" 'alert protocol version|alert insufficient security'; then
		echo refused
	elif [ "$2" != 124 ] && tp_has "$1" 'alert handshake failure' && [ -n "${3:-}" ] && [ "$(tp_cc13 "$3")" = ok ]; then
		echo refused
	else
		echo inconclusive
	fi
}

# tp_why <out> <rc> [<port>]: a short reason for an inconclusive probe
tp_why() {
	if [ "$2" = 124 ]; then
		printf 'no answer within %ss' "$hs_timeout"
	elif tp_has "$1" 'alert handshake failure'; then
		printf "the server's handshake failure alert may only mean the client certificate was missing or refused: %s; pass --tls-cert/--tls-key with a client certificate the server accepts" \
			"$(if [ -n "${3:-}" ]; then tp_cc13 "$3"; elif [ -z "$tls_cert" ]; then echo 'no client certificate was given'; else echo 'the client certificate was not checked'; fi)"
	else
		printf 'exit %s, no refusal alert: %s' "$2" "$(tp_match "$1" '([^:]*errno=[0-9]+|[A-Za-z ]*(reset|eof|EOF|refused)[A-Za-z ]*)' || echo 'see the probe output')"
	fi
}

tp_protocols() { # tp_protocols <label> <port>
	local l=$1 p=$2 v f c out rc res
	rm -f "$W/$l.proto-1.2.rc" "$W/$l.tls12-alt.out" "$W/$l.tls12-alt.cipher"
	for v in 1.0 1.1 1.2 1.3; do
		case $v in 1.0) f=tls1 ;; 1.1) f=tls1_1 ;; 1.2) f=tls1_2 ;; 1.3) f=tls1_3 ;; esac
		case " ${legacy_off[*]-} " in *" $v "*) continue ;; esac
		out=$W/$l.proto-$v.out
		if [ "$v" = 1.0 ] || [ "$v" = 1.1 ]; then
			tp_hs "$out" "$p" "-$f" -cipher 'ALL:@SECLEVEL=0'
		else
			tp_hs "$out" "$p" "-$f"
		fi
		rc=$?
		# tp_tls12_extras judges compression and renegotiation on this outcome
		[ "$v" != 1.2 ] || printf '%s\n' "$rc" >"$W/$l.proto-1.2.rc"
		c=$(tp_cipher "$out")
		res=$(tp_outcome "$out" "$rc" "$p")
		if [ "$res" = local ]; then
			tp_skip "$l:proto-tls$v" "host openssl cannot offer it"
			continue
		fi
		case $v:$res in
		1.0:accepted | 1.1:accepted) bi_fail "$l proto-tls$v: the server accepted TLS $v ($c)" ;;
		1.0:refused | 1.1:refused) tp_pass "$l proto-tls$v: refused (the server's alert)" ;;
		1.0:* | 1.1:*) bi_fail "$l proto-tls$v: not shown refused ($(tp_why "$out" "$rc" "$p")): inconclusive" ;;
		*:accepted) tp_info "$l proto-tls$v: accepted ($c)" ;;
		*:refused) tp_info "$l proto-tls$v: refused" ;;
		*) tp_info "$l proto-tls$v: inconclusive ($(tp_why "$out" "$rc" "$p"))" ;;
		esac
	done
}

tp_keep12() { # tp_keep12 <label> <probe output> <cipher>: keep the first TLS 1.2 handshake a cipher probe negotiated
	[ -n "$3" ] && [ ! -e "$W/$1.tls12-alt.out" ] || return 0
	cp "$2" "$W/$1.tls12-alt.out"
	printf '%s\n' "$3" >"$W/$1.tls12-alt.cipher"
}

tp_ciphers() { # tp_ciphers <label> <port>
	local l=$1 p=$2 s c out rc ok=() bad=0 refused=0 unsure=() off=() oth=()
	out=$W/$l.cipher.out
	for s in "${allowed[@]}"; do
		tp_hs "$out" "$p" -tls1_2 -cipher "$s:@SECLEVEL=0"
		c=$(tp_cipher "$out")
		tp_keep12 "$l" "$out" "$c"
		[ "$c" != "$s" ] || ok+=("$s")
	done
	# each forbidden suite is a PASS only on the server's refusal alert; a
	# timeout, reset or EOF proves nothing, and a suite this host's openssl
	# would not offer is a SKIP
	for s in "${forbidden[@]}"; do
		tp_hs "$out" "$p" -tls1_2 -cipher "$s:@SECLEVEL=0"
		rc=$?
		c=$(tp_cipher "$out")
		tp_keep12 "$l" "$out" "$c"
		case $(tp_outcome "$out" "$rc" "$p") in
		accepted)
			if [ "$c" = "$s" ]; then
				bi_fail "$l cipher-forbidden: the server accepted $s under TLS 1.2"
				bad=$((bad + 1))
			else
				unsure+=("$s (agreed $c)")
			fi
			;;
		refused) refused=$((refused + 1)) ;;
		local) off+=("$s") ;;
		*) unsure+=("$s ($(tp_why "$out" "$rc" "$p"))") ;;
		esac
	done
	for s in "${other[@]}"; do
		tp_hs "$out" "$p" -tls1_2 -cipher "$s:@SECLEVEL=0"
		c=$(tp_cipher "$out")
		tp_keep12 "$l" "$out" "$c"
		[ "$c" != "$s" ] || oth+=("$s")
	done
	[ "${#off[@]}" -eq 0 ] || tp_skip "$l:cipher-forbidden-local" "host openssl refused to offer ${off[*]}"
	if [ "${#unsure[@]}" -gt 0 ]; then
		bi_fail "$l cipher-forbidden: ${#unsure[@]} suite(s) not shown refused, inconclusive: ${unsure[*]:0:3}"
	elif [ "$bad" -eq 0 ] && [ "$refused" -gt 0 ]; then
		tp_pass "$l cipher-forbidden: none of $refused forbidden TLS 1.2 suites accepted (each refused with the server's alert)"
	elif [ "$bad" -eq 0 ]; then
		tp_skip "$l:cipher-forbidden" "no forbidden suite could be offered"
	fi
	tp_info "$l cipher-allowed: TLS 1.2 accepts ${ok[*]:-none of the allowed suites}"
	[ "${#oth[@]}" -eq 0 ] || tp_info "$l cipher-other: TLS 1.2 also accepts ${oth[*]} (in neither list)"
}

# tp_leaf <transcript> <pem>: the first certificate in an s_client transcript.
tp_leaf() {
	local line on=0
	: >"$2"
	while IFS= read -r line || [ -n "$line" ]; do
		line=${line%$'\r'}
		[ "$line" != "-----BEGIN CERTIFICATE-----" ] || on=1
		[ "$on" = 0 ] || printf '%s\n' "$line" >>"$2"
		[ "$line" != "-----END CERTIFICATE-----" ] || [ "$on" = 0 ] || return 0
	done <"$1"
	[ -s "$2" ]
}

# tp_dns_match <pattern> <host>: RFC 6125 style, one left-most wildcard label.
tp_dns_match() {
	local pat=${1,,} h=${2,,}
	h=${h%.}
	[ "$pat" != "$h" ] || return 0
	case $pat in
	\*.*.*)
		local rest=${pat#\*.}
		case $h in *.*) [ "${h#*.}" = "$rest" ] && [ -n "${h%%.*}" ] ;; *) return 1 ;; esac
		;;
	*) return 1 ;;
	esac
}

# tp_md_class <digest name>: ok for SHA-2 (224 bits up) and SHA-3, weak for
# SHA-1, MD2/4/5, MDC-2 and RIPEMD, bad for any other name (a numeric OID, an
# unknown or undecodable digest), so only a known strong digest is "ok".
tp_md_class() {
	case ${1,,} in
	sha224 | sha256 | sha384 | sha512 | sha512-224 | sha512-256 | sha3-224 | sha3-256 | sha3-384 | sha3-512) echo ok ;;
	sha1 | sha-1 | sha | md2 | md4 | md5 | mdc2 | ripemd* | rmd160) echo weak ;;
	*) echo bad ;;
	esac
}

# tp_sig_class <signature algorithm name> (not rsassaPss): the same classes,
# from an allowlist of RSA PKCS#1 v1.5, ECDSA and EdDSA names; a DSA, GOST,
# numeric-OID or otherwise unknown name is "bad", never "ok".
tp_sig_class() {
	local n=${1,,}
	case $n in
	*md2* | *md4* | *md5* | *mdc2* | *ripemd* | *sha1* | sha-1* | shawithrsaencryption | dsawithsha | dsa-sha) echo weak ;;
	sha224withrsaencryption | sha256withrsaencryption | sha384withrsaencryption | sha512withrsaencryption | \
		sha512-224withrsaencryption | sha512-256withrsaencryption | \
		ecdsa-with-sha224 | ecdsa-with-sha256 | ecdsa-with-sha384 | ecdsa-with-sha512 | \
		rsa-sha3-224 | rsa-sha3-256 | rsa-sha3-384 | rsa-sha3-512 | \
		ecdsa_with_sha3-224 | ecdsa_with_sha3-256 | ecdsa_with_sha3-384 | ecdsa_with_sha3-512 | \
		id-ecdsa-with-sha3-224 | id-ecdsa-with-sha3-256 | id-ecdsa-with-sha3-384 | id-ecdsa-with-sha3-512 | \
		id-rsassa-pkcs1-v1_5-with-sha3-224 | id-rsassa-pkcs1-v1_5-with-sha3-256 | \
		id-rsassa-pkcs1-v1_5-with-sha3-384 | id-rsassa-pkcs1-v1_5-with-sha3-512 | \
		ed25519 | ed448) echo ok ;;
	*) echo bad ;;
	esac
}

# tp_sigalg <pem>: the verdict on how the certificate is signed, one line:
# "ok <algorithm>", "weak <algorithm>" or "bad <why>". Both copies of the
# algorithm (the signed one in the TBS and the outer one) are read, and they
# must agree. An RSA-PSS signature is judged by its parameters, not its name:
# the Hash Algorithm and the MGF1 hash must both be known strong digests;
# absent parameters mean SHA-1 (RFC 4055), and parameters openssl cannot
# decode, or a block without a hash or mask line, are "bad" (inconclusive).
# Only the signature fields are printed (-certopt), so no subject, issuer or
# extension text can pose as a "Signature Algorithm:" line.
tp_sigalg() {
	local -a L
	local i j line name rest hash mgf mh trail key val c d v=ok vd="" first="" n=0
	"$ossl" x509 -in "$1" -noout -text \
		-certopt no_header,no_version,no_serial,no_validity,no_subject,no_issuer,no_pubkey,no_extensions,no_aux \
		>"$1.sig.txt" 2>&1 || : >"$1.sig.txt"
	mapfile -t L <"$1.sig.txt"
	for ((i = 0; i < ${#L[@]}; i++)); do
		line=${L[i]%$'\r'}
		[[ $line =~ ^\ *Signature\ Algorithm:\ *([^ ]*)\ *(.*)$ ]] || continue
		name=${BASH_REMATCH[1]} rest=${BASH_REMATCH[2]} n=$((n + 1))
		if [ "${name,,}" = rsassapss ]; then
			hash="" mgf="" trail="" c=""
			for ((j = i + 1; j < ${#L[@]}; j++)); do
				line=${L[j]%$'\r'}
				[[ $line =~ ^\ *(Signature\ Value|Hash\ Algorithm|Mask\ Algorithm|Salt\ Length|Trailer\ Field):\ *(.*)$ ]] || break
				key=${BASH_REMATCH[1]} val=${BASH_REMATCH[2]}
				val=${val%"${val##*[! ]}"}
				val=${val% (default)}
				case $key in
				"Signature Value") rest+=" $val" ;;
				"Hash Algorithm") if [ -n "$hash" ]; then c=bad; else hash=$val; fi ;;
				"Mask Algorithm") if [ -n "$mgf" ]; then c=bad; else mgf=$val; fi ;;
				"Trailer Field") trail=$val ;;
				esac
			done
			if [[ $rest == *INVALID* ]]; then
				c=bad d="rsassaPss with PSS parameters openssl cannot decode"
			elif [ "$c" = bad ]; then
				d="rsassaPss with a repeated PSS parameter"
			elif [ -z "$hash" ] || [ -z "$mgf" ]; then
				c=bad d="rsassaPss with no Hash Algorithm or Mask Algorithm in its PSS parameters"
			elif ! [[ $mgf =~ ^mgf1\ with\ ([^ ]+)$ ]]; then
				c=bad d="rsassaPss with mask '$mgf', not MGF1"
			elif [ -n "$trail" ] && [ "$trail" != 0x01 ] && [ "$trail" != 0x1 ]; then
				c=bad d="rsassaPss with trailer field $trail, not 1"
			else
				mh=${BASH_REMATCH[1]}
				d="rsassaPss (hash $hash, mask $mgf)"
				c=$(tp_md_class "$hash")
				case $(tp_md_class "$mh") in
				weak) c=weak ;;
				bad) [ "$c" = weak ] || c=bad ;;
				esac
				[ "$c" != bad ] || d="$d: not a known strong digest"
			fi
		else
			d=$name
			c=$(tp_sig_class "$name")
			[ "$c" != bad ] || d="'$name': not a known strong signature algorithm"
		fi
		if [ -z "$first" ]; then
			first=$d
		elif [ "$d" != "$first" ]; then
			c=bad d="the signed algorithm ($first) and the outer one ($d) differ"
		fi
		case $v:$c in
		weak:* | bad:ok | bad:bad | ok:ok) ;;
		*) v=$c vd=$d ;;
		esac
		[ -n "$vd" ] || vd=$d
	done
	if [ "$n" = 0 ]; then
		echo "bad no signature algorithm found"
	elif [ "$n" != 2 ]; then
		echo "bad $n signature algorithm fields where a certificate has 2"
	else
		echo "$v $vd"
	fi
}

# tp_chain <transcript> <prefix>: split the certificates an s_client -showcerts
# transcript holds into <prefix>.0.pem (the leaf), <prefix>.1.pem, ...; print
# their number.
tp_chain() {
	local line n=0 on=0
	rm -f "$2".*.pem
	while IFS= read -r line || [ -n "$line" ]; do
		line=${line%$'\r'}
		[ "$line" != "-----BEGIN CERTIFICATE-----" ] || on=1
		[ "$on" = 0 ] || printf '%s\n' "$line" >>"$2.$n.pem"
		if [ "$line" = "-----END CERTIFICATE-----" ] && [ "$on" = 1 ]; then
			on=0 n=$((n + 1))
		fi
	done <"$1"
	echo "$n"
}

tp_cert() { # tp_cert <label> <port>
	local l=$1 p=$2
	local out=$W/$l.cert.out leaf=$W/$l.leaf.pem code txt alg bits curve sig san e found=0 n i c subj iss
	tp_hs "$out" "$p" -CAfile "$tls_ca" -verify_return_error -showcerts
	code=$(tp_match "$out" '^ *Verify return code: (.*)$') || code=""
	if [ "${#noca_off[@]}" -gt 0 ]; then
		bi_fail "$l cert-chain: not shown to chain to $tls_ca alone (this host's openssl s_client has no ${noca_off[*]}, so its default CA certificates are trusted too): inconclusive"
		out=$W/$l.cert-unverified.out
		tp_hs "$out" "$p" -CAfile "$tls_ca" -cipher 'ALL:@SECLEVEL=0' -showcerts
	elif [ -n "$(tp_cipher "$out")" ] && [ "${code%% *}" = 0 ]; then
		tp_pass "$l cert-chain: chains to $tls_ca"
	else
		bi_fail "$l cert-chain: the server certificate does not chain to $tls_ca (${code:-no verify result})"
		# read the failing certificate only to report on it
		out=$W/$l.cert-unverified.out
		tp_hs "$out" "$p" -CAfile "$tls_ca" -cipher 'ALL:@SECLEVEL=0' -showcerts
	fi
	if ! tp_leaf "$out" "$leaf"; then
		bi_fail "$l cert: no server certificate received"
		return 0
	fi
	# the key fields alone, so no subject or extension text can pose as one
	txt=$W/$l.leaf.txt
	"$ossl" x509 -in "$leaf" -noout -text \
		-certopt no_header,no_version,no_serial,no_validity,no_subject,no_issuer,no_extensions,no_aux,no_signame,no_sigdump \
		>"$txt" 2>&1
	alg=$(tp_match "$txt" '^ *Public Key Algorithm: *([^ ]+)') || alg=""
	bits=$(tp_match "$txt" '^ *[A-Za-z0-9-]* ?Public-Key: *\(([0-9]+) bit\)') || bits=0
	case $alg in
	id-ecPublicKey)
		# the key name says only "EC": the curve is its parameter
		curve=$(tp_match "$txt" '^ *ASN1 OID: *([^ ]+)$') || curve=""
		case $curve in
		prime256v1 | secp384r1 | secp521r1)
			if [ "$bits" -ge 256 ]; then tp_pass "$l cert-key: EC $bits bits ($curve)"; else bi_fail "$l cert-key: EC key of $bits bits (fewer than 256)"; fi
			;;
		'') bi_fail "$l cert-key: EC key with no named curve (explicit or unreadable curve parameters)" ;;
		*) bi_fail "$l cert-key: EC key on $curve, not P-256, P-384 or P-521" ;;
		esac
		;;
	rsaEncryption | rsassaPss)
		if [ "$bits" -ge 2048 ]; then tp_pass "$l cert-key: RSA $bits bits"; else bi_fail "$l cert-key: RSA key of $bits bits (fewer than 2048)"; fi
		;;
	ED25519 | ED448) tp_pass "$l cert-key: $alg" ;;
	*) bi_fail "$l cert-key: key type '${alg:-unknown}' is neither EC nor RSA" ;;
	esac
	sig=$(tp_sigalg "$leaf")
	case ${sig%% *} in
	ok) tp_pass "$l cert-signature: ${sig#* }" ;;
	weak) bi_fail "$l cert-signature: signed with ${sig#* }" ;;
	*) bi_fail "$l cert-signature: ${sig#* }: inconclusive" ;;
	esac
	# every certificate the server sends past the leaf is judged the same way,
	# but a self-issued one (a root sent along) is a trust anchor, not relied
	# on for its own signature
	n=$(tp_chain "$out" "$W/$l.chain")
	for ((i = 1; i < n; i++)); do
		c=$W/$l.chain.$i.pem
		subj=$("$ossl" x509 -in "$c" -noout -subject -nameopt RFC2253 2>/dev/null) || subj=""
		iss=$("$ossl" x509 -in "$c" -noout -issuer -nameopt RFC2253 2>/dev/null) || iss=""
		subj=${subj#subject=} iss=${iss#issuer=}
		if [ -n "$subj" ] && [ "$subj" = "$iss" ]; then
			tp_info "$l chain-signature: certificate $i ($subj) is self-issued, not judged"
			continue
		fi
		sig=$(tp_sigalg "$c")
		case ${sig%% *} in
		ok) tp_pass "$l chain-signature: certificate $i (${subj:-no subject}): ${sig#* }" ;;
		weak) bi_fail "$l chain-signature: certificate $i (${subj:-no subject}) signed with ${sig#* }" ;;
		*) bi_fail "$l chain-signature: certificate $i (${subj:-no subject}): ${sig#* }: inconclusive" ;;
		esac
	done
	e=$("$ossl" x509 -in "$leaf" -noout -enddate 2>/dev/null) || e=""
	if ! "$ossl" x509 -in "$leaf" -noout -checkend 0 >/dev/null 2>&1; then
		bi_fail "$l cert-validity: expired (${e#notAfter=})"
	elif ! "$ossl" x509 -in "$leaf" -noout -checkend $((min_days * 86400)) >/dev/null 2>&1; then
		bi_fail "$l cert-validity: expires within $min_days days (${e#notAfter=})"
	else
		tp_pass "$l cert-validity: more than $min_days days left (${e#notAfter=})"
	fi
	# The SAN alone: no fallback to the subject CN.
	san=$("$ossl" x509 -in "$leaf" -noout -ext subjectAltName 2>/dev/null | tr '\n' ' ') || san=""
	if [[ $addr =~ ^[0-9.]+$ ]] || [[ $addr == *:* ]]; then
		# -checkip looks only at SAN IP entries
		case $("$ossl" x509 -in "$leaf" -noout -checkip "$addr" 2>/dev/null) in
		*"does match"*) found=1 ;;
		esac
	else
		local entry
		for entry in ${san//,/ }; do
			case $entry in DNS:*) tp_dns_match "${entry#DNS:}" "$addr" && found=1 ;; esac
		done
	fi
	if [ "$found" = 1 ]; then
		tp_pass "$l cert-san: the SAN covers $addr"
	else
		bi_fail "$l cert-san: the SAN does not cover $addr (${san:-no SAN})"
	fi
}

# tp_hello_comp <transcript> <ClientHello|ServerHello>: the compression
# methods (decimal, one per line) in the first such message of an s_client
# -msg transcript: those the client offered, or the one the server chose.
# Returns 1 when there is no such message or it is too short to hold them.
tp_hello_comp() {
	local line on=0 dir=">>> " b=() i n
	[ "$2" = ClientHello ] || dir="<<< "
	while IFS= read -r line || [ -n "$line" ]; do
		if [ "$on" = 1 ]; then
			# shellcheck disable=SC2206 # the hex bytes of the message
			case $line in "    "[0-9a-f][0-9a-f]" "* | "    "[0-9a-f][0-9a-f]) b+=($line) && continue ;; esac
			break
		fi
		case $line in "$dir"*", $2") on=1 ;; esac
	done <"$1"
	# the handshake header (4), the version (2) and the random (32), then
	# the session id
	i=38
	[ "${#b[@]}" -gt "$i" ] || return 1
	i=$((i + 1 + 16#${b[i]}))
	if [ "$2" = ClientHello ]; then
		# the cipher suites, then the compression methods
		[ "${#b[@]}" -gt $((i + 1)) ] || return 1
		i=$((i + 2 + 16#${b[i]} * 256 + 16#${b[i + 1]}))
		[ "${#b[@]}" -gt "$i" ] || return 1
		n=$((16#${b[i]}))
		i=$((i + 1))
	else
		# the cipher suite, then the one compression method
		i=$((i + 2))
		n=1
	fi
	[ "$n" -ge 1 ] && [ "${#b[@]}" -ge $((i + n)) ] || return 1
	for ((n = i + n; i < n; i++)); do echo $((16#${b[i]})); done
}

# tp_compression <label> <port> <cipher list>: a TLS 1.2 handshake that
# offers compression (zlib and none) and the server's choice in its
# ServerHello. OpenSSL offers compression only at security level 1 or lower.
# A ClientHello without a compression method other than none (an openssl
# built without zlib) proves nothing: FAIL, inconclusive.
tp_compression() {
	local l=$1 p=$2 out=$W/$1.comp.out rc offered chosen m res
	tp_hs "$out" "$p" -tls1_2 -comp -cipher "$3:@SECLEVEL=0" -msg -CAfile "$tls_ca"
	rc=$?
	offered=$(tp_hello_comp "$out" ClientHello) || offered=""
	chosen=$(tp_hello_comp "$out" ServerHello) || chosen=""
	for m in $offered; do [ "$m" = 0 ] || break; done
	if [ -z "$offered" ] || [ "${m:-0}" = 0 ]; then
		offered=${offered//$'\n'/,}
		bi_fail "$l compression: not shown off (this host's openssl did not offer TLS compression, the ClientHello methods: ${offered:-unreadable}; an openssl with zlib is needed): inconclusive"
	elif [ -n "$chosen" ] && [ "$chosen" != 0 ]; then
		bi_fail "$l compression: the server chose TLS compression (method $chosen) when the client offered it"
	elif [ -n "$chosen" ]; then
		tp_pass "$l compression: off (the server chose none when offered compression)"
	else
		res=$(tp_outcome "$out" "$rc" "$p")
		if [ "$res" = refused ]; then
			tp_pass "$l compression: off (the handshake offering compression was refused with the server's alert)"
		else
			bi_fail "$l compression: not shown off (the probe offering compression: $(tp_why "$out" "$rc" "$p")): inconclusive"
		fi
	fi
}

tp_tls12_extras() { # tp_tls12_extras <label> <port>: compression and renegotiation
	local l=$1 p=$2
	local out=$W/$l.proto-1.2.out reneg rout=$W/$l.reneg.out cc=() pick=() base brc alt
	# the baseline TLS 1.2 probe: negotiated, refused with the server's alert,
	# not offerable here, or inconclusive (a timeout, reset or EOF)
	brc=$(cat "$W/$l.proto-1.2.rc" 2>/dev/null) || brc=""
	if [ -z "$brc" ] || [ ! -e "$out" ]; then
		base=inconclusive
		brc=${brc:-1}
		[ -e "$out" ] || : >"$out"
	else
		base=$(tp_outcome "$out" "$brc" "$p")
	fi
	if [ "$base" != accepted ] && [ -s "$W/$l.tls12-alt.out" ]; then
		# a cipher probe negotiated TLS 1.2: judge that handshake, and ask
		# for renegotiation with the same suite
		alt=$(cat "$W/$l.tls12-alt.cipher")
		tp_info "$l TLS 1.2: the baseline probe was $base, a cipher probe negotiated TLS 1.2 ($alt); compression and renegotiation use that suite"
		out=$W/$l.tls12-alt.out
		pick=(-cipher "$alt:@SECLEVEL=0")
	elif [ "$base" = refused ]; then
		tp_pass "$l compression: off (TLS 1.2 refused with the server's alert; TLS 1.3 has no compression)"
		tp_info "$l renegotiation: not tried (TLS 1.2 refused with the server's alert)"
		return 0
	elif [ "$base" = local ]; then
		tp_skip "$l:compression" "host openssl cannot offer TLS 1.2"
		tp_skip "$l:renegotiation" "host openssl cannot offer TLS 1.2"
		return 0
	elif [ "$base" != accepted ]; then
		bi_fail "$l compression: not shown off (the TLS 1.2 probe: $(tp_why "$out" "$brc" "$p")): inconclusive"
		bi_fail "$l renegotiation: not tried (the TLS 1.2 probe: $(tp_why "$out" "$brc" "$p")): inconclusive"
		return 0
	fi
	tp_compression "$l" "$p" "${alt:-DEFAULT}"
	reneg=$(tp_match "$out" '^(Secure Renegotiation IS.*)$') || reneg="no secure-renegotiation line"
	tp_info "$l renegotiation: $reneg"
	[ -z "$tls_cert" ] || cc=(-cert "$tls_cert" -key "$tls_key")
	# R on its own line asks s_client to renegotiate (s_client reads stdin only
	# once the handshake is done; -ign_eof would turn its commands off). Its
	# stdin is a FIFO this shell holds open, so the end of stdin never ends the
	# session: s_client reads the server's answer until the server closes the
	# connection, bounded by the probe timeout, so a slow answer is judged like
	# a quick one and no answer is "no answer within" (inconclusive).
	local fifo=$W/$l.reneg.fifo rfd rc line seen=0 again=0 alert=""
	rm -f "$fifo"
	mkfifo "$fifo"
	exec {rfd}<>"$fifo"
	printf 'R\n' >&"$rfd"
	timeout "$hs_timeout" "$ossl" s_client -connect "$(tp_hostport "$p")" -tls1_2 "${pick[@]}" -msg "${noca[@]}" -CAfile "$tls_ca" "${cc[@]}" <"$fifo" >"$rout" 2>&1
	rc=$?
	exec {rfd}>&-
	rm -f "$fifo"
	while IFS= read -r line || [ -n "$line" ]; do
		case $line in
		RENEGOTIATING*) seen=1 ;;
		"<<< "*ServerHello*) [ "$seen" = 0 ] || again=1 ;;
		# the first alert the server sends after the request
		"<<< "*Alert*) [ "$seen" = 0 ] || [ -n "$alert" ] || alert=${line##*, } ;;
		esac
	done <"$rout"
	# a refusal is the server's alert; a timeout, a reset, an EOF or stdin
	# closing before the answer proves nothing
	if [ "$again" = 1 ]; then
		bi_fail "$l renegotiation: a client-initiated TLS 1.2 renegotiation succeeded"
	elif [ "$seen" = 0 ] && [ -z "$tls_cert" ] && ! tp_has "$rout" 'alert handshake failure'; then
		# a server that requires a client certificate ends the session first
		bi_fail "$l renegotiation: not shown refused (the client never got to ask: $(tp_why "$rout" "$rc" "$p"); no client certificate was given: pass --tls-cert/--tls-key with a client certificate the server accepts): inconclusive"
	elif [ "$seen" = 0 ]; then
		bi_fail "$l renegotiation: not shown refused (the client never got to ask: $(tp_why "$rout" "$rc" "$p")): inconclusive"
	# the server's alert is its answer, even when it then keeps the connection
	# open until the probe timeout (a warning no_renegotiation)
	elif case $alert in *no_renegotiation | *handshake_failure | *unexpected_message) true ;; *) false ;; esac; then
		tp_pass "$l renegotiation: client-initiated renegotiation refused (the server's alert: $alert)"
	elif [ -n "$alert" ]; then
		bi_fail "$l renegotiation: not shown refused (the server's alert $alert is not a refusal): inconclusive"
	else
		bi_fail "$l renegotiation: not shown refused ($(tp_why "$rout" "$rc")): inconclusive"
	fi
}

tp_alpn() { # tp_alpn <label> <port>
	local l=$1 p=$2
	local out=$W/$l.alpn.out a
	tp_hs "$out" "$p" -alpn h2 -CAfile "$tls_ca"
	a=$(tp_match "$out" '^ALPN protocol: *(.*)$') || a=""
	if [ "$a" = h2 ]; then tp_info "$l alpn: h2 negotiated"; else tp_info "$l alpn: h2 not negotiated (${a:-no ALPN})"; fi
}

tp_present() { # tp_present <name> <value>: an INFO line, never a FAIL
	if [ -n "$2" ]; then tp_info "$1: present ($2)"; else tp_info "$1: absent"; fi
}

tp_ui() { # tp_ui <label> <port>
	local l=$1 p=$2
	local hdr=$W/$l.ui.headers code rc host cc=() line name val hsts="" nosniff="" frame="" server=""
	if [ -z "$tls_cert" ]; then
		tp_skip "$l:ui-headers" "no client certificate (--tls-cert/--tls-key) to GET /ui/ with"
		return 0
	fi
	cc=(--cert "$tls_cert" --key "$tls_key")
	host=$addr
	case $host in *:*) host="[$host]" ;; esac
	# trust --tls-ca alone, as the openssl probes do: --cacert replaces the CA
	# bundle but not the CA directory curl was built with, so --capath names an
	# empty one; -q skips ~/.curlrc; the environment names --tls-ca too, for a
	# curl that falls back to OpenSSL's default locations; --noproxy '*': the
	# caller's proxy variables never send the GET to another host
	mkdir -p "$W/no-capath"
	code=$(SSL_CERT_FILE=$tls_ca SSL_CERT_DIR=$W/no-capath CURL_CA_BUNDLE=$tls_ca \
		curl -q -sS --max-time "$hs_timeout" --noproxy '*' --cacert "$tls_ca" --capath "$W/no-capath" "${cc[@]}" \
		-D "$hdr" -o /dev/null -w '%{http_code}' "https://$host:$p/ui/" 2>"$W/$l.ui.err")
	rc=$?
	if [ "$rc" -eq 60 ]; then
		bi_fail "$l ui-headers: the certificate on GET /ui/ does not verify against $tls_ca alone (curl exit 60: $(head -c 200 "$W/$l.ui.err" | tr '\n' ' '))"
		return 0
	elif [ "$rc" -eq 2 ] || [ "$rc" -eq 4 ] || [ "$rc" -eq 48 ]; then
		bi_fail "$l ui-headers: not checked (this host's curl cannot confine its trust to $tls_ca: curl exit $rc: $(head -c 200 "$W/$l.ui.err" | tr '\n' ' ')): inconclusive"
		return 0
	elif [ "$rc" -ne 0 ]; then
		tp_info "$l ui-headers: GET /ui/ failed (curl exit $rc: $(head -c 200 "$W/$l.ui.err" | tr '\n' ' '))"
		return 0
	fi
	tp_info "$l ui-headers: GET /ui/ answered $code"
	while IFS= read -r line || [ -n "$line" ]; do
		line=${line%$'\r'}
		case $line in *:*) ;; *) continue ;; esac
		name=${line%%:*}
		val=${line#*:}
		val=${val# }
		case ${name,,} in
		strict-transport-security) hsts=$val ;;
		x-content-type-options) [ "${val,,}" != nosniff ] || nosniff=$val ;;
		content-security-policy) case ${val,,} in *frame-ancestors*) frame="CSP $val" ;; esac ;;
		x-frame-options) [ -n "$frame" ] || frame="X-Frame-Options $val" ;;
		server) server=$val ;;
		esac
	done <"$hdr"
	tp_present "$l ui-hsts" "$hsts"
	tp_present "$l ui-nosniff" "$nosniff"
	tp_present "$l ui-frame" "$frame"
	case $server in
	*[0-9]*) tp_info "$l ui-server: the Server header names a version ($server)" ;;
	'') tp_info "$l ui-server: no Server header" ;;
	*) tp_info "$l ui-server: $server (no version)" ;;
	esac
}

tp_port() { # tp_port <label> <port>
	local l=$1 p=$2
	local out=$W/$l.reach.out
	tp_hs "$out" "$p" -CAfile "$tls_ca"
	if [ -z "$(tp_cipher "$out")" ]; then
		bi_fail "$l reach: no TLS handshake with $(tp_hostport "$p"); its checks are not run"
		return 0
	fi
	tp_info "$l reach: $(tp_hostport "$p") answers $(tp_proto "$out") $(tp_cipher "$out")"
	tp_protocols "$l" "$p"
	tp_ciphers "$l" "$p"
	tp_cert "$l" "$p"
	tp_tls12_extras "$l" "$p"
	case $l in
	grpc) tp_alpn "$l" "$p" ;;
	rest) tp_ui "$l" "$p" ;;
	esac
}

tp_port rest "$rest_port"
tp_port grpc "$grpc_port"

v=PASS
[ "$BI_FAILED" -eq 0 ] || v=FAIL
skipped=""
if [ "${#TP_SKIPS[@]}" -gt 0 ]; then
	skipped=$(printf '%s,' "${TP_SKIPS[@]}")
	skipped=" skipped=${skipped%,}"
fi
echo "SUMMARY tlsposture: $v checks=$BI_CHECKS failed=$BI_FAILED critical=0$skipped"
[ "$v" = PASS ]

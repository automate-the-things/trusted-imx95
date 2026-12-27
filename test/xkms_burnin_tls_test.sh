#!/usr/bin/env bash
# Tests scripts/xkms/burnin/tlsposture.sh against fake TLS listeners
# (test/fixtures/tlsposture_fake.py, python3's ssl module) on 127.0.0.1 and
# free ports. A CA, a second CA, server and client certificates are made here
# with openssl in a temp dir at run time; no key or certificate is in the repo.
# The good fake passes every phase; each mutant must FAIL its check. No board,
# no network beyond loopback. Every fake is stopped by the PID recorded here.
set -u
here=$(cd "$(dirname "$0")/.." && pwd)
tp=$here/scripts/xkms/burnin/tlsposture.sh
fake=$here/test/fixtures/tlsposture_fake.py
tmp=$(mktemp -d)
PIDS=()
cleanup() {
	local p
	for p in "${PIDS[@]}"; do kill "$p" 2>/dev/null; done
	for p in "${PIDS[@]}"; do wait "$p" 2>/dev/null; done
	rm -rf "$tmp"
}
trap cleanup EXIT

FAILS=0
ok() {
	local name=$1
	shift
	if "$@"; then echo "ok   $name"; else echo "FAIL $name"; FAILS=$((FAILS + 1)); fi
}
has() { # has <file> <fixed text>: some line contains the text
	local line
	while IFS= read -r line || [ -n "$line" ]; do
		case $line in *"$2"*) return 0 ;; esac
	done <"$1"
	return 1
}
lacks() { ! has "$@"; }
note() { echo "note $*"; }

# offers_comp <s_client -msg output>: the ClientHello offered a compression
# method other than null, read as tlsposture.sh reads it: the handshake
# header (4), the version (2), the random (32), the session id, the cipher
# suites, then the compression methods. 1: only null, 2: no ClientHello read
offers_comp() {
	local line on=0 b=() i n
	while IFS= read -r line || [ -n "$line" ]; do
		if [ "$on" = 1 ]; then
			# shellcheck disable=SC2206 # the hex bytes of the message
			case $line in "    "[0-9a-f][0-9a-f]" "* | "    "[0-9a-f][0-9a-f]) b+=($line) && continue ;; esac
			break
		fi
		case $line in ">>> "*", ClientHello") on=1 ;; esac
	done <"$1"
	i=38
	[ "${#b[@]}" -gt "$i" ] || return 2
	i=$((i + 1 + 16#${b[i]}))
	[ "${#b[@]}" -gt $((i + 1)) ] || return 2
	i=$((i + 2 + 16#${b[i]} * 256 + 16#${b[i + 1]}))
	[ "${#b[@]}" -gt "$i" ] || return 2
	n=$((16#${b[i]}))
	for ((n = i + 1 + n, i++; i < n && i < ${#b[@]}; i++)); do
		[ "${b[i]}" = 00 ] || return 0
	done
	return 1
}
# what tlsposture.sh prints for compression when this host's openssl cannot
# offer it (as one built without zlib): an inconclusive FAIL
NOCOMP="compression: not shown off (this host's openssl did not offer TLS compression"
HOSTCOMP=1
# comp_off <case> <log> <port> <the PASS text after "compression: off">: the
# compression verdict, or on a host that cannot offer compression the
# checker's inconclusive FAIL in its place
comp_off() {
	if [ "$HOSTCOMP" = 1 ]; then
		ok "$1: PASS $3 compression: off$4" has "$2" "PASS $3 compression: off$4"
	else
		ok "$1: $3 compression inconclusive (this openssl cannot offer it)" has "$2" "FAIL $3 $NOCOMP"
		ok "$1: no $3 compression PASS" lacks "$2" "PASS $3 compression"
	fi
}
# only_comp_fails <log>: no FAIL line but, on a host that cannot offer
# compression, the compression one
only_comp_fails() {
	local line
	while IFS= read -r line || [ -n "$line" ]; do
		case $line in
		"FAIL rest $NOCOMP"* | "FAIL grpc $NOCOMP"*) [ "$HOSTCOMP" = 0 ] || return 1 ;;
		"FAIL "*) return 1 ;;
		esac
	done <"$1"
}
# clean_rc <case> <rc> <log>: exits 0 with no FAIL line; on a host that
# cannot offer compression exits 1 with only the compression FAIL
clean_rc() {
	local want=0
	[ "$HOSTCOMP" = 1 ] || want=1
	ok "$1: exits $want" [ "$2" = "$want" ]
	ok "$1: no FAIL line but what this host cannot offer" only_comp_fails "$3"
}

for t in openssl python3 curl; do
	command -v "$t" >/dev/null 2>&1 || { echo "FAIL $t is needed"; exit 1; }
done
REAL_OPENSSL=$(command -v openssl)

# --- certificates, made now -------------------------------------------------
c=$tmp/certs
mkdir -p "$c"
ec_key() { openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out "$1" 2>/dev/null; }
mk_ca() { # mk_ca <name>
	ec_key "$c/$1.key" &&
		openssl req -x509 -new -key "$c/$1.key" -subj "/CN=test $1" -days 3650 -out "$c/$1.pem" 2>/dev/null
}
# mk_cert <name> <ca> <days> <san|-> [<key file to use>] [<digest>]
mk_cert() {
	local n=$1 ca=$2 days=$3 san=$4 key=${5:-} md=${6:-sha256} ext=()
	if [ -n "$key" ]; then cp "$key" "$c/$n.key"; else ec_key "$c/$n.key" || return 1; fi
	openssl req -new -key "$c/$n.key" -subj "/CN=127.0.0.1" -out "$c/$n.csr" 2>/dev/null || return 1
	if [ "$san" != - ]; then
		printf 'subjectAltName=%s\n' "$san" >"$c/$n.ext"
		ext=(-extfile "$c/$n.ext")
	fi
	openssl x509 -req -in "$c/$n.csr" -CA "$c/$ca.pem" -CAkey "$c/$ca.key" -CAcreateserial \
		-days "$days" "-$md" "${ext[@]}" -out "$c/$n.pem" 2>/dev/null
}
if ! mk_ca ca1 || ! mk_ca ca2; then
	echo "FAIL cannot make the test CAs"
	exit 1
fi
mk_cert good ca1 365 IP:127.0.0.1 || { echo "FAIL cannot make the server certificate"; exit 1; }
mk_cert client ca1 365 - || { echo "FAIL cannot make the client certificate"; exit 1; }
mk_cert expiring ca1 5 IP:127.0.0.1
# the CN is the address; only the SAN may count
mk_cert wrongsan ca1 365 DNS:other.invalid
mk_cert otherca ca2 365 IP:127.0.0.1
# a host CA directory (hashed, as /etc/ssl/certs) that trusts the second CA;
# the probes must not trust it (OpenSSL 1.0.x s_client read it even with -CAfile)
hoststore=$c/hoststore
mkdir -p "$hoststore"
ln -s ../ca2.pem "$hoststore/$(openssl x509 -hash -noout -in "$c/ca2.pem").0"
have_rsa1024=0
if openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:1024 -out "$c/rsa1024.gen" 2>/dev/null &&
	mk_cert rsa1024 ca1 365 IP:127.0.0.1 "$c/rsa1024.gen"; then
	have_rsa1024=1
fi
have_sha1=0
if mk_cert sha1 ca1 365 IP:127.0.0.1 "" sha1; then have_sha1=1; fi
# RSA-PSS: the name is "rsassaPss" whatever the digest; the digest and the MGF1
# digest are parameters of the signature algorithm
# mk_pss <name> <RSA ca> <digest> <mgf1 digest> <subject> <extension lines>
mk_pss() {
	local n=$1 ca=$2
	ec_key "$c/$n.key" &&
		openssl req -new -key "$c/$n.key" -subj "$5" -out "$c/$n.csr" 2>/dev/null &&
		printf '%b\n' "$6" >"$c/$n.ext" &&
		openssl x509 -req -in "$c/$n.csr" -CA "$c/$ca.pem" -CAkey "$c/$ca.key" -CAcreateserial -days 365 "-$3" \
			-sigopt rsa_padding_mode:pss -sigopt rsa_pss_saltlen:digest -sigopt "rsa_mgf1_md:$4" \
			-extfile "$c/$n.ext" -out "$c/$n.pem" 2>/dev/null
}
# pss_patch <from> <to> <hex> <hex>: <from> with both copies (the signed and
# the outer) of a byte string in its signature algorithm replaced
pss_patch() {
	python3 -I -c 'import ssl, sys
d = ssl.PEM_cert_to_DER_cert(open(sys.argv[1]).read())
f, r = bytes.fromhex(sys.argv[3]), bytes.fromhex(sys.argv[4])
if d.count(f) != 2: sys.exit(1)
open(sys.argv[2], "w").write(ssl.DER_cert_to_PEM_cert(d.replace(f, r)))' "$c/$1.pem" "$c/$2.pem" "$3" "$4" &&
		cp "$c/$1.key" "$c/$2.key"
}
# chain_of <name> <leaf> <intermediate>: a server certificate file with the chain
chain_of() { cat "$c/$2.pem" "$c/$3.pem" >"$c/$1.pem" && cp "$c/$2.key" "$c/$1.key"; }
LEAFEXT='subjectAltName=IP:127.0.0.1'
CAEXT='basicConstraints=critical,CA:TRUE\nkeyUsage=critical,keyCertSign,cRLSign'
have_pss=0
if openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$c/rsaca.key" 2>/dev/null &&
	openssl req -x509 -new -key "$c/rsaca.key" -subj "/CN=test rsaca" -days 3650 -out "$c/rsaca.pem" 2>/dev/null &&
	mk_pss pss256 rsaca sha256 sha256 /CN=127.0.0.1 "$LEAFEXT" &&
	mk_pss pss1 rsaca sha1 sha1 /CN=127.0.0.1 "$LEAFEXT" &&
	mk_pss pssmgf1 rsaca sha256 sha1 /CN=127.0.0.1 "$LEAFEXT" &&
	# the saltLength [2] INTEGER made an OCTET STRING: openssl cannot decode the parameters
	pss_patch pss256 pssbad a203020120 a203040120 &&
	# the hash OID made one no digest has
	pss_patch pss256 pssunk a00f300d0609608648016503040201 a00f300d060960864801650304027f &&
	mk_pss int1 rsaca sha1 sha1 "/CN=test int1" "$CAEXT" && mk_cert chained1 int1 365 IP:127.0.0.1 &&
	mk_pss int2 rsaca sha256 sha256 "/CN=test int2" "$CAEXT" && mk_cert chained2 int2 365 IP:127.0.0.1 &&
	chain_of chain1 chained1 int1 && chain_of chain2 chained2 int2; then
	have_pss=1
fi
# an EC key with explicit curve parameters: its algorithm name is the plain
# id-ecPublicKey, its bits 256
have_explicit=0
if openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -pkeyopt ec_param_enc:explicit -out "$c/explicit.src.key" 2>/dev/null &&
	mk_cert explicit ca1 365 IP:127.0.0.1 "$c/explicit.src.key"; then
	have_explicit=1
fi

# --- fakes -------------------------------------------------------------------
# start_fake <name> <cert> [fake options...]: sets PORT, or returns 1 when
# this host cannot build that listener
start_fake() {
	local n=$1 cert=$2
	shift 2
	python3 -I "$fake" --cert "$c/$cert.pem" --key "$c/$cert.key" --port-file "$tmp/$n.port" \
		--log "$tmp/$n.accepts" "$@" >"$tmp/$n.fake.log" 2>&1 </dev/null &
	LASTPID=$!
	PIDS+=("$LASTPID")
	for _ in $(seq 100); do
		[ -s "$tmp/$n.port" ] && break
		kill -0 "$LASTPID" 2>/dev/null || return 1
		sleep 0.05
	done
	[ -s "$tmp/$n.port" ] || return 1
	read -r PORT <"$tmp/$n.port"
}
GOODCIPHERS='ECDHE+AESGCM:ECDHE+CHACHA20'
start_fake goodrest good --client-ca "$c/ca1.pem" --http --headers || { echo "FAIL the good REST fake did not start"; exit 1; }
P_REST=$PORT
start_fake goodgrpc good --client-ca "$c/ca1.pem" --alpn h2 || { echo "FAIL the good gRPC fake did not start"; exit 1; }
P_GRPC=$PORT
start_fake cbc good --client-ca "$c/ca1.pem" --http --ciphers "$GOODCIPHERS:ECDHE-ECDSA-AES128-SHA256" && P_CBC=$PORT
start_fake expiring expiring --http && P_EXP=$PORT
start_fake wrongsan wrongsan --http && P_SAN=$PORT
start_fake otherca otherca --http && P_CA2=$PORT
P_RSA="" P_SHA1="" P_LEGACY="" P_RENEG=""
if [ "$have_rsa1024" = 1 ] && start_fake rsa1024 rsa1024 --http --ciphers "$GOODCIPHERS:@SECLEVEL=0"; then P_RSA=$PORT; fi
if [ "$have_sha1" = 1 ] && start_fake sha1 sha1 --http --ciphers "$GOODCIPHERS:@SECLEVEL=0"; then P_SHA1=$PORT; fi
# the RSA-PSS and chain fakes: P_<name>, empty when it did not start
declare -A PP=()
if [ "$have_pss" = 1 ]; then
	for n in pss256 pss1 pssmgf1 pssbad pssunk chain1 chain2; do
		if start_fake "$n" "$n" --http --ciphers "$GOODCIPHERS:@SECLEVEL=0"; then PP[$n]=$PORT; fi
	done
fi
if [ "$have_explicit" = 1 ] && start_fake explicit explicit --http --ciphers "$GOODCIPHERS:@SECLEVEL=0"; then PP[explicit]=$PORT; fi
start_fake legacy good --http --min 1.0 --ciphers "$GOODCIPHERS:ECDHE-ECDSA-AES128-SHA:@SECLEVEL=0" && P_LEGACY=$PORT
start_fake reneg good --http --allow-reneg && P_RENEG=$PORT
# interrupted probes: after the reach handshake every connection is reset
# before any TLS (no alert)
P_RESET=""
start_fake reset good --http --reset-after 1 && P_RESET=$PORT
# interrupted renegotiation: the server stalls on, or resets at, the request
P_RNSTALL="" P_RNRESET=""
start_fake rnstall good --http --on-reneg stall && P_RNSTALL=$PORT
start_fake rnreset good --http --on-reneg reset && P_RNRESET=$PORT
# only the baseline TLS 1.2 probe (default suites) stalls or is reset; a
# one-suite TLS 1.2 probe negotiates and the server allows renegotiation
P_B12STALL="" P_B12RESET="" P_B12NONE=""
start_fake b12stall good --http --allow-reneg --tls12-default stall && P_B12STALL=$PORT
start_fake b12reset good --http --allow-reneg --tls12-default reset && P_B12RESET=$PORT
# every TLS 1.2-only handshake is reset: TLS 1.2 is never shown either way
start_fake b12none good --http --tls12-default reset-any && P_B12NONE=$PORT
# a server that needs a client certificate and refuses every TLS 1.2
# ClientHello with handshake_failure (or protocol_version) before ServerHello
P_HF="" P_PV="" P_NCRENEG=""
start_fake hf good --http --client-ca "$c/ca1.pem" --tls12-default alert-hf && P_HF=$PORT
start_fake pv good --http --client-ca "$c/ca1.pem" --tls12-default alert-pv && P_PV=$PORT
# needs a client certificate; TLS 1.2 without one ends in handshake_failure,
# with one it allows client-initiated renegotiation
start_fake ncreneg good --http --client-ca "$c/ca1.pem" --allow-reneg && P_NCRENEG=$PORT
# a server that selects TLS compression when the client offers it
P_COMP=""
start_fake comp good --http --compression && P_COMP=$PORT
# needs a client certificate, refuses every TLS 1.2 ClientHello with
# handshake_failure, sends no TLS 1.3 session ticket and answers HTTP with
# 401: nothing shows it accepts the client certificate
P_HF401=""
start_fake hf401 good --http --client-ca "$c/ca1.pem" --tls12-default alert-hf --no-tickets --status "401 Unauthorized" && P_HF401=$PORT
# the same server answering its 401 3 s late: the same verdict; and one that
# never answers before the probe timeout: inconclusive, "no answer within"
P_HF401S="" P_HFSIL=""
start_fake hf401slow good --http --client-ca "$c/ca1.pem" --tls12-default alert-hf --no-tickets --status "401 Unauthorized" --answer-delay 3 && P_HF401S=$PORT
start_fake hfsilent good --http --client-ca "$c/ca1.pem" --tls12-default alert-hf --no-tickets --answer-delay 60 && P_HFSIL=$PORT
# TLS 1.2-only servers that require a client certificate: the forbidden suites' handshake_failure is a refusal only once
# the certificate is shown accepted, here on TLS 1.2
P_T12="" P_T12401=""
start_fake t12 good --http --client-ca "$c/ca1.pem" --max 1.2 && P_T12=$PORT
start_fake t12401 good --http --client-ca "$c/ca1.pem" --max 1.2 --no-tickets --status "401 Unauthorized" && P_T12401=$PORT
# a server that takes TLS 1.0, 1.1 and a forbidden suite in its ServerHello,
# then ends the handshake with handshake_failure, while it accepts the client
# certificate on TLS 1.3: the alert after the ServerHello is no refusal
P_HH=""
start_fake hellohf good --http --client-ca "$c/ca1.pem" --hello-then-hf && P_HH=$PORT
# the cached TLS 1.3 client certificate result: one --work, two runs, and a
# different server on the same port for the second (started after the first)
P_CACHE=""
start_fake cacheA good --http --client-ca "$c/ca1.pem" --tls12-default alert-hf && P_CACHE=$PORT
PID_cacheA=$LASTPID
# a port nothing listens on any more
start_fake dead good --http || { echo "FAIL the dead-port fake did not start"; exit 1; }
P_DEAD=$PORT
PID_dead=$LASTPID
# the dry run's target: it must never see a connection
start_fake dry good --http || { echo "FAIL the dry-run fake did not start"; exit 1; }
P_DRY=$PORT
kill "$PID_dead"
wait "$PID_dead" 2>/dev/null

# an openssl that cannot offer TLS 1.0 or 1.1
nolegacy=$tmp/nolegacy-openssl
cat >"$nolegacy" <<'EOF'
#!/bin/sh
for a in "$@"; do
	case $a in -tls1 | -tls1_1) echo "no protocols available" >&2; exit 1 ;; esac
done
exec "$REAL_OPENSSL" "$@"
EOF
chmod +x "$nolegacy"
# timed-out probes: the TLS 1.0 and 1.1 probes and the first forbidden suite's
# probe hang until tlsposture.sh's timeout kills them (no answer, no alert)
stall=$tmp/stall-openssl
cat >"$stall" <<'EOF'
#!/bin/sh
if [ "$1" = s_client ]; then
	for a in "$@"; do
		case $a in -tls1 | -tls1_1 | ECDHE-ECDSA-AES128-SHA:@SECLEVEL=0) exec sleep 30 ;; esac
	done
fi
exec "$REAL_OPENSSL" "$@"
EOF
chmod +x "$stall"
# an openssl that never offers TLS compression (as one built without zlib)
nocomp=$tmp/nocomp-openssl
cat >"$nocomp" <<'EOF'
#!/usr/bin/env bash
a=()
for x in "$@"; do [ "$x" = -comp ] || a+=("$x"); done
exec "$REAL_OPENSSL" "${a[@]}"
EOF
chmod +x "$nocomp"
# an openssl s_client without -no-CAfile, -no-CApath and -no-CAstore: it
# cannot leave out this host's default CA certificates
nocaopts=$tmp/nocaopts-openssl
cat >"$nocaopts" <<'EOF'
#!/bin/sh
if [ "$1" = s_client ] && [ "$2" = -help ]; then
	"$REAL_OPENSSL" s_client -help 2>&1 | grep -v -e '-no-CA'
	exit 0
fi
for a in "$@"; do
	case $a in -no-CA*) echo "s_client: unknown option: $a" >&2; exit 1 ;; esac
done
exec "$REAL_OPENSSL" "$@"
EOF
chmod +x "$nocaopts"
export REAL_OPENSSL
# curl as a distribution builds it, with a default CA directory: here the
# host store that trusts the second CA, unless --capath names another
REAL_CURL=$(command -v curl)
HOSTSTORE=$hoststore
export REAL_CURL HOSTSTORE
mkdir -p "$tmp/hostcurl" "$tmp/nocapathcurl"
cat >"$tmp/hostcurl/curl" <<'EOF'
#!/bin/sh
for a in "$@"; do [ "$a" != --capath ] || exec "$REAL_CURL" "$@"; done
exec "$REAL_CURL" --capath "$HOSTSTORE" "$@"
EOF
# a curl without --capath (as some TLS backends): its trust cannot be confined
cat >"$tmp/nocapathcurl/curl" <<'EOF'
#!/bin/sh
for a in "$@"; do
	[ "$a" != --capath ] || { echo "curl: option --capath: the installed libcurl version does not support this" >&2; exit 4; }
done
exec "$REAL_CURL" "$@"
EOF
chmod +x "$tmp/hostcurl/curl" "$tmp/nocapathcurl/curl"

# can this host's openssl offer TLS compression? tlsposture.sh's compression
# probe, read the same way: without zlib (the devcontainer image's openssl)
# the ClientHello offers only null, and every compression verdict is the
# checker's inconclusive FAIL
timeout 10 "$REAL_OPENSSL" s_client -connect "127.0.0.1:$P_REST" -tls1_2 -comp \
	-cipher "ECDHE-ECDSA-AES128-GCM-SHA256:@SECLEVEL=0" -msg -CAfile "$c/ca1.pem" \
	</dev/null >"$tmp/hostcomp.out" 2>&1
# the reader itself: an openssl that leaves out -comp sends a ClientHello it
# reads (not 2) offering only null (1)
timeout 10 "$nocomp" s_client -connect "127.0.0.1:$P_REST" -tls1_2 -comp \
	-cipher "ECDHE-ECDSA-AES128-GCM-SHA256:@SECLEVEL=0" -msg -CAfile "$c/ca1.pem" \
	</dev/null >"$tmp/nocompprobe.out" 2>&1
offers_comp "$tmp/nocompprobe.out"
rc=$?
ok "offers_comp: a ClientHello without compression reads as only null" [ "$rc" = 1 ]
if ! offers_comp "$tmp/hostcomp.out"; then
	HOSTCOMP=0
	echo "skip: this host's openssl does not offer TLS compression (no zlib): the compression cases expect the checker's inconclusive FAIL, not PASS"
fi

# --- runs, in parallel ------------------------------------------------------
TLS=(--tls-ca "$c/ca1.pem" --tls-cert "$c/client.pem" --tls-key "$c/client.key")
RUNS=()
# run_bg <name> <tlsposture args...>: a run in the background. Every probe
# is bounded by the probe timeout (checked below); the outer timeout only
# keeps a hung run from hanging the test, and its exit 124 fails the run's
# exit status check
run_bg() {
	local n=$1
	shift
	mkdir -p "$tmp/w.$n"
	timeout -k 10 600 "$tp" --work "$tmp/w.$n" "$@" >"$tmp/$n.log" 2>&1 </dev/null &
	eval "RUN_$n=$!"
	RUNS+=("$n")
}
rc_of() { # rc_of <name>: wait for the run, its exit status
	local p
	eval "p=\$RUN_$1"
	wait "$p"
}
one() { run_bg "$1" --addr 127.0.0.1 --rest-port "$2" --grpc-port "$2" "${@:3}"; }

start=$(date +%s)
# the runs that wait out probe timeouts go first: their waits overlap the rest
XKMS_TLS_TIMEOUT=2 run_bg stall --addr 127.0.0.1 --rest-port "$P_REST" --grpc-port "$P_GRPC" "${TLS[@]}" --openssl "$stall"
# the stalled renegotiation runs to the probe timeout on each port
[ -z "$P_RNSTALL" ] || XKMS_TLS_TIMEOUT=6 one rnstall "$P_RNSTALL" "${TLS[@]}"
[ -z "$P_B12STALL" ] || XKMS_TLS_TIMEOUT=3 one b12stall "$P_B12STALL" "${TLS[@]}"
# the HTTP answer never comes: the client certificate probe runs to its timeout
[ -z "$P_HFSIL" ] || XKMS_TLS_TIMEOUT=5 one hfsilent "$P_HFSIL" "${TLS[@]}"
[ -z "$P_HF401S" ] || one hf401slow "$P_HF401S" "${TLS[@]}"
# the good run takes its address from --server and its TLS files from --ctl-args
run_bg good --server "https://127.0.0.1:$P_REST" --rest-port "$P_REST" --grpc-port "$P_GRPC" \
	--ctl-args "--transport rest --tls-ca $c/ca1.pem --tls-cert $c/client.pem --tls-key $c/client.key"
run_bg nocert --addr 127.0.0.1 --rest-port "$P_REST" --grpc-port "$P_GRPC" --tls-ca "$c/ca1.pem"
# the caller's proxy variables name a closed port: the UI GET still reaches
# the server
px=http://127.0.0.1:1
http_proxy=$px https_proxy=$px HTTPS_PROXY=$px all_proxy=$px ALL_PROXY=$px no_proxy='' NO_PROXY='' \
	run_bg proxyenv --addr 127.0.0.1 --rest-port "$P_REST" --grpc-port "$P_GRPC" "${TLS[@]}"
run_bg skiplegacy --addr 127.0.0.1 --rest-port "$P_REST" --grpc-port "$P_GRPC" "${TLS[@]}" --openssl "$nolegacy"
PATH=$tmp/nocapathcurl:$PATH run_bg nocaopts --addr 127.0.0.1 --rest-port "$P_REST" --grpc-port "$P_GRPC" "${TLS[@]}" --openssl "$nocaopts"
[ -z "${P_CBC:-}" ] || one cbc "$P_CBC" "${TLS[@]}"
[ -z "${P_EXP:-}" ] || one expiring "$P_EXP" "${TLS[@]}"
[ -z "${P_SAN:-}" ] || one wrongsan "$P_SAN" "${TLS[@]}"
# this host's default CA file and directory (openssl's and curl's) trust the
# second CA: --tls-ca alone counts
[ -z "${P_CA2:-}" ] || PATH=$tmp/hostcurl:$PATH SSL_CERT_FILE="$c/ca2.pem" SSL_CERT_DIR=$hoststore one otherca "$P_CA2" "${TLS[@]}"
[ -z "$P_RSA" ] || one rsa1024 "$P_RSA" "${TLS[@]}"
[ -z "$P_SHA1" ] || one sha1 "$P_SHA1" "${TLS[@]}"
PSS=(--tls-ca "$c/rsaca.pem" --tls-cert "$c/client.pem" --tls-key "$c/client.key")
for n in pss256 pss1 pssmgf1 pssbad pssunk chain1 chain2; do
	[ -z "${PP[$n]:-}" ] || one "$n" "${PP[$n]}" "${PSS[@]}"
done
[ -z "${PP[explicit]:-}" ] || one explicit "${PP[explicit]}" "${TLS[@]}"
[ -z "$P_LEGACY" ] || one legacy "$P_LEGACY" "${TLS[@]}"
[ -z "$P_RENEG" ] || one reneg "$P_RENEG" "${TLS[@]}"
one dead "$P_DEAD" "${TLS[@]}"
[ -z "$P_RESET" ] || one reset "$P_RESET" "${TLS[@]}"
[ -z "$P_RNRESET" ] || one rnreset "$P_RNRESET" "${TLS[@]}"
[ -z "$P_B12RESET" ] || one b12reset "$P_B12RESET" "${TLS[@]}"
[ -z "$P_B12NONE" ] || one b12none "$P_B12NONE" "${TLS[@]}"
if [ -n "$P_HF" ]; then
	one hfnocert "$P_HF" --tls-ca "$c/ca1.pem"
	one hfbadcert "$P_HF" --tls-ca "$c/ca1.pem" --tls-cert "$c/otherca.pem" --tls-key "$c/otherca.key"
	one hfcert "$P_HF" "${TLS[@]}"
fi
[ -z "$P_PV" ] || one pvnocert "$P_PV" --tls-ca "$c/ca1.pem"
if [ -n "$P_NCRENEG" ]; then
	one ncrenegnocert "$P_NCRENEG" --tls-ca "$c/ca1.pem"
	one ncrenegcert "$P_NCRENEG" "${TLS[@]}"
fi
[ -z "$P_COMP" ] || one comp "$P_COMP" "${TLS[@]}"
one nocomp "$P_REST" "${TLS[@]}" --openssl "$nocomp"
[ -z "$P_HF401" ] || one hf401 "$P_HF401" "${TLS[@]}"
if [ -n "$P_T12" ]; then
	one t12cert "$P_T12" "${TLS[@]}"
	one t12nocert "$P_T12" --tls-ca "$c/ca1.pem"
	one t12badcert "$P_T12" --tls-ca "$c/ca1.pem" --tls-cert "$c/otherca.pem" --tls-key "$c/otherca.key"
fi
[ -z "$P_T12401" ] || one t12401 "$P_T12401" "${TLS[@]}"
[ -z "$P_HH" ] || one hellohf "$P_HH" "${TLS[@]}"
if [ -n "$P_CACHE" ]; then
	mkdir -p "$tmp/w.cache"
	"$tp" --work "$tmp/w.cache" --addr 127.0.0.1 --rest-port "$P_CACHE" --grpc-port "$P_CACHE" "${TLS[@]}" \
		>"$tmp/cache1.log" 2>&1 </dev/null &
	eval "RUN_cache1=$!"
	RUNS+=(cache1)
fi

# --- usage and dry run (while the runs go) ------------------------------------
"$tp" --help >"$tmp/help.log" 2>&1
ok "--help exits 0" [ $? = 0 ]
ok "--help names the options" has "$tmp/help.log" "--min-days"
"$tp" --bogus >/dev/null 2>&1
ok "an unknown option exits 2" [ $? = 2 ]
"$tp" --addr 127.0.0.1 --rest-port x >/dev/null 2>&1
ok "a non-numeric port exits 2" [ $? = 2 ]
"$tp" --addr 127.0.0.1 --rest-port "$P_REST" --grpc-port "$P_GRPC" >/dev/null 2>&1
ok "no --tls-ca exits 2" [ $? = 2 ]
"$tp" --rest-port "$P_REST" --tls-ca "$c/ca1.pem" >/dev/null 2>&1
ok "no address (no --addr, no --server) exits 2" [ $? = 2 ]

# --dry-run opens no socket: openssl, curl and ssh on PATH only record a
# call, and the good fakes count every accepted connection.
rec=$tmp/recbin
mkdir -p "$rec"
for t in openssl curl ssh nc timeout python3; do
	printf '#!/bin/sh\necho "%s $*" >>"%s"\nexit 1\n' "$t" "$tmp/dry.calls" >"$rec/$t"
	chmod +x "$rec/$t"
done
PATH=$rec:$PATH XKMS_TLS_OPENSSL="" "$tp" --dry-run --addr 127.0.0.1 --rest-port "$P_DRY" --grpc-port "$P_DRY" \
	--tls-ca "$c/ca1.pem" board.invalid >"$tmp/dry.log" 2>&1
ok "--dry-run exits 0" [ $? = 0 ]
ok "--dry-run prints a plan" has "$tmp/dry.log" "plan: "
ok "--dry-run runs no openssl, curl or ssh" [ ! -e "$tmp/dry.calls" ]
sleep 0.2
ok "--dry-run opens no connection to the listener" [ ! -e "$tmp/dry.accepts" ]

# the second cache run: the same --work and port, a server that no longer
# shows it accepts the client certificate (no session ticket, no HTTP answer)
P_CACHE2=""
if [ -n "$P_CACHE" ]; then
	rc_of cache1
	RC_cache1=$?
	kill "$PID_cacheA"
	wait "$PID_cacheA" 2>/dev/null
	if start_fake cacheB good --port "$P_CACHE" --client-ca "$c/ca1.pem" --tls12-default alert-hf --no-tickets; then
		P_CACHE2=$PORT
		"$tp" --work "$tmp/w.cache" --addr 127.0.0.1 --rest-port "$P_CACHE" --grpc-port "$P_CACHE" "${TLS[@]}" \
			>"$tmp/cache2.log" 2>&1 </dev/null &
		eval "RUN_cache2=$!"
		RUNS+=(cache2)
	fi
fi

# --- results ----------------------------------------------------------------
rc_of good
rc=$?
L=$tmp/good.log
clean_rc good "$rc" "$L"
if [ "$HOSTCOMP" = 1 ]; then
	ok "good: SUMMARY PASS" has "$L" "SUMMARY tlsposture: PASS"
else
	ok "good: SUMMARY FAIL, the compression probe inconclusive" has "$L" "SUMMARY tlsposture: FAIL"
fi
ok "good: the address comes from --server" has "$L" "INFO rest reach: 127.0.0.1:$P_REST answers"
for p in rest grpc; do
	for chk in "cipher-forbidden: none of" "cert-chain: chains to" "cert-key: EC 256 bits" \
		"cert-signature: ecdsa-with-SHA256" "cert-validity: more than 30 days" "cert-san: the SAN covers 127.0.0.1" \
		"renegotiation: client-initiated renegotiation refused"; do
		ok "good: PASS $p $chk" has "$L" "PASS $p $chk"
	done
	for v in 1.0 1.1; do
		if has "$L" "SKIP proto-legacy"; then
			ok "good: TLS $v not PASS when the host cannot offer it" lacks "$L" "PASS $p proto-tls$v"
		else
			ok "good: PASS $p proto-tls$v refused" has "$L" "PASS $p proto-tls$v: refused"
		fi
	done
	ok "good: INFO $p TLS 1.2 accepted" has "$L" "INFO $p proto-tls1.2: accepted"
	ok "good: INFO $p TLS 1.3 accepted" has "$L" "INFO $p proto-tls1.3: accepted"
	ok "good: INFO $p accepted allowed suites" has "$L" "INFO $p cipher-allowed: TLS 1.2 accepts ECDHE-ECDSA-AES128-GCM-SHA256"
done
ok "good: INFO grpc ALPN h2" has "$L" "INFO grpc alpn: h2 negotiated"
ok "good: INFO HSTS present" has "$L" "INFO rest ui-hsts: present"
ok "good: INFO nosniff present" has "$L" "INFO rest ui-nosniff: present"
ok "good: INFO frame restriction present" has "$L" "INFO rest ui-frame: present (CSP"
ok "good: INFO a versioned Server header" has "$L" "INFO rest ui-server: the Server header names a version"
ok "good: the UI headers are never PASS" lacks "$L" "PASS rest ui-"
ok "good: the UI headers are never FAIL" lacks "$L" "FAIL rest ui-"

rc_of nocert
rc=$?
L=$tmp/nocert.log
ok "no client cert: exits 1 (renegotiation cannot be settled)" [ "$rc" = 1 ]
ok "no client cert: TLS 1.2 still seen through a client-cert-requiring server" has "$L" "INFO rest proto-tls1.2: accepted"
ok "no client cert: the UI check is a named SKIP" has "$L" "SKIP rest:ui-headers"
ok "no client cert: the SUMMARY names that SKIP" has "$L" "rest:ui-headers"
ok "no client cert: no UI PASS" lacks "$L" "PASS rest ui-"
ok "no client cert: renegotiation is inconclusive" has "$L" "FAIL rest renegotiation: not shown refused (the client never got to ask: the server's handshake failure alert may only mean the client certificate was missing or refused: no client certificate was given"
ok "no client cert: ... and says what settles it" has "$L" "pass --tls-cert/--tls-key with a client certificate the server accepts): inconclusive"
ok "no client cert: no renegotiation PASS" lacks "$L" "PASS rest renegotiation"
ok "no client cert: no renegotiation SKIP" lacks "$L" "SKIP rest:renegotiation"

rc_of proxyenv
rc=$?
L=$tmp/proxyenv.log
clean_rc "proxy variables" "$rc" "$L"
ok "proxy variables: the UI GET is answered by the server" has "$L" "INFO rest ui-headers: GET /ui/ answered 200"

rc_of skiplegacy
rc=$?
L=$tmp/skiplegacy.log
clean_rc "legacy SKIP (a SKIP is no FAIL)" "$rc" "$L"
ok "legacy SKIP: prints the named SKIP" has "$L" "SKIP proto-legacy: host openssl cannot offer it"
ok "legacy SKIP: TLS 1.0 not counted as PASS" lacks "$L" "proto-tls1.0: refused"
ok "legacy SKIP: TLS 1.1 not counted as PASS" lacks "$L" "proto-tls1.1: refused"
ok "legacy SKIP: the SUMMARY names it" has "$L" "skipped=proto-legacy"

rc_of nocaopts
rc=$?
L=$tmp/nocaopts.log
ok "no -no-CA options: exits 1" [ "$rc" = 1 ]
ok "no -no-CA options: the chain inconclusive" has "$L" "FAIL rest cert-chain: not shown to chain to $c/ca1.pem alone (this host's openssl s_client has no -no-CAfile -no-CApath -no-CAstore, so its default CA certificates are trusted too): inconclusive"
ok "no -no-CA options: no chain PASS" lacks "$L" "PASS rest cert-chain"
ok "no -no-CA options: the other checks still run" has "$L" "PASS rest cert-key: EC 256 bits"
ok "no curl --capath: the UI check inconclusive" has "$L" "FAIL rest ui-headers: not checked (this host's curl cannot confine its trust to $c/ca1.pem: curl exit 4"
ok "no curl --capath: no UI answer read" lacks "$L" "INFO rest ui-headers: GET /ui/ answered"

# mutant <name> <expected FAIL text>
mutant() {
	local n=$1 want=$2 rc
	rc_of "$n"
	rc=$?
	ok "$n: exits 1" [ "$rc" = 1 ]
	ok "$n: SUMMARY FAIL" has "$tmp/$n.log" "SUMMARY tlsposture: FAIL"
	ok "$n: FAIL $want" has "$tmp/$n.log" "FAIL rest $want"
}
if [ -n "${P_CBC:-}" ]; then mutant cbc "cipher-forbidden: the server accepted ECDHE-ECDSA-AES128-SHA256"; else ok "the CBC fake starts" false; fi
if [ -n "${P_EXP:-}" ]; then
	mutant expiring "cert-validity: expires within 30 days"
	ok "expiring: the chain still passes" has "$tmp/expiring.log" "PASS rest cert-chain"
else ok "the expiring fake starts" false; fi
if [ -n "${P_SAN:-}" ]; then
	mutant wrongsan "cert-san: the SAN does not cover 127.0.0.1"
	ok "wrongsan: a CN of 127.0.0.1 does not count" lacks "$tmp/wrongsan.log" "PASS rest cert-san"
else ok "the wrong-SAN fake starts" false; fi
if [ -n "${P_CA2:-}" ]; then
	mutant otherca "cert-chain: the server certificate does not chain"
	ok "otherca: the UI GET trusts --tls-ca alone, not curl's CA directory" has "$tmp/otherca.log" "FAIL rest ui-headers: the certificate on GET /ui/ does not verify against $c/ca1.pem alone (curl exit 60"
	ok "otherca: no UI answer read" lacks "$tmp/otherca.log" "INFO rest ui-headers: GET /ui/ answered"
else ok "the second-CA fake starts" false; fi
if [ -n "$P_RSA" ]; then
	mutant rsa1024 "cert-key: RSA key of 1024 bits"
else
	note "this host's openssl cannot make or serve an RSA-1024 server certificate: the SHA-1 signature case stands in"
	ok "a SHA-1 fake stands in for RSA-1024" [ -n "$P_SHA1" ]
fi
if [ -n "$P_SHA1" ]; then mutant sha1 "cert-signature: signed with ecdsa-with-SHA1"; else note "this host's openssl cannot make or serve a SHA-1 signed certificate"; fi
# RSA-PSS is judged by its parameters, never by the name "rsassaPss" alone
ok "the RSA-PSS certificates are made" [ "$have_pss" = 1 ]
for n in pss256 pss1 pssmgf1 pssbad pssunk chain1 chain2; do
	ok "the $n fake starts" [ -n "${PP[$n]:-}" ]
done
if [ -n "${PP[pss256]:-}" ]; then
	rc_of pss256
	L=$tmp/pss256.log
	ok "pss256: the chain to the RSA CA passes" has "$L" "PASS rest cert-chain: chains to $c/rsaca.pem"
	ok "pss256: RSA-PSS with SHA-256 passes" has "$L" "PASS rest cert-signature: rsassaPss (hash sha256, mask mgf1 with sha256)"
	ok "pss256: no certificate FAIL" lacks "$L" "FAIL rest cert-"
fi
if [ -n "${PP[pss1]:-}" ]; then
	mutant pss1 "cert-signature: signed with rsassaPss (hash sha1, mask mgf1 with sha1)"
	ok "pss1: no signature PASS" lacks "$tmp/pss1.log" "PASS rest cert-signature"
fi
if [ -n "${PP[pssmgf1]:-}" ]; then
	mutant pssmgf1 "cert-signature: signed with rsassaPss (hash sha256, mask mgf1 with sha1)"
	ok "pssmgf1: a SHA-1 MGF1 under a SHA-256 hash gets no PASS" lacks "$tmp/pssmgf1.log" "PASS rest cert-signature"
fi
if [ -n "${PP[pssbad]:-}" ]; then
	mutant pssbad "cert-signature: rsassaPss with PSS parameters openssl cannot decode: inconclusive"
	ok "pssbad: undecodable PSS parameters get no PASS" lacks "$tmp/pssbad.log" "PASS rest cert-signature"
fi
if [ -n "${PP[pssunk]:-}" ]; then
	mutant pssunk "cert-signature: rsassaPss (hash 2.16.840.1.101.3.4.2.127, mask mgf1 with sha256): not a known strong digest: inconclusive"
	ok "pssunk: an unknown PSS hash gets no PASS" lacks "$tmp/pssunk.log" "PASS rest cert-signature"
fi
# the intermediates the server sends are judged too
if [ -n "${PP[chain1]:-}" ]; then
	mutant chain1 "chain-signature: certificate 1 (CN=test int1) signed with rsassaPss (hash sha1, mask mgf1 with sha1)"
	ok "chain1: the leaf itself passes" has "$tmp/chain1.log" "PASS rest cert-signature: ecdsa-with-SHA256"
	ok "chain1: no chain-signature PASS" lacks "$tmp/chain1.log" "PASS rest chain-signature"
fi
if [ -n "${PP[chain2]:-}" ]; then
	rc_of chain2
	L=$tmp/chain2.log
	ok "chain2: the chain passes" has "$L" "PASS rest cert-chain: chains to $c/rsaca.pem"
	ok "chain2: the RSA-PSS SHA-256 intermediate passes" has "$L" "PASS rest chain-signature: certificate 1 (CN=test int2): rsassaPss (hash sha256, mask mgf1 with sha256)"
	ok "chain2: no certificate FAIL" lacks "$L" "FAIL rest cert-"
	ok "chain2: no chain FAIL" lacks "$L" "FAIL rest chain-"
fi
# the curve is the EC key's parameter: explicit parameters name none
ok "the explicit-curve certificate is made and served" [ -n "${PP[explicit]:-}" ]
if [ -n "${PP[explicit]:-}" ]; then
	mutant explicit "cert-key: EC key with no named curve (explicit or unreadable curve parameters)"
	ok "explicit: no key PASS" lacks "$tmp/explicit.log" "PASS rest cert-key"
fi
if [ -n "$P_LEGACY" ]; then
	rc_of legacy
	rc=$?
	if has "$tmp/legacy.log" "SKIP proto-legacy"; then
		note "this host's openssl cannot offer TLS 1.0: the legacy fake is a SKIP"
		ok "legacy fake: the named SKIP" has "$tmp/legacy.log" "SKIP proto-legacy: host openssl cannot offer it"
		ok "legacy fake: no TLS 1.0 PASS" lacks "$tmp/legacy.log" "proto-tls1.0: refused"
	else
		ok "legacy: exits 1" [ "$rc" = 1 ]
		ok "legacy: FAIL rest proto-tls1.0 accepted" has "$tmp/legacy.log" "FAIL rest proto-tls1.0: the server accepted TLS 1.0"
		ok "legacy: FAIL rest proto-tls1.1 accepted" has "$tmp/legacy.log" "FAIL rest proto-tls1.1: the server accepted TLS 1.1"
	fi
else
	note "this host's python/openssl cannot build a TLS 1.0 server: the wrapper-openssl case covers the SKIP"
fi
if [ -n "$P_RENEG" ]; then
	rc_of reneg
	rc=$?
	ok "reneg: exits 1" [ "$rc" = 1 ]
	ok "reneg: FAIL a client-initiated renegotiation succeeded" has "$tmp/reneg.log" "FAIL rest renegotiation: a client-initiated TLS 1.2 renegotiation succeeded"
else
	note "this host cannot build a renegotiating server"
fi
rc_of dead
rc=$?
ok "dead port: exits 1" [ "$rc" = 1 ]
ok "dead port: FAIL reach, never a refused-protocol PASS" has "$tmp/dead.log" "FAIL rest reach: no TLS handshake"
ok "dead port: no PASS line" lacks "$tmp/dead.log" "PASS "

# a reset or a timeout is never a refusal
if [ -n "$P_RESET" ]; then
	rc_of reset
	rc=$?
	L=$tmp/reset.log
	ok "reset probes: exits 1" [ "$rc" = 1 ]
	ok "reset probes: the forbidden suites are inconclusive" has "$L" "FAIL rest cipher-forbidden:"
	ok "reset probes: ... not shown refused" has "$L" "not shown refused, inconclusive"
	ok "reset probes: no cipher-forbidden PASS" lacks "$L" "PASS rest cipher-forbidden"
	ok "reset probes: no refused-protocol PASS" lacks "$L" "proto-tls1.0: refused"
	if ! has "$L" "SKIP proto-legacy"; then
		ok "reset probes: TLS 1.0 inconclusive" has "$L" "FAIL rest proto-tls1.0: not shown refused"
	fi
else
	ok "the reset fake starts" false
fi
rc_of stall
rc=$?
L=$tmp/stall.log
ok "timed-out probes: exits 1" [ "$rc" = 1 ]
# a loaded host may time out other suites too; each only adds to the FAIL
ok "timed-out probes: the stalled suite is inconclusive" \
	grep -Eq '^FAIL rest cipher-forbidden: [1-9][0-9]* suite\(s\) not shown refused, inconclusive: (.* )?ECDHE-ECDSA-AES128-SHA \(no answer within 2s\)' "$L"
ok "timed-out probes: no cipher-forbidden PASS" lacks "$L" "PASS rest cipher-forbidden"
ok "timed-out probes: the certificate still passes" has "$L" "PASS rest cert-chain"
if has "$L" "SKIP proto-legacy"; then
	ok "timed-out probes: no TLS 1.0 PASS" lacks "$L" "proto-tls1.0: refused"
else
	ok "timed-out probes: TLS 1.0 inconclusive" has "$L" "FAIL rest proto-tls1.0: not shown refused (no answer within 2s): inconclusive"
	ok "timed-out probes: TLS 1.1 inconclusive" has "$L" "FAIL rest proto-tls1.1: not shown refused (no answer within 2s): inconclusive"
fi

# a renegotiation request the server never refuses with an alert is not a
# refusal: a stall (stdin closes or the timeout hits) or a reset proves nothing
for n in rnstall rnreset; do
	pv=P_${n^^}
	if [ -n "${!pv}" ]; then
		rc_of "$n"
		rc=$?
		L=$tmp/$n.log
		ok "$n: exits 1" [ "$rc" = 1 ]
		ok "$n: the renegotiation is inconclusive" has "$L" "FAIL rest renegotiation: not shown refused"
		ok "$n: ... and says so" has "$L" "): inconclusive"
		ok "$n: no renegotiation PASS" lacks "$L" "PASS rest renegotiation"
		ok "$n: the certificate still passes" has "$L" "PASS rest cert-chain"
	else
		ok "the $n fake starts" false
	fi
done
# an inconclusive baseline TLS 1.2 probe is never "no TLS 1.2": the
# handshake a cipher probe negotiated is judged instead
for n in b12stall b12reset; do
	pv=P_${n^^}
	if [ -n "${!pv}" ]; then
		rc_of "$n"
		rc=$?
		L=$tmp/$n.log
		ok "$n: exits 1" [ "$rc" = 1 ]
		ok "$n: says a cipher probe stood in" has "$L" "INFO rest TLS 1.2: the baseline probe was inconclusive, a cipher probe negotiated TLS 1.2"
		comp_off "$n (judged on that handshake)" "$L" rest ""
		ok "$n: no 'no TLS 1.2' compression PASS" lacks "$L" "compression: off (no TLS 1.2"
		ok "$n: no TLS 1.2-refused compression PASS" lacks "$L" "compression: off (TLS 1.2 refused"
		ok "$n: FAIL a client-initiated renegotiation succeeded" has "$L" "FAIL rest renegotiation: a client-initiated TLS 1.2 renegotiation succeeded"
		ok "$n: renegotiation was tried" lacks "$L" "renegotiation: not tried"
	else
		ok "the $n fake starts" false
	fi
done
if [ -n "$P_B12NONE" ]; then
	rc_of b12none
	rc=$?
	L=$tmp/b12none.log
	ok "b12none: exits 1" [ "$rc" = 1 ]
	ok "b12none: FAIL compression inconclusive" has "$L" "FAIL rest compression: not shown off (the TLS 1.2 probe: exit"
	ok "b12none: ... and says so" has "$L" "): inconclusive"
	ok "b12none: FAIL renegotiation not tried, inconclusive" has "$L" "FAIL rest renegotiation: not tried (the TLS 1.2 probe:"
	ok "b12none: no compression PASS" lacks "$L" "PASS rest compression"
else
	ok "the b12none fake starts" false
fi
# a TLS 1.2 refusal counts only when a missing or refused client certificate
# cannot explain it: protocol_version, or a client certificate the server
# accepts at TLS 1.3
if [ -n "$P_HF" ]; then
	rc_of hfnocert
	rc=$?
	L=$tmp/hfnocert.log
	ok "hfnocert: exits 1" [ "$rc" = 1 ]
	ok "hfnocert: compression inconclusive" has "$L" "FAIL rest compression: not shown off (the TLS 1.2 probe: the server's handshake failure alert may only mean the client certificate was missing or refused: no client certificate was given (--tls-cert/--tls-key); pass --tls-cert/--tls-key with a client certificate the server accepts): inconclusive"
	ok "hfnocert: renegotiation inconclusive" has "$L" "FAIL rest renegotiation: not tried (the TLS 1.2 probe: the server's handshake failure alert"
	ok "hfnocert: forbidden suites inconclusive" has "$L" "FAIL rest cipher-forbidden:"
	ok "hfnocert: no compression PASS" lacks "$L" "PASS rest compression"
	ok "hfnocert: no cipher-forbidden PASS" lacks "$L" "PASS rest cipher-forbidden"
	rc_of hfbadcert
	rc=$?
	L=$tmp/hfbadcert.log
	ok "hfbadcert: exits 1" [ "$rc" = 1 ]
	ok "hfbadcert: compression inconclusive, the certificate refused at TLS 1.3" has "$L" "FAIL rest compression: not shown off (the TLS 1.2 probe: the server's handshake failure alert may only mean the client certificate was missing or refused: the client certificate is refused at TLS 1.3 (the server's alert: fatal unknown_ca)"
	ok "hfbadcert: no compression PASS" lacks "$L" "PASS rest compression"
	ok "hfbadcert: no cipher-forbidden PASS" lacks "$L" "PASS rest cipher-forbidden"
	rc_of hfcert
	rc=$?
	L=$tmp/hfcert.log
	ok "hfcert: exits 0" [ "$rc" = 0 ]
	ok "hfcert: compression off, TLS 1.2 refused" has "$L" "PASS rest compression: off (TLS 1.2 refused with the server's alert"
	ok "hfcert: forbidden suites refused" has "$L" "PASS rest cipher-forbidden: none of"
	ok "hfcert: no FAIL line" lacks "$L" "FAIL "
else
	ok "the hf fake starts" false
fi
if [ -n "$P_PV" ]; then
	rc_of pvnocert
	rc=$?
	L=$tmp/pvnocert.log
	ok "pvnocert: compression off, TLS 1.2 refused by protocol_version" has "$L" "PASS rest compression: off (TLS 1.2 refused with the server's alert"
	ok "pvnocert: forbidden suites refused" has "$L" "PASS rest cipher-forbidden: none of"
	ok "pvnocert: no compression or cipher FAIL" lacks "$L" "FAIL rest c"
	ok "pvnocert: no renegotiation FAIL" lacks "$L" "FAIL rest renegotiation"
	ok "pvnocert: exits 0" [ "$rc" = 0 ]
else
	ok "the pv fake starts" false
fi
if [ -n "$P_NCRENEG" ]; then
	rc_of ncrenegnocert
	rc=$?
	L=$tmp/ncrenegnocert.log
	ok "ncrenegnocert: exits 1" [ "$rc" = 1 ]
	ok "ncrenegnocert: renegotiation inconclusive" has "$L" "FAIL rest renegotiation: not shown refused (the client never got to ask: the server's handshake failure alert"
	ok "ncrenegnocert: no renegotiation SKIP or PASS" lacks "$L" "rest renegotiation: client-initiated renegotiation refused"
	ok "ncrenegnocert: no renegotiation SKIP" lacks "$L" "SKIP rest:renegotiation"
	# ncrenegcert guards the with-certificate path: the TLS 1.2 probes (tp_hs
	# and the renegotiation probe of tp_tls12_extras) send the client
	# certificate, so a renegotiation the server allows is caught with it. A
	# SKIP where no certificate was given is caught by ncrenegnocert above.
	rc_of ncrenegcert
	rc=$?
	L=$tmp/ncrenegcert.log
	ok "ncrenegcert: exits 1" [ "$rc" = 1 ]
	ok "ncrenegcert: FAIL a client-initiated renegotiation succeeded" has "$L" "FAIL rest renegotiation: a client-initiated TLS 1.2 renegotiation succeeded"
else
	ok "the ncreneg fake starts" false
fi
for p in rest grpc; do
	comp_off good "$tmp/good.log" "$p" " (the server chose none when offered compression)"
done
# compression is judged on a handshake that offers it
if [ -n "$P_COMP" ]; then
	rc_of comp
	rc=$?
	L=$tmp/comp.log
	ok "comp: exits 1" [ "$rc" = 1 ]
	if [ "$HOSTCOMP" = 1 ]; then
		ok "comp: FAIL the server chose compression" has "$L" "FAIL rest compression: the server chose TLS compression (method 1) when the client offered it"
	else
		ok "comp: compression inconclusive, this openssl cannot offer it" has "$L" "FAIL rest $NOCOMP"
	fi
	ok "comp: no compression PASS" lacks "$L" "PASS rest compression"
else
	ok "the compression fake starts" false
fi
rc_of nocomp
rc=$?
L=$tmp/nocomp.log
ok "nocomp: exits 1" [ "$rc" = 1 ]
ok "nocomp: compression inconclusive when this openssl cannot offer it" has "$L" "FAIL rest compression: not shown off (this host's openssl did not offer TLS compression, the ClientHello methods: 0; an openssl with zlib is needed): inconclusive"
ok "nocomp: no compression PASS" lacks "$L" "PASS rest compression"
# a 401 after the TLS 1.3 handshake does not show the client certificate is
# accepted, so TLS 1.2 handshake_failure alerts stay inconclusive
if [ -n "$P_HF401" ]; then
	rc_of hf401
	rc=$?
	L=$tmp/hf401.log
	ok "hf401: exits 1" [ "$rc" = 1 ]
	ok "hf401: compression inconclusive, a 401 is no acceptance" has "$L" "FAIL rest compression: not shown off (the TLS 1.2 probe: the server's handshake failure alert may only mean the client certificate was missing or refused: the client certificate is not shown accepted at TLS 1.3 (no session ticket, and the HTTP answer HTTP/1.1 401 is not a 2xx)"
	ok "hf401: no compression PASS" lacks "$L" "PASS rest compression"
	ok "hf401: no cipher-forbidden PASS" lacks "$L" "PASS rest cipher-forbidden"
else
	ok "the hf401 fake starts" false
fi
# the client certificate probe reads the HTTP answer until the server closes
# the connection or the probe timeout: a late answer is judged as a quick one
if [ -n "$P_HF401S" ]; then
	rc_of hf401slow
	rc=$?
	L=$tmp/hf401slow.log
	ok "hf401slow: exits 1" [ "$rc" = 1 ]
	ok "hf401slow: a 401 3 s late is read and judged as hf401" has "$L" "FAIL rest compression: not shown off (the TLS 1.2 probe: the server's handshake failure alert may only mean the client certificate was missing or refused: the client certificate is not shown accepted at TLS 1.3 (no session ticket, and the HTTP answer HTTP/1.1 401 is not a 2xx)"
	ok "hf401slow: no compression PASS" lacks "$L" "PASS rest compression"
else
	ok "the hf401slow fake starts" false
fi
if [ -n "$P_HFSIL" ]; then
	rc_of hfsilent
	rc=$?
	L=$tmp/hfsilent.log
	ok "hfsilent: exits 1" [ "$rc" = 1 ]
	ok "hfsilent: no HTTP answer by the timeout is inconclusive" has "$L" "FAIL rest compression: not shown off (the TLS 1.2 probe: the server's handshake failure alert may only mean the client certificate was missing or refused: the client certificate is not shown accepted at TLS 1.3 (no session ticket or 2xx HTTP answer: no answer within 5s)"
	ok "hfsilent: no compression PASS" lacks "$L" "PASS rest compression"
	ok "hfsilent: no cipher-forbidden PASS" lacks "$L" "PASS rest cipher-forbidden"
else
	ok "the hfsilent fake starts" false
fi
# a TLS 1.2-only server: the client certificate is proven on TLS 1.2 (a
# session ticket or a 2xx after the handshake), never assumed
if [ -n "$P_T12" ]; then
	rc_of t12cert
	rc=$?
	L=$tmp/t12cert.log
	clean_rc t12cert "$rc" "$L"
	ok "t12cert: TLS 1.3 refused (INFO)" has "$L" "INFO rest proto-tls1.3: refused"
	ok "t12cert: forbidden suites refused" has "$L" "PASS rest cipher-forbidden: none of"
	ok "t12cert: ... on the gRPC port too" has "$L" "PASS grpc cipher-forbidden: none of"
	comp_off "t12cert (judged on TLS 1.2)" "$L" rest " (the server chose none when offered compression)"
	ok "t12cert: renegotiation refused" has "$L" "PASS rest renegotiation: client-initiated renegotiation refused"
	rc_of t12nocert
	rc=$?
	L=$tmp/t12nocert.log
	ok "t12nocert: exits 1" [ "$rc" = 1 ]
	ok "t12nocert: forbidden suites inconclusive" has "$L" "FAIL rest cipher-forbidden: 24 suite(s) not shown refused, inconclusive: ECDHE-ECDSA-AES128-SHA (the server's handshake failure alert may only mean the client certificate was missing or refused: no client certificate was given"
	ok "t12nocert: no cipher-forbidden PASS" lacks "$L" "PASS rest cipher-forbidden"
	rc_of t12badcert
	rc=$?
	L=$tmp/t12badcert.log
	ok "t12badcert: exits 1" [ "$rc" = 1 ]
	ok "t12badcert: the certificate refused at TLS 1.2" has "$L" "the client certificate is refused at TLS 1.2 (the server's alert: fatal unknown_ca)"
	ok "t12badcert: no cipher-forbidden PASS" lacks "$L" "PASS rest cipher-forbidden"
else
	ok "the TLS 1.2-only fake starts" false
fi
if [ -n "$P_T12401" ]; then
	rc_of t12401
	rc=$?
	L=$tmp/t12401.log
	ok "t12401: exits 1" [ "$rc" = 1 ]
	ok "t12401: a 401 on TLS 1.2 is no acceptance" has "$L" "the client certificate is not shown accepted at TLS 1.2 (no session ticket, and the HTTP answer HTTP/1.1 401 is not a 2xx)"
	ok "t12401: no cipher-forbidden PASS" lacks "$L" "PASS rest cipher-forbidden"
else
	ok "the TLS 1.2-only 401 fake starts" false
fi
# a ServerHello that takes the offered version or suite is no refusal, even
# when a handshake_failure follows and the client certificate is proven:
# s_client names the suite of the ServerHello, so the probe counts as accepted
if [ -n "$P_HH" ]; then
	rc_of hellohf
	rc=$?
	L=$tmp/hellohf.log
	ok "hellohf: exits 1" [ "$rc" = 1 ]
	ok "hellohf: the TLS 1.2 baseline still negotiates" has "$L" "INFO rest proto-tls1.2: accepted"
	if has "$L" "SKIP proto-legacy"; then
		note "this host's openssl cannot offer TLS 1.0: the hellohf protocol checks are SKIPs"
	else
		ok "hellohf: TLS 1.0 taken at hello is FAIL" has "$L" "FAIL rest proto-tls1.0: the server accepted TLS 1.0 ("
		ok "hellohf: TLS 1.1 taken at hello is FAIL" has "$L" "FAIL grpc proto-tls1.1: the server accepted TLS 1.1 ("
		ok "hellohf: no TLS 1.0 refusal PASS" lacks "$L" "proto-tls1.0: refused"
	fi
	ok "hellohf: a forbidden suite taken at hello is FAIL" has "$L" "FAIL rest cipher-forbidden: the server accepted ECDHE-ECDSA-AES128-SHA under TLS 1.2"
	ok "hellohf: ... on the gRPC port too" has "$L" "FAIL grpc cipher-forbidden: the server accepted ECDHE-ECDSA-AES128-SHA under TLS 1.2"
	ok "hellohf: no cipher-forbidden PASS" lacks "$L" "PASS rest cipher-forbidden"
	comp_off "hellohf (still judged)" "$L" rest " (the server chose none when offered compression)"
	ok "hellohf: SUMMARY FAIL" has "$L" "SUMMARY tlsposture: FAIL"
else
	ok "the hello-then-handshake-failure fake starts" false
fi
# no TLS 1.3 client certificate result outlives its run
if [ -n "$P_CACHE" ]; then
	ok "cache1: exits 0 (the first server takes the certificate)" [ "$RC_cache1" = 0 ]
	ok "cache1: compression off, TLS 1.2 refused" has "$tmp/cache1.log" "PASS rest compression: off (TLS 1.2 refused with the server's alert"
	if [ -n "$P_CACHE2" ]; then
		rc_of cache2
		rc=$?
		L=$tmp/cache2.log
		ok "cache2: exits 1 (the second server is judged, not the first's cached result)" [ "$rc" = 1 ]
		ok "cache2: compression inconclusive" has "$L" "FAIL rest compression: not shown off (the TLS 1.2 probe: the server's handshake failure alert may only mean the client certificate was missing or refused: the client certificate is not shown accepted at TLS 1.3"
		ok "cache2: no compression PASS" lacks "$L" "PASS rest compression"
	else
		ok "the second cache fake starts on the same port" false
	fi
else
	ok "the cache fake starts" false
fi
ok "good: the refusal names the server's alert" has "$tmp/good.log" "PASS rest renegotiation: client-initiated renegotiation refused (the server's alert: warning no_renegotiation)"

took=$(($(date +%s) - start))
note "the runs took ${took}s"
# no wall-clock limit (a loaded host stretches any run): every network probe
# is bounded by the probe timeout instead, so no run can hang on a server
# (code lines only: no '#' before the call)
probes=$(grep -cE '^[^#]*s_client -connect' "$tp")
bounded=$(grep -cE '^[^#]*timeout "[$]hs_timeout" "[$]ossl" s_client -connect' "$tp")
ok "tlsposture.sh has its s_client probes ($probes)" [ "$probes" -ge 3 ]
ok "every s_client probe is bounded by the probe timeout ($bounded of $probes)" [ "$bounded" = "$probes" ]
curls=$(grep -cE '^[^#]*(^|[[:space:](])curl -' "$tp")
cbounded=$(grep -cE '^[^#]*(^|[[:space:](])curl -q -sS --max-time "[$]hs_timeout"' "$tp")
ok "tlsposture.sh has its curl call ($curls)" [ "$curls" -ge 1 ]
ok "every curl call is bounded by the probe timeout ($cbounded of $curls)" [ "$cbounded" = "$curls" ]

if [ "$FAILS" -ne 0 ]; then
	for n in "${RUNS[@]}"; do
		echo "--- $n"
		cat "$tmp/$n.log"
	done
	echo "xkms_burnin_tls_test: $FAILS failure(s)"
	exit 1
fi
echo "xkms_burnin_tls_test: all passed"

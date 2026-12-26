#!/usr/bin/env bash
# (a) Functional sweep: every xkmsd operation xkmsctl documents for keys and
# certificates, each result checked, including the refusals that must refuse.
# shellcheck disable=SC1091,SC2034
set -uo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
. "$here/lib.sh"

usage() {
	cat <<'EOF'
usage: functional.sh [options] [<board ssh target>]

Run once through create, list, get, sign, verify, encrypt, decrypt, rotate,
copy, export and delete for keys, and generate-ca, issue, save, exists, get,
list and delete for certificates, plus the read-only status calls. Wrong
signatures and tampered ciphertext must be refused. Every key and certificate
it makes on the server is deleted at the end, and the private keys in the work
directory too. An object whose creation the server did not confirm is left
there. A last line names what is left or could not be deleted on the server.
The clean-up ends within a minute, also when the server is dead. The board
target is not needed. It does not start when the work directory already holds
ca.key, s.key, c.key, exported.bin or refused.bin, which it would delete, or
ca.crt, s.crt or c.crt, which it would replace, or when the prefix is in use on
the server. The certificates stay there, so each run needs its own directory.

  --prefix <id>   key id prefix (default bi-func-<pid>), not in use on the server
EOF
	bi_common_usage
}

pfx="bi-func-$$"
while [ $# -gt 0 ]; do
	case $1 in
	-h | --help) usage; exit 0 ;;
	--prefix) pfx=${2:?}; shift 2 ;;
	*)
		bi_common_opt "$@"
		[ "$BI_N" -gt 0 ] || bi_die "unknown option $1"
		shift "$BI_N"
		;;
	esac
done

if [ "$BI_DRY" = 1 ]; then
	bi_plan "keys: generate ecdsa P-256/P-384, ed25519, rsa-2048 and aes-256-gcm under $pfx-*"
	bi_plan "keys: list, get, sign and verify (plus a wrong-data verify that must fail), encrypt and decrypt (plus a tampered tag that must fail), encrypt-asym, rotate, copy, export, delete"
	bi_plan "certs: generate-ca, issue server and client, save, exists, get, list, delete"
	bi_plan "read-only: algorithms, backends, status, ca bundle, ca crl"
	bi_plan "no board access; deletes every key and certificate it made; an object whose creation the server did not confirm is left there"
	exit 0
fi

bi_need ctl work
# the script's own output: a signal can start the clean-up inside a check, whose
# output goes to a file
exec 4>&2
exec 3>&1
# in a subshell: a trap can run while a redirection of C itself is in force
C() { (exec 3>&- 4>&-; bi_ctl "$@"); }
made=() # "key <id>" or "cert <id>": each create that was tried, in order
declare -A acked=() deleted=() # by the same names: the create, the delete had an answer
# the private keys this script makes in the work directory, by name
keys=("$BI_WORK/ca.key" "$BI_WORK/s.key" "$BI_WORK/c.key"
	"$BI_WORK/exported.bin" "$BI_WORK/refused.bin")
rm_keys() { rm -f "${keys[@]}"; }
# the certificates it writes there; they are kept, so they are not in keys
certs=("$BI_WORK/ca.crt" "$BI_WORK/s.crt" "$BI_WORK/c.crt")
# before the trap below: a file that is already there is the caller's
for k in "${keys[@]}"; do
	if [ -e "$k" ] || [ -L "$k" ]; then
		bi_die "$k already exists, and this script would delete it: use another work directory or delete the file"
	fi
done
for k in "${certs[@]}"; do
	if [ -e "$k" ] || [ -L "$k" ]; then
		bi_die "$k already exists, and this script would replace it: use another work directory or move the file"
	fi
done
contains() { case $1 in *"$2"*) return 0 ;; *) return 1 ;; esac; }
# absent <kind> <id>: 0 the server says it does not exist, 3 it says it exists,
# 2 no answer in time, 1 anything else; the answer is in said. A file takes it:
# a pipe could stay open after a KILL.
absent() {
	local f verb=get rc out
	[ "$1" = key ] || verb=exists
	f=$(mktemp "$BI_WORK/.cleanup.XXXXXX" 2>/dev/null) && [ -n "$f" ] || {
		said="cannot make a file in $BI_WORK"
		return 1
	}
	C "$1" "$verb" "$2" >"$f" 2>&1
	rc=$?
	said=$(cat "$f" 2>/dev/null)
	rm -f "${f:?}"
	case $rc in 124 | 137) return 2 ;; esac
	if [ "$1" = cert ]; then
		[ "$rc" = 0 ] || return 1
		! bi_other_name "$said" "$2" || return 1
		out=${said//"$2"/} # the name can hold any of the words below
		! contains "$out" "does not exist" || return 0
		! contains "$out" "exists" || return 3
		return 1
	fi
	bi_key_answer "$rc" "$said" "$2"
}
cleanup() {
	local e kind id name rc t0=$SECONDS late="" left="" unsure="" unmade="" untried="" line
	trap '' INT TERM HUP PIPE # a second Ctrl-C or a closed output does not stop it
	BI_CTL_KILL=5             # the clients ignore TERM too, so a timeout must KILL
	rm_keys                   # first: each call below can take BI_CTL_TIMEOUT seconds
	# at most 10 each, as no signal ends this; 0 would be no limit at all
	[ "${BI_CTL_TIMEOUT:-60}" -gt 0 ] && [ "${BI_CTL_TIMEOUT:-60}" -le 10 ] || BI_CTL_TIMEOUT=10
	for e in "${made[@]}"; do
		[ -z "${deleted["$e"]:-}" ] || continue
		kind=${e%% *} id=${e#* }
		name="$kind $id"
		[ "$kind" = key ] || name="certificate $id"
		# no more calls after one that timed out, or after 30 seconds in all
		if [ -n "$late" ] || [ $((SECONDS - t0)) -ge 30 ]; then
			[ -n "${acked["$e"]:-}" ] || name="$name (create not confirmed)"
			untried="$untried, $name"
			continue
		fi
		# it can be another client's: ask, never delete
		if [ -z "${acked["$e"]:-}" ]; then
			absent "$kind" "$id"
			rc=$?
			[ "$rc" != 2 ] || late=1
			[ "$rc" = 0 ] || unmade="$unmade, $name"
			continue
		fi
		C "$kind" delete "$id" >/dev/null 2>&1
		rc=$?
		case $rc in
		0) continue ;;
		124 | 137) late=1 ;;
		*)
			absent "$kind" "$id"
			case $? in
			0) continue ;;
			2) late=1 ;;
			3) left="$left, $name"; continue ;;
			esac
			;;
		esac
		unsure="$unsure, $name"
	done
	[ -n "$left$unsure$unmade$untried" ] || return 0
	line="${left:+; not deleted on the server: ${left#, }}${unsure:+; delete not confirmed: ${unsure#, }}${unmade:+; create not confirmed, not deleted: ${unmade#, }}${untried:+; not tried: ${untried#, }}"
	line="clean-up:${line#;}"
	# stderr when the output is closed
	{ echo "$line" >&3 || echo "$line" >&4; } 2>/dev/null
}
trap 'exit 130' INT TERM HUP
# every name this script makes on the server: one that is there is not its own
for e in "key p256" "key p384" "key ed" "key rsa" "key aes" "key rsae" "key rot" \
	"key src" "key copy" "key exp" "cert cert" "cert cert2"; do
	id=$pfx-${e#* }
	absent "${e%% *}" "$id"
	case $? in
	0) ;;
	3) bi_die "${e%% *} $id already exists on the server: the prefix $pfx is in use, give another --prefix" ;;
	*) bi_die "cannot tell if ${e%% *} $id is on the server, so nothing is made: ${said:-no answer}" ;;
	esac
done
trap cleanup EXIT

gen() { made+=("key $1"); C key generate "$@" >/dev/null && acked["key $1"]=1; }
save() { made+=("cert $1"); C cert save "$@" && acked["cert $1"]=1; }
mine() { # mine <kind> <id>: the server confirmed that this run made it
	[ -z "${acked["$1 $2"]:-}" ] || return 0
	echo "the creation of $1 $2 was not confirmed, so it is left as it is"
	return 1
}

t_generate() {
	gen "$pfx-p256" --key-algorithm ecdsa --curve P-256 --key-type signing &&
		gen "$pfx-p384" --key-algorithm ecdsa --curve P-384 --key-type signing &&
		gen "$pfx-ed" --key-algorithm ed25519 --key-type signing &&
		gen "$pfx-rsa" --key-algorithm rsa --key-size 2048 --key-type signing &&
		gen "$pfx-aes" --key-type symmetric --algorithm aes-256-gcm --key-size 256
}
t_list() { local o; o=$(C key list) && contains "$o" "$pfx-p256" && contains "$o" "$pfx-aes"; }
t_get() { local o; o=$(C key get "$pfx-p256") && contains "$o" "$pfx-p256"; }
no_key() { # no_key <id>: the server says that the key does not exist
	absent key "$1" && return 0
	echo "${said:-no answer in time}"
	return 1
}
t_get_missing() { no_key "$pfx-nonexistent"; }
# refused <key id> <command...>: the server refuses this call. No answer in
# time or a text about the connection is no refusal. The output of an accepted
# call is never printed: it can be a plaintext.
refused() {
	local id=$1 out rc
	shift
	out=$(C "$@" 2>&1)
	rc=$?
	case $rc in
	0) echo "the call was accepted (exit 0)"; return 1 ;;
	124 | 137) echo "no answer in time (exit $rc)"; return 1 ;;
	esac
	bi_no_answer "$rc" "${out//"$id"/}" || return 0
	echo "${out:-no answer} (exit $rc)"
	return 1
}
t_signverify() { # <key>
	local j sig
	j=$(C -o json key sign "$1" "payload-$1") || return 1
	sig=$(bi_jget "$j" signature) && [ -n "$sig" ] || return 1
	C key verify "$1" "payload-$1" "$sig" >/dev/null || return 1
	refused "$1" key verify "$1" "other-payload" "$sig"
}
t_aes() {
	local j ct n tag out
	j=$(C -o json key encrypt "$pfx-aes" "secret-text") || return 1
	ct=$(bi_jget "$j" ciphertext) n=$(bi_jget "$j" nonce) tag=$(bi_jget "$j" tag)
	out=$(C key decrypt "$pfx-aes" "$ct" --nonce "$n" --tag "$tag") && bi_plain_is "$out" "secret-text" || return 1
	# a tag with one byte changed must not decrypt
	local bad=A${tag:1}
	[ "$bad" != "$tag" ] || bad=B${tag:1}
	refused "$pfx-aes" key decrypt "$pfx-aes" "$ct" --nonce "$n" --tag "$bad"
}
t_rsa_asym() {
	gen "$pfx-rsae" --key-algorithm rsa --key-size 2048 --key-type encryption || return 1
	local j ct out
	j=$(C -o json key encrypt-asym "$pfx-rsae" "asym-text" 2>&1) || { echo "$j"; return 1; }
	ct=$(bi_jget "$j" ciphertext)
	# the output must be exactly the plaintext or its base64; other bytes FAIL
	if out=$(C key decrypt "$pfx-rsae" "$ct" 2>/dev/null); then
		bi_plain_is "$out" "asym-text" && return 0
		echo "decrypt returned other bytes than the plaintext"
		return 1
	fi
	out=$(C key decrypt "$pfx-rsae" "$ct" 2>&1)
	# a server whose policy refuses the PKCS#1 v1.5 fallback of decrypt is a skip, not a failure
	case $out in *"Set padding"*) echo "skipped: $out"; return 0 ;; esac
	echo "$out"
	return 1
}
t_rotate() { mine key "$pfx-aes" && C key rotate "$pfx-aes"; }
t_rotate_old_decrypts() { # a ciphertext made before a rotation still decrypts after it
	gen "$pfx-rot" --key-type symmetric --algorithm aes-256-gcm --key-size 256 || return 1
	local j ct n tag out
	j=$(C -o json key encrypt "$pfx-rot" "before-rotate") || return 1
	ct=$(bi_jget "$j" ciphertext) n=$(bi_jget "$j" nonce) tag=$(bi_jget "$j" tag)
	C key rotate "$pfx-rot" || return 1
	out=$(C key decrypt "$pfx-rot" "$ct" --nonce "$n" --tag "$tag") && bi_plain_is "$out" "before-rotate"
}
t_copy() { # copy needs an exportable source
	gen "$pfx-src" --key-type symmetric --algorithm aes-256-gcm --key-size 256 --exportable || return 1
	made+=("key $pfx-copy")
	C key copy "$pfx-src" "$pfx-copy" && acked["key $pfx-copy"]=1 && C key get "$pfx-copy" >/dev/null
}
t_export() {
	gen "$pfx-exp" --key-type symmetric --algorithm aes-256-gcm --key-size 256 --exportable || return 1
	C key export "$pfx-exp" "$BI_WORK/exported.bin" && [ -s "$BI_WORK/exported.bin" ]
}
export_refused() { # export_refused <key id> <text>...: refused with one of these texts
	local id=$1 out rc t
	shift
	out=$(C key export "$id" "$BI_WORK/refused.bin" 2>&1)
	rc=$?
	if [ -e "$BI_WORK/refused.bin" ] || [ -L "$BI_WORK/refused.bin" ]; then
		echo "the export left a file (exit $rc): $id"
		return 1
	fi
	case $rc in
	0) echo "the export was accepted (exit 0): $id"; return 1 ;;
	124 | 137) echo "${out:-no answer in time}: $id"; return 1 ;;
	esac
	# only the server's own refusals: xkmsctl puts "failed to export" before
	# every error, a lost connection too
	for t; do
		! contains "${out//"$id"/}" "$t" || return 0
	done
	echo "${out:-no answer}: $id"
	return 1
}
# an asymmetric key is refused with or without the flag, so only the symmetric
# key, made without --exportable, shows that the flag counts
t_export_refused() {
	export_refused "$pfx-p256" "not exportable" "export not allowed for asymmetric keys" &&
		mine key "$pfx-aes" && export_refused "$pfx-aes" "not exportable"
}
t_delete() { mine key "$pfx-ed" && C key delete "$pfx-ed" >/dev/null && no_key "$pfx-ed" && deleted["key $pfx-ed"]=1; }

t_cert_ca() { C cert generate-ca --cn "$pfx-ca" --output "$BI_WORK/ca.crt" --key-output "$BI_WORK/ca.key" && [ -s "$BI_WORK/ca.crt" ]; }
t_cert_issue() {
	C cert issue --ca-cert "$BI_WORK/ca.crt" --ca-key "$BI_WORK/ca.key" --cn "$pfx.server.test" --type server --output "$BI_WORK/s.crt" --key-output "$BI_WORK/s.key" &&
		C cert issue --ca-cert "$BI_WORK/ca.crt" --ca-key "$BI_WORK/ca.key" --cn "$pfx-client" --type client --output "$BI_WORK/c.crt" --key-output "$BI_WORK/c.key" &&
		[ -s "$BI_WORK/s.crt" ] && [ -s "$BI_WORK/c.crt" ]
}
t_cert_save() { save "$pfx-cert" "$BI_WORK/s.crt" && save "$pfx-cert2" "$BI_WORK/c.crt"; }
t_cert_exists() { local o; o=$(C cert exists "$pfx-cert") && contains "$o" "exists" && ! contains "$o" "does not exist"; }
t_cert_get() {
	local o
	o=$(C cert get "$pfx-cert") || return 1
	[ "$(printf '%s' "$o" | bi_sha)" = "$(printf '%s' "$(cat "$BI_WORK/s.crt")" | bi_sha)" ]
}
t_cert_list() { local o; o=$(C cert list) && contains "${o//"$pfx-cert2"/}" "$pfx-cert"; }
t_cert_delete() { local o; mine cert "$pfx-cert" && C cert delete "$pfx-cert" >/dev/null && o=$(C cert exists "$pfx-cert") && contains "$o" "does not exist" && deleted["cert $pfx-cert"]=1; }

# optional server features: a server that says it is not configured is a SKIP,
# anything else must succeed. A failed TLS handshake can say "not supported" too.
t_optional() {
	local o rc
	o=$("$@" 2>&1)
	rc=$?
	[ "$rc" != 0 ] || return 0
	if ! bi_no_answer "$rc" "$o"; then
		case $o in *"not configured"* | *"not enabled"* | *"not supported"*) echo "skipped: $o"; return 0 ;; esac
	fi
	echo "${o:-no answer} (exit $rc)"
	return 1
}

bi_check "key generate (ecdsa P-256/P-384, ed25519, rsa, aes-256-gcm)" t_generate
bi_check "key list names the new keys" t_list
bi_check "key get" t_get
bi_check "key get of a missing key fails" t_get_missing
for k in p256 p384 ed rsa; do bi_check "sign, verify and refuse a wrong payload: $k" t_signverify "$pfx-$k"; done
bi_check "aes encrypt, decrypt and refuse a bad tag" t_aes
bi_check "rsa encrypt-asym and decrypt" t_rsa_asym
bi_check "key rotate" t_rotate
bi_check "ciphertext from before a rotation still decrypts" t_rotate_old_decrypts
bi_check "key copy" t_copy
bi_check "key export of an exportable key" t_export
bi_check "key export of a non-exportable key is refused" t_export_refused
bi_check "key delete, then get fails" t_delete
bi_check "cert generate-ca" t_cert_ca
bi_check "cert issue server and client" t_cert_issue
bi_check "cert save" t_cert_save
bi_check "cert exists" t_cert_exists
bi_check "cert get returns what was saved" t_cert_get
bi_check "cert list" t_cert_list
bi_check "cert delete" t_cert_delete
bi_check "algorithms" t_optional C algorithms
bi_check "backends list" t_optional C backends list
bi_check "status" t_optional C status
bi_check "ca bundle" t_optional C ca bundle
bi_check "ca crl" t_optional C ca crl

rm_keys
echo "work dir (test certificates, no key material): $BI_WORK"
bi_summary functional

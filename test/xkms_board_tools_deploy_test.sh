#!/usr/bin/env bash
# Tests of scripts/xkms/xkmsd-deploy.sh against the fake board of
# test/xkms_board_tools_lib.sh: usage, the success path, --unseal-file, the
# board CA, the sealed window, real TLS, the listeners and the transfers.
# shellcheck source=test/xkms_board_tools_lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/xkms_board_tools_lib.sh"

# --- usage and dry-run -------------------------------------------------------
D "$tmp/u.log" --help
ok "deploy --help exits 0" [ "$RC" = 0 ]
ok "deploy --help names --rollback" out_has "$tmp/u.log" "--rollback"
ok "deploy --help: a failure or an interruption from the install on restores" out_has "$tmp/u.log" "from the install on restores the backup and restarts xkmsd"
ok "deploy --help: an earlier one installs nothing" out_has "$tmp/u.log" "one installs nothing, and starts xkmsd again if it was stopped"
ok "deploy --help: not every failure restores the backup" out_lacks "$tmp/u.log" "on any failure restore the backup"
ok "deploy --help: the exit statuses of an interruption" out_has "$tmp/u.log" "after an interruption 129 (HUP),
130 (INT, Ctrl-C) or 143 (TERM)"
ok "deploy --help: what cannot be caught" out_has "$tmp/u.log" "KILL, a lost network or a power cut cannot be caught"
ok "deploy --help: XKMS_KEEP sets how many backups are kept" out_has "$tmp/u.log" "The newest XKMS_KEEP backups are kept, 5 by default."
ok "deploy --help: XKMS_UI_HOST applies to every listener" out_has "$tmp/u.log" "XKMS_UI_HOST replaces the address the probes use, whatever address the daemon"
ok "deploy --help: XKMS_UI_HOST is not for a wildcard listener only" out_lacks "$tmp/u.log" "a wildcard address"
: >"$FAKE_SSH_LOG"
XKMS_STAMP=20260101T000000Z D "$tmp/dry.log" --dry-run board.invalid "$tmp/b-new"
ok "deploy --dry-run exits 0" [ "$RC" = 0 ]
ok "deploy --dry-run prints a plan" out_has "$tmp/dry.log" "plan:"
ok "deploy --dry-run never calls ssh" [ ! -s "$FAKE_SSH_LOG" ]
ok "deploy --dry-run: what /ui/ must answer for each kind of build" out_has "$tmp/dry.log" "/ui/ must answer 200 with a <title> for a build with the console, or 404 for a headless one (ui: none in the manifest; asked with the admin client certificate); while the barrier is sealed 503 passes and the console is not checked"
D "$tmp/dry-rb.log" --dry-run --rollback 20260101T000000Z board.invalid
ok "--rollback --dry-run: /ui/ is printed, not judged" out_has "$tmp/dry-rb.log" "/ui/ of the restored build is printed, not judged"
ok "deploy --help: a headless build must answer 404" out_has "$tmp/u.log" "for a build with the console, or 404 for a headless one"
ok "deploy --help: a sealed barrier leaves the console unchecked" out_has "$tmp/u.log" "While the barrier is sealed 503 passes too, for both kinds,"
D "$tmp/bad.log" onlyone
ok "deploy with one argument is a usage error" [ "$RC" = 2 ]
U() { # U <name> <message> <args...>: a usage error, exit 2 with the message and no ssh call
	local name=$1 msg=$2
	shift 2
	: >"$FAKE_SSH_LOG"
	D "$tmp/usage.log" "$@"
	ok "$name: exit 2" [ "$RC" = 2 ]
	ok "$name: says why" out_has "$tmp/usage.log" "xkmsd-deploy: $msg (see --help)"
	ok "$name: contacts nothing" [ ! -s "$FAKE_SSH_LOG" ]
}
st=20260101T000000Z
U "--unseal-file without a value" "--unseal-file needs a file" board.invalid "$tmp/b-new" --unseal-file
U "--rollback without a value" "--rollback needs a stamp" board.invalid --rollback
U "an empty --unseal-file" "--unseal-file needs a file" --unseal-file "" board.invalid "$tmp/b-new"
U "an empty --rollback with the target" "--rollback needs a stamp" --rollback "" board.invalid
U "an empty --rollback with the target and a build dir" "--rollback needs a stamp" --rollback "" board.invalid "$tmp/b-new"
U "an unknown option" "unknown option --nosuch" --nosuch board.invalid "$tmp/b-new"
U "--unseal-only with --rollback" "--unseal-only and --barrier-status refuse --rollback" --unseal-only --rollback "$st" board.invalid
U "--barrier-status with --rollback" "--unseal-only and --barrier-status refuse --rollback" --barrier-status --rollback "$st" board.invalid
U "--unseal-only without --unseal-file" "--unseal-only needs --unseal-file" --unseal-only board.invalid
U "--barrier-status with a build dir" "--unseal-only and --barrier-status take the ssh target only, no build dir" --barrier-status board.invalid "$tmp/b-new"
U "an ssh target with a space" "bad ssh target" "board invalid" "$tmp/b-new"
U "a bad --rollback stamp" "bad stamp" --rollback ../etc board.invalid
XKMS_STAMP=today U "a bad XKMS_STAMP" "stamp must look like 20261124T120000Z" board.invalid "$tmp/b-new"
XKMS_KEEP=5x U "a non-numeric XKMS_KEEP" "numeric option expected, got '5x'" board.invalid "$tmp/b-new"
XKMS_HEALTH_WAIT=5x U "a non-numeric XKMS_HEALTH_WAIT" "numeric option expected, got '5x'" board.invalid "$tmp/b-new"
XKMS_SETTLE=5x U "a non-numeric XKMS_SETTLE" "numeric option expected, got '5x'" board.invalid "$tmp/b-new"
XKMS_MIN_FREE_KB=5x U "a non-numeric XKMS_MIN_FREE_KB" "numeric option expected, got '5x'" board.invalid "$tmp/b-new"
XKMS_UI_HOST='a/b' U "a bad XKMS_UI_HOST" "bad XKMS_UI_HOST" board.invalid "$tmp/b-new"
for v in abc 0 08443 65536 70000 18446744073709560059; do
	XKMS_PORT=$v U "XKMS_PORT=$v" "XKMS_PORT must be a port, 1 to 65535" board.invalid "$tmp/b-new"
done
for v in "" 65535; do
	XKMS_PORT=$v D "$tmp/port.log" --dry-run board.invalid "$tmp/b-new"
	ok "XKMS_PORT='$v': accepted" [ "$RC" = 0 ]
	ok "XKMS_PORT='$v': the plan names port ${v:-8443}" out_has "$tmp/port.log" "REST listener: port ${v:-8443} (XKMS_PORT)"
done

# --- success path ------------------------------------------------------------
R=$tmp/boardA
mkboard "$R"
export XKMS_FAKE_ROOT=$R
snap "$R" "$tmp/snapA"
XKMS_STAMP=20260101T000001Z D "$tmp/ok.log" board.invalid "$tmp/b-new"
ok "success: exit 0" [ "$RC" = 0 ]
ok "success: new binary installed" cmp -s "$tmp/b-new/xkmsd" "$R/usr/local/bin/xkmsd"
ok "success: unit active" [ "$(cat "$R/run/state")" = active ]
ok "success: backup has a SHA256SUMS list" [ -s "$R/var/backups/xkms/20260101T000001Z/SHA256SUMS" ]
ok "success: backup holds the old binary byte for byte" cmp -s "$R/var/backups/xkms/20260101T000001Z/xkmsd" "$tmp/snapA/xkmsd"
ok "success: backup holds the old data" diff -r "$R/var/backups/xkms/20260101T000001Z/var-lib-xkms" "$tmp/snapA/var-lib-xkms"
ok "success: no staged binary left" [ ! -e "$R/usr/local/bin/.xkmsd.new" ]
ok "success: secrets are not printed" out_lacks "$tmp/ok.log" SECRETMATERIAL
ok "success: backup dir is private" [ "$(stat -c %a "$R/var/backups/xkms")" = 700 ]
ok "success: a sealed barrier is reported, not a failure" out_has "$tmp/ok.log" "health: barrier sealed; unseal with --unseal-file or the UI"
ok "success: /ui/ is probed and serves the console" out_has "$tmp/ok.log" "health: /ui/ serves the console"
ok "success: the probes use the listener address, not loopback" out_lacks "$R/run/curl.argv" "127.0.0.1"
ok "success: the status probe carries the admin client cert" out_has "$R/run/curl.argv" "--cert $R/var/lib/xkms/storage/admin-cert.pem --key $R/var/lib/xkms/storage/admin-key.pem https://"
# shellcheck disable=SC2016 # $1.. are bash -c positional args, expanded by the inner shell
ok "success: every HTTPS call checks the server against the board's certificate" bash -c '[ -s "$1" ] && [ "$(grep -c "https://" "$1")" = "$(grep -c -- "--cacert $2/var/lib/xkms/storage/unified-tls/ca-bundle.pem " "$1")" ]' _ "$R/run/curl.argv" "$R"
# shellcheck disable=SC2016 # $1.. are bash -c positional args, expanded by the inner shell
ok "success: no HTTPS call is made with -k or --insecure" bash -c '! grep -qE -- "(^| )(-k|--insecure|-[a-zA-Z]*k[a-zA-Z]*)( |$)" "$1"' _ "$R/run/curl.argv"
ok "success: the fake curl refused nothing" [ ! -e "$R/run/curl.refused" ]

# --- --unseal-file: the passphrase reaches the board only on the ssh stdin -------
pp="pp-$RANDOM$RANDOM-$$-\"q\\"
ppb=$(printf '%s' "$pp" | base64 -w0)
pf=$tmp/unseal.pp
printf '%s\n' "$pp" >"$pf"
chmod 600 "$pf"
R=$tmp/board-unseal
mkboard "$R"
export XKMS_FAKE_ROOT=$R
printf '%s' "$pp" >"$R/run/pass"
: >"$FAKE_SSH_LOG"
XKMS_STAMP=20260101T000020Z D "$tmp/unseal.log" --unseal-file "$pf" board.invalid "$tmp/b-new"
ok "unseal: deploy exits 0" [ "$RC" = 0 ]
ok "unseal: the barrier opens" out_has "$tmp/unseal.log" "unseal: barrier unsealed"
ok "unseal: health sees it unsealed" out_has "$tmp/unseal.log" "health: barrier unsealed"
ok "unseal: the body is {\"secret\":<base64>}" [ "$(cat "$R/run/unseal.body")" = "{\"secret\":\"$ppb\"}" ]
ok "unseal: the unseal POST carries the admin client cert" out_has "$R/run/curl.argv" "--cert $R/var/lib/xkms/storage/admin-cert.pem --key $R/var/lib/xkms/storage/admin-key.pem -o /dev/null"
ok "unseal: the passphrase is in no curl argv" out_lacks "$R/run/curl.argv" "$pp"
ok "unseal: nor its base64" out_lacks "$R/run/curl.argv" "$ppb"
ok "unseal: the passphrase is in no ssh argv" out_lacks "$FAKE_SSH_LOG" "$pp"
ok "unseal: nor in the output" out_lacks "$tmp/unseal.log" "$pp"
# shellcheck disable=SC2016 # $1/$2 are bash -c positional args, expanded by the inner shell
ok "unseal: no copy of the passphrase is left on the board" bash -c '! grep -rqF -- "$1" "$2/usr" "$2/etc" "$2/var" "$2/tmp" 2>/dev/null' _ "$pp" "$R"
R=$tmp/board-unseal-bad
mkboard "$R"
export XKMS_FAKE_ROOT=$R
snap "$R" "$tmp/snapU"
printf '%s' "other-$RANDOM" >"$R/run/pass"
XKMS_HEALTH_WAIT=2 XKMS_STAMP=20260101T000021Z D "$tmp/unseal-bad.log" --unseal-file "$pf" board.invalid "$tmp/b-new"
ok "unseal failure: exits nonzero" [ "$RC" = 1 ]
ok "unseal failure: says so with the http code" out_has "$tmp/unseal-bad.log" "unseal: failed (400)"
ok "unseal failure: rolls back like any failed check" out_has "$tmp/unseal-bad.log" "FAILED: unseal failed; restoring backup"
ok "unseal failure: old binary, config and data restored byte for byte" restored "$R" "$tmp/snapU"
ok "unseal failure: the old build runs again" [ "$(cat "$R/run/state")" = active ]

# --- no board CA bundle: the passphrase is never sent, and the deploy rolls back
R=$tmp/board-unseal-noca
mkboard "$R"
export XKMS_FAKE_ROOT=$R
rm -f "$R/var/lib/xkms/storage/unified-tls/ca-bundle.pem"
snap "$R" "$tmp/snapN"
printf '%s' "$pp" >"$R/run/pass"
XKMS_HEALTH_WAIT=2 XKMS_STAMP=20260101T000022Z D "$tmp/unseal-noca.log" --unseal-file "$pf" board.invalid "$tmp/b-new"
ok "unseal without the board certificate: exits nonzero" [ "$RC" = 1 ]
ok "unseal without the board certificate: says the passphrase was not sent" out_has "$tmp/unseal-noca.log" "no board CA bundle at /var/lib/xkms/storage/unified-tls/ca-bundle.pem; the passphrase was not sent"
ok "unseal without the board certificate: names the missing bootstrap certificate too" out_has "$tmp/unseal-noca.log" "unseal: failed (no bootstrap certificate at /var/lib/xkms/storage/unified-tls/cert.pem and no board CA bundle"
# shellcheck disable=SC2016 # $1.. are bash -c positional args, expanded by the inner shell
ok "unseal without the board certificate: no unseal request is made" bash -c '[ ! -e "$1/run/unseal.body" ] && ! grep -qs "/v1/barrier/unseal" "$1/run/curl.argv"' _ "$R"
# shellcheck disable=SC2016 # $1.. are bash -c positional args, expanded by the inner shell
ok "unseal without the board certificate: the passphrase is nowhere in the curl argv or output" bash -c '! grep -qsF -- "$1" "$2/run/curl.argv" "$3"' _ "$pp" "$R" "$tmp/unseal-noca.log"
ok "unseal without the board certificate: rolls back" out_has "$tmp/unseal-noca.log" "FAILED: unseal failed; restoring backup"
ok "unseal without the board certificate: old binary, config and data restored byte for byte" restored "$R" "$tmp/snapN"
ok "unseal without the board certificate: the barrier stays sealed" [ ! -e "$R/run/unsealed" ]

# --- the fake curl trusts only the server's CA, unified-tls/ca-bundle.pem. The
# self-signed bootstrap unified-tls/cert.pem and the client-CA root
# storage/ca-bundle.pem do not verify the served chain on the real board.
R=$tmp/board-cafiles
mkboard "$R"
for f in unified-tls/cert.pem ca-bundle.pem; do
	cp "$R/var/lib/xkms/storage/unified-tls/ca-bundle.pem" "$R/var/lib/xkms/storage/$f"
done
: >"$R/run/curl.argv"
for f in unified-tls/cert.pem ca-bundle.pem; do
	rc=0; XKMS_FAKE_ROOT=$R "$fakebin/curl" -s --cacert "$R/var/lib/xkms/storage/$f" -w '%{http_code}' https://192.0.2.10:8443/ui/ >/dev/null 2>&1 || rc=$?
	ok "fake curl: --cacert storage/$f is refused with exit 60" [ "$rc" = 60 ]
done
rc=0; XKMS_FAKE_ROOT=$R "$fakebin/curl" -s --cacert "$R/var/lib/xkms/storage/unified-tls/ca-bundle.pem" -w '%{http_code}' https://192.0.2.10:8443/ui/ >/dev/null 2>&1 || rc=$?
ok "fake curl: --cacert storage/unified-tls/ca-bundle.pem is accepted" [ "$rc" = 0 ]

# --- a board with only the old unified-tls/cert.pem (and the client-CA
# storage/ca-bundle.pem) fails closed: no passphrase is sent, and it rolls back
R=$tmp/board-oldca
mkboard "$R"
export XKMS_FAKE_ROOT=$R
mv "$R/var/lib/xkms/storage/unified-tls/ca-bundle.pem" "$R/var/lib/xkms/storage/unified-tls/cert.pem"
cp "$R/var/lib/xkms/storage/unified-tls/cert.pem" "$R/var/lib/xkms/storage/ca-bundle.pem"
snap "$R" "$tmp/snapO"
printf '%s' "$pp" >"$R/run/pass"
XKMS_HEALTH_WAIT=2 XKMS_STAMP=20260101T000023Z D "$tmp/oldca.log" --unseal-file "$pf" board.invalid "$tmp/b-new"
ok "only the old unified-tls/cert.pem: exits nonzero" [ "$RC" = 1 ]
ok "only the old unified-tls/cert.pem: names the missing trust anchor" out_has "$tmp/oldca.log" "no board CA bundle at /var/lib/xkms/storage/unified-tls/ca-bundle.pem"
# shellcheck disable=SC2016 # $1.. are bash -c positional args, expanded by the inner shell
ok "only the old unified-tls/cert.pem: no unseal request is made" bash -c '[ ! -e "$1/run/unseal.body" ] && ! grep -qs "/v1/barrier/unseal" "$1/run/curl.argv"' _ "$R"
# shellcheck disable=SC2016 # $1.. are bash -c positional args, expanded by the inner shell
ok "only the old unified-tls/cert.pem: neither old file is ever passed to --cacert" bash -c '! grep -qsE -- "--cacert [^ ]*(unified-tls/cert\.pem|storage/ca-bundle\.pem)" "$1/run/curl.argv"' _ "$R"
# shellcheck disable=SC2016 # $1.. are bash -c positional args, expanded by the inner shell
ok "only the old unified-tls/cert.pem: the passphrase is nowhere in the curl argv or output" bash -c '! grep -qsF -- "$1" "$2/run/curl.argv" "$3"' _ "$pp" "$R" "$tmp/oldca.log"
ok "only the old unified-tls/cert.pem: rolls back" out_has "$tmp/oldca.log" "restoring backup"
ok "only the old unified-tls/cert.pem: old binary, config and data restored byte for byte" restored "$R" "$tmp/snapO"
ok "only the old unified-tls/cert.pem: the barrier stays sealed" [ ! -e "$R/run/unsealed" ]

# --- the sealed window: the daemon serves its self-signed bootstrap
# unified-tls/cert.pem until the unseal, and a CA-bundle chain after it
R=$tmp/board-bootstrap
mkboard "$R"
export XKMS_FAKE_ROOT=$R
# a throwaway bootstrap cert made now, like the daemon's (go-xkms
# ensureBootstrapCert): a CN naming the board and a SAN with that name as a
# DNS name and the listener's address (127.0.0.1, where the real-TLS probe
# below connects); a CN-only twin (no extensions) is kept to show that curl
# refuses it. The keys stay in $tmp and nothing is committed
bootname=xkms-boot-test
# openssl makes the cert and serves it below; without it this test fails
# rather than skip (the toolchain image installs it)
command -v openssl >/dev/null || {
	fail "sealed-window TLS" "openssl is not installed; these tests need it"
	exit 1
}
mkdir -p "$tmp/tls"
printf '[e]\nsubjectKeyIdentifier=none\nauthorityKeyIdentifier=none\nsubjectAltName=DNS:%s,IP:127.0.0.1\n' "$bootname" >"$tmp/tls/san.cnf"
printf '[e]\nsubjectKeyIdentifier=none\nauthorityKeyIdentifier=none\n' >"$tmp/tls/noext.cnf"
openssl req -new -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout "$tmp/tls/boot-key.pem" \
	-subj "/CN=$bootname" -out "$tmp/tls/boot.csr" 2>/dev/null &&
	openssl x509 -req -in "$tmp/tls/boot.csr" -key "$tmp/tls/boot-key.pem" -days 1 \
		-extfile "$tmp/tls/san.cnf" -extensions e -out "$tmp/tls/boot.pem" 2>/dev/null &&
	openssl x509 -req -in "$tmp/tls/boot.csr" -key "$tmp/tls/boot-key.pem" -days 1 \
		-extfile "$tmp/tls/noext.cnf" -extensions e -out "$tmp/tls/boot-cn.pem" 2>/dev/null ||
	echo "openssl cannot make the test bootstrap certs" >&2
# shellcheck disable=SC2016 # $1.. are bash -c positional args, expanded by the inner shell
ok "bootstrap cert: the SAN names the board and the listener's address" bash -c 's=$(openssl x509 -in "$1" -noout -ext subjectAltName) && [[ $s == *"DNS:$2"* ]] && [[ $s == *"IP Address:127.0.0.1"* ]]' _ "$tmp/tls/boot.pem" "$bootname"
# shellcheck disable=SC2016 # $1 is a bash -c positional arg, expanded by the inner shell
ok "CN-only bootstrap cert: no extensions" bash -c 'openssl x509 -in "$1" -noout -text | { ! grep -q "X509v3"; }' _ "$tmp/tls/boot-cn.pem"
cp "$tmp/tls/boot.pem" "$R/var/lib/xkms/storage/unified-tls/cert.pem"
echo "$bootname" >"$R/run/bootname"
touch "$R/run/bootstrap"
printf '%s' "$pp" >"$R/run/pass"
XKMS_STAMP=20260101T000026Z D "$tmp/boot.log" --unseal-file "$pf" board.invalid "$tmp/b-new"
ok "sealed window: deploy exits 0" [ "$RC" = 0 ]
ok "sealed window: the barrier opens" out_has "$tmp/boot.log" "unseal: barrier unsealed"
ok "sealed window: health sees it unsealed" out_has "$tmp/boot.log" "health: barrier unsealed"
ok "sealed window: the unseal POST pins the bootstrap cert by its name" out_has "$R/run/curl.argv" "--cacert $R/var/lib/xkms/storage/unified-tls/cert.pem --resolve $bootname:8443:"
ok "sealed window: the unseal POST goes to the cert's name" out_has "$R/run/curl.argv" "https://$bootname:8443/v1/barrier/unseal"
# shellcheck disable=SC2016 # $1.. are bash -c positional args, expanded by the inner shell
ok "sealed window: the /ui/ check uses the CA bundle" bash -c 'grep -F "/ui/" "$1" | grep -qF -- "--cacert $2/var/lib/xkms/storage/unified-tls/ca-bundle.pem " && ! grep -F "/ui/" "$1" | grep -qF "unified-tls/cert.pem"' _ "$R/run/curl.argv" "$R"
# shellcheck disable=SC2016 # $1.. are bash -c positional args, expanded by the inner shell
ok "sealed window: no HTTPS call is made with -k or --insecure" bash -c '! grep -qE -- "(^| )(-k|--insecure|-[a-zA-Z]*k[a-zA-Z]*)( |$)" "$1"' _ "$R/run/curl.argv"
ok "sealed window: the passphrase is in no curl argv" out_lacks "$R/run/curl.argv" "$pp"
R=$tmp/board-bootstrap-sealed
mkboard "$R"
export XKMS_FAKE_ROOT=$R
cp "$tmp/board-bootstrap/var/lib/xkms/storage/unified-tls/cert.pem" "$R/var/lib/xkms/storage/unified-tls/cert.pem"
echo "$bootname" >"$R/run/bootname"
touch "$R/run/bootstrap"
XKMS_STAMP=20260101T000027Z D "$tmp/boot-sealed.log" board.invalid "$tmp/b-new"
ok "sealed window, no --unseal-file: deploy exits 0" [ "$RC" = 0 ]
ok "sealed window, no --unseal-file: the sealed barrier is reported" out_has "$tmp/boot-sealed.log" "health: barrier sealed; unseal with --unseal-file or the UI"
ok "sealed window, no --unseal-file: /ui/ answers through the bootstrap pin" out_has "$R/run/curl.argv" "--cacert $R/var/lib/xkms/storage/unified-tls/cert.pem --resolve $bootname:8443:"
ok "sealed window, no --unseal-file: /ui/ goes to the cert's name" out_has "$R/run/curl.argv" "https://$bootname:8443/ui/"

# --- freshly initialised data (xkmsd init): only the bootstrap cert.pem, no
# CA bundle until the first unseal, which writes it (run/fresh-ca)
fresh() { # fresh <root> [with the CA bundle the first unseal writes: 1|0]
	mkboard "$1"
	cp "$tmp/tls/boot.pem" "$1/var/lib/xkms/storage/unified-tls/cert.pem"
	if [ "${2:-1}" = 1 ]; then
		mv "$1/var/lib/xkms/storage/unified-tls/ca-bundle.pem" "$1/run/fresh-ca"
	else
		rm -f "$1/var/lib/xkms/storage/unified-tls/ca-bundle.pem"
	fi
	echo "$bootname" >"$1/run/bootname"
	touch "$1/run/bootstrap"
	printf '%s' "$pp" >"$1/run/pass"
}
nposts() { grep -c "/v1/barrier/unseal" "$R/run/curl.argv"; }
ui_ca() { # ui_ca <curl argv> <root> <CA file under unified-tls>: every /ui/ request pins that file, never the other
	local other=ca-bundle.pem
	[ "$3" != ca-bundle.pem ] || other=cert.pem
	grep -qF -- "--cacert $2/var/lib/xkms/storage/unified-tls/$3 " < <(grep -F "/ui/" "$1") &&
		! grep -qF "unified-tls/$other" < <(grep -F "/ui/" "$1")
}
pp_nowhere() { # pp_nowhere <passphrase> <root> <log>: the passphrase is in neither the curl argv nor the log
	! grep -qsF -- "$1" "$2/run/curl.argv" "$3"
}
R=$tmp/board-fresh
fresh "$R"
export XKMS_FAKE_ROOT=$R
XKMS_STAMP=20260101T000040Z D "$tmp/fresh.log" --unseal-file "$pf" board.invalid "$tmp/b-new"
ok "fresh init: deploy exits 0" [ "$RC" = 0 ]
ok "fresh init: the passphrase is sent once" [ "$(nposts)" = 1 ]
ok "fresh init: the unseal POST pins the bootstrap cert by its name" out_has "$R/run/curl.argv" "--cacert $R/var/lib/xkms/storage/unified-tls/cert.pem --resolve $bootname:8443:"
ok "fresh init: the barrier opens" out_has "$tmp/fresh.log" "unseal: barrier unsealed"
ok "fresh init: the first unseal wrote the CA bundle" [ -s "$R/var/lib/xkms/storage/unified-tls/ca-bundle.pem" ]
ok "fresh init: health sees it unsealed" out_has "$tmp/fresh.log" "health: barrier unsealed"
ok "fresh init: /ui/ is checked" out_has "$tmp/fresh.log" "health: /ui/ serves the console"
ok "fresh init: the /ui/ check uses the CA bundle" ui_ca "$R/run/curl.argv" "$R" ca-bundle.pem
ok "fresh init: no rollback" out_lacks "$tmp/fresh.log" "restoring backup"
ok "fresh init: the passphrase is nowhere in the curl argv or output" pp_nowhere "$pp" "$R" "$tmp/fresh.log"

R=$tmp/board-fresh-noca
fresh "$R" 0
export XKMS_FAKE_ROOT=$R
snap "$R" "$tmp/snapF"
XKMS_STAMP=20260101T000041Z D "$tmp/fresh-noca.log" --unseal-file "$pf" board.invalid "$tmp/b-new"
ok "fresh init, no CA bundle after the unseal: exits nonzero" [ "$RC" = 1 ]
ok "fresh init, no CA bundle after the unseal: the passphrase was sent once" [ "$(nposts)" = 1 ]
ok "fresh init, no CA bundle after the unseal: says the CA bundle never appeared" out_has "$tmp/fresh-noca.log" "unseal: failed (no board CA bundle at /var/lib/xkms/storage/unified-tls/ca-bundle.pem 2s after the unseal)"
ok "fresh init, no CA bundle after the unseal: rolls back" out_has "$tmp/fresh-noca.log" "FAILED: unseal failed; restoring backup"
ok "fresh init, no CA bundle after the unseal: old binary, config and data restored byte for byte" restored "$R" "$tmp/snapF"
ok "fresh init, no CA bundle after the unseal: the passphrase is nowhere in the curl argv or output" pp_nowhere "$pp" "$R" "$tmp/fresh-noca.log"

R=$tmp/board-fresh-sealed
fresh "$R"
export XKMS_FAKE_ROOT=$R
XKMS_STAMP=20260101T000042Z D "$tmp/fresh-sealed.log" board.invalid "$tmp/b-new"
ok "fresh init, no --unseal-file: deploy exits 0" [ "$RC" = 0 ]
ok "fresh init, no --unseal-file: the sealed barrier is reported" out_has "$tmp/fresh-sealed.log" "health: barrier sealed; unseal with --unseal-file or the UI"
ok "fresh init, no --unseal-file: /ui/ is checked" out_has "$tmp/fresh-sealed.log" "health: /ui/ serves the console"
ok "fresh init, no --unseal-file: /ui/ answers through the bootstrap pin" out_has "$R/run/curl.argv" "--cacert $R/var/lib/xkms/storage/unified-tls/cert.pem --resolve $bootname:8443:"
ok "fresh init, no --unseal-file: /ui/ goes to the cert's name" out_has "$R/run/curl.argv" "https://$bootname:8443/ui/"
ok "fresh init, no --unseal-file: the /ui/ check pins the bootstrap cert" ui_ca "$R/run/curl.argv" "$R" cert.pem
ok "fresh init, no --unseal-file: no unseal request" [ "$(nposts)" = 0 ]
ok "fresh init, no --unseal-file: no rollback" out_lacks "$tmp/fresh-sealed.log" "restoring backup"
# FRESHNOUI <sealed|unsealed> <code> [deploy option...]: a build without the console under a console manifest
FRESHNOUI() {
	local st=$1 code=$2
	shift 2
	R=$tmp/board-fresh-noui-$st
	fresh "$R"
	export XKMS_FAKE_ROOT=$R
	snap "$R" "$tmp/snapFN"
	XKMS_STAMP=20260101T000043Z D "$tmp/fresh-noui.log" "$@" board.invalid "$tmp/b-fresh-noui"
	ok "fresh init, $st, /ui/ $code: exit 1" [ "$RC" = 1 ]
	ok "fresh init, $st, /ui/ $code: says why" out_has "$tmp/fresh-noui.log" "health: GET /ui/ answered $code, not 200"
	ok "fresh init, $st, /ui/ $code: rolls back" out_has "$tmp/fresh-noui.log" "FAILED: health check failed"
	ok "fresh init, $st, /ui/ $code: old binary, config and data restored byte for byte" restored "$R" "$tmp/snapFN"
	ok "fresh init, $st, /ui/ $code: the restored build answers through the bootstrap pin" out_has "$tmp/fresh-noui.log" "restored build: GET /ui/ answered 200; not judged"
}
mkbuild "$tmp/b-fresh-noui" NOUICOMMIT NOUI SEALEDUI404
FRESHNOUI sealed 404
FRESHNOUI unsealed 401 --unseal-file "$pf"
R=$tmp/board-fresh-sealed
export XKMS_FAKE_ROOT=$R
D "$tmp/fresh-status.log" --barrier-status board.invalid
ok "fresh init, --barrier-status: exits 0" [ "$RC" = 0 ]
ok "fresh init, --barrier-status: reports the sealed barrier" out_has "$tmp/fresh-status.log" "health: barrier sealed"
D "$tmp/fresh-uo.log" --unseal-only --unseal-file "$pf" board.invalid
ok "fresh init, --unseal-only: exits 0" [ "$RC" = 0 ]
ok "fresh init, --unseal-only: the barrier ends unsealed through the CA bundle" out_has "$tmp/fresh-uo.log" "health: barrier unsealed"
ok "fresh init, --unseal-only: the passphrase is sent once" [ "$(nposts)" = 1 ]

# --- real TLS: the deploy's own r_curl against openssl s_server serving the
# bootstrap cert on 127.0.0.1, with the host's real curl. The cert carries the
# daemon's SAN (the board's name and 127.0.0.1); curl checks the name, so a
# --cacert probe by a name the cert does not carry fails, and the deploy's
# probe by the cert's name (--resolve to the address) passes. A CN-only cert
# is refused by that same probe: curl matches only the SAN.
R=$tmp/board-tls
mkdir -p "$R/var/lib/xkms/storage/unified-tls"
cp "$tmp/tls/boot.pem" "$R/var/lib/xkms/storage/unified-tls/cert.pem"
fns=$(awk '/^(r_init|r_curl|r_bootname)\(\) \{/,/^\}/' "$deploy")
tls_serve() { # tls_serve <cert> <key>: openssl s_server on a free 127.0.0.1 port; sets tlsport ("" when none) and sp
	local p i
	tlsport="" sp=""
	for _ in 1 2 3 4 5; do
		p=$((20000 + RANDOM % 20000))
		openssl s_server -quiet -accept "127.0.0.1:$p" -cert "$1" -key "$2" -www </dev/null >/dev/null 2>&1 &
		sp=$!
		i=0
		while [ "$i" -lt 50 ] && kill -0 "$sp" 2>/dev/null; do
			if (exec 3<>"/dev/tcp/127.0.0.1/$p") 2>/dev/null; then tlsport=$p; break; fi
			i=$((i + 1))
			sleep 0.1
		done
		[ -z "$tlsport" ] || return 0
		kill "$sp" 2>/dev/null
		wait "$sp" 2>/dev/null || :
	done
	sp=""
}
tls_serve "$tmp/tls/boot.pem" "$tmp/tls/boot-key.pem"
ok "real TLS: openssl s_server listens on 127.0.0.1" [ -n "$tlsport" ]
# shellcheck disable=SC2016 # $1.. are bash -c positional args, expanded by the inner shell
ok "real TLS: a --cacert probe by a name the cert does not carry fails the name check (60)" bash -c 'https_proxy=http://127.0.0.1:1 "$1/curl" --noproxy "*" -s -o /dev/null --max-time 5 --cacert "$2" --resolve "other-$4:$3:127.0.0.1" "https://other-$4:$3/"; [ $? = 60 ]' _ "$tmp/hosttools" "$tmp/tls/boot.pem" "$tlsport" "$bootname"
# shellcheck disable=SC2016 # $1.. are bash -c positional args, expanded by the inner shell
ok "real TLS: the deploy's bootstrap probe passes through --resolve" bash -c 'eval "$1"; R=$2; PATH=$4; r_init; curl() { printf "%s " "$@" >"$R/args"; command curl "$@"; }; [ "$(CURLCA=$BOOTCA r_curl --max-time 5 -o /dev/null -w "%{http_code}" "https://127.0.0.1:$3/")" = 200 ] && [[ $(<"$R/args") == *" --resolve $5:$3:127.0.0.1 "*" https://$5:$3/ "* ]]' _ "$fns" "$R" "$tlsport" "$tmp/hosttools" "$bootname"
# a proxy in the environment (a closed port here) is never used; no_proxy is
# cleared, so an exemption for 127.0.0.1 cannot pass the case by itself
# shellcheck disable=SC2016 # $1.. are bash -c positional args, expanded by the inner shell
ok "real TLS: the deploy's probe ignores a proxy in the environment" bash -c 'eval "$1"; R=$2; PATH=$4; unset no_proxy NO_PROXY; export https_proxy=http://127.0.0.1:1 HTTPS_PROXY=http://127.0.0.1:1 ALL_PROXY=http://127.0.0.1:1; r_init; [ "$(CURLCA=$BOOTCA r_curl --max-time 5 -o /dev/null -w "%{http_code}" "https://127.0.0.1:$3/")" = 200 ]' _ "$fns" "$R" "$tlsport" "$tmp/hosttools"
# shellcheck disable=SC2016 # $1.. are bash -c positional args, expanded by the inner shell
ok "real TLS: the CA-bundle path is unchanged (no bundle, no request)" bash -c 'eval "$1"; R=$2; r_init; r_curl --max-time 5 "https://127.0.0.1:$3/"; [ $? = 77 ]' _ "$fns" "$R" "$tlsport"
[ -z "$sp" ] || { kill "$sp" 2>/dev/null; wait "$sp" 2>/dev/null || :; }
# a CN-only bootstrap cert (no SAN): the deploy's probe by its CN, through
# --resolve, is refused with curl's certificate error (60). curl before 8.24
# still falls back to the CN, so there the case cannot run and says so; the
# toolchain image's curl runs it.
cp "$tmp/tls/boot-cn.pem" "$R/var/lib/xkms/storage/unified-tls/cert.pem"
tls_serve "$tmp/tls/boot-cn.pem" "$tmp/tls/boot-key.pem"
ok "real TLS, CN-only cert: openssl s_server listens on 127.0.0.1" [ -n "$tlsport" ]
curlv=$("$tmp/hosttools/curl" --version)
curlv=${curlv#curl }
curlv=${curlv%% *}
IFS=. read -r cmaj cmin _ <<<"$curlv"
if [ "${cmaj:-0}" -gt 8 ] || { [ "${cmaj:-0}" = 8 ] && [ "${cmin:-0}" -ge 24 ]; }; then
	# shellcheck disable=SC2016 # $1.. are bash -c positional args, expanded by the inner shell
	ok "real TLS, CN-only cert: the deploy's bootstrap probe through --resolve is refused (60)" bash -c 'eval "$1"; R=$2; PATH=$4; r_init; curl() { printf "%s " "$@" >"$R/args"; command curl "$@"; }; CURLCA=$BOOTCA r_curl --max-time 5 -o /dev/null "https://127.0.0.1:$3/"; [ $? = 60 ] && [[ $(<"$R/args") == *"--resolve $5:$3:127.0.0.1"* ]]' _ "$fns" "$R" "$tlsport" "$tmp/hosttools" "$bootname"
else
	echo "note: curl $curlv still matches the CN of a SAN-less cert; the CN-only refusal case needs curl 8.24 or later (the toolchain image)"
fi
[ -z "$sp" ] || { kill "$sp" 2>/dev/null; wait "$sp" 2>/dev/null || :; }
cp "$tmp/tls/boot.pem" "$R/var/lib/xkms/storage/unified-tls/cert.pem"
# a bootstrap cert that names no host is refused before any request
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout "$tmp/tls/noname-key.pem" \
	-subj "/O=xkms" -days 1 -out "$R/var/lib/xkms/storage/unified-tls/cert.pem" 2>/dev/null
# shellcheck disable=SC2016 # $1.. are bash -c positional args, expanded by the inner shell
ok "bootstrap cert without a name: refused (78), no request" bash -c 'eval "$1"; R=$2; r_init; curl() { echo called >"$R/curl.called"; }; CURLCA=$BOOTCA r_curl "https://127.0.0.1:1/" 2>/dev/null; [ $? = 78 ] && [ ! -e "$R/curl.called" ]' _ "$fns" "$R"
# shellcheck disable=SC2016 # $1.. are bash -c positional args, expanded by the inner shell
ok "bootstrap cert without a name: the reason names it" bash -c 'eval "$1"; R=$2; r_init; r_bootname "$BOOTCA" 2>&1 | grep -q "has no host name"' _ "$fns" "$R"

# --- two listeners, the gRPC one (9443) first: XKMS_PORT unset probes the
# REST one, 8443, and never 9443
for probe in ss netstat; do
	R=$tmp/board-2l-$probe
	mkboard "$R"
	export XKMS_FAKE_ROOT=$R
	FAKE_TOOLS=$probe FAKE_LFIRST=0.0.0.0:9443 XKMS_STAMP=20260101T000028Z D "$tmp/2l-$probe.log" board.invalid "$tmp/b-new"
	ok "two listeners ($probe), gRPC first: deploy exits 0" [ "$RC" = 0 ]
	ok "two listeners ($probe): the REST port 8443 is probed" out_has "$R/run/curl.argv" ":8443/v1/barrier/status"
	ok "two listeners ($probe): the gRPC port 9443 never is" out_lacks "$R/run/curl.argv" ":9443/"
done
chmod 644 "$pf"
: >"$FAKE_SSH_LOG"
D "$tmp/unseal-mode.log" --unseal-file "$pf" board.invalid "$tmp/b-new"
ok "unseal file mode 644: refused, exit 1" [ "$RC" = 1 ]
ok "unseal file mode 644: says why" out_has "$tmp/unseal-mode.log" "must be mode 600"
ok "unseal file mode 644: contacts nothing" [ ! -s "$FAKE_SSH_LOG" ]
chmod 600 "$pf"
# --- an unseal file whose first line is empty is refused before any ssh -------
pfe=$tmp/unseal-empty.pp
printf '\nsecret-%s\n' "$RANDOM$RANDOM" >"$pfe"
chmod 600 "$pfe"
: >"$FAKE_SSH_LOG"
D "$tmp/unseal-empty.log" --unseal-file "$pfe" board.invalid "$tmp/b-new"
ok "unseal file with an empty first line: refused, exit 1" [ "$RC" = 1 ]
ok "unseal file with an empty first line: says why" out_has "$tmp/unseal-empty.log" "the first line (the passphrase) is empty"
ok "unseal file with an empty first line: contacts nothing" [ ! -s "$FAKE_SSH_LOG" ]
printf '\r\nsecret-%s\n' "$RANDOM$RANDOM" >"$pfe"
D "$tmp/unseal-emptycr.log" --unseal-file "$pfe" board.invalid "$tmp/b-new"
ok "unseal file whose first line is a lone CR: refused" [ "$RC" != 0 ]
ok "unseal file whose first line is a lone CR: contacts nothing" [ ! -s "$FAKE_SSH_LOG" ]
# --- a line after the action on the remote stdin is never executed -----------
R=$tmp/board-stray
mkboard "$R"
export XKMS_FAKE_ROOT=$R
mark=$tmp/stray.mark
pfc=$tmp/unseal-cmd.pp
printf 'touch %s.pp\n' "$mark" >"$pfc"
chmod 600 "$pfc"
printf 'touch %s.pp' "$mark" >"$R/run/pass"
FAKE_SSH_TAIL="touch $mark" XKMS_STAMP=20260101T000024Z D "$tmp/stray.log" --unseal-file "$pfc" board.invalid "$tmp/b-new"
ok "stray stdin line: the deploy still exits 0" [ "$RC" = 0 ]
ok "stray stdin line: the barrier opens" out_has "$tmp/stray.log" "unseal: barrier unsealed"
ok "stray stdin line: the line after the action is not executed" [ ! -e "$mark" ]
ok "stray stdin line: a command-shaped passphrase is not executed" [ ! -e "$mark.pp" ]
R=$tmp/board-stray-bad
mkboard "$R"
export XKMS_FAKE_ROOT=$R
snap "$R" "$tmp/snapS"
printf 'other-%s' "$RANDOM" >"$R/run/pass"
FAKE_SSH_TAIL="touch $mark; exit 0" XKMS_HEALTH_WAIT=2 XKMS_STAMP=20260101T000025Z D "$tmp/stray-bad.log" --unseal-file "$pf" board.invalid "$tmp/b-new"
ok "stray stdin line: a failing action's status still reaches the deploy" [ "$RC" = 1 ]
ok "stray stdin line: the failed unseal rolls back" out_has "$tmp/stray-bad.log" "FAILED: unseal failed; restoring backup"
ok "stray stdin line: old binary, config and data restored byte for byte" restored "$R" "$tmp/snapS"
ok "stray stdin line: the failing run executed no stray line either" [ ! -e "$mark" ]
: >"$FAKE_SSH_LOG"
D "$tmp/unseal-dry.log" --dry-run --unseal-file "$pf" board.invalid "$tmp/b-new"
ok "unseal dry-run: exits 0" [ "$RC" = 0 ]
ok "unseal dry-run: plans the unseal" out_has "$tmp/unseal-dry.log" "plan: unseal:"
ok "unseal dry-run: plans the UI probe" out_has "$tmp/unseal-dry.log" "plan: UI: GET"
ok "unseal dry-run: the passphrase is not in the plan" out_lacks "$tmp/unseal-dry.log" "$pp"
ok "unseal dry-run: contacts nothing" [ ! -s "$FAKE_SSH_LOG" ]

# unsealboard <root>: a fresh board in $R that the passphrase in $pf unseals
unsealboard() {
	R=$1
	rm -rf "${R:?}"
	mkboard "$R"
	export XKMS_FAKE_ROOT=$R
	printf '%s' "$pp" >"$R/run/pass"
}
ui_auth() { # ui_auth <curl argv> <root>: there is a /ui/ request, and each carries the admin client certificate and key
	local n
	n=$(grep -c "/ui/" "$1")
	[ "$n" -gt 0 ] && [ "$(grep -F "/ui/" "$1" | grep -cF -- "--cert $2/var/lib/xkms/storage/admin-cert.pem --key $2/var/lib/xkms/storage/admin-key.pem ")" = "$n" ]
}
ui_noauth() { # ui_noauth <curl argv>: there is a /ui/ request, and none carries a client certificate
	grep -qF "/ui/" "$1" && ! grep -qF -- "--cert " < <(grep -F "/ui/" "$1")
}

# --- a console manifest, no console in the build: fails the deploy and rolls back
unsealboard "$tmp/board-noui"
snap "$R" "$tmp/snapN"
mkbuild "$tmp/b-noui" NOUICOMMIT NOUI
XKMS_STAMP=20260101T000022Z D "$tmp/noui.log" --unseal-file "$pf" board.invalid "$tmp/b-noui"
ok "no console, unsealed: exit 1" [ "$RC" = 1 ]
ok "no console, unsealed: says why" out_has "$tmp/noui.log" "health: GET /ui/ answered 401, not 200"
ok "no console, unsealed: rolls back" out_has "$tmp/noui.log" "FAILED: health check failed"
ok "no console, unsealed: old binary, config and data restored byte for byte" restored "$R" "$tmp/snapN"

# --- a console build on a node left sealed that answers 503 ----------------------
notchecked="health: console not checked, the barrier is sealed (GET /ui/ answered 503)"
unsealboard "$tmp/board-con503"
mkbuild "$tmp/b-con503" CON503COMMIT SEALEDUI503
XKMS_STAMP=20260101T000062Z D "$tmp/con503.log" board.invalid "$tmp/b-con503"
ok "console, sealed, /ui/ 503: exit 0" [ "$RC" = 0 ]
ok "console, sealed, /ui/ 503: installed" cmp -s "$tmp/b-con503/xkmsd" "$R/usr/local/bin/xkmsd"
ok "console, sealed, /ui/ 503: says it was not checked" out_has "$tmp/con503.log" "$notchecked"
ok "console, sealed, /ui/ 503: never reports the console served" out_lacks "$tmp/con503.log" "/ui/ serves the console"
ok "console, sealed: no client certificate on /ui/" ui_noauth "$R/run/curl.argv"
unsealboard "$tmp/board-con503"
XKMS_STAMP=20260101T000063Z D "$tmp/con503u.log" --unseal-file "$pf" board.invalid "$tmp/b-con503"
ok "console, unsealed: exit 0" [ "$RC" = 0 ]
ok "console, unsealed: the console is served" out_has "$tmp/con503u.log" "health: /ui/ serves the console"
ok "console, unsealed: no client certificate on /ui/" ui_noauth "$R/run/curl.argv"

unsealboard "$tmp/board-con503"
snap "$R" "$tmp/snapN"
mkbuild "$tmp/b-con503u" CON503UCOMMIT ALWAYS503
XKMS_STAMP=20260101T000068Z D "$tmp/con503bad.log" --unseal-file "$pf" board.invalid "$tmp/b-con503u"
ok "console, unsealed, /ui/ 503: exit 1" [ "$RC" = 1 ]
ok "console, unsealed, /ui/ 503: says why" out_has "$tmp/con503bad.log" "health: GET /ui/ answered 503, not 200"
ok "console, unsealed, /ui/ 503: restored byte for byte" restored "$R" "$tmp/snapN"

# --- a headless build (ui: none): 404 to the admin client certificate ------------
unsealboard "$tmp/board-headless"
MKUI=none mkbuild "$tmp/b-headless" HEADLESSCOMMIT NOUI
XKMS_STAMP=20260101T000060Z D "$tmp/headless.log" --unseal-file "$pf" board.invalid "$tmp/b-headless"
ok "headless, /ui/ 404: exit 0" [ "$RC" = 0 ]
ok "headless, /ui/ 404: installed" cmp -s "$tmp/b-headless/xkmsd" "$R/usr/local/bin/xkmsd"
ok "headless, /ui/ 404: the log says so" out_has "$tmp/headless.log" "health: headless build, no console"
ok "headless, /ui/ 404: the barrier is still checked" out_has "$tmp/headless.log" "health: barrier unsealed"
ok "headless, /ui/ 404: the request carried the admin client certificate" ui_auth "$R/run/curl.argv" "$R"
unsealboard "$tmp/board-headless"
XKMS_STAMP=20260101T000064Z D "$tmp/headless503.log" board.invalid "$tmp/b-headless"
ok "headless, sealed, /ui/ 503: exit 0" [ "$RC" = 0 ]
ok "headless, sealed, /ui/ 503: installed" cmp -s "$tmp/b-headless/xkmsd" "$R/usr/local/bin/xkmsd"
ok "headless, sealed, /ui/ 503: the barrier is still checked" out_has "$tmp/headless503.log" "health: barrier sealed"
ok "headless, sealed, /ui/ 503: says it was not checked" out_has "$tmp/headless503.log" "$notchecked"
ok "headless, sealed, /ui/ 503: never says no console" out_lacks "$tmp/headless503.log" "no console"
unsealboard "$tmp/board-headless"
MKUI=none mkbuild "$tmp/b-headless404" HEADLESS404COMMIT NOUI SEALEDUI404
XKMS_STAMP=20260101T000065Z D "$tmp/headless404.log" board.invalid "$tmp/b-headless404"
ok "headless, sealed, /ui/ 404: exit 0" [ "$RC" = 0 ]
ok "headless, sealed, /ui/ 404: the log says so" out_has "$tmp/headless404.log" "health: headless build, no console"
# a default curl configuration with "fail" on the board changes neither answer
unsealboard "$tmp/board-headless"
echo fail >"$R/run/curlrc"
XKMS_STAMP=20260101T000066Z D "$tmp/headlessrc.log" --unseal-file "$pf" board.invalid "$tmp/b-headless"
ok "headless, curlrc fail, /ui/ 404: exit 0" [ "$RC" = 0 ]
ok "headless, curlrc fail, /ui/ 404: installed" cmp -s "$tmp/b-headless/xkmsd" "$R/usr/local/bin/xkmsd"
ok "headless, curlrc fail, /ui/ 404: the log says so" out_has "$tmp/headlessrc.log" "health: headless build, no console"
unsealboard "$tmp/board-headless"
echo fail >"$R/run/curlrc"
XKMS_STAMP=20260101T000067Z D "$tmp/headlessrc503.log" board.invalid "$tmp/b-headless"
ok "headless, curlrc fail, sealed, /ui/ 503: exit 0" [ "$RC" = 0 ]
ok "headless, curlrc fail, sealed, /ui/ 503: installed" cmp -s "$tmp/b-headless/xkmsd" "$R/usr/local/bin/xkmsd"
ok "headless, curlrc fail, sealed, /ui/ 503: says it was not checked" out_has "$tmp/headlessrc503.log" "$notchecked"
rm -f "${R:?}/run/curlrc"
# HLBAD <name> <reason> <sealed|unsealed> [marker...]: a headless build that fails its check and rolls back
HLBAD() {
	local name="$3, $1" why=$2 st=$3
	local -a opt=()
	shift 3
	[ "$st" = sealed ] || opt=(--unseal-file "$pf")
	unsealboard "$tmp/board-hlbad"
	snap "$R" "$tmp/snapN"
	MKUI=none mkbuild "$tmp/b-hlbad" HLBADCOMMIT "$@"
	XKMS_STAMP=20260101T000061Z D "$tmp/hlbad.log" ${opt[@]+"${opt[@]}"} board.invalid "$tmp/b-hlbad"
	ok "headless, $name: exit 1" [ "$RC" = 1 ]
	ok "headless, $name: says why" out_has "$tmp/hlbad.log" "$why"
	ok "headless, $name: rolls back" out_has "$tmp/hlbad.log" "FAILED: health check failed"
	ok "headless, $name: restored byte for byte" restored "$R" "$tmp/snapN"
}
HLBAD "the board serves a page" "health: GET /ui/ answered 200, not 404" sealed
HLBAD "the board serves a page" "health: GET /ui/ answered 200, not 404" unsealed
HLBAD "a 404 cut short" "health: GET /ui/ failed (curl exit 18)" unsealed NOUI PARTIALUI
HLBAD "a 503 cut short" "health: GET /ui/ failed (curl exit 18)" sealed NOUI PARTIALUI
HLBAD "a 503 after the unseal" "health: GET /ui/ answered 503, not 404" unsealed NOUI ALWAYS503
HLBAD "no barrier status" "health: no barrier status from https://" sealed NOUI PARTIALSTATUS

# --- ui: n o n e is not ui: none -------------------------------------------------
unsealboard "$tmp/board-spaced"
snap "$R" "$tmp/snapN"
MKUI="n o n e" mkbuild "$tmp/b-spaced" SPACEDCOMMIT NOUI
XKMS_STAMP=20260101T000066Z D "$tmp/spaced.log" --unseal-file "$pf" board.invalid "$tmp/b-spaced"
ok "ui: n o n e is not headless: exit 1" [ "$RC" = 1 ]
ok "ui: n o n e is not headless: the console is expected" out_has "$tmp/spaced.log" "health: GET /ui/ answered 401, not 200"
ok "ui: n o n e is not headless: restored byte for byte" restored "$R" "$tmp/snapN"
unsealboard "$tmp/board-spaced"
MKUI=$' none \t' mkbuild "$tmp/b-spaced" SPACEDCOMMIT NOUI
XKMS_STAMP=20260101T000067Z D "$tmp/spaced2.log" --unseal-file "$pf" board.invalid "$tmp/b-spaced"
ok "ui: none with blanks at both ends is headless" out_has "$tmp/spaced2.log" "health: headless build, no console"

# --- the manifest must say once whether the build has the console ----------------
R=$tmp/board-uiline
mkboard "$R"
export XKMS_FAKE_ROOT=$R
snap "$R" "$tmp/snapN"
# UILINE <name> <reason> <ui lines>: b-new with these ui lines at the end of its manifest
UILINE() {
	mkdir -p "$tmp/b-uiline"
	cp "$tmp/b-new/xkmsd" "$tmp/b-uiline/xkmsd"
	{ grep -v '^ui:' "$tmp/b-new/manifest.txt"; printf '%s' "$3"; } >"$tmp/b-uiline/manifest.txt"
	: >"$FAKE_SSH_LOG"
	D "$tmp/uiline.log" board.invalid "$tmp/b-uiline"
	ok "manifest with $1: exit 1" [ "$RC" = 1 ]
	ok "manifest with $1: says why" out_has "$tmp/uiline.log" "$2"
	ok "manifest with $1: nothing is sent" [ ! -s "$FAKE_SSH_LOG" ]
	ok "manifest with $1: board untouched" restored "$R" "$tmp/snapN"
}
UILINE "no ui: line" "manifest.txt has 0 ui: lines" ""
UILINE "two ui: lines" "manifest.txt has 2 ui: lines" $'ui: none\nui: none'
UILINE "an empty ui: line" "manifest.txt has an empty ui: line" $'ui: \n'

# --- a transfer curl did not finish is a failed check, whatever arrived first
R=$tmp/board-partui
mkboard "$R"
export XKMS_FAKE_ROOT=$R
snap "$R" "$tmp/snapN"
mkbuild "$tmp/b-partui" PARTUICOMMIT PARTIALUI
XKMS_STAMP=20260101T000030Z D "$tmp/partui.log" board.invalid "$tmp/b-partui"
ok "partial /ui/: the fake sent 200 and the <title>, then cut the transfer" out_has "$R/run/curl.partial" "/ui/"
ok "partial /ui/: exit 1" [ "$RC" = 1 ]
ok "partial /ui/: says curl failed" out_has "$tmp/partui.log" "health: GET /ui/ failed (curl exit 18)"
ok "partial /ui/: never reports the console served" out_lacks "$tmp/partui.log" "/ui/ serves the console"
ok "partial /ui/: rolls back" out_has "$tmp/partui.log" "FAILED: health check failed"
ok "partial /ui/: old binary, config and data restored byte for byte" restored "$R" "$tmp/snapN"
ok "partial /ui/: the old build runs again" [ "$(cat "$R/run/state")" = active ]
R=$tmp/board-partstatus
mkboard "$R"
export XKMS_FAKE_ROOT=$R
snap "$R" "$tmp/snapN"
mkbuild "$tmp/b-partstatus" PARTSTCOMMIT PARTIALSTATUS
XKMS_STAMP=20260101T000031Z D "$tmp/partstatus.log" board.invalid "$tmp/b-partstatus"
ok "partial barrier status: the fake cut the transfer" out_has "$R/run/curl.partial" "/v1/barrier/status"
ok "partial barrier status: exit 1" [ "$RC" = 1 ]
ok "partial barrier status: says there was no status" out_has "$tmp/partstatus.log" "health: no barrier status from https://"
ok "partial barrier status: rolls back" out_has "$tmp/partstatus.log" "FAILED: health check failed"
ok "partial barrier status: old binary, config and data restored byte for byte" restored "$R" "$tmp/snapN"
R=$tmp/board-partunseal
mkboard "$R"
export XKMS_FAKE_ROOT=$R
snap "$R" "$tmp/snapN"
printf '%s' "$pp" >"$R/run/pass"
mkbuild "$tmp/b-partunseal" PARTUNCOMMIT PARTIALUNSEAL
XKMS_HEALTH_WAIT=2 XKMS_STAMP=20260101T000032Z D "$tmp/partunseal.log" --unseal-file "$pf" board.invalid "$tmp/b-partunseal"
ok "partial unseal: the fake answered 200, then cut the transfer" out_has "$R/run/curl.partial" "/v1/barrier/unseal"
ok "partial unseal: exit 1" [ "$RC" = 1 ]
ok "partial unseal: says curl failed, with the code it saw" out_has "$tmp/partunseal.log" "unseal: failed (curl exit 18, http 200)"
ok "partial unseal: rolls back" out_has "$tmp/partunseal.log" "FAILED: unseal failed; restoring backup"
ok "partial unseal: old binary, config and data restored byte for byte" restored "$R" "$tmp/snapN"
ok "partial unseal: the passphrase is not in the output" out_lacks "$tmp/partunseal.log" "$pp"

xbt_finish

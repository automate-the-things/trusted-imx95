#!/usr/bin/env bash
# test/integration/ftpm_ek_test.sh: the first-boot fTPM endorsement key is the EK in
# the endorse-01 evidence bundle (row 378, docs/plans/378.md slice 4). On one
# file-backed TPM double, ftpm-ek-create makes the key at a handle this test passes,
# then scripts/device-lifecycle/collect-evidence.sh reads it with the same handle and
# a stand-in ELE_ATTEST_CMD. The bundle's ftpm_ek.public must be the public area the
# first boot created; a second boot creates nothing and the next bundle carries the
# same EK. Writes only under $TMP_ROOT; no board, no TPM, no network.
set -uo pipefail

# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

EKC=$ROOT/platform-image/recipes-security/ftpm/trusted-imx95-ftpm-ek/ftpm-ek-create
COLLECT=$ROOT/scripts/device-lifecycle/collect-evidence.sh
# A test value passed as an argument to both scripts: neither carries a default.
H=0x8101$(od -An -N2 -tx1 /dev/urandom | tr -d ' \n')
ALG=rsa2048
TEMPLATE=test-template

BIN=$TMP_ROOT/bin
TPM=$TMP_ROOT/tpm
mkdir -p "$BIN" "$TPM" "$TMP_ROOT/created"
DEV=$TMP_ROOT/tpmrm0
: >"$DEV"
export FAKE_TPM=$TPM FAKE_CALLS=$TMP_ROOT/calls FAKE_CREATED=$TMP_ROOT/created
: >"$FAKE_CALLS"

# The TPM double: one file per persistent handle holding its TPM2B_PUBLIC (a 2-byte
# big-endian size, then that many bytes). tpm2_createek persists into an empty handle
# only and keeps a copy of each key it made under $FAKE_CREATED; tpm2_readpublic
# fails on an empty handle and writes the stored area with -o.
cat >"$BIN/tpm2_createek" <<'EOF'
#!/bin/sh
echo "tpm2_createek $*" >>"$FAKE_CALLS"
h= u=
while [ $# -gt 0 ]; do case $1 in -c) h=$2; shift ;; -u) u=$2; shift ;; esac; shift; done
[ -n "$h" ] && [ ! -e "$FAKE_TPM/$h" ] || exit 1
n=$(ls "$FAKE_CREATED" | wc -l)
{ printf '\000\100'; head -c 64 /dev/urandom; } >"$FAKE_CREATED/$n-$h" || exit 1
cp "$FAKE_CREATED/$n-$h" "$FAKE_TPM/$h" || exit 1
[ -z "$u" ] || cp "$FAKE_TPM/$h" "$u"
EOF
cat >"$BIN/tpm2_readpublic" <<'EOF'
#!/bin/sh
echo "tpm2_readpublic $*" >>"$FAKE_CALLS"
h= o=
while [ $# -gt 0 ]; do case $1 in -c) h=$2; shift ;; -o) o=$2; shift ;; -f) shift ;; esac; shift; done
[ -n "$h" ] && [ -f "$FAKE_TPM/$h" ] || { echo "ERROR: handle $h not loaded" >&2; exit 1; }
[ -z "$o" ] || cp "$FAKE_TPM/$h" "$o" || exit 1
echo "name: fake"
EOF
# The enclave stand-in: a signed region and a 96-byte signature.
cat >"$BIN/ele-attest" <<'EOF'
#!/bin/sh
echo "ele-attest $1" >>"$FAKE_CALLS"
printf 'signed %s' "$1" >"$2" && head -c 96 /dev/urandom >"$3"
EOF
# Every other tpm2 tool the scripts could reach is a trap that logs its call and fails,
# so none falls through to the host's PATH unseen (tenant-pr552 follow-up 1).
for c in tpm2_evictcontrol tpm2_nvdefine tpm2_nvwrite tpm2_nvundefine tpm2_nvread \
	tpm2_nvreadpublic tpm2_nvincrement tpm2_nvextend tpm2_nvsetbits tpm2_nvwritelock \
	tpm2_clear tpm2_clearcontrol tpm2_changeauth tpm2_createprimary tpm2_create tpm2_load \
	tpm2_startup tpm2_shutdown tpm2_selftest tpm2_getcap tpm2_flushcontext tpm2_pcrread \
	tpm2_pcrextend tpm2_pcrreset tpm2_quote tpm2_dictionarylockout tpm2_hierarchycontrol; do
	# shellcheck disable=SC2016 # the trap's body is literal text
	printf '%s\n' '#!/bin/sh' 'echo "${0##*/} $*" >>"$FAKE_CALLS"' 'exit 1' >"$BIN/$c"
done
chmod +x "$BIN"/*

# boot: ftpm-ek-create with the test's handle, as the unit runs it.
boot() {
	run env -u TPM2TOOLS_TCTI PATH="$BIN:$PATH" FTPM_EK_DEV="$DEV" sh "$EKC" "$H" "$ALG"
}

# collect OUT: the collector with the same handle and a fresh nonce.
collect() {
	local nonce
	nonce=$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')
	run env PATH="$BIN:$PATH" ELE_ATTEST_CMD="$BIN/ele-attest" bash "$COLLECT" --nonce "$nonce" \
		--response-version 3 --ek-handle "$H" --ek-template "$TEMPLATE" -o "$1"
}

# ek_of BUNDLE OUT: the bundle's ftpm_ek.public, decoded, into OUT; prints the template.
ek_of() {
	python3 -I -c '
import base64, json, sys
b = json.load(open(sys.argv[1]))
p = b["ftpm_ek"]["public"]
open(sys.argv[2], "wb").write(base64.urlsafe_b64decode(p + "=" * (-len(p) % 4)))
print(b["ftpm_ek"]["template"])
' "$1" "$2"
}

# ncreated: the number of keys the double has made.
ncreated() { find "$FAKE_CREATED" -type f | wc -l | tr -d ' '; }

command -v python3 >/dev/null || fail "python3 is needed to read the bundle"

# First boot: the EK is created at the handle, then the collector reads it.
boot
check "first boot: ftpm-ek-create makes the EK at the test's handle" 0 \
	"created the $ALG endorsement key at $H"
expect "first boot: exactly one key made" test "$(ncreated)" -eq 1
first=$(find "$FAKE_CREATED" -type f)
collect "$TMP_ROOT/b1.json"
check "first boot: the collector writes a bundle with the same handle" 0 "wrote $TMP_ROOT/b1.json"
run ek_of "$TMP_ROOT/b1.json" "$TMP_ROOT/b1.ek"
check "first boot: the bundle carries an EK and the template" 0 "$TEMPLATE"
expect "first boot: the bundle's EK is the key the first boot made" cmp -s "$TMP_ROOT/b1.ek" "$first"

# Second boot: nothing is created; the next bundle carries the same EK.
boot
check "second boot: ftpm-ek-create creates nothing" 0 "a key is at $H; nothing created"
expect "second boot: still one key made" test "$(ncreated)" -eq 1
collect "$TMP_ROOT/b2.json"
check "second boot: the collector writes a bundle" 0 "wrote $TMP_ROOT/b2.json"
run ek_of "$TMP_ROOT/b2.json" "$TMP_ROOT/b2.ek"
check "second boot: the bundle carries an EK" 0 "$TEMPLATE"
expect "second boot: the bundle's EK is unchanged" cmp -s "$TMP_ROOT/b2.ek" "$TMP_ROOT/b1.ek"
expect "second boot: the bundle's EK is still the first boot's key" cmp -s "$TMP_ROOT/b2.ek" "$first"

# Negative: the comparison sees a different key. A second TPM double whose first boot
# made another key gives a bundle whose EK differs from the first.
FAKE_TPM=$TMP_ROOT/tpm2
mkdir -p "$FAKE_TPM"
boot
check "another TPM: its first boot makes its own EK" 0 "created the $ALG endorsement key at $H"
collect "$TMP_ROOT/b3.json"
check "another TPM: the collector writes a bundle" 0 "wrote $TMP_ROOT/b3.json"
run ek_of "$TMP_ROOT/b3.json" "$TMP_ROOT/b3.ek"
check "another TPM: the bundle carries an EK" 0 "$TEMPLATE"
expect "negative: another TPM's EK differs from the first boot's" \
	test -n "$(cmp -s "$TMP_ROOT/b3.ek" "$first" || echo differs)"

# The collector reads the EK read-only and the boot script only creates: no other
# TPM command ran.
# others [CALLS]: the calls in CALLS (default $FAKE_CALLS) other than createek, readpublic
# and the ELE stand-in.
others() {
	local l
	while IFS= read -r l; do
		case $l in "tpm2_createek "* | "tpm2_readpublic "* | "ele-attest "*) ;; *) echo "$l" ;; esac
	done <"${1:-$FAKE_CALLS}"
}
expect "no TPM command other than createek and readpublic ran" test -z "$(others)"
# Negative: a trapped tool's call is seen. It runs against a copy of the log, not the live one.
cp "$FAKE_CALLS" "$TMP_ROOT/calls.neg"
FAKE_CALLS=$TMP_ROOT/calls.neg PATH="$BIN:$PATH" tpm2_evictcontrol -C o -c "$H" >/dev/null 2>&1 &&
	fail "negative: the tpm2_evictcontrol trap exits 0"
expect "negative: a trapped tpm2_evictcontrol is logged" test "$(others "$TMP_ROOT/calls.neg")" = "tpm2_evictcontrol -C o -c $H"
expect "negative: the others check sees a trapped call" test -n "$(others "$TMP_ROOT/calls.neg")"

finish

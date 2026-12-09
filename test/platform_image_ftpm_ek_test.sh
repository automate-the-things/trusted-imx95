#!/usr/bin/env bash
# test/platform_image_ftpm_ek_test.sh: the first-boot fTPM endorsement key, opt-in
# (row 378, docs/plans/378.md slice 2). ftpm-ek-create runs on a file-backed TPM double:
# recording fakes of tpm2_readpublic and tpm2_createek share one state file, and fakes
# of the refused commands (clear, evictcontrol, changeauth, NV) record a violation.
# The unit and the recipe are read as text; the recipe's anonymous python runs with a
# stub datastore. Nothing is written under the repository; no device is touched.
# shellcheck disable=SC2016 # the fakes' bodies and the bitbake lines are literal text
set -euo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

PI=$ROOT/platform-image
RDIR=$PI/recipes-security/ftpm
REC=$RDIR/trusted-imx95-ftpm-ek_1.0.bb
SCRIPT=$RDIR/trusted-imx95-ftpm-ek/ftpm-ek-create
UNIT=$RDIR/trusted-imx95-ftpm-ek/trusted-imx95-ftpm-ek.service
NAME=trusted-imx95-ftpm-ek
# Test values, passed as arguments: the script and unit carry no default (the recipe's
# defaults are checked below).
H1=0x8100$(od -An -N2 -tx1 /dev/urandom | tr -d ' \n')
H2=0x817f$(od -An -N2 -tx1 /dev/urandom | tr -d ' \n')

for f in "$REC" "$SCRIPT" "$UNIT"; do
	expect "$(basename "$f") exists" test -f "$f"
done

# has FILE STRING: FILE contains STRING.
has() {
	local t
	t=$(<"$1")
	[[ $t == *"$2"* ]]
}

# lacks FILE STRING: FILE does not contain STRING.
lacks() { ! has "$1" "$2"; }

# line FILE TEXT: FILE has a line that is exactly TEXT.
line() {
	local l
	while IFS= read -r l || [ -n "$l" ]; do
		[ "$l" = "$2" ] && return 0
	done <"$1"
	return 1
}

# The TPM double.
bin=$TMP_ROOT/bin
mkdir -p "$bin"
printf '%s\n' '#!/bin/sh' \
	'echo "tpm2_readpublic $* tcti=${TPM2TOOLS_TCTI:-}" >>"$FAKE_CALLS"' \
	'h=' \
	'while [ $# -gt 0 ]; do case $1 in -c) h=$2; shift ;; esac; shift; done' \
	'while read -r k _a; do [ "$k" = "$h" ] && { echo "name: fake"; exit 0; }; done <"$FAKE_TPM"' \
	'echo "ERROR: handle $h not loaded" >&2' \
	'exit 1' >"$bin/tpm2_readpublic"
printf '%s\n' '#!/bin/sh' \
	'echo "tpm2_createek $* tcti=${TPM2TOOLS_TCTI:-}" >>"$FAKE_CALLS"' \
	'h= g= u=' \
	'while [ $# -gt 0 ]; do case $1 in -c) h=$2; shift ;; -G) g=$2; shift ;; -u) u=$2; shift ;; esac; shift; done' \
	'echo "$u" >"$FAKE_CALLS.pub"' \
	'[ -z "${FAKE_CREATE_FAIL:-}" ] || exit 1' \
	'case $h in 0x81[89a-fA-F]?????) echo "ERROR: EvictControl at $h needs platform authorization" >&2; exit 1 ;; esac' \
	'while read -r k _a; do [ "$k" = "$h" ] && exit 1; done <"$FAKE_TPM"' \
	'echo "$h $g" >>"$FAKE_TPM"' \
	'[ -z "$u" ] || echo "public $h $g" >"$u"' >"$bin/tpm2_createek"
refused="tpm2_clear tpm2_evictcontrol tpm2_changeauth tpm2_nvdefine tpm2_nvundefine tpm2_nvwrite tpm2_nvread tpm2_nvreadpublic tpm2_nvincrement tpm2_nvextend tpm2_nvsetbits tpm2_nvwritelock tpm2_nvreadlock tpm2_nvcertify tpm2_nvundefinespecial"
for c in $refused; do
	printf '%s\n' '#!/bin/sh' 'echo "REFUSED ${0##*/} $*" >>"$FAKE_CALLS"' 'exit 1' >"$bin/$c"
done
chmod +x "$bin"/*

dev=$TMP_ROOT/tpmrm0
: >"$dev"
export FAKE_TPM=$TMP_ROOT/tpm-state FAKE_CALLS=$TMP_ROOT/calls

# fresh: an empty TPM and an empty call record.
fresh() {
	: >"$FAKE_TPM"
	: >"$FAKE_CALLS"
	rm -f "$FAKE_CALLS.pub"
}

# ek [ENV=VALUE...] -- ARG...: ftpm-ek-create under POSIX sh with the double on PATH.
ek() {
	local envs=()
	while [ "$1" != -- ]; do
		envs+=("$1")
		shift
	done
	shift
	run env -u TPM2TOOLS_TCTI PATH="$bin:$PATH" FTPM_EK_DEV="$dev" "${envs[@]}" sh "$SCRIPT" "$@"
}

# ncalls PREFIX: the number of recorded calls starting with PREFIX.
ncalls() {
	local l n=0
	while IFS= read -r l; do
		case $l in "$1"*) n=$((n + 1)) ;; esac
	done <"$FAKE_CALLS"
	echo "$n"
}

# nkeys: the number of keys in the TPM double.
nkeys() {
	local l n=0
	while IFS= read -r l; do n=$((n + 1)); done <"$FAKE_TPM"
	echo "$n"
}

no_refused() { [ "$(ncalls REFUSED)" -eq 0 ]; }
no_calls() { [ ! -s "$FAKE_CALLS" ]; }

# First boot: one create at the given handle with the given algorithm.
fresh
ek -- "$H1" rsa2048
check "first boot creates the EK" 0 "created the rsa2048 endorsement key at $H1"
expect "first boot: exactly one tpm2_createek" test "$(ncalls tpm2_createek)" -eq 1
expect "first boot: the create names the handle and algorithm" has "$FAKE_CALLS" "tpm2_createek -c $H1 -G rsa2048 -u "
expect "first boot: the key is at the handle" line "$FAKE_TPM" "$H1 rsa2048"
expect "first boot: the handle is read back after the create" test "$(ncalls tpm2_readpublic)" -eq 2
expect "first boot: the tools use the checked device" has "$FAKE_CALLS" "tcti=device:$dev"
pubf=$(<"$FAKE_CALLS.pub")
expect "first boot: the public key went to a temporary file" test -n "$pubf"
expect "first boot: the temporary file is removed" test ! -e "$pubf"
expect "first boot: no refused command ran" no_refused

# only_tcti TCTI: every recorded call ran with TPM2TOOLS_TCTI=TCTI, and one call at least.
only_tcti() {
	local l n=0
	while IFS= read -r l; do
		[[ $l == *" tcti=$1" ]] || return 1
		n=$((n + 1))
	done <"$FAKE_CALLS"
	[ "$n" -gt 0 ]
}
# A caller's TCTI: the script pins the tools to the device it checked (tenant-pr510 F2).
fresh
ek TPM2TOOLS_TCTI=mssim:host=example -- "$H1" rsa2048
check "a caller's TCTI: first boot creates the EK" 0 "created the rsa2048 endorsement key at $H1"
expect "a caller's TCTI: every call uses the checked device" only_tcti "device:$dev"
: >"$FAKE_CALLS"
ek TPM2TOOLS_TCTI=mssim:host=example -- "$H1" rsa2048
check "a caller's TCTI: second boot exits 0" 0 "a key is at $H1; nothing created"
expect "a caller's TCTI: the second boot's read uses the checked device" only_tcti "device:$dev"
printf '%s\n' "tpm2_readpublic -c $H1 tcti=mssim:host=example" >>"$FAKE_CALLS"
expect "negative: a call with another TCTI is caught" test -n "$(only_tcti "device:$dev" || echo caught)"

# Second boot: the key is there; nothing is created or written.
: >"$FAKE_CALLS"
ek -- "$H1" rsa2048
check "second boot exits 0" 0 "a key is at $H1; nothing created"
expect "second boot: no tpm2_createek" test "$(ncalls tpm2_createek)" -eq 0
expect "second boot: one key, unchanged" test "$(nkeys)" -eq 1
expect "second boot: no refused command ran" no_refused

# Another handle on a TPM that holds a key elsewhere: created there, the first kept.
: >"$FAKE_CALLS"
ek -- "$H2" ecc256
check "ecc256 at another handle is created" 0 "created the ecc256 endorsement key at $H2"
expect "ecc256: the first key is kept" line "$FAKE_TPM" "$H1 rsa2048"
expect "ecc256: the new key is at its handle" line "$FAKE_TPM" "$H2 ecc256"
expect "ecc256: no refused command ran" no_refused

# No device: fail, no TPM command.
fresh
ek FTPM_EK_DEV="$TMP_ROOT/absent" -- "$H1" rsa2048
check "a missing device fails" nonzero "no TPM device $TMP_ROOT/absent"
expect "a missing device: no TPM command" no_calls
expect "a missing device: no key" test "$(nkeys)" -eq 0

# A failed create: non-zero exit (the oneshot unit fails), no key, no refused command.
fresh
ek FAKE_CREATE_FAIL=1 -- "$H1" rsa2048
check "a failed create exits non-zero" nonzero "tpm2_createek failed at $H1"
expect "a failed create: one attempt" test "$(ncalls tpm2_createek)" -eq 1
expect "a failed create leaves no key" test "$(nkeys)" -eq 0
expect "a failed create: the temporary file is removed" test ! -e "$(<"$FAKE_CALLS.pub")"
expect "a failed create: no refused command ran" no_refused

# Refused arguments, before any TPM command.
refuse() { # refuse NAME TEXT ARG...
	local name=$1 text=$2
	shift 2
	fresh
	ek -- "$@"
	check "refused: $name" nonzero "$text"
	expect "refused: $name: no TPM command" no_calls
}
refuse "no arguments" usage
refuse "one argument" usage "$H1"
refuse "three arguments" usage "$H1" rsa2048 extra
refuse "a transient handle" "not an owner persistent handle" 0x80000000 rsa2048
refuse "an NV index" "not an owner persistent handle" 0x01c00002 rsa2048
refuse "below the range" "not an owner persistent handle" 0x80ffffff rsa2048
refuse "above the range" "not an owner persistent handle" 0x82000000 rsa2048
refuse "a short handle" "not an owner persistent handle" 0x8100000 rsa2048
refuse "a long handle" "not an owner persistent handle" 0x810000000 rsa2048
refuse "a decimal handle" "not an owner persistent handle" 2164260864 rsa2048
refuse "a non-hex handle" "not an owner persistent handle" 0x8100000g rsa2048
refuse "an empty handle" "not an owner persistent handle" "" rsa2048
refuse "rsa3072" "not rsa2048 or ecc256" "$H1" rsa3072
refuse "ecc384" "not rsa2048 or ecc256" "$H1" ecc384
refuse "upper case" "not rsa2048 or ecc256" "$H1" RSA2048
refuse "an empty algorithm" "not rsa2048 or ecc256" "$H1" ""
fresh
ek FTPM_EK_DEV="$TMP_ROOT/absent" -- 0x80000000 rsa2048
check "a bad handle is refused before the device check" nonzero "not an owner persistent handle"
fresh
ek -- 0x817FFFFF rsa2048
check "the top owner handle, upper-case hex, is created" 0 "created the rsa2048 endorsement key at 0x817FFFFF"
expect "the top owner handle: the key is at it" line "$FAKE_TPM" "0x817FFFFF rsa2048"

# Platform persistent handles (0x81800000 to 0x81FFFFFF): tpm2_createek persists with
# owner authorization, which a TPM refuses there, so they are refused before any command.
refuse "the first platform handle" "is a platform persistent handle" 0x81800000 rsa2048
refuse "a platform handle" "is a platform persistent handle" "0x81ff${H1#0x8100}" ecc256
refuse "the top platform handle, upper case" "is a platform persistent handle" 0x81FFFFFF rsa2048
# The double enforces the hierarchy boundary as a TPM does: an owner-authorized persist
# into the platform range fails and leaves no key.
fresh
run env PATH="$bin:$PATH" tpm2_createek -c 0x81800000 -G rsa2048 -u "$TMP_ROOT/pub"
check "the double refuses an owner persist at 0x81800000" nonzero "needs platform authorization"
expect "the double: no key in the platform range" test "$(nkeys)" -eq 0
run env PATH="$bin:$PATH" tpm2_createek -c 0x817FFFFF -G rsa2048 -u "$TMP_ROOT/pub"
check "the double persists at 0x817FFFFF" 0
expect "the double: the key at 0x817FFFFF" line "$FAKE_TPM" "0x817FFFFF rsa2048"

# The script names no refused command and is POSIX sh.
for c in tpm2_clear tpm2_evictcontrol tpm2_changeauth tpm2_nv; do
	expect "the script does not name $c" lacks "$SCRIPT" "$c"
done
expect "the script is POSIX sh" line "$SCRIPT" '#!/bin/sh'

# The unit: a oneshot on the TPM ordering point, failing when the script fails.
for l in Wants=trusted-imx95-tpm.target After=trusted-imx95-tpm.target Type=oneshot \
	RemainAfterExit=yes WantedBy=multi-user.target \
	'ExecStart=@SBINDIR@/ftpm-ek-create @EK_HANDLE@ @EK_ALG@'; do
	expect "the unit has $l" line "$UNIT" "$l"
done
# unit_deps FILE: the Wants=, Requires=, After= and BindsTo= lines, without the target.
unit_deps() {
	local l
	while IFS= read -r l; do
		case $l in
		Wants=trusted-imx95-tpm.target | After=trusted-imx95-tpm.target) ;;
		Wants=* | Requires=* | After=* | BindsTo=* | Requisite=*) echo "$l" ;;
		esac
	done <"$1"
}
expect "the unit hangs on the TPM target only" test -z "$(unit_deps "$UNIT")"
expect "the unit names no handle" lacks "$UNIT" 0x

# The recipe substitutes the two values and the sbin path, runs the unit, needs tpm2-tools.
# shellcheck disable=SC2016 # bitbake variables, literal
for l in "        -e 's,@EK_HANDLE@,\${TRUSTED_IMX95_FTPM_EK_HANDLE},g' \\" \
	"        -e 's,@EK_ALG@,\${TRUSTED_IMX95_FTPM_EK_ALG},g' \\" \
	"    sed -e 's,@SBINDIR@,\${sbindir},g' \\" \
	'SYSTEMD_SERVICE:${PN} = "trusted-imx95-ftpm-ek.service"' \
	'RDEPENDS:${PN} = "tpm2-tools"' \
	'    install -m 0755 ${UNPACKDIR}/ftpm-ek-create ${D}${sbindir}/ftpm-ek-create'; do
	expect "the recipe has: $l" line "$REC" "$l"
done

# assigns DIR: the non-comment lines under DIR that assign either variable.
assigns() {
	local f l re='^[[:space:]]*(export[[:space:]]+)?TRUSTED_IMX95_FTPM_EK_(HANDLE|ALG)[^[:space:]=]*[[:space:]]*[?:+.]*='
	while IFS= read -r f; do
		while IFS= read -r l || [ -n "$l" ]; do
			[[ $l =~ ^[[:space:]]*# ]] && continue
			if [[ $l =~ $re ]]; then echo "$f: $l"; fi
		done <"$f"
	done < <(find "$1" -type f | LC_ALL=C sort)
}
# Owner question 3, accepted (owner decision 1873, queue item 456): the recipe's two defaults, and no other
# file under platform-image assigns either value.
want_assigns="$PI/recipes-security/ftpm/${NAME}_1.0.bb: TRUSTED_IMX95_FTPM_EK_HANDLE ??= \"0x81010001\"
$PI/recipes-security/ftpm/${NAME}_1.0.bb: TRUSTED_IMX95_FTPM_EK_ALG ??= \"rsa2048\""
expect "the recipe's defaults are 0x81010001 and rsa2048, set nowhere else" test "$(assigns "$PI")" = "$want_assigns"

# names DIR: the files under DIR, outside the recipe and its files, that name the package.
names() {
	local f
	while IFS= read -r f; do
		case $f in "$1/recipes-security/ftpm/$NAME"*) continue ;; esac
		if has "$f" "$NAME"; then echo "$f"; fi
	done < <(find "$1" -type f | LC_ALL=C sort)
}
expect "only the production image recipe names the package" test "$(names "$PI")" = "$PI/recipes-core/images/trusted-imx95-image.bb"
expect "the production image installs the package" line "$PI/recipes-core/images/trusted-imx95-image.bb" "IMAGE_INSTALL:append = \" $NAME\""

# The documents give the same handle and template.
for d in "$ROOT/docs/ftpm/README.md" "$ROOT/docs/ftpm/build.md"; do
	expect "$(basename "$d") gives the handle 0x81010001" has "$d" 0x81010001
	expect "$(basename "$d") gives the template rsa2048" has "$d" rsa2048
done

# The negatives: each check catches a broken copy of the layer.
neg=$TMP_ROOT/pi
cp -R "$PI" "$neg"
printf '%s\n' 'TRUSTED_IMX95_FTPM_EK_HANDLE ?= "0x81010002"' >>"$neg/recipes-security/ftpm/$NAME"_1.0.bb
expect "negative: a second default is caught" test "$(assigns "$neg")" != "$(assigns "$PI")"
cp "$REC" "$neg/recipes-security/ftpm/$NAME"_1.0.bb
printf '%s\n' 'TRUSTED_IMX95_FTPM_EK_ALG:pn-x = "ecc256"' >>"$neg/conf/layer.conf"
expect "negative: an override assignment in conf is caught" test "$(assigns "$neg")" != "$(assigns "$PI")"
cp "$PI/conf/layer.conf" "$neg/conf/layer.conf"
printf '%s\n' "IMAGE_INSTALL:append = \" $NAME\"" >>"$neg/conf/layer.conf"
expect "negative: a conf that installs it is caught" test "$(names "$neg")" != "$(names "$PI")"

# anon_of RECIPE OUT: the body of RECIPE's anonymous python, written to OUT.
anon_of() {
	local l started=0
	: >"$2"
	while IFS= read -r l || [ -n "$l" ]; do
		if [ "$started" -eq 0 ]; then
			[ "$l" = 'python () {' ] && started=1
			continue
		fi
		[ "$l" = '}' ] && break
		printf '%s\n' "$l" >>"$2"
	done <"$1"
}
# The recipe's anonymous python: it parses with both values, skips itself without either
# and fails the build on a malformed one.
anon=$TMP_ROOT/anon.py
anon_of "$REC" "$anon"
expect "the recipe has an anonymous python block" test -s "$anon"
pyrun='
import sys, textwrap
class SkipRecipe(Exception):
    pass
class Fatal(Exception):
    pass
def fatal(*args):
    raise Fatal(" ".join(str(a) for a in args))
class NS:
    pass
bb = NS(); bb.parse = NS(); bb.parse.SkipRecipe = SkipRecipe; bb.fatal = fatal
class D:
    def __init__(self, v):
        self.v = v
    def getVar(self, k):
        return self.v.get(k)
v = dict(a.split("=", 1) for a in sys.argv[2:])
src = textwrap.dedent(open(sys.argv[1]).read())
try:
    exec(src, {"bb": bb, "d": D(v)})
except SkipRecipe as e:
    print("skipped: %s" % e)
    sys.exit(3)
except Fatal as e:
    print("fatal: %s" % e)
    sys.exit(4)
print("parsed")
'
command -v python3 >/dev/null || fail "python3 is needed for the recipe parse check"
run python3 -c "$pyrun" "$anon" TRUSTED_IMX95_FTPM_EK_HANDLE="$H1" TRUSTED_IMX95_FTPM_EK_ALG=rsa2048
check "the recipe parses with both values" 0 parsed
run python3 -c "$pyrun" "$anon"
check "the recipe skips itself with neither value" 3 "skipped: TRUSTED_IMX95_FTPM_EK_HANDLE is not set"
run python3 -c "$pyrun" "$anon" TRUSTED_IMX95_FTPM_EK_ALG=rsa2048
check "the recipe skips itself without the handle" 3 "skipped: TRUSTED_IMX95_FTPM_EK_HANDLE is not set"
run python3 -c "$pyrun" "$anon" TRUSTED_IMX95_FTPM_EK_HANDLE="$H1"
check "the recipe skips itself without the algorithm" 3 "skipped: TRUSTED_IMX95_FTPM_EK_ALG is not set"
run python3 -c "$pyrun" "$anon" TRUSTED_IMX95_FTPM_EK_HANDLE= TRUSTED_IMX95_FTPM_EK_ALG=rsa2048
check "the recipe skips itself with an empty handle" 3 "skipped: TRUSTED_IMX95_FTPM_EK_HANDLE is not set"

# A set but malformed value fails the build at parse (tenant-pr510 F3), with the
# script's patterns: an owner persistent handle, rsa2048 or ecc256. A ',' would break
# the unit's sed in do_install.
run python3 -c "$pyrun" "$anon" TRUSTED_IMX95_FTPM_EK_HANDLE=0x81010001 TRUSTED_IMX95_FTPM_EK_ALG=rsa2048
check "the recipe parses with the decided values" 0 parsed
run python3 -c "$pyrun" "$anon" TRUSTED_IMX95_FTPM_EK_HANDLE=0x817fffff TRUSTED_IMX95_FTPM_EK_ALG=ecc256
check "the recipe parses with the last owner handle and ecc256" 0 parsed
run python3 -c "$pyrun" "$anon" TRUSTED_IMX95_FTPM_EK_HANDLE=0x817FFFFF TRUSTED_IMX95_FTPM_EK_ALG=rsa2048
check "the recipe parses with an upper-case handle" 0 parsed
# malformed NAME VAR VALUE: the recipe fails the build naming VAR.
malformed() {
	local h=0x81010001 a=rsa2048
	case $2 in
	*HANDLE) h=$3 ;;
	*ALG) a=$3 ;;
	esac
	run python3 -c "$pyrun" "$anon" TRUSTED_IMX95_FTPM_EK_HANDLE="$h" TRUSTED_IMX95_FTPM_EK_ALG="$a"
	check "the recipe refuses $1" 4 "fatal: $2 '$3'"
}
malformed "a platform handle" TRUSTED_IMX95_FTPM_EK_HANDLE 0x81800000
malformed "a short handle" TRUSTED_IMX95_FTPM_EK_HANDLE 0x8101000
malformed "a long handle" TRUSTED_IMX95_FTPM_EK_HANDLE 0x810100010
malformed "a handle with a ','" TRUSTED_IMX95_FTPM_EK_HANDLE 0x8101,001
malformed "a handle with a newline" TRUSTED_IMX95_FTPM_EK_HANDLE "0x81010001
"
malformed "an algorithm rsa4096" TRUSTED_IMX95_FTPM_EK_ALG rsa4096
malformed "an algorithm with a ','" TRUSTED_IMX95_FTPM_EK_ALG rsa2048,x
malformed "an upper-case algorithm" TRUSTED_IMX95_FTPM_EK_ALG RSA2048

# The production image refuses an EK other than the decided one; the debug image, which
# requires the production image recipe, may set another (Tenant follow-up on #613).
IMG=$PI/recipes-core/images/trusted-imx95-image.bb
img_anon=$TMP_ROOT/img-anon.py
anon_of "$IMG" "$img_anon"
expect "the production image recipe has an anonymous python block" test -s "$img_anon"
run python3 -c "$pyrun" "$img_anon" PN=trusted-imx95-image
check "production: the recipe's defaults parse" 0 parsed
run python3 -c "$pyrun" "$img_anon" PN=trusted-imx95-image TRUSTED_IMX95_FTPM_EK_HANDLE=0x81010001 TRUSTED_IMX95_FTPM_EK_ALG=rsa2048
check "production: the decided values parse" 0 parsed
run python3 -c "$pyrun" "$img_anon" PN=trusted-imx95-image TRUSTED_IMX95_FTPM_EK_HANDLE=0x81010002
check "production: another handle is refused" 3 "skipped: TRUSTED_IMX95_FTPM_EK_HANDLE is '0x81010002'" "needs '0x81010001'"
run python3 -c "$pyrun" "$img_anon" PN=trusted-imx95-image TRUSTED_IMX95_FTPM_EK_ALG=ecc256
check "production: ecc256 is refused" 3 "skipped: TRUSTED_IMX95_FTPM_EK_ALG is 'ecc256'" "needs 'rsa2048'"
run python3 -c "$pyrun" "$img_anon" PN=trusted-imx95-image TRUSTED_IMX95_FTPM_EK_HANDLE:pn-$NAME=0x81010002
check "production: another handle for the package alone is refused" 3 "skipped: TRUSTED_IMX95_FTPM_EK_HANDLE:pn-$NAME is '0x81010002'" "needs '0x81010001'"
run python3 -c "$pyrun" "$img_anon" PN=trusted-imx95-image TRUSTED_IMX95_FTPM_EK_ALG:pn-$NAME=ecc256
check "production: ecc256 for the package alone is refused" 3 "skipped: TRUSTED_IMX95_FTPM_EK_ALG:pn-$NAME is 'ecc256'" "needs 'rsa2048'"
run python3 -c "$pyrun" "$img_anon" PN=trusted-imx95-image-debug TRUSTED_IMX95_FTPM_EK_HANDLE=0x81010002 TRUSTED_IMX95_FTPM_EK_ALG=ecc256
check "debug: another handle and algorithm parse" 0 parsed

finish

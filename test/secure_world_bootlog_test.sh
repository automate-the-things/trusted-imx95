#!/usr/bin/env bash
# scripts/secure-world-bootlog-check.py: a captured boot log and runtime listing
# checked against secure-world/bsp.lock (docs/secure-world/board-check.md).
# Every fixture is written here at run time from short templates; the version
# tokens come from the lock this test reads. No committed capture, no board.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

CHK="$ROOT/scripts/secure-world-bootlog-check.py"
LOCK="$ROOT/secure-world/bsp.lock"

declare -A pin
while IFS='=' read -r name value; do
	case "$name" in
	LF_RELEASE | TFA_TAG | TFA_COMMIT | OPTEE_COMMIT) pin[$name]=$value ;;
	esac
done <"$LOCK"
for name in LF_RELEASE TFA_TAG TFA_COMMIT OPTEE_COMMIT; do
	[ -n "${pin[$name]:-}" ] || {
		echo "FAIL the lock names $name"
		exit 1
	}
done
# The OP-TEE revision the script records for the pinned OPTEE_COMMIT.
OPTEE_REV=4.10

# log <file> [key=value...]: a boot log from the template; each key overrides
# one line (bl31, core, warn, rev, init, extra), an empty value drops the line.
log() {
	local file=$1
	shift
	local bl31="NOTICE:  BL31: v2.14.0(release):${pin[TFA_TAG]}"
	local core="I/TC: OP-TEE version: ${pin[LF_RELEASE]} (gcc version 15.2.1) #1 aarch64"
	local warn=""
	local rev="[    1.000100] optee: revision $OPTEE_REV (${pin[OPTEE_COMMIT]:0:16})"
	local init="[    1.000200] optee: initialized driver"
	local extra=""
	local kv
	for kv in "$@"; do
		local "${kv%%=*}=${kv#*=}"
	done
	{
		[ -z "$bl31" ] || echo "$bl31"
		echo "NOTICE:  BL31: Built : 00:00:00, Jan  1 1970"
		[ -z "$core" ] || echo "$core"
		[ -z "$warn" ] || echo "$warn"
		[ -z "$core" ] || echo "I/TC: Primary CPU initializing"
		echo "[    0.000000] Booting Linux on physical CPU 0x0000000000 [0x412fd050]"
		echo "[    1.000000] optee: probing for conduit method."
		[ -z "$rev" ] || echo "$rev"
		[ -z "$init" ] || echo "$init"
		[ -z "$extra" ] || echo "$extra"
	} >"$TMP_ROOT/$file"
}

# runtime <file> [ls|pkcs11|xtest=<body>...]: a shell transcript; a section
# whose body is "-" is left out.
runtime() {
	local file=$1
	shift
	local ls_body pkcs11 xtest tpm kv
	ls_body=$(printf '%s\n' \
		"crw-rw---- 1 root teeclnt 247,  0 Jan  1 00:00 /dev/tee0" \
		"crw-rw---- 1 root tee     247, 16 Jan  1 00:00 /dev/teepriv0")
	pkcs11=$(printf '%s\n' "Available slots:" \
		"Slot 0 (0x0): OP-TEE PKCS11 TA - TEE UUID fd02c9da-306c-48c7-a49c-bbd827ae86ee" \
		"  token state:   uninitialized")
	xtest="-"
	tpm="-"
	for kv in "$@"; do
		case "$kv" in
		ls=*) ls_body=${kv#ls=} ;;
		pkcs11=*) pkcs11=${kv#pkcs11=} ;;
		xtest=*) xtest=${kv#xtest=} ;;
		tpm=*) tpm=${kv#tpm=} ;;
		esac
	done
	{
		[ "$ls_body" = - ] || printf '%s\n%s\n' "root@imx95:~# ls -l /dev/tee0 /dev/teepriv0" "$ls_body"
		[ "$pkcs11" = - ] || printf '%s\n%s\n' "\$ pkcs11-tool --module /usr/lib/libckteec.so.0 --list-slots" "$pkcs11"
		[ "$xtest" = - ] || printf '%s\n%s\n' "\$ xtest -l 0" "$xtest"
		[ "$tpm" = - ] || printf '%s\n' "$tpm"
	} >"$TMP_ROOT/$file"
}

bootlog() {
	run python3 "$CHK" --lock "$LOCK" --log "$TMP_ROOT/$1" ${2:+--runtime "$TMP_ROOT/$2"}
}

log good.log
runtime good.rt
bootlog good.log good.rt
check "a good log and runtime pass, xtest not captured is a SKIP" 0 \
	"PASS bl31-version: BL31 v2.14.0(release):${pin[TFA_TAG]} matches the lock" \
	"PASS optee-version:" "PASS optee-insecure:" "INFO optee-debug-markers: 0 debug" \
	"PASS optee-driver:" "PASS tee-devices:" "PASS pkcs11-slot: 1 of 1 slot(s)" \
	"SKIP xtest: not captured" "SUMMARY secure-world-bootlog: PASS; skipped: xtest"

log level0.log core= bl31="NOTICE:  BL31: v2.14.0(release):${pin[TFA_COMMIT]:0:7}"
runtime xtest.rt xtest="$(printf '%s\n' "23495 subtests of which 0 failed" "103 test cases of which 0 failed")"
bootlog level0.log xtest.rt
check "log level 0: the driver build id names OP-TEE, the warning check is a SKIP" 0 \
	"PASS bl31-version: BL31 v2.14.0(release):${pin[TFA_COMMIT]:0:7}" \
	"PASS optee-version: driver revision $OPTEE_REV" "SKIP optee-insecure: OP-TEE printed no info-level core line" \
	"INFO xtest: 23495 subtests of which 0 failed; 103 test cases of which 0 failed" \
	"SUMMARY secure-world-bootlog: PASS; skipped: optee-insecure"

log ta-only.log core= bl31="NOTICE:  BL31: v2.14.0(release):${pin[TFA_COMMIT]:0:7}" \
	extra="$(printf '%s\n' "I/TA: PKCS11 TA loaded" "D/TA: entry_open_session" "F/TA: ta_entry")"
bootlog ta-only.log good.rt
check "TA traces alone do not show the core's warning could print: still a SKIP" 0 \
	"SKIP optee-insecure: OP-TEE printed no info-level core line" \
	"SUMMARY secure-world-bootlog: PASS; skipped: optee-insecure, xtest"

log debug.log extra="D/TC:0 0 call_initcalls:43 level 1"
bootlog debug.log
check "debug-level OP-TEE lines are counted as INFO" 0 "INFO optee-debug-markers: 1 debug or flow-level"

bootlog good.log
check "no runtime file: the runtime checks are named SKIPs" 0 \
	"SKIP tee-devices: no --runtime file" "SKIP pkcs11-slot: no --runtime file" "SKIP xtest: not captured" \
	"SUMMARY secure-world-bootlog: PASS; skipped: tee-devices, pkcs11-slot, xtest"

runtime nols.rt ls=-
bootlog good.log nols.rt
check "a runtime file without the ls section skips tee-devices" 0 "SKIP tee-devices: no 'ls -l" \
	"skipped: tee-devices, xtest"

# Mutants: each one must FAIL its check and the summary.
log other-tag.log bl31="NOTICE:  BL31: v2.12.0(release):lf-6.12.20-2.0.0"
bootlog other-tag.log good.rt
check "BL31 from another tag fails" 1 "FAIL bl31-version: BL31 build lf-6.12.20-2.0.0 (v2.12.0)" \
	"SUMMARY secure-world-bootlog: FAIL"

log other-commit.log bl31="NOTICE:  BL31: v2.14.0(release):lf-6.18.37-2.1.0-3-g0123456"
bootlog other-commit.log good.rt
check "BL31 from another commit fails" 1 "FAIL bl31-version:"

log dirty.log bl31="NOTICE:  BL31: v2.14.0(release):${pin[TFA_TAG]}-dirty"
bootlog dirty.log good.rt
check "BL31 from a modified tree fails" 1 "FAIL bl31-version:" "built from a modified tree"

log no-bl31.log bl31=
bootlog no-bl31.log good.rt
check "no BL31 banner fails" 1 "FAIL bl31-version: no BL31 version banner"

log optee-rev.log core= rev="[    1.000100] optee: revision 4.4 (${pin[OPTEE_COMMIT]:0:16})"
bootlog optee-rev.log good.rt
check "OP-TEE of another revision fails" 1 "FAIL optee-version: driver revision 4.4"

log optee-id.log core= rev="[    1.000100] optee: revision $OPTEE_REV (00000000deadbeef)"
bootlog optee-id.log good.rt
check "OP-TEE of another commit (driver build id) fails" 1 "FAIL optee-version: driver build id 00000000deadbeef"

log optee-core.log core="I/TC: OP-TEE version: 4.4.0-12-gabcdef0 (gcc) #1 aarch64"
bootlog optee-core.log good.rt
check "an OP-TEE core banner of another version fails" 1 "FAIL optee-version: core 4.4.0-12-gabcdef0"

log optee-none.log core= rev="[    1.000100] optee: revision $OPTEE_REV"
bootlog optee-none.log good.rt
check "no line naming the OP-TEE commit fails" 1 "FAIL optee-version: no OP-TEE version line"

log insecure.log warn="I/TC: WARNING: configuration might be insecure"
bootlog insecure.log good.rt
check "the insecure-configuration warning fails" 1 "FAIL optee-insecure: OP-TEE printed its insecure-configuration warning 1"

log noprobe.log init=
bootlog noprobe.log good.rt
check "no optee probe fails" 1 "FAIL optee-driver: no 'optee: initialized driver' line"

log probefail.log init="[    1.000200] optee: probe of firmware:optee failed with error -22"
bootlog probefail.log good.rt
check "an optee probe failure fails" 1 "FAIL optee-driver: the optee driver reports:"

runtime notee0.rt ls="$(printf '%s\n' "ls: cannot access '/dev/tee0': No such file or directory" \
	"crw-rw---- 1 root tee 247, 16 Jan  1 00:00 /dev/teepriv0")"
bootlog good.log notee0.rt
check "/dev/tee0 missing fails" 1 "FAIL tee-devices: /dev/tee0 not listed"

runtime blktee.rt ls="$(printf '%s\n' "brw-rw---- 1 root tee 247, 0 Jan  1 00:00 /dev/tee0" \
	"crw-rw---- 1 root tee 247, 16 Jan  1 00:00 /dev/teepriv0")"
bootlog good.log blktee.rt
check "/dev/tee0 not a character device fails" 1 "FAIL tee-devices: /dev/tee0 is not a character device"

runtime noslot.rt pkcs11="$(printf '%s\n' "Available slots:" "No slots.")"
bootlog good.log noslot.rt
check "no PKCS#11 slot fails" 1 "FAIL pkcs11-slot: no slot of 0 names OP-TEE's PKCS#11 TA"

runtime otherslot.rt pkcs11="$(printf '%s\n' "Available slots:" "Slot 0 (0x0): SoftHSM slot ID 0x0" \
	"  token model        : SoftHSM v2")"
bootlog good.log otherslot.rt
check "a PKCS#11 slot of another token fails" 1 "FAIL pkcs11-slot: no slot of 1 names"

# ftpm-device (#377 slice 8): the TPM part the capture script writes with --ta,
# each command followed by its 'exit status: <n>' line.
LS3=$(printf '%s\n' \
	"crw-rw---- 1 root teeclnt 247,  0 Jan  1 00:00 /dev/tee0" \
	"crw-rw---- 1 root tee     247, 16 Jan  1 00:00 /dev/teepriv0" \
	"crw-rw---- 1 tss  tss     253, 65536 Jan  1 00:00 /dev/tpmrm0" \
	"exit status: 0")
tpm_part() {
	printf '%s\n' "\$ tpm2_getrandom -T device:/dev/tpmrm0 --hex 16" "0123456789abcdef0123456789abcdef" \
		"exit status: $1" "\$ tpm2_getcap -T device:/dev/tpmrm0 properties-fixed" \
		"TPM2_PT_FAMILY_INDICATOR:" "  raw: 0x322E3000" "  value: \"2.0\"" "exit status: $2"
}
runtime tpm.rt ls="$LS3" tpm="$(tpm_part 0 0)"
bootlog good.log tpm.rt
check "ftpm-device: /dev/tpmrm0 listed and both TPM reads succeeded passes" 0 \
	"PASS tee-devices:" "PASS ftpm-device: /dev/tpmrm0 is a character device; tpm2_getrandom and tpm2_getcap exited 0" \
	"SUMMARY secure-world-bootlog: PASS; skipped: xtest"
runtime tpmfail.rt ls="$LS3" tpm="$(tpm_part 0 1)"
bootlog good.log tpmfail.rt
check "ftpm-device: a failed TPM read fails" 1 "FAIL ftpm-device: tpm2_getcap exited 1" \
	"SUMMARY secure-world-bootlog: FAIL"
bootlog good.log good.rt
check "ftpm-device: no TPM part is a SKIP" 0 "SKIP ftpm-device: no TPM part in the runtime file" \
	"SUMMARY secure-world-bootlog: PASS; skipped: xtest, ftpm-device"

# --driver-only (#377 slice 8): the kernel log alone (the capture's dmesg.txt),
# the Linux optee driver's probe and revision lines; no firmware or runtime
# check runs.
dmesg() {
	local file=$1
	shift
	local rev="[    1.000100] optee: revision $OPTEE_REV (${pin[OPTEE_COMMIT]:0:16})"
	local init="[    1.000200] optee: initialized driver"
	local kv
	for kv in "$@"; do
		local "${kv%%=*}=${kv#*=}"
	done
	{
		echo "[    0.000000] Booting Linux on physical CPU 0x0000000000 [0x412fd050]"
		echo "[    1.000000] optee: probing for conduit method."
		[ -z "$rev" ] || echo "$rev"
		[ -z "$init" ] || echo "$init"
	} >"$TMP_ROOT/$file"
}
driver() { run python3 "$CHK" --lock "$LOCK" --driver-only --log "$TMP_ROOT/$1"; }
# no_firmware_checks <name>: the last run named no check outside the driver's.
no_firmware_checks() {
	local name
	for name in bl31-version optee-version optee-insecure optee-debug-markers tee-devices pkcs11-slot \
		xtest ftpm-device; do
		if [[ "$OUT" == *"$name"* ]]; then
			fail "$1: the output names $name"
			return
		fi
	done
	pass "$1: no firmware or runtime check ran"
}

dmesg good.dmesg
driver good.dmesg
check "--driver-only: the probe line and the lock's revision pass" 0 "PASS optee-driver:" \
	"PASS optee-driver-revision: driver revision $OPTEE_REV (${pin[OPTEE_COMMIT]:0:16}) matches the lock" \
	"SUMMARY secure-world-bootlog: PASS"
no_firmware_checks "--driver-only on a good log"
if [[ "$OUT" == *"skipped:"* ]]; then
	fail "--driver-only skips nothing"
else
	pass "--driver-only skips nothing"
fi

dmesg noid.dmesg rev="[    1.000100] optee: revision $OPTEE_REV"
driver noid.dmesg
check "--driver-only: the lock's revision without a build id fails" 1 \
	"FAIL optee-driver-revision: driver revision $OPTEE_REV names no commit (no build id)" \
	"SUMMARY secure-world-bootlog: FAIL"

dmesg zeroid.dmesg rev="[    1.000100] optee: revision $OPTEE_REV (0000000000000000)"
driver zeroid.dmesg
check "--driver-only: the lock's revision with a zero build id fails" 1 \
	"FAIL optee-driver-revision: driver revision $OPTEE_REV names no commit (build id 0000000000000000)" \
	"SUMMARY secure-world-bootlog: FAIL"

dmesg mixedid.dmesg rev="[    1.000100] optee: revision $OPTEE_REV (${pin[OPTEE_COMMIT]:0:16})"$'\n'"[    1.000150] optee: revision $OPTEE_REV"
driver mixedid.dmesg
check "--driver-only: a good revision line and one without a build id fail" 1 \
	"FAIL optee-driver-revision: driver revision $OPTEE_REV names no commit (no build id)" \
	"SUMMARY secure-world-bootlog: FAIL"

driver good.log
check "--driver-only on a whole console log checks the driver lines only" 0 "PASS optee-driver:" \
	"PASS optee-driver-revision:" "SUMMARY secure-world-bootlog: PASS"
no_firmware_checks "--driver-only on a console log"

dmesg noinit.dmesg init=
driver noinit.dmesg
check "--driver-only: no init line fails" 1 "FAIL optee-driver: no 'optee: initialized driver' line" \
	"SUMMARY secure-world-bootlog: FAIL"
no_firmware_checks "--driver-only on a log without the init line"

dmesg probefail.dmesg init="[    1.000200] optee: probe of firmware:optee failed with error -22"
driver probefail.dmesg
check "--driver-only: a driver failure line fails" 1 "FAIL optee-driver: the optee driver reports:" \
	"SUMMARY secure-world-bootlog: FAIL"

dmesg norev.dmesg rev=
driver norev.dmesg
check "--driver-only: no revision line fails" 1 "FAIL optee-driver-revision: no 'optee: revision' line" \
	"SUMMARY secure-world-bootlog: FAIL"

dmesg otherrev.dmesg rev="[    1.000100] optee: revision 4.4 (${pin[OPTEE_COMMIT]:0:16})"
driver otherrev.dmesg
check "--driver-only: another revision fails" 1 "FAIL optee-driver-revision: driver revision 4.4" \
	"SUMMARY secure-world-bootlog: FAIL"

dmesg otherid.dmesg rev="[    1.000100] optee: revision $OPTEE_REV (00000000deadbeef)"
driver otherid.dmesg
check "--driver-only: a build id of another commit fails" 1 \
	"FAIL optee-driver-revision: driver build id 00000000deadbeef" "SUMMARY secure-world-bootlog: FAIL"

: >"$TMP_ROOT/empty.dmesg"
driver empty.dmesg
check "--driver-only: an empty log exits 2" 2 "secure-world-bootlog-check: log:" "is empty"
run python3 "$CHK" --lock "$LOCK" --driver-only --log "$TMP_ROOT/good.dmesg" --runtime "$TMP_ROOT/good.rt"
check "--driver-only with --runtime is a usage error" 2 "--driver-only"

# Usage and input errors exit 2.
run python3 "$CHK"
check "no --log is a usage error" 2 "--log"
run python3 "$CHK" --log "$TMP_ROOT/good.log" --bogus
check "an unknown option is a usage error" 2 "unrecognized arguments"
run python3 "$CHK" --lock "$LOCK" --log "$TMP_ROOT/missing.log"
check "an unreadable log exits 2" 2 "secure-world-bootlog-check: log:"
run python3 "$CHK" --lock "$LOCK" --log "$TMP_ROOT/good.log" --runtime "$TMP_ROOT/missing.rt"
check "an unreadable runtime file exits 2" 2 "secure-world-bootlog-check: runtime:"
printf 'TFA_TAG=%s\n' "${pin[TFA_TAG]}" >"$TMP_ROOT/short.lock"
run python3 "$CHK" --lock "$TMP_ROOT/short.lock" --log "$TMP_ROOT/good.log"
check "a lock without the pins exits 2" 2 "no LF_RELEASE"
run python3 "$CHK" --help
check "--help prints the usage" 0 "usage: secure-world-bootlog-check.py" "--runtime"
(cd "$ROOT" && python3 "$CHK" --log "$TMP_ROOT/good.log" >"$TMP_ROOT/default.out" 2>&1)
RC=$?
OUT=$(<"$TMP_ROOT/default.out")
check "--lock defaults to secure-world/bsp.lock" 0 "PASS bl31-version:"

finish

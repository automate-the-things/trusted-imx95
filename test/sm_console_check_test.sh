#!/usr/bin/env bash
# test/sm_console_check_test.sh: scripts/sm-console-check.py and its make target
# on made-up captures, with the real child checkers. Every capture is written
# here at run time; no board and no serial port is used.
set -uo pipefail
# The last command of a pipeline runs in this shell, so that capture can set C.
shopt -s lastpipe
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

T=$TMP_ROOT
CHK=$ROOT/scripts/sm-console-check.py
unset SM_CONSOLE_STEP SM_CONSOLE_CAPTURE SM_CONSOLE_IMAGE_OUT SM_CONSOLE_PROOF
BEFORE=$(git -C "$ROOT" status --porcelain) || fail "git status of the work tree"

# --- copies of the scripts ----------------------------------------------------

# scripts_copy <directory>: the checkers and the files they read.
scripts_copy() {
	mkdir -p "$1/secure-world" "$1/platform-image/files/wic" "$1/docs/platform-image"
	cp -R "$ROOT/scripts" "$1/"
	rm -rf "${1:?}/scripts/__pycache__"
	cp "$ROOT/secure-world/bsp.lock" "$1/secure-world/"
	cp "$ROOT/platform-image/files/wic/trusted-imx95.wks.in" "$1/platform-image/files/wic/"
	cp "$ROOT/docs/platform-image/board-boot.md" "$1/docs/platform-image/"
}

# edit <file> <old> <new>: replace a text that must be there.
edit() {
	python3 -I -c '
import sys
path, old, new = sys.argv[1:]
text = open(path, encoding="utf-8").read()
if old not in text:
    sys.exit(f"{path} does not hold {old!r}")
open(path, "w", encoding="utf-8").write(text.replace(old, new))
' "$@" || fail "edit of a scratch copy" "$2"
}

# The rules are tested on a copy with made-up tables: they do not depend on
# which entries the real tables have.
scripts_copy "$T/filled"
FILLED=$T/filled/scripts/sm-console-check.py
python3 -I - "$FILLED" <<'EOF' || fail "the tables of the scratch copy are filled"
import re, sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
tables = {
    "B4_EXPECTED": '{"b4-wdog": ("unitdog", 7, "made up"), "b4-lockup": ("unitlock", None, "made up")}',
    "ELE_NAMES": '(("unit-ele", "made up"),)',
    "ELE_ERRORS": '(("unitfault", "made up"),)',
    "V2X_NAMES": '(("unit-v2x", "made up"),)',
    "V2X_ERRORS": '(("unitfault", "made up"),)',
}
for name, value in tables.items():
    text, n = re.subn(rf"^{name} = .*?(?=\n(?:[A-Z#\n]|\Z))", lambda _: f"{name} = {value}", text,
                      flags=re.MULTILINE | re.DOTALL)
    if n != 1:
        sys.exit(f"{name}: {n} places")
open(path, "w", encoding="utf-8").write(text)
EOF

# table <checker> <python expression on the module m>
table() {
	python3 -I -B -c '
import importlib.util, sys
spec = importlib.util.spec_from_file_location("checker", sys.argv[1])
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
print(eval(sys.argv[2]))
' "$1" "$2"
}

# --- the logs -----------------------------------------------------------------

declare -A pin
while IFS='=' read -r name value; do
	case "$name" in LF_RELEASE | TFA_TAG | OPTEE_COMMIT) pin[$name]=$value ;; esac
done <"$ROOT/secure-world/bsp.lock"
[ -n "${pin[LF_RELEASE]:-}" ] && [ -n "${pin[TFA_TAG]:-}" ] && [ -n "${pin[OPTEE_COMMIT]:-}" ] ||
	fail "the lock names its pins"
partuuid=
fsuuid=
while IFS= read -r line; do
	case "$line" in "part / "*) ;; *) continue ;; esac
	read -r -a words <<<"$line"
	for ((i = 0; i + 1 < ${#words[@]}; i++)); do
		case "${words[i]}" in --uuid) partuuid=${words[i + 1]} ;; --fsuuid) fsuuid=${words[i + 1]} ;; esac
	done
done <"$ROOT/platform-image/files/wic/trusted-imx95.wks.in"

rel=6.18.37-lf-unit
mkdir "$T/out"
printf '%s\n' '# platform-image build-info' 'machine=imx95-19x19-lpddr5-frdm-pro' >"$T/out/build-info.txt"
printf '%s\n' "kernel-$rel imx95 $rel" >"$T/out/trusted-imx95-image.rootfs.manifest"

banner() { echo "NOTICE:  BL31: v2.14.0(release):${pin[TFA_TAG]}"; }
reason() { echo "[    0.512345] imx-sm-misc scmi_dev.5: SYS Boot reason: $1, origin: -1, errid: $2"; }
firmware() {
	echo 'U-Boot SPL 2026.04'
	banner
	echo "I/TC: OP-TEE version: ${OPTEE:-${pin[LF_RELEASE]}} (gcc version 15.2.1) #1 aarch64"
	echo 'I/TC: Primary CPU initializing'
}
linux() {
	echo '[    0.000000] Booting Linux on physical CPU 0x0000000000 [0x412fd050]'
	echo "[    0.000000] Linux version $rel (oe-user@oe-host) (aarch64-poky-linux-gcc) #1 SMP PREEMPT"
	if [ "$1" = ram ]; then
		echo '[    0.000000] Kernel command line: console=ttyLP0,115200 rdinit=/init rootwait'
	else
		echo "[    0.000000] Kernel command line: console=ttyLP0,115200 root=PARTUUID=$partuuid rootwait ro"
	fi
	reason por -1
	echo '[    1.000000] optee: probing for conduit method.'
	echo "[    1.000100] optee: revision 4.10 (${pin[OPTEE_COMMIT]:0:16})"
	[ -n "${NO_DRIVER:-}" ] || echo '[    1.000200] optee: initialized driver'
	echo '[    1.100000] unit-ele: ready'
	if [ "$1" = ram ]; then
		echo '[    1.200000] Unpacking initramfs...'
		echo '[    1.500000] Freeing initrd memory: 40960K'
		echo '[    1.900000] Run /init as init process'
	else
		echo '[    2.100000] mmc1: new ultra high speed SDR104 SDHC card at address aaaa'
		echo "[    2.400000] EXT4-fs (mmcblk1p2): mounted filesystem $fsuuid ro with ordered data mode. Quota mode: none."
		echo '[    2.401000] VFS: Mounted root (ext4 filesystem) readonly on device 179:98.'
		echo '[    2.410000] Run /sbin/init as init process'
	fi
	echo '[    2.600000] systemd[1]: systemd 257.1 running in system mode (+PAM +AUDIT +SELINUX)'
	printf '[  \e[0;32m  OK  \e[0m] Reached target multi-user.target - Multi-User System.\r\n'
	echo 'trusted-imx95 login: '
}
boot() { firmware && linux "$1"; }

DEV=/dev/serial/by-id/usb-unit-if02
# capture <name> <step> <route> [sm device] [sm baud]: a capture directory, its
# Cortex-A55 log from standard input and an empty System Manager log. C names it.
capture() {
	C=$T/$1
	mkdir "$C"
	cat >"$C/ap-console.log"
	: >"$C/sm-console.log"
	printf '%s\n' "step=$2" "route=$3" "sm=${4:-$DEV}" ap=/dev/serial/by-id/usb-unit-if00 "sm_baud=${5:-115200}" \
		ap_baud=115200 seconds=60 start=1970-01-01T00:00:00Z sm_status=ok ap_status=ok \
		end=1970-01-01T00:01:00Z >"$C/capture.txt"
	echo 'made up, not a reading of a board' >"$C/fuses-before.txt"
	cp "$C/fuses-before.txt" "$C/fuses-after.txt"
}
# again <name>: C is a copy of the capture C.
again() {
	cp -R "$C" "$T/$1"
	C=$T/$1
}
# drop <key>: capture.txt of C without the key.
drop() {
	grep -v "^$1=" "$C/capture.txt" >"$T/record"
	cp "$T/record" "$C/capture.txt"
}
# judge <step> [argument]...: the filled copy on C; real: the real script.
judge() { run python3 -I "$FILLED" --capture "$C" --step "$@"; }
real() { run python3 -I "$CHK" --capture "$C" --step "$@"; }
b1() { judge b1 --image-out "$T/out"; }
unknown() { check "$1" 1 "${@:2}" "SUMMARY sm-console $STEP: UNKNOWN"; }
failed() { check "$1" 1 "${@:2}" "SUMMARY sm-console $STEP: FAIL"; }

# --- step b1 --------------------------------------------------------------------

STEP=b1
boot ram | capture good b1 ram
GOOD=$C
b1
check "b1 on the RAM route passes" 0 "PASS capture: " "PASS fuses-unchanged: " "PASS b1-system-manager: " \
	"PASS b1-secure-world: " "not judged: tee-devices, pkcs11-slot, xtest, ftpm-device" "PASS b1-linux: " \
	"PASS b1-ele-error: no error line; 1 line(s)" "PASS b1-v2x-error: no error line; 0 line(s)" \
	"SUMMARY sm-console b1: PASS"
real b1 --image-out "$T/out"
expect_out "the real script judges the same log" "PASS b1-secure-world: " && pass "the real script: b1-secure-world"
expect_out "the real script judges the same log" "PASS b1-linux: " && pass "the real script: b1-linux"
for part in ELE V2X; do
	if [ "$(table "$CHK" "bool(m.${part}_NAMES and m.${part}_ERRORS)")" = True ]; then want=PASS; else want=UNKNOWN; fi
	expect_out "the real $part list" "$want b1-${part,,}-error: " && pass "the real script: the $part check is $want"
done

boot media | capture media b1 media
b1
check "b1 from a microSD is only observed" 3 "PASS b1-linux: " "SUMMARY sm-console b1: OBSERVED"

C=$GOOD
judge b1
unknown "b1 without --image-out" "UNKNOWN b1-linux: no --image-out"
judge b1 --image-out "$T/no-such"
unknown "b1 with an --image-out that is not there" "UNKNOWN b1-linux: "

# The child prints SKIP only for other lines, so a copy of it answers SKIP here.
cp -R "$T/filled" "$T/skip"
edit "$T/skip/scripts/secure-world-bootlog-check.py" 'out("PASS", "optee-driver"' 'out("SKIP", "optee-driver"'
run python3 -I "$T/skip/scripts/sm-console-check.py" --capture "$C" --step b1 --image-out "$T/out"
unknown "a needed line of the child is SKIP" "UNKNOWN b1-secure-world: optee-driver is SKIP"
cp -R "$T/filled" "$T/exit2"
edit "$T/exit2/secure-world/bsp.lock" 'TFA_COMMIT=' 'NO_COMMIT='
run python3 -I "$T/exit2/scripts/sm-console-check.py" --capture "$C" --step b1 --image-out "$T/out"
unknown "the child exits 2" "UNKNOWN b1-secure-world: scripts/secure-world-bootlog-check.py exit 2"

again damaged
printf 'x\0\377y\n' >>"$C/ap-console.log"
b1
unknown "a damaged log" "UNKNOWN b1-ele-error: " "UNKNOWN b1-v2x-error: " "UNKNOWN b1-secure-world: " \
	"UNKNOWN b1-linux: " "is not clean"

OPTEE=0.0.0-other boot ram | capture optee b1 ram
b1
failed "an OP-TEE FAIL line" "FAIL b1-secure-world: optee-version: "
NO_DRIVER=1 boot ram | capture driver b1 ram
b1
failed "a FAIL line of the driver" "FAIL b1-secure-world: optee-driver: "
{ boot ram && printf '[    3.0] unit-ele: unitfault \001 0x5\n'; } | capture ele b1 ram
b1
failed "an ELE error line, quoted without its control byte" \
	"FAIL b1-ele-error: 1 error line(s), the first: '[    3.0] unit-ele: unitfault ? 0x5'"
{ echo 'unit-v2x: unitfault' && boot ram; } | capture v2x b1 ram
b1
failed "a V2X error line before the banner of the only boot" "FAIL b1-v2x-error: " "PASS b1-ele-error: "
{ boot ram && echo 'unitfault, xunit-ele, unit-element'; } | capture words b1 ram
b1
check "an error word without the component is no error line" 0 "PASS b1-ele-error: no error line; 1 line(s)"
{ boot ram && boot ram | tr -d '\r' && echo 'unit-ele: unitfault'; } | capture twice b1 ram
b1
failed "two boots, an ELE error line in the last" "FAIL b1-ele-error: "
{ boot ram && echo 'unit-ele: unitfault' && boot ram; } | capture between b1 ram
b1
unknown "two boots, an ELE error line between the banners" "UNKNOWN b1-ele-error: " "PASS b1-linux: "
{ boot ram && firmware; } | capture stopped b1 ram
b1
expect_rc "a last boot without Linux after a full boot" 1 &&
	expect_out "a last boot without Linux after a full boot" "FAIL b1-linux: " &&
	expect_out "a last boot without Linux after a full boot" "UNKNOWN b1-system-manager: " &&
	pass "a last boot without Linux after a full boot is not PASS"
linux ram | capture nobanner b1 ram
b1
unknown "a log without a BL31 banner" "UNKNOWN b1-system-manager: " "UNKNOWN b1-secure-world: " \
	"UNKNOWN b1-linux: " "UNKNOWN b1-ele-error: " "UNKNOWN b1-v2x-error: "
capture empty b1 ram </dev/null
b1
unknown "an empty log" "UNKNOWN b1-ele-error: "
{ firmware && linux ram | grep -v 'SYS Boot'; } | capture noreason b1 ram
b1
unknown "no reason line" "UNKNOWN b1-system-manager: the boot holds no" "PASS b1-linux: "
{ boot ram && echo 'x: SYS Boot reason: por, origin: two, errid: -1'; } | capture badreason b1 ram
b1
unknown "a damaged reason line" "UNKNOWN b1-system-manager: "

# --- the capture and the fuse readings ------------------------------------------

C=$GOOD
again nofuse
rm "${C:?}/fuses-after.txt"
b1
unknown "fuses-after.txt is missing" "UNKNOWN fuses-unchanged: "
echo >"$C/fuses-after.txt"
b1
unknown "fuses-after.txt is blank" "UNKNOWN fuses-unchanged: "
echo 'unit-word 0x5a5a' >"$C/fuses-after.txt"
b1
failed "the fuse readings differ" "FAIL fuses-unchanged: "
if [[ $OUT == *0x5a5a* ]]; then fail "a fuse value is printed"; else pass "no fuse value is printed"; fi

# record_case <name> <detail>: C is not a complete record; nothing else is judged.
n=0
record_case() {
	b1
	unknown "$1" "UNKNOWN capture: $2"
	if [[ $OUT == *$'\n'PASS* || $OUT == *$'\n'FAIL* ]]; then fail "$1: every line is UNKNOWN" "$OUT"; else
		pass "$1: every line is UNKNOWN"
	fi
	n=$((n + 1))
	C=$GOOD
	again "record$n"
}
again record0
for key in step route sm ap sm_baud ap_baud seconds start end sm_status ap_status; do
	drop "$key"
	record_case "no $key= in capture.txt" "capture.txt has no $key="
done
drop end
echo end= >>"$C/capture.txt"
record_case "end= without a value" "capture.txt has no end="
echo step=b1 >>"$C/capture.txt"
record_case "step= twice" "capture.txt holds step= more than once"
echo 'xx' >>"$C/capture.txt"
record_case "a damaged line in capture.txt" "capture.txt holds a line"
drop route
echo route=emmc >>"$C/capture.txt"
record_case "another route" "route=emmc"
for key in sm_status ap_status; do
	drop "$key"
	echo "$key=reader-ended" >>"$C/capture.txt"
	record_case "$key is not ok" "$key=reader-ended"
done
drop step
echo step=b2 >>"$C/capture.txt"
record_case "a capture of another step" "step=b2, not b1"
rm "${C:?}/capture.txt"
record_case "no capture.txt" "capture.txt: "
rm "${C:?}/ap-console.log"
mkfifo "$C/ap-console.log"
b1
unknown "a log that is not a regular file is not opened" "UNKNOWN b1-linux: ap-console.log is not a regular file"

# --- steps b4 ---------------------------------------------------------------------

# parts <name> <checker>: both parts, with the expected value of the checker's table.
parts() {
	local entry want errid other
	for STEP in b4-wdog b4-lockup; do
		entry=$(table "$2" "' '.join(str(v) for v in m.B4_EXPECTED.get('$STEP', ())[:2])") || fail "$1: the table is read"
		read -r want errid <<<"$entry"
		other=${errid/None/3}
		{ boot ram && firmware && reason "${want:-por}" "${other:--1}"; } | capture "$1-$STEP" "$STEP" ram
		run python3 -I "$2" --step "$STEP" --capture "$C"
		if [ -z "$want" ]; then
			unknown "$1 $STEP has no entry" "UNKNOWN b4-system-reset: 2 boot(s)" "no expected reason for $STEP"
			continue
		fi
		check "$1 $STEP: the expected reason" 0 "PASS b4-system-reset: 2 boot(s)" "SUMMARY sm-console $STEP: PASS"
		{ boot ram && boot ram; } | capture "$1-$STEP-por" "$STEP" ram
		run python3 -I "$2" --step "$STEP" --capture "$C"
		failed "$1 $STEP: a power-on reason" "FAIL b4-system-reset: 2 boot(s)"
	done
}
parts real "$CHK"
parts filled "$FILLED"

STEP=b4-wdog
{ firmware && reason unitdog 7; } | capture one b4-wdog ram
judge b4-wdog
unknown "b4 with one boot" "UNKNOWN b4-system-reset: 1 boot(s)"
{ boot ram && firmware && reason unitdog 8; } | capture errid b4-wdog ram
judge b4-wdog
failed "b4 with another error id" "FAIL b4-system-reset: "
{ firmware && reason unitdog 7 && firmware; } | capture silent b4-wdog ram
judge b4-wdog
unknown "b4 without a reason line in the second boot" "UNKNOWN b4-system-reset: 2 boot(s)"
{ boot ram && boot ram && firmware && reason unitdog 7; } | capture third b4-wdog ram
judge b4-wdog
failed "b4 judges the second of three boots" "FAIL b4-system-reset: 3 boot(s)"
{ boot ram && firmware && reason unitdog 7 && reason por -1; } | capture disagree b4-wdog ram
judge b4-wdog
unknown "b4 with two reasons in one boot" "disagree"

# --- step b6 ----------------------------------------------------------------------

STEP=b6
STRING=$(table "$ROOT/scripts/sm-monitor-check.py" 'm.MONITOR_STRINGS[0]')
expect "a monitor string is loaded" [ -n "$STRING" ]
# proof <name> [sm device] [sm baud]: a b2 capture whose console shows the monitor.
proof() {
	capture "$1" b2 ram "${@:2}" </dev/null
	printf '\r\n%s\r\n' "$STRING" >"$C/sm-console.log"
}
proof proof
proof proof-device /dev/serial/by-id/usb-unit-if03
proof proof-rate "$DEV" 57600
proof proof-plug /dev/ttyUSB0
proof proof-quiet
echo 'nothing here' >"$C/sm-console.log"
proof proof-step
drop step
echo step=b1 >>"$C/capture.txt"
proof proof-cut
drop end

for step in b1 b6; do
	boot ram | capture "quiet-$step" "$step" ram
	real b6 --proof "$T/proof"
	check "b6 on a $step capture with a matching proof" 0 "PASS b6-no-monitor: " "SUMMARY sm-console b6: PASS"
done
QUIET=$C
real b6
unknown "b6 without a proof" "UNKNOWN b6-no-monitor: no --proof"
while read -r name text; do
	real b6 --proof "$T/$name"
	unknown "b6 with $name" "UNKNOWN b6-no-monitor: the proof does not hold: $text"
done <<'EOF'
proof-device its sm= is not
proof-rate its sm_baud= is not
proof-quiet its sm-console.log holds no monitor string
proof-step step=b1, not b2
proof-cut capture.txt has no end=
no-such capture.txt:
EOF
boot ram | capture plug b6 ram /dev/ttyUSB0
real b6 --proof "$T/proof-plug"
unknown "b6 with a plug-order device name" "sm= is not a name under /dev/serial/by-id/"
C=$QUIET
again noisy
printf '\r\n%s\r\n' "$STRING" >"$C/sm-console.log"
real b6 --proof "$T/proof"
failed "b6 with a monitor string" "FAIL b6-no-monitor: "
printf '\377' >>"$C/sm-console.log"
real b6
failed "b6 with a monitor string, a damaged log and no proof" "FAIL b6-no-monitor: "
printf '\377' >"$C/sm-console.log"
real b6 --proof "$T/proof"
unknown "b6 with a damaged log" "UNKNOWN b6-no-monitor: sm-console.log is not clean"
capture noboot b6 ram </dev/null
real b6 --proof "$T/proof"
unknown "b6 without a boot in the Cortex-A55 log" "UNKNOWN b6-no-monitor: ap-console.log holds no"

# --- the names loaded from the other scripts ----------------------------------------

expect "BL31_RE is loaded" [ "$(table "$CHK" 'type(m.bl31_re()).__name__')" = Pattern ]
expect "MONITOR_STRINGS is loaded" [ "$(table "$CHK" 'len(m.monitor_strings()) > 0')" = True ]
cp -R "$T/filled" "$T/renamed"
edit "$T/renamed/scripts/secure-world-bootlog-check.py" BL31_RE OTHER_RE
edit "$T/renamed/scripts/sm-monitor-check.py" MONITOR_STRINGS OTHER_STRINGS
RENAMED=$T/renamed/scripts/sm-console-check.py
STEP=b1
C=$GOOD
run python3 -I "$RENAMED" --capture "$C" --step b1 --image-out "$T/out"
unknown "BL31_RE cannot be loaded" "UNKNOWN b1-system-manager: BL31_RE" "UNKNOWN b1-secure-world: BL31_RE" \
	"UNKNOWN b1-linux: BL31_RE" "UNKNOWN b1-ele-error: BL31_RE" "UNKNOWN b1-v2x-error: BL31_RE"
STEP=b6
C=$QUIET
run python3 -I "$RENAMED" --capture "$C" --step b6 --proof "$T/proof"
unknown "MONITOR_STRINGS cannot be loaded" "UNKNOWN b6-no-monitor: MONITOR_STRINGS"
if [[ $OUT == *Traceback* ]]; then fail "no traceback" "$OUT"; else pass "no traceback"; fi

# --- a capture of scripts/sm-console-capture.sh -----------------------------------------

# The pseudo-terminal helper is the one of test/sm_console_capture_test.sh.
in_helper=no
while IFS= read -r line; do
	case "$in_helper:$line" in
	no:*'>"$T/ptys.py" <<'*) in_helper=yes ;;
	yes:EOF) break ;;
	yes:*) printf '%s\n' "$line" ;;
	esac
done <"$ROOT/test/sm_console_capture_test.sh" >"$T/ptys.py"
expect "the pseudo-terminal helper is found" [ -s "$T/ptys.py" ]
echo 'unit' >"$T/sm.bin"
boot ram >"$T/ap.bin"
coproc PTYS { exec python3 -I "$T/ptys.py" "$T/sm.bin" "$T/ap.bin"; }
PTYS_JOB=$PTYS_PID
exec 7<&"${PTYS[0]}" 8>&"${PTYS[1]}"
SM=
AP=
read -r -t 30 SM AP <&7
run env SM_CONSOLE_DEV="$SM" SM_AP_CONSOLE_DEV="$AP" SM_CONSOLE_SECONDS=2 SM_CONSOLE_STEP=b1 SM_CONSOLE_ROUTE=ram \
	SM_CONSOLE_CAPTURE="$T/pty" bash "$ROOT/scripts/sm-console-capture.sh"
check "a capture of two pseudo-terminals" 0 "sm ok, ap ok"
echo stop >&8
exec 7<&- 8>&-
wait "$PTYS_JOB" 2>/dev/null
C=$T/pty
STEP=b1
b1
unknown "the directory it wrote, without fuse readings" "PASS capture: " "UNKNOWN fuses-unchanged: " "PASS b1-linux: "
cp "$GOOD/fuses-before.txt" "$GOOD/fuses-after.txt" "$C/"
b1
check "the directory it wrote passes with them" 0 "SUMMARY sm-console b1: PASS"

# --- arguments and the make target --------------------------------------------------

C=$GOOD
judge b2
check "a step the script does not judge" 2 "invalid choice"
run python3 -I "$CHK" --step b1
check "no --capture" 2 "--capture"
run python3 -I "$CHK" --step b1 --capture "$T/no-such"
check "a --capture that is not there" 2 "--capture is not a directory"

make_it=(env -u MAKEFLAGS -u MAKELEVEL make -s --no-print-directory -C "$ROOT" sm-console-check)
run "${make_it[@]}"
check "make with no variable: exit 2 and the usage" 2 "sm-console-check: set SM_CONSOLE_STEP="
run env SM_CONSOLE_STEP=b1 "${make_it[@]}"
check "make without a capture" 2 "sm-console-check: set SM_CONSOLE_STEP="
run env SM_CONSOLE_STEP=b1 SM_CONSOLE_CAPTURE="$GOOD" "${make_it[@]}"
check "make without an image output" 2 "UNKNOWN b1-linux: no --image-out"
run env SM_CONSOLE_STEP=b1 SM_CONSOLE_CAPTURE="$GOOD" SM_CONSOLE_IMAGE_OUT="$T/out" "${make_it[@]}"
expect_out "make hands on SM_CONSOLE_IMAGE_OUT" "PASS b1-linux: " && pass "make hands on SM_CONSOLE_IMAGE_OUT"
run env SM_CONSOLE_STEP=b6 SM_CONSOLE_CAPTURE="$QUIET" SM_CONSOLE_PROOF="$T/proof" "${make_it[@]}"
check "make hands on SM_CONSOLE_PROOF" 0 "SUMMARY sm-console b6: PASS"

# The scratch copies run the same code, and no other test writes there.
CACHES=$(find "$T" -name __pycache__)
if [ -z "$CACHES" ]; then pass "no byte code is left beside a script"; else fail "no byte code is left beside a script" "$CACHES"; fi
AFTER=$(git -C "$ROOT" status --porcelain)
if [ "$AFTER" = "$BEFORE" ]; then pass "the work tree is as it was"; else fail "the work tree is as it was" "$AFTER"; fi
finish

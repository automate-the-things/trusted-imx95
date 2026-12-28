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
unset SM_CONSOLE_STEP SM_CONSOLE_CAPTURE SM_CONSOLE_IMAGE_OUT SM_CONSOLE_PROOF SM_CONSOLE_TRANSCRIPT SM_CONSOLE_CONFIG
BEFORE=$(git -C "$ROOT" status --porcelain) || fail "git status of the work tree"

# --- copies of the scripts ----------------------------------------------------

# scripts_copy <directory> [<clone>]: the checkers and the files they read,
# without the byte code of a clone that already ran other tests.
scripts_copy() {
	local from=${2:-$ROOT}
	mkdir -p "$1/secure-world" "$1/platform-image/files/wic" "$1/docs/platform-image"
	cp -R "$from/scripts" "$1/"
	find "${1:?}/scripts" -type d -name __pycache__ -prune -exec rm -rf {} +
	cp "$from/secure-world/bsp.lock" "$1/secure-world/"
	cp "$from/platform-image/files/wic/trusted-imx95.wks.in" "$1/platform-image/files/wic/"
	cp "$from/docs/platform-image/board-boot.md" "$1/docs/platform-image/"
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

# A made-up clone with byte code beside the scripts and in a directory below them.
scripts_copy "$T/used"
mkdir -p "$T/used/scripts/__pycache__" "$T/used/scripts/ahab/__pycache__"
touch "$T/used/scripts/__pycache__/unit.pyc" "$T/used/scripts/ahab/__pycache__/unit.pyc"
scripts_copy "$T/fresh" "$T/used"
CACHES=$(find "$T/fresh" -name __pycache__)
if [ -z "$CACHES" ]; then pass "a copy of a used clone holds no byte code"; else fail "a copy of a used clone holds no byte code" "$CACHES"; fi
expect "the used clone keeps its own" [ -e "$T/used/scripts/__pycache__/unit.pyc" ] &&
	expect "the used clone keeps its nested one" [ -e "$T/used/scripts/ahab/__pycache__/unit.pyc" ]
rm -rf "${T:?}/used" "${T:?}/fresh"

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

# --- step b2 ----------------------------------------------------------------------

STEP=b2
LIST=$ROOT/system-manager/monitor-readonly-commands.txt
scripts_copy "$T/mon"
mkdir -p "$T/mon/system-manager" "$T/mon/out/system-manager/pd-map"
cp "$LIST" "$ROOT/system-manager/sm.lock" "$T/mon/system-manager/"
MAP=$T/mon/out/system-manager/pd-map
# The board file of that build, and a changed copy beside it.
UNIT=$T/mon/out/system-manager/tree-1/configs/other/mx95frdm-pro.cfg
CASE=${UNIT%/*}/case.cfg
mkdir -p "${UNIT%/*}"
cp "$ROOT/system-manager/power-domains.txt" "$MAP/"
printf '%s\n' 'PD_M7 start=1, stop=2' 'M7P OWNER' >"$MAP/m7-grants.txt"
printf '%s\n' 'A55C0 OWNER' 'A55C1 OWNER' 'A55C2 OWNER' 'A55C3 OWNER' 'A55C4 OWNER' 'A55C5 OWNER' 'A55P OWNER' \
	>"$MAP/ap-s-grants.txt"

# A made-up configuration that both reference checkers accept.
cat >"$UNIT" <<'EOF'
OWNER: perm=sec_rw, api=all
M7P: PD_M7
A55P: PD_A55P
ISP: PD_CAMERA
DC: PD_DISPLAY
GPU: PD_GPU
USB1: PD_HSIO_TOP
NETC0: PD_NETC
NPU: PD_NPU
VPU: PD_VPU
LM0 name="SM", rpc=none, did=2, safe=feenv
WDOG1 OWNER
WDOG2 OWNER
FAULT_SW3 OWNER, reaction=grp_reset
FAULT_SW4 OWNER, reaction=sys_reset
FAULT_DRAM OWNER, reaction=sys_reset
FAULT_MAIN_NOC OWNER, reaction=sys_reset
FAULT_MEGA_NOC OWNER, reaction=sys_reset
FAULT_CENTRAL_NOC OWNER, reaction=sys_reset
LM1 name="M7", rpc=scmi, boot=2, did=4, safe=seenv
PD_M7 start=1, stop=2
WDOG5 OWNER
FAULT_M7_LOCKUP OWNER, reaction=sys_reset
FAULT_M7_RESET OWNER, reaction=sys_reset
FAULT_SW0 OWNER, reaction=fusa
FAULT_SW1 OWNER, reaction=sys_reset
FAULT_WDOG5 OWNER, reaction=sys_reset
SCMI_AGENT0 name="M7"
M7P OWNER
LM2 name="AP", rpc=scmi, boot=3, did=3, default
PD_A55P start=2, stop=8
PD_A55C0 stop=7
PD_A55C1 stop=6
PD_A55C2 stop=5
PD_A55C3 stop=4
PD_A55C4 stop=3
PD_A55C5 stop=2
WDOG3 OWNER
WDOG4 OWNER
FAULT_SW2 OWNER, reaction=lm_reset
FAULT_WDOG3 OWNER, reaction=lm_reset
FAULT_WDOG4 OWNER, reaction=lm_reset
SCMI_AGENT1 name="AP-S", secure
A55P OWNER
SCMI_AGENT2 name="AP-NS"
ISP OWNER
DC OWNER
GPU OWNER
USB1 OWNER
NETC0 OWNER
NPU OWNER
VPU OWNER
EOF

# The committed list, read here without the script's own reader.
listed=()
bad=
while IFS= read -r line; do
	case "$line" in '' | '#'*) continue ;; esac
	listed+=("${line%% | *}")
	[[ $line =~ ^[^\|]+\ \|\ [A-Za-z0-9_./-]+:[0-9]+-[0-9]+ ]] || bad+="no source: $line; "
	case "${line%% *}" in
	*.w | clock.reset | ctrl.action | ctrl.notify | md.b | mm.b | fuse.r | sfuse.r) bad+="never listed: $line; " ;;
	esac
done <"$LIST"
expect "the committed list holds a command" [ "${#listed[@]}" -gt 0 ]
if [ -z "$bad" ]; then pass "every listed command has a source and may be listed"; else fail "the committed list" "$bad"; fi

# The form of the monitor: a prompt, the echo of the command, its answer.
typed=
for command in "${listed[@]}"; do
	typed+=$'\r\n>$ '"$command"$'\r\r\n'
	case "$command" in
	'lm info') typed+=$'000: SM = on\r\n001: M7 = off, err = -5\r\n002: AP = on (default)\r\n' ;;
	*) fail "the test has no answer for a listed command" "$command" ;;
	esac
done
typed+=$'\r\n>$ '
printf '%s' "$typed" >"$T/typed.log"
proof monitor
MONITOR=$C

# monitor [argument]...: step b2 of the copy.
monitor() { run python3 -I "$T/mon/scripts/sm-console-check.py" --capture "$C" --step b2 "$@"; }
# typed <text>: step b2 on that transcript.
typed() {
	printf '%s' "$1" >"$T/case.log"
	monitor --transcript "$T/case.log" --config "$UNIT"
}
# swap <name> <old> <new> <check>...: the good transcript with one text replaced, UNKNOWN.
swap() {
	local text=${typed/"$2"/"$3"}
	[ "$text" != "$typed" ] || fail "$1: the transcript holds the text"
	typed "$text"
	unknown "$1" "${@:4}"
}

monitor --transcript "$T/typed.log" --config "$UNIT"
unknown "a transcript of the list passes each check a listed command answers" "PASS capture: " \
	"PASS fuses-unchanged: " "PASS b2-monitor: " "PASS b2-reference: " "PASS b2-commands: " "PASS b2-lm-list: 3 LMs" \
	"UNKNOWN b2-fault-reactions: no command of system-manager/monitor-readonly-commands.txt prints" \
	"UNKNOWN b2-pd-owners: no command of system-manager/monitor-readonly-commands.txt prints"

swap "a changed character in an echo" '>$ lm info' '>$ lm inf0' "UNKNOWN b2-commands: a command line that is not" \
	"UNKNOWN b2-lm-list: the transcript holds no"
swap "another case in an echo" '>$ lm' '>$ LM' "UNKNOWN b2-commands: a command line that is not"
swap "a space after the command" 'lm info' 'lm info ' "UNKNOWN b2-commands: a command line that is not"
swap "a corrected typing error" 'lm info' $'lm inn\b \bfo' "UNKNOWN b2-commands: a command line that is not"
swap "a damaged prompt" '>$ lm' '>S lm' "UNKNOWN b2-commands: the transcript holds no command line"
swap "a changed character in an answer" 'SM = on' 'SM = 0n' "PASS b2-commands: " "UNKNOWN b2-lm-list: a line of the answer"
swap "a damaged byte in an answer" 'M7 =' $'M\377 =' "UNKNOWN b2-commands: the transcript is not clean" \
	"UNKNOWN b2-lm-list: a line of the answer"
swap "a lost line in an answer" $'001: M7 = off, err = -5\r\n' '' "UNKNOWN b2-lm-list: a line of the answer"
swap "a lost end of an answer" $'002: AP = on (default)\r\n' '' "UNKNOWN b2-lm-list: the answer of 'lm info' does not have"
swap "a lost LM in an answer that parses" $'on\r\n001: M7 = off, err = -5\r\n002: AP = on (default)' 'on (default)' \
	"UNKNOWN b2-lm-list: an answer of 'lm info' has fewer than the 3 LMs"
typed "${typed%$'\r\n>$ '}"
unknown "an answer cut short" "PASS b2-commands: " "UNKNOWN b2-lm-list: the answer of 'lm info' is cut short"
typed "$typed"$'\r\r\n\r\n>$ '
unknown "an empty command line" "UNKNOWN b2-commands: a command line that is not"
typed "$typed"$'lm'
unknown "a last command line that is cut short" "UNKNOWN b2-commands: a command line that is not"
typed $'S power.w 1\r\n'"$typed"
unknown "a never-listed command after a damaged prompt" "UNKNOWN b2-commands: a prompt or a command outside"
typed $'S Power.Write 1\r\n'"$typed"
unknown "another spelling of it after a damaged prompt" "UNKNOWN b2-commands: a prompt or a command outside"
typed "$typed"$'fuse 0\r\r\n\r\n>$ '
unknown "a word that is shorter than a never-listed name" "UNKNOWN b2-commands: a command line that is not"
typed $'>S info\r\r\n'"$typed"
unknown "a damaged first prompt before a valid exchange" "UNKNOWN b2-commands: a line before the first prompt" \
	"PASS b2-lm-list: "
typed $'Press key to enter monitor mode.\r\n\r\n\r\n*** SM Debug Monitor ***\r\n'"$typed"
unknown "the lines the monitor prints before the first prompt" "PASS b2-commands: " "PASS b2-lm-list: "
typed $'*** SM Debug Monit0r ***\r\n'"$typed"
unknown "a changed character in such a line" "UNKNOWN b2-commands: a line before the first prompt"
typed 'nothing typed'
unknown "no command line" "UNKNOWN b2-commands: the transcript holds no command line"

# The good transcript up to its last prompt, and what follows its first prompt.
FIRST=${typed%'>$ '}
NEXT=${typed#*'>$ '}
typed "$FIRST>\$ $NEXT"
unknown "two valid exchanges" "PASS b2-commands: 2 command line(s)" "PASS b2-lm-list: "
typed "$FIRST>S $NEXT"
unknown "a damaged prompt after a valid exchange" "UNKNOWN b2-commands: a line that is not of an answer" \
	"UNKNOWN b2-lm-list: a line of the answer"
typed "${FIRST%$'\r\n\r\n'}>S $NEXT"
unknown "a damaged prompt at the end of an answer line" "UNKNOWN b2-commands: a line that is not of an answer"
typed "$FIRST>S "
unknown "a damaged last prompt" "UNKNOWN b2-commands: a line that is not of an answer"
typed "$FIRST${NEXT#*$'\r\r\n'}"
unknown "a second answer without its command line" "UNKNOWN b2-commands: a line that is not of an answer"
typed "$FIRST>S $NEXT"$'fuse.r 0\r\r\n\r\n>$ '
failed "a never-listed command after a damaged prompt and a valid one" "FAIL b2-commands: a command that is never listed: "

for command in 'power.w 1 0' 'mm.w 0 0' 'fuse.r 0' 'md.b 0' 'clock.reset 1' ' fuse.r 0' \
	'FUSE.R 0' 'Mm.W 0 0' 'fuse.read 0' 'Clock.Resets 1'; do
	typed "$typed$command"$'\r\r\n\r\n>$ '
	failed "the typed command '$command'" "FAIL b2-commands: a command that is never listed: "
done
typed "${typed/M7 =/M4 =}"
failed "an LM name that differs" "FAIL b2-lm-list: not the LMs of --config: LM1 is 'M4'"
OTHER=${typed/M7 =/M4 =}
typed "$OTHER${typed#*'>$ '}"
failed "an LM name that differs, then a good answer" "FAIL b2-lm-list: not the LMs of --config: LM1 is 'M4'"
typed "$OTHER"$'lm info\r\r\n000: SM = on\r\n'
failed "an LM name that differs, then an answer cut short" "FAIL b2-lm-list: not the LMs of --config: LM1 is 'M4'"
typed $'\r\n>$ lm info\r\r\n000: SM = 0n\r\n'"$OTHER"
failed "an answer that does not parse, then an LM name that differs" "FAIL b2-lm-list: not the LMs of --config: LM1 is 'M4'"
typed "$typed"$'lm info\r\r\n000: SM = on\r\n'
unknown "a good answer, then one cut short" "PASS b2-commands: " "UNKNOWN b2-lm-list: the answer of 'lm info' is cut short"
typed "${typed/$' (default)\r\n'/$' (default)\r\n003: XX = off\r\n'}"
failed "an LM too many" "FAIL b2-lm-list: not the LMs of --config: LM3 is 'XX'"

# reference <name> <text>...: no comparison is made without the reference.
reference() {
	unknown "$1" "UNKNOWN b2-reference: " "UNKNOWN b2-lm-list: the b2-reference line is not PASS" \
		"UNKNOWN b2-fault-reactions: the b2-reference" "UNKNOWN b2-pd-owners: the b2-reference" "${@:2}"
}
# config_case <old> <new>: the good transcript with a changed configuration.
config_case() {
	cp "$UNIT" "$CASE"
	edit "$CASE" "$1" "$2"
	monitor --transcript "$T/typed.log" --config "$CASE"
}
config_case 'FAULT_M7_LOCKUP OWNER, reaction=sys_reset' 'FAULT_M7_LOCKUP OWNER, reaction=lm_reset'
reference "a configuration that fails the strict fault-posture check" "sm-fault-posture-check.py exit 1"
mkfifo "${UNIT%/*}/pipe.cfg"
cp "$UNIT" "$CASE"
echo 'include pipe.cfg' >>"$CASE"
run timeout 20 python3 -I "$T/mon/scripts/sm-console-check.py" --capture "$C" --step b2 --transcript "$T/typed.log" --config "$CASE"
reference "a configuration that includes a pipe" "sm-fault-posture-check.py exit 2"
run timeout 20 python3 -I -B -c '
import importlib.util, sys
spec = importlib.util.spec_from_file_location("checker", sys.argv[1])
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
try:
    print(m.reference_lms(sys.argv[2]))
except m.Unknown as err:
    print("UNKNOWN", err)
' "$CHK" "$CASE"
check "the LM reading of a configuration that includes a pipe" 0 "UNKNOWN --config cannot be read: " "not a regular file"
config_case $'NPU OWNER\n' ''
reference "a configuration with another power-domain owner" "sm-pd-map-check.sh exit 1"
# Another output directory, whose map and board file give the NPU to another owner.
OTHER_UNIT=$T/build-b/tree-1/configs/other/mx95frdm-pro.cfg
mkdir -p "${OTHER_UNIT%/*}"
cp -R "$MAP" "$T/build-b/"
edit "$T/build-b/pd-map/power-domains.txt" 'NPU PD_NPU on NPU R0:func - AP-NS ' 'NPU PD_NPU on NPU R0:func - SM '
cp "$UNIT" "$OTHER_UNIT"
edit "$OTHER_UNIT" $'NPU OWNER\n' ''
monitor --transcript "$T/typed.log" --config "$OTHER_UNIT"
unknown "a build in another output directory is judged by its own map" "PASS b2-reference: " "PASS b2-lm-list: "
cp "$UNIT" "$OTHER_UNIT"
monitor --transcript "$T/typed.log" --config "$OTHER_UNIT"
reference "a board file that only the map of the default build fits" "sm-pd-map-check.sh exit 1"
cp "$UNIT" "$T/alone.cfg"
monitor --transcript "$T/typed.log" --config "$T/alone.cfg"
reference "a board file outside a build" "so no map belongs to it"
monitor --transcript "$T/typed.log"
reference "no --config" "UNKNOWN b2-reference: no --config" "PASS b2-commands: "
monitor --transcript "$T/typed.log" --config "$T"
reference "a --config that is not a file" "--config is not a regular file"
monitor --config "$UNIT"
unknown "no --transcript" "PASS b2-reference: " "UNKNOWN b2-commands: no --transcript" "UNKNOWN b2-lm-list: no --transcript"
mv "${MAP:?}/power-domains.txt" "${MAP:?}/kept"
monitor --transcript "$T/typed.log" --config "$UNIT"
reference "no map copy of a build" "make system-manager"
mv "${MAP:?}/kept" "${MAP:?}/power-domains.txt"
again monitor-quiet
echo 'nothing here' >"$C/sm-console.log"
typed "$typed"
unknown "a capture without a monitor string" "UNKNOWN b2-monitor: sm-console.log holds no monitor string"

C=$MONITOR
# list_case <name> <list line> <text>...: the list of the copy holds this line instead.
list_case() {
	printf '%s\n' "$2" >"$T/mon/system-manager/${LIST##*/}"
	typed "$typed"
	unknown "$1" "${@:3}"
}
list_case "a never-listed command on the list" 'fuse.r | a/b.c:1-2' "UNKNOWN b2-commands: " "holds a command that is never listed"
list_case "another spelling of it on the list" 'Fuse.Read | a/b.c:1-2' "UNKNOWN b2-commands: " "holds a command that is never listed"
list_case "a list line without a source" 'lm info' "UNKNOWN b2-commands: " "without a command and its source"
list_case "a list without the command of the LM list" 'help | a/b.c:1-2' "UNKNOWN b2-commands: a command line that is not" \
	"UNKNOWN b2-lm-list: 'lm info' is not on the list"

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
	no:*'/ptys.py" <<'*) in_helper=yes ;;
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
judge b3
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
run env SM_CONSOLE_STEP=b2 SM_CONSOLE_CAPTURE="$MONITOR" SM_CONSOLE_TRANSCRIPT="$T/typed.log" "${make_it[@]}"
check "make hands on SM_CONSOLE_TRANSCRIPT" 2 "PASS b2-commands: " "UNKNOWN b2-reference: no --config"
run env SM_CONSOLE_STEP=b2 SM_CONSOLE_CAPTURE="$MONITOR" SM_CONSOLE_CONFIG="$T/no-such.cfg" "${make_it[@]}"
check "make hands on SM_CONSOLE_CONFIG" 2 "UNKNOWN b2-commands: no --transcript" \
	"UNKNOWN b2-reference: --config: No such file"

# The scratch copies run the same code, and no other test writes there.
CACHES=$(find "$T" -name __pycache__)
if [ -z "$CACHES" ]; then pass "no byte code is left beside a script"; else fail "no byte code is left beside a script" "$CACHES"; fi
AFTER=$(git -C "$ROOT" status --porcelain)
if [ "$AFTER" = "$BEFORE" ]; then pass "the work tree is as it was"; else fail "the work tree is as it was" "$AFTER"; fi
finish

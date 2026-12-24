#!/usr/bin/env bash
# test/platform_image_hsd_a55_test.sh: host checks of the opt-in detector
# recipe and its boot unit (docs/plans/26.md slice 12, refs #26). No bitbake:
# the parse is make platform-image-parse on a build host, not run here.
#
# Compiles hsd-a55-detect with cc from the .c files and warning flags of the
# recipe's own do_compile, then runs the unit's own ExecStart= lines with the
# real collector and fake dmesg, dmsetup and gpioget on PATH, /run/hsd-a55
# moved into a temp dir and --root given to the detector, and compares the
# record with the reader test's golden record. Unit faults: a failing or
# empty dmesg, an empty or failing dmsetup and a faulting gpioget fail the
# unit at the collector with no record; an unreadable input (a socket)
# fails it at the detector (exit 3) with that field unreadable; a missing
# case-open line does not fail it. Static cases: the recipe's
# translation units are the ones test/hsd_a55_detect_test.sh links; SRC_URI
# and do_compile name every source by its full path; file:// only; RDEPENDS
# carries gpioget; the collector and the unit are installed; no image recipe
# or conf file names the package. Negatives run on scratch copies.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
# shellcheck source=test/lib.sh
. "$here/lib.sh"

PI=$ROOT/platform-image
REC=$PI/recipes-security/hsd-a55/trusted-imx95-hsd-a55_1.0.bb
UNIT=$PI/recipes-security/hsd-a55/files/trusted-imx95-hsd-a55.service
NAME=trusted-imx95-hsd-a55
DETECT_TEST=$ROOT/test/hsd_a55_detect_test.sh
SRC=hsm-self-defence/a55
SOURCES="$SRC/detector.c $SRC/detector.h $SRC/reader.c $SRC/reader.h $SRC/detector_main.c $SRC/detector-collect.sh"

# compile_words RECIPE: the words of the ${CC} line of do_compile and its
# continuation lines, one per line.
compile_words() (
	set -f
	on=0
	while IFS= read -r l; do
		if [ "$on" -eq 0 ]; then
			# shellcheck disable=SC2016  # literal $ text, matched not expanded
			case $l in *'${CC}'*) on=1 ;; *) continue ;; esac
		fi
		for w in $l; do
			case $w in \\) ;; *) echo "$w" ;; esac
		done
		case $l in *\\) ;; *) break ;; esac
	done <"$1"
)

# recipe_units RECIPE: the .c files of the compile line, sorted.
recipe_units() {
	compile_words "$1" | while IFS= read -r w; do
		case $w in *.c) echo "$w" ;; esac
	done | sort
}

# recipe_flags RECIPE: the literal flags of the compile line (not ${...}).
recipe_flags() {
	compile_words "$1" | while IFS= read -r w; do
		case $w in -o) ;; -*) echo "$w" ;; esac
	done
}

# test_units TEST: the .c files the detect test's build() links, as
# hsm-self-defence/a55/<file>, sorted.
test_units() (
	set -f
	while IFS= read -r l; do
		case $l in
		*'run cc '*)
			for w in $l; do
				w=${w//\"/}
				case $w in *.c) echo "$SRC/${w##*/}" ;; esac
			done
			;;
		esac
	done <"$1" | sort
)

# uri_files RECIPE: the file:// paths of SRC_URI, one per line.
uri_files() (
	set -f
	on=0
	while IFS= read -r l; do
		if [ "$on" -eq 0 ]; then
			case $l in 'SRC_URI = '*) on=1 ;; *) continue ;; esac
		fi
		for w in $l; do
			w=${w//\"/}
			case $w in file://*) echo "${w#file://}" ;; esac
		done
		case $l in *\\) ;; *) break ;; esac
	done <"$1"
)

# do_compile_body RECIPE: the lines of do_compile.
do_compile_body() {
	local l on=0
	while IFS= read -r l; do
		case $l in 'do_compile() {') on=1 ;; '}') [ "$on" -eq 0 ] || break ;; esac
		[ "$on" -eq 0 ] || printf '%s\n' "$l"
	done <"$1"
}

# check_recipe RECIPE: the recipe's shape; prints problems, empty is clean.
check_recipe() {
	local rec=$1 f units want body uris
	units=$(recipe_units "$rec")
	want=$(test_units "$DETECT_TEST")
	[ -n "$want" ] || echo "no build line found in $(basename "$DETECT_TEST")"
	[ "$units" = "$want" ] || echo "compile units (${units//$'\n'/ }) differ from the detect test's (${want//$'\n'/ })"
	body=$(do_compile_body "$rec")
	# A captured list, not uri_files | grep -q: under pipefail an early grep
	# exit is a SIGPIPE failure of the pipe.
	uris=$'\n'$(uri_files "$rec")$'\n'
	for f in $SOURCES; do
		case $uris in *$'\n'"$f"$'\n'*) ;; *) echo "SRC_URI does not name $f" ;; esac
		case $body in *"$f"*) ;; *) echo "do_compile does not name $f" ;; esac
	done
	case $uris in *$'\n'"$NAME.service"$'\n'*) ;; *) echo "SRC_URI does not name the unit" ;; esac
	for f in $uris; do
		case $f in "$NAME.service") ;; "$SRC"/detector* | "$SRC"/reader*) ;; *) echo "SRC_URI names $f" ;; esac
	done
	if grep -vqx 'file://' < <(grep -E '^SRC_URI' "$rec" | grep -oE '[A-Za-z][A-Za-z0-9+.-]*://'); then
		echo "SRC_URI has a scheme other than file"
	fi
	grep -qxF 'LICENSE = "AGPL-3.0-only"' "$rec" || echo "LICENSE is not AGPL-3.0-only"
	# shellcheck disable=SC2016  # literal $ text, matched not expanded
	grep -qxF 'LIC_FILES_CHKSUM = "file://${COMMON_LICENSE_DIR}/AGPL-3.0-only;md5=73f1eb20517c55bf9493b7dd6e480788"' "$rec" || echo "LIC_FILES_CHKSUM is not that of AGPL-3.0-only"
	# shellcheck disable=SC2016  # literal $ text, matched not expanded
	grep -qxF 'S = "${UNPACKDIR}"' "$rec" || echo "S is not UNPACKDIR"
	# shellcheck disable=SC2016  # literal $ text, matched not expanded
	grep -qxF 'FILESEXTRAPATHS:prepend := "${THISDIR}/../../..:"' "$rec" || echo "FILESEXTRAPATHS is not the repository root"
	grep -qE '^RDEPENDS:\$\{PN\} = "([^"]* )?libgpiod-tools( [^"]*)?"' "$rec" || echo "RDEPENDS does not name libgpiod-tools (gpioget)"
	grep -qE 'install -m 0755 \$\{B\}/hsd-a55-detect \$\{D\}\$\{sbindir\}/hsd-a55-detect$' "$rec" || echo "hsd-a55-detect not installed at 0755 in sbindir"
	grep -qE "install -m 0755 \\\$\\{S\\}/$SRC/detector-collect.sh \\\$\\{D\\}\\\$\\{sbindir\\}/hsd-a55-collect\$" "$rec" || echo "the collector is not installed as hsd-a55-collect"
	grep -qE "^SYSTEMD_SERVICE:\\\$\\{PN\\} = \"$NAME.service\"" "$rec" || echo "SYSTEMD_SERVICE is not the unit"
	for f in tamper_event quarantine IMAGE_INSTALL: docs/hsm-self-defence; do
		if grep -qF "$f" "$rec"; then echo "recipe names $f"; fi
	done
	return 0
}

# check_unit UNIT: the unit's shape; prints problems, empty is clean.
check_unit() {
	local u=$1 l n=0 coll=0 det=0
	grep -qx 'Type=oneshot' "$u" || echo "not a oneshot"
	grep -qx 'RuntimeDirectory=hsd-a55' "$u" || echo "no RuntimeDirectory=hsd-a55"
	grep -qx 'DefaultDependencies=no' "$u" || echo "not early at boot (DefaultDependencies)"
	grep -qx 'WantedBy=sysinit.target' "$u" || echo "not wanted by sysinit.target"
	while IFS= read -r l; do
		case $l in
		ExecStart=*)
			n=$((n + 1))
			case $l in
			'ExecStart=@SBINDIR@/hsd-a55-collect /run/hsd-a55') [ "$coll" -ne 0 ] || coll=$n ;;
			'ExecStart=-@SBINDIR@/hsd-a55-collect '*) echo "the collector's status is ignored (ExecStart=-): a collector fault would not fail the unit" ;;
			'ExecStart=@SBINDIR@/hsd-a55-detect --out /run/hsd-a55/record') [ "$det" -ne 0 ] || det=$n ;;
			*) echo "unexpected line: $l" ;;
			esac
			;;
		esac
	done <"$u"
	if [ "$coll" -eq 0 ] || [ "$det" -eq 0 ] || [ "$coll" -gt "$det" ]; then
		echo "the collector does not run before hsd-a55-detect --out /run/hsd-a55/record"
	fi
	return 0
}

# check_images LAYERDIR: no image recipe and no conf file names the package.
check_images() {
	local pi=$1 f
	for f in "$pi"/recipes-core/images/*.bb; do
		if grep -qF "$NAME" "$f"; then echo "$(basename "$f") names $NAME"; fi
	done
	if grep -rqF "$NAME" "$pi/conf"; then echo "a conf file names $NAME"; fi
	return 0
}

report() { # name problems
	if [ -z "$2" ]; then pass "$1"; else fail "$1" "$2"; fi
}

report "recipe: units equal the detect test's, full-path sources, file:// only, RDEPENDS, installs" "$(check_recipe "$REC")"
report "unit: early oneshot, RuntimeDirectory, collector then detect --out /run/hsd-a55/record" "$(check_unit "$UNIT")"
report "no image recipe or conf file names $NAME" "$(check_images "$PI")"
# shellcheck disable=SC2016  # the script's $1 and $2 expand in sh, not here
expect "every SRC_URI source exists in the repository" sh -c '
	for f in $2; do [ -f "$1/$f" ] || exit 1; done' sh "$ROOT" "$SOURCES"

# The build: the recipe's units and flags, on the host compiler.
if ! command -v cc >/dev/null 2>&1; then
	fail "build: no C compiler (cc) on PATH"
	finish
fi
mapfile -t units < <(recipe_units "$REC")
mapfile -t flags < <(recipe_flags "$REC")
expect "build: the recipe's flags include -Werror" test -n "$(printf '%s\n' "${flags[@]}" | grep -x -- -Werror)"
bin=$TMP_ROOT/bin
mkdir -p "$bin"
run sh -c 'cd "$1" && shift && "$@"' sh "$ROOT" cc "${flags[@]}" -o "$bin/hsd-a55-detect" "${units[@]}"
check "build: hsd-a55-detect compiles from the recipe's list" 0

# golden <name>: the text of static const char <name>[] in reader_test.c.
golden() {
	local t line out=
	t=$(<"$ROOT/$SRC/reader_test.c")
	t=${t#*"$1"\[\] =}
	t=${t%%;*}
	while IFS= read -r line; do
		line=${line#"${line%%[![:space:]]*}"}
		[ -n "$line" ] || continue
		line=${line#\"}
		line=${line%\"}
		out+=$line
	done <<<"$t"
	printf '%b' "$out"
}
golden golden_full >"$TMP_ROOT/golden_full"

# The fake root: every file input of the golden record; the two command
# inputs come from the fake commands through the real collector.
fr=$TMP_ROOT/root
put() {
	mkdir -p "$(dirname "$fr/$1")"
	printf '%b' "$2" >"$fr/$1"
}
pfx='[    0.512345] imx-sm-misc scmi_dev.5: '
put sys/class/watchdog/watchdog0/bootstatus '32\n'
put hsd-a55-placeholder/ele_stats/timeout_count '3\n'
put hsd-a55-placeholder/ele_stats/recovery_count '1\n'
put hsd-a55-placeholder/ele_stats/circuit_breaker_state 'closed\n'
put sys/kernel/security/lockdown 'none [integrity] confidentiality\n'
put hsd-a55-placeholder/case_switch/value '1\n'
fake=$TMP_ROOT/fakebin
mkdir -p "$fake"
printf '%b' "[    0.100000] Booting Linux on physical CPU 0x0\n${pfx}SYS Boot reason: wdog3, origin: 2, errid: -1\n${pfx}SYS shutdown reason: wdog3, origin: 2, errid: -1\n${pfx}LM Boot reason: sw, origin: 7, errid: 0\n" >"$TMP_ROOT/dmesg.txt"
printf '#!/bin/sh\ncat "%s"\n' "$TMP_ROOT/dmesg.txt" >"$fake/dmesg"
# shellcheck disable=SC2016  # the fake's own $1, expanded when it runs
printf '#!/bin/sh\n[ "$1" = status ] || exit 1\necho "rootfs: 0 2097152 verity V"\n' >"$fake/dmsetup"
printf '#!/bin/sh\necho 1\n' >"$fake/gpioget"
cp "$ROOT/$SRC/detector-collect.sh" "$bin/hsd-a55-collect"
chmod 0755 "$fake"/* "$bin/hsd-a55-collect"

# run_unit UNIT FAKEBIN: the unit's own ExecStart lines, in order, as systemd
# runs a oneshot: @SBINDIR@ is the temp bin dir, /run/hsd-a55 the fake root's,
# and the detector reads the fake root. A line that exits non-zero fails the
# unit and stops it, unless it carries the "-" prefix (its status ignored).
# The RuntimeDirectory is made as systemd would make it. Sets n (the lines
# run), unit_rc (0, or the status of the line that failed the unit) and
# unit_out (that line's output).
run_unit() {
	local l ign argv
	rm -rf "$fr/run/hsd-a55"
	mkdir -p "$fr/run/hsd-a55"
	chmod 0700 "$fr/run/hsd-a55"
	n=0
	unit_rc=0
	unit_out=
	while IFS= read -r l; do
		case $l in ExecStart=*) ;; *) continue ;; esac
		n=$((n + 1))
		l=${l#ExecStart=}
		ign=0
		case $l in -*) ign=1 l=${l#-} ;; esac
		l=${l//@SBINDIR@/$bin}
		l=${l//\/run\/hsd-a55/$fr/run/hsd-a55}
		read -r -a argv <<<"$l"
		case ${argv[0]} in */hsd-a55-detect) argv+=(--root "$fr") ;; esac
		run env PATH="$2:$PATH" "${argv[@]}"
		if [ "$RC" -ne 0 ] && [ "$ign" -eq 0 ]; then
			unit_rc=$RC
			unit_out=$OUT
			return 0
		fi
	done <"$1"
}
run_unit "$UNIT" "$fake"
if [ "$unit_rc" -eq 0 ]; then
	pass "unit: every ExecStart line exited 0"
else
	fail "unit: every ExecStart line exited 0" "line $n, rc $unit_rc: $unit_out"
fi
expect "unit: two ExecStart lines ran" test "$n" -eq 2
expect "unit: the collector wrote kernel-log" test -s "$fr/run/hsd-a55/kernel-log"
expect "unit: the collector wrote dmsetup-status" test -s "$fr/run/hsd-a55/dmsetup-status"
if cmp -s "$fr/run/hsd-a55/record" "$TMP_ROOT/golden_full"; then
	pass "unit: the record under /run/hsd-a55 is the golden record"
else
	fail "unit: the record under /run/hsd-a55 is the golden record" "$(diff "$TMP_ROOT/golden_full" "$fr/run/hsd-a55/record" 2>&1 | head -n 5)"
fi

# fakes_with NAME SCRIPT: a copy of the good fakes with NAME replaced.
fakes_with() {
	local d
	d=$(mktemp -d "$TMP_ROOT/fakes.XXXXXX")
	cp "$fake"/* "$d/"
	printf '#!/bin/sh\n%s\n' "$2" >"$d/$1"
	chmod 0755 "$d/$1"
	printf '%s' "$d"
}
# A collector fault (a dmesg that fails, a dmesg or dmsetup that prints
# nothing) fails the unit at the collector's line: never read as absent.
fault_dmesg=$(fakes_with dmesg 'exit 1')
for spec in "a failing dmesg:$fault_dmesg" "an empty dmesg:$(fakes_with dmesg 'exit 0')" \
	"an empty dmsetup:$(fakes_with dmsetup 'exit 0')"; do
	run_unit "$UNIT" "${spec#*:}"
	expect "unit: ${spec%%:*} fails the unit at the collector (line 1)" test "line $n rc $unit_rc" = "line 1 rc 1"
	expect "unit: ${spec%%:*} names the fault" test "${unit_out/not collected/}" != "$unit_out"
done
# A not-available input (gpioget's own answer for an unknown line: no
# overlay) is the collector's exit 0: the unit runs on and succeeds.
run_unit "$UNIT" "$(fakes_with gpioget 'echo "gpioget: cannot find line '"'case-open'"'" >&2; exit 1')"
expect "unit: a not-available case switch does not fail the unit" test "line $n rc $unit_rc" = "line 2 rc 0"
expect "unit: the record is written when an input is not available" test -s "$fr/run/hsd-a55/record"

# collector_fault NAME INPUT FAKEBIN: the unit fails at the collector's line
# (exit 1), INPUT named as not collected, and the detector never runs, so no
# record is written.
collector_fault() {
	run_unit "$UNIT" "$3"
	expect "unit: $1 fails the unit at the collector (line 1)" test "line $n rc $unit_rc" = "line 1 rc 1"
	expect "unit: $1 names $2 as not collected" test "${unit_out/"$2 not collected"/}" != "$unit_out"
	expect "unit: $1 leaves no record" test ! -e "$fr/run/hsd-a55/record"
}
# A dmsetup that fails after printing its usual line is a failed read, not
# "not available" (that is only no dmsetup on PATH).
collector_fault "a failing dmsetup" dmsetup-status "$(fakes_with dmsetup 'echo "rootfs: 0 2097152 verity V"; echo "dmsetup: status ioctl failed" >&2; exit 1')"
# A gpioget that faults (another exit status and message than its answer for
# an unknown line) is a failed read of the case switch, not "not available".
collector_fault "a faulting gpioget" case-switch "$(fakes_with gpioget 'echo "gpioget: unable to request line: Device or resource busy" >&2; exit 2')"
# A reader fault: an input of the fake root that cannot be opened makes
# hsd-a55-detect exit 3 at the unit's second line, and the unit fails. The
# detector's record marks that field unreadable, never absent; systemd
# removes the RuntimeDirectory, record included, when the unit fails (the
# unit sets no RuntimeDirectoryPreserve=). The input is a UNIX socket: open(2)
# of a socket fails (ENXIO) for every user, root included, so the case runs
# under any uid (mode 000 would not stop root). The socket is bound from the
# file's directory by a relative name, as a long temp path can pass the
# 108-byte socket path limit; the socket file stays after python3 exits.
lk=$fr/sys/kernel/security/lockdown
rm -f "$lk"
(cd "$(dirname "$lk")" && python3 -I -c 'import socket, sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' lockdown)
expect "unit: the lockdown input is a socket for the unreadable-input case" test -S "$lk"
run_unit "$UNIT" "$fake"
rm -f "$lk"
put sys/kernel/security/lockdown 'none [integrity] confidentiality\n'
expect "unit: an unreadable input fails the unit at the detector (line 2, exit 3)" test "line $n rc $unit_rc" = "line 2 rc 3"
expect "unit: the detector's record marks the unreadable input unreadable, not absent" grep -qx 'lockdown.state=unreadable' "$fr/run/hsd-a55/record"
expect "unit: the detector's summary names lockdown unreadable (not not-regular or symlink)" test "${unit_out/" lockdown=unreadable "/}" != "$unit_out"
# shellcheck disable=SC2016  # the script's $1 expands in sh, not here
expect "unit: no RuntimeDirectoryPreserve= (a failed unit's record is removed with /run/hsd-a55)" sh -c '! grep -q "^RuntimeDirectoryPreserve=" "$1"' sh "$UNIT"

# Negatives in scratch copies; each must be reported.
neg() { # name problems
	if [ -n "$2" ]; then pass "negative: $1"; else fail "negative: $1 was not caught"; fi
}
s=$(mktemp -d "$TMP_ROOT/neg.XXXXXX")
mkdir -p "$s/pi"
cp "$REC" "$s/unit.bb"
sed -i 's| hsm-self-defence/a55/reader.c hsm-self-defence/a55/detector.c| hsm-self-defence/a55/detector.c|' "$s/unit.bb"
neg "a compile line without reader.c" "$(check_recipe "$s/unit.bb")"
cp "$REC" "$s/te.bb"
sed -i 's|file://hsm-self-defence/a55/reader.h|file://hsm-self-defence/a55/reader.h file://hsm-self-defence/a55/tamper_event.c|' "$s/te.bb"
neg "a SRC_URI naming tamper_event.c" "$(check_recipe "$s/te.bb")"
cp "$REC" "$s/dir.bb"
sed -i 's|file://hsm-self-defence/a55/detector.h|file://hsm-self-defence/|' "$s/dir.bb"
neg "a SRC_URI naming the directory, not detector.h" "$(check_recipe "$s/dir.bb")"
cp "$REC" "$s/gpio.bb"
sed -i 's|libgpiod-tools|libgpiod|' "$s/gpio.bb"
neg "RDEPENDS without libgpiod-tools" "$(check_recipe "$s/gpio.bb")"
cp "$UNIT" "$s/out.service"
sed -i 's|--out /run/hsd-a55/record|--out /var/lib/hsd-a55/record|' "$s/out.service"
neg "a unit writing the record outside /run" "$(check_unit "$s/out.service")"
cp "$UNIT" "$s/order.service"
sed -i '/hsd-a55-collect/d' "$s/order.service"
printf 'ExecStartPost=-@SBINDIR@/hsd-a55-collect /run/hsd-a55\n' >>"$s/order.service"
neg "a unit without the collector before the detector" "$(check_unit "$s/order.service")"
cp "$UNIT" "$s/dash.service"
sed -i 's|^ExecStart=@SBINDIR@/hsd-a55-collect |ExecStart=-@SBINDIR@/hsd-a55-collect |' "$s/dash.service"
neg "a unit that ignores the collector's status (ExecStart=-)" "$(check_unit "$s/dash.service")"
run_unit "$s/dash.service" "$fault_dmesg"
if [ "$unit_rc" -eq 0 ]; then dash_run="the unit succeeded on a collector fault"; else dash_run=; fi
neg "a unit with ExecStart=- run on a collector fault" "$dash_run"
cp "$UNIT" "$s/rt.service"
sed -i '/^RuntimeDirectory=/d' "$s/rt.service"
neg "a unit without RuntimeDirectory" "$(check_unit "$s/rt.service")"
cp -R "$PI/." "$s/pi/"
printf 'CORE_IMAGE_EXTRA_INSTALL += "%s"\n' "$NAME" >>"$s/pi/recipes-core/images/trusted-imx95-image-debug.bb"
neg "an image naming the package" "$(check_images "$s/pi")"

finish

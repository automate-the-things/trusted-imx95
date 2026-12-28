#!/usr/bin/env bash
# The on-target check of a booted image (scripts/platform-image-target-check.sh),
# run with a stand-in ssh first on PATH: each remote command is answered from a
# fixture directory, keyed on the command. The persist steps run their remote
# script with sh on a fake board under the temp dir (paths rewritten), so the
# marker values the script makes at run time travel for real. One passing set
# per SYSTEMD_AUTO_ENABLE value; each failing fixture changes one thing and
# must fail the script, never skip. No board, no network, no bitbake.
set -u
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

scratch=$(mktemp -d)
trap 'rm -rf "$scratch" "$TMP_ROOT"' EXIT

script=$ROOT/scripts/platform-image-target-check.sh
recipe=$ROOT/platform-image/recipes-security/xkmsd/xkmsd_git.bb
bin=$scratch/bin
mkdir -p "$bin"
cat >"$bin/ssh" <<'EOF'
#!/usr/bin/env bash
# Stand-in ssh: logs its arguments, reads the remote script from stdin and
# answers from the files of $FAKE_FIX (the persist scripts run on $FAKE_BOARD).
printf 'ssh %s\n' "$*" >>"$FAKE_SSH_LOG"
if [ "${FAKE_SSH_DOWN:-}" = 1 ]; then
	echo "ssh: connect to host: Connection refused" >&2
	exit 255
fi
s=$(cat)
f=$FAKE_FIX
ans() { # NAME: the fixture file NAME, logged
	echo "REMOTE $1" >>"$FAKE_SSH_LOG"
	cat "$f/$1"
}
case $s in
*PERSIST_PHASE=*)
	echo "REMOTE persist" >>"$FAKE_SSH_LOG"
	from='P=/var/lib/xkms/' to="P=$FAKE_BOARD/state/"
	s=${s//"$from"/"$to"}
	from='V=/tmp/' to="V=$FAKE_BOARD/tmp/"
	s=${s//"$from"/"$to"}
	from='B=/proc/sys/kernel/random/boot_id' to="B=$FAKE_BOARD/boot_id"
	s=${s//"$from"/"$to"}
	# FAKE_PLANT_SYMLINK=TARGET: the daemon's account has guessed a marker's
	# name (FAKE_PLANT_AT: P, the persistent one, by default, or V) and
	# planted a symlink to TARGET there.
	if [ -n "${FAKE_PLANT_SYMLINK:-}" ]; then
		while IFS= read -r l; do
			case $l in "${FAKE_PLANT_AT:-P}="*) ln -s "$FAKE_PLANT_SYMLINK" "${l#*=}" ;; esac
		done <<<"$s"
	fi
	# FAKE_KEEP_MARKERS=1: the board cannot remove the markers.
	if [ "${FAKE_KEEP_MARKERS:-}" = 1 ]; then
		from='rm -f' to=': rm -f'
		s=${s//"$from"/"$to"}
	fi
	# FAKE_PERSIST_WRITE_FAIL=1: the persistent marker is created new, then its
	# write fails (a full or failing disk): an empty file is left at the name.
	if [ "${FAKE_PERSIST_WRITE_FAIL:-}" = 1 ]; then
		from='>"$P" )' to='>"$P" && : >|"$P"; exit 1 )'
		s=${s//"$from"/"$to"}
	fi
	# FAKE_PERSIST_LOST=1: the script runs on the board, its answer is lost.
	if [ "${FAKE_PERSIST_LOST:-}" = 1 ]; then
		printf '%s\n' "$s" | sh -s >/dev/null
		exit 255
	fi
	printf '%s\n' "$s" | sh -s
	;;
*CONFIG_READ*)
	# The read of xkmsd's configuration: the script is logged, so a test can
	# see which path was read.
	printf 'SCRIPT %s\n' "$s" >>"$FAKE_SSH_LOG"
	ans config
	;;
*"-p ExecStart"*) ans execstart ;;
*"start --no-block"*) ans bounded ;;
*"-p LoadState"*) ans unitstate ;;
*"findmnt -n -P -o TARGET,SOURCE"*) ans mounts ;;
*PKNAME*) ans disk ;;
# The xkmsd target check's commands (enable).
*"remount,ro"*) ans x-rotest ;;
*"systemctl show xkmsd.service"*) ans x-show ;;
*"systemctl show var-lib-xkms.mount"*) ans x-mountunit ;;
*"/status"*) ans x-status ;;
*"id -u xkmsd"*) ans x-ids ;;
*findmnt*) ans x-mount ;;
*"stat -c"*) ans x-stat ;;
*)
	echo "fake ssh: unexpected remote command: $s" >&2
	exit 99
	;;
esac
EOF
# Stand-in sync: the persist script runs on this host, whose disks it must not flush.
cat >"$bin/sync" <<'EOF'
#!/bin/sh
echo "REMOTE sync" >>"$FAKE_SSH_LOG"
exit 0
EOF
chmod +x "$bin/ssh" "$bin/sync"

# The good fixture (disable): the root partition read-only, the two writable
# layout mounts, xkmsd.service installed but disabled and inactive, a start
# that ends at the start limit.
good=$scratch/good
mkdir -p "$good"
cat >"$good/mounts" <<'EOF'
TARGET="/" SOURCE="/dev/mmcblk1p3" FSTYPE="ext4" LABEL="root" PARTLABEL="root" OPTIONS="ro,relatime"
TARGET="/dev" SOURCE="devtmpfs" FSTYPE="devtmpfs" LABEL="" PARTLABEL="" OPTIONS="rw,relatime"
TARGET="/boot" SOURCE="/dev/mmcblk1p1" FSTYPE="vfat" LABEL="boot" PARTLABEL="" OPTIONS="ro,relatime"
TARGET="/var/volatile" SOURCE="tmpfs" FSTYPE="tmpfs" LABEL="" PARTLABEL="" OPTIONS="rw,relatime"
TARGET="/var/lib/xkms" SOURCE="/dev/mmcblk1p4" FSTYPE="ext4" LABEL="xkms-state" PARTLABEL="" OPTIONS="rw,nosuid,nodev,noexec,noatime"
TARGET="/data" SOURCE="/dev/mmcblk1p5" FSTYPE="ext4" LABEL="tee-data" PARTLABEL="tee-data" OPTIONS="rw,nosuid,nodev,noexec"
EOF
printf 'PKNAME=mmcblk1\nTYPE=SD\nREMOVABLE=0\n' >"$good/disk"
printf 'LoadState=loaded\nUnitFileState=disabled\nActiveState=inactive\n' >"$good/unitstate"
cat >"$good/bounded" <<'EOF'
START=ok
FINAL_STATE=failed
RESULT=start-limit-hit
ELAPSED=27
RESET=ok
AFTER_STATE=inactive
EOF
# The unit's command line and environment as systemctl show answers them, and
# the configuration file it names: the shipped xkmsd.yaml (no key custody).
printf '%s\n' 'ExecStart={ path=/usr/bin/xkmsd ; argv[]=/usr/bin/xkmsd --config /etc/xkms/xkmsd.yaml ; ignore_errors=no ; start_time=[n/a] ; stop_time=[n/a] ; pid=0 ; code=(null) ; status=0/0 }' \
	'Environment=' 'EnvironmentFiles=' >"$good/execstart"
{
	echo CONFIG_READ=ok
	cat "${recipe%/*}/files/xkmsd.yaml"
} >"$good/config"
# What scripts/platform-image-xkmsd-target-check.sh reads on a healthy unit.
cat >"$good/x-show" <<'EOF'
ActiveState=active
SubState=running
MainPID=412
User=xkmsd
Group=xkmsd
NoNewPrivileges=yes
PrivateTmp=yes
ProtectSystem=strict
ProtectHome=yes
ProtectProc=invisible
ProtectKernelTunables=yes
ProtectKernelModules=yes
ProtectKernelLogs=yes
ProtectClock=yes
ProtectControlGroups=yes
RestrictNamespaces=yes
RestrictRealtime=yes
RestrictSUIDSGID=yes
LockPersonality=yes
CapabilityBoundingSet=
UMask=0077
EOF
printf '995\n994\n' >"$good/x-ids"
printf 'Name:\txkmsd\nUid:\t995\t995\t995\t995\nGid:\t994\t994\t994\t994\nCapInh:\t0000000000000000\nCapPrm:\t0000000000000000\nCapEff:\t0000000000000000\nCapBnd:\t0000000000000000\nCapAmb:\t0000000000000000\nNoNewPrivs:\t1\nSeccomp:\t2\n' >"$good/x-status"
printf 'TARGET="/var/lib/xkms" FSTYPE="ext4" LABEL="xkms-state" OPTIONS="rw,nosuid,nodev,noexec,noatime"\n' >"$good/x-mount"
printf 'ActiveState=active\nWhere=/var/lib/xkms\nWhat=/dev/disk/by-label/xkms-state\n' >"$good/x-mountunit"
printf '995 994 750\n' >"$good/x-stat"
printf 'STOP=ok\nREMOUNT_RO=ok\nRO_OPTS=ro,nosuid,nodev,noexec\nSTART_RC=1\nSTART_STATE=inactive\nRESTORE_RW=ok\nRESTORE_START=ok\n' >"$good/x-rotest"

# variant NAME FILE FROM TO: a copy of FIX (default the good fixture) whose
# FILE has FROM replaced by TO (the whole file when FROM is empty).
variant() {
	local d=$scratch/v-$1 c
	rm -rf "$d"
	cp -R "${FIX:-$good}" "$d"
	if [ -z "$3" ]; then
		printf '%s' "$4" >"$d/$2"
	else
		c=$(<"$d/$2")
		printf '%s\n' "${c//"$3"/"$4"}" >"$d/$2"
	fi
	printf '%s' "$d"
}

# The enable fixture and a copy of the recipe that says enable.
FIX=
enable=$(variant enable unitstate 'UnitFileState=disabled
ActiveState=inactive' 'UnitFileState=enabled
ActiveState=active')
mkdir -p "$scratch/recipe-enable/files"
c=$(<"$recipe")
# shellcheck disable=SC2016 # the recipe's literal ${PN}
from='SYSTEMD_AUTO_ENABLE:${PN} = "disable"'
printf '%s\n' "${c//"$from"/"${from/disable/enable}"}" >"$scratch/recipe-enable/xkmsd_git.bb"
cp "${recipe%/*}/files/xkmsd.service" "$scratch/recipe-enable/files/"
mkdir -p "$scratch/recipe-none/files"
printf '%s\n' 'SUMMARY = "no switch"' >"$scratch/recipe-none/xkmsd_git.bb"

board=$scratch/board
pfile=$scratch/host/persist
tc() { # FIXTURE_DIR [VAR=value...] [-- ARGS...]: the script against a fixture
	local fix=$1 envs=()
	shift
	while [ "$#" -gt 0 ] && [ "$1" != -- ]; do
		envs+=("$1")
		shift
	done
	[ "$#" -eq 0 ] || shift
	: >"$scratch/ssh.log"
	run env PATH="$bin:$PATH" PI_TARGET_HOST=board.invalid FAKE_FIX="$fix" FAKE_BOARD="$board" \
		FAKE_SSH_LOG="$scratch/ssh.log" PI_TARGET_PERSIST_FILE="$pfile" ${envs[@]+"${envs[@]}"} bash "$script" "$@"
}
logged() { # PATTERN: the ssh log holds PATTERN
	local l
	while IFS= read -r l; do case $l in *"$1"*) return 0 ;; esac; done <"$scratch/ssh.log"
	return 1
}
not_logged() { ! logged "$1"; }
log_check() { # NAME CMD...: pass when the command succeeds
	local name=$1
	shift
	if "$@"; then pass "$name"; else fail "$name" "ssh log: $(<"$scratch/ssh.log")"; fi
}
last_line() { # NAME WANT: the last line of the output is WANT
	if [ "${OUT##*$'\n'}" = "$2" ]; then pass "$1"; else fail "$1" "last line '${OUT##*$'\n'}', want '$2'"; fi
}
new_board() { # a fresh fake board: the state and /tmp directories, a boot id
	rm -rf "$board"
	mkdir -p "$board/state" "$board/tmp"
	od -An -tx1 -N8 /dev/urandom | tr -d ' \n' >"$board/boot_id"
}
marker() { # KEY DIR: the fake board path of the marker the host record names as KEY
	local l n=
	if [ -r "$pfile" ]; then
		while IFS= read -r l; do case $l in "$1="*) n=${l#*=} ;; esac; done <"$pfile"
	fi
	printf '%s/.platform-image-target-check.%s' "$board/$2" "$n"
}
reboot_board() { # KEEP_TMP: a new boot id; /tmp emptied unless KEEP_TMP=1
	od -An -tx1 -N8 /dev/urandom | tr -d ' \n' >"$board/boot_id"
	[ "${1:-0}" = 1 ] || rm -f "$board/tmp/".??* "$board/tmp/"*
}
new_board

# --- The passing sets ---------------------------------------------------------
tc "$good"
check "pass (disable): a healthy booted image passes" 0 \
	"ok   / is the partition labelled root, mounted read-only (/dev/mmcblk1p3)" \
	"INFO the root lies on /dev/mmcblk1p3, disk mmcblk1 (device type SD, removable 0)" \
	"ok   the writable block mounts are exactly /var/lib/xkms (xkms-state) and /data (tee-data)" \
	"ok   xkmsd.service is installed, not enabled and not active, as the recipe says (disable)"
last_line "pass (disable): the last line is the PASS summary" "SUMMARY platform-image-target-check: PASS"
log_check "pass (disable): the xkmsd target check did not run" not_logged "REMOTE x-show"
log_check "pass (disable): no start without --bounded-restart" not_logged "REMOTE bounded"

tc "$enable" PI_TARGET_RECIPE="$scratch/recipe-enable/xkmsd_git.bb"
check "pass (enable): an enabled unit runs the xkmsd target check and takes its pass" 0 \
	"xkmsd-target-check: all passed" "ok   xkmsd.service is enabled, as the recipe says (enable), and the xkmsd target check passed"
last_line "pass (enable): the last line is the PASS summary" "SUMMARY platform-image-target-check: PASS"
log_check "pass (enable): the xkmsd check ran over the same host" logged "REMOTE x-rotest"

tc "$good" -- --bounded-restart
check "pass: --bounded-restart, the start ends at the start limit and is reset" 0 \
	"ok   one start of xkmsd.service ends failed at its start limit (27 s of 300 s), and the failed state was reset"
log_check "pass: the bounded-restart run waits at most the unit's 300 s" logged "REMOTE bounded"
log_check "pass: --bounded-restart reads the configuration the unit's ExecStart names" logged "SCRIPT f='/etc/xkms/xkmsd.yaml'"
tc "$(variant cfgpath execstart '--config /etc/xkms/xkmsd.yaml' '--config=/etc/xkms/board.yaml')" -- --bounded-restart
check "pass: --bounded-restart takes the config path from ExecStart (--config=FILE)" 0 "ends failed at its start limit"
log_check "pass: the config read is of the ExecStart path, not a path the host guessed" logged "SCRIPT f='/etc/xkms/board.yaml'"
tc "$(variant cfgcomment config 'datastore:' '# default_backend: "software"
datastore:')" -- --bounded-restart
check "pass: a comment that names a backend is not a setting" 0 "ends failed at its start limit"

# /boot: the vfat partition labelled boot, mounted read-only (the wks gives it
# --fsoptions ro), is not a writable mount.
tc "$good"
check "pass: /boot read-only, the vfat partition labelled boot" 0 \
	"ok   the writable block mounts are exactly /var/lib/xkms (xkms-state) and /data (tee-data)"

new_board
tc "$good" -- --persist write
check "pass: --persist write writes the markers and prints the reboot command" 0 \
	"ok   markers written under /var/lib/xkms and /tmp" "  ssh -- board.invalid reboot" "ARGS='--persist verify'"
pv=$(cat "$(marker persist_name state)" 2>/dev/null)
if [[ $pv =~ ^[0-9a-f]{32}$ ]] && [ -f "$(marker volatile_name tmp)" ]; then pass "pass: the persist write left a run-time marker on the fake board"; else fail "pass: the persist write left a run-time marker on the fake board" "marker '$pv'"; fi
log_check "pass: --persist write rebooted nothing" not_logged "reboot"
log_check "pass: --persist write flushes the markers to disk" logged "REMOTE sync"
first=$pv
first_name=$(marker persist_name state)
cp "$pfile" "$scratch/record.1"
tc "$good" -- --persist write
check "fail: a second --persist write while one is recorded is refused" 1 \
	"FAIL: a persist write is already recorded in $pfile: run --persist verify first"
log_check "fail: the refused write ran nothing on the board" not_logged "REMOTE persist"
if cmp -s "$pfile" "$scratch/record.1"; then pass "fail: the refused write leaves the first record as it was"; else fail "fail: the refused write leaves the first record as it was"; fi
nstate=("$board/state/".??*) ntmp=("$board/tmp/".??*)
if [ "${#nstate[@]}" -eq 1 ] && [ -e "${nstate[0]}" ] && [ "${#ntmp[@]}" -eq 1 ] && [ -e "${ntmp[0]}" ]; then pass "fail: the refused write made no new marker"; else fail "fail: the refused write made no new marker" "${nstate[*]} ${ntmp[*]}"; fi
reboot_board
pm=$(marker persist_name state)
tc "$good" -- --persist verify
check "pass: --persist verify after a reboot reads the marker back and removes it" 0 \
	"ok   the /var/lib/xkms marker read back unchanged after a reboot, the /tmp marker is gone; both removed"
if [ "$pm" = "$first_name" ] && [ ! -e "$pm" ] && [ ! -e "$pfile" ] && [ -z "$(ls -A "$board/state")" ]; then pass "pass: the first write's marker and the host record are removed"; else fail "pass: the first write's marker and the host record are removed"; fi
tc "$good" -- --persist write
if [ "$(marker persist_name state)" != "$first_name" ] && [ "$(cat "$(marker persist_name state)" 2>/dev/null)" != "$first" ]; then pass "pass: each write makes a new marker name and value"; else fail "pass: each write makes a new marker name and value"; fi
reboot_board
tc "$good" -- --persist verify
check "pass: a write after a verify is cleaned up by the next verify" 0 "both removed"

# --- Usage --------------------------------------------------------------------
: >"$scratch/ssh.log"
run env -u PI_TARGET_HOST PATH="$bin:$PATH" FAKE_FIX="$good" FAKE_SSH_LOG="$scratch/ssh.log" bash "$script"
check "usage: no destination exits 2" 2 "PI_TARGET_HOST"
log_check "usage: without a destination nothing was run over ssh" not_logged "ssh "
tc "$good" PI_TARGET_HOST=-oProxyCommand=x
check "usage: a destination that looks like an ssh option exits 2" 2 "PI_TARGET_HOST"
tc "$good" -- --persist later
check "usage: an unknown --persist phase exits 2" 2 "--persist takes write or verify"
tc "$good" -- --reboot
check "usage: an unknown option exits 2" 2 "unknown argument"

# --- Failing fixtures, one per property ---------------------------------------
tc "$good" FAKE_SSH_DOWN=1
check "fail: an unreachable board fails, never skips" 1 "FAIL: cannot read the mount table over ssh"
last_line "fail: the last line is the FAIL summary" "SUMMARY platform-image-target-check: FAIL"
tc "$(variant emptymounts mounts '' '')"
check "fail: an empty mount table answer fails" 1 "FAIL: cannot read the mount table over ssh"
tc "$(variant emptyunit unitstate '' '')"
check "fail: an empty unit answer fails" 1 "FAIL: cannot read the state of xkmsd.service over ssh"

# 1. The root.
tc "$(variant rootrw mounts 'OPTIONS="ro,relatime"' 'OPTIONS="rw,relatime"')"
check "fail: a root mounted read-write" 1 "FAIL: / is mounted read-write"
tc "$(variant rootother mounts 'SOURCE="/dev/mmcblk1p3" FSTYPE="ext4" LABEL="root"' 'SOURCE="/dev/sda1" FSTYPE="ext4" LABEL="rescue"')"
check "fail: a root from another partition" 1 "FAIL: / is /dev/sda1 labelled rescue, not the partition labelled root"

# 2. The writable block mounts.
tc "$(variant extra mounts 'TARGET="/data"' 'TARGET="/home" SOURCE="/dev/mmcblk1p6" FSTYPE="ext4" LABEL="home" PARTLABEL="" OPTIONS="rw"
TARGET="/data"')"
check "fail: a second writable block mount" 1 "FAIL: a writable block mount outside the layout: /home on /dev/mmcblk1p6"
tc "$(variant nodata mounts 'TARGET="/data" SOURCE="/dev/mmcblk1p5" FSTYPE="ext4" LABEL="tee-data" PARTLABEL="tee-data" OPTIONS="rw,nosuid,nodev,noexec"' '')"
check "fail: no /data mount" 1 "FAIL: no writable mount of tee-data on /data"
tc "$(variant nostate mounts 'TARGET="/var/lib/xkms" SOURCE="/dev/mmcblk1p4" FSTYPE="ext4" LABEL="xkms-state" PARTLABEL="" OPTIONS="rw,nosuid,nodev,noexec,noatime"' '')"
check "fail: no /var/lib/xkms mount" 1 "FAIL: no writable mount of xkms-state on /var/lib/xkms"
tc "$(variant statelabel mounts 'LABEL="xkms-state"' 'LABEL="other"')"
check "fail: /var/lib/xkms from another partition" 1 "FAIL: /var/lib/xkms is /dev/mmcblk1p4 labelled other, not xkms-state"
tc "$(variant datapart mounts 'PARTLABEL="tee-data"' 'PARTLABEL="other"')"
check "fail: /data from another GPT partition" 1 "FAIL: /data is /dev/mmcblk1p5 with GPT name other, not tee-data"
bootline='TARGET="/boot" SOURCE="/dev/mmcblk1p1" FSTYPE="vfat" LABEL="boot" PARTLABEL="" OPTIONS="ro,relatime"'
tc "$(variant bootrw mounts "$bootline" "${bootline/ro,relatime/rw,relatime}")"
check "fail: /boot mounted read-write" 1 "FAIL: /boot is mounted read-write (options rw,relatime)"
tc "$(variant bootlabel mounts "$bootline" "${bootline/LABEL=\"boot\"/LABEL=\"rescue\"}")"
check "fail: a read-only /boot from another partition" 1 "FAIL: /boot is /dev/mmcblk1p1 labelled rescue (vfat), not the vfat partition labelled boot"
tc "$(variant bootfs mounts "$bootline" "${bootline/FSTYPE=\"vfat\"/FSTYPE=\"ext4\"}")"
check "fail: a /boot that is not vfat" 1 "FAIL: /boot is /dev/mmcblk1p1 labelled boot (ext4), not the vfat partition labelled boot"
# The image mounts /boot read-only: wic writes a part's --fsoptions as its fstab
# options, and the /boot part carries ro.
wks=$ROOT/platform-image/files/wic/trusted-imx95.wks.in
bootopts=
while IFS= read -r l; do
	case $l in "part /boot "*) [[ $l =~ --fsoptions[=[:space:]]+\"?([^\"[:space:]]+) ]] && bootopts=${BASH_REMATCH[1]} ;; esac
done <"$wks"
case ",$bootopts," in
*,ro,*) pass "wks: the /boot part is mounted read-only (--fsoptions $bootopts)" ;;
*) fail "wks: the /boot part is mounted read-only" "--fsoptions '$bootopts'" ;;
esac

# 3. The unit against the recipe.
tc "$(variant enabled unitstate 'UnitFileState=disabled' 'UnitFileState=enabled')"
check "fail: a unit enabled against the recipe (disable)" 1 "FAIL: xkmsd.service is enabled, but the recipe says disable"
tc "$(variant active unitstate 'ActiveState=inactive' 'ActiveState=active')"
check "fail: a unit active when the recipe says disable" 1 "FAIL: xkmsd.service is active, not inactive, but the recipe says disable"
tc "$(variant notloaded unitstate 'LoadState=loaded' 'LoadState=not-found')"
check "fail: a unit that is not installed" 1 "FAIL: xkmsd.service is not installed"
tc "$good" PI_TARGET_RECIPE="$scratch/recipe-enable/xkmsd_git.bb"
check "fail: a disabled unit when the recipe says enable" 1 "FAIL: xkmsd.service is disabled, but the recipe says enable"
FIX=$enable
tc "$(variant xbad x-show 'User=xkmsd' 'User=root')" PI_TARGET_RECIPE="$scratch/recipe-enable/xkmsd_git.bb"
FIX=
check "fail: enable takes the xkmsd target check's failure" 1 "FAIL: xkmsd.service User is 'root'" "FAIL: the xkmsd target check failed"
tc "$good" PI_TARGET_RECIPE="$scratch/recipe-none/xkmsd_git.bb"
check "fail: a recipe without SYSTEMD_AUTO_ENABLE" 1 "does not set SYSTEMD_AUTO_ENABLE once"

# 4. The bounded restart.
tc "$(variant loop bounded 'FINAL_STATE=failed
RESULT=start-limit-hit' 'FINAL_STATE=activating
RESULT=success
STOPPED=ok')" -- --bounded-restart
check "fail: a restart loop that never reaches failed" 1 "FAIL: xkmsd.service did not reach failed within 300 s"
tc "$(variant result bounded 'RESULT=start-limit-hit' 'RESULT=exit-code')" -- --bounded-restart
check "fail: a failure that is not the start limit" 1 "FAIL: xkmsd.service failed with Result exit-code, not start-limit-hit"
tc "$(variant noreset bounded 'RESET=ok' 'RESET=fail')" -- --bounded-restart
check "fail: a failed state that is not reset" 1 "FAIL: the failed state of xkmsd.service was not reset"
tc "$(variant gate unitstate 'ActiveState=inactive' 'ActiveState=active')" -- --bounded-restart
check "fail: --bounded-restart does not run after a failed check" 1 "FAIL: the bounded-restart check did not run"
log_check "fail: no start was sent after a failed check" not_logged "REMOTE bounded"
tc "$enable" PI_TARGET_RECIPE="$scratch/recipe-enable/xkmsd_git.bb" -- --bounded-restart
check "fail: --bounded-restart on an enabled unit" 1 "FAIL: the bounded-restart check needs the unit disabled"
# A configuration with key custody, or one that cannot be judged, is never
# started: repeated starts against a key-store backend may consume one-time-
# programmable counters.
nostart() { # NAME FIXTURE WANT: --bounded-restart fails with WANT and starts nothing
	tc "$2" -- --bounded-restart
	check "fail: $1" 1 "FAIL: the bounded-restart check did not start xkmsd.service: $3"
	log_check "fail: $1: no start was sent" not_logged "REMOTE bounded"
}
nostart "a configuration with a backends section" "$(variant cbackends config 'datastore:' 'backends:
  software:
    enabled: true
datastore:')" "/etc/xkms/xkmsd.yaml enables key custody (backends)"
nostart "a configuration with a default backend" "$(variant cdefault config 'datastore:' 'default_backend: "software"
datastore:')" "/etc/xkms/xkmsd.yaml enables key custody (default_backend)"
nostart "a configuration with a CA key store" "$(variant cca config 'datastore:' 'ca:
  identity:
    - keystore-type: "Software"
datastore:')" "/etc/xkms/xkmsd.yaml enables key custody (ca)"
nostart "a keystore key under another section" "$(variant ckeystore config 'datastore:' 'tls:
  keystore: "pkcs11"
datastore:')" "/etc/xkms/xkmsd.yaml enables key custody (keystore)"
# The guard is an allowlist: a top-level line passes only as a bare 'key:'
# the shipped configuration writes; every other spelling is refused. Each case
# puts its text where the shipped file's datastore: line is, so the refusal
# names that line ($ds, read from the shipped file), or the next for a nested
# line ($((ds + 1))).
ds=0 ds_n=0
while IFS= read -r ds_l; do
	ds_n=$((ds_n + 1))
	case $ds_l in datastore:*) ds=$ds_n; break ;; esac
done <"${recipe%/*}/files/xkmsd.yaml"
if [ "$ds" -eq 0 ]; then echo "FAIL: no top-level datastore: line in ${recipe%/*}/files/xkmsd.yaml" >&2; exit 1; fi
refused() { # NAME TEXT-BEFORE-DATASTORE WANT
	nostart "$1" "$(variant refused config 'datastore:' "$2
datastore:")" "/etc/xkms/xkmsd.yaml line $3"
}
refused "a double-quoted custody key" '"backends":' "$ds refused: a quoted key"
refused "a single-quoted custody key" "'backends':" "$ds refused: a quoted key"
refused "a custody key with a space before the colon" 'backends :' "$ds refused: a space before the colon"
refused "a default backend with a space before the colon" 'default_backend : "software"' "$ds refused: a space before the colon"
refused "a top-level flow mapping" '{backends: x}' "$ds refused: a flow collection"
refused "a second document" '---
backends:
  software:
    enabled: true' "$ds refused: a document marker"
refused "a top-level merge key" '<<: *x' "$ds refused: an anchor, alias, merge key or tag"
refused "a top-level anchor" '&x backends:' "$ds refused: an anchor, alias, merge key or tag"
refused "a tab-indented top-level key" "$(printf '\tbackends:')" "$ds refused: indented with a tab"
refused "an unknown top-level key" 'vault:' "$ds refused: unknown top-level key vault"
refused "a value on an allowed top-level line" 'tls: {backends: x}' "$ds refused: a value on the top-level line of tls"
refused "a nested anchor" 'server:
  x: &a "y"' "$((ds + 1)) refused: an anchor, alias, merge key, tag, complex key or flow mapping"
refused "a nested flow mapping" 'server:
  x: {keystore: y}' "$((ds + 1)) refused: an anchor, alias, merge key, tag, complex key or flow mapping"
nostart "a document indented one level" "$(variant rindent config 'CONFIG_READ=ok' 'CONFIG_READ=ok
 backends:
  software:')" "/etc/xkms/xkmsd.yaml line 1 refused: indented content before the first top-level key"
nostart "an unreadable configuration" "$(variant cunread config '' 'CONFIG_READ=fail
')" "cannot read its configuration /etc/xkms/xkmsd.yaml"
nostart "an empty configuration answer" "$(variant cempty config '' '')" "cannot read its configuration /etc/xkms/xkmsd.yaml"
nostart "an ExecStart without --config" "$(variant cnoconf execstart ' --config /etc/xkms/xkmsd.yaml' '')" "its ExecStart is not '<binary> --config <file>'"
nostart "an ExecStart with another argument" "$(variant cextra execstart '--config /etc/xkms/xkmsd.yaml' '--config /etc/xkms/xkmsd.yaml --backend x')" "its ExecStart is not '<binary> --config <file>'"
nostart "a relative config path" "$(variant crel execstart '--config /etc/xkms/xkmsd.yaml' '--config xkmsd.yaml')" "its ExecStart is not '<binary> --config <file>'"
nostart "two ExecStart commands" "$(variant ctwo execstart ' }' ' } { path=/usr/bin/xkmsd ; argv[]=/usr/bin/xkmsd --config /etc/xkms/xkmsd.yaml ; ignore_errors=no }')" "its ExecStart is not '<binary> --config <file>'"
nostart "an environment that overrides the configuration" "$(variant cenv execstart 'Environment=' 'Environment=XKMS_DEFAULT_BACKEND=software')" "its environment can override the configuration (Environment=XKMS_DEFAULT_BACKEND=software)"
nostart "an environment file" "$(variant cenvf execstart 'EnvironmentFiles=' 'EnvironmentFiles=/etc/default/xkmsd (ignore_errors=yes)')" "its environment can override the configuration (EnvironmentFiles=/etc/default/xkmsd (ignore_errors=yes))"
nostart "an unreadable ExecStart" "$(variant cnoexec execstart '' '')" "cannot read its ExecStart"

# 5. The persist markers.
new_board
tc "$good" -- --persist write
reboot_board
rm -f "$(marker persist_name state)"
tc "$good" -- --persist verify
check "fail: a lost marker" 1 "FAIL: the marker under /var/lib/xkms is lost after the reboot"
new_board
tc "$good" -- --persist write
reboot_board
od -An -tx1 -N16 /dev/urandom | tr -d ' \n' >"$(marker persist_name state)"
tc "$good" -- --persist verify
check "fail: a changed marker" 1 "FAIL: the marker under /var/lib/xkms changed across the reboot"
new_board
tc "$good" -- --persist write
reboot_board 1
pm=$(marker persist_name state) vm=$(marker volatile_name tmp)
tc "$good" -- --persist verify
check "fail: a volatile marker that survives the reboot" 1 "FAIL: the marker in /tmp survived the reboot"
if [ ! -e "$vm" ] && [ ! -e "$pm" ]; then pass "fail: the markers are removed even when verify fails"; else fail "fail: the markers are removed even when verify fails"; fi
new_board
tc "$good" -- --persist write
pm=$(marker persist_name state) vm=$(marker volatile_name tmp)
tc "$good" -- --persist verify
check "fail: verify without a reboot" 1 "FAIL: the board did not reboot since the persist write" "the markers are left in place"
if [ -f "$pm" ] && [ -f "$vm" ] && [ -f "$pfile" ]; then pass "fail: without a reboot the markers and the record stay"; else fail "fail: without a reboot the markers and the record stay"; fi
rm -f "$pfile"
tc "$good" -- --persist verify
check "fail: verify without a recorded write" 1 "FAIL: no persist write for board.invalid is recorded"
# A failed verify keeps the record unchanged; a later verify retries and
# cleans up.
new_board
tc "$good" -- --persist write
cp "$pfile" "$scratch/record.1"
pm=$(marker persist_name state)
reboot_board
tc "$good" FAKE_SSH_DOWN=1 -- --persist verify
check "fail: verify with the board unreachable keeps the record" 1 "FAIL: cannot read the persist read-back over ssh" "the record in $pfile is kept"
if cmp -s "$pfile" "$scratch/record.1" && [ -f "$pm" ]; then pass "fail: the unreachable verify leaves the record and the marker"; else fail "fail: the unreachable verify leaves the record and the marker"; fi
tc "$good" PI_TARGET_HOST=other.invalid -- --persist verify
check "fail: verify against another destination keeps the record" 1 "FAIL: the persist write recorded in $pfile is for board.invalid, not other.invalid"
log_check "fail: verify against another destination ran nothing" not_logged "REMOTE persist"
if cmp -s "$pfile" "$scratch/record.1"; then pass "fail: another destination leaves the record unchanged"; else fail "fail: another destination leaves the record unchanged"; fi
tc "$good" FAKE_KEEP_MARKERS=1 -- --persist verify
check "fail: a failed marker removal keeps the record" 1 "FAIL: the markers were not removed from the board" "the record in $pfile is kept"
if cmp -s "$pfile" "$scratch/record.1" && [ -f "$pm" ]; then pass "fail: the failed removal leaves the record unchanged"; else fail "fail: the failed removal leaves the record unchanged"; fi
tc "$good" -- --persist verify
check "pass: a retried verify passes and removes the markers" 0 "both removed"
if [ ! -e "$pfile" ] && [ -z "$(ls -A "$board/state")" ] && [ -z "$(ls -A "$board/tmp")" ]; then pass "pass: the retried verify removes the record and leaves no marker"; else fail "pass: the retried verify removes the record and leaves no marker"; fi
# A write whose answer is lost keeps the reserved record, which names the
# markers it may have made; verify then cleans up.
new_board
tc "$good" FAKE_PERSIST_LOST=1 -- --persist write
check "fail: a write whose answer is lost keeps the record" 1 "FAIL: cannot read the persist write over ssh" "the record in $pfile is kept"
if [ -f "$pfile" ] && [ -f "$(marker persist_name state)" ]; then pass "fail: the lost write's record names the marker it made"; else fail "fail: the lost write's record names the marker it made"; fi
tc "$good" -- --persist verify
check "fail: a record without a boot id cannot confirm a reboot" 1 "FAIL: the boot id at the persist write was not recorded"
if [ ! -e "$pfile" ] && [ -z "$(ls -A "$board/state")" ] && [ -z "$(ls -A "$board/tmp")" ]; then pass "fail: that verify removes the markers, then the record"; else fail "fail: that verify removes the markers, then the record"; fi
tc "$(variant pgate mounts 'OPTIONS="ro,relatime"' 'OPTIONS="rw,relatime"')" -- --persist write
check "fail: --persist write does not run after a failed check" 1 "FAIL: the persist write did not run"
log_check "fail: no marker was written after a failed check" not_logged "REMOTE persist"
# A symlink the daemon's account planted at the marker name is never written
# through: the write fails and the symlink's target keeps its content.
new_board
rm -f "$pfile"
printf 'secure-world-storage\n' >"$scratch/victim"
tc "$good" FAKE_PLANT_SYMLINK="$scratch/victim" -- --persist write
check "fail: a symlink at the marker name makes the write fail" 1 "FAIL: an existing entry at the persistent marker name was refused; nothing was written through it"
if [ "$(cat "$scratch/victim")" = secure-world-storage ]; then pass "fail: the symlink's target is unchanged by the write"; else fail "fail: the symlink's target is unchanged by the write" "target now '$(cat "$scratch/victim")'"; fi
if [ ! -e "$pfile" ] && [ -z "$(ls -A "$board/tmp")" ]; then pass "fail: the refused write records nothing and leaves no /tmp marker"; else fail "fail: the refused write records nothing and leaves no /tmp marker"; fi
# noclobber alone opens an existing symlink to a non-regular file (a device, a
# FIFO) and writes through it: any existing entry is refused before the create.
new_board
rm -f "$pfile"
tc "$good" FAKE_PLANT_SYMLINK=/dev/null -- --persist write
check "fail: a symlink to a device at the marker name is refused" 1 "FAIL: an existing entry at the persistent marker name was refused; nothing was written through it"
case $OUT in
*"did not read back"*) fail "fail: the refused device symlink is not reported as a failed read-back" "$OUT" ;;
*) pass "fail: the refused device symlink is not reported as a failed read-back" ;;
esac
new_board
rm -f "$pfile"
mkfifo "$scratch/fifo"
# Held open for reading and writing, so a write through the symlink cannot block.
exec 7<>"$scratch/fifo"
tc "$good" FAKE_PLANT_SYMLINK="$scratch/fifo" FAKE_PLANT_AT=V -- --persist write
check "fail: a symlink to a FIFO at the volatile marker name is refused" 1 "FAIL: an existing entry at the volatile marker name was refused; nothing was written through it"
if read -r -t 1 -u 7 got; then fail "fail: nothing was written through the FIFO symlink" "read '$got'"; else pass "fail: nothing was written through the FIFO symlink"; fi
exec 7<&-
if [ ! -e "$pfile" ] && [ -z "$(ls -A "$board/state")" ]; then pass "fail: the refused write removes the marker it made, then the record"; else fail "fail: the refused write removes the marker it made, then the record" "state: $(ls -A "$board/state")"; fi
nv=("$board/tmp/".??*)
if [ "${#nv[@]}" -eq 1 ] && [ -L "${nv[0]}" ]; then pass "fail: the refused entry is left as it was, not removed"; else fail "fail: the refused entry is left as it was, not removed" "${nv[*]}"; fi
# A marker replaced by a symlink after the write is refused at verify, not read.
new_board
tc "$good" -- --persist write
reboot_board
pm=$(marker persist_name state)
rm -f "$pm"
ln -s "$scratch/victim" "$pm"
tc "$good" -- --persist verify
check "fail: a symlink at the recorded marker name is refused at verify" 1 "FAIL: the marker under /var/lib/xkms is a symlink"
if [ ! -L "$pm" ] && [ "$(cat "$scratch/victim")" = secure-world-storage ]; then pass "fail: verify removes the symlink and leaves its target"; else fail "fail: verify removes the symlink and leaves its target"; fi
# A persistent marker created new whose write then fails: the board removes
# both recorded names and confirms it, and only then does the record go.
new_board
rm -f "$pfile"
tc "$good" FAKE_PERSIST_WRITE_FAIL=1 -- --persist write
check "fail: a marker created and then not written makes the write fail" 1 "FAIL: the persistent marker could not be created and written"
case $OUT in
*"existing entry"* | *"written through"*) fail "fail: a failed create does not claim an existing entry" "$OUT" ;;
*) pass "fail: a failed create does not claim an existing entry" ;;
esac
if [ ! -e "$pfile" ] && [ -z "$(ls -A "$board/state")" ] && [ -z "$(ls -A "$board/tmp")" ]; then pass "fail: the failed write removes the marker it made, then the record"; else fail "fail: the failed write removes the marker it made, then the record" "state: $(ls -A "$board/state"), record: $([ -e "$pfile" ] && echo kept || echo gone)"; fi
# The same failed write on a board that cannot remove it keeps the record; a
# later verify removes the marker, then the record.
new_board
rm -f "$pfile"
tc "$good" FAKE_PERSIST_WRITE_FAIL=1 FAKE_KEEP_MARKERS=1 -- --persist write
check "fail: a failed write whose cleanup fails keeps the record" 1 "FAIL: the persistent marker could not be created and written" "the record in $pfile is kept" "run --persist verify"
if [ -f "$pfile" ] && [ -e "$(marker persist_name state)" ]; then pass "fail: the kept record names the marker left on the board"; else fail "fail: the kept record names the marker left on the board"; fi
tc "$good" -- --persist verify
if [ ! -e "$pfile" ] && [ -z "$(ls -A "$board/state")" ] && [ -z "$(ls -A "$board/tmp")" ]; then pass "fail: a later verify removes the left marker, then the record"; else fail "fail: a later verify removes the left marker, then the record"; fi

# --- The make target ----------------------------------------------------------
: >"$scratch/ssh.log"
run env -u PI_TARGET_HOST -u MAKEFLAGS -u MAKELEVEL PATH="$bin:$PATH" FAKE_FIX="$good" FAKE_SSH_LOG="$scratch/ssh.log" \
	make -C "$ROOT" --no-print-directory platform-image-target-check
check "make: platform-image-target-check refuses without PI_TARGET_HOST" 2 "PI_TARGET_HOST"
log_check "make: the refused target ran nothing over ssh" not_logged "ssh "
run env -u MAKEFLAGS -u MAKELEVEL PATH="$bin:$PATH" PI_TARGET_HOST=board.invalid FAKE_FIX="$good" FAKE_BOARD="$board" \
	FAKE_SSH_LOG="$scratch/ssh.log" make -C "$ROOT" --no-print-directory platform-image-target-check ARGS=--bounded-restart
check "make: platform-image-target-check runs the script with ARGS" 0 "SUMMARY platform-image-target-check: PASS" "ends failed at its start limit"

# ssh runs non-interactively, to the destination, with the extra options.
tc "$good" PI_TARGET_SSH_OPTS="-p 2222"
log_check "ssh: BatchMode" logged "BatchMode=yes"
log_check "ssh: PI_TARGET_SSH_OPTS and the destination" logged "-p 2222 -- board.invalid sh -s"

finish

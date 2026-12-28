#!/usr/bin/env bash
# Tests scripts/platform-image-bootlog-check.py (row #204, slice 13) on
# synthetic console logs the test writes: no board, no serial, MAC or other
# board identifier. Each log is assembled from per-stage parts, so a log cut
# at a stage is the complete log without the parts from there on.
set -euo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "$0")/lib.sh"

CHK="$ROOT/scripts/platform-image-bootlog-check.py"
WKS="$ROOT/platform-image/files/wic/trusted-imx95.wks.in"
T="$TMP_ROOT"

# The root partition's UUIDs, read from the wks the image is built from.
partuuid=''
fsuuid=''
while IFS= read -r line; do
	case "$line" in "part / "*) ;; *) continue ;; esac
	# shellcheck disable=SC2086 # split the wks line into its fields
	set -- $line
	while [ $# -gt 1 ]; do
		case "$1" in --uuid) partuuid=$2 ;; --fsuuid) fsuuid=$2 ;; esac
		shift
	done
done <"$WKS"
[ -n "$partuuid" ] && [ -n "$fsuuid" ] || { echo "FAIL the wks has no root partition UUIDs"; exit 1; }

rel="6.18.37-lf-$(date +%Y%m%d)"
esc=$'\e'

# The build output: build-info.txt (no kernel_release, as the build writes it
# today) and a package manifest naming the kernel package.
mkdir -p "$T/out"
printf '%s\n' '# platform-image build-info' 'machine=imx95-19x19-lpddr5-frdm-pro' >"$T/out/build-info.txt"
printf '%s\n' 'base-files cortexa55 3.0.14' "kernel-$rel imx95 $rel" 'systemd cortexa55 257' \
	>"$T/out/trusted-imx95-image.rootfs.manifest"

# Parts of a media boot, one file per stage.
part_uboot() {
	printf '%s\r\n' 'U-Boot SPL 2026.04' 'Normal Boot' 'U-Boot 2026.04' 'Hit any key to stop autoboot:  0' \
		'Starting kernel ...'
}
part_kernel() {
	printf '%s\r\n' "[    0.000000] Booting Linux on physical CPU 0x0000000000 [0x412fd050]" \
		"[    0.000000] Linux version ${1:-$rel} (oe-user@oe-host) (aarch64-poky-linux-gcc) #1 SMP PREEMPT"
}
part_cmdline() {
	printf '%s\r\n' "[    0.000000] Kernel command line: console=ttyLP0,115200 ${1:-root=PARTUUID=$partuuid} rootwait ${2:-ro}"
}
part_root() {
	printf '%s\r\n' '[    2.100000] mmc1: new ultra high speed SDR104 SDHC card at address aaaa' \
		"[    2.400000] EXT4-fs (mmcblk1p2): mounted filesystem ${1:-$fsuuid} ro with ordered data mode. Quota mode: none." \
		"[    2.401000] VFS: Mounted root (ext4 filesystem) ${2-readonly} on device 179:98." \
		'[    2.410000] Run /sbin/init as init process'
}
part_systemd() {
	printf '%s\r\n' '[    2.600000] systemd[1]: systemd 257.1 running in system mode (+PAM +AUDIT +SELINUX)' \
		"[  ${esc}[0;32m  OK  ${esc}[0m] Started systemd-journald.service - Journal Service." \
		'[    3.000000] imx-drm: interleaved kernel line'
}
part_multiuser() {
	printf '%s\r\n' "[  ${esc}[0;32m  OK  ${esc}[0m] Reached target multi-user.target - Multi-User System." \
		'trusted-imx95 login: '
}
media_log() { part_uboot; part_kernel; part_cmdline; part_root; part_systemd; part_multiuser; }

run_chk() { run python3 "$CHK" "$@"; }
# run_inproc units <board-boot> <route> | check <log> <out> <route> <board-boot>:
# the checker's own functions, imported, on a board-boot file the CLI cannot name.
inproc_py='
import importlib.util, sys
spec = importlib.util.spec_from_file_location("bootlog_check", sys.argv[1])
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
try:
    if sys.argv[2] == "units":
        print(" ".join(sorted(m.tolerated_units(sys.argv[3], sys.argv[4]))) or "no units")
        sys.exit(0)
    log, out, route, board_boot = sys.argv[3:7]
    lines = m.read_log(log)
    release, release_from, legit = m.build_release(out)
    names, fsuuid = m.root_identity(m.WKS)
    tolerated = m.tolerated_units(board_boot, route)
except m.InputError as e:
    print(f"ERROR {e}")
    sys.exit(2)
stages, fails = m.check(lines, route, release, release_from, legit, names, fsuuid, tolerated)
for s in stages:
    print(s)
for f in fails:
    print(f"FAIL {f}")
print("FAIL" if fails else "PASS")
sys.exit(1 if fails else 0)
'
run_inproc() { run python3 -I -c "$inproc_py" "$CHK" "$@"; }

# 1. A complete media boot passes and names every stage.
media_log >"$T/media.log"
run_chk --log "$T/media.log" --out "$T/out" --route media
check complete-media 0 "STAGE kernel: Linux $rel" "STAGE cmdline: root=PARTUUID=$partuuid ro" \
	'STAGE root: ext4 readonly on mmcblk1p2' 'STAGE systemd' 'STAGE multi-user: reached' \
	'STAGE units: no failed unit' 'SUMMARY platform-image-bootlog-check: PASS (route media)'

# The root named by partition label, filesystem label or UUID passes too.
for r in PARTLABEL=root LABEL=root "UUID=$fsuuid" /dev/disk/by-partlabel/root; do
	{ part_kernel; part_cmdline "root=$r"; part_root; part_systemd; part_multiuser; } >"$T/name.log"
	run_chk --log "$T/name.log" --out "$T/out" --route media
	check "root-name-$r" 0 'PASS'
done

# 2. A log cut at each stage fails, naming the last stage reached.
{ part_uboot; } >"$T/cut-kernel.log"
run_chk --log "$T/cut-kernel.log" --out "$T/out" --route media
check cut-at-kernel 1 "FAIL stage kernel: no 'Linux version' line"
{ part_uboot; part_kernel; } >"$T/cut-cmdline.log"
run_chk --log "$T/cut-cmdline.log" --out "$T/out" --route media
check cut-at-cmdline 1 'STAGE kernel' "FAIL stage cmdline: no 'Kernel command line' line"
{ part_kernel; part_cmdline; } >"$T/cut-root.log"
run_chk --log "$T/cut-root.log" --out "$T/out" --route media
check cut-at-root 1 'STAGE cmdline' "FAIL stage root: no 'VFS: Mounted root' line"
{ part_kernel; part_cmdline; part_root; } >"$T/cut-systemd.log"
run_chk --log "$T/cut-systemd.log" --out "$T/out" --route media
check cut-at-systemd 1 'STAGE root' 'FAIL stage systemd: systemd never starts'
{ part_kernel; part_cmdline; part_root; part_systemd; } >"$T/cut-mu.log"
run_chk --log "$T/cut-mu.log" --out "$T/out" --route media
check cut-at-multi-user 1 'STAGE systemd' 'FAIL stage multi-user'

# 3. A read-write root fails: mounted rw, rw on the command line, re-mounted r/w.
{ part_kernel; part_cmdline; part_root "$fsuuid" ""; part_systemd; part_multiuser; } >"$T/rw.log"
run_chk --log "$T/rw.log" --out "$T/out" --route media
check rw-root 1 'FAIL stage root: the root is mounted read-write'
{ part_kernel; part_cmdline "" rw; part_root; part_systemd; part_multiuser; } >"$T/rw-cmd.log"
run_chk --log "$T/rw-cmd.log" --out "$T/out" --route media
check rw-cmdline 1 'does not mount the root read-only'
{
	media_log
	printf '%s\n' "[    5.000000] EXT4-fs (mmcblk1p2): re-mounted $fsuuid r/w. Quota mode: none."
} >"$T/remount.log"
run_chk --log "$T/remount.log" --out "$T/out" --route media
check rw-remount 1 'FAIL stage root: mmcblk1p2 is re-mounted read-write'

# 4. A root from another partition fails: by root= and by filesystem UUID.
{ part_kernel; part_cmdline root=PARTLABEL=tee-data; part_root; part_systemd; part_multiuser; } >"$T/other.log"
run_chk --log "$T/other.log" --out "$T/out" --route media
check other-partition 1 'FAIL stage cmdline: root=PARTLABEL=tee-data is not the partition labelled root'
other_uuid=$(printf '%s' "$fsuuid" | tr 0-7 1-8)
{ part_kernel; part_cmdline; part_root "$other_uuid"; part_systemd; part_multiuser; } >"$T/other-fs.log"
run_chk --log "$T/other-fs.log" --out "$T/out" --route media
check other-filesystem 1 "the root filesystem $other_uuid on mmcblk1p2 is not the root partition's"

# With no ext4 mount line in the 20 lines before 'VFS: Mounted root', the
# root's UUID and r/w cross-check is skipped with a NOTE; the boot still passes.
{
	part_kernel
	part_cmdline
	printf '%s\r\n' '[    2.401000] VFS: Mounted root (ext4 filesystem) readonly on device 179:98.' \
		'[    2.410000] Run /sbin/init as init process'
	part_systemd
	part_multiuser
} >"$T/no-ext4.log"
run_chk --log "$T/no-ext4.log" --out "$T/out" --route media
check no-ext4-mount-note 0 "NOTE stage root: no ext4 mount line in the 20 lines before 'VFS: Mounted root'" \
	'STAGE root: ext4 readonly' 'PASS (route media)'

# 5. A kernel release other than the build's fails.
{ part_kernel "6.6.52-other"; part_cmdline; part_root; part_systemd; part_multiuser; } >"$T/rel.log"
run_chk --log "$T/rel.log" --out "$T/out" --route media
check other-release 1 "FAIL stage kernel: release 6.6.52-other, the build's is $rel"

# An OUT that records no kernel release fails closed; build-info.txt's wins.
mkdir -p "$T/norel"
cp "$T/out/build-info.txt" "$T/norel/"
run_chk --log "$T/media.log" --out "$T/norel" --route media
check no-release 1 'FAIL stage kernel: OUT records no kernel release'
mkdir -p "$T/bi"
printf '%s\n' "kernel_release=$rel" >"$T/bi/build-info.txt"
run_chk --log "$T/media.log" --out "$T/bi" --route media
check build-info-release 0 'from build-info.txt kernel_release' PASS
cp "$T/out/trusted-imx95-image.rootfs.manifest" "$T/norel/a.manifest"
printf '%s\n' 'kernel-6.6.52-other imx95 6.6.52' >"$T/norel/b.manifest"
run_chk --log "$T/media.log" --out "$T/norel" --route media
check two-releases 1 'the package manifests name more than one kernel'

# 6. A failed unit outside the route's list fails; one the list holds passes.
{
	media_log
	printf '%s\r\n' "[${esc}[0;1;31mFAILED${esc}[0m] Failed to start demo-x.service - Demo X."
} >"$T/unit.log"
run_chk --log "$T/unit.log" --out "$T/out" --route media
check failed-unit 1 'UNIT failed: demo-x.service' 'failed outside the route' "demo-x.service"
while IFS= read -r line; do
	printf '%s\n' "$line"
	[ "$line" != '### Tolerated failed units, route media' ] || printf '\n- %sdemo-x.service%s: test entry.\n' '`' '`'
done <"$ROOT/docs/platform-image/board-boot.md" >"$T/board-boot.md"
# The CLI takes no other list (see 12.); the tolerated-unit path is driven
# in-process, the parser reading this copy of board-boot.md with one entry more.
run_inproc check "$T/unit.log" "$T/out" media "$T/board-boot.md"
check failed-unit-tolerated 0 'UNIT failed: demo-x.service (tolerated on route media)' PASS
run_inproc check "$T/unit.log" "$T/out" ram "$T/board-boot.md"
check failed-unit-other-route 1 'FAIL'
{ media_log; printf '%s\n' '[    6.0] systemd[1]: demo-y.service: Failed with result '"'"'exit-code'"'"'.'; } >"$T/unit2.log"
run_chk --log "$T/unit2.log" --out "$T/out" --route media
check failed-result 1 'demo-y.service'
{ media_log; printf '%s\n' '[FAILED] Failed to start Some Daemon.'; } >"$T/unit3.log"
run_chk --log "$T/unit3.log" --out "$T/out" --route media
check failed-unnamed 1 'unnamed: Some Daemon'
# The console status line alone fails, with no journal result line: a failed
# mount, socket, dependency, swap and device wait each name their unit.
for st in \
	"mount|[${esc}[0;1;31mFAILED${esc}[0m] Failed to mount example.mount - Example.|example.mount" \
	'socket|[FAILED] Failed to listen on example.socket - Example Socket.|example.socket' \
	'dep|[DEPEND] Dependency failed for demo-z.service - Demo Z.|demo-z.service' \
	'swap|[FAILED] Failed to activate swap demo.swap - Demo Swap.|demo.swap' \
	'device|[ TIME ] Timed out waiting for device dev-demo.device - /dev/demo.|dev-demo.device' \
	'unmount|[FAILED] Failed unmounting example.mount - Example.|example.mount' \
	'socket-stop|[FAILED] Failed stopping example.socket - Example Socket.|example.socket' \
	'swap-off|[FAILED] Failed deactivating swap demo.swap - Demo Swap.|demo.swap' \
	'automount-unset|[FAILED] Failed to unset automount example.automount - Example.|example.automount' \
	"stop-error|[${esc}[0;1;31mFAILED${esc}[0m] Stopped ${esc}[0;1;39mdemo-z.service${esc}[0m - Demo Z with error.|demo-z.service" \
	'stop-error-id|[FAILED] Stopped demo-z.service with error.|demo-z.service' \
	'stop-error-unnamed|[FAILED] Stopped Some Daemon with error.|unnamed: Some Daemon' \
	'reload|[    6.000000] systemd[1]: Reload failed for demo-z.service - Demo Z.|demo-z.service' \
	'mount-time|[ TIME ] Timed out mounting example.mount - Example.|example.mount' \
	'unmount-time|[ TIME ] Timed out unmounting example.mount - Example.|example.mount' \
	'swap-time|[ TIME ] Timed out activating swap demo.swap - Demo Swap.|demo.swap' \
	'swap-off-time|[ TIME ] Timed out deactivating swap demo.swap - Demo Swap.|demo.swap' \
	'reload-time|[    6.000000] systemd[1]: Timed out reloading demo-z.service - Demo Z.|demo-z.service' \
	'unsupported|[UNSUPP] Starting of example.automount - Example unsupported.|example.automount' \
	'once|[ ONCE ] Unit demo-z.service - Demo Z has been started before and cannot be started again.|demo-z.service' \
	'frozen-start|[FROZEN] Cannot start frozen unit demo-z.service - Demo Z.|demo-z.service' \
	'frozen-stop|[FROZEN] Cannot stop frozen unit demo-z.service - Demo Z.|demo-z.service' \
	'frozen-reload|[    6.000000] systemd[1]: Cannot reload frozen unit demo-z.service - Demo Z.|demo-z.service' \
	'concurrency|[CONCUR] Hard concurrency limit hit for slice of unit demo-z.service - Demo Z.|demo-z.service'; do
	name=${st%%|*}
	rest=${st#*|}
	{ media_log; printf '%s\r\n' "${rest%|*}"; } >"$T/status-$name.log"
	run_chk --log "$T/status-$name.log" --out "$T/out" --route media
	check "failed-status-$name" 1 "UNIT failed: ${rest##*|}" 'failed outside the route' 'FAIL (route media)'
done
# The status lines of jobs that succeed, or that only begin, name no failed unit.
{
	media_log
	printf '%s\r\n' '         Stopping demo-z.service - Demo Z...' \
		"[  ${esc}[0;32m  OK  ${esc}[0m] Stopped ${esc}[0;1;39mdemo-z.service${esc}[0m - Demo Z." \
		'[  OK  ] Stopped demo-e.service - Restart units with errors.' \
		'[  OK  ] Unmounted example.mount - Example.' \
		'[  OK  ] Deactivated swap demo.swap - Demo Swap.' \
		'[  OK  ] Unset automount example.automount - Example.' \
		'[    6.000000] systemd[1]: Reloaded demo-z.service - Demo Z.'
} >"$T/status-ok.log"
run_chk --log "$T/status-ok.log" --out "$T/out" --route media
check successful-status 0 'STAGE units: no failed unit' 'PASS (route media)'

# 7. The RAM route: init from the initramfs, no block root.
ram_root() {
	printf '%s\n' '[    0.900000] Unpacking initramfs...' '[    1.500000] Freeing initrd memory: 40960K' \
		'[    1.900000] Run /init as init process'
}
{ part_kernel; part_cmdline "rdinit=/init" ""; ram_root; part_systemd; part_multiuser; } >"$T/ram.log"
run_chk --log "$T/ram.log" --out "$T/out" --route ram
check complete-ram 0 'STAGE root: in RAM, init /init' 'STAGE multi-user' 'PASS (route ram)'
run_chk --log "$T/ram.log" --out "$T/out" --route media
check ram-log-on-media 1 'FAIL'
run_chk --log "$T/media.log" --out "$T/out" --route ram
check media-log-on-ram 1 'FAIL stage root'
{ part_kernel; part_cmdline; ram_root; part_root; part_systemd; part_multiuser; } >"$T/ram-block.log"
run_chk --log "$T/ram-block.log" --out "$T/out" --route ram
check ram-block-root 1 'a block filesystem is mounted on --route ram'
# An initramfs that mounts an ext4 block root from userspace and switches to
# it, with no kernel 'VFS: Mounted root' line, fails the RAM route.
{
	part_kernel
	part_cmdline "rdinit=/init" ""
	ram_root
	printf '%s\r\n' '[    2.000000] systemd[1]: systemd 257.1 running in system mode (+PAM +AUDIT +SELINUX)' \
		'[    2.010000] systemd[1]: Running in initrd.' \
		"[    2.300000] EXT4-fs (mmcblk1p2): mounted filesystem $fsuuid ro with ordered data mode. Quota mode: none." \
		"[  ${esc}[0;32m  OK  ${esc}[0m] Mounted sysroot.mount - /sysroot." \
		'[    2.400000] systemd[1]: Switching root.'
	part_systemd
	part_multiuser
} >"$T/ram-switch.log"
run_chk --log "$T/ram-switch.log" --out "$T/out" --route ram
check ram-switch-root 1 'a block filesystem is mounted on --route ram' 'hands the root over on --route ram' \
	'systemd starts 2 times' 'FAIL (route ram)'
# The same handoff with no kernel mount line at all still fails.
{
	part_kernel
	part_cmdline "rdinit=/init" ""
	ram_root
	printf '%s\r\n' '[    2.400000] switch_root: switching to /newroot'
	part_systemd
	part_multiuser
} >"$T/ram-switch2.log"
run_chk --log "$T/ram-switch2.log" --out "$T/out" --route ram
check ram-switch-silent 1 'hands the root over on --route ram (switch_root)' 'FAIL (route ram)'
# No initramfs loaded before /init: no evidence the root is in RAM.
{ part_kernel; part_cmdline "rdinit=/init" ""; printf '%s\r\n' '[    1.900000] Run /init as init process'; part_systemd; part_multiuser; } >"$T/ram-noinitrd.log"
run_chk --log "$T/ram-noinitrd.log" --out "$T/out" --route ram
check ram-no-initramfs 1 'no initramfs is loaded before /init' 'FAIL (route ram)'
{ part_kernel; part_cmdline; ram_root; } >"$T/ram-cut.log"
run_chk --log "$T/ram-cut.log" --out "$T/out" --route ram
check ram-cut 1 'STAGE root: in RAM' 'FAIL stage systemd'

# 8. Noise alone never passes; only the last boot counts.
{ for _ in 1 2 3; do printf '%s\r\n' "${esc}[0;32m  OK  ${esc}[0m" 'random console noise' "${esc}[2J"; done; } >"$T/noise.log"
run_chk --log "$T/noise.log" --out "$T/out" --route media
check noise-only 1 'FAIL stage kernel'
{ media_log; part_kernel; part_cmdline; } >"$T/two.log"
run_chk --log "$T/two.log" --out "$T/out" --route media
check last-boot-cut 1 'NOTE 2 kernel starts' "FAIL stage root: no 'VFS: Mounted root' line"
{ part_kernel 6.6.52-other; part_cmdline; media_log; } >"$T/two-ok.log"
run_chk --log "$T/two-ok.log" --out "$T/out" --route media
check last-boot-good 0 PASS

# 9. Usage errors and unreadable inputs exit 2.
run_chk
check usage-none 2
run_chk --log "$T/media.log" --out "$T/out"
check usage-no-route 2
run_chk --log "$T/media.log" --out "$T/out" --route emmc
check usage-bad-route 2
run_chk --log "$T/missing.log" --out "$T/out" --route media
check missing-log 2 'ERROR log:'
: >"$T/empty.log"
run_chk --log "$T/empty.log" --out "$T/out" --route media
check empty-log 2 'is empty'
run_chk --log "$T/media.log" --out "$T/missing" --route media
check missing-out 2 'is not a directory'
printf '%s\n' '# no tolerated headings' >"$T/no-list.md"
run_inproc units "$T/no-list.md" media
check no-tolerated-list 2 "no 'Tolerated failed units, route media' heading"

# 12. The policy is fixed: the image's wks and board-boot.md at their
# repository paths. No option replaces either; each is a usage error, and a
# list that would tolerate the failed unit is never read.
run_chk --log "$T/unit.log" --out "$T/out" --route media --board-boot "$T/board-boot.md"
check no-board-boot-option 2 'unrecognized arguments: --board-boot'
run_chk --log "$T/media.log" --out "$T/out" --route media --wks "$WKS"
check no-wks-option 2 'unrecognized arguments: --wks'
run_chk --help
check help-names-no-policy-option 0 '--route'
case "$OUT" in
*--wks* | *--board-boot*) fail help-names-no-policy-option-text "--help still names a policy option: $OUT" ;;
*) pass help-names-no-policy-option-text ;;
esac

# 10. The make target passes its arguments through, and wants LOG and OUT.
run make -s -C "$ROOT" platform-image-bootlog-check LOG="$T/media.log" OUT="$T/out" ROUTE=media
check make-pass 0 'PASS (route media)'
run make -s -C "$ROOT" platform-image-bootlog-check LOG="$T/rel.log" OUT="$T/out" ROUTE=media
check make-fail nonzero 'FAIL stage kernel'
# With no ROUTE the target checks the media route (ROUTE ?= media): a media
# log passes on it, and a RAM log fails on the media root stage.
run make -s -C "$ROOT" platform-image-bootlog-check LOG="$T/media.log" OUT="$T/out"
check make-default-route-media 0 'STAGE root: ext4 readonly on mmcblk1p2' 'PASS (route media)'
run make -s -C "$ROOT" platform-image-bootlog-check LOG="$T/ram.log" OUT="$T/out"
check make-default-route-ram-log nonzero "FAIL stage root: no 'VFS: Mounted root' line" 'FAIL (route media)'
run make -s -C "$ROOT" platform-image-bootlog-check OUT="$T/out"
check make-no-log nonzero 'set LOG='

# 11. LOG, OUT and ROUTE reach the checker as literal text, never as shell
# source: a backtick, $(...), a double or a single quote in a value runs no
# command, and the checker sees the path as it is. The would-be commands touch
# a marker in the make directory (a name with no slash), removed afterwards.
markers="bootlog-meta-bt bootlog-meta-ds bootlog-meta-out bootlog-meta-route bootlog-meta-q"
for m in $markers; do rm -f "$ROOT/$m"; done
no_markers() {
	local m
	for m in $markers; do
		if [ -e "$ROOT/$m" ]; then
			fail "$1" "the command in a value ran: $m exists"
			rm -f "$ROOT/$m"
			return 0
		fi
	done
	pass "$1-no-command"
}
mkdir -p "$T/meta"
bt_log="$T/meta/a\`touch bootlog-meta-bt\`b.log"
cp "$T/media.log" "$bt_log"
run make -s -C "$ROOT" platform-image-bootlog-check LOG="$bt_log" OUT="$T/out" ROUTE=media
check make-meta-backtick 0 'PASS (route media)'
no_markers make-meta-backtick
: >"$T/meta/e\`touch bootlog-meta-bt\`.log"
run make -s -C "$ROOT" platform-image-bootlog-check LOG="$T/meta/e\`touch bootlog-meta-bt\`.log" OUT="$T/out"
check make-meta-backtick-literal 2 "log: $T/meta/e\`touch bootlog-meta-bt\`.log is empty"
no_markers make-meta-backtick-literal
# Make itself would expand a command-line dollar sign, so the target refuses
# one before anything runs; the same path given through the environment is
# passed on as it is.
ds_log="$T/meta/d\$(touch bootlog-meta-ds)x.log"
: >"$ds_log"
run make -s -C "$ROOT" platform-image-bootlog-check LOG="$ds_log" OUT="$T/out"
check make-meta-dollar-cmdline nonzero 'a command-line LOG holding a dollar sign is refused'
no_markers make-meta-dollar-cmdline
run env LOG="$ds_log" OUT="$T/out" make -s -C "$ROOT" platform-image-bootlog-check
check make-meta-dollar-env 2 "log: $ds_log is empty"
no_markers make-meta-dollar-env
dq_log="$T/meta/q\"\`touch bootlog-meta-q\`\"x.log"
: >"$dq_log"
run make -s -C "$ROOT" platform-image-bootlog-check LOG="$dq_log" OUT="$T/out"
check make-meta-double-quote 2 "log: $dq_log is empty"
no_markers make-meta-double-quote
sq_log="$T/meta/s'\`touch bootlog-meta-q\`'x.log"
: >"$sq_log"
run make -s -C "$ROOT" platform-image-bootlog-check LOG="$sq_log" OUT="$T/out"
check make-meta-single-quote 2 "log: $sq_log is empty"
no_markers make-meta-single-quote
bt_out="$T/meta/o\`touch bootlog-meta-out\`ut"
cp -R "$T/out" "$bt_out"
run make -s -C "$ROOT" platform-image-bootlog-check LOG="$T/media.log" OUT="$bt_out"
check make-meta-out 0 'PASS (route media)'
no_markers make-meta-out
run make -s -C "$ROOT" platform-image-bootlog-check LOG="$T/media.log" OUT="$T/out" ROUTE="media\`touch bootlog-meta-route\`"
check make-meta-route 2
no_markers make-meta-route
# The export reaches the boot-log target only: any other recipe (and a test
# it runs, which reuses OUT as a shell variable) sees no LOG, OUT or ROUTE.
# The $$v is Make's, so the recipe text stays in single quotes.
# shellcheck disable=SC2016
run env -u LOG -u OUT -u ROUTE make -s -C "$ROOT" --eval 'bootlog-env-probe: ; @for v in LOG OUT ROUTE; do if printenv "$$v" >/dev/null; then echo "$$v exported"; else echo "$$v absent"; fi; done' bootlog-env-probe
check make-export-scoped 0 'LOG absent' 'OUT absent' 'ROUTE absent'

finish

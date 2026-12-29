#!/usr/bin/env bash
# shellcheck disable=SC2012 # ls | wc -l counts the backup directories we named
# Tests of scripts/xkms/xkmsd-deploy.sh against the fake board of
# test/xkms_board_tools_lib.sh: rollback, staging refusals, mount points,
# symlinks, failing restores, the preflight reserve and pruning.
# shellcheck source=test/xkms_board_tools_lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/xkms_board_tools_lib.sh"

# --- health check failure rolls back, byte for byte ---------------------------
for mode in "NOLISTEN" "CORRUPT NOLISTEN" "FAILSTART" "CORRUPT FAILSTART"; do
	R=$tmp/boardB
	rm -rf "$R"
	mkboard "$R"
	export XKMS_FAKE_ROOT=$R
	snap "$R" "$tmp/snapB"
	# shellcheck disable=SC2086 # $mode is a list of marker words
	mkbuild "$tmp/b-bad" BADCOMMIT $mode
	XKMS_STAMP=20260101T000002Z D "$tmp/bad.log" board.invalid "$tmp/b-bad"
	ok "$mode: exit nonzero" [ "$RC" != 0 ]
	ok "$mode: says why" out_has "$tmp/bad.log" "FAILED"
	ok "$mode: old binary, config and data restored byte for byte" restored "$R" "$tmp/snapB"
	ok "$mode: nothing the new build wrote survives" [ ! -e "$R/var/lib/xkms/newfile" ]
	ok "$mode: old build running again" [ "$(cat "$R/run/state")" = active ]
done

# --- staging refusals leave the board alone -----------------------------------
R=$tmp/boardC
mkboard "$R"
export XKMS_FAKE_ROOT=$R
snap "$R" "$tmp/snapC"
mkbuild "$tmp/b-liar" LIARCOMMIT
printf '#!/bin/sh\necho "  Git Commit: SOMETHINGELSE"\n' >"$tmp/b-liar/xkmsd"
D "$tmp/liar.log" board.invalid "$tmp/b-liar"
ok "a build that does not match its manifest is refused" [ "$RC" != 0 ]
ok "refused build: board untouched" restored "$R" "$tmp/snapC"
mkbuild "$tmp/b-lie2" WANTED
mkbin "$tmp/b-lie2/xkmsd" OTHER
printf 'go-xkms-commit: WANTED\nui: none\nsha256: %s  xkmsd\n' "$(sha256sum "$tmp/b-lie2/xkmsd" | cut -d' ' -f1)" >"$tmp/b-lie2/manifest.txt"
D "$tmp/lie2.log" board.invalid "$tmp/b-lie2"
ok "a binary whose --version does not name the commit is refused" [ "$RC" != 0 ]
ok "version-mismatch: board untouched and running" restored "$R" "$tmp/snapC"
ok "version-mismatch: unit still active" [ "$(cat "$R/run/state")" = active ]
ok "version-mismatch: staged file removed" [ ! -e "$R/usr/local/bin/.xkmsd.new" ]

# --- --rollback --------------------------------------------------------------
R=$tmp/boardD
mkboard "$R"
export XKMS_FAKE_ROOT=$R
snap "$R" "$tmp/snapD"
XKMS_STAMP=20260101T000003Z D "$tmp/d1.log" board.invalid "$tmp/b-new"
ok "rollback setup: deployed" [ "$RC" = 0 ]
echo "written after the deploy" >"$R/var/lib/xkms/later"
D "$tmp/rb.log" --rollback 20260101T000003Z board.invalid
ok "--rollback exits 0" [ "$RC" = 0 ]
ok "--rollback restores binary, config and data" restored "$R" "$tmp/snapD"
ok "--rollback drops data written after the backup" [ ! -e "$R/var/lib/xkms/later" ]
ok "--rollback leaves the unit active" [ "$(cat "$R/run/state")" = active ]
D "$tmp/rb2.log" --rollback 20250101T000000Z board.invalid
ok "--rollback of a missing backup fails and says so" [ "$RC" != 0 ]
ok "--rollback of a missing backup leaves the board" restored "$R" "$tmp/snapD"
mkdir -p "$tmp/tamper"
cp -a "$R/var/backups/xkms/20260101T000003Z" "$tmp/tamper/keep"
echo tampered >>"$R/var/backups/xkms/20260101T000003Z/var-lib-xkms/db"
D "$tmp/rb3.log" --rollback 20260101T000003Z board.invalid
ok "--rollback refuses a backup that fails its SHA256SUMS" [ "$RC" != 0 ]
ok "--rollback of a tampered backup leaves live data alone" restored "$R" "$tmp/snapD"
D "$tmp/rb4.log" --rollback ../etc board.invalid
ok "--rollback rejects a stamp that is a path" [ "$RC" = 2 ]
D "$tmp/dry2.log" --rollback 20260101T000003Z --dry-run board.invalid
ok "--rollback --dry-run prints a plan" out_has "$tmp/dry2.log" "plan:"

# --- the restored build's /ui/ is printed, not judged -----------------------------
# uiboard <root> [marker...]: a fresh board in $R whose old build has the markers
uiboard() {
	R=$1
	shift
	mkboard "$R"
	mkbin "$R/usr/local/bin/xkmsd" OLDCOMMIT "$@"
	export XKMS_FAKE_ROOT=$R
	printf '%s' "$pp" >"$R/run/pass"
	snap "$R" "$tmp/snapUI"
}
pp=pp-$RANDOM$RANDOM
pf=$tmp/unseal.pp
printf '%s\n' "$pp" >"$pf"
chmod 600 "$pf"
MKUI=none mkbuild "$tmp/b-hl" HLCOMMIT NOUI
MKUI=none mkbuild "$tmp/b-hl-page" HLPAGE
mkbuild "$tmp/b-con-none" CONNONE NOUI
uiboard "$tmp/boardUI1"
XKMS_STAMP=20260101T000050Z D "$tmp/ui1.log" board.invalid "$tmp/b-hl-page"
ok "console restored after a failed headless deploy: exit 1" [ "$RC" = 1 ]
ok "console restored after a failed headless deploy: byte for byte" restored "$R" "$tmp/snapUI"
ok "console restored after a failed headless deploy: its /ui/ is printed" out_has "$tmp/ui1.log" "restored build: GET /ui/ answered 200; not judged"
ok "console restored after a failed headless deploy: not called unhealthy" out_lacks "$tmp/ui1.log" "unhealthy"
uiboard "$tmp/boardUI2" NOUI
XKMS_STAMP=20260101T000051Z D "$tmp/ui2.log" --unseal-file "$pf" board.invalid "$tmp/b-con-none"
ok "headless restored after a failed console deploy: exit 1" [ "$RC" = 1 ]
ok "headless restored after a failed console deploy: the console was missing" out_has "$tmp/ui2.log" "health: GET /ui/ answered 401, not 200"
ok "headless restored after a failed console deploy: byte for byte" restored "$R" "$tmp/snapUI"
ok "headless restored after a failed console deploy: its /ui/ is printed" out_has "$tmp/ui2.log" "restored build: GET /ui/ answered 503; not judged"
ok "headless restored after a failed console deploy: not called unhealthy" out_lacks "$tmp/ui2.log" "unhealthy"
# RBUI <name> <new build> <exit status> <printed text> [marker...]: deploy the
# build over an old one with the markers, then go back by hand
RBUI() {
	local name=$1 new=$2 want=$3 text=$4
	shift 4
	rm -rf "${tmp:?}/boardUI3"
	uiboard "$tmp/boardUI3" "$@"
	XKMS_STAMP=20260101T000052Z D "$tmp/ui3.log" board.invalid "$new"
	ok "--rollback to $name: setup deployed" [ "$RC" = 0 ]
	D "$tmp/ui3r.log" --rollback 20260101T000052Z board.invalid
	ok "--rollback to $name: exit $want" [ "$RC" = "$want" ]
	ok "--rollback to $name: restored byte for byte" restored "$R" "$tmp/snapUI"
	ok "--rollback to $name: its /ui/ is printed" out_has "$tmp/ui3r.log" "restored build: GET /ui/ $text"
}
RBUI "a console build" "$tmp/b-hl" 0 "answered 200; not judged"
RBUI "a headless build" "$tmp/b-new" 0 "answered 503; not judged" NOUI
RBUI "a build whose /ui/ gives no whole answer" "$tmp/b-new" 0 "got no answer (curl exit 18); not judged" PARTIALUI
RBUI "a build without a listener" "$tmp/b-new" 1 "got no answer (no listener address for xkmsd); not judged" NOLISTEN
ok "--rollback to a build without a listener: the health check judges it" out_has "$tmp/ui3r.log" "but the health check failed"

# --- rollback never replaces live state under a running xkmsd ------------------
# stopfail: systemctl stop fails and the unit stays active; linger: the unit
# goes inactive but an xkmsd process survives
for how in stopfail linger; do
	R=$tmp/boardS-$how
	mkboard "$R"
	export XKMS_FAKE_ROOT=$R
	XKMS_STAMP=20260101T000004Z D "$tmp/s-$how.log" board.invalid "$tmp/b-new"
	ok "$how setup: deployed" [ "$RC" = 0 ]
	echo "written after the deploy" >"$R/var/lib/xkms/later"
	touch "$R/run/$how"
	snap "$R" "$tmp/snapS"
	D "$tmp/rs-$how.log" --rollback 20260101T000004Z board.invalid
	ok "$how: --rollback refuses" [ "$RC" != 0 ]
	ok "$how: --rollback says it left the live tree" out_has "$tmp/rs-$how.log" "live tree untouched"
	ok "$how: binary, config and state byte-identical" restored "$R" "$tmp/snapS"
	ok "$how: no restore copies left behind" [ ! -e "$R/var/lib/xkms.restore" ]
done
R=$tmp/boardS-deploy
mkboard "$R"
export XKMS_FAKE_ROOT=$R
touch "$R/run/stopfail"
snap "$R" "$tmp/snapS"
XKMS_STAMP=20260101T000004Z D "$tmp/s-deploy.log" board.invalid "$tmp/b-new"
ok "stopfail: deploy refuses" [ "$RC" != 0 ]
ok "stopfail: deploy leaves the board byte-identical" restored "$R" "$tmp/snapS"
ok "stopfail: deploy leaves the unit active" [ "$(cat "$R/run/state")" = active ]

# --- mount points: refused before xkmsd is stopped ------------------------------
# A rollback renames the state directories; a mount point (or one inside them)
# cannot be swapped, so deploy and --rollback refuse before stopping anything.
for mnt in var/lib/xkms etc/xkms/tls usr/local/bin/xkmsd; do
	R=$tmp/boardM
	rm -rf "$R"
	mkboard "$R"
	export XKMS_FAKE_ROOT=$R
	snap "$R" "$tmp/snapM"
	FAKE_MOUNTS="$R/$mnt" XKMS_STAMP=20260101T000007Z D "$tmp/m.log" board.invalid "$tmp/b-new"
	ok "mount $mnt: deploy refuses" [ "$RC" != 0 ]
	ok "mount $mnt: says which mount point" out_has "$tmp/m.log" "$R/$mnt is a mount point"
	ok "mount $mnt: xkmsd was never stopped" out_lacks "$R/run/systemctl.log" stop
	ok "mount $mnt: unit still active" [ "$(cat "$R/run/state")" = active ]
	ok "mount $mnt: board untouched" restored "$R" "$tmp/snapM"
	ok "mount $mnt: no backup made" [ ! -e "$R/var/backups/xkms/20260101T000007Z" ]
done
R=$tmp/boardM2
mkboard "$R"
export XKMS_FAKE_ROOT=$R
XKMS_STAMP=20260101T000008Z D "$tmp/m2.log" board.invalid "$tmp/b-new"
ok "mounted rollback setup: deployed" [ "$RC" = 0 ]
echo "written after the deploy" >"$R/var/lib/xkms/later"
snap "$R" "$tmp/snapM2"
: >"$R/run/systemctl.log"
FAKE_MOUNTS="$R/var/lib/xkms" D "$tmp/m2r.log" --rollback 20260101T000008Z board.invalid
ok "mounted state: --rollback refuses" [ "$RC" != 0 ]
ok "mounted state: --rollback says why" out_has "$tmp/m2r.log" "$R/var/lib/xkms is a mount point"
ok "mounted state: --rollback never stopped xkmsd" out_lacks "$R/run/systemctl.log" stop
ok "mounted state: live state byte-identical" restored "$R" "$tmp/snapM2"
ok "mounted state: the backup still verifies" bash -c "cd '$R/var/backups/xkms/20260101T000008Z' && sha256sum -c --quiet SHA256SUMS"
# The mount table holds resolved paths: a mount is found when the path to
# the board's root goes through a symlink too.
rm -rf "$tmp/boardM3" "$tmp/boardM3l"
mkboard "$tmp/boardM3"
ln -s boardM3 "$tmp/boardM3l"
R=$tmp/boardM3l
export XKMS_FAKE_ROOT=$R
FAKE_MOUNTS="$tmp/boardM3/var/lib/xkms" XKMS_STAMP=20260101T000009Z D "$tmp/m3.log" board.invalid "$tmp/b-new"
ok "mount seen through a linked root: deploy refuses" [ "$RC" != 0 ]
ok "mount seen through a linked root: says which mount point" out_has "$tmp/m3.log" "$tmp/boardM3/var/lib/xkms is a mount point"
ok "mount seen through a linked root: xkmsd was never stopped" out_lacks "$R/run/systemctl.log" stop

# --- symlinks: refused before xkmsd is stopped ----------------------------------
# The backup copies a link as a link, so a rollback would put back the link
# and not the state it points to. A state path that is a symlink, sits under
# one or holds one is refused before anything is stopped.
# linkboard <case>: a fresh board in $R with the symlink of <case>
linkboard() {
	R=$tmp/boardL
	rm -rf "$R"
	mkboard "$R"
	export XKMS_FAKE_ROOT=$R
	case $1 in
	var-is-link)
		mv "$R/var/lib/xkms" "$R/data-xkms"
		ln -s "$R/data-xkms" "$R/var/lib/xkms"
		;;
	parent-is-link)
		mv "$R/var/lib" "$R/var/lib.real"
		ln -s lib.real "$R/var/lib"
		;;
	link-inside)
		echo "outside the tree" >"$R/elsewhere"
		ln -s "$R/elsewhere" "$R/etc/xkms/linked"
		;;
	bin-is-link)
		mv "$R/usr/local/bin/xkmsd" "$R/usr/local/bin/xkmsd.real"
		ln -s "$R/usr/local/bin/xkmsd.real" "$R/usr/local/bin/xkmsd"
		;;
	esac
}
for c in var-is-link parent-is-link link-inside bin-is-link; do
	linkboard "$c"
	snap "$R" "$tmp/snapL"
	XKMS_STAMP=20260101T000010Z D "$tmp/l.log" board.invalid "$tmp/b-new"
	ok "$c: deploy refuses" [ "$RC" != 0 ]
	ok "$c: says it is a symlink" out_has "$tmp/l.log" "is a symlink at, above or inside"
	ok "$c: xkmsd was never stopped" out_lacks "$R/run/systemctl.log" stop
	ok "$c: board untouched" restored "$R" "$tmp/snapL"
	ok "$c: no backup made" [ ! -e "$R/var/backups/xkms/20260101T000010Z" ]
done
# A rollback refuses a live tree that became a link, and a backup that
# holds one (as an older deploy could make).
linkboard none
XKMS_STAMP=20260101T000011Z D "$tmp/l2.log" board.invalid "$tmp/b-new"
ok "linked rollback setup: deployed" [ "$RC" = 0 ]
mv "$R/var/lib/xkms" "$R/data-xkms"
ln -s "$R/data-xkms" "$R/var/lib/xkms"
snap "$R" "$tmp/snapL2"
: >"$R/run/systemctl.log"
D "$tmp/l2r.log" --rollback 20260101T000011Z board.invalid
ok "linked live state: --rollback refuses" [ "$RC" != 0 ]
ok "linked live state: --rollback says why" out_has "$tmp/l2r.log" "$R/var/lib/xkms is a symlink"
ok "linked live state: --rollback never stopped xkmsd" out_lacks "$R/run/systemctl.log" stop
ok "linked live state: board untouched" restored "$R" "$tmp/snapL2"
linkboard none
XKMS_STAMP=20260101T000012Z D "$tmp/l3.log" board.invalid "$tmp/b-new"
ok "linked backup setup: deployed" [ "$RC" = 0 ]
ln -s /nonexistent "$R/var/backups/xkms/20260101T000012Z/etc-xkms/linked"
snap "$R" "$tmp/snapL3"
: >"$R/run/systemctl.log"
D "$tmp/l3r.log" --rollback 20260101T000012Z board.invalid
ok "linked backup: --rollback refuses" [ "$RC" != 0 ]
ok "linked backup: --rollback says why" out_has "$tmp/l3r.log" "holds symlinks"
ok "linked backup: --rollback never stopped xkmsd" out_lacks "$R/run/systemctl.log" stop
ok "linked backup: board untouched" restored "$R" "$tmp/snapL3"

# --- a failing mv or rm stops the restore with the backup intact ---------------
R=$tmp/boardV
mkboard "$R"
export XKMS_FAKE_ROOT=$R
XKMS_STAMP=20260101T000009Z D "$tmp/v.log" board.invalid "$tmp/b-new"
ok "mv/rm failure setup: deployed" [ "$RC" = 0 ]
bk=$R/var/backups/xkms/20260101T000009Z
echo "written after the deploy" >"$R/var/lib/xkms/later"
snap "$R" "$tmp/snapV"
FAKE_MV_FAIL="$R/var/lib/xkms.old" D "$tmp/vmv.log" --rollback 20260101T000009Z board.invalid
ok "mv failure: --rollback exits nonzero" [ "$RC" != 0 ]
ok "mv failure: says the swap failed" out_has "$tmp/vmv.log" "swapping $R/var/lib/xkms failed"
ok "mv failure: names the backup" out_has "$tmp/vmv.log" "the backup $bk is intact"
ok "mv failure: the backup still verifies" bash -c "cd '$bk' && sha256sum -c --quiet SHA256SUMS"
ok "mv failure: the half-done swap is put back" restored "$R" "$tmp/snapV"
FAKE_RM_FAIL="$R/var/lib/xkms.old" D "$tmp/vrm.log" --rollback 20260101T000009Z board.invalid
ok "rm failure: --rollback exits nonzero" [ "$RC" != 0 ]
ok "rm failure: names the backup" out_has "$tmp/vrm.log" "the backup is in $bk"
ok "rm failure: the backup still verifies" bash -c "cd '$bk' && sha256sum -c --quiet SHA256SUMS"
ok "rm failure: live state byte-identical" restored "$R" "$tmp/snapV"
FAKE_RM_FAIL="$R/etc/xkms.old" D "$tmp/vrm2.log" --rollback 20260101T000009Z board.invalid
ok "late rm failure: --rollback exits nonzero" [ "$RC" != 0 ]
R=$tmp/boardV2
mkboard "$R"
export XKMS_FAKE_ROOT=$R
mkbuild "$tmp/b-fs" FSCOMMIT FAILSTART
FAKE_MV_FAIL="$R/var/lib/xkms.old" XKMS_STAMP=20260101T000010Z D "$tmp/v2.log" board.invalid "$tmp/b-fs"
ok "deploy, failing mv in rollback: exits nonzero" [ "$RC" != 0 ]
ok "deploy, failing mv in rollback: says where the backup is" out_has "$tmp/v2.log" "RESTORE FAILED: the backup is in /var/backups/xkms/20260101T000010Z"
ok "deploy, failing mv in rollback: the backup still verifies" bash -c "cd '$R/var/backups/xkms/20260101T000010Z' && sha256sum -c --quiet SHA256SUMS"
ok "deploy, failing mv in rollback: the state is still there" [ -s "$R/var/lib/xkms/keys/k1" ]

# --- preflight reserves room for the copies a rollback makes -------------------
R=$tmp/boardF
mkboard "$R"
head -c 4194304 /dev/urandom >"$R/var/lib/xkms/big"
export XKMS_FAKE_ROOT=$R
snap "$R" "$tmp/snapF"
live=0
for n in $(du -sk "$R/usr/local/bin/xkmsd" "$R/etc/xkms" "$R/var/lib/xkms" | cut -f1); do live=$((live + n)); done
# room for one backup and the staged binary, not for a rollback's copies too
FAKE_DF_FREE=$((live + 64)) XKMS_STAMP=20260101T000005Z D "$tmp/df.log" board.invalid "$tmp/b-new"
ok "room for one backup only: preflight refuses" [ "$RC" != 0 ]
ok "room for one backup only: says why" out_has "$tmp/df.log" "copies a rollback makes"
ok "room for one backup only: board untouched" restored "$R" "$tmp/snapF"
ok "room for one backup only: no backup made" [ ! -e "$R/var/backups/xkms/20260101T000005Z" ]
FAKE_DF_FREE=$((2 * live + 64)) XKMS_STAMP=20260101T000006Z D "$tmp/df2.log" board.invalid "$tmp/b-new"
ok "room for backup and rollback: deploy succeeds" [ "$RC" = 0 ]

# --- pruning -----------------------------------------------------------------
R=$tmp/boardE
mkboard "$R"
export XKMS_FAKE_ROOT=$R
for i in 1 2 3 4 5 6 7; do
	XKMS_STAMP=2026010${i}T000000Z D "$tmp/p$i.log" board.invalid "$tmp/b-new"
done
ok "prune: default keeps the newest 5" [ "$(ls "$R/var/backups/xkms" | wc -l)" = 5 ]
ok "prune: the oldest are gone" [ ! -e "$R/var/backups/xkms/20260101T000000Z" ]
ok "prune: the second oldest is gone" [ ! -e "$R/var/backups/xkms/20260102T000000Z" ]
ok "prune: the newest remains" [ -d "$R/var/backups/xkms/20260107T000000Z" ]
XKMS_KEEP=2 XKMS_STAMP=20260108T000000Z D "$tmp/p8.log" board.invalid "$tmp/b-new"
ok "prune: XKMS_KEEP=2 keeps 2" [ "$(ls "$R/var/backups/xkms" | wc -l)" = 2 ]

xbt_finish

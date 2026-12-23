#!/usr/bin/env bash
# Tests of scripts/xkms/xkmsd-deploy.sh against the fake board of
# test/xkms_board_tools_lib.sh: a deploy interrupted by INT, TERM or HUP.
# shellcheck source=test/xkms_board_tools_lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/xkms_board_tools_lib.sh"

# bash cannot trap a signal that was ignored when it started, as INT is in a
# background job of a script: the cases below would then prove nothing.
for sig in INT TERM HUP; do
	# shellcheck disable=SC2016 # $1 and $$ belong to the inner shell
	ok "setup: $sig is not ignored here (run this file in the foreground)" \
		[ "$(bash -c 'trap "echo y" "$1"; kill -"$1" $$' _ "$sig")" = y ]
done

script=$deploy # the script under test
stamp=20260101T000001Z
export FAKE_SIG_DIR=$tmp/sig
# The new build writes over the data when it starts, so only a restore from
# the backup gives the old data back.
mkbuild "$tmp/b-dirty" DIRTYCOMMIT CORRUPT

# The deploy keeps this process id, which the fake board's hook signals.
cat >"$tmp/wrap" <<'EOF'
#!/bin/sh
echo $$ >"$FAKE_SIG_DIR/pid"
exec "$@"
EOF
chmod +x "$tmp/wrap"

fresh() { # fresh: a new board in $R, its state in $tmp/snap, and no signal sent yet
	R=$tmp/board
	rm -rf "$R" "$FAKE_SIG_DIR"
	mkdir -p "$FAKE_SIG_DIR"
	mkboard "$R"
	export XKMS_FAKE_ROOT=$R
	snap "$R" "$tmp/snap"
}
# I <FAKE_SIG> [VAR=value...]: deploy to a new board with these signals; set
# RC. The deploy leads its own process group, so a signal to the group never
# reaches this test.
I() {
	local sigs=$1
	shift
	fresh
	set +e
	env FAKE_SIG="$sigs" XKMS_STAMP=$stamp "$@" \
		setsid "$tmp/wrap" "$script" board.invalid "$tmp/b-dirty" >"$tmp/i.log" 2>&1
	RC=$?
	set -e
}
fired() { [ -e "$FAKE_SIG_DIR/fired.$1" ]; }
active() { [ "$(cat "$R/run/state")" = active ]; }
ran() { grep -qx "$1" "$FAKE_SIG_DIR/steps"; } # ran <step>: the deploy ran that step
ran_not() { ! ran "$1"; }
unstaged() { [ ! -e "$R/usr/local/bin/.xkmsd.new" ]; }
# rolled_back <name> <FAKE_SIG item> <signal> <status>: the checks of a rollback
rolled_back() {
	ok "$1: the signal was sent" fired "$2"
	ok "$1: exit $4" [ "$RC" = "$4" ]
	ok "$1: old binary, config and data restored" restored "$R" "$tmp/snap"
	ok "$1: the unit is active" active
	ok "$1: no staged file" unstaged
	ok "$1: names the signal" out_has "$tmp/i.log" "interrupted by $3"
	ok "$1: names the backup" out_has "$tmp/i.log" "$stamp"
}

# --- during the start and the health check: roll back --------------------------
for c in INT:130 TERM:143 HUP:129; do
	sig=${c%:*}
	for at in start:start health:is-active; do
		I "$sig:$at"
		rolled_back "$sig in ${at%:*}" "$sig:$at" "$sig" "${c#*:}"
		I "$sig:$at" FAKE_SIG_GROUP=1
		rolled_back "$sig to the group in ${at%:*}" "$sig:$at" "$sig" "${c#*:}"
	done
done
I INT:install FAKE_SIG_GROUP=1
rolled_back "INT to the group in install" INT:install INT 130
I INT:probe FAKE_SIG_GROUP=1
rolled_back "INT to the group in probe" INT:probe INT 130

# --- during the backup: nothing to restore, start again ------------------------
for grp in "" 1; do
	n="signal in backup${grp:+, group}"
	I TERM:backup:stop FAKE_SIG_GROUP=$grp
	ok "$n: the signal was sent" fired TERM:backup:stop
	ok "$n: exit 143" [ "$RC" = 143 ]
	ok "$n: old binary and data untouched" restored "$R" "$tmp/snap"
	ok "$n: the unit is active" active
	ok "$n: no restore ran" ran_not restore
	ok "$n: nothing was installed" ran_not install
	ok "$n: no staged file" unstaged
	ok "$n: names the signal and the backup" out_has "$tmp/i.log" "interrupted by TERM during backup $stamp"
done

# --- before the backup: xkmsd is never stopped ---------------------------------
for step in upload stage; do
	for grp in "" 1; do
		n="signal in $step${grp:+, group}"
		I "INT:$step" FAKE_SIG_GROUP=$grp
		ok "$n: the signal was sent" fired "INT:$step"
		ok "$n: exit 130" [ "$RC" = 130 ]
		ok "$n: xkmsd was never stopped" out_lacks "$R/run/systemctl.log" stop
		ok "$n: no staged file" unstaged
		ok "$n: board untouched" restored "$R" "$tmp/snap"
		ok "$n: no backup step ran" ran_not backup
		ok "$n: says xkmsd was never stopped" out_has "$tmp/i.log" "interrupted by INT before backup $stamp; the old xkmsd was never stopped"
	done
done

# --- during the prune: the deploy is good --------------------------------------
for grp in "" 1; do
	n="signal in prune${grp:+, group}"
	I INT:prune FAKE_SIG_GROUP=$grp
	ok "$n: the signal was sent" fired INT:prune
	ok "$n: exit 0" [ "$RC" = 0 ]
	ok "$n: the new build stays" cmp -s "$tmp/b-dirty/xkmsd" "$R/usr/local/bin/xkmsd"
	ok "$n: the unit is active" active
	ok "$n: no restore ran" ran_not restore
	ok "$n: reports the deploy" out_has "$tmp/i.log" "deployed go-xkms DIRTYCOMMIT"
done

# --- a second signal during the rollback ---------------------------------------
I "INT:start:start TERM:restore:stop" FAKE_SIG_GROUP=1
rolled_back "second signal in the restore" INT:start:start INT 130
ok "second signal in the restore: it was sent" fired TERM:restore:stop
ok "second signal in the restore: one restore" [ "$(grep -cx restore "$FAKE_SIG_DIR/steps")" = 1 ]
# an ordinary failure is rolled back under the same shield, and exits 1
mkbuild "$tmp/b-dirty" DIRTYCOMMIT CORRUPT FAILSTART
I HUP:restore:stop FAKE_SIG_GROUP=1
ok "signal in an ordinary rollback: it was sent" fired HUP:restore:stop
ok "signal in an ordinary rollback: exit 1" [ "$RC" = 1 ]
ok "signal in an ordinary rollback: restored" restored "$R" "$tmp/snap"
ok "signal in an ordinary rollback: the unit is active" active
mkbuild "$tmp/b-dirty" DIRTYCOMMIT CORRUPT

# --- the reader of the output is gone ------------------------------------------
# As with `deploy | tee log`, where Ctrl-C ends tee first.
gone() { # gone <FAKE_SIG> <deploy args...>: the deploy into a reader the hook ends; set RC
	local sigs=$1
	shift
	set +e
	# shellcheck disable=SC2016 # the inner shell expands them
	FAKE_SIG=$sigs XKMS_STAMP=$stamp setsid "$tmp/wrap" "$script" "$@" 2>&1 |
		sh -c 'echo $$ >"$FAKE_SIG_DIR/reader"; exec cat' >"$tmp/i.log"
	RC=${PIPESTATUS[0]}
	set -e
}
fresh
gone INT:health:is-active board.invalid "$tmp/b-dirty"
ok "reader gone: the signal was sent" fired INT:health:is-active
ok "reader gone: exit 130" [ "$RC" = 130 ]
ok "reader gone: restored" restored "$R" "$tmp/snap"
ok "reader gone: the unit is active" active
ok "reader gone: no staged file" unstaged

# --- --rollback finishes too ---------------------------------------------------
fresh
XKMS_STAMP=$stamp D "$tmp/d.log" board.invalid "$tmp/b-dirty"
ok "--rollback setup: deployed" [ "$RC" = 0 ]
gone INT:restore:stop --rollback "$stamp" board.invalid
ok "--rollback, signal and reader gone: the signal was sent" fired INT:restore:stop
ok "--rollback, signal and reader gone: exit 0" [ "$RC" = 0 ]
ok "--rollback, signal and reader gone: restored" restored "$R" "$tmp/snap"
ok "--rollback, signal and reader gone: the unit is active" active

# --- the restore fails ---------------------------------------------------------
I TERM:start:start FAKE_SIG_TOUCH="$tmp/board/run/stopfail"
ok "failed restore: the signal was sent" fired TERM:start:start
ok "failed restore: exit 143" [ "$RC" = 143 ]
ok "failed restore: says so and names the backup" out_has "$tmp/i.log" "RESTORE FAILED: the backup is in /var/backups/xkms/$stamp"
ok "failed restore: the backup still verifies" bash -c "cd '$R/var/backups/xkms/$stamp' && sha256sum -c --quiet SHA256SUMS"

# --- the keepalive goes to the steps after the upload, after the user's options --
: >"$FAKE_SSH_LOG"
I none:none
ok "no signal: deployed" [ "$RC" = 0 ]
ok "keepalive: after the user's options" out_has "$FAKE_SSH_LOG" "ssh -o BatchMode=yes -o ServerAliveInterval=15 -o ServerAliveCountMax=4 board.invalid bash -s"
ok "keepalive: not on the preflight and the upload" [ "$(grep -vc ServerAlive "$FAKE_SSH_LOG")" = 2 ]

# --- negative test: without its trap lines the script fails the first case ------
while IFS= read -r l; do
	case ${l#"${l%%[![:space:]]*}"} in "trap "*) ;; *) printf '%s\n' "$l" ;; esac
done <"$deploy" >"$tmp/no-trap.sh"
chmod +x "$tmp/no-trap.sh"
differ() { ! cmp -s "$1" "$2"; }
ok "no trap: the copy differs" differ "$deploy" "$tmp/no-trap.sh"
ok "no trap: the copy still parses" bash -n "$tmp/no-trap.sh"
script=$tmp/no-trap.sh
I INT:start:start
ok "no trap: the signal was sent" fired INT:start:start
ok "no trap: the old state is not restored" differ "$R/usr/local/bin/xkmsd" "$tmp/snap/xkmsd"
ok "no trap: the exit status is not 130" [ "$RC" != 130 ]

xbt_finish

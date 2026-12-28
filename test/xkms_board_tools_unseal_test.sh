#!/usr/bin/env bash
# Tests of the unseal after every restart in scripts/xkms/burnin/ and of
# scripts/xkms/xkmsd-deploy.sh --unseal-only and --barrier-status, on the
# re-sealing fake board of test/xkms_board_tools_lib.sh.
# shellcheck source=test/xkms_board_tools_lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/xkms_board_tools_lib.sh"

# --- the burn-in scripts unseal xkmsd after every restart (#139) --------------
unseal_board
# The deadline of the cases that pass, in seconds: they end when the node
# answers, so only a node that never answers waits this long.
long=120
: >"$FAKE_SSH_LOG"
BU_WAIT=$long BU "$tmp/u-dur.log" durability.sh --keys 2 --unseal-file "$upf" board.invalid
ok "re-sealing board, --unseal-file: durability.sh passes" [ "$RC" = 0 ]
ok "re-sealing board, --unseal-file: each of the 3 restarts is unsealed" [ "$(nunseal)" = 3 ]
ok "re-sealing board, --unseal-file: no sealed line" out_lacks "$tmp/u-dur.log" "xkmsd is sealed"
ok "durability: the passphrase is in no ssh argv" no_pp "$FAKE_SSH_LOG"
ok "durability: the passphrase is in no output" no_pp "$tmp/u-dur.log"
ok "durability: the passphrase is in no file of the work dir (ledgers)" no_pp "$tmp/bi"
ok "durability: the passphrase reached the board as the unseal body" [ "$(cat "$R/run/unseal.body")" = "{\"secret\":\"$(printf '%s' "$upp" | base64 -w0)\"}" ]

: >"$tmp/refused"
FAKE_CTL_REFUSED=$tmp/refused BU "$tmp/u-dur-sealed.log" durability.sh --keys 2 board.invalid
ok "re-sealing board, no --unseal-file: durability.sh FAILs" [ "$RC" != 0 ]
ok "re-sealing board, no --unseal-file: the restart is named sealed" out_has "$tmp/u-dur-sealed.log" "xkmsd is sealed after the graceful restart: pass --unseal-file"
ok "re-sealing board, no --unseal-file: not the generic line" out_lacks "$tmp/u-dur-sealed.log" "xkmsd does not answer after the graceful restart"
# bi_ready asks once a second: XKMS_READY_WAIT=2 is 2 requests after each of the 3 restarts
ok "re-sealing board, no --unseal-file: XKMS_READY_WAIT=2 asks twice after each of the 3 restarts" \
	[ "$(grep -cx "key list" "$tmp/refused")" = 6 ]

# between the restart and the unseal the node is sealed for 2 s: the writers'
# refused creates are unknown, never lost
: >"$FAKE_SSH_LOG"
BU_WAIT=$long FAKE_UNSEAL_SLEEP=2 BU "$tmp/u-rl.log" restart-load.sh --writers 2 --cycles 2 --gap-secs 1 --unseal-file "$upf" board.invalid
ok "re-sealing board, --unseal-file: restart-load.sh passes" [ "$RC" = 0 ]
ok "restart-load: graceful and kill -9 restarts are both unsealed" [ "$(nunseal)" = 2 ]
ok "restart-load: creates refused while sealed are unknown" out_has "$tmp/u-rl.log" "never acknowledged (failed or in flight at a stop or cut): unknown, not checked"
ok "restart-load: refused-while-sealed creates are never lost" out_lacks "$tmp/u-rl.log" "CRITICAL"
ok "restart-load: the passphrase is in no ssh argv, output or ledger" no_pp "$FAKE_SSH_LOG" "$tmp/u-rl.log" "$tmp/bi"
BU "$tmp/u-rl-sealed.log" restart-load.sh --writers 1 --cycles 1 --gap-secs 1 board.invalid
ok "re-sealing board, no --unseal-file: restart-load.sh FAILs" [ "$RC" != 0 ]
ok "re-sealing board, no --unseal-file: restart-load names the sealed barrier" out_has "$tmp/u-rl-sealed.log" "xkmsd is sealed after the graceful restart: pass --unseal-file"

BU_WAIT=$long FAKE_REBOOT=1 BU "$tmp/u-pl.log" powerloss.sh --hard-reboot --keys 2 --writer-secs 1 --cycles 1 --unseal-file "$upf" board.invalid
ok "re-sealing board: powerloss --hard-reboot passes" [ "$RC" = 0 ]
ok "powerloss: the fake board rebooted" [ "$(cat "$R/proc/sys/kernel/random/boot_id")" != boot-0001 ]
ok "powerloss: xkmsd is unsealed after the reboot" [ "$(nunseal)" = 1 ]
ok "powerloss: the passphrase is in no output or ledger" no_pp "$tmp/u-pl.log" "$tmp/bi"

printf '%s' "other-$RANDOM" >"$R/run/pass"
BU_WAIT=$long BU "$tmp/u-wrong.log" durability.sh --keys 2 --unseal-file "$upf" board.invalid
ok "wrong passphrase: durability.sh FAILs" [ "$RC" != 0 ]
ok "wrong passphrase: the restart fails on the unseal" out_has "$tmp/u-wrong.log" "the unseal after the graceful restart failed"
printf '%s' "$upp" >"$R/run/pass"

# bad unseal files are refused before any ssh
cp "$upf" "$tmp/u-644.pp"
chmod 644 "$tmp/u-644.pp"
ln -sfn "$upf" "$tmp/u-link.pp"
printf '\n%s\n' "$upp" >"$tmp/u-empty.pp"
chmod 600 "$tmp/u-empty.pp"
mkdir -p "$tmp/statbin"
cat >"$tmp/statbin/stat" <<'EOF'
#!/bin/bash
# Stub stat: the owner (%u) is another user's
case " $* " in *" %u "*) echo $(($(id -u) + 1)) ;; *) exec "${0%/*}/../hosttools/stat" "$@" ;; esac
EOF
chmod +x "$tmp/statbin/stat"
for bad in 644 link empty; do
	: >"$FAKE_SSH_LOG"
	BU "$tmp/u-bad-$bad.log" durability.sh --keys 2 --unseal-file "$tmp/u-$bad.pp" board.invalid
	ok "unseal file ($bad) is refused (usage exit)" [ "$RC" = 2 ]
	ok "unseal file ($bad) is refused before any ssh" [ ! -s "$FAKE_SSH_LOG" ]
done
: >"$FAKE_SSH_LOG"
PATH=$tmp/statbin:$PATH BU "$tmp/u-bad-owner.log" durability.sh --keys 2 --unseal-file "$upf" board.invalid
ok "unseal file of another owner is refused" [ "$RC" = 2 ]
ok "unseal file of another owner is refused before any ssh" [ ! -s "$FAKE_SSH_LOG" ]
ok "unseal file of another owner: says so" out_has "$tmp/u-bad-owner.log" "must be owned by the caller"
: >"$FAKE_SSH_LOG"
XKMS_UNSEAL_FILE=$tmp/u-644.pp BU "$tmp/u-bad-env.log" restart-load.sh --writers 1 --cycles 1 board.invalid
# shellcheck disable=SC2016 # cond evaluates it
ok "XKMS_UNSEAL_FILE is checked too, before any ssh" cond '[ "$RC" = 2 ] && [ ! -s "$FAKE_SSH_LOG" ]'

# --- xkmsd-deploy.sh --unseal-only and --barrier-status ------------------------
rm -f "$R/run/unsealed"
echo active >"$R/run/state"
: >"$FAKE_SSH_LOG"
: >"$R/run/systemctl.log"
D "$tmp/uo.log" --unseal-only --unseal-file "$upf" board.invalid
# shellcheck disable=SC2016 # cond evaluates it
ok "--unseal-only: unseals a sealed daemon" cond '[ "$RC" = 0 ] && [ -e "$R/run/unsealed" ]'
ok "--unseal-only: says so" out_has "$tmp/uo.log" "health: barrier unsealed"
# shellcheck disable=SC2016 # cond evaluates it
ok "--unseal-only: no stop or start" cond '! grep -qE "^(stop|start|restart|kill)" "$R/run/systemctl.log"'
# shellcheck disable=SC2016 # cond evaluates it
ok "--unseal-only: no install or backup" cond '[ ! -d "$R/var/backups/xkms" ] && out_has "$R/usr/local/bin/xkmsd" OLDCOMMIT'
ok "--unseal-only: the passphrase is in no ssh argv or output" no_pp "$FAKE_SSH_LOG" "$tmp/uo.log"
D "$tmp/uo-again.log" --unseal-only --unseal-file "$upf" board.invalid
ok "--unseal-only: an unsealed barrier is left alone, exit 0" [ "$RC" = 0 ]
ok "--unseal-only: reports already unsealed" out_has "$tmp/uo-again.log" "unseal: barrier already unsealed"
rm -f "$R/run/unsealed"
printf '%s' "other-$RANDOM" >"$R/run/pass"
D "$tmp/uo-wrong.log" --unseal-only --unseal-file "$upf" board.invalid
ok "--unseal-only: a wrong passphrase exits 1" [ "$RC" = 1 ]
printf '%s' "$upp" >"$R/run/pass"
D "$tmp/bs.log" --barrier-status board.invalid
# shellcheck disable=SC2016 # cond evaluates it
ok "--barrier-status: reports the sealed barrier" cond '[ "$RC" = 0 ] && out_has "$tmp/bs.log" "health: barrier sealed"'
: >"$FAKE_SSH_LOG"
D "$tmp/uo-rb.log" --unseal-only --unseal-file "$upf" --rollback 20260101T000000Z board.invalid
# shellcheck disable=SC2016 # cond evaluates it
ok "--unseal-only refuses --rollback" cond '[ "$RC" = 2 ] && out_has "$tmp/uo-rb.log" "refuse --rollback"'
D "$tmp/uo-nf.log" --unseal-only board.invalid
# shellcheck disable=SC2016 # cond evaluates it
ok "--unseal-only needs --unseal-file" cond '[ "$RC" = 2 ] && out_has "$tmp/uo-nf.log" "needs --unseal-file"'
D "$tmp/uo-bd.log" --unseal-only --unseal-file "$upf" board.invalid "$tmp/b-new"
# shellcheck disable=SC2016 # cond evaluates it
ok "--unseal-only refuses a build dir" cond '[ "$RC" = 2 ] && out_has "$tmp/uo-bd.log" "no build dir"'
D "$tmp/uo-dry.log" --dry-run --unseal-only --unseal-file "$upf" board.invalid
# shellcheck disable=SC2016 # cond evaluates it
ok "--unseal-only --dry-run exits 0 with a plan" cond '[ "$RC" = 0 ] && out_has "$tmp/uo-dry.log" "plan: ssh board.invalid: no stop, install or backup"'
D "$tmp/uo-644.log" --unseal-only --unseal-file "$tmp/u-644.pp" board.invalid
ok "--unseal-only refuses a mode 644 file" [ "$RC" = 1 ]
ok "--unseal-only refusals and --dry-run contact nothing" [ ! -s "$FAKE_SSH_LOG" ]

unset XKMS_DEPLOY
xbt_finish

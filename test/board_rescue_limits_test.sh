#!/usr/bin/env bash
# restore.sh's limits, its rescue interface and its dump check, against a stub
# ssh with canned answers: every run ends before the rescue protocol, either
# refused before any ssh or at the rescue port, where nothing listens. The
# init's reading of rescue.life runs on a plain command line file. All data is
# generated here. Nothing touches a board or a device.
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
root=$(cd "$here/.." && pwd -P)
init=$root/scripts/board-rescue/init
restore=$root/scripts/board-rescue/restore.sh
tmp=$(mktemp -d "${TMPDIR:-/tmp}/board-rescue-limits-test.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

FAILS=0
ok() { # ok <name> <command...>
	local name=$1
	shift
	if "$@"; then
		echo "ok   $name"
	else
		echo "FAIL $name: $*"
		FAILS=$((FAILS + 1))
	fi
}
has() { case $1 in *"$2"*) return 0 ;; esac; return 1; }
lacks() { ! has "$1" "$2"; }
sha() { local h; h=$(sha256sum "$1") && echo "${h%% *}"; }
# num_after <text> <prefix>: the decimal number that follows the prefix, 0
# when there is none.
num_after() {
	local r=${1#*"$2"}
	[ "$r" != "$1" ] || { echo 0; return; }
	r=${r%%[!0-9]*}
	echo "${r:-0}"
}

mkdir -p "$tmp/bin" "$tmp/bk"
# A zstd that only copies: the fake dumps are plain bytes. With ZSTD_MEET set
# each call waits until three calls have started, and fails when they do not
# (dumps read one after the other never meet). With ZSTD_FAIL set the call
# for that file fails after its last byte.
# shellcheck disable=SC2016 # the stub's own variables
printf '%s\n' '#!/usr/bin/env bash' 'for f; do :; done' \
	'if [ -n "${ZSTD_MEET:-}" ]; then' \
	'	: >"$ZSTD_MEET/$$"; n=0' \
	'	while set -- "$ZSTD_MEET"/*; [ "$#" -lt 3 ]; do' \
	'		n=$((n + 1)); [ "$n" -lt 50 ] || exit 1; sleep 0.1' \
	'	done' \
	'fi' \
	'cat -- "$f" || exit 1' \
	'[ "${f##*/}" != "${ZSTD_FAIL:-}" ]' >"$tmp/bin/zstd"
cat >"$tmp/bin/ssh" <<'EOS'
#!/usr/bin/env bash
# stub ssh: ssh [-o X]... <target> <command>: a board with canned answers
while [ "${1:-}" = -o ]; do shift 2; done
shift
echo "ssh: $*" >>"$FAKE_SSH_LOG"
case $* in
"sh -s")
	cat >/dev/null
	printf '%s\n' "bytes=$FAKE_BOARD_BYTES" gw=192.0.2.1 "if=$FAKE_BOARD_IF" ip=127.0.0.1/8
	;;
"sh -s -- rescue-wdog") cat >/dev/null; echo "driver=fake_wdt timeout=40" ;;
"cat >/tmp/rescue.cpio.gz") cat >"$FAKE_UPLOAD" ;;
"sha256sum /tmp/rescue.cpio.gz") sha256sum "$FAKE_UPLOAD" ;;
"sh -s -- rescue-modules "*) cat >/dev/null; echo modules=0 ;;
"sh -s -- rescue-key") cat >/dev/null; printf 'key=%064d\n' 7 ;;
kexec\ -l* | *kexec\ -e*) ;;
*) echo "stub ssh: unexpected command $*" >&2; exit 99 ;;
esac
EOS
chmod +x "$tmp/bin/zstd" "$tmp/bin/ssh"
printf 'fake initramfs\n' >"$tmp/rescue.cpio.gz"
size0=300000 sizeb=4096
head -c "$size0" /dev/urandom >"$tmp/bk/mmcblk0.zst"
head -c "$sizeb" /dev/urandom >"$tmp/bk/mmcblk0boot0.zst"
head -c "$sizeb" /dev/urandom >"$tmp/bk/mmcblk0boot1.zst"
# manifest <raw bytes of mmcblk0>: the manifest of the three dumps
manifest() {
	echo "mmcblk0 mmcblk0.zst $1 $(sha "$tmp/bk/mmcblk0.zst")"
	echo "mmcblk0boot0 mmcblk0boot0.zst $sizeb $(sha "$tmp/bk/mmcblk0boot0.zst")"
	echo "mmcblk0boot1 mmcblk0boot1.zst $sizeb $(sha "$tmp/bk/mmcblk0boot1.zst")"
}
manifest "$size0" >"$tmp/bk/manifest.txt"
manifest 64000000000 >"$tmp/bk/manifest64.txt"
{ echo rehearsal-only; manifest "$size0"; } >"$tmp/bk/manifest-rehearse.txt"

export FAKE_SSH_LOG=$tmp/ssh.log FAKE_UPLOAD=$tmp/upload FAKE_BOARD_IF=end0 FAKE_BOARD_BYTES=$size0
unset RESTORE_IO_TIMEOUT
# run [restore arguments...]: sets RC, OUT and LOG (the ssh calls). Port 1 of
# the loopback address has no listener, so a run that is not refused ends
# there at once.
run() {
	: >"$FAKE_SSH_LOG"
	PATH="$tmp/bin:$PATH" RESCUE_PORT=1 RESTORE_WAIT=1 bash "$restore" board "$tmp/bk" --cpio "$tmp/rescue.cpio.gz" "$@" >"$tmp/out" 2>&1
	RC=$?
	OUT=$(<"$tmp/out")
	LOG=$(<"$FAKE_SSH_LOG")
}

# --- the limits -------------------------------------------------------------
FAKE_BOARD_BYTES=64000000000
run --verify-only --manifest "$tmp/bk/manifest64.txt"
FAKE_BOARD_BYTES=$size0
est=$(num_after "$OUT" "restore: estimate ")
ok "limits: 64 GB: the estimate is printed ($est)" test "$est" -ge 36700
ok "limits: 64 GB: the run reached the kexec" has "$LOG" "kexec -l"
io=$(num_after "$OUT" "reply limit ")
ok "limits: 64 GB: the reply limit covers the estimate ($io)" test "$io" -ge "$est"
life=$(num_after "$LOG" " rescue.life=")
ok "limits: 64 GB: the kexec's connection lifetime covers the estimate ($life)" test "$life" -ge "$est"
run --verify-only
ok "limits: a small restore keeps the 7200 s reply limit" test "$(num_after "$OUT" "reply limit ")" -eq 7200
ok "limits: a small restore keeps the 21600 s lifetime" test "$(num_after "$LOG" " rescue.life=")" -eq 21600
small=$(num_after "$OUT" "restore: estimate ")
RESTORE_IO_TIMEOUT=7200 run --verify-only --manifest "$tmp/bk/manifest64.txt"
ok "limits: an explicit reply limit below the estimate is refused" test "$RC" -ne 0
ok "limits: the refusal names the limit and the estimate" has "$OUT" "RESTORE_IO_TIMEOUT 7200 is below the restore's estimate of $est s"
ok "limits: the refusal comes before any ssh" test -z "$LOG"
RESTORE_IO_TIMEOUT=$((small - 1)) run --verify-only
ok "limits: a reply limit one second short is refused before any ssh" test "$RC" -ne 0 -a -z "$LOG"
RESTORE_IO_TIMEOUT=$small run --verify-only
ok "limits: a reply limit equal to the estimate is taken" test "$(num_after "$OUT" "reply limit ")" -eq "$small"
ok "limits: a reply limit equal to the estimate reaches the kexec" has "$LOG" "kexec -l"
for v in x 0 07200 -5 86401 "1 2"; do
	RESTORE_IO_TIMEOUT=$v run --verify-only
	ok "limits: RESTORE_IO_TIMEOUT '$v' is refused before any ssh" test "$RC" -ne 0 -a -z "$LOG"
	ok "limits: RESTORE_IO_TIMEOUT '$v' names the bounds" has "$OUT" "RESTORE_IO_TIMEOUT must be a number of seconds from 1 to 86400, not '$v'"
done

# The init takes the lifetime from its command line, bounded like
# rescue.deadline: anything else is the default, logged.
# life_of <command line>: sets LIFE and LIFE_ERR.
life_of() {
	printf '%s\n' "$1" >"$tmp/cmdline"
	LIFE=$(RESCUE_CMDLINE=$tmp/cmdline RESCUE_LIFE_SECS=5 timeout 10 sh "$init" --life-secs 2>"$tmp/life.err")
	LIFE_ERR=$(<"$tmp/life.err")
}
if ! has "$(<"$init")" $'\n--life-secs)'; then
	# Without the option init would run main: never start it here.
	ok "init: --life-secs exists" false
else
	for v in 600 21600 36763 86400; do
		life_of "console=ttyLP0,115200 rescue.life=$v rescue.idle=1800"
		ok "init: rescue.life=$v is taken" test "$LIFE" = "$v"
	done
	for v in rescue.life=599 rescue.life=86401 rescue.life=036763 rescue.life=x rescue.life=-1 rescue.life= rescue.life ""; do
		life_of "$v rescue.idle=1800"
		ok "init: '$v' uses the default 21600 s" test "$LIFE" = 21600
		ok "init: '$v': the default is logged" has "$LIFE_ERR" "rescue.life 21600 s (default)"
	done
fi
main_text=$(<"$init")
main_text=${main_text#*$'\nmain() {\n'}
main_text=${main_text%%$'\n}'*}
# shellcheck disable=SC2016 # init's text
ok "init: main sets the lifetime from the command line" has "$main_text" 'RESCUE_LIFE_SECS=$(life_secs)'
ok "init: main reads the command line before the lifetime" has "${main_text%%RESCUE_LIFE_SECS=*}" $'\tselect_mode\n'
ok "init: the unauthenticated limit stays 30 s" has "$(<"$init")" "RESCUE_AUTH_SECS=30 RESCUE_LIFE_SECS=21600"

# --- the interface ----------------------------------------------------------
run --verify-only --ip 127.0.0.1/8 --gw 192.0.2.1
ok "interface: --ip and --gw alone: the modules step uses end0" has "$LOG" "rescue-modules end0"
ok "interface: --ip and --gw alone: the kexec carries rescue.if=end0" has "$LOG" " rescue.if=end0 "
run --verify-only --ip 127.0.0.1/8 --gw 192.0.2.1 --if end1
ok "interface: --if wins in the modules step" has "$LOG" "rescue-modules end1"
ok "interface: --if wins in the kexec" has "$LOG" " rescue.if=end1 "
FAKE_BOARD_IF=""
run --verify-only --ip 127.0.0.1/8
FAKE_BOARD_IF=end0
ok "interface: a board without a default route: both use eth0" has "$LOG" "rescue-modules eth0"
ok "interface: a board without a default route: rescue.if=eth0" has "$LOG" " rescue.if=eth0 "

# --- the dump check ---------------------------------------------------------
run
ok "dumps: good dumps reach the kexec" has "$LOG" "kexec -l"
for d in mmcblk0 mmcblk0boot0 mmcblk0boot1; do
	ok "dumps: $d is reported as checked" has "$OUT" "restore: dump $d matches the manifest"
done
mkdir "$tmp/meet"
ZSTD_MEET=$tmp/meet run
ok "dumps: the three are read side by side" has "$LOG" "kexec -l"
# refused <case> <file>: the run stopped before any ssh, naming the file
refused() {
	ok "dumps: $1 exits non-zero" test "$RC" -ne 0
	ok "dumps: $1 names the file" has "$OUT" "restore: dump $tmp/bk/$2 "
	ok "dumps: $1 says nothing was written" has "$OUT" "nothing was written"
	ok "dumps: $1 makes no ssh call" test -z "$LOG"
}
# flip <file>: changes one byte in the middle of the file
flip() {
	local n b
	n=$(($(wc -c <"$1") / 2))
	b=$(od -An -tu1 -j "$n" -N 1 "$1")
	# shellcheck disable=SC2059 # the octal escape is the format
	printf "\\$(printf '%03o' $((b ^ 255)))" | dd of="$1" bs=1 seek="$n" conv=notrunc 2>/dev/null
}
for d in mmcblk0 mmcblk0boot0 mmcblk0boot1; do
	f=$tmp/bk/$d.zst
	cp "$f" "$tmp/good"
	flip "$f"
	ok "dumps: $d: one byte differs" test "$(cmp -l "$f" "$tmp/good" | wc -l)" -eq 1
	run
	refused "$d with one changed byte" "$d.zst"
	cp "$tmp/good" "$f"
done
f=$tmp/bk/mmcblk0.zst
cp "$f" "$tmp/good"
printf x >>"$f"
run
refused "a dump one byte too long" mmcblk0.zst
ok "dumps: the byte counts are named" has "$OUT" "$((size0 + 1)) bytes, the manifest says $size0"
head -c $((size0 - 1)) "$tmp/good" >"$f"
run
refused "a dump one byte short" mmcblk0.zst
cp "$tmp/good" "$f"
ZSTD_FAIL=mmcblk0boot1.zst run
refused "a dump zstd cannot finish" mmcblk0boot1.zst
# The other modes: a rehearsal and a retry write the dumps, --verify-only
# reads none of them.
flip "$f"
run --rehearse --manifest "$tmp/bk/manifest-rehearse.txt"
refused "a rehearsal with a changed byte" mmcblk0.zst
printf '%064d\n' 7 >"$tmp/key"
run --no-kexec --ip 127.0.0.1/8 --key-file "$tmp/key"
refused "a --no-kexec retry with a changed byte" mmcblk0.zst
run --verify-only
ok "dumps: --verify-only does not read the dumps" has "$LOG" "kexec -l"
ok "dumps: --verify-only reports no dump check" lacks "$OUT" "matches the manifest"
cp "$tmp/good" "$f"

if [ "$FAILS" -ne 0 ]; then
	echo "board_rescue_limits_test: $FAILS failed"
	exit 1
fi
echo "board_rescue_limits_test: all passed"

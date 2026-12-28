#!/usr/bin/env bash
# The rescue initramfs's command handler and the restore driver, against fakes:
# the handler runs on plain files (RESCUE_DEV_DIR and RESCUE_SYS_DIR, which the
# real boot never sets); restore.sh runs against a stub ssh and a local fake
# rescue listener that runs the real handler per connection. All data is
# generated here. Nothing touches a board or a device.
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
root=$(cd "$here/.." && pwd -P)
init=$root/scripts/board-rescue/init
restore=$root/scripts/board-rescue/restore.sh
tmp=$(mktemp -d "${TMPDIR:-/tmp}/board-rescue-test.XXXXXX")
listener_pid="" proxy_pid=""
cleanup() {
	[ -z "$listener_pid" ] || kill "$listener_pid" 2>/dev/null
	[ -z "$proxy_pid" ] || kill "$proxy_pid" 2>/dev/null
	rm -rf "$tmp"
}
trap cleanup EXIT

FAILS=0
pass() { echo "ok   $1"; }
fail() {
	echo "FAIL $1: ${2:-}"
	FAILS=$((FAILS + 1))
}
ok() { # ok <name> <command...>
	local name=$1
	shift
	if "$@"; then pass "$name"; else fail "$name" "$*"; fi
}
has() { case $1 in *"$2"*) return 0 ;; esac; return 1; }
lacks() { ! has "$1" "$2"; }
sha() { local h; h=$(sha256sum "$1") && echo "${h%% *}"; }
shabytes() { local h; h=$(head -c "$2" "$1" | sha256sum) && echo "${h%% *}"; }

# --- the rescue's network drivers (scripts/board-rescue/net-drivers.txt) -------
# netlist_check <net-drivers.txt> <kernel-required.txt> <manifest.lock>: the
# list names each symbol of the xkmsd node section once and nothing else, each
# with a module name or "-", at least one driver, and the kernel tag the
# manifest pins. It prints one line per difference.
netlist_check() {
	local l s m x insec=0 rc=0 n=0 tag="" ref=""
	local -A list=() sect=()
	while IFS= read -r l || [ -n "$l" ]; do
		case $l in
		'# kernel_ref='*) tag=${l#\# kernel_ref=} ;;
		'' | '#'*) ;;
		*)
			s="" m="" x=""
			read -r s m x <<<"$l"
			if ! [[ $s =~ ^[A-Z0-9_]+$ && $m =~ ^([a-z0-9_]+|-)$ && -z $x ]]; then
				echo "bad line in the driver list: $l"
				rc=1
			elif [ -n "${list[$s]+x}" ]; then
				echo "twice in the driver list: $s"
				rc=1
			else
				list[$s]=$m
				[ "$m" = - ] || n=$((n + 1))
			fi
			;;
		esac
	done <"$1"
	while IFS= read -r l || [ -n "$l" ]; do
		case $l in
		'# xkmsd node '*) insec=1 ;;
		'# End of the xkmsd node section.') insec=0 ;;
		'#'* | '') ;;
		*=*) [ "$insec" = 0 ] || sect[${l%%=*}]=1 ;;
		esac
	done <"$2"
	for s in "${!sect[@]}"; do
		[ -n "${list[$s]+x}" ] || { echo "not in the driver list: $s"; rc=1; }
	done
	for s in "${!list[@]}"; do
		[ -n "${sect[$s]+x}" ] || { echo "not in the xkmsd node section: $s"; rc=1; }
	done
	[ "$n" -gt 0 ] || { echo "the driver list names no driver"; rc=1; }
	while IFS= read -r l || [ -n "$l" ]; do
		case $l in kernel_ref=*) ref=${l#kernel_ref=} ;; esac
	done <"$3"
	[ -n "$tag" ] && [ "$tag" = "$ref" ] || { echo "the driver list's kernel_ref '$tag' is not the manifest's '$ref'"; rc=1; }
	return "$rc"
}
# without_line <file> <line>: the file without that exact line
without_line() {
	local l
	while IFS= read -r l || [ -n "$l" ]; do [ "$l" = "$2" ] || printf '%s\n' "$l"; done <"$1"
}
netlist=$root/scripts/board-rescue/net-drivers.txt
kreq=$root/platform-image/kernel-required.txt
mlock=$root/platform-image/manifest.lock
nlout=$(netlist_check "$netlist" "$kreq" "$mlock")
ok "netlist: the driver list matches the xkmsd node section and the kernel pin" test "$?" -eq 0 -a -z "$nlout"
for s in NXP_ENETC4 NXP_NETC_BLK_CTRL FSL_ENETC_MDIO MOTORCOMM_PHY; do
	ok "netlist: $s is a driver of the list" has "$(<"$netlist")" $'\n'"$s "
done
# One negative per line of the list: a copy without it fails, naming it.
mapfile -t nl_lines <"$netlist"
for l in "${nl_lines[@]}"; do
	case $l in '' | '#'*) continue ;; esac
	without_line "$netlist" "$l" >"$tmp/nl-short.txt"
	nlout=$(netlist_check "$tmp/nl-short.txt" "$kreq" "$mlock")
	ok "netlist: a list without ${l%% *} fails" test "$?" -ne 0
	ok "netlist: a list without ${l%% *} names it" has "$nlout" "not in the driver list: ${l%% *}"
done
# The section gains a driver the list lacks.
without_line "$kreq" '# End of the xkmsd node section.' >"$tmp/kreq-extra.txt"
printf '%s\n' NXP_TEST_EXTRA=y '# End of the xkmsd node section.' >>"$tmp/kreq-extra.txt"
nlout=$(netlist_check "$netlist" "$tmp/kreq-extra.txt" "$mlock")
ok "netlist: a section symbol the list lacks fails" has "$nlout" "not in the driver list: NXP_TEST_EXTRA"
# The list gains a symbol the section lacks; a malformed line; a second line
# for one symbol; no driver at all; another kernel tag.
{ cat "$netlist"; echo "NXP_TEST_EXTRA nxp_test_extra"; } >"$tmp/nl-extra.txt"
nlout=$(netlist_check "$tmp/nl-extra.txt" "$kreq" "$mlock")
ok "netlist: a list symbol the section lacks fails" has "$nlout" "not in the xkmsd node section: NXP_TEST_EXTRA"
for bad in "MOTORCOMM_PHY" "MOTORCOMM_PHY motor-comm" "MOTORCOMM_PHY motorcomm extra" "motorcomm_phy motorcomm"; do
	{ without_line "$netlist" "MOTORCOMM_PHY motorcomm"; echo "$bad"; } >"$tmp/nl-bad.txt"
	nlout=$(netlist_check "$tmp/nl-bad.txt" "$kreq" "$mlock")
	ok "netlist: the line '$bad' fails" has "$nlout" "bad line in the driver list: $bad"
done
{ cat "$netlist"; echo "MOTORCOMM_PHY motorcomm"; } >"$tmp/nl-twice.txt"
nlout=$(netlist_check "$tmp/nl-twice.txt" "$kreq" "$mlock")
ok "netlist: a symbol listed twice fails" has "$nlout" "twice in the driver list: MOTORCOMM_PHY"
while IFS= read -r l; do
	case $l in '' | '#'*) printf '%s\n' "$l" ;; *) echo "${l%% *} -" ;; esac
done <"$netlist" >"$tmp/nl-none.txt"
nlout=$(netlist_check "$tmp/nl-none.txt" "$kreq" "$mlock")
ok "netlist: a list with no driver fails" has "$nlout" "the driver list names no driver"
{ without_line "$mlock" "$(while IFS= read -r l; do case $l in kernel_ref=*) echo "$l" ;; esac; done <"$mlock")"; echo kernel_ref=refs/tags/other; } >"$tmp/mlock-other.txt"
nlout=$(netlist_check "$netlist" "$kreq" "$tmp/mlock-other.txt")
ok "netlist: another kernel tag in the manifest fails" has "$nlout" "is not the manifest's 'refs/tags/other'"

# --- fixtures ---------------------------------------------------------------
# init's test switch: on a test host the handler never reboots and never drops
# the page cache. Only rehearsal_reboots runs a handler without it.
export RESCUE_TEST_HOST=1
dev=$tmp/dev
sys=$tmp/sys
mkdir -p "$dev" "$sys/block/mmcblk0boot0" "$sys/block/mmcblk0boot1" "$tmp/bk" "$tmp/fakebin"
echo 1 >"$sys/block/mmcblk0boot0/force_ro"
echo 1 >"$sys/block/mmcblk0boot1/force_ro"
size0=3145728 # 3 MiB, so dd's 4M block is a short block
sizeb=65536
dump0=$tmp/dump0 dumpb0=$tmp/dumpb0 dumpb1=$tmp/dumpb1
head -c "$size0" /dev/urandom >"$dump0"
head -c "$sizeb" /dev/urandom >"$dumpb0"
head -c "$sizeb" /dev/urandom >"$dumpb1"
reset_devs() {
	head -c "$size0" /dev/urandom >"$dev/mmcblk0"
	head -c "$sizeb" /dev/urandom >"$dev/mmcblk0boot0"
	head -c "$sizeb" /dev/urandom >"$dev/mmcblk0boot1"
	echo 1 >"$sys/block/mmcblk0boot0/force_ro"
	echo 1 >"$sys/block/mmcblk0boot1/force_ro"
}
reset_devs
# The board's session key, as the rescue system reads it from /rescue.key.
bkey=$tmp/board.key
head -c 32 /dev/urandom | sha256sum | { read -r h _; echo "$h"; } >"$bkey"

# A fake rescue listener: the real handler per connection, like init's serve.
cat >"$tmp/listener.py" <<'EOS'
import os, socket, subprocess, sys
init, portfile = sys.argv[1:3]
s = socket.socket()
s.bind(("127.0.0.1", 0))
s.listen(4)
with open(portfile, "w") as f:
    f.write(str(s.getsockname()[1]))
while True:
    c, _ = s.accept()
    p = subprocess.Popen(["sh", init, "--handle"], stdin=c.fileno(), stdout=c.fileno())
    p.wait()
    # Each handler's exit status, one line per connection, before the
    # client sees the end of its reply.
    with open(portfile + ".rc", "a") as f:
        f.write("%d\n" % p.returncode)
    c.close()
EOS
# A client of the rescue protocol: client.py <port> <key file> <line>
# [payload file] [mode]. It sends the payload in authenticated chunks (init's
# header) and prints the reply, or "BADMAC <reply>" when the reply's MAC is
# wrong, or a line that is not a reply as it came. The modes:
#   auth          the protocol as restore.sh speaks it
#   noauth        the bare command line
#   othernonce    the command MAC made with a nonce the board did not send
#   subst=<k>     chunk <k> keeps its MAC but one of its bytes is altered
#   cut=<k>       chunk <k> has its line and MAC but only half its bytes
#   record=<file> also saves the chunk stream it sent to <file>
#   replay=<file> sends the chunk stream saved by record (another session's)
cat >"$tmp/client.py" <<'EOS'
import hashlib, socket, sys, threading
port, keyfile, line = sys.argv[1:4]
payload = sys.argv[4] if len(sys.argv) > 4 else ""
mode, _, arg = (sys.argv[5] if len(sys.argv) > 5 else "auth").partition("=")
CHUNK = 1 << 20
key = open(keyfile).read().strip()
def sha(b):
    return hashlib.sha256(b).hexdigest()
s = socket.create_connection(("127.0.0.1", int(port)), timeout=30)
f = s.makefile("rb")
first = f.readline().decode()
w = first.split()
if len(w) != 2 or w[0] != "nonce":
    sys.stdout.write(first + f.read().decode(errors="replace"))
    sys.exit(0)
nonce = "0" * 64 if mode == "othernonce" else w[1]
mac = sha(f"{key}:{nonce}:{line}".encode())
msg = line if mode == "noauth" else f"auth {mac} {line}"
data = open(payload, "rb").read() if payload else b""
words = line.split()
total = int(words[2]) if len(words) > 2 and words[2].isdigit() else len(data)
stream = []
if mode == "replay":
    stream.append(open(arg, "rb").read())
else:
    off = k = 0
    while off < total and off < len(data):
        part = data[off:off + min(CHUNK, total - off)]
        cm = sha(f"{key}:{nonce}:c:{k + 1}:{k}:{total}:{len(part)}:".encode() + part)
        head = f"chunk {k} {cm}\n".encode()
        if mode == "cut" and k == int(arg):
            stream.append(head + part[:len(part) // 2])
            break
        if mode == "subst" and k == int(arg):
            i = len(part) // 2
            part = part[:i] + bytes([part[i] ^ 0xFF]) + part[i + 1:]
        stream.append(head + part)
        off += len(part)
        k += 1
if mode == "record":
    with open(arg, "wb") as r:
        r.write(b"".join(stream))
# The reply is read while the payload is still being sent: a board that
# refuses a write answers and closes at once, and the reset its close sends
# for the unread payload would discard a reply read only afterwards.
reply = []
def reader():
    try:
        while True:
            b = f.read1(65536)
            if not b:
                break
            reply.append(b)
    except OSError:
        pass
t = threading.Thread(target=reader)
t.start()
try:
    s.sendall(msg.encode() + b"\n")
    for b in stream:
        s.sendall(b)
    s.shutdown(socket.SHUT_WR)
except OSError:
    pass
t.join()
out = []
for l in b"".join(reply).decode(errors="replace").splitlines():
    p = l.split(" ", 2)
    if len(p) == 3 and p[0] == "reply":
        good = p[1] == sha(f"{key}:{w[1]}:b:1:{len(p[2])}:{p[2]}".encode())
        out.append(p[2] if good else "BADMAC " + p[2])
    else:
        out.append(l)
sys.stdout.write("\n".join(out) + "\n")
EOS
# An on-path attacker between restore.sh and the board, without the key:
# proxy.py <port file> <board port> <mode> <state file>. It relays both ways;
# "record" saves the board's last reply line to <state file>; "forge" and
# "replay" alter a byte of every chunk stream that passes and hand the client
# a bare "OK" (forge) or the reply line recorded from an earlier connection
# (replay) in place of the board's reply.
cat >"$tmp/proxy.py" <<'EOS'
import socket, sys, threading
portfile, bport, mode, state = sys.argv[1:5]
s = socket.socket()
s.bind(("127.0.0.1", 0))
s.listen(4)
with open(portfile, "w") as f:
    f.write(str(s.getsockname()[1]))
def up(c, b):
    n = 0
    try:
        while True:
            d = c.recv(65536)
            if not d:
                break
            if mode != "record" and n <= 200000 < n + len(d):
                i = 200000 - n
                d = d[:i] + bytes([d[i] ^ 0xFF]) + d[i + 1:]
            n += len(d)
            b.sendall(d)
        b.shutdown(socket.SHUT_WR)
    except OSError:
        pass
def down(c, b):
    bf = b.makefile("rb")
    try:
        c.sendall(bf.readline())
        r = bf.readline()
        if mode == "record":
            with open(state, "wb") as o:
                o.write(r)
        elif mode == "forge":
            r = b"OK\n"
        elif mode == "replay":
            r = open(state, "rb").read()
        c.sendall(r)
        c.shutdown(socket.SHUT_WR)
    except OSError:
        pass
while True:
    c, _ = s.accept()
    b = socket.create_connection(("127.0.0.1", int(bport)))
    ts = [threading.Thread(target=up, args=(c, b)), threading.Thread(target=down, args=(c, b))]
    for t in ts:
        t.start()
    for t in ts:
        t.join()
    c.close()
    b.close()
EOS
# A client that never lets go: hold.py <port> <out> [<key file> <line>]
# takes the nonce and goes quiet, or with a key and line authenticates, sends
# a chunk line and 1000 bytes of the chunk and goes quiet. It writes the nonce line to <out>
# once connected, then "dropped after N s" when the board closes, or "held"
# when it gave up after 40 s.
cat >"$tmp/hold.py" <<'EOS'
import hashlib, socket, sys, time
port, out = sys.argv[1:3]
s = socket.create_connection(("127.0.0.1", int(port)), timeout=40)
t0 = time.monotonic()
f = s.makefile("rb")
first = f.readline().decode()
if len(sys.argv) > 4:
    key = open(sys.argv[3]).read().strip()
    line = sys.argv[4]
    nonce = first.split()[1]
    mac = hashlib.sha256(f"{key}:{nonce}:{line}".encode()).hexdigest()
    s.sendall(f"auth {mac} {line}\nchunk 0 {'0' * 64}\n".encode() + b"\0" * 1000)
with open(out, "w") as o:
    o.write(first)
    o.flush()
    try:
        f.read()
        o.write("dropped after %d s\n" % (time.monotonic() - t0))
    except OSError:
        o.write("held\n")
EOS
mkdir -p "$tmp/ram"
RESCUE_AUTH_SECS=2 RESCUE_LIFE_SECS=8 RESCUE_DEV_DIR=$dev RESCUE_SYS_DIR=$sys RESCUE_KEY_FILE=$bkey RESCUE_TMP_DIR=$tmp/ram RESCUE_WDOG_STAMP=$tmp/active python3 -I "$tmp/listener.py" "$init" "$tmp/port" 2>"$tmp/listener.err" &
listener_pid=$!
n=0
while [ ! -s "$tmp/port" ] && [ "$n" -lt 50 ]; do sleep 0.1; n=$((n + 1)); done
[ -s "$tmp/port" ] || { echo "FAIL listener did not start"; cat "$tmp/listener.err"; exit 1; }
port=$(<"$tmp/port")
# rq <line> [payload file] [mode] [key file]: one request to the fake rescue.
rq() { python3 -I "$tmp/client.py" "$port" "${4:-$bkey}" "$1" "${2:-}" "${3:-auth}"; }
payload=$tmp/payload

# --- the handler ------------------------------------------------------------
want=$(shabytes "$dev/mmcblk0" 100000)
out=$(rq "hash mmcblk0 100000")
ok "hash prints the SHA-256 of the first bytes" test "$out" = "$want"
before=$(sha "$dev/mmcblk0")
rq "hash mmcblk0 100000" >/dev/null
ok "hash leaves the device unchanged" test "$(sha "$dev/mmcblk0")" = "$before"
out=$(rq "hash mmcblk0 99999999999")
ok "hash past the device size is refused" has "$out" "ERR"

ok "no written marker before the first write" test ! -e "$tmp/ram/rescue.written"
want=$(sha "$dump0")
out=$(rq "write mmcblk0 $size0 $want" "$dump0")
ok "write then OK" test "$out" = OK
ok "an eMMC write leaves the written marker (the idle limit stops applying)" test -s "$tmp/ram/rescue.written"
ok "the written marker is logged" has "$(<"$tmp/listener.err")" "the eMMC is being written: the idle limit no longer applies"
ok "the device holds the stream" test "$(sha "$dev/mmcblk0")" = "$want"
ok "the device keeps its size" test "$(wc -c <"$dev/mmcblk0")" -eq "$size0"

reset_devs
want=$(sha "$dump0")
bad=$tmp/bad
orig_byte=$(od -An -tu1 -j1000 -N1 "$dump0")
# shellcheck disable=SC2059 # the format is an octal escape built on purpose
{ head -c 1000 "$dump0"; printf "\\$(printf '%03o' "$((orig_byte ^ 255))")"; tail -c +1002 "$dump0"; } >"$bad"
if cmp -s "$bad" "$dump0"; then
	echo "board_rescue_test: the corrupted stream equals the original dump" >&2
	exit 1
fi
out=$(rq "write mmcblk0 $size0 $want" "$bad")
ok "a corrupted stream gives MISMATCH" has "$out" "MISMATCH"
ok "the MISMATCH names the hash read back" has "$out" "$(sha "$dev/mmcblk0")"

reset_devs
before=$(sha "$dev/mmcblk0")
head -c 5000 "$dump0" >"$payload"
out=$(rq "write mmcblk0 $size0 $want" "$payload")
ok "a short stream is refused" test "$out" = "ERR write aborted: chunk 0: stream cut short at 5000 of 1048576 bytes"
ok "a short stream writes nothing" test "$(sha "$dev/mmcblk0")" = "$before"

# --- chunk authentication -------------------------------------------------------
# The payload goes in 1 MiB chunks, each under its own MAC; size0 is 3 chunks.
# An on-path attacker who relays the nonce and the command line cannot make
# the board write a byte the key holder did not send.
mib=1048576
logcount() { # logcount <text>: how many lines of the handler's log have it
	local n=0 l
	while IFS= read -r l; do has "$l" "$1" && n=$((n + 1)); done <"$tmp/listener.err"
	echo "$n"
}
# same_range <file a> <file b> <from> <count>: the two files agree there.
same_range() { cmp -s <(tail -c +"$(($3 + 1))" "$1" | head -c "$4") <(tail -c +"$(($3 + 1))" "$2" | head -c "$4"); }
reset_devs
cp "$dev/mmcblk0" "$tmp/mmc.before"
out=$(rq "write mmcblk0 $size0 $want" "$dump0" subst=1)
ok "a substituted chunk is refused" test "$out" = "ERR write aborted: chunk 1: bad MAC"
ok "the chunk before it was written" same_range "$dev/mmcblk0" "$dump0" 0 "$mib"
ok "no byte of the substituted chunk or after it was written" same_range "$dev/mmcblk0" "$tmp/mmc.before" "$mib" "$((size0 - mib))"
ok "the refusal is logged" test "$(logcount "write mmcblk0 aborted: chunk 1: bad MAC")" -eq 1
reset_devs
before=$(sha "$dev/mmcblk0")
out=$(rq "write mmcblk0 $size0 $want" "$dump0" subst=0)
ok "a substituted first chunk writes nothing" test "$out$(sha "$dev/mmcblk0")" = "ERR write aborted: chunk 0: bad MAC$before"
reset_devs
cp "$dev/mmcblk0" "$tmp/mmc.before"
out=$(rq "write mmcblk0 $size0 $want" "$dump0" cut=2)
ok "a chunk cut short is refused" test "$out" = "ERR write aborted: chunk 2: stream cut short at 524288 of 1048576 bytes"
ok "the cut chunk was not written" same_range "$dev/mmcblk0" "$tmp/mmc.before" "$((2 * mib))" "$mib"
reset_devs
cp "$dev/mmcblk0" "$tmp/mmc.before"
head -c "$((2 * mib))" "$dump0" >"$payload"
out=$(rq "write mmcblk0 $size0 $want" "$payload")
ok "a stream that stops at a chunk boundary is refused" test "$out" = "ERR write aborted: chunk 2: no chunk line"
ok "nothing past the stop was written" same_range "$dev/mmcblk0" "$tmp/mmc.before" "$((2 * mib))" "$mib"
reset_devs
out=$(rq "write mmcblk0 $size0 $want" "$dump0" record="$tmp/session1.chunks")
ok "a recorded session writes OK" test "$out" = OK
reset_devs
before=$(sha "$dev/mmcblk0")
out=$(rq "write mmcblk0 $size0 $want" "" replay="$tmp/session1.chunks")
ok "chunks replayed from an earlier session are refused" test "$out" = "ERR write aborted: chunk 0: bad MAC"
ok "the replayed chunks wrote nothing" test "$(sha "$dev/mmcblk0")" = "$before"
ok "no chunk is left in RAM (the written marker only)" test "$(ls -A "$tmp/ram")" = rescue.written
ok "authenticated commands touched the watchdog's activity stamp" test -s "$tmp/active"

wantb=$(sha "$dumpb0")
out=$(rq "write mmcblk0boot0 $sizeb $wantb" "$dumpb0")
ok "a boot partition writes OK" test "$out" = OK
ok "force_ro is restored after the boot write" test "$(<"$sys/block/mmcblk0boot0/force_ro")" = 1
ok "the other boot partition's force_ro is untouched" test "$(<"$sys/block/mmcblk0boot1/force_ro")" = 1

reset_devs
echo "decoy" >"$dev/mmcblk0p1"
echo "decoy" >"$dev/sda"
before=$(sha "$dev/mmcblk0")
echo 0123456789 >"$payload"
for name in sda mmcblk0p1 mmcblk1 ../dev/mmcblk0 mmcblk0boot2 "mmcblk0;x"; do
	out=$(rq "write $name 10 $want" "$payload")
	ok "write to $name is refused" has "$out" "ERR refused"
	out=$(rq "hash $name 10")
	ok "hash of $name is refused" has "$out" "ERR refused"
done
ok "the refused writes changed nothing" test "$(sha "$dev/mmcblk0")" = "$before"
ok "decoys untouched" test "$(<"$dev/sda")" = decoy

# The replay-protected partition is never a target: a stand-in holds
# random bytes, and both verbs are refused with no byte read or written.
head -c 4096 /dev/urandom >"$dev/mmcblk0rpmb"
rpmb_before=$(sha "$dev/mmcblk0rpmb")
rpmb_head=$(shabytes "$dev/mmcblk0rpmb" 10)
boot_before=$(sha "$dev/mmcblk0boot0")$(sha "$dev/mmcblk0boot1")
out=$(rq "hash mmcblk0rpmb 10")
ok "hash mmcblk0rpmb is refused" has "$out" "ERR refused"
ok "hash mmcblk0rpmb returns no digest of its bytes" lacks "$out" "$rpmb_head"
out=$(rq "write mmcblk0rpmb 10 $want" "$payload")
ok "write mmcblk0rpmb is refused" has "$out" "ERR refused"
ok "write mmcblk0rpmb left the stand-in byte-identical" test "$(sha "$dev/mmcblk0rpmb")" = "$rpmb_before"
ok "write mmcblk0rpmb changed no other device" test "$(sha "$dev/mmcblk0")$(sha "$dev/mmcblk0boot0")$(sha "$dev/mmcblk0boot1")" = "$before$boot_before"
rm -f "$dev/mmcblk0rpmb"
out=$(rq "frobnicate")
ok "an unknown command is refused" has "$out" "ERR"
out=$(rq "write mmcblk0 10 nothex")
ok "a bad sha256 is refused" has "$out" "ERR"
out=$(rq "write mmcblk0 abc $want")
ok "a bad byte count is refused" has "$out" "ERR"
out=$(rq "reboot")
ok "reboot answers OK (and does not reboot the test host)" test "$out" = OK

# --- authentication -----------------------------------------------------------
# No host without the session key reaches hash, write or reboot.
reboots() { logcount "reboot (test: not rebooting)"; }
reboots0=$(reboots)
reset_devs
before=$(sha "$dev/mmcblk0")
beforeb=$(sha "$dev/mmcblk0boot0")
head -c 64 /dev/urandom | sha256sum | { read -r h _; echo "$h"; } >"$tmp/wrong.key"
for mode in noauth othernonce wrongkey; do
	kf=$bkey m=$mode
	[ "$mode" != wrongkey ] || { kf=$tmp/wrong.key m=auth; }
	out=$(rq "write mmcblk0 $size0 $(sha "$dump0")" "$dump0" "$m" "$kf")
	ok "$mode: write is refused" test "$out" = "ERR auth refused"
	out=$(rq "write mmcblk0boot0 $sizeb $(sha "$dumpb0")" "$dumpb0" "$m" "$kf")
	ok "$mode: boot partition write is refused" test "$out" = "ERR auth refused"
	out=$(rq "hash mmcblk0 100000" "" "$m" "$kf")
	ok "$mode: hash is refused" test "$out" = "ERR auth refused"
	out=$(rq "reboot" "" "$m" "$kf")
	ok "$mode: reboot is refused" test "$out" = "ERR auth refused"
done
ok "the refused requests wrote nothing" test "$(sha "$dev/mmcblk0")$(sha "$dev/mmcblk0boot0")" = "$before$beforeb"
ok "boot partitions stayed locked" test "$(<"$sys/block/mmcblk0boot0/force_ro")" = 1
ok "the handler logged the refusals" has "$(<"$tmp/listener.err")" "refused"
ok "no refused reboot reached the reboot step" test "$(reboots)" -eq "$reboots0"
mv "$bkey" "$bkey.off"
out=$(rq "hash mmcblk0 100000" "" auth "$bkey.off")
ok "without a session key on the board every command is refused" test "$out" = "ERR no session key"
mv "$bkey.off" "$bkey"
ok "the session key never reaches the handler's log" lacks "$(<"$tmp/listener.err")" "$(<"$bkey")"

# --- deadlines ---------------------------------------------------------------
# There is one listener. A client that takes the nonce and goes quiet is
# dropped after RESCUE_AUTH_SECS (2 s here), and the next client is served;
# an authenticated one that stalls mid-write is dropped after
# RESCUE_LIFE_SECS (8 s here), with the processes of its write.
# hold_then_serve <name> [<key file> <line>]
hold_then_serve() {
	local name=$1 n=0 hp want out
	shift
	rm -f "$tmp/hold.out"
	python3 -I "$tmp/hold.py" "$port" "$tmp/hold.out" "$@" &
	hp=$!
	while [ ! -s "$tmp/hold.out" ] && [ "$n" -lt 100 ]; do sleep 0.1; n=$((n + 1)); done
	want=$(shabytes "$dev/mmcblk0" 100000)
	out=$(rq "hash mmcblk0 100000" 2>&1)
	wait "$hp"
	ok "$name: the board dropped the holding client" has "$(<"$tmp/hold.out")" "dropped after"
	ok "$name: the next client was served" test "$out" = "$want"
}
hold_then_serve "idle client"
ok "idle client: the drop is logged" test "$(logcount "no auth line after 2 s: dropping the connection")" -eq 1
hold_then_serve "stalled write" "$bkey" "write mmcblk0 $size0 $(sha "$dump0")"
ok "stalled write: the drop is logged" test "$(logcount "command still running after 8 s: dropping the connection")" -eq 1
# shellcheck disable=SC2016 # init's text, not this shell's $port
ok "serve runs the handler per accepted connection (nc -e)" has "$(<"$init")" 'nc -l -p "$port" -e /bin/rescue-handle'
ok "the initramfs ships bin/rescue-handle" has "$(<"$root/scripts/board-rescue/build-initramfs.sh")" 'entries["bin/rescue-handle"]'

# --- restore.sh -------------------------------------------------------------
# A zstd that only copies: the fake dumps are plain bytes.
# shellcheck disable=SC2016 # the fake's own variables
# With FAKE_ZSTD_LATER set, mmcblk0's dump reads well once (restore.sh's dump
# check) and as that file from then on: a dump damaged after the check.
printf '%s\n' '#!/bin/sh' 'for a; do f=$a; done' \
	'case ${FAKE_ZSTD_LATER:+$f} in' \
	'*/mmcblk0.img.zst) if [ -e "$FAKE_TMP/zstd.read" ]; then f=$FAKE_ZSTD_LATER; else : >"$FAKE_TMP/zstd.read"; fi ;;' \
	'esac' 'exec cat "$f"' >"$tmp/fakebin/zstd"
# A stub ssh: records the remote command and answers like a board. The
# session-key script runs for real, with the board's /tmp mapped to
# FAKE_TMP; the key it appends to the initramfs is then read back out of the
# cpio (cpio.py) into the file the fake rescue reads, as the kernel would
# unpack it into /rescue.key.
cat >"$tmp/fakebin/ssh" <<'EOS'
#!/usr/bin/env bash
# stub ssh: ssh [-o X]... <target> <command>
while [ "${1:-}" = -o ]; do shift 2; done
shift # the target
log=$FAKE_SSH_LOG
echo "ssh: $*" >>"$log"
case $* in
"sh -s")
	script=$(cat)
	if [ -n "${FAKE_PREFLIGHT:-}" ]; then
		# The preflight runs for real, with the board's /boot and /sys/block
		# mapped to FAKE_PREFLIGHT and its ip and kexec taken from there.
		script=${script//\/boot\//$FAKE_PREFLIGHT/boot/}
		PATH="$FAKE_PREFLIGHT/bin:$PATH" "$FAKE_SH" -c "${script//\/sys\/block\//$FAKE_PREFLIGHT/block/}" || exit 1
		exit 0
	fi
	echo "bytes=${FAKE_BOARD_BYTES}"
	echo "gw=192.0.2.1"
	echo "if=eth9"
	echo "ip=127.0.0.1/8"
	;;
"cat >/tmp/rescue.cpio.gz") cat >"$FAKE_UPLOAD" ;;
"sh -s -- rescue-modules "*)
	# The board's sysfs, module tree and uname -r are fakes (FAKE_BOARD_*), and
	# the script sees only the tools in FAKE_BOARD_BIN.
	script=$(cat)
	env PATH="$FAKE_BOARD_BIN" RESCUE_MOD_SYS="$FAKE_BOARD_SYS" RESCUE_MOD_LIB="$FAKE_BOARD_LIB" \
		RESCUE_MOD_CONFIG="$FAKE_BOARD_CONFIG" RESCUE_MOD_BUILTIN="${FAKE_BOARD_BUILTIN:-}" \
		"$FAKE_SH" -c "${script//\/tmp\//$FAKE_TMP/}" sh rescue-modules "${*##* }" || exit 1
	;;
"sh -s -- rescue-wdog")
	# The watchdog step reads the same fake sysfs and module tree.
	env PATH="$FAKE_BOARD_BIN" RESCUE_MOD_SYS="$FAKE_BOARD_SYS" RESCUE_MOD_LIB="$FAKE_BOARD_LIB" \
		"$FAKE_SH" -s -- rescue-wdog || exit 1
	;;
"sh -s -- rescue-key")
	script=$(cat)
	sh -c "${script//\/tmp\//$FAKE_TMP/}" || exit 1
	rm -rf "$FAKE_TMP/unpacked"
	python3 -I "$FAKE_CPIO_PY" "$FAKE_TMP/rescue-initrd.img" "$FAKE_UPLOAD" "$FAKE_BOARD_KEY" "$FAKE_TMP/unpacked" >&2 || exit 1
	;;
"sha256sum /tmp/rescue.cpio.gz")
	h=$(sha256sum "$FAKE_UPLOAD")
	echo "${h%% *}  /tmp/rescue.cpio.gz"
	;;
kexec\ -l*) ;;
*kexec\ -e*) ;;
true) ;;
*"/proc/cmdline"*) echo "/dev/mmcblk0p2" ;;
*) echo "stub ssh: unexpected command $*" >&2; exit 99 ;;
esac
EOS
chmod +x "$tmp/fakebin/zstd" "$tmp/fakebin/ssh"
# cpio.py <initrd> <uploaded initramfs> <out> [<dir>]: the initrd must be the
# upload, then appended newc archives, each after zero padding to a 4-byte
# boundary; the last holds only rescue.key (mode 0100400) and the trailer.
# Writes the key file's content to <out>. With <dir>: <dir>/LISTING has one
# line "<archive> <octal mode> <size> <name>" per entry, the key archive's
# included, and the files of the other archives are unpacked under <dir>.
cat >"$tmp/cpio.py" <<'EOS'
import os, sys
initrd, orig, out = sys.argv[1:4]
unpack = sys.argv[4] if len(sys.argv) > 4 else None
data = open(initrd, "rb").read()
base = open(orig, "rb").read()
if not data.startswith(base):
    sys.exit("the initrd does not start with the uploaded initramfs")
off = len(base)
archives = []
while off < len(data):
    pad = -off % 4
    if data[off:off + pad] != b"\0" * pad:
        sys.exit("no zero padding to a 4-byte boundary at %d" % off)
    off += pad
    files = []
    while True:
        h = data[off:off + 110]
        if h[:6] != b"070701":
            sys.exit("bad newc magic at %d" % off)
        f = [int(h[6 + 8 * i:14 + 8 * i], 16) for i in range(13)]
        mode, size, ns = f[1], f[6], f[11]
        name = data[off + 110:off + 110 + ns - 1].decode()
        if data[off + 110 + ns - 1] != 0:
            sys.exit("name not NUL-terminated")
        off = (off + 110 + ns + 3) & ~3
        body = data[off:off + size]
        if len(body) != size:
            sys.exit("%s cut short" % name)
        off = (off + size + 3) & ~3
        if name == "TRAILER!!!":
            break
        files.append((name, mode, body))
    archives.append(files)
if off != len(data):
    sys.exit("bytes after the last trailer")
if not archives or [n for n, _, _ in archives[-1]] != ["rescue.key"]:
    sys.exit("the last archive is not rescue.key alone")
_, mode, body = archives[-1][0]
if mode != 0o100400 or len(body.strip()) != 64:
    sys.exit("no rescue.key of mode 0400 with a 64-hex key")
with open(out, "wb") as o:
    o.write(body)
if unpack:
    os.makedirs(unpack)
    with open(os.path.join(unpack, "LISTING"), "w") as lst:
        for i, files in enumerate(archives):
            for name, mode, body in files:
                lst.write("%d %o %d %s\n" % (i, mode, len(body), name))
                if i == len(archives) - 1:
                    continue
                if name.startswith("/") or ".." in name.split("/"):
                    sys.exit("bad name %s" % name)
                p = os.path.join(unpack, name)
                if mode & 0o170000 == 0o040000:
                    os.makedirs(p, exist_ok=True)
                elif mode & 0o170000 == 0o100000:
                    with open(p, "wb") as o:
                        o.write(body)
                else:
                    sys.exit("unexpected entry %s" % name)
EOS
mkdir -p "$tmp/cpio" "$tmp/board-tmp"
printf 'fake initramfs\n' >"$tmp/rescue.cpio.gz"
{
	echo "# fake backup"
	echo "mmcblk0 mmcblk0.img.zst $size0 $(sha "$dump0")"
	echo "mmcblk0boot0 mmcblk0boot0.img.zst $sizeb $(sha "$dumpb0")"
	echo "mmcblk0boot1 mmcblk0boot1.img.zst $sizeb $(sha "$dumpb1")"
} >"$tmp/bk/manifest.txt"
cp "$dump0" "$tmp/bk/mmcblk0.img.zst"
cp "$dumpb0" "$tmp/bk/mmcblk0boot0.img.zst"
cp "$dumpb1" "$tmp/bk/mmcblk0boot1.img.zst"

export FAKE_SSH_LOG=$tmp/ssh.log FAKE_BOARD_BYTES=$size0
export FAKE_TMP=$tmp/board-tmp FAKE_UPLOAD=$tmp/board-tmp/rescue.cpio.gz
export FAKE_CPIO_PY=$tmp/cpio.py FAKE_BOARD_KEY=$bkey
export RESCUE_PORT=$port RESTORE_WAIT=10 RESTORE_SETTLE=0
# The board of the modules step: a fake sysfs (mkboard), a fake module tree
# (mk_modtree) for the release the uname stub reports, and the tools the
# board script may use (mk_boardbin).
mkboard() { # mkboard <dir> <MAC driver> <PHY driver>; a driver is mod:<name> or builtin:<name>
	local s e
	mkdir -p "$1/class/net"
	s=$(cd "$1" && pwd -P)
	e=$s/devices/platform/soc/30be0000.ethernet
	mkdir -p "$e/net/eth9" "$e/mdio_bus/fec-0/fec-0:01"
	ln -s "$e/net/eth9" "$s/class/net/eth9"
	ln -s "$e" "$e/net/eth9/device"
	ln -s "$e/mdio_bus/fec-0/fec-0:01" "$e/net/eth9/phydev"
	link_driver "$s" "$s/devices/platform/soc" "$s/bus/platform/drivers/simple-pm-bus" builtin:simple_pm_bus
	link_driver "$s" "$e" "$s/bus/platform/drivers/fec" "$2"
	link_driver "$s" "$e/mdio_bus/fec-0/fec-0:01" "$s/bus/mdio_bus/drivers/phy" "$3"
	mk_wdog "$1" builtin:imx7ulp_wdt
}
# mk_wdog <dir> <mod:|builtin:><name> [timeout]: watchdog0 of a fake sysfs,
# bound to the driver <name> (the module name too).
mk_wdog() {
	local s w
	mkdir -p "$1/class/watchdog"
	s=$(cd "$1" && pwd -P)
	w=$s/devices/platform/soc/42490000.watchdog
	mkdir -p "$w/watchdog/watchdog0"
	ln -s "$w/watchdog/watchdog0" "$s/class/watchdog/watchdog0"
	ln -s "$w" "$w/watchdog/watchdog0/device"
	echo "${3:-40}" >"$w/watchdog/watchdog0/timeout"
	link_driver "$s" "$w" "$s/bus/platform/drivers/${2#*:}" "$2"
}
link_driver() { # link_driver <sys> <device> <driver dir> <mod:|builtin:><module name>
	mkdir -p "$3" "$1/module/${4#*:}"
	ln -s "$3" "$2/driver"
	ln -s "$1/module/${4#*:}" "$3/module"
	[ "${4%%:*}" != mod ] || echo live >"$1/module/${4#*:}/initstate"
}
fake_rel=6.6.0-fake
mk_modtree() { # mk_modtree <dir> <suffix of fsl-fec's file, "" .gz or .zst>; originals under <dir>/orig
	local k=$1/$fake_rel/kernel/drivers/net
	mkdir -p "$k/ethernet/freescale" "$k/phy" "$1/orig"
	head -c 1001 /dev/urandom >"$1/orig/fsl-fec.ko"
	head -c 2002 /dev/urandom >"$1/orig/phy-helper.ko"
	head -c 3003 /dev/urandom >"$1/orig/motorcomm.ko"
	case $2 in
	.gz) gzip -c "$1/orig/fsl-fec.ko" >"$k/ethernet/freescale/fsl-fec.ko.gz" ;;
	*) cp "$1/orig/fsl-fec.ko" "$k/ethernet/freescale/fsl-fec.ko$2" ;;
	esac
	cp "$1/orig/phy-helper.ko" "$1/orig/motorcomm.ko" "$k/phy/"
	# Two modules no fake board binds: a listed driver and a supplier's.
	mkdir -p "$k/ethernet/freescale/enetc" "$1/$fake_rel/kernel/drivers/clk/imx"
	head -c 4004 /dev/urandom >"$1/orig/nxp-netc-blk-ctrl.ko"
	head -c 5005 /dev/urandom >"$1/orig/clk-imx95-blk-ctl.ko"
	cp "$1/orig/nxp-netc-blk-ctrl.ko" "$k/ethernet/freescale/enetc/"
	cp "$1/orig/clk-imx95-blk-ctl.ko" "$1/$fake_rel/kernel/drivers/clk/imx/"
	{
		echo "kernel/drivers/net/ethernet/freescale/fsl-fec.ko$2:"
		echo "kernel/drivers/net/other.ko:"
		echo "kernel/drivers/net/phy/motorcomm.ko: kernel/drivers/net/phy/phy-helper.ko"
		echo "kernel/drivers/net/phy/phy-helper.ko:"
		echo "kernel/drivers/net/ethernet/freescale/enetc/nxp-netc-blk-ctrl.ko:"
		echo "kernel/drivers/clk/imx/clk-imx95-blk-ctl.ko:"
	} >"$1/$fake_rel/modules.dep"
}
# add_supplier <sys> <consumer device> <supplier device> [<mod:|builtin:><module>]:
# a device link as the kernel shows it (supplier:<name> in the consumer, to a
# devlink device whose supplier link leads to the supplier device).
add_supplier() {
	local l=$1/devices/virtual/devlink/platform:${3##*/}--platform:${2##*/}
	mkdir -p "$3" "$l"
	ln -s "$3" "$l/supplier"
	ln -s "$2" "$l/consumer"
	ln -s "$l" "$2/supplier:platform:${3##*/}"
	[ -z "${4:-}" ] || link_driver "$1" "$3" "$1/bus/platform/drivers/${4#*:}" "$4"
}
# mk_kconfig <file> <SYMBOL=value>...: a kernel config with the four port
# drivers built in but for the symbols given ("SYMBOL=" is "is not set"),
# and a symbol whose name starts with a listed one.
mk_kconfig() {
	local f=$1 kv
	shift
	{
		echo "# Automatically generated file; DO NOT EDIT."
		for kv in NXP_ENETC4=y NXP_NETC_BLK_CTRL=y FSL_ENETC_MDIO=y MOTORCOMM_PHY=y; do
			case " $* " in *" ${kv%%=*}="*) ;; *) echo "CONFIG_$kv" ;; esac
		done
		for kv in "$@"; do
			case $kv in *=) echo "# CONFIG_${kv%=} is not set" ;; *) echo "CONFIG_$kv" ;; esac
		done
		echo "CONFIG_NXP_ENETC4_EXTRA=n"
	} >"$f"
}
mk_boardbin() { # mk_boardbin <dir> [tool...]: uname -r says fake_rel; host links for the rest
	local t
	mkdir -p "$1"
	printf '#!/bin/sh\necho %s\n' "$fake_rel" >"$1/uname"
	chmod +x "$1/uname"
	for t in cat wc rm mkdir sha256sum "${@:2}"; do ln -s "$(command -v "$t")" "$1/$t"; done
}
mkboard "$tmp/bsys-builtin" builtin:fsl_fec builtin:motorcomm
mk_boardbin "$tmp/boardbin"
mk_kconfig "$tmp/kconfig-y"
export FAKE_SH FAKE_BOARD_BIN=$tmp/boardbin FAKE_BOARD_SYS=$tmp/bsys-builtin FAKE_BOARD_LIB=$tmp/blib-none
export FAKE_BOARD_CONFIG=$tmp/kconfig-y FAKE_BOARD_BUILTIN=""
FAKE_SH=$(command -v sh)
skey=$tmp/bk/rescue-session.key
run_restore() { PATH="$tmp/fakebin:$PATH" bash "$restore" "$@" >"$tmp/out" 2>&1; RC=$?; OUT=$(<"$tmp/out"); }

# verify-only against devices that hold the backup
cp "$dump0" "$dev/mmcblk0"
cp "$dumpb0" "$dev/mmcblk0boot0"
cp "$dumpb1" "$dev/mmcblk0boot1"
before=$(sha "$dev/mmcblk0")
: >"$FAKE_SSH_LOG"
run_restore board "$tmp/bk" --verify-only --cpio "$tmp/rescue.cpio.gz"
ok "verify-only on matching devices exits 0" test "$RC" -eq 0
ok "verify-only reports MATCH for all three" test "$(echo "$OUT" | while read -r _ _ c _; do [ "$c" = MATCH ] && echo x; done | wc -l)" -eq 3
ok "verify-only wrote nothing" test "$(sha "$dev/mmcblk0")" = "$before"
log=$(<"$FAKE_SSH_LOG")
ok "kexec loads the board's own kernel with the initramfs and the address" has "$log" "kexec -l /boot/Image --initrd=/tmp/rescue-initrd.img --append='console=ttyLP0,115200 rescue.ip=127.0.0.1/8 rescue.port=$RESCUE_PORT rescue.life=21600 rescue.gw=192.0.2.1 rescue.if=eth9 rescue.netwait=600 rescue.deadline=28800 rescue.idle=1800'"
ok "kexec -e follows stopping xkmsd and a sync" has "$log" "systemctl stop xkmsd; sync; sleep 1; kexec -e"
ok "the initramfs was uploaded intact" test "$(sha "$FAKE_UPLOAD")" = "$(sha "$tmp/rescue.cpio.gz")"
ok "the board's root device is reported" has "$OUT" "board root device: /dev/mmcblk0p2"
ok "the session key step ran on the board before the kexec" has "$log" "ssh: sh -s -- rescue-key"
ok "the initrd carries the board's session key (cpio.py checked it)" test -s "$bkey"
ok "the session key file is deleted once the board is back" test ! -e "$skey"

# --net-wait: bounds checked before any ssh; the kexec carries the value
for v in 10 29 3601 x 030 ""; do
	: >"$FAKE_SSH_LOG"
	run_restore board "$tmp/bk" --verify-only --cpio "$tmp/rescue.cpio.gz" --net-wait "$v"
	ok "restore: --net-wait '$v' is refused" test "$RC" -ne 0
	ok "restore: --net-wait '$v' names the bounds" has "$OUT" "--net-wait must be a number of seconds from 30 to 3600"
	ok "restore: --net-wait '$v' is refused before any ssh" test ! -s "$FAKE_SSH_LOG"
done
: >"$FAKE_SSH_LOG"
run_restore board "$tmp/bk" --verify-only --cpio "$tmp/rescue.cpio.gz" --net-wait 45
ok "restore: --net-wait 45 runs" test "$RC" -eq 0
ok "restore: the kexec carries rescue.netwait=45" has "$(<"$FAKE_SSH_LOG")" "rescue.if=eth9 rescue.netwait=45 rescue.deadline=28800 rescue.idle=1800'"
# --deadline and --idle (the hardware watchdog's deadlines): bounds checked
# before any ssh; the kexec carries both values.
for v in 599 86401 100000 x 0600 -600 ""; do
	: >"$FAKE_SSH_LOG"
	run_restore board "$tmp/bk" --verify-only --cpio "$tmp/rescue.cpio.gz" --deadline "$v"
	ok "restore: --deadline '$v' is refused" test "$RC" -ne 0
	ok "restore: --deadline '$v' names the bounds" has "$OUT" "--deadline must be a number of seconds from 600 to 86400, not '$v'"
	ok "restore: --deadline '$v' is refused before any ssh" test ! -s "$FAKE_SSH_LOG"
done
for v in 299 21601 x 0300 ""; do
	: >"$FAKE_SSH_LOG"
	run_restore board "$tmp/bk" --verify-only --cpio "$tmp/rescue.cpio.gz" --idle "$v"
	ok "restore: --idle '$v' is refused" test "$RC" -ne 0
	ok "restore: --idle '$v' names the bounds" has "$OUT" "--idle must be a number of seconds from 300 to 21600, not '$v'"
	ok "restore: --idle '$v' is refused before any ssh" test ! -s "$FAKE_SSH_LOG"
done
run_restore board "$tmp/bk" --verify-only --cpio "$tmp/rescue.cpio.gz" --deadline
ok "restore: --deadline without a value is refused" has "$OUT" "--deadline needs a value"
# Review P2: the deadline must cover the restore's estimate (the dumps' raw
# bytes at 2 MB/s written and 20 MB/s read back, the network wait, 900 s).
: >"$FAKE_SSH_LOG"
run_restore board "$tmp/bk" --verify-only --cpio "$tmp/rescue.cpio.gz"
ok "restore: the default deadline runs" test "$RC" -eq 0
est=${OUT#*restore: estimate }
est=${est%% s for *}
ok "restore: the estimate is printed ('$est')" test -n "$est" -a -z "${est//[0-9]/}"
ok "restore: a small restore keeps the default deadline 28800" has "$(<"$FAKE_SSH_LOG")" "rescue.deadline=28800 rescue.idle=1800'"
ok "restore: the watchdog line names the estimate" has "$OUT" "rescue.deadline 28800 s (estimate $est s), rescue.idle 1800 s"
: >"$FAKE_SSH_LOG"
run_restore board "$tmp/bk" --verify-only --cpio "$tmp/rescue.cpio.gz" --deadline "$((est - 1))"
ok "restore: --deadline below the estimate is refused" test "$RC" -ne 0
ok "restore: the refusal names the estimate" has "$OUT" "--deadline $((est - 1)) is below the restore's estimate of $est s"
ok "restore: --deadline below the estimate is refused before any ssh" test ! -s "$FAKE_SSH_LOG"
for v in "$est 21600" "86400 300"; do
	read -r dl il <<<"$v"
	: >"$FAKE_SSH_LOG"
	run_restore board "$tmp/bk" --verify-only --cpio "$tmp/rescue.cpio.gz" --deadline "$dl" --idle "$il"
	ok "restore: --deadline $dl --idle $il runs" test "$RC" -eq 0
	ok "restore: the kexec carries rescue.deadline=$dl rescue.idle=$il" has "$(<"$FAKE_SSH_LOG")" "rescue.netwait=600 rescue.deadline=$dl rescue.idle=$il'"
	ok "restore: --deadline $dl --idle $il are reported" has "$OUT" "rescue.deadline $dl s (estimate $est s), rescue.idle $il s"
done
# A large eMMC: the manifest's raw byte counts drive the estimate (checked
# before any ssh). 64 GB: 32000 s written + 3200 s read back + 600 + 900 and
# the boot partitions' few seconds raise the default deadline; 200 GB is past
# the 86400 s bound and refused.
big_manifest() { # big_manifest <dir> <raw bytes of mmcblk0>
	local d f b s
	rm -rf "$1"
	cp -R "$tmp/bk" "$1"
	while read -r d f b s; do
		[ "$d" != mmcblk0 ] || b=$2
		echo "$d $f $b $s"
	done <"$tmp/bk/manifest.txt" >"$1/manifest.txt"
}
big_manifest "$tmp/bk64" 64000000000
: >"$FAKE_SSH_LOG"
run_restore board "$tmp/bk64" --verify-only --cpio "$tmp/rescue.cpio.gz"
est64=${OUT#*restore: estimate }
est64=${est64%% s for *}
ok "restore: 64 GB: the estimate covers the write and read-back ($est64)" test "$est64" -ge 36700 -a "$est64" -le 36800
ok "restore: 64 GB: the default deadline is raised to the estimate" has "$OUT" "restore: estimate $est64 s for "
ok "restore: 64 GB: rescue.deadline is the estimate" has "$OUT" "; rescue.deadline $est64 s"
run_restore board "$tmp/bk64" --verify-only --cpio "$tmp/rescue.cpio.gz" --deadline 28800
ok "restore: 64 GB: --deadline 28800 is refused" has "$OUT" "--deadline 28800 is below the restore's estimate of $est64 s"
big_manifest "$tmp/bk200" 200000000000
: >"$FAKE_SSH_LOG"
run_restore board "$tmp/bk200" --verify-only --cpio "$tmp/rescue.cpio.gz"
ok "restore: 200 GB is refused" test "$RC" -ne 0
ok "restore: 200 GB: the refusal names the 86400 s bound" has "$OUT" "exceeds the watchdog's 86400 s deadline bound"
ok "restore: 200 GB is refused before any ssh" test ! -s "$FAKE_SSH_LOG"
big_manifest "$tmp/bkbad" 1234567890123456
run_restore board "$tmp/bkbad" --verify-only --cpio "$tmp/rescue.cpio.gz"
ok "restore: a 16-digit byte count is refused" has "$OUT" "manifest: bad byte count for mmcblk0"
rm -rf "$tmp/bk64" "$tmp/bk200" "$tmp/bkbad"
# A port wait longer than the network wait plus 120 s leaves no wait: the
# message says 0 s, never a negative number. Port 1 has no listener and
# sleep is a no-op stub, so the 200 tries take no time.
mkdir -p "$tmp/nosleep"
printf '#!/bin/sh\nexit 0\n' >"$tmp/nosleep/sleep"
chmod +x "$tmp/nosleep/sleep"
: >"$FAKE_SSH_LOG"
PATH="$tmp/nosleep:$tmp/fakebin:$PATH" RESCUE_PORT=1 RESTORE_WAIT=200 bash "$restore" board "$tmp/bk" --verify-only \
	--cpio "$tmp/rescue.cpio.gz" --net-wait 30 >"$tmp/out" 2>&1
RC=$?
OUT=$(<"$tmp/out")
ok "restore: a port wait past the network wait fails" test "$RC" -ne 0
ok "restore: the remaining wait is clamped to 0 s" has "$OUT" "wait 0 s more before ssh-ing back"
ok "restore: the remaining wait is never negative" lacks "$OUT" "wait -"
# The failed run keeps its session key file ($skey, set above) for a retry:
# remove it so the runs below start without one.
rm -f "$skey"

# The preflight's script runs for real on an ip that prints more after the
# first line than a pipe holds: the first line is the answer, and ip is not cut
# off in its output (it notes in ip.done each run that wrote all of it).
pf=$tmp/preflight
mkdir -p "$pf/boot" "$pf/block/mmcblk0" "$pf/bin"
: >"$pf/boot/Image"
echo $((size0 / 512)) >"$pf/block/mmcblk0/size"
printf '#!/bin/sh\n' >"$pf/bin/kexec"
for ((i = 0; i < 4000; i++)); do
	echo "default via 198.51.100.$((i % 250 + 1)) dev later0 inet 198.51.100.9/24"
done >"$pf/later"
cat >"$pf/bin/ip" <<'EOS'
#!/bin/sh
case "$*" in
"-4 route show default") echo "default via 192.0.2.1 dev eth9 proto static" ;;
"-4 -o addr show dev eth9") echo "2: eth9    inet 127.0.0.1/8 scope host eth9" ;;
*) exit 1 ;;
esac
cat "$FAKE_PREFLIGHT/later" && echo "$3" >>"$FAKE_PREFLIGHT/ip.done"
EOS
chmod +x "$pf/bin/kexec" "$pf/bin/ip"
: >"$FAKE_SSH_LOG"
FAKE_PREFLIGHT=$pf run_restore board "$tmp/bk" --verify-only --cpio "$tmp/rescue.cpio.gz"
ok "preflight: a run with a long ip output exits 0" test "$RC" -eq 0
ok "preflight: at least 200 kB follow the first line" test "$(wc -c <"$pf/later")" -ge 200000
ok "preflight: the first route and the first address are used" has "$(<"$FAKE_SSH_LOG")" "rescue.ip=127.0.0.1/8 rescue.port=$RESCUE_PORT rescue.life=21600 rescue.gw=192.0.2.1 rescue.if=eth9 "
ok "preflight: ip wrote its whole route output" has "$(cat "$pf/ip.done" 2>/dev/null)" "show"
ok "preflight: ip wrote its whole address output" has "$(cat "$pf/ip.done" 2>/dev/null)" "addr"

# The modules step (board finding F5): the board script runs for real against
# a fake sysfs and module tree. modrun <sys> <lib> <bin>: a verify-only run.
modrun() {
	: >"$FAKE_SSH_LOG"
	rm -rf "$FAKE_TMP/unpacked"
	FAKE_BOARD_SYS=$1 FAKE_BOARD_LIB=$2 FAKE_BOARD_BIN=$3
	run_restore board "$tmp/bk" --verify-only --cpio "$tmp/rescue.cpio.gz"
	FAKE_BOARD_SYS=$tmp/bsys-builtin FAKE_BOARD_LIB=$tmp/blib-none FAKE_BOARD_BIN=$tmp/boardbin
}
mods=lib/modules/rescue
# (a) the MAC's driver and the PHY's driver are modules, the PHY's needs a third
mkboard "$tmp/bsys-mod" mod:fsl_fec mod:motorcomm
mk_modtree "$tmp/blib-mod" ""
modrun "$tmp/bsys-mod" "$tmp/blib-mod" "$tmp/boardbin"
ok "modules: a run with module drivers exits 0" test "$RC" -eq 0
ok "modules: the step ran on the board for the kexec's interface" has "$(<"$FAKE_SSH_LOG")" "ssh: sh -s -- rescue-modules eth9"
for m in fsl-fec phy-helper motorcomm; do
	ok "modules: restore prints $m and its digest" has "$OUT" "restore: module $m $(sha "$tmp/blib-mod/orig/$m.ko")"
done
ok "modules: restore prints the count" has "$OUT" "restore: 3 driver module(s) for eth9 carried to the rescue system"
ok "modules: the built-in bus driver is not carried" lacks "$OUT" "simple"
ok "modules: the order file lists dependencies first" test "$(cat "$FAKE_TMP/unpacked/$mods/order" 2>/dev/null)" = "01-fsl-fec.ko
02-phy-helper.ko
03-motorcomm.ko"
ok "modules: fsl-fec is carried byte for byte" cmp -s "$FAKE_TMP/unpacked/$mods/01-fsl-fec.ko" "$tmp/blib-mod/orig/fsl-fec.ko"
ok "modules: phy-helper is carried byte for byte" cmp -s "$FAKE_TMP/unpacked/$mods/02-phy-helper.ko" "$tmp/blib-mod/orig/phy-helper.ko"
ok "modules: motorcomm is carried byte for byte" cmp -s "$FAKE_TMP/unpacked/$mods/03-motorcomm.ko" "$tmp/blib-mod/orig/motorcomm.ko"
listing=$(cat "$FAKE_TMP/unpacked/LISTING" 2>/dev/null)
ok "modules: the module archive holds the lib directories" has "$listing" "0 40755 0 lib
0 40755 0 lib/modules
0 40755 0 $mods
"
ok "modules: a module file has mode 0400" has "$listing" "0 100400 1001 $mods/01-fsl-fec.ko"
ok "modules: the key archive follows the module archive" test "${listing##*$'\n'}" = "1 100400 65 rescue.key"
ok "modules: the session key still reads back" test -s "$bkey"
# (b) every driver built in: nothing appended, the initrd is as before
modrun "$tmp/bsys-builtin" "$tmp/blib-none" "$tmp/boardbin"
ok "modules: built-in drivers exit 0" test "$RC" -eq 0
ok "modules: built-in drivers carry no module" has "$OUT" "restore: 0 driver module(s) for eth9"
ok "modules: built-in drivers: the initrd is the upload and the key archive only" test "$(cat "$FAKE_TMP/unpacked/LISTING" 2>/dev/null)" = "0 100400 65 rescue.key"
# (c) a needed module and no module tree for the running kernel
modrun "$tmp/bsys-mod" "$tmp/blib-none" "$tmp/boardbin"
ok "modules: no module tree stops restore" test "$RC" -ne 0
ok "modules: no module tree is named" has "$OUT" "board modules: the drivers of eth9 need modules (fsl_fec motorcomm) and there is no $tmp/blib-none/$fake_rel/modules.dep"
ok "modules: no module tree stops before kexec -l" lacks "$(<"$FAKE_SSH_LOG")" "kexec -l"
ok "modules: no module tree stops before the session key" lacks "$(<"$FAKE_SSH_LOG")" "rescue-key"
# (d) a .ko.zst and no zstd on the board
mk_modtree "$tmp/blib-zst" .zst
modrun "$tmp/bsys-mod" "$tmp/blib-zst" "$tmp/boardbin"
ok "modules: a .ko.zst without zstd stops restore" test "$RC" -ne 0
ok "modules: the missing decompressor is named" has "$OUT" "and the board has no zstd to decompress it"
ok "modules: a .ko.zst without zstd stops before kexec -l" lacks "$(<"$FAKE_SSH_LOG")" "kexec -l"
# a .ko.gz with gzip on the board is carried decompressed
mk_modtree "$tmp/blib-gz" .gz
mk_boardbin "$tmp/boardbin-gz" gzip
modrun "$tmp/bsys-mod" "$tmp/blib-gz" "$tmp/boardbin-gz"
ok "modules: a .ko.gz with gzip exits 0" test "$RC" -eq 0
ok "modules: a .ko.gz is carried decompressed" cmp -s "$FAKE_TMP/unpacked/$mods/01-fsl-fec.ko" "$tmp/blib-gz/orig/fsl-fec.ko"
# an interface the running system does not have
mkdir -p "$tmp/bsys-noif/class/net"
mk_wdog "$tmp/bsys-noif" builtin:imx7ulp_wdt
modrun "$tmp/bsys-noif" "$tmp/blib-mod" "$tmp/boardbin"
ok "modules: an unknown interface stops restore" has "$OUT" "board modules: no network interface eth9 on the running system"
ok "modules: an unknown interface stops before kexec -l" lacks "$(<"$FAKE_SSH_LOG")" "kexec -l"
# The archive's first step (cat of the uploaded initramfs) fails while the
# later steps succeed: restore still stops, naming the archive.
mk_boardbin "$tmp/boardbin-catfail"
rm -f "$tmp/boardbin-catfail/cat"
# shellcheck disable=SC2016 # $1 and $@ belong to the stub
printf '#!/bin/sh\ncase ${1:-} in *rescue.cpio.gz) exit 1 ;; esac\nexec %s "$@"\n' "$(command -v cat)" >"$tmp/boardbin-catfail/cat"
chmod +x "$tmp/boardbin-catfail/cat"
modrun "$tmp/bsys-mod" "$tmp/blib-mod" "$tmp/boardbin-catfail"
ok "modules: a failed first archive step stops restore" test "$RC" -ne 0
ok "modules: a failed first archive step is named" has "$OUT" "a step of the modules archive failed"
ok "modules: a failed first archive step stops before kexec -l" lacks "$(<"$FAKE_SSH_LOG")" "kexec -l"

# The watchdog step (row 382, no-strand hardening): the board script runs for
# real against a fake sysfs; only a watchdog0 whose driver is built in lets
# the kexec go ahead. wd_refused <case> <message>: the run stopped before the
# upload with the message.
wd_refused() {
	ok "watchdog: $1 stops restore" test "$RC" -ne 0
	ok "watchdog: $1 is named" has "$OUT" "restore: board watchdog: $2"
	ok "watchdog: $1 says why" has "$OUT" "the rescue system could not reset a hung board; refusing the kexec"
	ok "watchdog: $1 stops before the upload" lacks "$(<"$FAKE_SSH_LOG")" "cat >/tmp/rescue.cpio.gz"
	ok "watchdog: $1 stops before kexec -l" lacks "$(<"$FAKE_SSH_LOG")" "kexec -l"
}
modrun "$tmp/bsys-builtin" "$tmp/blib-none" "$tmp/boardbin"
ok "watchdog: a built-in driver (module link, no initstate) passes" test "$RC" -eq 0
ok "watchdog: the step ran on the board" has "$(<"$FAKE_SSH_LOG")" "ssh: sh -s -- rescue-wdog
ssh: cat >/tmp/rescue.cpio.gz"
ok "watchdog: the driver and timeout are reported" has "$OUT" "restore: watchdog0 imx7ulp_wdt built in, 40 s timeout; rescue.deadline 28800 s (estimate 1503 s), rescue.idle 1800 s"
# (a) no module link under the driver: built in
mkboard "$tmp/bsys-wd-nolink" builtin:fsl_fec builtin:motorcomm
rm "$tmp/bsys-wd-nolink/bus/platform/drivers/imx7ulp_wdt/module"
modrun "$tmp/bsys-wd-nolink" "$tmp/blib-none" "$tmp/boardbin"
ok "watchdog: a driver without a module link passes" test "$RC" -eq 0
# (b) no watchdog0
mkboard "$tmp/bsys-wd-none" builtin:fsl_fec builtin:motorcomm
rm "$tmp/bsys-wd-none/class/watchdog/watchdog0"
modrun "$tmp/bsys-wd-none" "$tmp/blib-none" "$tmp/boardbin"
wd_refused "no watchdog0" "no hardware watchdog: $tmp/bsys-wd-none/class/watchdog/watchdog0 is missing"
# (c) watchdog0 without a driver
mkboard "$tmp/bsys-wd-nodrv" builtin:fsl_fec builtin:motorcomm
rm "$tmp/bsys-wd-nodrv/devices/platform/soc/42490000.watchdog/driver"
modrun "$tmp/bsys-wd-nodrv" "$tmp/blib-none" "$tmp/boardbin"
wd_refused "no driver" "watchdog0 has no driver: $tmp/bsys-wd-nodrv/class/watchdog/watchdog0/device/driver is missing"
# (d) the driver is a loadable module
mkboard "$tmp/bsys-wd-mod" builtin:fsl_fec builtin:motorcomm
echo live >"$tmp/bsys-wd-mod/module/imx7ulp_wdt/initstate"
modrun "$tmp/bsys-wd-mod" "$tmp/blib-none" "$tmp/boardbin"
wd_refused "a modular driver" "watchdog0's driver imx7ulp_wdt is the loadable module imx7ulp_wdt, not built into the kernel"
# (e) a module link that does not resolve: modules.builtin decides
mkboard "$tmp/bsys-wd-dangle" builtin:fsl_fec builtin:motorcomm
rm -r "$tmp/bsys-wd-dangle/module/imx7ulp_wdt"
mkdir -p "$tmp/blib-wd-yes/$fake_rel" "$tmp/blib-wd-no/$fake_rel"
printf '%s\n' kernel/drivers/watchdog/imx2_wdt.ko kernel/drivers/watchdog/imx7ulp_wdt.ko >"$tmp/blib-wd-yes/$fake_rel/modules.builtin"
printf '%s\n' kernel/drivers/watchdog/imx2_wdt.ko kernel/drivers/watchdog/imx7ulp_wdtx.ko >"$tmp/blib-wd-no/$fake_rel/modules.builtin"
modrun "$tmp/bsys-wd-dangle" "$tmp/blib-wd-yes" "$tmp/boardbin"
ok "watchdog: a driver listed in modules.builtin passes" test "$RC" -eq 0
# (f) review P3: a driver name with glob characters ("imx*", "imx?_wdt",
# "imx[27]_wdt" would each match imx2_wdt as a pattern) is refused, not
# matched against modules.builtin.
for gname in 'imx*' 'imx?_wdt' 'imx[27]_wdt'; do
	mkboard "$tmp/bsys-wd-glob" builtin:fsl_fec builtin:motorcomm
	gs=$(cd "$tmp/bsys-wd-glob" && pwd -P)
	mv "$gs/bus/platform/drivers/imx7ulp_wdt" "$gs/bus/platform/drivers/$gname"
	rm "$gs/devices/platform/soc/42490000.watchdog/driver"
	ln -s "$gs/bus/platform/drivers/$gname" "$gs/devices/platform/soc/42490000.watchdog/driver"
	rm -r "$gs/module/imx7ulp_wdt"
	modrun "$tmp/bsys-wd-glob" "$tmp/blib-wd-yes" "$tmp/boardbin"
	wd_refused "driver name '$gname'" "watchdog0's driver name is not a plain driver name"
	rm -rf "$tmp/bsys-wd-glob"
done
modrun "$tmp/bsys-wd-dangle" "$tmp/blib-wd-no" "$tmp/boardbin"
wd_refused "a driver modules.builtin does not list" "watchdog0's driver imx7ulp_wdt: its module link does not resolve and $tmp/blib-wd-no/$fake_rel/modules.builtin does not list it"
modrun "$tmp/bsys-wd-dangle" "$tmp/blib-none" "$tmp/boardbin"
wd_refused "no modules.builtin" "watchdog0's driver imx7ulp_wdt: its module link does not resolve and there is no $tmp/blib-none/$fake_rel/modules.builtin"
# The drivers of net-drivers.txt against the running kernel's config
# (FAKE_BOARD_CONFIG), modules.builtin (FAKE_BOARD_BUILTIN) and modules.dep.
# cfgrun <config> <sys> <lib> <bin>: modrun with that config.
cfgrun() {
	FAKE_BOARD_CONFIG=$1
	modrun "$2" "$3" "$4"
	FAKE_BOARD_CONFIG=$tmp/kconfig-y
}
# (e) all four built in: the default config of the runs above
modrun "$tmp/bsys-builtin" "$tmp/blib-none" "$tmp/boardbin"
ok "drivers: every listed driver built in exits 0" test "$RC" -eq 0
ok "drivers: every listed driver built in is reported" test "$(echo "$OUT" | while IFS= read -r l; do case $l in "restore: driver CONFIG_"*"=y built in") echo x ;; esac; done | wc -l)" -eq 4
# (f) a listed driver =m that nothing has bound is carried
mk_kconfig "$tmp/kconfig-blk-m" NXP_NETC_BLK_CTRL=m
cfgrun "$tmp/kconfig-blk-m" "$tmp/bsys-mod" "$tmp/blib-mod" "$tmp/boardbin"
ok "drivers: an =m listed driver exits 0" test "$RC" -eq 0
ok "drivers: an =m listed driver is reported" has "$OUT" "restore: driver CONFIG_NXP_NETC_BLK_CTRL=m module nxp_netc_blk_ctrl"
ok "drivers: an =m listed driver is carried with the bound ones" has "$OUT" "restore: 4 driver module(s) for eth9 carried"
ok "drivers: an =m listed driver is carried byte for byte" cmp -s "$FAKE_TMP/unpacked/$mods/02-nxp-netc-blk-ctrl.ko" "$tmp/blib-mod/orig/nxp-netc-blk-ctrl.ko"
ok "drivers: an =m listed driver is in the order file" has "$(cat "$FAKE_TMP/unpacked/$mods/order" 2>/dev/null)" "02-nxp-netc-blk-ctrl.ko"
# (g) a listed driver the kernel lacks, and one =m without its module file
mk_kconfig "$tmp/kconfig-nophy" MOTORCOMM_PHY=
cfgrun "$tmp/kconfig-nophy" "$tmp/bsys-builtin" "$tmp/blib-mod" "$tmp/boardbin"
ok "drivers: a symbol not set stops restore" test "$RC" -ne 0
ok "drivers: a symbol not set is named" has "$OUT" "board modules: the running kernel lacks CONFIG_MOTORCOMM_PHY (not set in $tmp/kconfig-nophy): the rescue system would have no motorcomm driver"
ok "drivers: a symbol not set stops before kexec -l" lacks "$(<"$FAKE_SSH_LOG")" "kexec -l"
ok "drivers: a symbol not set stops before the session key" lacks "$(<"$FAKE_SSH_LOG")" "rescue-key"
mk_kconfig "$tmp/kconfig-mdio-n" FSL_ENETC_MDIO=n
cfgrun "$tmp/kconfig-mdio-n" "$tmp/bsys-builtin" "$tmp/blib-mod" "$tmp/boardbin"
ok "drivers: a symbol =n is named" has "$OUT" "the running kernel lacks CONFIG_FSL_ENETC_MDIO (n in"
ok "drivers: a symbol =n stops before kexec -l" lacks "$(<"$FAKE_SSH_LOG")" "kexec -l"
mk_kconfig "$tmp/kconfig-mdio-m" FSL_ENETC_MDIO=m
cfgrun "$tmp/kconfig-mdio-m" "$tmp/bsys-builtin" "$tmp/blib-mod" "$tmp/boardbin"
ok "drivers: an =m driver without its module stops restore" has "$OUT" "board modules: module fsl_enetc_mdio drives eth9 but is not in $tmp/blib-mod/$fake_rel/modules.dep"
ok "drivers: an =m driver without its module stops before kexec -l" lacks "$(<"$FAKE_SSH_LOG")" "kexec -l"
# a gzip config (as /proc/config.gz is) with and without gzip on the board
gzip -c "$tmp/kconfig-nophy" >"$tmp/kconfig-nophy.gz"
cfgrun "$tmp/kconfig-nophy.gz" "$tmp/bsys-builtin" "$tmp/blib-mod" "$tmp/boardbin-gz"
ok "drivers: a gzip config is read" has "$OUT" "the running kernel lacks CONFIG_MOTORCOMM_PHY (not set in $tmp/kconfig-nophy.gz)"
gzip -c "$tmp/kconfig-y" >"$tmp/kconfig-y.gz"
cfgrun "$tmp/kconfig-y.gz" "$tmp/bsys-builtin" "$tmp/blib-mod" "$tmp/boardbin-gz"
ok "drivers: a gzip config with every driver exits 0" test "$RC" -eq 0
cfgrun "$tmp/kconfig-y.gz" "$tmp/bsys-builtin" "$tmp/blib-mod" "$tmp/boardbin"
ok "drivers: a gzip config without gzip stops restore" has "$OUT" "is $tmp/kconfig-y.gz and the board has no gzip to read it"
ok "drivers: a gzip config without gzip stops before kexec -l" lacks "$(<"$FAKE_SSH_LOG")" "kexec -l"
# no config: modules.builtin, then modules.dep, decide; neither readable refuses
mkdir -p "$tmp/builtin"
for m in nxp-enetc4 nxp-netc-blk-ctrl fsl-enetc-mdio motorcomm; do
	echo "kernel/drivers/net/x/$m.ko"
done >"$tmp/builtin/all"
without_line "$tmp/builtin/all" kernel/drivers/net/x/nxp-netc-blk-ctrl.ko >"$tmp/builtin/no-blk"
FAKE_BOARD_BUILTIN=$tmp/builtin/all
cfgrun "$tmp/no-config" "$tmp/bsys-builtin" "$tmp/blib-mod" "$tmp/boardbin"
ok "drivers: no config, all in modules.builtin exits 0" test "$RC" -eq 0
ok "drivers: no config, modules.builtin is named" has "$OUT" "restore: driver CONFIG_MOTORCOMM_PHY motorcomm built in ($tmp/builtin/all)"
FAKE_BOARD_BUILTIN=$tmp/builtin/no-blk
cfgrun "$tmp/no-config" "$tmp/bsys-builtin" "$tmp/blib-mod" "$tmp/boardbin"
ok "drivers: no config, a driver in modules.dep is carried" has "$OUT" "restore: driver CONFIG_NXP_NETC_BLK_CTRL nxp_netc_blk_ctrl module ($tmp/blib-mod/$fake_rel/modules.dep)"
ok "drivers: no config, the modules.dep driver is the one module" has "$OUT" "restore: 1 driver module(s) for eth9 carried"
cfgrun "$tmp/no-config" "$tmp/bsys-builtin" "$tmp/blib-none" "$tmp/boardbin"
ok "drivers: no config, a driver in neither file stops restore" has "$OUT" "the running kernel lacks CONFIG_NXP_NETC_BLK_CTRL: no $tmp/no-config, and nxp_netc_blk_ctrl is in neither"
ok "drivers: no config, a driver in neither file stops before kexec -l" lacks "$(<"$FAKE_SSH_LOG")" "kexec -l"
FAKE_BOARD_BUILTIN=$tmp/builtin/none
cfgrun "$tmp/no-config" "$tmp/bsys-builtin" "$tmp/blib-mod" "$tmp/boardbin"
ok "drivers: no config and no modules.builtin stops restore" has "$OUT" "neither the running kernel's config ($tmp/no-config) nor $tmp/builtin/none is readable"
ok "drivers: no config and no modules.builtin stops before kexec -l" lacks "$(<"$FAKE_SSH_LOG")" "kexec -l"
FAKE_BOARD_BUILTIN=""
# (h) a module only a supplier of the MAC needs (a clock provider through a
# device link) is carried; a supplier link back to the MAC ends the walk.
mkboard "$tmp/bsys-sup" builtin:fsl_fec builtin:motorcomm
bs=$(cd "$tmp/bsys-sup" && pwd -P)
add_supplier "$bs" "$bs/devices/platform/soc/30be0000.ethernet" "$bs/devices/platform/soc/4c010000.clock-controller" mod:clk_imx95_blk_ctl
add_supplier "$bs" "$bs/devices/platform/soc/4c010000.clock-controller" "$bs/devices/platform/soc/30be0000.ethernet"
modrun "$tmp/bsys-sup" "$tmp/blib-mod" "$tmp/boardbin"
ok "suppliers: a supplier's module exits 0" test "$RC" -eq 0
ok "suppliers: a supplier's module is the one module" has "$OUT" "restore: 1 driver module(s) for eth9 carried"
ok "suppliers: a supplier's module is printed" has "$OUT" "restore: module clk-imx95-blk-ctl $(sha "$tmp/blib-mod/orig/clk-imx95-blk-ctl.ko")"
ok "suppliers: a supplier's module is carried byte for byte" cmp -s "$FAKE_TMP/unpacked/$mods/01-clk-imx95-blk-ctl.ko" "$tmp/blib-mod/orig/clk-imx95-blk-ctl.ko"
# (i) an interface without a phydev link
mkboard "$tmp/bsys-nophy" builtin:fsl_fec builtin:motorcomm
rm "$tmp/bsys-nophy/devices/platform/soc/30be0000.ethernet/net/eth9/phydev"
modrun "$tmp/bsys-nophy" "$tmp/blib-mod" "$tmp/boardbin"
ok "phydev: an interface without a PHY stops restore" test "$RC" -ne 0
ok "phydev: an interface without a PHY is named" has "$OUT" "board modules: eth9 has no phydev link on the running system"
ok "phydev: an interface without a PHY stops before kexec -l" lacks "$(<"$FAKE_SSH_LOG")" "kexec -l"

# verify-only against devices that differ
reset_devs
run_restore board "$tmp/bk" --verify-only --cpio "$tmp/rescue.cpio.gz"
ok "verify-only on differing devices exits nonzero" test "$RC" -ne 0
ok "verify-only names the difference" has "$OUT" "mmcblk0 DIFFERS"

# the write flow
reset_devs
: >"$FAKE_SSH_LOG"
run_restore board "$tmp/bk" --cpio "$tmp/rescue.cpio.gz"
ok "write flow exits 0" test "$RC" -eq 0
ok "mmcblk0 holds the backup" test "$(sha "$dev/mmcblk0")" = "$(sha "$dump0")"
ok "mmcblk0boot0 holds the backup" test "$(sha "$dev/mmcblk0boot0")" = "$(sha "$dumpb0")"
ok "mmcblk0boot1 holds the backup" test "$(sha "$dev/mmcblk0boot1")" = "$(sha "$dumpb1")"
ok "each write reported OK" test "$(echo "$OUT" | while read -r _ _ c _; do [ "$c" = OK ] && echo x; done | wc -l)" -eq 3
ok "boot partitions are read-only again" test "$(<"$sys/block/mmcblk0boot0/force_ro")$(<"$sys/block/mmcblk0boot1/force_ro")" = 11
ok "the output carries no key material" lacks "$OUT" "BEGIN"

# a dump corrupted after restore.sh's own check is caught by the read-back
# (board_rescue_limits_test.sh has the check itself)
reset_devs
rm -f "$FAKE_TMP/zstd.read"
FAKE_ZSTD_LATER=$bad run_restore board "$tmp/bk" --cpio "$tmp/rescue.cpio.gz"
ok "a corrupted dump fails the restore" test "$RC" -ne 0
ok "the failure says MISMATCH" has "$OUT" "MISMATCH"
ok "the failure keeps the session key for a retry" test "$(<"$skey")" = "$(<"$bkey")"
ok "the session key file is mode 0600" test "$(stat -c %a "$skey")" = 600
k=$(<"$bkey")
ok "the session key is not in the output" lacks "$OUT" "$k"
ok "the session key is not on any ssh command line" lacks "$(<"$FAKE_SSH_LOG")" "$k"
ok "the session key is not in the rescue's log" lacks "$(<"$tmp/listener.err")" "$k"

# a retry with another session's key is refused and writes nothing
reset_devs
before=$(sha "$dev/mmcblk0")
cp "$skey" "$tmp/skey.good"
cp "$tmp/wrong.key" "$skey"
badmac0=$(logcount "bad MAC: refused")
run_restore board "$tmp/bk" --no-kexec --ip 127.0.0.1/8
ok "a stale session key fails the retry" test "$RC" -ne 0
ok "the board refused the stale key" test "$(logcount "bad MAC: refused")" -gt "$badmac0"
ok "the stale-key retry wrote nothing" test "$(sha "$dev/mmcblk0")" = "$before"
rm -f "$skey"
run_restore board "$tmp/bk" --no-kexec --ip 127.0.0.1/8
ok "a retry without the session key file is refused" has "$OUT" "no session key"
cp "$tmp/skey.good" "$skey"

# a retry against a board already in the rescue system
reset_devs
: >"$FAKE_SSH_LOG"
run_restore board "$tmp/bk" --no-kexec --ip 127.0.0.1/8
ok "--no-kexec restores without kexec" test "$RC" -eq 0
ok "--no-kexec says the retry has only what is left of rescue.deadline" has "$OUT" "this retry has only what is left of it"
ok "--no-kexec deletes the session key at the end" test ! -e "$skey"
ok "--no-kexec ran no kexec" lacks "$(<"$FAKE_SSH_LOG")" kexec
ok "--no-kexec result verifies" test "$(sha "$dev/mmcblk0")" = "$(sha "$dump0")"

# an on-path attacker between restore.sh and the board (proxy.py), without
# the key: it alters a chunk and hands restore.sh an OK of its own
# with_proxy <mode> <restore arguments...>: run_restore through proxy.py.
with_proxy() {
	local mode=$1 n=0
	shift
	rm -f "$tmp/pport"
	python3 -I "$tmp/proxy.py" "$tmp/pport" "$port" "$mode" "$tmp/proxy.state" 2>>"$tmp/proxy.err" &
	proxy_pid=$!
	while [ ! -s "$tmp/pport" ] && [ "$n" -lt 50 ]; do sleep 0.1; n=$((n + 1)); done
	RESCUE_PORT=$(<"$tmp/pport") run_restore "$@"
	kill "$proxy_pid" 2>/dev/null
	wait "$proxy_pid" 2>/dev/null
	proxy_pid=""
}
cp "$tmp/skey.good" "$skey"
reset_devs
with_proxy record board "$tmp/bk" --no-kexec --ip 127.0.0.1/8
ok "a restore through a relaying proxy verifies" test "$RC" -eq 0
ok "the proxy holds an authenticated OK of that session" has "$(<"$tmp/proxy.state")" "reply "
for mode in forge replay; do
	cp "$tmp/skey.good" "$skey"
	reset_devs
	cp "$dev/mmcblk0" "$tmp/mmc.before"
	with_proxy "$mode" board "$tmp/bk" --no-kexec --ip 127.0.0.1/8
	ok "$mode: the attacker's OK fails the restore" test "$RC" -ne 0
	ok "$mode: restore.sh refused the reply" has "$OUT" "mmcblk0 UNAUTHENTICATED"
	ok "$mode: the board wrote nothing of the altered chunk" cmp -s "$dev/mmcblk0" "$tmp/mmc.before"
done
rm -f "$skey"

# refusals
: >"$FAKE_SSH_LOG"
FAKE_BOARD_BYTES=1234 run_restore board "$tmp/bk" --cpio "$tmp/rescue.cpio.gz"
ok "a size mismatch refuses" test "$RC" -ne 0
ok "a size mismatch kexecs nothing" lacks "$(<"$FAKE_SSH_LOG")" kexec
cp "$tmp/bk/manifest.txt" "$tmp/bk/manifest.bad"
echo "mmcblk0p1 x.zst 10 $(sha "$dump0")" >>"$tmp/bk/manifest.bad"
run_restore board "$tmp/bk" --manifest "$tmp/bk/manifest.bad" --cpio "$tmp/rescue.cpio.gz"
ok "a manifest naming another device is refused" has "$OUT" "does not write"
run_restore board
ok "missing arguments exit 2" test "$RC" -eq 2

# --- rehearsal (row 382, slice 4) -------------------------------------------
# The listener above is an eMMC system: its device files stand in for the real
# eMMC. A rehearsal command line (trailing token "rehearsal", inside the MAC)
# must be refused there, and nothing written.
rehearsal_emmc_refuses_token() {
	local out before beforeb
	reset_devs
	before=$(sha "$dev/mmcblk0")
	beforeb=$(sha "$dev/mmcblk0boot0")
	out=$(rq "mode")
	ok "rehearsal: an eMMC system answers mode with emmc" test "$out" = emmc
	out=$(rq "write mmcblk0 $size0 $(sha "$dump0") rehearsal" "$dump0")
	ok "rehearsal: an eMMC system refuses a rehearsal write" test "$out" = "ERR refused: rehearsal token on an eMMC system"
	out=$(rq "write mmcblk0boot0 $sizeb $(sha "$dumpb0") rehearsal" "$dumpb0")
	ok "rehearsal: an eMMC system refuses a rehearsal boot write" test "$out" = "ERR refused: rehearsal token on an eMMC system"
	out=$(rq "hash mmcblk0 100000 rehearsal")
	ok "rehearsal: an eMMC system refuses a rehearsal hash" test "$out" = "ERR refused: rehearsal token on an eMMC system"
	ok "rehearsal: the refused rehearsal commands wrote nothing" test "$(sha "$dev/mmcblk0")$(sha "$dev/mmcblk0boot0")" = "$before$beforeb"
	ok "rehearsal: force_ro stayed 1 on the eMMC system" test "$(<"$sys/block/mmcblk0boot0/force_ro")$(<"$sys/block/mmcblk0boot1/force_ro")" = 11
}
rehearsal_emmc_refuses_token

# rqp <port> <line> [payload file] [mode] [key file]: rq to another listener.
rqp() {
	local p=$1
	shift
	python3 -I "$tmp/client.py" "$p" "${4:-$bkey}" "$1" "${2:-}" "${3:-auth}"
}
# rsel <command line> <MemAvailable kB> <dir>: init's boot-time mode step
# (select_mode, through init --select-mode) on plain files.
rsel() {
	printf '%s\n' "$1" >"$tmp/r.cmdline"
	printf 'MemTotal: 99999999 kB\nMemFree: 1 kB\nMemAvailable: %s kB\n' "$2" >"$tmp/r.meminfo"
	RESCUE_CMDLINE=$tmp/r.cmdline RESCUE_MEMINFO=$tmp/r.meminfo RESCUE_REHEARSE_DIR=$3 sh "$init" --select-mode 2>>"$tmp/rsel.err"
}
# wait_portfile <file>: the port a listener wrote, once it is there.
wait_portfile() {
	local n=0
	while [ ! -s "$1" ] && [ "$n" -lt 50 ]; do sleep 0.1; n=$((n + 1)); done
	[ -s "$1" ] && cat "$1"
}
# devsums <dir>: the digests of the three device files in <dir>.
devsums() { echo "$(sha "$1/mmcblk0") $(sha "$1/mmcblk0boot0") $(sha "$1/mmcblk0boot1")"; }
rl_pid="" ol_pid="" rport="" oport=""
rehearse=$tmp/rehearse
trap '[ -z "$rl_pid" ] || kill "$rl_pid" 2>/dev/null; [ -z "$ol_pid" ] || kill "$ol_pid" 2>/dev/null; cleanup' EXIT

rehearsal_select_mode() {
	local out v
	out=$(rsel "console=ttyLP0,115200 rescue.port=7777" 9999999 "$tmp/r-none")
	ok "rehearsal: without rescue.rehearse the mode is emmc on /dev and /sys" test "$out" = "mode=emmc dev=/dev sys=/sys"
	ok "rehearsal: without rescue.rehearse no RAM device is made" test ! -e "$tmp/r-none"
	for v in rescue.rehearse rescue.rehearse= rescue.rehearse=3 rescue.rehearse=0,1 rescue.rehearse=3,0 rescue.rehearse=03,1 \
		rescue.rehearse=1025,1 rescue.rehearse=3,65 rescue.rehearse=-3,1 rescue.rehearse=3,1,1 rescue.rehearse=x,1 \
		rescue.rehearse=99999999999999999999,1; do
		out=$(rsel "console=ttyLP0,115200 $v" 99999999 "$tmp/r-bad")
		ok "rehearsal: $v leaves no mode (every command refused)" test "$out" = "mode=refused dev=/nonexistent sys=/nonexistent"
	done
	ok "rehearsal: a refused value makes no RAM device" test ! -e "$tmp/r-bad"
	# 3 + 2 x 1 MiB and the 128 MiB headroom: 136192 KiB.
	out=$(rsel "rescue.rehearse=3,1" 136191 "$tmp/r-mem")
	ok "rehearsal: sizes above the free memory are refused" test "$out" = "mode=refused dev=/nonexistent sys=/nonexistent"
	ok "rehearsal: the memory refusal makes no RAM device" test ! -e "$tmp/r-mem"
	mkdir -p "$tmp/r-exists"
	out=$(rsel "rescue.rehearse=3,1" 9999999 "$tmp/r-exists")
	ok "rehearsal: an existing directory is refused" test "$out" = "mode=refused dev=/nonexistent sys=/nonexistent"
	for v in /dev/rehearse /sys/rehearse rehearse; do
		out=$(rsel "rescue.rehearse=3,1" 9999999 "$v")
		ok "rehearsal: the directory $v is refused" test "$out" = "mode=refused dev=/nonexistent sys=/nonexistent"
	done
	out=$(rsel "console=ttyLP0,115200 rescue.rehearse=3,1 rescue.port=7777" 136192 "$rehearse")
	ok "rehearsal: rescue.rehearse points the mode at RAM devices" test "$out" = "mode=rehearsal dev=$rehearse/dev sys=$rehearse/sys"
	ok "rehearsal: the user stand-in has the asked size" test "$(wc -c <"$rehearse/dev/mmcblk0")" -eq 3145728
	ok "rehearsal: the boot stand-ins have the asked size" test "$(wc -c <"$rehearse/dev/mmcblk0boot0") $(wc -c <"$rehearse/dev/mmcblk0boot1")" = "1048576 1048576"
	ok "rehearsal: the stand-ins' force_ro start at 1" test "$(<"$rehearse/sys/block/mmcblk0boot0/force_ro")$(<"$rehearse/sys/block/mmcblk0boot1/force_ro")" = 11
	ok "rehearsal: the three stand-ins and no RPMB stand-in" test "$(cd "$rehearse/dev" && echo *)" = "mmcblk0 mmcblk0boot0 mmcblk0boot1"
	# The command line is split into words without pathname expansion: run
	# from a directory whose file names a glob word would match, no file name
	# reaches the parse.
	mkdir -p "$tmp/r-glob"
	: >"$tmp/r-glob/rescue.rehearse" && : >"$tmp/r-glob/rescue.rehearse=x,1"
	out=$(cd "$tmp/r-glob" && rsel "console=ttyLP0,115200 * rescue.reh[e]arse* rescue.rehearse=3,1" 136192 "$tmp/r-glob-on")
	ok "rehearsal: glob words before rescue.rehearse=3,1 still select the rehearsal" test "$out" = "mode=rehearsal dev=$tmp/r-glob-on/dev sys=$tmp/r-glob-on/sys"
	ok "rehearsal: glob words before rescue.rehearse=3,1 keep its sizes" test "$(wc -c <"$tmp/r-glob-on/dev/mmcblk0") $(wc -c <"$tmp/r-glob-on/dev/mmcblk0boot0")" = "3145728 1048576"
	out=$(cd "$tmp/r-glob" && rsel "console=ttyLP0,115200 * rescue.rehearse?" 99999999 "$tmp/r-glob-off")
	ok "rehearsal: a glob word matching a file named rescue.rehearse is not the key" test "$out" = "mode=emmc dev=/dev sys=/sys"
	ok "rehearsal: a glob word makes no RAM device" test ! -e "$tmp/r-glob-off"
	for v in rescue.rehearse rescue.rehearse=; do
		out=$(cd "$tmp/r-glob" && rsel "console=ttyLP0,115200 * $v" 99999999 "$tmp/r-glob-bad")
		ok "rehearsal: $v after a glob word leaves no mode (every command refused)" test "$out" = "mode=refused dev=/nonexistent sys=/nonexistent"
	done
	ok "rehearsal: a refused value after a glob word makes no RAM device" test ! -e "$tmp/r-glob-bad"
	# The first of two words with the same key is the one used (cmdline_get,
	# as for rescue.port in serve).
	out=$(rsel "rescue.rehearse=3,1 rescue.rehearse=x,1" 136192 "$tmp/r-first-on")
	ok "rehearsal: the first of two rescue.rehearse= words is used (valid first)" test "$out" = "mode=rehearsal dev=$tmp/r-first-on/dev sys=$tmp/r-first-on/sys"
	out=$(rsel "rescue.rehearse=x,1 rescue.rehearse=3,1" 136192 "$tmp/r-first-off")
	ok "rehearsal: the first of two rescue.rehearse= words is used (bad first)" test "$out" = "mode=refused dev=/nonexistent sys=/nonexistent"
	# A missing or unreadable command line is no command line: every command
	# is refused, never the eMMC mode. An empty readable one has no words.
	# Each unreadable path fails for every uid, root included: missing, a
	# directory, a parent component that is a regular file (ENOTDIR) and a
	# symlink loop (ELOOP).
	mkdir -p "$tmp/r-cl-dir"
	: >"$tmp/r-cl-file"
	ln -s r-cl-loop-b "$tmp/r-cl-loop-a" && ln -s r-cl-loop-a "$tmp/r-cl-loop-b"
	for v in "$tmp/r-no-cmdline" "$tmp/r-cl-dir" "$tmp/r-cl-file/cmdline" "$tmp/r-cl-loop-a"; do
		out=$(RESCUE_CMDLINE=$v RESCUE_MEMINFO=$tmp/r.meminfo RESCUE_REHEARSE_DIR=$tmp/r-no-cl sh "$init" --select-mode 2>>"$tmp/rsel.err")
		ok "rehearsal: the unreadable command line ${v##*/} leaves no mode (every command refused)" test "$out" = "mode=refused dev=/nonexistent sys=/nonexistent"
		ok "rehearsal: the unreadable command line ${v##*/} was not silent" has "$(<"$tmp/rsel.err")" "cmdline: cannot read $v: every command is refused"
	done
	ok "rehearsal: an unreadable command line makes no RAM device" test ! -e "$tmp/r-no-cl"
	: >"$tmp/r-cl-empty"
	out=$(RESCUE_CMDLINE=$tmp/r-cl-empty RESCUE_MEMINFO=$tmp/r.meminfo RESCUE_REHEARSE_DIR=$tmp/r-no-cl sh "$init" --select-mode 2>/dev/null)
	ok "rehearsal: an empty readable command line has no rescue.rehearse (emmc)" test "$out" = "mode=emmc dev=/dev sys=/sys"
	ok "rehearsal: no failed setup was silent" has "$(<"$tmp/rsel.err")" "rehearse: setup failed: every command is refused"
}
rehearsal_select_mode

# A listener of the rehearsal system: the real handler on the RAM devices
# select_mode made, with the mode main exports.
RESCUE_MODE=rehearsal RESCUE_AUTH_SECS=2 RESCUE_LIFE_SECS=30 RESCUE_DEV_DIR=$rehearse/dev RESCUE_SYS_DIR=$rehearse/sys RESCUE_KEY_FILE=$bkey RESCUE_TMP_DIR=$tmp/ram python3 -I "$tmp/listener.py" "$init" "$tmp/rport" 2>"$tmp/rlistener.err" &
rl_pid=$!
rport=$(wait_portfile "$tmp/rport") || { echo "FAIL the rehearsal listener did not start"; exit 1; }
# A rescue system built before the mode command (an old initramfs): it checks
# the command MAC, logs every command line, answers mode with "ERR unknown
# command" and anything else with OK, as if it had written.
cat >"$tmp/oldrescue.py" <<'EOS'
import hashlib, os, socket, sys
portfile, keyfile, log = sys.argv[1:4]
def sha(b):
    return hashlib.sha256(b).hexdigest()
s = socket.socket()
s.bind(("127.0.0.1", 0))
s.listen(4)
with open(portfile, "w") as f:
    f.write(str(s.getsockname()[1]))
while True:
    c, _ = s.accept()
    try:
        f = c.makefile("rb")
        nonce = sha(os.urandom(32))
        c.sendall(f"nonce {nonce}\n".encode())
        w = f.readline().decode().rstrip("\n").split(" ", 2)
        key = open(keyfile).read().strip()
        if len(w) == 3 and w[0] == "auth" and w[1] == sha(f"{key}:{nonce}:{w[2]}".encode()):
            with open(log, "a") as o:
                o.write(w[2] + "\n")
            r = "ERR unknown command" if w[2] == "mode" else "OK"
            c.sendall(f"reply {sha(f'{key}:{nonce}:b:1:{len(r)}:{r}'.encode())} {r}\n".encode())
        else:
            c.sendall(b"ERR auth refused\n")
    except OSError:
        pass
    c.close()
EOS
: >"$tmp/oldrescue.log"
python3 -I "$tmp/oldrescue.py" "$tmp/oport" "$bkey" "$tmp/oldrescue.log" 2>"$tmp/oldrescue.err" &
ol_pid=$!
oport=$(wait_portfile "$tmp/oport") || { echo "FAIL the old rescue stub did not start"; exit 1; }

rehearsal_listener_needs_token() {
	local out before
	out=$(rqp "$rport" mode)
	ok "rehearsal: a rehearsal system answers mode with rehearsal" test "$out" = rehearsal
	before=$(devsums "$rehearse/dev")
	out=$(rqp "$rport" "write mmcblk0 $size0 $(sha "$dump0")" "$dump0")
	ok "rehearsal: a rehearsal system refuses a write without the token" test "$out" = "ERR refused: no rehearsal token on a rehearsal system"
	out=$(rqp "$rport" "write mmcblk0boot0 $sizeb $(sha "$dumpb0")" "$dumpb0")
	ok "rehearsal: a rehearsal system refuses a boot write without the token" test "$out" = "ERR refused: no rehearsal token on a rehearsal system"
	out=$(rqp "$rport" "hash mmcblk0 100000")
	ok "rehearsal: a rehearsal system refuses a hash without the token" test "$out" = "ERR refused: no rehearsal token on a rehearsal system"
	out=$(rqp "$rport" "hash mmcblk0 100000 rehearsals")
	ok "rehearsal: a rehearsal system refuses a near-miss token" has "$out" "ERR"
	ok "rehearsal: the refused commands wrote nothing" test "$(devsums "$rehearse/dev")" = "$before"
	ok "rehearsal: the refused boot write left force_ro at 1" test "$(<"$rehearse/sys/block/mmcblk0boot0/force_ro")" = 1
	before=$(devsums "$dev")
	rm -f "$tmp/ram/rescue.written"
	out=$(rqp "$rport" "write mmcblk0boot0 $sizeb $(sha "$dumpb0") rehearsal" "$dumpb0")
	ok "rehearsal: a rehearsal write with the token is OK" test "$out" = OK
	ok "rehearsal: a rehearsal write leaves no written marker (its idle limit stays)" test ! -e "$tmp/ram/rescue.written"
	ok "rehearsal: it went to the RAM device" test "$(shabytes "$rehearse/dev/mmcblk0boot0" "$sizeb")" = "$(sha "$dumpb0")"
	ok "rehearsal: the RAM device's force_ro is 1 again" test "$(<"$rehearse/sys/block/mmcblk0boot0/force_ro")" = 1
	out=$(rqp "$rport" "hash mmcblk0boot0 $sizeb rehearsal")
	ok "rehearsal: a rehearsal hash with the token reads the RAM device" test "$out" = "$(sha "$dumpb0")"
	ok "rehearsal: the stand-in real devices are untouched" test "$(devsums "$dev")" = "$before"
}
rehearsal_listener_needs_token

# board-rescue refuses when it cannot read its command
# line and never defaults to the eMMC-writing mode from an unreadable input.
# Proved by exit statuses: for each unreadable command line, select_mode
# (init --select-mode) exits 3 and names no emmc mode, and the mode it gives,
# exported as main does, makes the real handler refuse a write, a
# boot-partition write and a hash, each with exit status 3, while the fixture
# eMMC images keep their sha256.
# usel <init> <cmdline> [<dir first on PATH>]: the --select-mode line of
# <init> on <cmdline>, then " rc=<its exit status>".
usel() {
	local out rc
	out=$(PATH=${3:+$3:}$PATH RESCUE_CMDLINE=$2 RESCUE_MEMINFO=$tmp/r.meminfo RESCUE_REHEARSE_DIR=$tmp/r-no-cl sh "$1" --select-mode 2>>"$tmp/usel.err")
	rc=$?
	echo "$out rc=$rc"
}
# cannot_cat <path>: cat fails on <path>.
cannot_cat() { ! cat -- "$1" >/dev/null 2>&1; }
# ustart <mode> <dir>: a listener of the real handler in <mode> on a copy of
# the fixture eMMC in <dir>, never this host's /dev; sets upid and uport.
ustart() {
	rm -rf "$2" "$tmp/uport" "$tmp/uport.rc"
	mkdir -p "$2" && cp -R "$dev" "$sys" "$2/"
	RESCUE_MODE=$1 RESCUE_DEV_DIR=$2/dev RESCUE_SYS_DIR=$2/sys RESCUE_AUTH_SECS=2 RESCUE_LIFE_SECS=30 \
		RESCUE_KEY_FILE=$bkey RESCUE_TMP_DIR=$tmp/ram python3 -I "$tmp/listener.py" "$init" "$tmp/uport" 2>"$tmp/ulistener.err" &
	upid=$!
	uport=$(wait_portfile "$tmp/uport") && return 0
	ustop
	return 1
}
# ustop: stop the ustart listener once its handlers are done.
ustop() {
	kill "$upid" 2>/dev/null
	wait "$upid" 2>/dev/null
}
rehearsal_unreadable_cmdline_refuses() {
	local c v pfx res m out before upid uport src needle
	mkdir -p "$tmp/u-cl-dir" "$tmp/catfail"
	# Faults no uid bypasses, root included: a command line whose parent
	# component is a regular file (ENOTDIR), and one of two symlinks that
	# name each other (ELOOP).
	: >"$tmp/u-cl-file"
	ln -s u-cl-loop-b "$tmp/u-cl-loop-a" && ln -s u-cl-loop-a "$tmp/u-cl-loop-b"
	# A read that fails after part of the line: the stub cat prints the
	# start of the line, without its rescue.rehearse= word, and exits 1.
	printf 'console=ttyLP0,115200 rescue.rehearse=3,1\n' >"$tmp/u-cl-partial"
	printf '#!/bin/sh\nprintf "console=ttyLP0,115200 rescue.reh"\nexit 1\n' >"$tmp/catfail/cat"
	chmod +x "$tmp/catfail/cat"
	head -c "$size0" /dev/urandom >"$tmp/upay"
	for c in missing directory not-a-directory symlink-loop read-error; do
		pfx=""
		case $c in
		missing) v=$tmp/u-no-cmdline ;;
		directory) v=$tmp/u-cl-dir ;;
		not-a-directory) v=$tmp/u-cl-file/cmdline ;;
		symlink-loop) v=$tmp/u-cl-loop-a ;;
		read-error) v=$tmp/u-cl-partial pfx=$tmp/catfail ;;
		esac
		case $c in
		not-a-directory | symlink-loop)
			ok "unreadable command line $c: the path resolves for no uid" test ! -e "$v"
			ok "unreadable command line $c: cat cannot read it" cannot_cat "$v"
			;;
		esac
		res=$(usel "$init" "$v" "$pfx")
		ok "unreadable command line $c: select_mode exits 3" test "${res##* rc=}" = 3
		ok "unreadable command line $c: the mode is not emmc" test "${res%% *}" != mode=emmc
		ok "unreadable command line $c: the mode is refused" test "${res% rc=*}" = "mode=refused dev=/nonexistent sys=/nonexistent"
		m=${res%% *}
		if ! ustart "${m#mode=}" "$tmp/u-$c"; then
			fail "unreadable command line $c: the listener did not start"
			continue
		fi
		before=$(devsums "$tmp/u-$c/dev")
		out=$(rqp "$uport" "write mmcblk0 $size0 $(sha "$tmp/upay")" "$tmp/upay")
		ok "unreadable command line $c: a write is refused" test "$out" = "ERR refused: no usable mode"
		out=$(rqp "$uport" "write mmcblk0boot0 $sizeb $(sha "$dumpb0")" "$dumpb0")
		ok "unreadable command line $c: a boot-partition write is refused" test "$out" = "ERR refused: no usable mode"
		out=$(rqp "$uport" "hash mmcblk0 100000")
		ok "unreadable command line $c: a hash is refused" test "$out" = "ERR refused: no usable mode"
		ustop
		ok "unreadable command line $c: each handler exits 3" test "$(tr '\n' ' ' <"$tmp/uport.rc")" = "3 3 3 "
		ok "unreadable command line $c: the fixture eMMC images are unchanged" test "$(devsums "$tmp/u-$c/dev")" = "$before"
		ok "unreadable command line $c: the handler logged the refusal" has "$(<"$tmp/ulistener.err")" "no usable mode (RESCUE_MODE refused): refused"
		# Negative check: the same path made readable, with a command line
		# that names the eMMC mode (no rescue.rehearse), is not refused.
		case $c in
		not-a-directory) rm -f "$tmp/u-cl-file" && mkdir "$tmp/u-cl-file" ;;
		symlink-loop) rm -f "$tmp/u-cl-loop-b" ;;
		*) continue ;;
		esac
		printf 'console=ttyLP0,115200\n' >"$v"
		res=$(usel "$init" "$v")
		ok "negative, $c: the same path readable, naming the emmc mode, is not refused (exit 0)" test "$res" = "mode=emmc dev=/dev sys=/sys rc=0"
		m=${res%% *}
		if ! ustart "${m#mode=}" "$tmp/u-$c-ok"; then
			fail "negative, $c: the listener did not start"
			continue
		fi
		out=$(rqp "$uport" "hash mmcblk0 100000")
		ok "negative, $c: with that mode a hash is answered, not refused" test "$out" = "$(shabytes "$tmp/u-$c-ok/dev/mmcblk0" 100000)"
		ustop
		ok "negative, $c: the hash handler exits 0" test "$(<"$tmp/uport.rc")" = 0
	done
	# A readable command line, even an empty one, exits 0: the status is the
	# mode's, not a constant.
	: >"$tmp/u-cl-empty"
	ok "a readable empty command line: emmc, select_mode exits 0" test "$(usel "$init" "$tmp/u-cl-empty")" = "mode=emmc dev=/dev sys=/sys rc=0"
	# Negative checks: the test above fails without the refusal. A copy of
	# init whose cmdline_read has no failure branch takes a missing command
	# line for an empty one: emmc, exit 0.
	src=$(<"$init")
	# shellcheck disable=SC2016 # the literal text of init, not an expansion
	needle='{ [ -f "$RESCUE_CMDLINE" ] && _cl=$(cat -- "$RESCUE_CMDLINE"); } || return 1'
	printf '%s\n' "${src/"$needle"/"${needle% || return 1} || :"}" >"$tmp/init-no-fail"
	ok "negative: the copy without cmdline_read's failure branch differs from init" test "$(<"$tmp/init-no-fail")" != "$src"
	ok "negative: without cmdline_read's failure branch a missing command line gives emmc with exit 0" \
		test "$(usel "$tmp/init-no-fail" "$tmp/u-no-cmdline")" = "mode=emmc dev=/dev sys=/sys rc=0"
	# A select_mode that ignored cmdline_read's status still refuses: an
	# unread command line is never "absent" to cmdline_has (status 2).
	needle='	if ! cmdline_read; then'
	printf '%s\n' "${src/"$needle"/'	cmdline_read; if false; then'}" >"$tmp/init-no-check"
	ok "negative: the copy without select_mode's read check differs from init" test "$(<"$tmp/init-no-check")" != "$src"
	ok "a select_mode ignoring cmdline_read's status still refuses with exit 3" \
		test "$(usel "$tmp/init-no-check" "$tmp/u-no-cmdline")" = "mode=refused dev=/nonexistent sys=/nonexistent rc=3"
	ok "a command line never read was not silent" has "$(<"$tmp/usel.err")" "cmdline: not read: every command is refused"
}
rehearsal_unreadable_cmdline_refuses

# A rehearsal reboots like an eMMC system: only the test switch
# (RESCUE_TEST_HOST, which this harness exports) skips the reboot, never the
# device directory. A rehearsal listener without the switch, with stubs of
# reboot and sync first on PATH, must run "reboot -f" after its OK. The sync
# stub does nothing, so the check does not wait for the host's disk.
rehearsal_reboots() {
	local out p pid
	mkdir -p "$tmp/rbbin"
	# shellcheck disable=SC2016 # the stub's own $*
	printf '#!/bin/sh\necho "reboot $*" >>"$REBOOT_STUB_LOG"\n' >"$tmp/rbbin/reboot"
	printf '#!/bin/sh\nexit 0\n' >"$tmp/rbbin/sync"
	chmod +x "$tmp/rbbin/reboot" "$tmp/rbbin/sync"
	rm -f "$tmp/rbport" "$tmp/reboot.called"
	env -u RESCUE_TEST_HOST PATH="$tmp/rbbin:$PATH" REBOOT_STUB_LOG="$tmp/reboot.called" \
		RESCUE_MODE=rehearsal RESCUE_AUTH_SECS=2 RESCUE_LIFE_SECS=30 RESCUE_DEV_DIR="$rehearse/dev" RESCUE_SYS_DIR="$rehearse/sys" \
		RESCUE_KEY_FILE="$bkey" RESCUE_TMP_DIR="$tmp/ram" python3 -I "$tmp/listener.py" "$init" "$tmp/rbport" 2>"$tmp/rblistener.err" &
	pid=$!
	p=$(wait_portfile "$tmp/rbport") || { kill "$pid" 2>/dev/null; fail "rehearsal: the no-switch listener did not start"; return; }
	out=$(rqp "$p" reboot)
	kill "$pid" 2>/dev/null
	wait "$pid" 2>/dev/null
	ok "rehearsal: reboot answers OK" test "$out" = OK
	ok "rehearsal: a rehearsal system runs reboot -f" test "$(cat "$tmp/reboot.called" 2>/dev/null)" = "reboot -f"
	ok "rehearsal: a rehearsal system does not take the test path" lacks "$(<"$tmp/rblistener.err")" "test: not rebooting"
}
rehearsal_reboots

rehearsal_backup_maker() {
	local m out
	PATH="$tmp/fakebin:$PATH" bash "$root/scripts/board-rescue/mk-rehearsal-backup.sh" "$tmp/rbk" >"$tmp/mk.out" 2>&1
	ok "rehearsal: mk-rehearsal-backup.sh exits 0" test "$?" -eq 0
	m=$(<"$tmp/rbk/manifest.txt")
	ok "rehearsal: the manifest is marked" has "$m" $'\nrehearsal-only\n'
	ok "rehearsal: the manifest names the three dumps" test "$(echo "$m" | while read -r d f _; do case $d in mmcblk0*) [ -f "$tmp/rbk/$f" ] && echo x ;; esac; done | wc -l)" -eq 3
	ok "rehearsal: the dumps' sizes and digests are in the manifest" has "$m" "mmcblk0 mmcblk0.img.zst 2101248 $(sha "$tmp/rbk/mmcblk0.img")"
	cp "$tmp/rbk/manifest.txt" "$tmp/rbk.manifest"
	PATH="$tmp/fakebin:$PATH" bash "$root/scripts/board-rescue/mk-rehearsal-backup.sh" "$tmp/rbk" >"$tmp/mk.out" 2>&1
	ok "rehearsal: mk-rehearsal-backup.sh refuses a directory that is not empty" test "$?" -ne 0
	ok "rehearsal: the refused run left the manifest alone" cmp -s "$tmp/rbk/manifest.txt" "$tmp/rbk.manifest"
	out=$(bash "$root/scripts/board-rescue/mk-rehearsal-backup.sh" 2>&1)
	ok "rehearsal: mk-rehearsal-backup.sh without a directory prints its usage" has "$out" "usage:"
}
rehearsal_backup_maker

rehearsal_end_to_end() {
	local before writes0 d f b s
	reset_devs
	before=$(devsums "$dev")
	writes0=$(logcount "rescue: write ")
	: >"$FAKE_SSH_LOG"
	RESCUE_PORT=$rport run_restore board "$tmp/rbk" --rehearse --cpio "$tmp/rescue.cpio.gz"
	ok "rehearsal: restore.sh --rehearse exits 0" test "$RC" -eq 0
	ok "rehearsal: the kexec carries rescue.rehearse with the RAM sizes" has "$(<"$FAKE_SSH_LOG")" "rescue.rehearse=3,1 rescue.netwait=600 rescue.deadline=28800 rescue.idle=1800'"
	ok "rehearsal: the mode was checked" has "$OUT" "rescue system mode: rehearsal"
	ok "rehearsal: each write reported OK" test "$(echo "$OUT" | while read -r _ _ c _; do [ "$c" = OK ] && echo x; done | wc -l)" -eq 3
	while read -r d f b s; do
		case $d in mmcblk0*) ok "rehearsal: the RAM $d holds the rehearsal image" test "$(shabytes "$rehearse/dev/$d" "$b")" = "$s" ;; esac
	done <"$tmp/rbk/manifest.txt"
	ok "rehearsal: the RAM boot devices are read-only again" test "$(<"$rehearse/sys/block/mmcblk0boot0/force_ro")$(<"$rehearse/sys/block/mmcblk0boot1/force_ro")" = 11
	ok "rehearsal: the stand-in real devices are byte-identical" test "$(devsums "$dev")" = "$before"
	ok "rehearsal: the stand-in real force_ro stayed 1" test "$(<"$sys/block/mmcblk0boot0/force_ro")$(<"$sys/block/mmcblk0boot1/force_ro")" = 11
	ok "rehearsal: the eMMC system saw no write" test "$(logcount "rescue: write ")" -eq "$writes0"
	ok "rehearsal: the session key file is deleted at the end" test ! -e "$tmp/rbk/rescue-session.key"
}
rehearsal_end_to_end

rehearsal_restore_refusals() {
	local before rbefore writes0
	reset_devs
	before=$(devsums "$dev")
	rbefore=$(devsums "$rehearse/dev")
	writes0=$(logcount "rescue: write ")
	RESCUE_PORT=$port run_restore board "$tmp/rbk" --rehearse --cpio "$tmp/rescue.cpio.gz"
	ok "rehearsal: --rehearse against an eMMC system fails" test "$RC" -ne 0
	ok "rehearsal: --rehearse names the eMMC mode" has "$OUT" "mode is 'emmc', not rehearsal"
	ok "rehearsal: --rehearse against an eMMC system wrote nothing" test "$(devsums "$dev")" = "$before"
	ok "rehearsal: --rehearse sent the eMMC system no write" test "$(logcount "rescue: write ")" -eq "$writes0"
	rm -f "$tmp/rbk/rescue-session.key"
	RESCUE_PORT=$oport run_restore board "$tmp/rbk" --rehearse --cpio "$tmp/rescue.cpio.gz"
	ok "rehearsal: --rehearse against a rescue system without mode fails" test "$RC" -ne 0
	ok "rehearsal: --rehearse names the unknown command" has "$OUT" "mode is 'ERR unknown command', not rehearsal"
	ok "rehearsal: the rescue system without mode got only the mode command" test "$(<"$tmp/oldrescue.log")" = mode
	rm -f "$tmp/rbk/rescue-session.key"
	: >"$FAKE_SSH_LOG"
	RESCUE_PORT=$rport run_restore board "$tmp/rbk" --cpio "$tmp/rescue.cpio.gz"
	ok "rehearsal: restore.sh refuses a marked manifest without --rehearse" has "$OUT" "use --rehearse"
	ok "rehearsal: the refusal comes before the kexec (no ssh at all)" test ! -s "$FAKE_SSH_LOG"
	RESCUE_PORT=$rport run_restore board "$tmp/bk" --rehearse --cpio "$tmp/rescue.cpio.gz"
	ok "rehearsal: --rehearse refuses an unmarked manifest" has "$OUT" "takes only a manifest marked by mk-rehearsal-backup.sh"
	ok "rehearsal: that refusal comes before the kexec" test ! -s "$FAKE_SSH_LOG"
	RESCUE_PORT=$rport run_restore board "$tmp/rbk" --rehearse --no-kexec --ip 127.0.0.1/8
	ok "rehearsal: --rehearse with --no-kexec is refused" has "$OUT" "--rehearse with --no-kexec is refused"
	ok "rehearsal: the refused runs sent no ssh" test ! -s "$FAKE_SSH_LOG"
	ok "rehearsal: the refused runs wrote no device" test "$(devsums "$dev") $(devsums "$rehearse/dev")" = "$before $rbefore"
}
rehearsal_restore_refusals

# An on-path host without the key that turns a mode reply into the other one:
# flip.py <port file> <board port> <state file> keeps the reply's MAC and
# swaps "rehearsal" and "emmc", noting each swap in <state file>.
cat >"$tmp/flip.py" <<'EOS'
import socket, sys, threading
portfile, bport, state = sys.argv[1:4]
s = socket.socket()
s.bind(("127.0.0.1", 0))
s.listen(4)
with open(portfile, "w") as f:
    f.write(str(s.getsockname()[1]))
def up(c, b):
    try:
        while True:
            d = c.recv(65536)
            if not d:
                break
            b.sendall(d)
        b.shutdown(socket.SHUT_WR)
    except OSError:
        pass
def down(c, b):
    bf = b.makefile("rb")
    try:
        c.sendall(bf.readline())
        r = bf.readline()
        for a, z in ((b" rehearsal\n", b" emmc\n"), (b" emmc\n", b" rehearsal\n")):
            if r.startswith(b"reply ") and r.endswith(a):
                r = r[:-len(a)] + z
                with open(state, "a") as o:
                    o.write("flipped %s\n" % a.strip().decode())
                break
        c.sendall(r + bf.read())
        c.shutdown(socket.SHUT_WR)
    except OSError:
        pass
while True:
    c, _ = s.accept()
    b = socket.create_connection(("127.0.0.1", int(bport)))
    ts = [threading.Thread(target=up, args=(c, b)), threading.Thread(target=down, args=(c, b))]
    for t in ts:
        t.start()
    for t in ts:
        t.join()
    c.close()
    b.close()
EOS
# with_flip <board port> <restore arguments...>: run_restore through flip.py.
with_flip() {
	local bport=$1 fp
	shift
	rm -f "$tmp/fport" "$tmp/flip.state"
	python3 -I "$tmp/flip.py" "$tmp/fport" "$bport" "$tmp/flip.state" 2>>"$tmp/flip.err" &
	proxy_pid=$!
	fp=$(wait_portfile "$tmp/fport")
	RESCUE_PORT=$fp run_restore "$@"
	kill "$proxy_pid" 2>/dev/null
	wait "$proxy_pid" 2>/dev/null
	proxy_pid=""
}

rehearsal_forged_mode() {
	local before rbefore
	reset_devs
	before=$(devsums "$dev")
	rbefore=$(devsums "$rehearse/dev")
	with_flip "$port" board "$tmp/rbk" --rehearse --cpio "$tmp/rescue.cpio.gz"
	ok "rehearsal: the proxy turned emmc into rehearsal" has "$(<"$tmp/flip.state")" "flipped emmc"
	ok "rehearsal: the forged rehearsal mode fails the run" test "$RC" -ne 0
	ok "rehearsal: restore.sh saw the forged mode unauthenticated" has "$OUT" "mode is 'UNAUTHENTICATED"
	ok "rehearsal: the forged rehearsal mode wrote nothing" test "$(devsums "$dev")" = "$before"
	rm -f "$tmp/rbk/rescue-session.key"
	with_flip "$rport" board "$tmp/bk" --cpio "$tmp/rescue.cpio.gz"
	ok "rehearsal: the proxy turned rehearsal into emmc" has "$(<"$tmp/flip.state")" "flipped rehearsal"
	ok "rehearsal: the forged emmc mode fails the run" test "$RC" -ne 0
	ok "rehearsal: restore.sh saw the forged emmc unauthenticated" has "$OUT" "mode is 'UNAUTHENTICATED"
	ok "rehearsal: the forged emmc mode wrote nothing" test "$(devsums "$dev") $(devsums "$rehearse/dev")" = "$before $rbefore"
	rm -f "$tmp/bk/rescue-session.key"
}
rehearsal_forged_mode

# --- build-initramfs.sh: a relative BUSYBOX_DEB ---------------------------------
# The unpack runs after a cd, so the .deb path must be made absolute first. A
# fake .deb holds a minimal static aarch64 ELF as usr/bin/busybox; a stub
# sha256sum on PATH gives the pinned hash for it alone (the real one otherwise).
relative_busybox_deb() {
	local d=$tmp/reldeb rc
	fake_busybox_deb "$d" "$bb_all" || return 1
	(cd "$d/cwd" && PATH="$d/bin:$PATH" BUSYBOX_DEB=fake.deb bash "$root/scripts/board-rescue/build-initramfs.sh" "$d/out") >"$d/log" 2>&1
	rc=$?
	ok "build-initramfs: a relative BUSYBOX_DEB builds" [ "$rc" = 0 ]
	ok "build-initramfs: a relative BUSYBOX_DEB unpacks" not_has "$(<"$d/log")" "cannot unpack the .deb"
	ok "build-initramfs: a relative BUSYBOX_DEB writes its output" [ -n "$(ls -A "$d/out")" ]
}

# The applets the rescue system calls, as build-initramfs.sh lists them, and
# a few more a real busybox has.
bb_all="[ [[ ash blockdev cat dd echo head insmod ip ls mkdir mkfifo mount nc reboot rm sh sha256sum sleep sync tail test tr udhcpc umount wc"

# fake_busybox_deb <dir> <applet names>: <dir>/cwd/fake.deb holds a static
# aarch64 ELF header followed by busybox's applet table (sorted
# NUL-separated names, an empty name last) of the given names, and
# <dir>/bin/sha256sum gives fake.deb the pinned SHA-256. An empty list
# writes no table.
fake_busybox_deb() {
	local d=$1 pin
	rm -rf "$d"
	mkdir -p "$d/pkg/usr/bin" "$d/bin" "$d/cwd"
	python3 -I -c 'import struct,sys
h=bytearray(64); h[:6]=b"\x7fELF\x02\x01"
struct.pack_into("<HH",h,16,2,0xB7); struct.pack_into("<Q",h,32,64); struct.pack_into("<HH",h,54,56,0)
names=sorted(n.encode() for n in sys.argv[2].split())
t=(b"\x00".join(names)+b"\x00\x00") if names else b""
open(sys.argv[1],"wb").write(bytes(h)+b"usage text\x00"+t+b"zz other\x00")' "$d/pkg/usr/bin/busybox" "$2"
	(cd "$d/pkg" && tar -cJf ../data.tar.xz ./usr/bin/busybox && printf '2.0\n' >../debian-binary &&
		cd .. && ar rc cwd/fake.deb debian-binary data.tar.xz) || return 1
	pin=$(sed -n "s/^BUSYBOX_DEB_SHA256='\([0-9a-f]*\)'$/\1/p" "$root/scripts/board-rescue/build-initramfs.sh")
	# shellcheck disable=SC2016 # $1 and $@ belong to the stub
	printf '#!/bin/bash\ncase $1 in *fake.deb) echo "%s  $1" ;; *) exec %s "$@" ;; esac\n' "$pin" "$(command -v sha256sum)" >"$d/bin/sha256sum"
	chmod +x "$d/bin/sha256sum"
}

# build_with_table <label> <applet names>: build from a fake .deb whose
# busybox has that applet table; BT_RC and BT_LOG hold the result.
build_with_table() {
	local d=$tmp/bbtable-$1
	fake_busybox_deb "$d" "$2" || return 1
	(cd "$d/cwd" && PATH="$d/bin:$PATH" BUSYBOX_DEB=fake.deb bash "$root/scripts/board-rescue/build-initramfs.sh" "$d/out") >"$d/log" 2>&1
	BT_RC=$?
	BT_LOG=$(<"$d/log")
}

busybox_applet_check() {
	local no_insmod=" $bb_all "
	no_insmod=${no_insmod/ insmod / }
	build_with_table all "$bb_all"
	ok "build-initramfs: a busybox with every applet builds" [ "$BT_RC" = 0 ]
	build_with_table noinsmod "$no_insmod"
	ok "build-initramfs: a busybox without insmod fails the build" [ "$BT_RC" != 0 ]
	ok "build-initramfs: the failure names insmod" has "$BT_LOG" "lacks applets the rescue system calls: insmod"
	ok "build-initramfs: no output is written without insmod" [ ! -e "$tmp/bbtable-noinsmod/out/rescue.cpio.gz" ]
	# "insmodx" holds insmod as a substring, never as a whole entry
	build_with_table substr "${no_insmod} insmodx"
	ok "build-initramfs: insmod as a substring of another name is not insmod" [ "$BT_RC" != 0 ]
	build_with_table none ""
	ok "build-initramfs: a busybox without an applet table fails the build" [ "$BT_RC" != 0 ]
	ok "build-initramfs: the failure says the table is unreadable" has "$BT_LOG" "cannot read the applet table of the pinned busybox"
}
not_has() { ! has "$1" "$2"; }
relative_busybox_deb
busybox_applet_check

# --- network wait (row 382, board finding F5) ----------------------------------
# init --net-wait runs main's network step with stubs first on PATH: sleep
# only adds its argument to a total, ip fails "addr add" NW_IP_FAILS times
# and "link set eth0 up" when NW_LINK_FAIL=1, udhcpc always fails, sync does
# nothing, reboot records its arguments. net/eth0 has a link (carrier 1),
# nolink/eth0 none (carrier 0).
nw=$tmp/nw
mkdir -p "$nw/bin" "$nw/nonet" "$nw/net/eth0" "$nw/nolink/eth0"
echo 1 >"$nw/net/eth0/carrier"
echo 0 >"$nw/nolink/eth0/carrier"
# shellcheck disable=SC2016 # the stubs' own variables
{
	printf '#!/bin/sh\necho "$1" >>"$NW_DIR/slept"\n' >"$nw/bin/sleep"
	printf '#!/bin/sh\necho "reboot $*" >>"$NW_DIR/reboot.called"\n' >"$nw/bin/reboot"
	printf '#!/bin/sh\nexit 0\n' >"$nw/bin/sync"
	printf '#!/bin/sh\necho "udhcpc $*" >>"$NW_DIR/udhcpc.log"\nexit 1\n' >"$nw/bin/udhcpc"
	printf '%s\n' '#!/bin/sh' 'echo "ip $*" >>"$NW_DIR/ip.log"' \
		'[ "$*" != "link set eth0 up" ] || [ "${NW_LINK_FAIL:-0}" != 1 ] || exit 1' \
		'[ "$1 $2" = "addr add" ] || exit 0' \
		'n=0; [ ! -f "$NW_DIR/ip.n" ] || read -r n <"$NW_DIR/ip.n"' \
		'n=$((n + 1)); echo "$n" >"$NW_DIR/ip.n"' \
		'[ "$n" -gt "${NW_IP_FAILS:-0}" ]' >"$nw/bin/ip"
}
chmod +x "$nw/bin/sleep" "$nw/bin/reboot" "$nw/bin/sync" "$nw/bin/udhcpc" "$nw/bin/ip"
# nw_run <switch 1|0> <cmdline> <net dir> [NAME=value...]: sets NW_RC, NW_ERR,
# NW_SLEPT (the stub sleep's total) and NW_REBOOT (the reboot stub's lines).
nw_run() {
	local sw=$1 nd=$3 s
	printf '%s\n' "$2" >"$nw/cmdline"
	rm -f "$nw/slept" "$nw/reboot.called" "$nw/ip.n" "$nw/ip.log" "$nw/udhcpc.log" "$nw/stamp"
	shift 3
	if [ "$sw" = 1 ]; then
		env PATH="$nw/bin:$PATH" NW_DIR="$nw" RESCUE_CMDLINE="$nw/cmdline" RESCUE_NET_DIR="$nd" RESCUE_WDOG_STAMP="$nw/stamp" "$@" \
			sh "$init" --net-wait 2>"$nw/err"
	else
		env -u RESCUE_TEST_HOST PATH="$nw/bin:$PATH" NW_DIR="$nw" RESCUE_CMDLINE="$nw/cmdline" RESCUE_NET_DIR="$nd" RESCUE_WDOG_STAMP="$nw/stamp" "$@" \
			sh "$init" --net-wait 2>"$nw/err"
	fi
	NW_RC=$?
	NW_ERR=$(<"$nw/err")
	NW_SLEPT=0
	if [ -f "$nw/slept" ]; then
		while read -r s; do NW_SLEPT=$((NW_SLEPT + s)); done <"$nw/slept"
	fi
	NW_REBOOT=""
	[ ! -f "$nw/reboot.called" ] || NW_REBOOT=$(<"$nw/reboot.called")
}
between() { [ "$1" -ge "$2" ] && [ "$1" -le "$3" ]; }
nw_lines() { # nw_lines <file> <text>: how many lines of the file hold the text
	local n=0 l
	[ -f "$1" ] || { echo 0; return; }
	while IFS= read -r l; do has "$l" "$2" && n=$((n + 1)); done <"$1"
	echo "$n"
}

# (a) an interface that never appears, rescue.netwait=30, test switch
nw_run 1 "console=ttyLP0,115200 rescue.netwait=30" "$nw/nonet"
ok "netwait: no interface ends with the test switch's reboot status 3" test "$NW_RC" -eq 3
ok "netwait: the wait is read from the command line" has "$NW_ERR" "network wait 30 s"
ok "netwait: no interface logs the reboot" has "$NW_ERR" "network not up after "
ok "netwait: the reboot line says rebooting" has "$NW_ERR" "s, rebooting"
ok "netwait: the test switch does not reboot" has "$NW_ERR" "reboot (test: not rebooting)"
ok "netwait: the test switch calls no reboot" test -z "$NW_REBOOT"
ok "netwait: the waits add up to 30 to 35 s (got $NW_SLEPT)" between "$NW_SLEPT" 30 35
ok "netwait: the wait touches the watchdog's activity stamp" test -s "$nw/stamp"

# (b) the same without the test switch: reboot -f, once
nw_run 0 "console=ttyLP0,115200 rescue.netwait=30" "$nw/nonet"
ok "netwait: without the test switch reboot -f is called once" test "$NW_REBOOT" = "reboot -f"
ok "netwait: a reboot -f that returns gives status 4" test "$NW_RC" -eq 4
ok "netwait: without the test switch the test path is not taken" lacks "$NW_ERR" "test: not rebooting"

# (c) an interface whose static address takes on the third try
nw_run 1 "rescue.netwait=30 rescue.if=eth0 rescue.ip=192.0.2.10/24" "$nw/net" NW_IP_FAILS=2
ok "netwait: up on the third try exits 0" test "$NW_RC" -eq 0
ok "netwait: up on the third try does not reboot" lacks "$NW_ERR" "rebooting"
ok "netwait: up on the third try took three tries" test "$(nw_lines "$nw/ip.log" "addr add 192.0.2.10/24 dev eth0")" -eq 3
ok "netwait: two retries are logged" test "$(echo "$NW_ERR" | while IFS= read -r l; do has "$l" "network not up, retry" && echo x; done | wc -l)" -eq 2
ok "netwait: no reboot stub call when the network comes up" test -z "$NW_REBOOT"

# DHCP tries count against the wait: each try is charged its 9 s
nw_run 1 "rescue.netwait=30 rescue.if=eth0" "$nw/net"
ok "netwait: failing DHCP ends in the reboot status" test "$NW_RC" -eq 3
ok "netwait: failing DHCP stops at the deadline, not after 15 tries" test "$(nw_lines "$nw/udhcpc.log" "udhcpc -i eth0")" -le 4
ok "netwait: DHCP tries keep the busybox timeouts explicit" test "$(nw_lines "$nw/udhcpc.log" "-n -q -t 3 -T 3 ")" -ge 1

# (d) malformed, out of range and absent values use the default
for v in rescue.netwait=abc rescue.netwait=5 rescue.netwait=99999 rescue.netwait=030 rescue.netwait= rescue.netwait ""; do
	nw_run 1 "rescue.if=eth0 rescue.ip=192.0.2.10/24 $v" "$nw/net"
	ok "netwait: '$v' brings the network up" test "$NW_RC" -eq 0
	ok "netwait: '$v' uses the default 600 s" has "$NW_ERR" "network wait 600 s (default)"
done
nw_run 1 "rescue.netwait=99999" "$nw/nonet"
ok "netwait: an out-of-range value waits the default 600 to 605 s (got $NW_SLEPT)" between "$NW_SLEPT" 600 605
ok "netwait: then reboots" test "$NW_RC" -eq 3

# (e) a static address on an interface with no link (carrier 0): the address
# is set, but the network is not up; the board reboots within the wait
nw_run 1 "rescue.netwait=30 rescue.if=eth0 rescue.ip=192.0.2.10/24" "$nw/nolink"
ok "netwait: no link ends with the test switch's reboot status 3" test "$NW_RC" -eq 3
ok "netwait: no link: the static address was set" test "$(nw_lines "$nw/ip.log" "addr add 192.0.2.10/24 dev eth0")" -ge 1
ok "netwait: no link is logged" has "$NW_ERR" "no link on eth0"
ok "netwait: no link logs the reboot" has "$NW_ERR" "s, rebooting"
ok "netwait: no link: the waits add up to 30 to 35 s (got $NW_SLEPT)" between "$NW_SLEPT" 30 35
nw_run 0 "rescue.netwait=30 rescue.if=eth0 rescue.ip=192.0.2.10/24" "$nw/nolink"
ok "netwait: no link without the test switch calls reboot -f once" test "$NW_REBOOT" = "reboot -f"
ok "netwait: no link: a reboot -f that returns gives status 4" test "$NW_RC" -eq 4

# (f) "ip link set eth0 up" fails, the static address would be set: the board
# reboots within the wait
nw_run 1 "rescue.netwait=30 rescue.if=eth0 rescue.ip=192.0.2.10/24" "$nw/net" NW_LINK_FAIL=1
ok "netwait: a failed link up ends with the test switch's reboot status 3" test "$NW_RC" -eq 3
ok "netwait: a failed link up is logged" has "$NW_ERR" "cannot set eth0 up"
ok "netwait: a failed link up logs the reboot" has "$NW_ERR" "s, rebooting"
ok "netwait: a failed link up: the waits add up to 30 to 35 s (got $NW_SLEPT)" between "$NW_SLEPT" 30 35
nw_run 0 "rescue.netwait=30 rescue.if=eth0 rescue.ip=192.0.2.10/24" "$nw/net" NW_LINK_FAIL=1
ok "netwait: a failed link up without the test switch calls reboot -f once" test "$NW_REBOOT" = "reboot -f"
ok "netwait: a failed link up: a reboot -f that returns gives status 4" test "$NW_RC" -eq 4

# --- hardware watchdog feeder (row 382, no-strand hardening) -------------------
# init --wdog-feed with stubs first on PATH and plain files for its inputs.
# The clock (RESCUE_UPTIME) starts at 1000.5 s and only the sleep stub moves
# it, by its argument; while the clock is below WD_ACTIVE_UNTIL the stub also
# writes it to the stamp, as the rescue's activity would. The device is a
# plain file, so every feed is one byte in it. reboot records its arguments,
# sync does nothing.
wd=$tmp/wd
mkdir -p "$wd/bin" "$wd/sys"
# shellcheck disable=SC2016 # the stubs' own variables
{
	printf '%s\n' '#!/bin/sh' \
		'read -r u _ <"$WD_DIR/uptime"; u=${u%%.*}; u=$((u + $1))' \
		'echo "$u.50 7.00" >"$WD_DIR/uptime"' \
		'[ "$u" -ge "${WD_ACTIVE_UNTIL:-0}" ] || echo "$u" >"$WD_DIR/stamp"' \
		'[ -z "${WD_WRITTEN_AT:-}" ] || [ "$u" -lt "$WD_WRITTEN_AT" ] || echo "$u" >"$WD_DIR/written"' >"$wd/bin/sleep"
	printf '#!/bin/sh\necho "reboot $*" >>"$WD_DIR/reboot.called"\n' >"$wd/bin/reboot"
	printf '#!/bin/sh\nexit 0\n' >"$wd/bin/sync"
}
chmod +x "$wd/bin/sleep" "$wd/bin/reboot" "$wd/bin/sync"
# wd_run <switch 1|0> <cmdline> <timeout|-> [NAME=value...]: sets WD_RC,
# WD_ERR, WD_FEED (the device's bytes), WD_PETS (their count), WD_RAN (the
# clock's seconds since the start) and WD_REBOOT (the reboot stub's lines).
# The stamp starts at wd_stamp0, 1000 as main's touch before the feeder
# leaves it.
wd_stamp0=1000
wd_run() {
	local sw=$1 to=$3 u a wsh=(sh)
	printf '%s\n' "$2" >"$wd/cmdline"
	# WD_SH=<shell words> among the NAME=value words runs init under that shell.
	for a in "${@:4}"; do case $a in WD_SH=*) read -ra wsh <<<"${a#WD_SH=}" ;; esac; done
	rm -f "$wd/dev" "$wd/reboot.called" "$wd/sys/timeout" "$wd/written"
	echo "1000.50 7.00" >"$wd/uptime"
	printf '%s\n' "$wd_stamp0" >"$wd/stamp"
	[ "$to" = - ] || echo "$to" >"$wd/sys/timeout"
	shift 3
	if [ "$sw" = 1 ]; then
		env PATH="$wd/bin:$PATH" WD_DIR="$wd" RESCUE_CMDLINE="$wd/cmdline" RESCUE_WDOG_DEV="$wd/dev" \
			RESCUE_WDOG_SYS="$wd/sys" RESCUE_UPTIME="$wd/uptime" RESCUE_WDOG_STAMP="$wd/stamp" RESCUE_WDOG_WRITTEN="$wd/written" "$@" \
			"${wsh[@]}" "$init" --wdog-feed 2>"$wd/err"
	else
		env -u RESCUE_TEST_HOST PATH="$wd/bin:$PATH" WD_DIR="$wd" RESCUE_CMDLINE="$wd/cmdline" RESCUE_WDOG_DEV="$wd/dev" \
			RESCUE_WDOG_SYS="$wd/sys" RESCUE_UPTIME="$wd/uptime" RESCUE_WDOG_STAMP="$wd/stamp" RESCUE_WDOG_WRITTEN="$wd/written" "$@" \
			"${wsh[@]}" "$init" --wdog-feed 2>"$wd/err"
	fi
	WD_RC=$?
	WD_ERR=$(<"$wd/err")
	WD_FEED=""
	[ ! -f "$wd/dev" ] || WD_FEED=$(<"$wd/dev")
	WD_PETS=${#WD_FEED}
	read -r u _ <"$wd/uptime"
	u=${u%%.*}
	WD_RAN=$((u - 1000))
	WD_REBOOT=""
	[ ! -f "$wd/reboot.called" ] || WD_REBOOT=$(<"$wd/reboot.called")
}
# wd_clean: the feed holds bytes, none of them "V" (the magic close), all of
# them the one feed byte.
wd_clean() { [ -n "$WD_FEED" ] && lacks "$WD_FEED" V && [ -z "${WD_FEED//./}" ]; }

# (a) the hard deadline: activity all along, feeding stops at 600 s
wd_run 1 "console=ttyLP0,115200 rescue.deadline=600 rescue.idle=21600" 60 WD_ACTIVE_UNTIL=999999
ok "wdog: the deadline ends with the test switch's reboot status 3 (got $WD_RC)" test "$WD_RC" -eq 3
ok "wdog: the timeout's quarter is the feed interval" has "$WD_ERR" "timeout 60 s, feeding every 15 s"
ok "wdog: the deadline is read from the command line" has "$WD_ERR" "watchdog: rescue.deadline 600 s"
ok "wdog: the deadline is logged" has "$WD_ERR" "rescue.deadline 600 s passed"
ok "wdog: feeding stopped is logged" has "$WD_ERR" "feeding stopped, the watchdog resets the board"
ok "wdog: the test switch does not reboot" has "$WD_ERR" "reboot (test: not rebooting)"
ok "wdog: 40 feeds every 15 s up to the deadline (got $WD_PETS)" test "$WD_PETS" -eq 40
ok "wdog: feeding stopped at 600 s (got $WD_RAN)" test "$WD_RAN" -eq 600
ok "wdog: no V (magic close) is ever written" wd_clean

# (b) no activity after the start: feeding stops at rescue.idle
wd_run 1 "rescue.deadline=86400 rescue.idle=300" 60
ok "wdog: a stale stamp ends with status 3 (got $WD_RC)" test "$WD_RC" -eq 3
ok "wdog: the idle limit is logged" has "$WD_ERR" "no activity for rescue.idle 300 s"
ok "wdog: 20 feeds up to the idle limit (got $WD_PETS)" test "$WD_PETS" -eq 20
ok "wdog: a stale stamp: no V is written" wd_clean

# (b2) review P1: once a chunk is written to the eMMC (the written marker,
# here from 1100 s on) the idle limit no longer applies: activity stops at
# 1200, and feeding goes on to rescue.deadline 3000 instead of stopping at
# 1500, so a dropped client can reconnect to a half-written board.
wd_run 1 "rescue.deadline=3000 rescue.idle=300" 60 WD_ACTIVE_UNTIL=1200 WD_WRITTEN_AT=1100
ok "wdog: written: the deadline ends with status 3 (got $WD_RC)" test "$WD_RC" -eq 3
ok "wdog: written: the idle limit stops applying, logged" has "$WD_ERR" "the eMMC is being written: rescue.idle no longer applies"
ok "wdog: written: no idle stop" lacks "$WD_ERR" "no activity for rescue.idle"
ok "wdog: written: feeding stops at rescue.deadline 3000 s (got $WD_RAN)" test "$WD_RAN" -eq 3000
ok "wdog: written: the deadline is logged" has "$WD_ERR" "rescue.deadline 3000 s passed"
ok "wdog: written: no V is written" wd_clean
# The same run without the marker stops at the idle limit, 300 s after the
# last activity.
wd_run 1 "rescue.deadline=3000 rescue.idle=300" 60 WD_ACTIVE_UNTIL=1200
ok "wdog: not written: feeding stops at the idle limit (got $WD_RAN)" test "$WD_RAN" -eq 495

# (c) activity until 2000 s on the clock, then none: the idle limit counts
# from the last touch (1990), so feeding stops at 2290
wd_run 1 "rescue.deadline=86400 rescue.idle=300" 60 WD_ACTIVE_UNTIL=2000
ok "wdog: activity then none ends with status 3" test "$WD_RC" -eq 3
ok "wdog: activity keeps feeding, the idle limit counts from the last touch (got $WD_RAN)" test "$WD_RAN" -eq 1290
ok "wdog: activity then none: 86 feeds (got $WD_PETS)" test "$WD_PETS" -eq 86
ok "wdog: activity then none: the idle limit is logged" has "$WD_ERR" "no activity for rescue.idle 300 s"

# (d) a stamp that is not a number, or lies ahead of the clock, is no activity
for s in abc 999999 -5 ""; do
	wd_stamp0=$s
	wd_run 1 "rescue.deadline=86400 rescue.idle=300" 600
	ok "wdog: stamp '$s' is no activity: feeding stops at 300 s (got $WD_RAN)" test "$WD_RAN" -eq 300
done
wd_stamp0=1000

# (e) out-of-range and malformed values use the defaults, never "feed forever"
for v in rescue.deadline=abc rescue.deadline=60 rescue.deadline=99999999 rescue.deadline=0600 rescue.deadline= rescue.deadline ""; do
	wd_run 1 "$v rescue.idle=300" 60
	ok "wdog: '$v' uses the default 28800 s" has "$WD_ERR" "rescue.deadline 28800 s (default)"
	ok "wdog: '$v': the idle limit still stops feeding at 300 s (got $WD_RAN)" test "$WD_RAN" -eq 300
done
for v in rescue.idle=abc rescue.idle=100 rescue.idle=99999 rescue.idle=0300 rescue.idle= rescue.idle ""; do
	wd_run 1 "rescue.deadline=600 $v" 60
	ok "wdog: '$v' uses the default 1800 s" has "$WD_ERR" "rescue.idle 1800 s (default)"
	ok "wdog: '$v': the deadline still stops feeding at 600 s (got $WD_RAN)" test "$WD_RAN" -eq 600
done
wd_run 1 "rescue.idle=99999" 60
ok "wdog: an out-of-range idle limit stops feeding at the default 1800 s (got $WD_RAN)" test "$WD_RAN" -eq 1800
wd_run 1 "rescue.deadline=86400 rescue.idle=21600" 600
ok "wdog: rescue.deadline 86400 is in range" has "$WD_ERR" "watchdog: rescue.deadline 86400 s"
ok "wdog: rescue.idle 21600 is in range (got $WD_RAN)" test "$WD_RAN" -eq 21600

# (f) the feed interval: a quarter of the timeout, at least 1 s, 1 s unread
wd_run 1 "rescue.deadline=600 rescue.idle=300" 8
ok "wdog: timeout 8 feeds every 2 s" has "$WD_ERR" "timeout 8 s, feeding every 2 s"
ok "wdog: timeout 8: 150 feeds (got $WD_PETS)" test "$WD_PETS" -eq 150
wd_run 1 "rescue.deadline=600 rescue.idle=300" 2
ok "wdog: timeout 2 feeds every 1 s" has "$WD_ERR" "timeout 2 s, feeding every 1 s"
for t in - abc 0; do
	wd_run 1 "rescue.deadline=600 rescue.idle=300" "$t"
	ok "wdog: timeout '$t' feeds every 1 s" has "$WD_ERR" "timeout unreadable: feeding every 1 s"
	ok "wdog: timeout '$t': 300 feeds (got $WD_PETS)" test "$WD_PETS" -eq 300
done

# (g) without the test switch: reboot -f once (the soft path)
wd_run 0 "rescue.deadline=600 rescue.idle=300" 60
ok "wdog: without the test switch reboot -f is called once" test "$WD_REBOOT" = "reboot -f"
ok "wdog: a reboot -f that returns gives status 4" test "$WD_RC" -eq 4
ok "wdog: without the test switch: no V is written" wd_clean

# (h) nothing to arm: the feeder says so and ends, the rescue runs on
wd_run 1 "rescue.idle=300" 60 RESCUE_WDOG_DEV="$wd/none/watchdog"
ok "wdog: a device that cannot be opened gives status 1" test "$WD_RC" -eq 1
ok "wdog: a device that cannot be opened is logged" has "$WD_ERR" "cannot open $wd/none/watchdog: NOT ARMED"
ok "wdog: a device that cannot be opened calls no reboot" lacks "$WD_ERR" "reboot"
# The board runs init under busybox ash: the same failed open there. A host
# without busybox fails; the image make test runs in is Alpine, which has it.
if command -v busybox >/dev/null 2>&1 && busybox sh -c : 2>/dev/null; then
	wd_run 1 "rescue.idle=300" 60 RESCUE_WDOG_DEV="$wd/none/watchdog" WD_SH="busybox sh"
	ok "wdog: busybox ash: a device that cannot be opened gives status 1 (got $WD_RC)" test "$WD_RC" -eq 1
	ok "wdog: busybox ash: a device that cannot be opened is logged" has "$WD_ERR" "cannot open $wd/none/watchdog: NOT ARMED"
	ok "wdog: busybox ash: a device that cannot be opened calls no reboot" lacks "$WD_ERR" "reboot"
else
	fail "wdog: busybox ash" "busybox (with its sh applet) is required and is not on PATH"
fi
wd_run 1 "rescue.idle=300" 60 RESCUE_UPTIME="$wd/none/uptime"
ok "wdog: a clock that cannot be read gives status 1" test "$WD_RC" -eq 1
ok "wdog: a clock that cannot be read is logged" has "$WD_ERR" "cannot read the clock"
ok "wdog: a clock that cannot be read opens no device" test ! -e "$wd/dev"

# (i) main starts the feeder before the modules and the network wait, the
# real boot resets its seams, and busybox's watchdog applet (which writes "V"
# when stopped) is not in the initramfs
init_text=$(<"$init")
main_text=${init_text#*$'\nmain() {\n'}
ok "wdog: main starts the feeder" has "$main_text" "sh \"\$0\" --wdog-feed"
ok "wdog: main starts the feeder before load_modules" has "${main_text%%$'\tload_modules'*}" '--wdog-feed'
ok "wdog: main starts the feeder before the network wait" has "${main_text%%until net_wait*}" '--wdog-feed'
boot_text=${init_text#*$'\nboot_env() {\n'}
boot_text=${boot_text%%$'\n}'*}
for s in RESCUE_WDOG_DEV=/dev/watchdog RESCUE_WDOG_SYS=/sys/class/watchdog/watchdog0 RESCUE_UPTIME=/proc/uptime RESCUE_WDOG_STAMP=/tmp/rescue.active RESCUE_WDOG_WRITTEN=/tmp/rescue.written; do
	ok "wdog: boot_env resets $s" has "$boot_text" "$s"
done
# The applet list of build-initramfs.sh (applets = ("..." "...").split()),
# word by word: none of them is watchdog, however it is spelled in the list.
bi_text=$(<"$root/scripts/board-rescue/build-initramfs.sh")
bi_applets=${bi_text#*$'\napplets = ('}
bi_applets=${bi_applets%%').split()'*}
bi_applets=${bi_applets//[\"\'(),]/ }
no_watchdog_applet() {
	local w
	for w in $bi_applets; do
		case $w in *watchdog*) return 1 ;; esac
	done
}
ok "wdog: the initramfs applet list was found" has " $bi_applets " " insmod "
ok "wdog: the initramfs has no busybox watchdog applet" no_watchdog_applet
ok "wdog: build-initramfs.sh never names a watchdog applet link" lacks "$bi_text" "bin/watchdog"

# --- load_modules (row 382, board finding F5) ----------------------------------
# init --load-modules with a stub insmod that records its argument and fails
# for the second module.
lm=$tmp/lm
mkdir -p "$lm/bin" "$lm/mods" "$lm/none"
# shellcheck disable=SC2016 # the stub's own variables
printf '%s\n' '#!/bin/sh' 'echo "$1" >>"$LM_LOG"' 'case $1 in *02-b.ko) exit 7 ;; esac' >"$lm/bin/insmod"
chmod +x "$lm/bin/insmod"
printf '01-a.ko\n02-b.ko\n03-c.ko\n' >"$lm/mods/order"
rm -f "$lm/log"
out=$(PATH="$lm/bin:$PATH" LM_LOG="$lm/log" RESCUE_MOD_DIR="$lm/mods" sh "$init" --load-modules 2>&1)
ok "load_modules: three insmod calls in order" test "$(cat "$lm/log" 2>/dev/null)" = "$lm/mods/01-a.ko
$lm/mods/02-b.ko
$lm/mods/03-c.ko"
ok "load_modules: a loaded module is logged" has "$out" "module 01-a.ko loaded"
ok "load_modules: the failure is logged with its status" has "$out" "module 02-b.ko failed: 7"
ok "load_modules: the next module still loads" has "$out" "module 03-c.ko loaded"
rm -f "$lm/log"
out=$(PATH="$lm/bin:$PATH" LM_LOG="$lm/log" RESCUE_MOD_DIR="$lm/none" sh "$init" --load-modules 2>&1)
ok "load_modules: no order file, no insmod call" test ! -e "$lm/log"
ok "load_modules: no order file is logged" has "$out" "no driver modules to load"

# --- the keep-alive dies with its handler ----------------------------------
# A hash keeps the stamp fresh with a background loop (wdog_keepalive_start)
# while it reads. The loop must die with its handler, or a handler killed
# mid-hash would keep the board's watchdog fed until rescue.deadline. A
# listener runs the real handler with a 1 s keep-alive and a 4 s connection
# life; a head stub stalls the hash of mmcblk0 for 30 s, so the connection
# watchdog kills the handler (by its PID, with its tree) mid-hash. A sleep
# stub records the loop's PID (the parent of every 1 s sleep).
# ka_up: the clock's whole seconds.
ka_up() {
	local u
	read -r u _ </proc/uptime
	echo "${u%%.*}"
}
# ka_alive <pid>: <pid> runs (a zombie is dead).
ka_alive() {
	local st
	[ -n "$1" ] && [ -r "/proc/$1/stat" ] || return 1
	read -r _ _ st _ <"/proc/$1/stat" 2>/dev/null || return 1
	[ "$st" != Z ]
}
# ka_run <init>: one stalled hash through a listener of <init>. Sets KA_U0
# (the clock before the request), KA_S1 (the stamp right after the drop),
# KA_S2 (the stamp 3 s later), KA_LOOP (the loop's PID), KA_LOOP_ALIVE (yes
# or no, right after the drop) and KA_HEAD (the stalled head's PID).
ka_run() {
	local pid p kb=$tmp/kabin rs rh
	rs=$(command -v sleep) rh=$(command -v head)
	rm -rf "$kb" "$tmp/ka.ram" "$tmp/ka.active" "$tmp/ka.loop" "$tmp/ka.head" "$tmp/kaport" "$tmp/kaport.rc"
	mkdir -p "$kb" "$tmp/ka.ram"
	# shellcheck disable=SC2016 # the stubs' own variables
	printf '#!/bin/sh\n[ "$1" != 1 ] || echo "$PPID" >>"%s"\nexec "%s" "$@"\n' "$tmp/ka.loop" "$rs" >"$kb/sleep"
	# shellcheck disable=SC2016 # the stubs' own variables
	printf '#!/bin/sh\ncase $3 in */mmcblk0) echo "$$" >"%s"; exec "%s" 30 </dev/null ;; esac\nexec "%s" "$@"\n' "$tmp/ka.head" "$rs" "$rh" >"$kb/head"
	chmod +x "$kb/sleep" "$kb/head"
	PATH="$kb:$PATH" RESCUE_WDOG_KEEPALIVE_SECS=1 RESCUE_AUTH_SECS=2 RESCUE_LIFE_SECS=4 \
		RESCUE_DEV_DIR=$dev RESCUE_SYS_DIR=$sys RESCUE_KEY_FILE=$bkey RESCUE_TMP_DIR=$tmp/ka.ram \
		RESCUE_UPTIME=/proc/uptime RESCUE_WDOG_STAMP=$tmp/ka.active \
		python3 -I "$tmp/listener.py" "$1" "$tmp/kaport" 2>"$tmp/ka.err" &
	pid=$!
	KA_U0="" KA_S1="" KA_S2="" KA_LOOP="" KA_LOOP_ALIVE="" KA_HEAD=""
	if p=$(wait_portfile "$tmp/kaport"); then
		KA_U0=$(ka_up)
		rqp "$p" "hash mmcblk0 100000" >/dev/null 2>&1
		read -r KA_LOOP <"$tmp/ka.loop" 2>/dev/null
		read -r KA_HEAD <"$tmp/ka.head" 2>/dev/null
		KA_S1=$(cat "$tmp/ka.active" 2>/dev/null)
		if ka_alive "$KA_LOOP"; then KA_LOOP_ALIVE=yes; else KA_LOOP_ALIVE=no; fi
		sleep 3
		KA_S2=$(cat "$tmp/ka.active" 2>/dev/null)
	fi
	# A loop or head left behind (the negative case) is stopped by its PID.
	if ka_alive "$KA_LOOP"; then kill "$KA_LOOP" 2>/dev/null; fi
	if ka_alive "$KA_HEAD"; then kill "$KA_HEAD" 2>/dev/null; fi
	kill "$pid" 2>/dev/null
	wait "$pid" 2>/dev/null
	return 0
}
keepalive_dies_with_handler() {
	local src needle
	ka_run "$init"
	ok "keep-alive: the listener ran the hash" test -n "$KA_U0"
	ok "keep-alive: the hash was dropped by the connection watchdog" has "$(<"$tmp/ka.err")" "command still running after 4 s: dropping the connection"
	ok "keep-alive: the loop ran (its PID was recorded)" test -n "$KA_LOOP"
	ok "keep-alive: the loop refreshed the stamp while the hash ran" test "${KA_S1:-0}" -ge $((KA_U0 + 2))
	ok "keep-alive: the loop is gone once the handler is killed" test "$KA_LOOP_ALIVE" = no
	ok "keep-alive: the stamp goes stale after the kill" test "$KA_S2" = "$KA_S1"
	# Negative: a watchdog that kills only the handler, not its tree, leaves
	# the loop running, and the same checks fail.
	src=$(<"$init")
	# shellcheck disable=SC2016 # init's text
	needle='for p in $(tree "$2"); do'
	# shellcheck disable=SC2016 # init's text
	printf '%s\n' "${src/"$needle"/'for p in "$2"; do'}" >"$tmp/init-no-tree"
	ok "negative: the copy without the tree kill differs from init" test "$(<"$tmp/init-no-tree")" != "$src"
	ka_run "$tmp/init-no-tree"
	ok "negative: without the tree kill the loop outlives its handler" test "$KA_LOOP_ALIVE" = yes
	ok "negative: without the tree kill the stamp keeps moving" test "${KA_S2:-0}" -gt "${KA_S1:-0}"
}
keepalive_dies_with_handler

if [ "$FAILS" -ne 0 ]; then
	echo "board_rescue_test: $FAILS failed"
	exit 1
fi
echo "board_rescue_test: all passed"

#!/usr/bin/env bash
# scripts/ima-capture.sh: the board side of the IMA capture (#284, slice 3 of
# docs/plans/284.md). No board and no real ssh: a fake ssh on PATH answers each
# remote step from a synthetic fixture written at run time and keeps every
# remote script it is fed, so the test can judge what would run on a board.
# The single-quoted strings are remote sh source and patterns, expanded later or never.
# shellcheck disable=SC2016
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

cd "$ROOT" || exit 1
CAPS=scripts/ima-capture.sh
T=$TMP_ROOT
rnd() { od -An -N16 -tx1 /dev/urandom | tr -d ' \n'; }
sha() { python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$1"; }

# --- the fixture: what a good board answers ---
R=$T/rootfs
mkdir -p "$R/usr/bin" "$R/etc/xkms"
printf 'xkmsd %s\n' "$(rnd)" >"$R/usr/bin/xkmsd"
printf 'listen: %s\n' "$(rnd)" >"$R/etc/xkms/xkmsd.yaml"
python3 -I scripts/ima-log-check.py manifest "$R" >"$T/manifest" || exit 1
EDIT=/run/ima-edit.Ab12Cd/true
printf 'edited %s\n' "$(rnd)" >"$T/edited"
cat >"$T/gen.py" <<'EOF'
import hashlib, struct, sys
asc_path, bin_path, *rest = sys.argv[1:]
asc, binv = [], b""
for spec in rest:
    if spec == "boot_aggregate":
        path, fd = spec, bytes(32)
    else:
        path, _, src = spec.partition("=")
        fd = hashlib.sha256(open(src, "rb").read()).digest()
    d = b"sha256:\0" + fd
    n = path.encode() + b"\0"
    data = struct.pack("<I", len(d)) + d + struct.pack("<I", len(n)) + n
    td = hashlib.sha1(data).digest()
    asc.append(f"10 {td.hex()} ima-ng sha256:{fd.hex()} {path}\n")
    binv += struct.pack("<I", 10) + td + struct.pack("<I", 6) + b"ima-ng" + struct.pack("<I", len(data)) + data
open(asc_path, "w").write("".join(asc))
open(bin_path, "wb").write(binv)
EOF
F=$T/fix
mkdir -p "$F"
while IFS= read -r line; do
	case $line in
	IMA*=n) printf '# CONFIG_%s is not set\n' "${line%%=*}" ;;
	IMA*=*) printf 'CONFIG_%s\n' "$line" ;;
	esac
done <platform-image/kernel-required.txt >"$F/config"
printf '# CONFIG_EVM is not set\nCONFIG_INTEGRITY=y\n' >>"$F/config"
printf '[    1.000000] ima: %s\n[    2.500000] systemd[1]: %s\n' 'No TPM chip found, activating TPM-bypass!' \
	'Successfully loaded the IMA custom policy /etc/ima/ima-policy.' >"$F/dmesg"
while IFS= read -r line; do
	line=${line%%#*}
	# The kernel prints the FILE_MMAP hook as MMAP_CHECK.
	[ -n "${line// /}" ] && printf '%s\n' "${line/func=FILE_MMAP/func=MMAP_CHECK}"
done <platform-image/recipes-security/ima/files/ima-policy >"$F/policy"
python3 "$T/gen.py" "$F/ascii" "$F/binary" boot_aggregate "/usr/bin/xkmsd=$R/usr/bin/xkmsd" \
	"/etc/xkms/xkmsd.yaml=$R/etc/xkms/xkmsd.yaml" "$EDIT=$T/edited" || exit 1
echo 4 >"$F/count"
echo 0 >"$F/violations"
echo '123.45 400.00' >"$F/uptime"
echo 'Startup finished in 2.000s (kernel) + 5.000s (userspace) = 7.000s' >"$F/boot-time"
printf 'path=%s\nsha256=%s\nstatus=0\n' "$EDIT" "$(sha "$T/edited")" >"$F/edited-run"

# The fake ssh. FAKE_FAIL=<key> fails that step; FAKE_NO_TMPFS=1 fails the edited
# run as a board without an exec tmpfs does; FAKE_NO_SYSFS=<bank...> has no
# sysfs PCR file for those banks; FAKE_NO_TPM2=1 has no tpm2_pcrread;
# $FAKE_DIR/counts, when present, gives one count per read, then the fixture's.
B=$T/bin
mkdir -p "$B"
cat >"$B/ssh" <<'EOF'
#!/usr/bin/env bash
n=$(($(cat "$FAKE_DIR/n" 2>/dev/null || echo 0) + 1))
echo "$n" >"$FAKE_DIR/n"
s=$(cat)
printf '%s\n' "$s" >"$FAKE_DIR/cmd.$n"
echo "ssh $*" >>"$FAKE_DIR/log"
SEC=/sys/kernel/security/ima
zeros() { local i z=''; for ((i = 0; i < $1; i++)); do z="${z}0"; done; printf '%s\n' "$z"; }
case $s in
*"# ima-capture: the edited run"*) k=edited-run ;;
"gzip -dc /proc/config.gz") k=config ;;
dmesg) k=dmesg ;;
"cat $SEC/policy") k=policy ;;
"systemd-analyze time") k=boot-time ;;
"cat /sys/class/tpm/tpm0/pcr-sha1/10") k=sysfs-sha1 ;;
"cat /sys/class/tpm/tpm0/pcr-sha256/10") k=sysfs-sha256 ;;
"tpm2_pcrread sha1:10") k=tpm2-sha1 ;;
"tpm2_pcrread sha256:10") k=tpm2-sha256 ;;
"cat $SEC/runtime_measurements_count") k=count ;;
"cat $SEC/ascii_runtime_measurements") k=ascii ;;
"cat $SEC/binary_runtime_measurements") k=binary ;;
"cat $SEC/violations") k=violations ;;
"cat /proc/uptime") k=uptime ;;
*)
	echo "REMOTE unexpected" >>"$FAKE_DIR/log"
	exit 99
	;;
esac
echo "REMOTE $k" >>"$FAKE_DIR/log"
case " ${FAKE_FAIL:-} " in *" $k "*) echo "fake: $k fails" >&2; exit 1 ;; esac
case $k in
edited-run) [ -z "${FAKE_NO_TMPFS:-}" ] || { echo "no tmpfs permits exec" >&2; exit 3; } ;;
sysfs-*)
	case " ${FAKE_NO_SYSFS:-} " in *" ${k#sysfs-} "*) echo "cat: no such file" >&2; exit 1 ;; esac
	if [ "$k" = sysfs-sha1 ]; then zeros 40; elif [ -n "${FAKE_PCR256:-}" ]; then echo "$FAKE_PCR256"; else zeros 64; fi
	exit 0
	;;
tpm2-*)
	[ -z "${FAKE_NO_TPM2:-}" ] || { echo "sh: tpm2_pcrread: not found" >&2; exit 127; }
	b=${k#tpm2-}
	printf '  %s:\n    10: 0x%s\n' "$b" "$(if [ "$b" = sha1 ]; then zeros 40; else zeros 64; fi)"
	exit 0
	;;
count)
	if [ -s "$FAKE_DIR/counts" ]; then
		head -n 1 "$FAKE_DIR/counts"
		tail -n +2 "$FAKE_DIR/counts" >"$FAKE_DIR/counts.n"
		mv "$FAKE_DIR/counts.n" "$FAKE_DIR/counts"
		exit 0
	fi
	;;
esac
cat "$FAKE_FIX/$k"
EOF
chmod +x "$B/ssh"
unset IMA_TARGET_SSH_OPTS

# capture <name> [VAR=value...]: run the script against the fake board into
# $T/<name>; the fake's records in $T/<name>.ssh.
capture() {
	local name=$1
	shift
	rm -rf "${T:?}/$name" "${T:?}/$name.ssh"
	mkdir -p "$T/$name.ssh"
	run env PATH="$B:$PATH" FAKE_DIR="$T/$name.ssh" FAKE_FIX="$F" IMA_TARGET_HOST=root@board.invalid \
		IMA_CAPTURE="$T/$name" "$@" bash "$CAPS"
}
TABLE=(config dmesg policy ascii_runtime_measurements binary_runtime_measurements pcr10-sha1
	pcr10-sha256 count violations uptime boot-time edited-run)
has_all() {
	local f
	for f in "${TABLE[@]}"; do [ -s "$1/$f" ] || return 1; done
}
remote_keys() { sed -n 's/^REMOTE //p' "$1/log" | tr '\n' ' '; }
absent() {
	local f
	for f; do [ ! -e "$f" ] || return 1; done
}
present() {
	local f
	for f; do [ -s "$f" ] || return 1; done
}
has_line() { grep -qx -- "$1" <<<"$OUT"; }
leftovers() { [ -z "$(find "$1" -name '*.part')" ]; }

# allowed <dir>: every remote script the fake was fed is either one read
# command (one line, an allowed first word, no redirection, chaining or
# substitution) or the edited run, which writes nowhere but its own tmpfs copy.
allowed() {
	local c s w r ok=0
	for c in "$1"/cmd.*; do
		s=$(cat "$c")
		if [[ $s == "# ima-capture: the edited run"* ]]; then
			if grep -Eq '(^|[^[:alnum:]_/.-])(remount|umount|mount|systemctl|service|dd|mmc|fw_setenv|reboot|poweroff|kill|pkill|tee|insmod|modprobe|sync|tpm2_[a-z]+)([[:space:]]|$)' "$c"; then
				echo "forbidden command in the edited run: $c" >&2
				ok=1
			fi
			while IFS= read -r r; do
				case $r in
				'>&2' | '>>"$w/true"') ;;
				*) echo "edited run redirects to $r: $c" >&2 && ok=1 ;;
				esac
			done < <(grep -oE '>+[^[:space:];)]*' "$c")
			grep -q 'rm -rf "$w"' "$c" || { echo "edited run does not remove its copy" >&2 && ok=1; }
			continue
		fi
		if [ "$(wc -l <"$c")" -ne 1 ]; then
			echo "more than one line: $c" >&2
			ok=1
			continue
		fi
		case $s in *'>'* | *'<'* | *';'* | *'|'* | *'&'* | *'$('* | *'`'*)
			echo "shell syntax in a read: $s" >&2
			ok=1
			continue
			;;
		esac
		w=${s%% *}
		case $w in
		cat | dmesg | systemd-analyze | gzip | tpm2_pcrread) ;;
		*) echo "not an allowed read: $s" >&2 && ok=1 ;;
		esac
		case $w:$s in
		cat:*' /sys/'* | cat:*' /proc/uptime' | gzip:'gzip -dc /proc/config.gz' | dmesg:dmesg | \
			systemd-analyze:'systemd-analyze time' | \
			tpm2_pcrread:'tpm2_pcrread sha'*':10') ;;
		*) echo "not an allowed read: $s" >&2 && ok=1 ;;
		esac
	done
	return "$ok"
}

# --- the good board ---
capture good
check "the good board: exit 0" 0 "wrote the capture to $T/good"
expect "the good board: every file of the table" has_all "$T/good"
expect "the good board: no journal file" [ ! -e "$T/good/journal" ]
expect "the good board: no part files left" leftovers "$T/good"
expect "the good board: only allowed remote commands" allowed "$T/good.ssh"
expect "the good board: every ssh is BatchMode to sh -s" \
	bash -c '! grep -v -e "BatchMode=yes -o ConnectTimeout=15 -- root@board.invalid sh -s\$" "$1" | grep -q "^ssh "' _ "$T/good.ssh/log"
expect "the good board: no unexpected remote step" bash -c '! grep -q "REMOTE unexpected" "$1"' _ "$T/good.ssh/log"
keys=$(remote_keys "$T/good.ssh")
expect "the good board: the lists are read after the edited run, count around them, violations after" \
	[ "${keys#*edited-run count ascii binary count violations }" != "$keys" ]
expect "the good board: sysfs PCR files used, tpm2_pcrread not" bash -c '[[ $1 != *tpm2* ]]' _ "$keys"
expect "the good board: the binary list is copied byte for byte" cmp -s "$F/binary" "$T/good/binary_runtime_measurements"
expect "the good board: the sha256 PCR is lowercase hex" grep -qx '[0-9a-f]\{64\}' "$T/good/pcr10-sha256"
expect "the good board: edited-run as answered" cmp -s "$F/edited-run" "$T/good/edited-run"
expect "the good board: the capture step writes no fuse file" [ ! -e "$T/good/fuses-before.txt" ] && [ ! -e "$T/good/fuses-after.txt" ]
# Test images boot from microSD or a serial download to RAM, observation
# only, and no fuse word changes (owner decision 1873, queue item 457). Check 8
# confirms it from two read-only fuse reads of the boot loader prompt, before
# and after the run, which the operator copies in after the capture;
# synthetic words here.
printf '# synthetic fixture: not a reading of any board\nword 0: 0x%s\nword 1: 0x%s\n' \
	00000000 00000000 >"$T/fuses-before.txt"
cp "$T/fuses-before.txt" "$T/fuses-after.txt"
cp "$T/fuses-before.txt" "$T/fuses-after.txt" "$T/good/"
run env IMA_CAPTURE="$T/good" IMA_MANIFEST="$T/manifest" python3 -I scripts/ima-capture-check.py
check "the good capture passes ima-capture-check" 0 "PASS 3 policy" "PASS 7 edited-run" "PASS 8 fuses-unchanged"
run env -u MAKEFLAGS -u MAKELEVEL make -C "$ROOT" -s --no-print-directory ima-capture-check \
	IMA_CAPTURE="$T/good" IMA_MANIFEST="$T/manifest"
check "the good capture passes make ima-capture-check" 0 "PASS 1 config" "PASS 7 edited-run"

# --- the host is refused before any ssh ---
for h in unset '' -oProxyCommand=x '-x' 'root@a b'; do
	rm -rf "$T/h.ssh" "$T/h"
	mkdir -p "$T/h.ssh"
	if [ "$h" = unset ]; then
		run env -u IMA_TARGET_HOST PATH="$B:$PATH" FAKE_DIR="$T/h.ssh" FAKE_FIX="$F" IMA_CAPTURE="$T/h" bash "$CAPS"
	else
		run env PATH="$B:$PATH" FAKE_DIR="$T/h.ssh" FAKE_FIX="$F" IMA_TARGET_HOST="$h" IMA_CAPTURE="$T/h" bash "$CAPS"
	fi
	check "host '$h': exit 2" 2 "set IMA_TARGET_HOST"
	expect "host '$h': no ssh ran" [ ! -e "$T/h.ssh/log" ]
	expect "host '$h': no capture directory" [ ! -e "$T/h" ]
done
rm -rf "$T/h.ssh"
mkdir -p "$T/h.ssh"
run env -u IMA_CAPTURE PATH="$B:$PATH" FAKE_DIR="$T/h.ssh" FAKE_FIX="$F" IMA_TARGET_HOST=root@board.invalid bash "$CAPS"
check "no IMA_CAPTURE: exit 2" 2 "set IMA_CAPTURE"
expect "no IMA_CAPTURE: no ssh ran" [ ! -e "$T/h.ssh/log" ]
run env PATH="$B:$PATH" FAKE_DIR="$T/h.ssh" FAKE_FIX="$F" IMA_TARGET_HOST=root@board.invalid IMA_CAPTURE="$T/good" bash "$CAPS"
check "a non-empty IMA_CAPTURE is refused" 2 "is not empty"
expect "a non-empty IMA_CAPTURE: no ssh ran" [ ! -e "$T/h.ssh/log" ]

# --- the ssh options reach ssh, split into words ---
capture opts IMA_TARGET_SSH_OPTS="-p 2222 -o StrictHostKeyChecking=yes"
check "IMA_TARGET_SSH_OPTS: exit 0" 0
expect "IMA_TARGET_SSH_OPTS: passed before the host" grep -q -- '-p 2222 -o StrictHostKeyChecking=yes -- root@board.invalid sh -s' "$T/opts.ssh/log"

# --- a remote step that fails leaves its file out ---
for spec in dmesg:dmesg config:config policy:policy boot-time:boot-time \
	violations:violations uptime:uptime edited-run:edited-run; do
	k=${spec%%:*} f=${spec#*:}
	capture "fail-$k" FAKE_FAIL="$k"
	check "$k fails: exit 1, named" 1 "$f left out" "incomplete capture"
	expect "$k fails: $f not written" [ ! -e "$T/fail-$k/$f" ]
	expect "$k fails: no part files left" leftovers "$T/fail-$k"
	expect "$k fails: the other files written" present "$T/fail-$k/count" "$T/fail-$k/pcr10-sha256"
done
capture fail-ascii FAKE_FAIL=ascii
check "the ASCII list fails: exit 1, lists and count left out" 1 "ascii_runtime_measurements left out" \
	"binary_runtime_measurements left out" "count left out"
expect "the ASCII list fails: no list, no count" absent "$T/fail-ascii/ascii_runtime_measurements" \
	"$T/fail-ascii/binary_runtime_measurements" "$T/fail-ascii/count"
expect "the ASCII list fails: violations still read" [ -s "$T/fail-ascii/violations" ]
capture fail-binary FAKE_FAIL=binary
check "the binary list fails: exit 1" 1 "binary_runtime_measurements left out"
expect "the binary list fails: no part files left" leftovers "$T/fail-binary"
capture fail-count FAKE_FAIL=count
check "the count fails: exit 1, count left out" 1 "count left out"
expect "the count fails: no count file" [ ! -e "$T/fail-count/count" ]
expect "the count fails: tried a bounded number of times" [ "$(grep -c '^REMOTE ascii' "$T/fail-count.ssh/log")" -eq 5 ]
capture down FAKE_FAIL="config dmesg policy boot-time sysfs-sha1 sysfs-sha256 tpm2-sha1 tpm2-sha256 edited-run count ascii binary violations uptime"
check "nothing answers: exit 1" 1 "incomplete capture"
expect "nothing answers: the capture directory is empty" [ -z "$(ls -A "$T/down")" ]

# --- the PCR sources ---
capture tpm2 FAKE_NO_SYSFS="sha1 sha256"
check "no sysfs PCR files: tpm2_pcrread used, exit 0" 0
expect "no sysfs PCR files: pcr10-sha256 is one hex line" grep -qx '0\{64\}' "$T/tpm2/pcr10-sha256"
expect "no sysfs PCR files: pcr10-sha1 is one hex line" grep -qx '0\{40\}' "$T/tpm2/pcr10-sha1"
capture nopcr FAKE_NO_SYSFS="sha1 sha256" FAKE_NO_TPM2=1
check "no PCR source: exit 1, pcr10-sha256 left out" 1 "pcr10-sha256 left out" "pcr10-sha1 not written"
expect "no PCR source: no PCR files" absent "$T/nopcr/pcr10-sha256" "$T/nopcr/pcr10-sha1"
cp "$T/fuses-before.txt" "$T/fuses-after.txt" "$T/nopcr/"
run env IMA_CAPTURE="$T/nopcr" IMA_MANIFEST="$T/manifest" python3 -I scripts/ima-capture-check.py
check "no PCR source: the check reports UNKNOWN" 1 "UNKNOWN 5"
capture nosha1 FAKE_NO_SYSFS=sha1 FAKE_NO_TPM2=1
check "no sha1 bank: exit 0, pcr10-sha1 not written" 0 "pcr10-sha1 not written"
expect "no sha1 bank: no pcr10-sha1" [ ! -e "$T/nosha1/pcr10-sha1" ]

capture upper FAKE_PCR256="$(printf '%064d' 0 | sed 's/^0000/ABCD/')"
check "an uppercase sysfs PCR: exit 0" 0
expect "an uppercase sysfs PCR: stored as lowercase hex" grep -qx 'abcd0\{60\}' "$T/upper/pcr10-sha256"

# --- no exec tmpfs: no edited-run ---
capture notmpfs FAKE_NO_TMPFS=1
check "no exec tmpfs: exit 1, edited-run left out" 1 "edited-run left out"
expect "no exec tmpfs: no edited-run" [ ! -e "$T/notmpfs/edited-run" ]
expect "no exec tmpfs: the lists still read" [ -s "$T/notmpfs/ascii_runtime_measurements" ]

# --- the lists are read again until the count holds still ---
rm -rf "$T/retry" "$T/retry.ssh"
mkdir -p "$T/retry.ssh"
printf '3\n4\n4\n4\n' >"$T/retry.ssh/counts"
run env PATH="$B:$PATH" FAKE_DIR="$T/retry.ssh" FAKE_FIX="$F" IMA_TARGET_HOST=root@board.invalid IMA_CAPTURE="$T/retry" bash "$CAPS"
check "the count moved once: exit 0" 0
expect "the count moved once: the lists read twice" [ "$(grep -c '^REMOTE ascii' "$T/retry.ssh/log")" -eq 2 ]
expect "the count moved once: count is the settled one" grep -qx 4 "$T/retry/count"
rm -rf "$T/moving" "$T/moving.ssh"
mkdir -p "$T/moving.ssh"
seq 1 20 >"$T/moving.ssh/counts"
run env PATH="$B:$PATH" FAKE_DIR="$T/moving.ssh" FAKE_FIX="$F" IMA_TARGET_HOST=root@board.invalid IMA_CAPTURE="$T/moving" bash "$CAPS"
check "the count never holds: exit 1" 1 "the count moved on each of 5 reads" "capture again"
expect "the count never holds: five tries, no more" [ "$(grep -c '^REMOTE ascii' "$T/moving.ssh/log")" -eq 5 ]

# --- the edited run itself, under POSIX sh on a fake mount table ---
# The step the fake was fed, with /proc/mounts pointed at a fixture table and
# run by sh (the image has no bash): it must report the copy and remove it.
step=$(grep -l '# ima-capture: the edited run' "$T/good.ssh"/cmd.*)
mkdir -p "$T/tmpfs" "$T/noexec"
TRUE=/bin/true
[ -x "$TRUE" ] || TRUE=/usr/bin/true
sh_step() {
	printf 'proc /proc proc rw 0 0\n%s\n' "$1" >"$T/mounts"
	sed "s#</proc/mounts#<$T/mounts#" "$step" >"$T/step.sh"
	sh "$T/step.sh"
}
run sh_step "tmpfs $T/noexec tmpfs rw,nosuid,noexec 0 0
tmpfs $T/tmpfs tmpfs rw,nosuid,nodev 0 0"
check "edited run: exit 0 on an exec tmpfs" 0 "path=$T/tmpfs/ima-edit." "status=0"
cp "$TRUE" "$T/true.edited"
printf '\n' >>"$T/true.edited"
expect "edited run: sha256 is the copy with one byte appended" has_line "sha256=$(sha "$T/true.edited")"
expect "edited run: the copy is removed" [ -z "$(ls -A "$T/tmpfs")" ]
expect "edited run: the noexec tmpfs untouched" [ -z "$(ls -A "$T/noexec")" ]
run sh_step "tmpfs $T/noexec tmpfs rw,noexec 0 0
tmpfs $T/tmpfs tmpfs ro,relatime 0 0
/dev/root / ext4 rw 0 0"
check "edited run: no exec tmpfs, exit nonzero" nonzero "no tmpfs permits exec"
expect "edited run: no exec tmpfs, no path printed" bash -c '[[ $1 != *path=* ]]' _ "$OUT"
expect "edited run: no exec tmpfs, nothing written" [ -z "$(ls -A "$T/tmpfs")$(ls -A "$T/noexec")" ]
# /proc/mounts writes a space in a mount point as \040: such an entry is skipped.
mkdir -p "$T/a b"
run sh_step "tmpfs $T/a\\040b tmpfs rw,nosuid,nodev 0 0
tmpfs $T/tmpfs tmpfs rw,nosuid,nodev 0 0"
check "edited run: an escaped mount point is skipped, exit 0" 0 "path=$T/tmpfs/ima-edit." "status=0"
expect "edited run: an escaped mount point untouched" [ -z "$(ls -A "$T/a b")" ]
expect "edited run: the copy is removed after the escaped entry" [ -z "$(ls -A "$T/tmpfs")" ]
run sh_step "tmpfs $T/a\\040b tmpfs rw,nosuid,nodev 0 0"
check "edited run: only an escaped mount point, exit 3" 3 "no tmpfs permits exec"
expect "edited run: only an escaped mount point, no path printed" bash -c '[[ $1 != *path=* ]]' _ "$OUT"

# --- the make target ---
run env -u MAKEFLAGS -u MAKELEVEL -u IMA_TARGET_HOST make -C "$ROOT" -s --no-print-directory ima-capture IMA_CAPTURE="$T/mk0"
check "make ima-capture without IMA_TARGET_HOST: exit 2" 2 "set IMA_TARGET_HOST"
run env -u MAKEFLAGS -u MAKELEVEL make -C "$ROOT" -s --no-print-directory ima-capture IMA_TARGET_HOST=-oProxyCommand=x IMA_CAPTURE="$T/mk0"
check "make ima-capture with an option as host: exit 2" 2 "set IMA_TARGET_HOST"
expect "make ima-capture refused: no capture directory" [ ! -e "$T/mk0" ]
mkdir -p "$T/mk.ssh"
run env -u MAKEFLAGS -u MAKELEVEL PATH="$B:$PATH" FAKE_DIR="$T/mk.ssh" FAKE_FIX="$F" \
	make -C "$ROOT" -s --no-print-directory ima-capture IMA_TARGET_HOST=root@board.invalid IMA_CAPTURE="$T/mk"
check "make ima-capture runs the capture" 0 "wrote the capture to $T/mk"
expect "make ima-capture: every file of the table" has_all "$T/mk"

finish

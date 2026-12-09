#!/usr/bin/env bash
# test/nxpele_ro_test.sh: scripts/ahab/nxpele-ro.sh lets only read-only nxpele
# commands through. A stub nxpele first on PATH records every call; the real
# nxpele never runs and no device is reached. Each allowed command reaches the
# stub with its arguments; every other command (the irreversible ones, an
# unknown one, a command hidden behind an option the wrapper does not know) is
# refused before nxpele starts.
set -euo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

W=$ROOT/scripts/ahab/nxpele-ro.sh
stub=$TMP_ROOT/stub
log=$TMP_ROOT/stub.log
mkdir -p "$stub" "$TMP_ROOT/empty"
{
	printf '#!/usr/bin/env bash\nlog=%q\n' "$log"
	cat <<'EOF'
printf '%s\n' "$*" >>"$log"
echo "stub nxpele: $*"
EOF
} >"$stub/nxpele"
chmod +x "$stub/nxpele"
: >"$log"

# calls: the number of calls the stub recorded so far.
calls() {
	local n=0 _
	while IFS= read -r _; do n=$((n + 1)); done <"$log"
	echo "$n"
}

# --- allowed: each reaches the stub with every argument, in order ---
allowed() { # allowed <label> <args...>
	local label=$1 before
	shift
	before=$(calls)
	run env PATH="$stub:$PATH" "$W" "$@"
	check "allowed: $label reaches nxpele" 0 "stub nxpele: $*"
	expect "allowed: $label is one call of the stub" [ "$(calls)" -eq $((before + 1)) ]
}
allowed "get-info" get-info
allowed "get-events" get-events
allowed "read-common-fuse" read-common-fuse --index 23
allowed "read-shadow-fuse" read-shadow-fuse --index 23
allowed "get-info after the port and family options" -p /dev/ttyACM9,115200 -f mimx9596 get-info
allowed "get-events after --device=uboot_serial and -v" --device=uboot_serial -v get-events
allowed "get-info after a timeout and a U-Boot prompt" -t 10000 --uboot-prompt "=> " get-info

# --- refused: never reach the stub ---
refused() { # refused <label> <args...>
	local label=$1 before
	shift
	before=$(calls)
	run env PATH="$stub:$PATH" "$W" "$@"
	check "refused: $label" 2 "nxpele-ro: refused"
	expect "refused: $label never reaches nxpele" [ "$(calls)" -eq "$before" ]
}
refused "commit" commit
refused "commit with its info argument" -p /dev/ttyACM9 commit --info nxp_srk
refused "write-fuse" write-fuse --index 23 --data 0x1
refused "write-shadow-fuse" write-shadow-fuse --index 23 --data 0x1
refused "forward-lifecycle-update" forward-lifecycle-update --lifecycle oem-closed
refused "signed-message" signed-message --binary msg.bin
refused "batch (runs commands from a file)" batch cmds.txt
refused "an unknown command" no-such-command
refused "a command in another case" GET-INFO
refused "an allowed name as the family value, then commit" -f get-info commit
refused "an allowed name as the --family= value, then commit" --family=get-info commit
refused "an option the wrapper does not know" --bogus get-info
refused "a short option with its value attached" -p/dev/ttyACM9 get-info
refused "a value option with no value" -p
refused "--help (no command)" --help
refused "no arguments"

# --- no nxpele on PATH: a clear error, rc 2 ---
# The case builds its own PATH: an empty directory and one that holds only a
# link to bash (the wrapper's interpreter, found through env), so no nxpele on
# the host can be reached. If an nxpele is reachable on that PATH all the same,
# the case cannot run its check and fails; it never skips.
bashonly=$TMP_ROOT/bashonly
mkdir -p "$bashonly"
ln -sf "$(command -v bash)" "$bashonly/bash"
nonx_path=$TMP_ROOT/empty:$bashonly
if found=$(PATH=$nonx_path command -v nxpele); then
	fail "no nxpele on PATH: the case's own PATH must reach no nxpele" "found $found"
else
	run env PATH="$nonx_path" "$W" get-info
	check "no nxpele on PATH fails naming it" 2 "nxpele-ro: no nxpele on PATH"
fi

finish

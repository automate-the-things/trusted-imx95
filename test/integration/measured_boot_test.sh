#!/usr/bin/env bash
# test/integration/measured_boot_test.sh: make measured-boot-check end to end on
# captures written at run time: a log that replays to the PCR values and a quote
# over them pass, a copy with one event altered fails, and MB_CAPTURE is a path,
# never source. Host-side only: no board, no TPM. Where openssl is not on PATH the
# captures are unsigned, and the test requires that the quote's signature is
# UNKNOWN and the check fails; test/measured_boot_check_test.sh always needs openssl
# and runs the target on a signed capture.
set -uo pipefail

# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

ACCEPTED=0
SIGNATURE="PASS quote-signature:"
SIGN=()
if ! command -v openssl >/dev/null 2>&1; then
	ACCEPTED=nonzero
	SIGNATURE="UNKNOWN quote-signature:"
	SIGN=(--unsigned)
fi

# accepted <name>: the last run passed every check this host can judge.
accepted() {
	check "$1" "$ACCEPTED" "PASS log-format:" "PASS log-replay:" "PASS quote-registers:" \
		"PASS quote-selection:" "PASS quote-nonce:" "$SIGNATURE"
}

# capture <dir>: a log with two banks and three events, its PCR values and a
# quote over them.
capture() {
	python3 -I "$ROOT/test/testdata/measured-boot-fixture.py" "${SIGN[@]}" --alg sha256 --alg sha384 \
		--event 0:0x80000008:stage-a --event 0:0x80000008:stage-b --event 4:0xd:stage-c "$1" ||
		fail "fixture writer: $1"
}

good="$TMP_ROOT/good"
capture "$good"
run make -s -C "$ROOT" measured-boot-check MB_CAPTURE="$good"
accepted "make measured-boot-check: a log that replays and its quote pass"
run env MB_CAPTURE="$good" make -s -C "$ROOT" measured-boot-check
accepted "make measured-boot-check: MB_CAPTURE from the environment"

# The first event's SHA-256 digest starts at offset 83 of this log.
bad="$TMP_ROOT/bad"
cp -R "$good" "$bad"
python3 -I -c 'import sys
d = bytearray(open(sys.argv[1], "rb").read())
d[83] ^= 1
open(sys.argv[1], "wb").write(d)' "$bad/eventlog.bin"
run make -s -C "$ROOT" measured-boot-check MB_CAPTURE="$bad"
check "make measured-boot-check: one event altered fails" nonzero \
	"PASS log-format:" "FAIL log-replay: sha256 PCR 0:" "PASS quote-registers:" "$SIGNATURE"

run env -u MB_CAPTURE make -s -C "$ROOT" measured-boot-check
check "make measured-boot-check: MB_CAPTURE unset is a usage error" 2 "set MB_CAPTURE=<dir>"

# A path with a dollar sign, a backtick and a space: from the environment it
# reaches the check literally; on the command line, where Make would expand it,
# it is refused. No command in it runs.
MB_MARK="$TMP_ROOT/mb-mark"
export MB_MARK
odd="$TMP_ROOT/a \`touch \"\$MB_MARK\"\` \$(touch \"\$MB_MARK\") b"
capture "$odd"
run env MB_CAPTURE="$odd" make -s -C "$ROOT" measured-boot-check
accepted "make measured-boot-check: an environment path with a dollar sign is read literally"
run env MB_CAPTURE="$TMP_ROOT/\$(shell touch $MB_MARK)" make -s -C "$ROOT" measured-boot-check
check "make measured-boot-check: an environment \$(shell ...) is a path that does not exist" 2 "is not a directory"
run make -s -C "$ROOT" measured-boot-check "MB_CAPTURE=$TMP_ROOT/\$(shell touch $MB_MARK)"
check "make measured-boot-check: a command-line path with a dollar sign is refused" 2 \
	"a command-line MB_CAPTURE holding a dollar sign is refused"
expect "make measured-boot-check: no command in a path ran" test ! -e "$MB_MARK"

finish

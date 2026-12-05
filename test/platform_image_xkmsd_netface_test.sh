#!/usr/bin/env bash
# Tests of scripts/platform-image-xkmsd-netface.sh (docs/plans/24.md, S4),
# offline: the fetch and build are skipped through XKMSD_NETFACE_BIN_DIR (a
# stub xkmsd), and the burn-in scripts are stubs in XKMSD_NETFACE_BURNIN that
# record how they were called and exit as the case asks.
set -u
. "$(dirname "$0")/lib.sh"
sut=$ROOT/scripts/platform-image-xkmsd-netface.sh

# A stub daemon: logs the ready line, serves nothing, runs until killed.
mkdir -p "$TMP_ROOT/bin" "$TMP_ROOT/burnin"
cat >"$TMP_ROOT/bin/xkmsd" <<'EOF'
#!/usr/bin/env bash
echo "Unix socket server started"
trap 'echo "Server shutdown complete"; exit 0' TERM
while :; do sleep 0.1; done
EOF
chmod +x "$TMP_ROOT/bin/xkmsd"

# case_run <name>: a fresh case directory; runs the script with the stubs.
case_run() {
	C=$TMP_ROOT/$1
	mkdir -p "$C/tmp"
	run env TMPDIR="$C/tmp" XKMSD_NETFACE_BIN_DIR="$TMP_ROOT/bin" \
		XKMSD_NETFACE_BURNIN="$TMP_ROOT/burnin" bash "$sut"
}

case_run pass
check "pass: exits 0" 0
finish

# shellcheck shell=bash
# test/ahab_test_lib.sh: helpers shared by the AHAB and OKP message tests.
# Source it after test/lib.sh, which gives fail().

# flip <src> <dst> <offset>: <dst> is <src> with the byte at <offset> inverted.
# A failed step ends the test, also in a test without set -e. Call it
# directly, never in $(...) or through run.
flip() {
	local v
	cp "$1" "$2" || { fail "flip: cannot copy $1"; exit 1; }
	v=$(od -An -tu1 -j"$3" -N1 "$2" | tr -d ' ') || v=
	[[ $v =~ ^[0-9]+$ ]] || { fail "flip: no byte at offset $3 of $1"; exit 1; }
	# shellcheck disable=SC2059 # the format is the byte itself, as an octal escape
	printf "$(printf '\\%03o' $((v ^ 0xff)))" | dd of="$2" bs=1 seek="$3" conv=notrunc status=none ||
		{ fail "flip: cannot write $2"; exit 1; }
}

# fuse_shim <venv> <shim dir> <log>: an SPSDK_VENV stand-in that runs the real
# tools, logs each "ahab export" and leaves a stand-in .bcf after it.
fuse_shim() {
	mkdir -p "$2/bin"
	printf '#!/usr/bin/env bash\nexec %q "$@"\n' "$1/bin/python" >"$2/bin/python"
	printf '#!/usr/bin/env bash\nexec %q "$@"\n' "$1/bin/nxpcrypto" >"$2/bin/nxpcrypto"
	{
		printf '#!/usr/bin/env bash\nset -euo pipefail\nreal=%q\nlog=%q\n' "$1/bin/nxpimage" "$3"
		cat <<'EOF'
if [ "${1:-} ${2:-}" = "ahab export" ]; then
	printf '%s\n' "$*" >>"$log"
	"$real" "$@"
	echo "shim stand-in, not a fuse script" >ahab_oem0_srk0_hash_nxpele.bcf
	exit 0
fi
exec "$real" "$@"
EOF
	} >"$2/bin/nxpimage"
	chmod +x "$2/bin/python" "$2/bin/nxpcrypto" "$2/bin/nxpimage"
	: >"$2/.spsdk-venv-complete"
}

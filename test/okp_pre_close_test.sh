#!/usr/bin/env bash
# The record checker's --pre-close mode (docs/oem-key-provisioning/record-format.md, "Pre-close
# mode"). Reads JSON only: no device, no network, no fuse, no life-cycle step.
#
# Overrides: OKP_SCRIPTS_DIR (record-check.py).
# Rerun: bash test/okp_pre_close_test.sh (scratch copies are built in a temp dir each run).
set -u
here=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
scripts=${OKP_SCRIPTS_DIR:-$here/test/okp}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fails=0
ok() { echo "ok: $1"; }
bad() { echo "FAIL: $1"; fails=$((fails + 1)); }

# mkrec NAME 'python on rec': a record in the temp dir, built from the valid fixture
mkrec() {
  python3 -I -c '
import json, sys
rec = json.load(open(sys.argv[1]))
rec["life_cycle_before"] = "OEM  Open"
exec(sys.argv[3])
json.dump(rec, open(sys.argv[2], "w"))
' "$here/test/fixtures/okp-record/valid.json" "$work/$1.json" "$2"
}
chk() { # chk SCRIPTS_DIR ARGS...
  local d=$1
  shift
  out=$(python3 -I "$d/record-check.py" "$@" 2>&1)
  rc=$?
}
expect() { # expect NAME RC WANT...
  local name=$1 want=$2 w
  shift 2
  if [ "$rc" != "$want" ]; then bad "$name: rc=$rc want $want: $out"; return; fi
  for w in "$@"; do
    if [[ $out != *"$w"* ]]; then bad "$name: output lacks '$w': $out"; return; fi
  done
  ok "$name"
}

mkrec good 'del rec["life_cycle_after"], rec["outcome"], rec["step_times"]'
chk "$scripts" --pre-close "$work/good.json"
expect "a pre-close record without life_cycle_after passes" 0
chk "$scripts" "$work/good.json"
expect "the same record fails in default mode and names life_cycle_after" 1 "life_cycle_after"

mkrec full 'pass'
chk "$scripts" --pre-close "$work/full.json"
expect "a finished record also passes --pre-close" 0
chk "$scripts" "$here/test/fixtures/okp-record/valid.json"
expect "the valid fixture passes in default mode" 0

mkrec closed 'rec["life_cycle_before"] = "OEM " + "cl" + "osed"'
chk "$scripts" --pre-close "$work/closed.json"
expect "a record that is not in the open state is refused" 1 "life_cycle_before" "closed.json"
mkrec events 'rec["ahab_events"] = ["fake-event"]'
chk "$scripts" --pre-close "$work/events.json"
expect "a non-empty ahab_events is refused" 1 "ahab_events"
for f in srk_hash enclave_fw_version srk_lock_states spsdk_version public_keys soc_revision; do
  mkrec "no_$f" "del rec[\"$f\"]"
  chk "$scripts" --pre-close "$work/no_$f.json"
  expect "a record missing $f is refused" 1 "$f"
done
chk "$scripts" --pre-close "$work/good.json" extra
expect "an extra argument is a usage error" 2

# scratch copy of the checker, never in the tree
mkdir -p "$work/s/scripts"
cp "$scripts/record-check.py" "$work/s/scripts/"

python3 -I -c '
import sys
p = sys.argv[1]
s = open(p).read()
t = s.replace("!= PRE_CLOSE_STATE", "!= \"\" and False", 1)
assert t != s
open(p, "w").write(t)
' "$work/s/scripts/record-check.py"
chk "$work/s/scripts" --pre-close "$work/closed.json"
if [ "$rc" = 0 ]; then ok "without the OEM-open comparison the closed record passes (so the case bites)"
else bad "scratch checker still refuses the closed record: rc=$rc $out"; fi

[ "$fails" -eq 0 ] || { echo "$fails failure(s)"; exit 1; }
echo "all passed"

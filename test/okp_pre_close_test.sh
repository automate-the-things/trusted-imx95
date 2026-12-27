#!/usr/bin/env bash
# The record checker's --pre-close mode (docs/oem-key-provisioning/record-format.md, "Pre-close
# mode"), a missing-field case for every field of the record table, and the doc coverage of the
# pre-close gate and the post-close checks (architecture.md, "Pre-close gate and the close").
# Reads JSON and Markdown only: no device, no network, no fuse, no life-cycle step.
#
# Overrides: OKP_SCRIPTS_DIR (okp-record-check.py), OKP_ARCH_DOC (architecture.md), OKP_FORMAT_DOC
# (record-format.md).
# Rerun: bash test/okp_pre_close_test.sh (scratch copies are built in a temp dir each run).
set -u
here=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
scripts=${OKP_SCRIPTS_DIR:-$here/scripts}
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
  out=$(python3 -I "$d/okp-record-check.py" "$@" 2>&1)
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
for f in srk_hash enclave_fw_version srk_lock_states spsdk_version public_keys soc_revision boot_image_digest; do
  mkrec "no_$f" "del rec[\"$f\"]"
  chk "$scripts" --pre-close "$work/no_$f.json"
  expect "a record missing $f is refused" 1 "$f"
done
chk "$scripts" --pre-close "$work/good.json" extra
expect "an extra argument is a usage error" 2

# scratch copy of the checker, never in the tree
mkdir -p "$work/s/scripts"
cp "$scripts/okp-record-check.py" "$work/s/scripts/"

python3 -I -c '
import sys
p = sys.argv[1]
s = open(p).read()
t = s.replace("!= PRE_CLOSE_STATE", "!= \"\" and False", 1)
assert t != s
open(p, "w").write(t)
' "$work/s/scripts/okp-record-check.py"
chk "$work/s/scripts" --pre-close "$work/closed.json"
if [ "$rc" = 0 ]; then ok "without the OEM-open comparison the closed record passes (so the case bites)"
else bad "scratch checker still refuses the closed record: rc=$rc $out"; fi

# Doc coverage. The pre-close gate's numbered items (architecture.md, "Pre-close gate and the close")
# each map to the record field that holds the result, or to "-:" and the reason no record field does.
# One "phrase=target" per line; the phrase is a substring of exactly one item. Item 7's per-device
# digest is the required boot_image_digest field; the per-release expected digest and the comparison
# are where record-format.md, "Boot image digest", puts them.
checklist_map='
the life cycle reads OEM open=life_cycle_before
the whole SRK hash range matches=srk_hash
the boot reports zero enclave events=ahab_events
each imported key persists=public_keys
the counter state agrees with the key store=monotonic_counter
the one-time fuse decisions are made=-: owner decisions the station takes as input before any fuse write; one per product, not a per-device field of the record
the digest of the boot image this boot loaded=boot_image_digest
'
# One missing-field case per field of the record-format.md table: "field rc", the default-mode rc of a
# record without it (1 for a required field, 0 for an optional one).
missing_cases='
device_uid 1
board_serial 1
soc_revision 1
srk_hash_algorithm 1
srk_hash 1
pqc_srk_hash 0
srk_lock_states 1
life_cycle_before 1
life_cycle_after 1
ahab_events 1
boot_image_digest 1
enclave_fw_version 1
spsdk_version 1
enclave_lib_version 0
public_keys 1
key_policy 0
monotonic_counter 1
step_times 1
station_id 1
operator_role 1
outcome 1
payload_hashes 0
secure_object_ids 0
'
# doccheck MODE DATA: MODE is checklist, fields or postclose; prints one line per finding.
# shellcheck disable=SC2016 # Python source: its backticks match Markdown code spans, not a shell expansion.
docchk='
import re, sys
mode, arch, fmt, data = sys.argv[1:5]
def section(path, head):
    out, on = [], False
    for line in open(path, encoding="utf-8"):
        if line.startswith("#"):
            if on:
                break
            on = line.strip() == head
            continue
        if on:
            out.append(line.rstrip("\n"))
    return out
def table_fields():
    req = {}
    for line in section(fmt, "## Fields"):
        if not line.startswith("| `"):
            continue
        cells = [c.strip() for c in line.strip().strip("|").split("|")]
        for name in re.findall(r"`([a-z_]+)`", cells[0]):
            req[name] = cells[-1].startswith("yes")
    return req
gate = section(arch, "### Pre-close gate and the close")
fails = []
if mode == "checklist":
    items = []
    for line in gate:
        if line.startswith("- After the close"):
            break
        m = re.match(r"\s+\d+\. (.*)", line)
        if m:
            items.append(m.group(1))
    fields = table_fields()
    pairs = [l.split("=", 1) for l in data.splitlines() if l.strip()]
    if not items:
        fails.append("no numbered pre-close checklist item found")
    for item in items:
        hits = [t for p, t in pairs if p in item]
        if len(hits) != 1:
            fails.append("checklist item %r has %d mappings, want 1" % (item, len(hits)))
        elif hits[0].startswith("-:"):
            if not hits[0][2:].strip():
                fails.append("checklist item %r: not a record field, but no reason given" % item)
        elif hits[0] not in fields:
            fails.append("checklist item %r maps to %s, which is not in the record table" % (item, hits[0]))
    for p, _t in pairs:
        if not any(p in item for item in items):
            fails.append("mapping %r matches no checklist item" % p)
elif mode == "fields":
    fields = table_fields()
    cases = dict(l.split() for l in data.splitlines() if l.strip())
    if not fields:
        fails.append("no field found in the record-format.md table")
    for f, required in sorted(fields.items()):
        if f not in cases:
            fails.append("record field %s has no missing-field case" % f)
        elif cases[f] != ("1" if required else "0"):
            fails.append("missing-field case %s expects rc %s; the table says required=%s" % (f, cases[f], required))
    for f in sorted(cases):
        if f not in fields:
            fails.append("missing-field case %s is not a field of the record table" % f)
elif mode == "postclose":
    text, on = [], False
    for line in gate:
        if line.startswith("- After the close"):
            on = True
        elif on and line.startswith("- "):
            break
        if on:
            text.append(line.strip())
    t = " ".join(" ".join(text).split())
    want = ["before it accepts the device", "an unsigned image is refused",
            "an OEM container below that floor is refused", "the release image is restored"]
    pos = []
    for w in want:
        pos.append(t.find(w))
        if pos[-1] < 0:
            fails.append("the post-close section does not name: %s" % w)
    if not fails and pos != sorted(pos):
        fails.append("the post-close checks are not in the order: %s" % "; ".join(want))
else:
    fails.append("unknown mode %s" % mode)
for f in fails:
    print(f)
sys.exit(1 if fails else 0)
'
arch=${OKP_ARCH_DOC:-$here/docs/oem-key-provisioning/architecture.md}
fmt=${OKP_FORMAT_DOC:-$here/docs/oem-key-provisioning/record-format.md}
doccheck() {
  out=$(python3 -I -c "$docchk" "$1" "$arch" "$fmt" "$2" 2>&1)
  rc=$?
}
doccheck checklist "$checklist_map"
expect "every pre-close checklist item maps to a record field or a stated reason" 0
doccheck fields "$missing_cases"
expect "every field of the record table has a missing-field case" 0
doccheck postclose ""
expect "after the close: unsigned image refused, below-floor container refused, release image restored, in order" 0
while read -r f want; do
  [ -n "$f" ] || continue
  mkrec "miss_$f" "rec.pop(\"$f\", None)"
  chk "$scripts" "$work/miss_$f.json"
  if [ "$want" = 1 ]; then
    expect "a record missing $f is refused in default mode" 1 "$f"
  else
    expect "a record without the optional $f passes in default mode" 0
  fi
done <<< "$missing_cases"

[ "$fails" -eq 0 ] || { echo "$fails failure(s)"; exit 1; }
echo "all passed"

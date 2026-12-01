#!/usr/bin/env bash
# test/sm_pd_map_test.sh: scripts/sm-pd-map-check.sh on fake cfg and grants
# trees in a temp dir: one clean case and one negative case per rule (columns,
# missing slice, duplicate index, wrong name or PD, bad default, unmapped
# PD_*, owner against the grants files, cite). Offline, no vendor source.
# shellcheck source=test/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

pc="$ROOT/scripts/sm-pd-map-check.sh"
real_map="$ROOT/system-manager/power-domains.txt"

# A fake tree: the map, the M7 and AP-S grants beside it, and a cfg whose LM
# blocks name the PDs the patched file names (PD_M7, the A55 slices).
t="$TMP_ROOT/t"
mkdir -p "$t"
printf '# fake\nPD_M7 start=1, stop=2\nM7P OWNER\nLPUART3 OWNER\n' >"$t/m7-grants.txt"
printf '# fake\nA55C0 OWNER\nA55C1 OWNER\nA55C2 OWNER\nA55C3 OWNER\nA55C4 OWNER\nA55C5 OWNER\nA55P OWNER, sema=0x1\nSYS ALL\n' >"$t/ap-s-grants.txt"
printf 'LM1 name="M7"\nPD_M7 start=1, stop=2  # a comment PD_NOT_SEEN\nSCMI_AGENT0 name="M7"\nLM2 name="AP"\nPD_A55P start=2, stop=8\nPD_A55C0 stop=7\nSCMI_AGENT1 name="AP-S"\nSCMI_AGENT2 name="AP-NS"\nNETC OWNER\n' >"$t/fake.cfg"

# map_with <index> <replacement line or empty>: the committed map with the row
# of that rm_index replaced (or dropped when empty), into $t/power-domains.txt.
map_with() {
	local l
	{
		while IFS= read -r l || [ -n "$l" ]; do
			if [ "${l%% *}" = "$1" ]; then
				[ -z "$2" ] || printf '%s\n' "$2"
				continue
			fi
			printf '%s\n' "$l"
		done <"$real_map"
	} >"$t/power-domains.txt"
}
# row <index>: the committed map's row of that rm_index.
row() {
	local l
	while IFS= read -r l; do [ "${l%% *}" != "$1" ] || { printf '%s\n' "$l"; return 0; }; done <"$real_map"
	return 1
}
pdc() { run bash "$pc" "$t/power-domains.txt" "${1:-$t/fake.cfg}"; }

# shellcheck disable=SC2016 # expands in the child shell
expect "the committed map has 23 slice rows" bash -c '[ "$(bash "$1" --print "$2" | wc -l)" = 24 ]' _ "$pc" "$real_map"

cp "$real_map" "$t/power-domains.txt"
pdc
check "clean: the committed map passes against the fake tree" 0 "pd-map: OK (23 slices, owners checked against 2 grants files)"

# The committed map against the committed grants files: a copy of both beside
# each other, with a cfg naming the patched file's PDs.
mkdir -p "$TMP_ROOT/real"
cp "$real_map" "$ROOT/system-manager/m7-grants.txt" "$ROOT/system-manager/ap-s-grants.txt" "$TMP_ROOT/real/"
run bash "$pc" "$TMP_ROOT/real/power-domains.txt" "$t/fake.cfg"
check "clean: the committed map agrees with the committed grants files" 0 "pd-map: OK (23 slices"

run bash "$pc" --print "$real_map"
check "--print shows the header and the NETC row" 0 "rm_index" "NETC" "PD_NETC" "IR0:eth-phy-pcs"

# Columns.
map_with 18 "$(row 18) extra"
pdc
check "a row with ten columns fails" 1 "pd-map: COLUMNS power-domains.txt:" "10 columns, want 9" "pd-map: FAILED"

# Missing slice.
map_with 18 ""
pdc
check "a missing slice fails" 1 "pd-map: MISSING slice 18 (NETC) has no row" "pd-map: FAILED"

# Duplicate index (and so a PD mapped twice).
map_with 3 "$(row 3)"$'\n'"$(row 3)"
pdc
check "a duplicate rm_index fails" 1 "pd-map: DUPLICATE power-domains.txt:" "rm_index 3 is also on line" "pd-map: DUPLICATE PD_CAMERA is mapped on lines"

# An index outside 0-22.
map_with 22 "23 WAKEUP PD_WAKEUP on - - - SM IMX95RM-r7:p619"
pdc
check "an rm_index outside 0-22 fails" 1 "pd-map: INDEX power-domains.txt:" "rm_index '23' is not 0-22" "pd-map: MISSING slice 22 (WAKEUP)"

# Name and PD against the fixed list.
r=$(row 12)
map_with 12 "${r/PD_DDR/PD_DRAM}"
pdc
check "a wrong sm_pd fails" 1 "pd-map: PD power-domains.txt:" "slice 12 is PD_DDR in imx-sm, not PD_DRAM"
r=$(row 13)
map_with 13 "${r/ DISPLAY / DISP }"
pdc
check "a wrong rm_name fails" 1 "pd-map: NAME power-domains.txt:" "slice 13 is DISPLAY, not DISP"

# Bad default.
r=$(row 18)
map_with 18 "${r/ off / on }"
pdc
check "a bad default state fails" 1 "pd-map: DEFAULT power-domains.txt:" "NETC is off when the M33 boots, not on"

# Unmapped PD_*: one in the cfg, one in a grants file.
cp "$real_map" "$t/power-domains.txt"
printf 'LM1 name="M7"\nPD_M7 start=1, stop=2\nPD_FOO stop=1\n' >"$TMP_ROOT/foo.cfg"
pdc "$TMP_ROOT/foo.cfg"
check "a PD_* of the cfg with no row fails" 1 "pd-map: UNMAPPED PD_FOO" "pd-map: FAILED"
cp "$t/ap-s-grants.txt" "$TMP_ROOT/ap-s.keep"
printf 'PD_BAR ALL\n' >>"$t/ap-s-grants.txt"
pdc
check "a PD_* of a grants file with no row fails" 1 "pd-map: UNMAPPED PD_BAR"
cp "$TMP_ROOT/ap-s.keep" "$t/ap-s-grants.txt"

# Owners against the grants files.
r=$(row 17)
map_with 17 "${r/ M7 IMX95RM/ SM IMX95RM}"
pdc
check "owner: PD_M7 not M7 while m7-grants.txt grants it fails" 1 "pd-map: OWNER PD_M7 is SM in the map, but m7-grants.txt grants it to M7"
r=$(row 18)
map_with 18 "${r/ AP-NS IMX95RM/ M7 IMX95RM}"
pdc
check "owner: an M7 slice m7-grants.txt does not name fails" 1 "pd-map: OWNER PD_NETC is M7 in the map, but m7-grants.txt does not name it" "no 'PD_NETC ... start=1, stop=2' line"
map_with 18 "${r/ AP-NS IMX95RM/ AP-S IMX95RM}"
pdc
check "owner: an AP-S slice ap-s-grants.txt does not name fails" 1 "pd-map: OWNER PD_NETC is AP-S in the map, but ap-s-grants.txt does not name it"
r=$(row 11)
map_with 11 "${r/ AP-S IMX95RM/ AP-NS IMX95RM}"
pdc
check "owner: A55P OWNER in ap-s-grants.txt names the slice" 1 "pd-map: OWNER PD_A55P is AP-NS in the map, but ap-s-grants.txt grants it to AP-S"
map_with 11 "${r/ AP-S IMX95RM/ ROOT IMX95RM}"
pdc
check "owner: an unknown agent fails" 1 "pd-map: OWNER power-domains.txt:" "owner 'ROOT' is not M7, AP-S, AP-NS or SM"
cp "$real_map" "$t/power-domains.txt"
cp "$t/m7-grants.txt" "$TMP_ROOT/m7.keep"
printf '# fake\nPD_M7 start=2, stop=1\n' >"$t/m7-grants.txt"
pdc
check "owner: an M7 PD line without start=1, stop=2 fails" 1 "pd-map: OWNER PD_M7 is M7 in the map, but m7-grants.txt has no 'PD_M7 ... start=1, stop=2' line"
cp "$TMP_ROOT/m7.keep" "$t/m7-grants.txt"

# Cite.
r=$(row 18)
map_with 18 "${r% *}"
pdc
check "a row without a cite fails" 1 "pd-map: CITE power-domains.txt:" "the row has no cite"
map_with 18 "${r% *} IMX95RM:p398"
pdc
check "a malformed cite fails" 1 "pd-map: CITE power-domains.txt:" "cite 'IMX95RM:p398' is not IMX95RM-r7:p<page>"

# No grants file beside the map: nothing to check the owners against.
mkdir -p "$TMP_ROOT/lone"
cp "$real_map" "$TMP_ROOT/lone/"
run bash "$pc" "$TMP_ROOT/lone/power-domains.txt" "$t/fake.cfg"
check "a map with no grants file beside it fails" 1 "no *-grants.txt beside power-domains.txt"
run bash "$pc" "$t/power-domains.txt" "$TMP_ROOT/absent.cfg"
check "an unreadable cfg fails" 1 "cannot read absent.cfg"

finish

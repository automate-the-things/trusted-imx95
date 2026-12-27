#!/usr/bin/env bash
# test/sm_pd_map_test.sh: scripts/sm-pd-map-check.sh on fake cfg and grants
# trees in a temp dir: one clean case and one negative case per rule (columns,
# missing slice, duplicate index, wrong name or PD, bad default, unmapped
# PD_*, owner against the cfg and against the grants files, cite), mutants
# that move an AP-NS slice to SM and an SM slice to AP-NS, and the cfg reading
# (includes, defines, continuations). Offline, no vendor source.
# shellcheck source=test/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

pc="$ROOT/scripts/sm-pd-map-check.sh"
real_map="$ROOT/system-manager/power-domains.txt"

# A fake tree: the map, the M7 and AP-S grants beside it, and a cfg shaped like
# the patched mx95frdm-pro.cfg. It includes a fake device file that defines the
# resources (each in its slice, the always-on WAKEUP defined empty as the real
# device.cfg does), and its agents hold the slices the committed map gives
# them: M7 powers PD_M7 from its LM and owns M7P; the AP LM powers the A55
# slices and AP-S owns A55P; AP-NS owns one resource in each of its seven.
t="$TMP_ROOT/t"
mkdir -p "$t/cfg" "$t/dev"
printf '# fake\nPD_M7 start=1, stop=2\nM7P OWNER\nLPUART3 OWNER\n' >"$t/m7-grants.txt"
printf '# fake\nA55C0 OWNER\nA55C1 OWNER\nA55C2 OWNER\nA55C3 OWNER\nA55C4 OWNER\nA55C5 OWNER\nA55P OWNER, sema=0x1\nSYS ALL\n' >"$t/ap-s-grants.txt"
cat >"$t/dev/device.cfg" <<'EOF'
# fake device
M7P:        PD_M7, CPU_M7P
A55P:       PD_A55P
A55C0:      CPU_A55C0
LPUART3:    PD_WAKEUP, CLK_LPUART3
ISP:        PD_CAMERA
DC:         PD_DISPLAY
GPU_NPROT:  PD_GPU, DFMT1
USB1:       PD_HSIO_TOP
NETC0:      PD_NETC, MBC_E0=0.0-3
NPU:        PD_NPU
VPU:        MBC_V0=0, \
            PD_VPU
DFMT1:      sa=secure
PD_WAKEUP:
EOF
cat >"$t/cfg/fake.cfg" <<'EOF'
# fake mx95frdm-pro
include ../dev/device.cfg
ALL: api=all
OWNER: perm=rw, api=all
LM0 name="SM", rpc=none
LM1 name="M7"
PD_M7 start=1, stop=2  # a comment PD_NOT_SEEN
SCMI_AGENT0 name="M7"
M7P OWNER
LPUART3 OWNER
SYS ALL
LM2 name="AP"
PD_A55P start=2, stop=8
PD_A55C0 stop=7
PD_A55C1 stop=6
PD_A55C2 stop=5
PD_A55C3 stop=4
PD_A55C4 stop=3
PD_A55C5 stop=2
SCMI_AGENT1 name="AP-S", secure
A55C0 OWNER
A55P OWNER, sema=0x1
OWNER: perm=rw, api=all
SCMI_AGENT2 name="AP-NS"
ISP OWNER
DC OWNER
GPU_NPROT OWNER
USB1 OWNER
NETC0 OWNER
NPU OWNER
VPU OWNER
EOF
cp "$t/cfg/fake.cfg" "$t/fake.cfg.keep"
cp "$t/dev/device.cfg" "$t/device.cfg.keep"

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
pdc() { run bash "$pc" "$t/power-domains.txt" "${1:-$t/cfg/fake.cfg}"; }
# cfg_edit <sed expression>: the fake cfg, edited, back in place.
cfg_edit() { sed "$1" "$t/fake.cfg.keep" >"$t/cfg/fake.cfg"; }
# dev_edit <sed expression>: the fake device file, edited, back in place.
dev_edit() { sed "$1" "$t/device.cfg.keep" >"$t/dev/device.cfg"; }

# shellcheck disable=SC2016 # expands in the child shell
expect "the committed map has 23 slice rows" bash -c '[ "$(bash "$1" --print "$2" | wc -l)" = 24 ]' _ "$pc" "$real_map"

cp "$real_map" "$t/power-domains.txt"
pdc
check "clean: the committed map passes against the fake tree" 0 "pd-map: OK (23 slices, owners checked against fake.cfg and 2 grants files)"

# The committed map against the committed grants files: a copy of both beside
# each other, with the fake cfg.
mkdir -p "$TMP_ROOT/real"
cp "$real_map" "$ROOT/system-manager/m7-grants.txt" "$ROOT/system-manager/ap-s-grants.txt" "$TMP_ROOT/real/"
run bash "$pc" "$TMP_ROOT/real/power-domains.txt" "$t/cfg/fake.cfg"
check "clean: the committed map agrees with the committed grants files" 0 "pd-map: OK (23 slices"

run bash "$pc" --print "$real_map"
check "--print shows the header, the NETC row and the HSIO_TOP row" 0 "rm_index" "NETC" "PD_NETC" "IR0:eth-phy-pcs" "PD_HSIO_TOP"
# The four HSIO PHY resets are HSIO_TOP's, and HSIO_WAON has its function
# reset only. No source settles which HSIO slice carries the isolation: the map
# says unknown on both, and neither row claims it.
# shellcheck disable=SC2016 # expands in the child shell
expect "the HSIO PHY resets are on HSIO_TOP and the HSIO isolation is unknown on both" bash -c '
	grep -Eq "^15 HSIO_TOP PD_HSIO_TOP on [^ ]+ R0:func,IR0:usb1-phy,IR1:usb2-phy,IR2:pcie1-phy,IR3:pcie2-phy unknown AP-NS " "$1" &&
	grep -Eq "^16 HSIO_WAON PD_HSIO_WAON on - R0:func unknown SM " "$1" &&
	! grep -Eq "^16 .*-phy" "$1" &&
	! grep -Eq "^1[56] .*(usb,pll|pll,pcie)" "$1" &&
	! grep -Eq "^1[56] ([^ ]+ ){5}[^ ]*(usb|pll|pcie)" "$1"' _ "$real_map"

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
map_with 22 "23 WAKEUP PD_WAKEUP on - - - SM IMX95RM§19.3.1"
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

# Owners against the cfg, for every agent. The two mutants of the map: an
# AP-NS slice moved to SM, and an SM slice moved to AP-NS.
r=$(row 18)
map_with 18 "${r/ AP-NS IMX95RM/ SM IMX95RM}"
pdc
check "owner: AP-NS slice NETC moved to SM in the map fails" 1 "pd-map: OWNER PD_NETC is SM in the map, but fake.cfg gives it to AP-NS" "pd-map: FAILED"
r=$(row 22)
map_with 22 "${r/ SM IMX95RM/ AP-NS IMX95RM}"
pdc
check "owner: SM slice WAKEUP moved to AP-NS in the map fails" 1 "pd-map: OWNER PD_WAKEUP is AP-NS in the map, but fake.cfg gives it to no agent (SM)" "pd-map: FAILED"
r=$(row 8)
map_with 8 "${r/ AP-S IMX95RM/ SM IMX95RM}"
pdc
check "owner: AP-S slice A55C3 moved to SM in the map fails" 1 "pd-map: OWNER PD_A55C3 is SM in the map, but fake.cfg gives it to AP-S"
cp "$real_map" "$t/power-domains.txt"
# Mutants of the cfg, the map left as committed.
cfg_edit '/^NETC0 OWNER$/d;s/^A55C0 OWNER$/&\nNETC0 OWNER/'
pdc
check "owner: NETC0 granted to AP-S in the cfg fails" 1 "pd-map: OWNER PD_NETC is AP-NS in the map, but fake.cfg gives it to AP-S"
cfg_edit 's/^A55C0 OWNER$/&\nNETC0 OWNER/'
pdc
check "owner: NETC0 granted to two agents in the cfg fails" 1 "pd-map: OWNER PD_NETC: fake.cfg gives it to more than one agent (AP-S AP-NS)"
cfg_edit 's/^NETC0 OWNER$/NETC0 perm=none, api=none/'
pdc
check "owner: NETC0 with api=none in the cfg leaves NETC to SM and fails" 1 "pd-map: OWNER PD_NETC is AP-NS in the map, but fake.cfg gives it to no agent (SM)"
# shellcheck disable=SC2016 # the $ is sed's last-line address
cfg_edit '$a\PD_NETC pd=none'
pdc
check "owner: a trailing PD_NETC pd=none revokes the AP-NS grant and fails" 1 "pd-map: OWNER PD_NETC is AP-NS in the map, but fake.cfg gives it to no agent (SM)"
# shellcheck disable=SC2016 # the $ is sed's last-line address
cfg_edit '$a\PD_NETC pd=none\nNETC0 OWNER'
pdc
check "owner: a revocation followed by a later grant to the same agent passes" 0 "pd-map: OK"
# api= and pd= on one line: configtool reads the first, in token order.
# shellcheck disable=SC2016 # the $ is sed's last-line address
cfg_edit '$a\PD_NETC pd=all, api=none'
pdc
check "owner: pd=all then api=none keeps the AP-NS grant and passes" 0 "pd-map: OK"
# shellcheck disable=SC2016 # the $ is sed's last-line address
cfg_edit '$a\PD_NETC api=none, pd=all'
pdc
check "owner: api=none then pd=all revokes the AP-NS grant and fails" 1 "pd-map: OWNER PD_NETC is AP-NS in the map, but fake.cfg gives it to no agent (SM)"
# shellcheck disable=SC2016 # the $ is sed's last-line address
cfg_edit '$a\PD_DDR pd=all, api=none'
pdc
check "owner: PD_DDR pd=all, api=none grants DDR to AP-NS and fails" 1 "pd-map: OWNER PD_DDR"
# A define is expanded inside a key=value token, as configtool does.
# shellcheck disable=SC2016 # the $ is sed's last-line address
cfg_edit '$a\NO_PD: none\nPD_NETC pd=NO_PD'
pdc
check "owner: pd=NO_PD with NO_PD: none revokes the AP-NS grant and fails" 1 "pd-map: OWNER PD_NETC is AP-NS in the map, but fake.cfg gives it to no agent (SM)"
# shellcheck disable=SC2016 # the $ is sed's last-line address
cfg_edit '$a\NO_PD: X_PD\nX_PD: none\nPD_NETC pd=NO_PD'
pdc
check "owner: a define inside a value expands again and revokes the grant" 1 "pd-map: OWNER PD_NETC is AP-NS in the map, but fake.cfg gives it to no agent (SM)"
# shellcheck disable=SC2016 # the $ is sed's last-line address
cfg_edit '$a\GRANT: all\nPD_NETC pd=GRANT'
pdc
check "owner: pd= a define that expands to all keeps the grant and passes" 0 "pd-map: OK"
# shellcheck disable=SC2016 # the $ is sed's last-line address
cfg_edit '$a\PD_NETC pd=NO_PD'
pdc
check "owner: a pd= value that is no permission is not read as a grant" 1 "'NO_PD' as a pd= or api= value is not a permission"
# shellcheck disable=SC2016 # the $ is sed's last-line address
cfg_edit '$a\LOOP: pd=LOOP\nPD_NETC LOOP'
pdc
check "owner: a define that never stops expanding is not read" 1 "never stops expanding"
# A slice an included file gives an agent needs a row too.
printf 'PD_FOO OWNER\n' >"$t/cfg/extra.cfg"
# shellcheck disable=SC2016 # the $ is sed's last-line address
cfg_edit '$a\include extra.cfg'
pdc
check "a PD_* an included file grants, with no row, fails" 1 "pd-map: UNMAPPED PD_FOO (fake.cfg or a file it includes gives it to AP-NS) has no row" "pd-map: FAILED"
printf 'FOO_RES: PD_FOO\nFOO_RES OWNER\n' >"$t/cfg/extra.cfg"
pdc
check "a PD_* an included define grants, with no row, fails" 1 "pd-map: UNMAPPED PD_FOO (fake.cfg or a file it includes gives it to AP-NS) has no row"
rm -f "$t/cfg/extra.cfg"
cp "$t/fake.cfg.keep" "$t/cfg/fake.cfg"
cfg_edit 's|^include ../dev/device.cfg$|include ../dev/absent.cfg|'
pdc
check "a missing include fails" 1 "cannot read absent.cfg (included or given)"
cp "$t/fake.cfg.keep" "$t/cfg/fake.cfg"
dev_edit '/^PD_WAKEUP:$/d'
pdc
check "owner: WAKEUP not defined empty, LPUART3 gives it to M7, fails" 1 "pd-map: OWNER PD_WAKEUP is SM in the map, but fake.cfg gives it to M7"
dev_edit 's/MBC_V0=0, \\$/MBC_V0=0,/'
pdc
check "owner: a broken continuation leaves VPU to SM and fails" 1 "pd-map: OWNER PD_VPU is AP-NS in the map, but fake.cfg gives it to no agent (SM)"
cp "$t/device.cfg.keep" "$t/dev/device.cfg"
pdc
check "clean: the fake tree restored passes again" 0 "pd-map: OK (23 slices"

# Cite.
r=$(row 18)
map_with 18 "${r% *}"
pdc
check "a row without a cite fails" 1 "pd-map: CITE power-domains.txt:" "the row has no cite"
map_with 18 "${r% *} IMX95RM:p1"
pdc
check "a malformed cite fails" 1 "pd-map: CITE power-domains.txt:" "cite 'IMX95RM:p1' is not IMX95RM§<section>"
map_with 18 "${r% *} IMX95RM§19.3.1,p1"
pdc
check "a section cite that also gives a page fails" 1 "pd-map: CITE power-domains.txt:" "cite 'IMX95RM§19.3.1,p1' is not IMX95RM§<section>"

# No grants file beside the map: nothing to check the owners against.
mkdir -p "$TMP_ROOT/lone"
cp "$real_map" "$TMP_ROOT/lone/"
run bash "$pc" "$TMP_ROOT/lone/power-domains.txt" "$t/cfg/fake.cfg"
check "a map with no grants file beside it fails" 1 "no *-grants.txt beside power-domains.txt"
run bash "$pc" "$t/power-domains.txt" "$TMP_ROOT/absent.cfg"
check "an unreadable cfg fails" 1 "cannot read absent.cfg"

finish

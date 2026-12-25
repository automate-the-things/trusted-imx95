#!/usr/bin/env bash
# Tests of scripts/xkms/xkmsd-deploy.sh against the fake board of
# test/xkms_board_tools_lib.sh: the listener probe and its address families.
# shellcheck source=test/xkms_board_tools_lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/xkms_board_tools_lib.sh"

# --- the listener probe: ss, netstat, or /proc/net/tcp only ----------------------
ok "default fake board has no ss" bash -c '! type ss >/dev/null 2>&1'
ok "default fake board has no netstat" bash -c '! type netstat >/dev/null 2>&1'
for probe in "ss" "netstat"; do
	R=$tmp/board-$probe
	mkboard "$R"
	export XKMS_FAKE_ROOT=$R
	FAKE_TOOLS=$probe XKMS_STAMP=20260101T000010Z D "$tmp/probe-$probe.log" board.invalid "$tmp/b-new"
	ok "probe $probe: deploy succeeds" [ "$RC" = 0 ]
done
# an ss that lists nothing: netstat is asked next, before /proc
mkdir -p "$tmp/opt-mute/ss"
cat >"$tmp/opt-mute/ss/ss" <<'EOF'
#!/bin/bash
: >"$XKMS_FAKE_ROOT/run/ss.called"
EOF
chmod +x "$tmp/opt-mute/ss/ss"
ln -s "$FAKE_OPT/netstat" "$tmp/opt-mute/netstat"
R=$tmp/board-ss-mute
mkboard "$R"
export XKMS_FAKE_ROOT=$R
FAKE_OPT=$tmp/opt-mute FAKE_TOOLS="ss netstat" FAKE_LADDR=192.0.2.44:8443 XKMS_STAMP=20260101T000014Z D "$tmp/probe-mute.log" board.invalid "$tmp/b-new"
ok "probe ss without a match: deploy succeeds" [ "$RC" = 0 ]
ok "probe ss without a match: ss was asked" [ -e "$R/run/ss.called" ]
ok "probe ss without a match: netstat's address is probed" out_has "$R/run/curl.argv" "https://192.0.2.44:8443/v1/barrier/status"
R=$tmp/board-proc-port
mkboard "$R"
export XKMS_FAKE_ROOT=$R
XKMS_PORT=8443 XKMS_STAMP=20260101T000011Z D "$tmp/probe-port.log" board.invalid "$tmp/b-new"
ok "probe /proc only: listener on the port is found" [ "$RC" = 0 ]
R=$tmp/board-proc-sshd
mkboard "$R"
export XKMS_FAKE_ROOT=$R
touch "$R/run/sshd"
XKMS_STAMP=20260101T000013Z D "$tmp/probe-sshd.log" board.invalid "$tmp/b-new"
ok "probe /proc only, another listener first: deploy succeeds" [ "$RC" = 0 ]
# shellcheck disable=SC2016 # $1.. are bash -c positional args, expanded by the inner shell
ok "probe /proc only, another listener first: the fixture lists port 22 first" bash -c 'sed -n 2p "$1" | grep -q ":0016 "' _ "$R/proc/net/tcp"
ok "probe /proc only, another listener first: the daemon's port 8443 is probed" out_has "$R/run/curl.argv" ":8443/v1/barrier/status"
ok "probe /proc only, another listener first: port 22 is never probed" out_lacks "$R/run/curl.argv" ":22/"
# the daemon's socket only in /proc/net/tcp6 (a Go ":8443" bind), XKMS_PORT unset
n=20
for six in wild:192.0.2.10 addr:'[2001:db8:0:0:0:0:0:5]' mapped:192.0.2.7 uihost:'[2001:db8::9]'; do
	mode=${six%%:*} want=${six#*:} n=$((n + 1))
	R=$tmp/board-tcp6-$mode
	mkboard "$R"
	export XKMS_FAKE_ROOT=$R
	if [ "$mode" = uihost ]; then echo wild >"$R/run/tcp6"; else echo "$mode" >"$R/run/tcp6"; fi
	uih=""
	[ "$mode" != uihost ] || uih=2001:db8::9
	XKMS_UI_HOST=$uih XKMS_STAMP=20260101T0000${n}Z D "$tmp/probe-tcp6-$mode.log" board.invalid "$tmp/b-new"
	ok "probe tcp6 only ($mode): deploy succeeds" [ "$RC" = 0 ]
	# shellcheck disable=SC2016 # $1.. are bash -c positional args, expanded by the inner shell
	ok "probe tcp6 only ($mode): the fixture has no IPv4 listener" bash -c '[ "$(wc -l <"$1")" = 1 ]' _ "$R/proc/net/tcp"
	ok "probe tcp6 only ($mode): the daemon is probed at https://$want:8443" out_has "$R/run/curl.argv" "https://$want:8443/v1/barrier/status"
	ok "probe tcp6 only ($mode): the unowned port-22 listener listed first is skipped" out_lacks "$R/run/curl.argv" ":22/"
done
# ss and netstat reporting an IPv6 listener: the same URL forms
for six in 'ss|[2001:db8::5]:8443|[2001:db8::5]' 'netstat|2001:db8::5:8443|[2001:db8::5]' \
	'ss|[::]:8443|[::1]' 'netstat|:::8443|192.0.2.10' 'ss|[::ffff:192.0.2.7]:8443|192.0.2.7'; do
	probe=${six%%|*} rest=${six#*|} want=${six##*|} n=$((n + 1))
	laddr=${rest%|*}
	R=$tmp/board-$probe-v6-$n
	mkboard "$R"
	export XKMS_FAKE_ROOT=$R
	FAKE_LADDR=$laddr FAKE_TOOLS=$probe XKMS_STAMP=20260101T0000${n}Z D "$tmp/probe-$probe-v6-$n.log" board.invalid "$tmp/b-new"
	ok "probe $probe, IPv6 listener $laddr: deploy succeeds" [ "$RC" = 0 ]
	ok "probe $probe, IPv6 listener $laddr: probed at https://$want:8443" out_has "$R/run/curl.argv" "https://$want:8443/v1/barrier/status"
done
# a wildcard listener is probed on a board address of its own family:
# name|ss/netstat|their address|run/tcp6|hostname -I|ip -4|ip -6|expected host
while IFS='|' read -r name tools laddr t6 hosts ip4 ip6 want; do
	n=$((n + 1))
	R=$tmp/board-fam-$n
	mkboard "$R"
	export XKMS_FAKE_ROOT=$R
	[ -z "$t6" ] || echo "$t6" >"$R/run/tcp6"
	FAKE_TOOLS=$tools FAKE_LADDR=$laddr FAKE_HOSTS_I=$hosts FAKE_IP4=$ip4 FAKE_IP6=$ip6 \
		XKMS_STAMP=20260101T0000${n}Z D "$tmp/probe-fam-$n.log" board.invalid "$tmp/b-new"
	ok "address family, $name: deploy succeeds" [ "$RC" = 0 ]
	ok "address family, $name: probed at https://$want:8443" out_has "$R/run/curl.argv" "https://$want:8443/v1/barrier/status"
	# shellcheck disable=SC2016 # $1.. are bash -c positional args, expanded by the inner shell
	ok "address family, $name: every probe used that host" bash -c '! grep -v -F -- "https://$1:8443/" "$2" | grep -q https://' _ "$want" "$R/run/curl.argv"
done <<'EOF'
IPv4 wildcard in /proc, hostname -I lists IPv6 first||||2001:db8::10 192.0.2.10|||192.0.2.10
IPv4 wildcard via ss, hostname -I lists IPv6 first|ss|0.0.0.0:8443||2001:db8::10 192.0.2.10|||192.0.2.10
IPv4 wildcard via netstat, hostname -I lists IPv6 first|netstat|0.0.0.0:8443||2001:db8::10 192.0.2.10|||192.0.2.10
IPv4 wildcard, hostname -I has only IPv6, ip -4 has one||||2001:db8::10|192.0.2.11|2001:db8::11|192.0.2.11
IPv4 wildcard, BusyBox hostname, ip -4 has one|||||192.0.2.11|2001:db8::11|192.0.2.11
IPv6-only wildcard via ss, hostname -I lists IPv4 first|ss|[::]:8443||192.0.2.10 2001:db8::10|||[2001:db8::10]
IPv6-only wildcard via ss, hostname -I has only IPv4, ip -6 has one|ss|[::]:8443||192.0.2.10|192.0.2.11|2001:db8::11|[2001:db8::11]
IPv6 wildcard in /proc/net/tcp6, hostname -I lists IPv4 first|||wild|192.0.2.10 2001:db8::10|||[2001:db8::10]
IPv6 wildcard via netstat, hostname -I lists IPv4 first|netstat|:::8443||192.0.2.10 2001:db8::10|||[2001:db8::10]
dual-stack wildcard via ss, hostname -I lists IPv6 first|ss|*:8443||2001:db8::10 192.0.2.10|||192.0.2.10
EOF
# XKMS_UI_HOST must be an address the listener accepts
for six in '|0.0.0.0:8443|2001:db8::9|IPv6; the listener is IPv4 only' 'ss|[::]:8443|192.0.2.9|IPv4; the listener is IPv6 only'; do
	IFS='|' read -r tools laddr uih why <<<"$six"
	n=$((n + 1))
	R=$tmp/board-uifam-$n
	mkboard "$R"
	export XKMS_FAKE_ROOT=$R
	snap "$R" "$tmp/snapN"
	FAKE_TOOLS=$tools FAKE_LADDR=$laddr XKMS_UI_HOST=$uih XKMS_STAMP=20260101T0000${n}Z D "$tmp/probe-uifam-$n.log" board.invalid "$tmp/b-new"
	ok "XKMS_UI_HOST $uih on a ${laddr%:*} listener: deploy fails" [ "$RC" = 1 ]
	ok "XKMS_UI_HOST $uih on a ${laddr%:*} listener: says why" out_has "$tmp/probe-uifam-$n.log" "XKMS_UI_HOST $uih is $why"
	# shellcheck disable=SC2016 # $1.. are bash -c positional args, expanded by the inner shell
	ok "XKMS_UI_HOST $uih on a ${laddr%:*} listener: nothing is probed" bash -c '! [ -s "$1" ] || ! grep -q /ui/ "$1"' _ "$R/run/curl.argv"
	ok "XKMS_UI_HOST $uih on a ${laddr%:*} listener: rolls back" restored "$R" "$tmp/snapN"
done
R=$tmp/board-proc-noport
mkboard "$R"
export XKMS_FAKE_ROOT=$R
XKMS_PORT=9999 XKMS_HEALTH_WAIT=1 XKMS_STAMP=20260101T000012Z D "$tmp/probe-noport.log" board.invalid "$tmp/b-new"
ok "probe /proc only: no 0A line for the port fails the deploy" [ "$RC" != 0 ]

xbt_finish

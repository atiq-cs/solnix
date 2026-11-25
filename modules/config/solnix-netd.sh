#!/usr/bin/ksh93
# solnix-netd -- solnix's analog of NixOS's dhcpcd (modules/config/solnix-netd.nix).
# One SMF-supervised loop (contract model). On every routing-socket message (route -n
# monitor) and every NETD_TICK seconds it:
#  - runs DHCP on each managed link that is up, as links come and go (a new usbecmN);
#  - keeps each configured wifi link associated (its join script, with backoff);
#  - prefers wired: a wifi default route exists only while no wired one does. dhcpcd
#    does this with metrics (200+ifindex wired, 300+ifindex wireless); illumos has no
#    route metrics and round-robins equal defaults, so the losing route is removed;
#  - probes each wired default gateway: after NETD_MISS misses its default route is
#    removed, after NETD_OK answers it is put back;
#  - restarts DHCP on a link that is up with no lease, when the link comes up and when
#    dhcpagent has had no answer for NETD_DHCP_STUCK seconds (dhcpcd rebinds on carrier up).
# Config comes from the SMF method environment (see the module).
PATH=/usr/sbin:/usr/bin:/sbin
: ${NETD_TICK:=3} ${NETD_MISS:=3} ${NETD_OK:=5} ${NETD_DHCP_ALL:=0} ${NETD_RESOLV:=0} ${NETD_DHCP_STUCK:=45}
typeset -A media state ifst wjoin wst wpid wnext wback seen miss okc dgw fdef armed pnext dpid rxl dnext dback fresh dlease
lastwired=""
log() { printf '%(%Y-%m-%dT%H:%M:%S)T %s\n' now "$*"; }
[ -n "$NETD_TRACE" ] && { exec 2>>"$NETD_TRACE"; PS4='+${SECONDS%.*} '; set -x; }	# a test aid: timed xtrace
for w in $NETD_WIFI; do wjoin[${w%%=*}]=${w#*=}; done

scan_links() {	# media[] and state[] of every datalink
	unset media state; typeset -A media state
	dladm show-phys -p -o link,media,state 2>/dev/null |
	    while IFS=: read l m s; do media[$l]=$m state[$l]=$s; done
	unset ifst; typeset -A ifst	# IP interface state per link; none = not plumbed
	ipadm show-if -p -o ifname,state 2>/dev/null | while IFS=: read i s; do ifst[$i]=$s; done
}

managed() {	# is DHCP on link $1 ours to run?
	case " $NETD_SKIP_LINKS " in *" $1 "*) return 1;; esac
	[ -n "${wjoin[$1]}" ] && return 0
	case " $NETD_DHCP_LINKS " in *" $1 "*) return 0;; esac
	[ "$NETD_DHCP_ALL" = 1 ] && [ "${media[$1]}" = Ethernet ]
}

# an address that is not disabled (RCM leaves "usbecm1/dhcp disabled" after a forced detach)
hasaddr() { ipadm show-addr -p -o addrobj,state "$1/" 2>/dev/null | grep -v ':disabled$' | grep -q .; }

gone() {	# $1 link: a USB NIC whose device has left: its hub port reports no device (cfgadm receptacle "empty").
	# The link and its IP interface outlive the device while IP holds it open: hubd can't free a dip that is in use, so
	# the old usbecm0 stays with the lease's address and the replugged dongle's new usbecm1 can't take that address
	# (the test laptop 2026-11-19: dhcpagent "cannot set IP address on usbecm1: Cannot assign requested address"). Linux frees the
	# netdev on unplug and NetworkManager drops it. Only USB links (/dev/<link> -> .../device@<port>:<link>) qualify.
	typeset t d hub port
	t=$(ls -l "${NETD_DEV:-/dev}/$1" 2>/dev/null) || return 1
	d=${t##*../devices}; d=${d%:*}
	case "${d##*/}" in device@*) ;; *) return 1 ;; esac
	hub=${d%/*}; port=${d##*@}
	cfgadm -l -s cols=ap_id:r_state:physid 2>/dev/null | grep -q " empty  *${NETD_DEVICES:-/devices}$hub:$((16#$port))\$"
}

unplumb_gone() {	# $1 link whose device left: unplumb it once (temporary: its persistent ipadm config stays for the next plug)
	case "${ifst[$1]}" in ""|disabled) return ;; esac
	ipadm disable-if -t "$1" 2>/dev/null && log "$1: device unplugged: unplumbed, so the link can go and its address is free"
}

plumb() {	# $1 managed wired link: IP-plumbed whatever its state, so that its driver reports carrier. usbecm marks a link
	# up only when IP opens it (usbecm_m_start: ECM can't ask the device), so an unplumbed dongle with a cable in stayed
	# "down" and never got DHCP (measured 2026-11-14: 31 min, until a manual create-if). dhcpcd brings up every link it manages.
	case "${ifst[$1]}" in
	"") ipadm create-if -t "$1" 2>/dev/null && log "$1: plumbed, so its driver reports carrier" ;;
	disabled) ipadm enable-if -t "$1" 2>/dev/null && log "$1: enabled its persistent ipadm config (plumbed)" ;;
	esac
}

ensure_dhcp() {	# $1 link: an IPv4 DHCP address, unless it has an address already
	hasaddr "$1" && return
	[ -n "${dpid[$1]}" ] && kill -0 "${dpid[$1]}" 2>/dev/null && return	# a create-addr in flight
	# a link that appeared after network/physical keeps its persistent config disabled
	ipadm enable-if -t "$1" 2>/dev/null
	hasaddr "$1" && { log "$1: enabled its persistent ipadm config"; dhcp_started "$1"; return; }
	log "$1: up with no address: DHCP"
	ipadm create-if -t "$1" 2>/dev/null
	seed_lease "$1"
	ipadm create-addr -t -T dhcp -w 30 "$1/dhcp" 2>&1 | while read -r x; do log "$1: $x"; done &
	dpid[$1]=$!; dhcp_started "$1"
}

dhcp_started() {	# $1 link whose DHCP netd just started: leave it NETD_DHCP_STUCK s before calling it stuck
	fresh[$1]=1; (( dnext[$1] = SECONDS + NETD_DHCP_STUCK ))
}
# $1 link whose DHCP netd started in this apply, or whose create-addr/enable-addr is still waiting for a lease
dhcp_busy() { [ -n "${fresh[$1]}" ] || { [ -n "${dpid[$1]}" ] && kill -0 "${dpid[$1]}" 2>/dev/null; }; }

# dhcpagent's state on link $1 while it has had no answer ("INIT_REBOOT, sent 2, received 0"); false once a server
# answered, the lease is bound, or no state machine runs there. Columns: Interface State Sent Recv Declined Flags.
dhcp_stuck() {
	ifconfig "$1" dhcp status 2>/dev/null | awk 'NR == 2 && $4 == 0 && $2 ~ /^(INIT|INIT_REBOOT|SELECTING|REQUESTING)$/ {
	    print $2 ", sent " $3 ", received 0"; f = 1 } END { exit !f }'
}

restart_dhcp() {	# $1 link, $2 why: drop its DHCP state machine and start a new one, keeping the addrobj's kind
	typeset ao ap
	ao=$(ipadm show-addr -p -o addrobj,type,persistent "$1/" 2>/dev/null |
	    awk -F: '$2 == "dhcp" { print $1 ":" $3; exit }')
	[ -n "$ao" ] || return
	ap=${ao#*:} ao=${ao%%:*}
	log "$1: $2: DHCP restarted"
	if [ "$ap" = --- ]; then	# netd's own temporary addrobj
		ipadm delete-addr "$ao" 2>&1 | while read -r x; do log "$1: $x"; done
		ipadm create-addr -t -T dhcp -w 30 "$ao" 2>&1 | while read -r x; do log "$1: $x"; done &
	else	# the persistent config: delete-addr would remove it from ipadm.conf, disable-addr -t does not
		ipadm disable-addr -t "$ao" 2>&1 | while read -r x; do log "$1: $x"; done
		ipadm enable-addr -t "$ao" 2>&1 | while read -r x; do log "$1: $x"; done &
	fi
	dpid[$1]=$!; dhcp_started "$1"
}

# $1 managed link that is up: restart its DHCP if it has no lease and dhcpagent has had no answer, at once when the
# link has just come up without having had a lease, else NETD_DHCP_STUCK s after netd started it or first saw it,
# then backoff doubling to 10 min until a lease.
# dhcpagent never recovers by itself: on link up it refreshes only a bound lease (pif_status -> refresh_smach), and
# INIT_REBOOT gives up only after 4 REQUESTs went out, so one whose sends fail retries every 64 s for good. The X1
# Extreme Gen 5, 2026-11-25: iwx0 in INIT_REBOOT, "cannot send REQUEST packet ... Network is unreachable" 843 times
# across a wifi off/on and the dongle's unplug, so wifi had no default route; ipadm disable/enable-addr: a lease in 2 s.
dhcp_watch() {
	typeset ds db
	leased "$1" && { dlease[$1]=1; unset "dback[$1]" "dnext[$1]"; return; }
	dhcp_busy "$1" && return
	[ -n "${dnext[$1]}" ] || (( dnext[$1] = SECONDS + NETD_DHCP_STUCK ))	# a lease netd did not start: give it time
	if [ "${seen[$1]:-up}" != up ]; then	# the link just came up
		# a lease it held is dhcpagent's to re-verify (INIT_REBOOT, received 0 until the server answers): wait
		[ -n "${dlease[$1]}" ] && { unset "dlease[$1]"; (( dnext[$1] = SECONDS + NETD_DHCP_STUCK )); return; }
		ds=$(dhcp_stuck "$1") && restart_dhcp "$1" "link up with no lease (dhcpagent: $ds)"
		return
	fi
	unset "dlease[$1]"
	(( SECONDS >= dnext[$1] )) || return
	ds=$(dhcp_stuck "$1") || return
	db=${dback[$1]:-0}; (( db = db == 0 ? NETD_DHCP_STUCK : (db >= 300 ? 600 : db * 2) ))
	dback[$1]=$db
	restart_dhcp "$1" "no lease (dhcpagent: $ds)"
	(( dnext[$1] = SECONDS + db ))
}

seed_lease() {	# $1 link with no lease file of its own: copy the newest /etc/dhcp/*.dhc whose saved ACK was for this
	# link's MAC, so dhcpagent starts in INIT-REBOOT (a REQUEST for the cached address, answered at once) and not with a
	# cold DISCOVER and RFC 2131's backoff (0, 4, 12, 28, 60, 124 s). dhcpagent keys the file by link name
	# (dhcp_hostconf.c), so the same dongle as another usbecmN had none: BE 55, usbecm0 with only usbecm1.dhc, 2 min 9 s
	# to a lease. (Linux names a USB NIC by its MAC, enx<mac>, so dhcpcd's per-interface lease stays put.) dhcpagent
	# checks the copy itself: an expired lease is ignored (read_hostconf), a NAK sends it to DISCOVER.
	typeset d=${NETD_DHCP_DIR:-/etc/dhcp} mac f best=""	# NETD_DHCP_DIR: a test aid
	[ -e "$d/$1.dhc" ] && return
	mac=$(dladm show-phys -m -p -o link,address "$1" 2>/dev/null | sed 's/^[^:]*://; s/\\//g' | awk -F: 'NF == 6 {
	    for (i = 1; i <= 6; i++) { s = tolower($i); if (length(s) == 1) s = "0" s; printf "%s%s", (i > 1 ? ":" : ""), s }
	    print ""; exit }')
	[ -n "$mac" ] || return
	for f in $(ls -t "$d"/*.dhc 2>/dev/null); do
		# the file: magic, time_t (4 or 8 bytes: a 32- or 64-bit dhcpagent), length, then the packet; chaddr is the
		# packet's bytes 28..33. The magic cookie (99 130 83 99) at packet byte 236 tells where the packet starts.
		[ "$(od -A n -t x1 -N 264 -v "$f" 2>/dev/null | awk '{ for (i = 1; i <= NF; i++) b[n++] = $i }
		    END { p = (b[248] == "63" && b[249] == "82") ? 12 : 16
			for (i = 0; i < 6; i++) printf "%s%s", (i ? ":" : ""), b[p + 28 + i]; print "" }')" = "$mac" ] && { best=$f; break; }
	done
	[ -n "$best" ] || return
	cp -p "$best" "$d/$1.dhc" && chmod 0600 "$d/$1.dhc" &&
	    log "$1: no lease file; seeded from ${best##*/} (the same MAC), so DHCP starts by asking for that address"
}

# solnix-nm (services.solnix-nm) holds a link it disconnected (or a wifi link it is joining itself): netd leaves it alone
held() { [ -n "$NETD_HOLD_DIR" ] && [ -e "$NETD_HOLD_DIR/$1.down" ]; }

wifi_keep() {	# $1 link: rejoin while disconnected, backoff 10 s doubling to 5 min
	wst[$1]=$(dladm show-wifi -p -o status "$1" 2>/dev/null)
	if [ "${wst[$1]}" = connected ]; then
		[ "${wback[$1]:-0}" = 0 ] || log "$1: associated"
		wback[$1]=0 wnext[$1]=0; return
	fi
	[ -n "${wpid[$1]}" ] && kill -0 "${wpid[$1]}" 2>/dev/null && return
	held "$1" && return
	(( SECONDS < ${wnext[$1]:-0} )) && return
	log "$1: ${wst[$1]:-absent}: joining"
	/bin/sh "${wjoin[$1]}" 2>&1 | while read -r x; do log "$1: $x"; done &
	wpid[$1]=$!
	b=${wback[$1]:-0}; (( b = b == 0 ? 10 : (b >= 150 ? 300 : b * 2) ))
	wback[$1]=$b; (( wnext[$1] = SECONDS + b ))
}

wifi_gw() {	# $1 link: its lease's router. dhcpinfo hides option 3 when the link's
	# PARAM_IGNORE_LIST has it (agent.c), so read the ACK dhcpagent saved in
	# /etc/dhcp/<link>.dhc: magic, time_t, length, then the packet.
	dhcpinfo -i "$1" Router 2>/dev/null | awk '{print $1; exit}' | grep . && return
	od -A n -t u1 -v "/etc/dhcp/$1.dhc" 2>/dev/null | awk '
	    { for (i = 1; i <= NF; i++) b[n++] = $i + 0 }	# od pads ("001"); route reads that as octal
	    END { p = (b[248] == 99 && b[249] == 130) ? 12 : 16	# 32- or 64-bit dhcpagent
		for (i = p + 240; i < n && b[i] != 255; ) {
			if (b[i] == 0) { i++; continue }
			if (b[i] == 3) { print b[i+2] "." b[i+3] "." b[i+4] "." b[i+5]; exit }
			i += 2 + b[i+1] } }'
}

# a bound lease: until dhcpagent binds, the addrobj is already "ok" with ADDR "?" (0.0.0.0, ipadm.c print_sa_cb), and a
# route via the last lease's router (the saved .dhc) fails "Network is unreachable" (the X1E5's log, every boot 10-28..11-11)
leased() { ipadm show-addr -p -o type,state,addr "$1/" 2>/dev/null | grep -q '^dhcp:ok:[0-9][0-9]*\.'; }
online() {	# once: NETD_ONLINE when there is a default route and an IPv4 address off lo0. The start method waits for it,
	# so svc:/site/solnix-netd goes online with the network, as dhcpcd's wait=any forks (smf.networkOnline names netd).
	# Any default counts (netstat leaves Interface empty for one added without -ifp, as a static defaultGateway is).
	[ -n "$NETD_ONLINE" ] && [ -z "$onl" ] || return 0
	ogw=$(netstat -rn -f inet 2>/dev/null | awk '$1 == "default" { print $2; exit }')
	oad=$(ipadm show-addr -p -o addrobj,state,addr 2>/dev/null | grep -v '^lo0/' | grep ':ok:[0-9][0-9]*\.' | sed -n 1p)
	[ -n "$ogw" ] && [ -n "$oad" ] && : > "$NETD_ONLINE" || return 0
	onl=1; log "online: default via $ogw, $oad"
}
rt() {	# NETD_DRY=1 logs the route change instead of making it (a test aid)
	[ "${NETD_DRY:-0}" = 1 ] && { log "dry: route $*"; return; }
	route -n "$@" 2>&1 | while read -r x; do log "route $*: $x"; done
}

probe() {	# $1 wired link, $2 "alt" if another link could carry the default.
	# Demote its default after NETD_MISS straight misses, restore after NETD_OK straight answers.
	# Armed once the gateway has answered, or once a silent probe finds that the link took in no packet since the
	# last probe: a gateway that ignores ICMP on a working link is never demoted (its link takes in replies, ARP,
	# broadcasts), a dead link is. A demotion needs somewhere else to go (removing the only default gains nothing).
	# BE 53, 2026-11-16: usbecm1 on a USB 2 port came up with the cached lease, its gateway never answered, so the
	# probe never armed: the default stayed on the dead link for 6.5 h with wifi associated (dhcpagent: "cannot send
	# REQUEST packet to server: Network is unreachable" x204), and nothing was logged.
	g=$(dhcpinfo -i "$1" Router 2>/dev/null | awk '{print $1; exit}')
	[ -n "$g" ] || g=${fdef[$1]}	# dhcpagent not bound (a REQUEST it cannot send): the default route's gateway
	[ -n "$g" ] || return
	typeset rx; rx=$(dladm show-link -s -p -o ipackets "$1" 2>/dev/null)
	if ping -i "$1" "$g" 2 >/dev/null 2>&1; then
		miss[$1]=0; (( okc[$1]++ )); armed[$1]=1
		if [ -n "${dgw[$1]}" ] && (( okc[$1] >= NETD_OK )); then
			log "$1: gateway $g answered ${okc[$1]} probes: default route restored"
			rt add default "$g" -ifp "$1"; unset dgw[$1]
		fi
	else
		okc[$1]=0; (( miss[$1]++ ))
		if [ -z "${armed[$1]}" ] && [ -n "$rx" ] && [ "$rx" = "${rxl[$1]}" ]; then
			armed[$1]=1; log "$1: gateway $g silent and no packet in since the last probe: the link counts as dead"
		fi
		if [ -z "${dgw[$1]}" ] && [ -n "${armed[$1]}" ] && [ "$2" = alt ] && (( miss[$1] >= NETD_MISS )); then
			log "$1: gateway $g silent for ${miss[$1]} probes: default route demoted"
			dgw[$1]=$g
		fi
	fi
	rxl[$1]=$rx
	# while demoted, keep it off even if dhcpagent re-adds it (a rebind)
	[ -n "${dgw[$1]}" ] && [ -n "${fdef[$1]}" ] && rt delete default "${fdef[$1]}" -ifp "$1"
}

resolv() {	# $1 link holding the default: its lease's DNS into /etc/resolv.conf
	ns=$(dhcpinfo -i "$1" DNSserv 2>/dev/null); [ -n "$ns" ] || return
	dom=$(dhcpinfo -i "$1" DNSdmain 2>/dev/null)
	new=$( [ -n "$dom" ] && echo "domain $dom"; for s in $ns; do echo "nameserver $s"; done )
	[ "$new" = "$(cat /etc/resolv.conf 2>/dev/null)" ] && return
	printf '%s\n' "$new" > /etc/resolv.conf.netd && mv -f /etc/resolv.conf.netd /etc/resolv.conf
	log "resolv.conf from $1: $(echo $ns)"
	svcadm refresh svc:/network/dns/client:default; svcadm enable svc:/network/dns/client:default
}

wireless() { [ -n "${wjoin[$1]}" ] || [ "${media[$1]}" = WiFi ]; }
# $1 managed wifi link with no lease and no DHCP start of netd's in flight
wifi_unleased() { managed "$1" && ! held "$1" && ! dhcp_busy "$1" && ! leased "$1"; }

apply() {
	scan_links
	unset fresh; typeset -A fresh
	for l in "${!state[@]}"; do
		[ "${state[$l]}" != up ] && ! wireless "$l" && gone "$l" && { unplumb_gone "$l"; seen[$l]=${state[$l]}; continue; }
		! wireless "$l" && managed "$l" && plumb "$l"
		[ "${state[$l]}" = up ] && managed "$l" && ! held "$l" && { ensure_dhcp "$l"; dhcp_watch "$l"; }
		[ -n "${seen[$l]}" ] && [ "${seen[$l]}" != "${state[$l]}" ] && log "$l: link ${state[$l]}"
		seen[$l]=${state[$l]}
	done
	for l in "${!seen[@]}"; do [ -n "${state[$l]}" ] || { log "$l: link gone"; unset seen[$l] dgw[$l] armed[$l] rxl[$l] miss[$l] okc[$l] dnext[$l] dback[$l] dlease[$l]; held "$l" && rm -f "$NETD_HOLD_DIR/$l.down"; }; done
	for w in "${!wjoin[@]}"; do wifi_keep "$w"; done
	unset fdef; typeset -A fdef
	netstat -rn -f inet 2>/dev/null | awk '$1 == "default" { print $6, $2 }' |
	    while read -r i g; do fdef[$i]=$g; done
	wired="" alt=""
	for w in "${!state[@]}"; do wireless "$w" && [ "${state[$w]}" = up ] && leased "$w" && alt=alt; done
	for l in "${!state[@]}"; do
		wireless "$l" && continue
		if [ "${state[$l]}" != up ] || held "$l"; then	# held: Settings disconnected it (the link stays plumbed)
			unset dgw[$l]	# routes netd added are not dhcpagent's to remove
			managed "$l" && [ -n "${fdef[$l]}" ] && { log "$l: link ${state[$l]}$(held "$l" && echo ', held'): default route removed"; rt delete default "${fdef[$l]}" -ifp "$l"; }
			continue
		fi
		leased "$l" && (( SECONDS >= ${pnext[$l]:-0} )) && { probe "$l" "$alt"; (( pnext[$l] = SECONDS + NETD_TICK )); }
		# a leased wired link that is not demoted has its lease's default (back after a netd restart mid-demotion)
		if [ -z "${fdef[$l]}" ] && [ -z "${dgw[$l]}" ] && managed "$l" && leased "$l"; then
			g=$(dhcpinfo -i "$l" Router 2>/dev/null | awk '{print $1; exit}')
			[ -n "$g" ] && { log "$l: leased, not demoted, no default: default route via $g"; rt add default "$g" -ifp "$l"; fdef[$l]=$g; }
		fi
		[ -n "${fdef[$l]}" ] && [ -z "${dgw[$l]}" ] && { wired="$wired $l"; alt=alt; }
	done
	for w in "${!state[@]}"; do
		wireless "$w" || continue
		if [ -n "$wired" ] || [ "${state[$w]}" != up ]; then
			[ -n "${fdef[$w]}" ] || continue
			log "$w: default route removed (wired:${wired:- none}, $w ${state[$w]})"
			rt delete default "${fdef[$w]}" -ifp "$w"
		elif [ -z "${fdef[$w]}" ] && leased "$w"; then
			g=$(wifi_gw "$w") && [ -n "$g" ] || continue
			log "$w: no wired default: default route via $g on $w"
			rt add default "$g" -ifp "$w"; fdef[$w]=$g
		elif [ -n "$lastwired" ] && wifi_unleased "$w" && ds=$(dhcp_stuck "$w"); then
			# the wired default just went (a dongle unplugged): wifi gets its lease now, not after the backoff
			unset "dback[$w]"; restart_dhcp "$w" "wired default gone, no lease (dhcpagent: $ds)"
		fi
	done
	lastwired=$wired
	[ "$NETD_RESOLV" = 1 ] && for l in $wired "${!fdef[@]}"; do resolv "$l"; break; done
	online	# after resolv.conf
}

trap 'kill $mon 2>/dev/null; exit 0' TERM INT	# SMF stop (:kill) or a test run
# Strong host model while netd runs (temporary: a reboot or netd's absence is the stock weak). Under weak, with two
# links on one subnet, replies for the wired address left by wifi with the wifi MAC: 110 of 110 on the X1 Extreme Gen 5 (strong: 0).
# Linux gets the same from dhcpcd's per-interface route metrics.
ipadm set-prop -t -p hostmodel="${NETD_HOSTMODEL:-strong}" ipv4
log "start: wifi=${!wjoin[*]} dhcp-links=$NETD_DHCP_LINKS all-wired=$NETD_DHCP_ALL skip=$NETD_SKIP_LINKS"
apply
while :; do
	route -n monitor 2>/dev/null |&
	mon=$!
	while kill -0 $mon 2>/dev/null; do
		# a routing-socket message (link, address or route change) or the tick
		# drain for at most 1 s: with no route, every packet sent is an RTM_MISS, and an unbounded
		# drain starved apply() for as long as the sender ran (55 s, measured on the X1 Extreme Gen 5)
		if read -t "$NETD_TICK" -p x; then
			(( e = SECONDS + 1 )); while (( SECONDS < e )) && read -t 0.3 -p x; do :; done
		fi
		apply
	done
	log "route monitor exited; restarting it"; sleep 1
done

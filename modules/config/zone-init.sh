#!/usr/bin/ksh93
# zone-init.sh <env> -- PID 1 of a solnix.zones zone (the brand's initname /sbin/zinit links to a store wrapper that runs
# this; zones.nix). No SMF in the zone yet (as the builder zone, community/zone-init.sh): /dev/fd, ipmgmtd, lo0, the
# zone's exclusive-IP address (allowed-address clamps it) and default route, then each declared service, restarted 10 s
# after it exits. Logs: /var/log/zone-init.log and /var/log/zone-<service>.log inside the zone.
. "$1" || exit 1	# ZONE_LINK ZONE_ADDR ZONE_GW ZONE_SERVICES
export PATH=/usr/bin:/usr/sbin:/sbin HOME=/root
umask 022
exec < /dev/null >> /var/log/zone-init.log 2>&1
log() { printf '%(%Y-%m-%dT%H:%M:%SZ)T zone-init: %s\n' now "$*"; }
log "start"
mount -F fd fd /dev/fd || log "/dev/fd mount failed"
# ipmgmtd -f reports its start on fd 0, so it needs a WRITABLE fd 0 (community/zone-init.sh, truss 2026-10-30)
( exec 0<> /dev/null; exec /lib/inet/ipmgmtd -f ) &
typeset -i n=0
until ipadm show-if > /dev/null 2>&1 || (( n++ > 20 )); do sleep 1; done
ipadm create-if -t lo0 2> /dev/null
ipadm create-addr -t -T static -a 127.0.0.1/8 lo0/v4 || log "lo0 failed"
ipadm create-if -t "$ZONE_LINK" || log "$ZONE_LINK create-if failed"
ipadm create-addr -t -T static -a "$ZONE_ADDR" "$ZONE_LINK/v4" || log "$ZONE_LINK address failed"
[[ -n $ZONE_GW ]] && { route -n add default "$ZONE_GW" || log "default route failed"; }
log "net: $(ipadm show-addr -p -o addrobj,addr | tr '\n' ' ')"
while IFS=$'\t' read -r name cmd; do
	[[ -n $name ]] || continue
	( while :; do log "service $name start"; /usr/bin/ksh93 -c "$cmd" >> "/var/log/zone-$name.log" 2>&1; log "service $name exited rc=$?"; sleep 10; done ) &
done < "$ZONE_SERVICES"
while :; do sleep 3600; done

#!/usr/bin/ksh93
# zones.sh <spec> start <gz-vnic> <gz-address/prefix> <uplink,...> | <spec> stop   (SMF site/solnix-zones, zones.nix)
# start: (1) the zones' gateway: <gz-vnic> plumbed IPv4-only with the GZ's address (ifconfig: ipadm create-if would plumb
#        IPv6 too, a link-local path to every GZ v6 listener), forwarding on it and the uplinks only (IFF_ROUTER per
#        interface); refuses unless ipfilter is online with rules on <gz-vnic> (fail closed: no filter, no NAT);
#        (2) per declared zone (spec: <name> <zonecfg-file> <install-env> <autostart>): configure (create -F -b), and
#        re-install when the zone is not installed or its stamp (install env + zonecfg file, both store paths) differs,
#        a fresh root each time (the zone keeps no state but its bindMounts); boot it if autostart;
#        (3) every zone this service made (zonecfg attr solnix-zone = managed) that the spec no longer names: halt,
#        uninstall, delete. A zone without the attr is never touched.
# stop: halt the declared zones (they boot again at the next start).
set -o pipefail
export PATH=${ZONES_PATH:+$ZONES_PATH:}/usr/sbin:/usr/bin:/sbin	# ZONES_PATH: the test's stubs
SPEC=${1:?usage: zones.sh <spec> start|stop ...}
ZROOT=${ZONES_ROOT:-/var/lib/solnix/zones}
log() { print -r -- "solnix-zones: $*"; }
state() { zoneadm -z "$1" list -p 2> /dev/null | cut -d: -f3; }
attr() { zonecfg -z "$1" info attr name="$2" 2> /dev/null | sed -n 's/^[[:space:]]*value: //p'; }
rc=0
typeset -A want
while read -r n c e a; do [[ -n $n ]] && want[$n]="$c $e $a"; done < "$SPEC"

remove() {   # a managed zone that is no longer declared
	typeset s=$(state "$1")
	[[ $s == @(running|ready|shutting_down|down) ]] && { zoneadm -z "$1" halt || { log "FAILED halt $1"; rc=1; return; }; }
	s=$(state "$1")
	[[ $s == @(installed|incomplete) ]] && { zoneadm -z "$1" uninstall -F || zoneadm -z "$1" mark -F configured || { log "FAILED uninstall $1"; rc=1; return; }; }
	zonecfg -z "$1" delete -F || { log "FAILED delete $1"; rc=1; return; }
	rm -f "$ZROOT/$1/solnix-stamp"; rmdir "$ZROOT/$1" 2> /dev/null
	log "removed zone $1"
}

case $2 in
stop)
	for n in "${!want[@]}"; do [[ $(state $n) == @(running|ready) ]] && zoneadm -z "$n" halt; done
	exit 0 ;;
start) ;;
*) print -u2 "usage: $0 <spec> start <gz-vnic> <gz-address> <uplinks> | stop"; exit 2 ;;
esac
GZV=$3 GZA=$4 UPL=$5

# 1. the gateway, only when a zone is declared (the removal pass below needs none)
if (( ${#want[@]} > 0 )) && [[ $GZV != - ]]; then
	[[ $(svcs -H -o state network/ipfilter:default) == online ]] || { log "FATAL: svc:/network/ipfilter is not online: no unfiltered zone gateway"; exit 95; }
	ipfstat -i | grep -q "on $GZV " || { log "FATAL: ipf has no rules on $GZV (solnix.firewall.extraRules not loaded)"; exit 95; }
	ifconfig "$GZV" > /dev/null 2>&1 || ifconfig "$GZV" plumb || { log "FATAL: plumb $GZV"; exit 95; }
	ifconfig "$GZV" "$GZA" up || { log "FATAL: address $GZA on $GZV"; exit 95; }
	ipf -y	# bind the loaded rules that name the new interface
	# Forwarding on the gateway VNIC is required (we just plumbed it).  Each uplink only when it is present: a
	# generation may name an uplink the host does not have (EC2 bakes ena0 into networking.interfaces; a laptop
	# has iwx0 instead), and a missing uplink must degrade, not send the service to maintenance.
	ifconfig "$GZV" router || { log "FATAL: forwarding on $GZV"; exit 95; }
	for l in ${UPL//,/ }; do
		ifconfig "$l" > /dev/null 2>&1 || { log "uplink $l absent: skipping forwarding on it (NAT rules naming it never match)"; continue; }
		ifconfig "$l" router || { log "FATAL: forwarding on $l"; exit 95; }
	done
fi

# 2. the declared zones
for n in "${!want[@]}"; do
	print -r -- "${want[$n]}" | read -r cfgf env auto
	s=$(state "$n")
	if [[ -n $s ]] && [[ $(attr "$n" solnix-zone) != managed ]]; then
		log "zone $n exists and was not made by solnix.zones: left alone"; rc=1; continue
	fi
	zp=$ZROOT/$n stamp="$env $cfgf"
	if [[ $s != @(installed|ready|running) || $(cat "$zp/solnix-stamp" 2> /dev/null) != "$stamp" ]]; then
		[[ $s == @(ready|running) ]] && { zoneadm -z "$n" halt || { log "FAILED halt $n"; rc=1; continue; }; }
		[[ $(state "$n") == @(installed|incomplete) ]] && { zoneadm -z "$n" uninstall -F || zoneadm -z "$n" mark -F configured || { log "FAILED uninstall $n"; rc=1; continue; }; }
		mkdir -p "$zp" && chmod 0700 "$zp" && rm -f "$zp/solnix-stamp" || { log "FAILED zonepath $zp"; rc=1; continue; }
		zonecfg -z "$n" -f "$cfgf" || { log "FAILED zonecfg $n ($cfgf)"; rc=1; continue; }
		zoneadm -z "$n" install || { log "FAILED install $n"; rc=1; continue; }
		print -r -- "$stamp" > "$zp/solnix-stamp"
		log "installed zone $n"
	fi
	if [[ $auto == true && $(state "$n") != running ]]; then
		zoneadm -z "$n" boot && log "booted zone $n" || { log "FAILED boot $n"; rc=1; }
	fi
done

# 3. managed zones the generation no longer declares
for n in $(zoneadm list -cp | cut -d: -f2); do
	[[ $n == global || -n ${want[$n]} ]] && continue
	[[ $(attr "$n" solnix-zone) == managed ]] && remove "$n"
done
# 4. zone roots no configured zone owns. /etc/zones is per boot environment but the zonepaths are on the shared /var/lib,
# so a generation booted as a new BE without a zone never sees it in its index (cloned from a BE that never had it):
# its root would stay behind. A dir with our stamp and no zone of that name in this BE is such a leftover.
for d in "$ZROOT"/*/solnix-stamp; do
	[[ -f $d ]] || continue
	d=${d%/solnix-stamp} n=${d##*/}
	[[ -n ${want[$n]} || -n $(state "$n") ]] && continue
	find "$d" -depth -delete 2> /dev/null
	[[ -e $d ]] && { log "FAILED to remove the leftover root of zone $n ($d)"; rc=1; } || log "removed the leftover root of zone $n (no zone $n in this boot environment)"
done
exit $rc

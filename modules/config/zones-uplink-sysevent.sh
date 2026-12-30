#!/usr/bin/ksh93
# zones-uplink-sysevent.sh <uplink,...> <link>   (syseventd handler, modules/config/zones.nix)
# syseventd runs this on an EC_datalink event (ESC_datalink_phys_add: a new physical link, or
# ESC_datalink_link_state: a link changed state) whose "link" attribute the sysevent.conf macro passes as <link>.
# A zones uplink can plumb after boot (lixi's USB-C usbecm NIC enumerates ~8 min late, after site/solnix-zones has
# already reconciled); zones.sh set IFF_ROUTER only on uplinks present at that reconcile, so the late NIC carried the
# default route without forwarding and the lx zone had no internet until a hand `ifconfig usbecmN router`.
# The fix reuses the existing reconcile: when the appearing link is one of the configured uplinks, refresh
# site/solnix-zones.  Its refresh method re-runs the full uplink reconcile, which does `ifconfig <uplink> router` for
# every PRESENT uplink and skips absent ones -- idempotent, and it never faults on a missing uplink.
# Guards: do nothing when no uplink is configured (no NATed zones) or when <link> is not one of the uplinks, so an
# unrelated NIC event is a cheap no-op.
set -o pipefail
export PATH=${ZUS_PATH:+$ZUS_PATH:}/usr/sbin:/usr/bin:/sbin	# ZUS_PATH: the test's stub svcadm
UPL=${1:?usage: zones-uplink-sysevent.sh <uplink,...> <link>}
LINK=${2:?usage: zones-uplink-sysevent.sh <uplink,...> <link>}
log() { print -r -- "solnix-zones-uplink: $*"; }

# No uplink declared (no NATed zones): nothing to forward, so never touch the service.
[[ $UPL == - || -z $UPL ]] && exit 0

# Only a configured uplink matters; any other datalink event is ignored.
for u in ${UPL//,/ }; do
	if [[ $LINK == "$u" ]]; then
		# The reconcile is idempotent: refresh re-applies router to present uplinks and skips absent ones.
		if svcadm refresh svc:/site/solnix-zones:default; then
			log "uplink $LINK appeared: refreshed site/solnix-zones (re-applies forwarding to present uplinks)"
		else
			log "uplink $LINK appeared but svcadm refresh site/solnix-zones failed"
		fi
		exit 0
	fi
done
exit 0

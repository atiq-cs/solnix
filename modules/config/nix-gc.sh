#!/sbin/sh
# nix-gc: nix.gc.automatic (modules/config/nix-gc.nix).  Run nix-collect-garbage on a schedule, the way
# NixOS's nix-gc.timer and nix-gc.service do.  SMF has no periodic model, so this is one contract loop
# (core-prune.sh and census do the same): once a minute it asks whether a date in NIX_GC_DATES came due
# since the last run, and runs a pass when one did.  The time of the last run is kept in a stamp file, so
# a run missed while the machine was off happens at the next start (systemd's Persistent=true, the NixOS
# default); the first start only writes the stamp, as systemd does.
#
# A pass:  reap-be roots         every boot environment (BE) keeps what it needs from the store
#          $NIX_GC_COLLECT       nix-collect-garbage <nix.gc.options>
#          reap-be               destroy the BEs of the generations that just went
#          $NIX_GC_COLLECT       again when a BE went: only now is its closure garbage
# Nothing is collected when reap-be cannot say what the bootable BEs need.
#
#   nix-gc --once                               one pass now, then exit
#   nix-gc --tick <now> <dow> <dom> <ssm>       what the loop does each minute, at a given time (the unit test)
#   nix-gc --last-due <now> <dow> <dom> <ssm> <spec>   pure: when <spec> last came due (the unit test)
# NIX_GC_DATES is a list of specs, made from nix.gc.dates by the module:
#   h  every hour    d:<s>  daily, <s> seconds after midnight    w:<1-7>:<s>  weekly, Monday = 1
#   m  the first of the month at midnight
set -u
PATH=/usr/bin:/usr/sbin:/sbin:$PATH
: "${NIX_GC_STATE:=/var/lib/solnix/nix-gc}" "${NIX_GC_INTERVAL:=60}" "${REAP_BE:=/run/current-system/bin/reap-be}"

# last_due <now> <dow> <dom> <ssm> <spec>: the latest time, in seconds since the epoch and not after
# <now>, at which <spec> was due.  <dow> is today's weekday (1 = Monday), <dom> the day of the month,
# <ssm> the seconds since local midnight.  A day is taken as 86400 s, so a change to or from summer
# time moves that day's run by an hour.
last_due() {
	_mid=$(($1 - $4))
	case "$5" in
		h) _t=$(($1 - $4 % 3600)) ;;
		d:*) _t=$((_mid + ${5#d:})); [ "$_t" -le "$1" ] || _t=$((_t - 86400)) ;;
		w:*) _s=${5#w:}; _t=$((_mid - ($2 - ${_s%%:*} + 7) % 7 * 86400 + ${_s#*:})); [ "$_t" -le "$1" ] || _t=$((_t - 604800)) ;;
		m) _t=$((_mid - ($3 - 1) * 86400)) ;;
		*) echo "nix-gc: bad date spec '$5'" >&2; return 64 ;;
	esac
	echo "$_t"
}

# NIX_GC_COLLECT is shell text from the module: nix-collect-garbage and nix.gc.options.
collect() { sh -c "$NIX_GC_COLLECT"; }

pass() {
	echo "nix-gc: $(date '+%Y-%m-%d %H:%M:%S') collecting"
	"$REAP_BE" roots || { echo "nix-gc: not collecting: reap-be could not root what the boot environments need (above)" >&2; return 1; }	# guard:roots
	collect || { echo "nix-gc: nix-collect-garbage failed" >&2; return 1; }
	_reaped=$("$REAP_BE" 2>&1); echo "$_reaped"
	case "$_reaped" in *"reap-be: destroyed "*) collect ;; esac
	echo "nix-gc: $(date '+%Y-%m-%d %H:%M:%S') done"
}

# tick <now> <dow> <dom> <ssm>: run a pass when a date came due after the stamp.  The stamp is written
# before the pass, so a pass that fails is not tried again every minute.
tick() {
	_last=$(cat "$NIX_GC_STATE/stamp" 2>/dev/null)
	# no stamp (the first start), or one from the future (the clock went back): start counting from now
	case "$_last" in ''|*[!0-9]*) _last=$(($1 + 1)) ;; esac
	[ "$_last" -le "$1" ] || { echo "$1" > "$NIX_GC_STATE/stamp"; return 0; }
	for _spec in $NIX_GC_DATES; do
		_due=$(last_due "$1" "$2" "$3" "$4" "$_spec") || return 64
		[ "$_due" -gt "$_last" ] || continue	# guard:due
		echo "$1" > "$NIX_GC_STATE/stamp"
		pass
		return 0
	done
}

case "${1:-}" in
	--last-due) shift; last_due "$@"; exit ;;
	--once) : "${NIX_GC_COLLECT:?}"; pass; exit ;;
	--tick) : "${NIX_GC_COLLECT:?}" "${NIX_GC_DATES:?}"; shift; mkdir -p "$NIX_GC_STATE" && tick "$@"; exit ;;
	"") : "${NIX_GC_COLLECT:?}" "${NIX_GC_DATES:?}" ;;
	*) echo "usage: nix-gc [--once | --tick <now> <dow> <dom> <ssm> | --last-due <now> <dow> <dom> <ssm> <spec>]" >&2; exit 64 ;;
esac
mkdir -p "$NIX_GC_STATE" || exit 1
while :; do
	# shellcheck disable=SC2046 # six numbers, split on purpose
	set -- $(date '+%s %u %d %H %M %S')
	# ${x#0}: 08 and 09 are not octal numbers
	tick "$1" "$2" "${3#0}" $((${4#0} * 3600 + ${5#0} * 60 + ${6#0})) || exit
	sleep "$NIX_GC_INTERVAL"
done

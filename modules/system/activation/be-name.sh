#!/sbin/sh
# be-name.sh <toplevel>: what may happen to a boot environment (BE) that already has the name the
# generation of <toplevel> gets.  Generation N is BE solnix-N.  Prints one verdict and exits 0, or
# says why and exits 1:
#   none                 no BE of that name
#   keep solnix-<N>      it holds <toplevel> and carries a flag (running, boot default, boot-once):
#                        do_boot activates it as it is
#   recreate solnix-<N>  it holds <toplevel> and carries no flag: do_boot destroys it WITHOUT -f and
#                        -s, so libbe itself refuses one that is mounted or has a snapshot, and makes
#                        it again
# A BE that holds anything else is never destroyed: the operator is told.  nix-env numbers a new
# generation one above the highest that is left, so after the newest generations are deleted
# (nix-collect-garbage -d on a profile that was switched back) a new one takes the number, and so the
# BE name, of a deleted one, and that BE may be the boot default.  Deleting the BEs of deleted
# generations is reap-be's work, by its own rules.
# What a BE holds is its run/booted-system (install-be writes it), NOT the profile: solnix-rebuild
# registers the generation before do_boot runs, so system-<N>-link may already name <toplevel> while
# BE solnix-<N> is an older generation's.  solnix-rebuild asks here before it registers, so that a
# refusal leaves the profile as it was; do_boot asks again.
# Each guard sits on a line of its own that ends in a guard: tag; scripts/test-be-name.sh deletes
# each line in turn and expects the matching case to fail.
# shellcheck disable=SC2012 # the proto has no readlink or find -printf; these names hold no odd characters
set -u
PATH=/usr/sbin:/usr/bin:/sbin:$PATH
: "${BEADM:=beadm}" "${ZFS:=zfs}" "${BE_PROFILES:=/nix/var/nix/profiles}" "${BE_PEEK:=/var/run/solnix-be-name}"
[ $# = 1 ] || { echo "usage: be-name <toplevel>" >&2; exit 64; }
_readlink() { [ -h "$1" ] || return 1; ls -ld "$1" 2>/dev/null | sed -n 's/.* -> //p'; }
refuse() { echo "FATAL: $*" >&2; exit 1; }

# The number `nix-env --set` uses (profiles.cc, createGeneration): that of the highest generation
# when it already is <toplevel> (nothing is added, or solnix-rebuild has registered it), else one more.
last=$(ls "$BE_PROFILES" 2>/dev/null | sed -n 's/^system-\([0-9][0-9]*\)-link$/\1/p' | sort -n | tail -1)
if [ -n "$last" ] && [ "$(_readlink "$BE_PROFILES/system-$last-link")" = "$1" ]; then n=$last reg=1; else n=$((${last:-0} + 1)) reg=0; fi
be=solnix-$n

list=$("$BEADM" list -H) || refuse "beadm list failed; nothing changed"
line=$(printf '%s\n' "$list" | awk -F';' -v b="$be" '$1 == b')
[ -n "$line" ] || { echo none; exit 0; }
flags=$(printf '%s\n' "$line" | awk -F';' '{ print $3 }')
mnt=$(printf '%s\n' "$line" | awk -F';' '{ print $4 }')

# The toplevel the BE boots, read where it is mounted, or through a short mount of its own.
if [ -n "$mnt" ]; then
	has=$(_readlink "${mnt%/}/run/booted-system")
else
	mkdir -p "$BE_PEEK" || refuse "cannot make $BE_PEEK; nothing changed"
	# What lies at $BE_PEEK after a mount that failed is not this BE: another one may be mounted there.
	"$BEADM" mount "$be" "$BE_PEEK" > /dev/null; _m=$?
	[ $_m = 0 ] || refuse "cannot mount $be to see what it holds; nothing changed"	# guard:mount
	has=$(_readlink "$BE_PEEK/run/booted-system")
	"$BEADM" unmount "$be" > /dev/null; _u=$?
	[ $_u = 0 ] || refuse "$be is left mounted at $BE_PEEK: beadm unmount failed; nothing else changed"	# guard:unmount
fi
# Registering what the BE holds gives it generation $n back, while that number is still free.
way=; [ -z "$has" ] || [ "$reg" = 1 ] || way="To keep it, make what it holds generation $n again (nix-env -p $BE_PROFILES/system --set $has).  "
[ "$has" = "$1" ] || refuse "generation $n is to be boot environment $be, but a BE of that name exists and holds ${has:-nothing this can read} (flags '$flags'): the generation it was made for is deleted, or it was not finished.  solnix-rebuild does not destroy it.  ${way}Or destroy it (beadm destroy $be), or rename it (beadm rename $be <name>; beadm refuses that for the running BE and the boot default).  Then run this again.  See docs/store-and-be-retention.md."	# guard:holds
# do_boot activates a BE as its last step, so a flag on the BE of this generation means it was finished.
[ -z "$flags" ] || { echo "keep $be"; exit 0; }	# guard:flag

# libbe destroys the origin snapshot of a BE along with it, whatever its name (be_create.c, _be_destroy).
# One that libbe did not name itself (be_auto_snap_name: %F-%T) was made by a person.
root=$("$ZFS" list -H -o name /) || refuse "cannot name the root dataset; nothing changed"
origin=$("$ZFS" list -H -o origin "${root%/*}/$be") || refuse "cannot read the origin of $be; nothing changed"
case "${origin#*@}" in
	-|[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]-[0-9][0-9]:[0-9][0-9]:[0-9][0-9]) ;;
	*) refuse "the boot environment $be of this generation exists, and its origin '$origin' is a snapshot beadm did not make, which would go with it.  Rename or destroy $be by hand, then run this again." ;;	# guard:origin
esac
echo "recreate $be"

#!/sbin/sh
# reap-be: keep the boot environments (BEs) in step with the system generations.
#
# Generation N of the system profile boots from BE solnix-<N> (switch-to-configuration,
# do_boot).  NixOS drops the boot entry of a deleted generation at the next bootloader
# install (systemd-boot-builder.py remove_old_entries, by file name).  A BE holds disk
# space where a boot entry does not, so here the BE of a deleted generation is destroyed:
# before every switch/boot makes its new BE, and by the nix-gc service after it collects.
#
# A BE that exists must also boot.  Its userland is in the shared store, and once its
# generation link is gone nothing else roots that.  So every BE of a generation gets a GC
# root of its own, $REAP_ROOTS/<be> -> its toplevel, written while the link is there and
# removed only with the BE.  The boot default can be an older generation than the profile's
# current one (a BE staged boot-once with the old default kept), and nix-collect-garbage -d
# or --delete-older-than deletes every link but the current one: without the root the next
# collection would empty the BE the machine boots by default.
#
# The flags of `beadm list` say what the machine boots NEXT, and they move: every switch/boot
# makes its new BE the default, and the BE that was the default until then shows no flag,
# although it is the one to go back to.  So a BE is destroyed only if it was there, without a
# flag, when the machine booted, and has shown none at any run since.  $REAP_RECORD is that
# memory: the BE list as init found it before it started SMF (`reap-be note`, from the BE's
# inittab), on tmpfs, plus a line for every BE a later run saw flagged.  No record (a BE laid
# without that inittab line, or the file removed) means nothing is destroyed until the next boot.
#
# A BE that a person marked is left alone: one with a snapshot whose name beadm did not give
# it (its own, or its origin), a mounted one, and any name but solnix-<N>.
#
#   reap-be            refresh the GC roots, then destroy the BEs of deleted generations
#   reap-be -n         print what would be destroyed; change nothing
#   reap-be roots      refresh the GC roots only (nix-gc runs this before it collects)
#   reap-be note       write the record; a no-op once SMF has started
#   reap-be --select <profiles-dir> <record>   pure: `beadm list -H` on stdin, the BEs to destroy on stdout
# Exit 2: refused to act (the profile or the BE list was not understood); nothing was changed.
# Exit 1 (roots): a BE that boots next has neither a generation link nor a root.
#
# NB: libbe refuses to destroy only the RUNNING BE (lib/libbe/common/be_create.c, be_destroy:
# BE_ERR_DESTROY_CURR_BE).  Asked to destroy the boot default it quietly makes the running BE
# the default and goes on (measured), and asked to destroy a pending boot-once BE it clears
# nextboot and goes on.  The exclusions in select_bes are the only guard.  Each one sits on a
# line of its own that ends in an excl: or guard: tag; scripts/test-reap-be.sh deletes each
# line in turn and expects the matching case to fail.
# shellcheck disable=SC2012,SC2010 # the proto has no readlink or find -printf; these names hold no odd characters
set -u
PATH=/usr/sbin:/usr/bin:/sbin:$PATH
: "${BEADM:=beadm}" "${ZFS:=zfs}" "${REAP_RECORD:=/etc/svc/volatile/solnix-be-at-boot}" "${REAP_SMF_DOOR:=/etc/svc/volatile/repository_door}"
: "${REAP_PROFILES:=/nix/var/nix/profiles}" "${REAP_ROOTS:=/nix/var/nix/gcroots/solnix-be}" "${REAP_NOTE_SECS:=20}"

# The proto has no readlink(1); derive the target from `ls -l` (as switch-to-configuration does).
_readlink() { [ -h "$1" ] || return 1; ls -ld "$1" 2>/dev/null | sed -n 's/.* -> //p'; }

# understood <profiles-dir>: stdin is `beadm list -H` (name;uuid;active;mountpoint;space;policy;created,
# cmd/beadm/beadm.c; active is a string of N running, R boot default, T boot-once pending, x/b in a zone).
# Returns 2, and says why, when the profile is not there (the shared store is not mounted: every
# generation would look deleted), or the list has a line that is not seven fields or does not show
# exactly one running BE and one boot default.
understood() {
	[ -h "$1/system" ] || { echo "reap-be: no system profile at $1 (is the store mounted?); nothing done" >&2; return 2; }	# guard:profile
	ls "$1" | grep '^system-[0-9][0-9]*-link$' > /dev/null || { echo "reap-be: the profile has no generation link; nothing done" >&2; return 2; }	# guard:nogen
	awk -F';' '
		NF != 7 { bad++ }
		$3 ~ /N/ { n++ }
		$3 ~ /R/ { r++ }
		END {
			if (bad) { print "reap-be: " bad " lines of the BE list do not have 7 fields; nothing done" > "/dev/stderr"; exit 2 }	# guard:fields
			if (n != 1) { print "reap-be: the BE list shows " (n + 0) " running BEs, not 1; nothing done" > "/dev/stderr"; exit 2 }	# guard:running
			if (r != 1) { print "reap-be: the BE list shows " (r + 0) " boot defaults, not 1; nothing done" > "/dev/stderr"; exit 2 }	# guard:default
		}'
}

# select_bes <profiles-dir> <record>: stdin is `beadm list -H`.  Prints the BEs to destroy, one per
# line; returns 2 and prints nothing when `understood` refuses.  A BE is known by name and creation
# time, so one made again under a used name is a new one.
select_bes() {
	_in=$(cat)
	printf '%s\n' "$_in" | understood "$1" || return 2
	[ -f "$2" ] || echo "reap-be: no record of the boot environments at boot ($2); nothing is destroyed until the next boot" >&2
	_gens=$(ls "$1" | sed -n 's/^system-\([0-9][0-9]*\)-link$/\1/p' | tr '\n' ' ')
	printf '%s\n' "$_in" | awk -F';' -v gens=" $_gens" -v rec="$2" '
		BEGIN {
			while ((getline l < rec) > 0) {
				if (split(l, f, ";") != 7) continue
				if (f[3] == "") idle[f[1] ";" f[7]] = 1		# no flag at boot
				if (f[3] == "seen") seen[f[1] ";" f[7]] = 1	# a line `look` added
			}
		}
		$1 !~ /^solnix-[1-9][0-9]*$/ { next }		# not a name do_boot gives: never ours to destroy; excl:name
		$3 ~ /N/ { next }				# the running BE; excl:N
		$3 ~ /R/ { next }				# the boot default (libbe would destroy it); excl:R
		$3 ~ /T/ { next }				# boot-once pending (libbe would destroy it); excl:T
		$3 ~ /[^NRT]/ { next }				# a flag this script does not know: kept; excl:flag
		$4 != "" { next }				# mounted: someone is working in it; excl:mounted
		index(gens, " " substr($1, 8) " ") { next }	# its generation exists; excl:link
		!(($1 ";" $7) in idle) { next }			# not recorded without a flag at boot: it was the default or running then, or was made since, or there is no record; excl:atboot
		(($1 ";" $7) in seen) { next }			# seen with a flag at a run since boot; excl:seen
		{ print $1 }'
}

# do_note: write the record, once per boot.  It is only as good as it is early: made after someone
# moved the default by hand it would show the old default without a flag.  So it is written only
# before SMF starts: init runs this from the BE's inittab (be::sysinit, install-be.sh) ahead of
# svc.startd, when no service runs and nobody can be logged in.  svc.configd makes $REAP_SMF_DOOR as
# it starts and nothing removes it before the reboot empties that tmpfs, so run at any later time (by
# hand, from a service, by a live switch) this writes nothing.  Never fails: init ignores the status.
do_note() {
	[ ! -f "$REAP_RECORD" ] || return 0
	[ ! -e "$REAP_SMF_DOOR" ] || { echo "reap-be: SMF has started, so this is not the start of the boot: no record made, nothing is destroyed until the next boot" >&2; return 0; }	# guard:atboot
	# Init waits for this line without bound, so wait for a timer and never for beadm: one stuck in the
	# kernel (a pool whose I/O hangs) may not die on a signal, and is left behind.  The listing goes to a
	# file this shell opened, and once that name is removed the mv fails: a listing that ends late makes
	# no file, stops no timer and is no record.
	_t=$REAP_RECORD.$$
	sleep "$REAP_NOTE_SECS" & _s=$!
	# shellcheck disable=SC2094 # the name is moved, not read
	{ ( { "$BEADM" list -H || echo failed; } >&3; mv "$_t.part" "$_t" && kill "$_s" ) < /dev/null > /dev/null 2>&1 & } 3> "$_t.part" || kill "$_s"
	wait "$_s" 2> /dev/null
	rm -f "$_t.part"	# guard:abandon
	[ -f "$_t" ] || { echo "reap-be: no BE list within $REAP_NOTE_SECS s; no record made, nothing is destroyed until the next boot" >&2; return 0; }
	_l=$(cat "$_t"); rm -f "$_t"
	printf '%s\n' "$_l" | awk -F';' 'NF != 7 { bad = 1 } $3 ~ /N/ { n++ } END { exit (bad || n != 1) }' \
		|| { echo "reap-be: no BE list with one running BE; no record made" >&2; return 0; }
	printf '%s\n' "$_l" > "$REAP_RECORD.new" && mv "$REAP_RECORD.new" "$REAP_RECORD"
}

# look: add a line to the record for every BE that carries a flag now and has none there yet.
look() {
	[ -f "$REAP_RECORD" ] || return 0
	"$BEADM" list -H | awk -F';' -v rec="$REAP_RECORD" '
		BEGIN { while ((getline l < rec) > 0) if (split(l, f, ";") == 7 && f[3] != "") busy[f[1] ";" f[7]] = 1 }
		NF == 7 && $3 != "" && !(($1 ";" $7) in busy) { print $1 ";;seen;;;;" $7 }' >> "$REAP_RECORD"
}

# do_roots: one GC root per BE, as the header says: $REAP_ROOTS/<be> follows system-<N>-link while that
# exists and stays when it is gone.  A root whose BE is gone is removed.  A BE with another name has no
# link, so it gets no root from here; one written by hand is kept for as long as that BE exists.
# Returns 1 when the boot default or a boot-once BE has neither (the running BE has gcroots/booted-system).
do_roots() {
	_list=$("$BEADM" list -H) || { echo "reap-be: beadm list failed; no root changed" >&2; return 2; }
	printf '%s\n' "$_list" | understood "$REAP_PROFILES" || return 2	# guard:roots-sane
	mkdir -p "$REAP_ROOTS" || return 2
	_rc=0 _have=" "
	for _be in $(printf '%s\n' "$_list" | awk -F';' '{ print $1 }'); do
		_have="$_have$_be "
		_t=; case "$_be" in solnix-[1-9]*) _t=$(_readlink "$REAP_PROFILES/system-${_be#solnix-}-link") ;; esac
		[ -z "$_t" ] || [ "$(_readlink "$REAP_ROOTS/$_be")" = "$_t" ] || { rm -f "$REAP_ROOTS/$_be"; ln -s "$_t" "$REAP_ROOTS/$_be"; }	# root:write
		[ -n "$_t" ] || [ -h "$REAP_ROOTS/$_be" ] || ! printf '%s\n' "$_list" | grep "^$_be;[^;]*;[RT][RT]*;" > /dev/null \
			|| { echo "reap-be: $_be boots next but has no generation link and no GC root: a store collection can break it" >&2; _rc=1; }
	done
	for _r in "$REAP_ROOTS"/*; do
		[ -h "$_r" ] || continue
		case "$_have" in *" ${_r##*/} "*) ;; *) rm -f "$_r" ;; esac
	done
	return $_rc
}

# by_beadm <snapshot>: true when the snapshot carries the name libbe gives the ones it makes for a clone
# (be_auto_snap_name: %F-%T), or the argument is "-" (no origin).  Anything else was named by a person.
by_beadm() {
	case "${1#*@}" in
		-|[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]-[0-9][0-9]:[0-9][0-9]:[0-9][0-9]) return 0 ;;
	esac
	return 1
}

# do_reap [-n]: destroy what select_bes names, unless a snapshot a person made would go with it.
# Never -f: a mounted BE is refused by libbe and stays.  libbe removes two kinds of snapshot:
#  - the BE's ORIGIN, when nothing else is cloned from it (_be_destroy).  A BE whose origin has a
#    name beadm did not give it is kept.
#  - with -s, the BE's own.  Without -s libbe refuses a BE that has any, and a BE that another was
#    cloned from has one (the clone's origin), so such BEs would never go.  -s is passed only when
#    every snapshot of the BE has a beadm name: libbe then promotes a clone, which moves the
#    origins to it, and destroys only what no clone uses.  A BE with any other snapshot is kept.
# A kept BE keeps its GC root and is looked at again at every run.
do_reap() {
	_list=$("$BEADM" list -H) || { echo "reap-be: beadm list failed; nothing done" >&2; return 2; }
	_victims=$(printf '%s\n' "$_list" | select_bes "$REAP_PROFILES" "$REAP_RECORD") || return 2
	[ -z "$_victims" ] || _root=$("$ZFS" list -H -o name /) || { echo "reap-be: cannot name the root dataset; nothing done" >&2; return 2; }
	for _be in $_victims; do
		# Each destroy takes seconds, so the list is stale by now.  Select again: a BE activated meanwhile is not taken.
		"$BEADM" list -H | select_bes "$REAP_PROFILES" "$REAP_RECORD" | grep -x "$_be" > /dev/null || { echo "reap-be: kept $_be: no longer selected"; continue; }	# guard:recheck
		_o=$("$ZFS" list -H -o origin "${_root%/*}/$_be" 2>/dev/null)
		by_beadm "$_o" || { echo "reap-be: kept $_be: its origin '$_o' is not a snapshot beadm made, and would go with it"; continue; }	# guard:origin
		_snaps=$("$ZFS" list -H -o name -t snapshot -r "${_root%/*}/$_be") || { echo "reap-be: kept $_be: cannot list its snapshots"; continue; }
		_s='' _hand=''
		for _snap in $_snaps; do _s=-s; by_beadm "$_snap" || _hand=$_snap; done
		[ -z "$_hand" ] || { echo "reap-be: kept $_be: it has the snapshot $_hand, which beadm did not make"; continue; }	# guard:snapshot
		if [ "${1:-}" = -n ]; then echo "reap-be: would destroy $_be (generation ${_be#solnix-} is deleted)"; continue; fi
		# shellcheck disable=SC2086 # $_s is -s or nothing
		if _out=$("$BEADM" destroy -F $_s "$_be" 2>&1); then
			rm -f "$REAP_ROOTS/$_be"
			echo "reap-be: destroyed $_be (generation ${_be#solnix-} is deleted)"
		else
			echo "reap-be: kept $_be: $(echo "$_out" | head -1)"
		fi
	done
}

case "${1:-}" in
	--select) [ $# = 3 ] || { echo "usage: reap-be --select <profiles-dir> <record> < beadm-list-H" >&2; exit 64; }; select_bes "$2" "$3"; exit ;;
	note) do_note; exit ;;
	-n) do_reap -n; exit ;;
	roots|"") ;;
	*) echo "usage: reap-be [-n | roots | note | --select <profiles-dir> <record>]" >&2; exit 64 ;;
esac
look	# before anything is selected: what is flagged now is remembered; guard:look
do_roots; _rrc=$?
[ "${1:-}" = roots ] || do_reap || exit $?
exit $_rrc

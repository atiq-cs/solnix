#!/bin/sh
# test-reap-be.sh [reap-be.sh]: what modules/system/activation/reap-be.sh selects, roots and destroys.
# shellcheck disable=SC2046,SC2005,SC2012,SC2086,SC2116,SC2015,SC2016 # short word lists are joined and split on purpose; ls is all the proto has
# Pure POSIX sh; run anywhere.  beadm and zfs are fakes here (files of `beadm list -H` text and a
# log of the destroy calls), so nothing touches a real boot environment, on an illumos host either.
#
#   sh scripts/test-reap-be.sh        # exits 0 on pass, 1 on any FAIL
#
# Every exclusion and guard is proved twice: its case passes on the script, and the same case FAILS on a
# copy of the script with that one tagged line deleted (the NEG lines).  An exclusion whose removal no
# case notices would be a guard that cannot fail.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
S=${1:-$HERE/../modules/system/activation/reap-be.sh}
FX=$HERE/fixtures/reap-be
T=$(mktemp -d); trap 'rm -r "$T"' EXIT
bad=0
ok() { echo "ok   $*"; }
no() { echo "FAIL $*"; bad=1; }

# profile <dir> [<gen>...]: a system profile with those generation links; `system` names the last one.
profile() {
	_d=$1; shift
	[ ! -d "$_d" ] || rm -r "$_d"
	mkdir -p "$_d"
	for _g in "$@"; do ln -s "/nix/store/top-$_g" "$_d/system-$_g-link"; rm -f "$_d/system"; ln -s "system-$_g-link" "$_d/system"; done
}
_readlink() { ls -ld "$1" 2>/dev/null | sed -n 's/.* -> //p'; }
unflag() { awk -F';' 'BEGIN { OFS = ";" } NF == 7 { $3 = ""; $4 = "" } { print }'; }

# check <case> <want-rc> "<want BEs>": --select over the `beadm list -H` text on stdin, against $P.
# The record of the BEs at boot is $REC; when that is empty it is the same list with every flag
# dropped, so that only the exclusion a case is about stands between a BE and its selection.
REC=''
check() {
	_in=$(cat); _rec=$REC
	[ -n "$_rec" ] || { _rec=$T/rec; printf '%s\n' "$_in" | unflag > "$_rec"; }
	_got=$(printf '%s\n' "$_in" | sh "$R" --select "$P" "$_rec" 2> "$T/err"); _rc=$?
	_got=$(echo $_got)
	[ "$_rc" = "$2" ] && [ "$_got" = "$3" ] || echo "FAILED $1: rc $_rc selected '$_got', want rc $2 '$3'"
}

# The fake beadm.  `list -H` prints $FAKE/list, or $FAKE/list2 once it has been called more often than
# the number in $FAKE/switch-after.  `destroy [-F] [-s] <be>` is logged; like libbe it refuses a BE that
# has a snapshot ($FAKE/snaps) unless -s is given, and one named in $FAKE/refuse; any other is dropped
# from the lists.
cat > "$T/beadm" <<'EOF'
#!/bin/sh
case "$1" in
list)
	[ ! -f "$FAKE/list-fails" ] || exit 1
	[ ! -f "$FAKE/list-sleeps" ] || { sleep "$(cat "$FAKE/list-sleeps")"; : > "$FAKE/listed"; }
	n=$(cat "$FAKE/calls" 2>/dev/null); n=$((${n:-0} + 1)); echo "$n" > "$FAKE/calls"
	if [ -f "$FAKE/switch-after" ] && [ "$n" -gt "$(cat "$FAKE/switch-after")" ]; then cat "$FAKE/list2"; else cat "$FAKE/list"; fi ;;
destroy)
	echo "$*" >> "$FAKE/log"
	for be in "$@"; do :; done
	case " $* " in *" -s "*) ;; *)
		if grep "^tpool/ROOT/$be@" "$FAKE/snaps" > /dev/null 2>&1; then echo "Unable to destroy $be: BE has snapshots."; exit 198; fi ;;
	esac
	if grep -x "$be" "$FAKE/refuse" > /dev/null 2>&1; then echo "Unable to destroy $be: mounted."; exit 199; fi
	for f in "$FAKE/list" "$FAKE/list2"; do [ ! -f "$f" ] || { grep -v "^$be;" "$f" > "$f.n"; mv "$f.n" "$f"; }; done ;;
*) exit 9 ;;
esac
EOF
# The fake zfs: the root dataset is tpool/ROOT/running; an origin is looked up in $FAKE/origins
# ("<dataset> <origin>" lines) and is "-" when there is no such file; the snapshots of a dataset are
# its lines of $FAKE/snaps.  SMF has started when $FAKE/door (svc.configd's door) exists.
cat > "$T/zfs" <<'EOF'
#!/bin/sh
case "$4 $5" in
"name /") echo tpool/ROOT/running ;;
"origin "*)
	[ -f "$FAKE/origins" ] || { echo -; exit 0; }
	o=$(sed -n "s|^$5 ||p" "$FAKE/origins"); [ -n "$o" ] || exit 1
	echo "$o" ;;
"name -t")	# list -H -o name -t snapshot -r <ds>
	[ ! -f "$FAKE/snaps-fail" ] || exit 1
	grep "^$8@" "$FAKE/snaps" 2> /dev/null; exit 0 ;;
*) exit 9 ;;
esac
EOF
chmod +x "$T/beadm" "$T/zfs"
# fake <line>...: a fresh fake state.  The lines are `beadm list -H` as the machine booted: the record
# is made from them the way init makes it before it starts SMF (`reap-be note`, when $R can do that).
fake() {
	FAKE=$T/f; export FAKE
	[ ! -d "$FAKE" ] || rm -r "$FAKE"
	rm -f "$T/record"
	mkdir -p "$FAKE"; : > "$FAKE/log"; printf '%s\n' "$@" > "$FAKE/list"
	reap note 2> /dev/null
}
reap() { REAP_RECORD=$T/record BEADM=$T/beadm ZFS=$T/zfs REAP_SMF_DOOR=$T/f/door REAP_PROFILES=$P REAP_ROOTS=$T/roots sh "$R" "$@"; }
now() { printf '%s\n' "$@" > "$FAKE/list"; }		# the BE list changes after boot
left() { echo $(cd "$T" && ls -d record* 2> /dev/null); }	# the record and anything a note left beside it
destroyed() { echo $(sed -n 's/^destroy -F //p' "$FAKE/log"); }	# "-s solnix-<N>" where -s was passed

# cases <script>: run every case against <script>; one "FAILED <case>: ..." line per failing case.
cases() {
	R=$1; P=$T/p; REC=''

	# --- selection, synthetic.  In each case ONE exclusion is all that keeps the BE named in it. ---
	profile "$P" 2 3
	printf '%s\n' 'solnix-1;;;;1;static;1' 'solnix-2;;;;1;static;2' 'solnix-3;;NR;/;1;static;3' | check plain 0 solnix-1
	profile "$P" 2
	printf '%s\n' 'solnix-2;;R;;1;static;2' 'solnix-3;;N;;1;static;3' | check N 0 ''
	printf '%s\n' 'solnix-1;;R;;1;static;1' 'solnix-2;;N;/;1;static;2' | check R 0 ''
	printf '%s\n' 'solnix-1;;T;;1;static;1' 'solnix-2;;NR;/;1;static;2' | check T 0 ''
	printf '%s\n' 'solnix-1;;x;;1;static;1' 'solnix-3;;b;;1;static;1' 'solnix-2;;NR;/;1;static;2' | check flag 0 ''
	printf '%s\n' 'solnix-1;;;/a;1;static;1' 'solnix-2;;NR;/;1;static;2' | check mounted 0 ''
	# a generation number is compared whole: 1 is not 10, 11 or 100
	profile "$P" 1 12
	printf '%s\n' 'solnix-1;;;;1;static;1' 'solnix-10;;;;1;static;1' 'solnix-100;;;;1;static;1' 'solnix-11;;;;1;static;1' 'solnix-12;;NR;/;1;static;2' \
		| check link 0 'solnix-10 solnix-100 solnix-11'
	profile "$P" 10 12
	printf '%s\n' 'solnix-1;;;;1;static;1' 'solnix-10;;;;1;static;1' 'solnix-100;;;;1;static;1' 'solnix-11;;;;1;static;1' 'solnix-12;;NR;/;1;static;2' \
		| check link 0 'solnix-1 solnix-100 solnix-11'
	# only the exact name solnix-<N> is ours
	profile "$P" 9
	printf '%s\n' 'openindiana;;;;1;static;1' 'solnix-1-backup;;;;1;static;1' 'solnix-07;;;;1;static;1' 'solnix-0;;;;1;static;1' \
		'solnix-;;;;1;static;1' 'Solnix-3;;;;1;static;1' 'solnix-3a;;;;1;static;1' 'backup-solnix-3;;;;1;static;1' 'probe-a;;;;1;static;1' \
		'solnix-9;;NR;/;1;static;2' | check name 0 ''

	# --- the record of the BEs at boot ---
	# A BE is destroyed only if the record shows it without a flag.  solnix-3 was made since boot and
	# solnix-4 was made again under its old name (another creation time): both stay.
	printf '%s\n' 'solnix-1;;;;1;static;1' 'solnix-4;;;;1;static;4' 'solnix-9;;NR;/;1;static;9' > "$T/r1"; REC=$T/r1
	printf '%s\n' 'solnix-1;;;;1;static;1' 'solnix-3;;;;1;static;3' 'solnix-4;;;;1;static;44' 'solnix-9;;NR;/;1;static;9' | check new 0 solnix-1
	# no record (a boot without the service, or the file removed): nothing is selected, and it says why
	REC=$T/no-such-record
	printf '%s\n' 'solnix-1;;;;1;static;1' 'solnix-9;;NR;/;1;static;9' | check norecord 0 ''
	grep 'no record of the boot environments at boot' "$T/err" > /dev/null || echo "FAILED norecord-says: $(head -1 "$T/err")"
	# a record that is not a BE list: nothing is selected
	echo garbage > "$T/r1"; REC=$T/r1
	printf '%s\n' 'solnix-1;;;;1;static;1' 'solnix-9;;NR;/;1;static;9' | check badrecord 0 ''
	REC=''

	# --- refusals: rc 2 and nothing selected ---
	P=$T/absent
	printf '%s\n' 'solnix-1;;;;1;static;1' 'solnix-2;;NR;/;1;static;2' | check nodir 2 ''
	P=$T/p; profile "$P" 2; rm -f "$P/system"		# generation links but no `system`
	printf '%s\n' 'solnix-1;;;;1;static;1' 'solnix-2;;NR;/;1;static;2' | check noprofile 2 ''
	profile "$P"; ln -s system-2-link "$P/system"		# `system` dangles, no generation link
	printf '%s\n' 'solnix-1;;;;1;static;1' 'solnix-2;;NR;/;1;static;2' | check nogen 2 ''
	profile "$P" 2
	printf '%s\n' 'solnix-1;;;;1;static;1' 'solnix-2;;R;;1;static;2' | check norunning 2 ''
	printf '%s\n' 'solnix-1;;;;1;static;1' 'solnix-2;;NR;/;1;static;2' 'solnix-3;;N;/;1;static;2' | check tworunning 2 ''
	printf '%s\n' 'solnix-1;;;;1;static;1' 'solnix-2;;N;/;1;static;2' | check nodefault 2 ''
	printf '%s\n' 'solnix-1' 'solnix-2;;NR;/;1;static;2' | check fields 2 ''
	printf '%s\n' 'BE       Active Mountpoint Space   Policy Created' 'solnix-1 -      -          1.0M    static 2026-12-23 18:39' \
		'solnix-2 NR     /          358.47M static 2026-12-23 18:39' | check nothuman 2 ''
	: | check empty 2 ''

	# --- the laptop's real list (102 BEs, 107 generations; solnix-105 is R, solnix-107 is N) ---
	LIXI=$FX/lixi-beadm-list-H-20261226.txt
	profile "$P" $(cat "$FX/lixi-system-generations-20261226.txt")
	check lixi-today 0 '' < "$LIXI"
	# generations 3, 50, 60 deleted, and 28 (which has no BE), 105 (R) and 107 (N)
	profile "$P" $(grep -v -x -e 3 -e 28 -e 50 -e 60 -e 105 -e 107 "$FX/lixi-system-generations-20261226.txt")
	check lixi-some 0 'solnix-3 solnix-50 solnix-60' < "$LIXI"
	# what nix-collect-garbage -d leaves: the current generation only.  All but R and N go: 100 BEs.
	profile "$P" 107
	unflag < "$LIXI" > "$T/rec"
	_sel=$(sh "$R" --select "$P" "$T/rec" < "$LIXI" 2> /dev/null)
	[ "$(echo "$_sel" | grep -c .)" = 100 ] && ! echo "$_sel" | grep -x -e solnix-105 -e solnix-107 > /dev/null \
		|| echo "FAILED lixi-d: $(echo "$_sel" | grep -c .) selected, want 100 without solnix-105 and solnix-107"
	# the same with solnix-106 staged boot-once
	_sel=$(sed 's/^solnix-106;;;/solnix-106;;T;/' "$LIXI" | sh "$R" --select "$P" "$T/rec" 2> /dev/null)
	[ "$(echo "$_sel" | grep -c .)" = 99 ] && ! echo "$_sel" | grep -x -e solnix-105 -e solnix-106 -e solnix-107 > /dev/null \
		|| echo "FAILED lixi-T: $(echo "$_sel" | grep -c .) selected, want 99 without solnix-105, -106, -107"
	# The laptop's everyday pattern: a permanent default (105) and a newer BE running (107).  A collection
	# has deleted generations 3, 50 and 105.  `solnix-rebuild boot` then makes solnix-108 and moves the
	# default to it, so solnix-105 shows no flag, and it has no link.  It was the default when the machine
	# booted (the record is the real list): it must stay, to be made the default again.
	profile "$P" $(grep -v -x -e 3 -e 50 -e 105 "$FX/lixi-system-generations-20261226.txt") 108
	REC=$LIXI
	{ sed 's/^solnix-105;;R;/solnix-105;;;/' "$LIXI"; echo 'solnix-108;;R;;40000000;static;1798270000'; } | check lixi-stage 0 'solnix-3 solnix-50'
	REC=''

	# --- the record, the GC roots and the destroy, against the fakes ---
	[ ! -d "$T/roots" ] || rm -r "$T/roots"
	# init writes the record once, and only before SMF has started
	profile "$P" 1 2
	fake 'solnix-1;;;;1;static;1' 'solnix-2;;NR;/;1;static;2'
	[ "$(cat "$T/record" 2>/dev/null)" = "$(cat "$FAKE/list")" ] || echo "FAILED note: the record is not the BE list at boot"
	now 'solnix-1;;R;;1;static;1' 'solnix-2;;N;/;1;static;2'; reap note
	grep '^solnix-1;;;' "$T/record" > /dev/null 2>&1 || echo "FAILED note-once: a second note rewrote the record"
	# Run late (SMF has started: by hand, from a service, a live switch; someone may have moved the default
	# by hand by now): no record is made, and so nothing is destroyed until the next boot.
	fake 'solnix-1;;;;1;static;1' 'solnix-2;;NR;/;1;static;2'; rm -f "$T/record"; : > "$FAKE/door"
	reap note 2> /dev/null; _rc=$?; rm -f "$P/system-1-link"; reap > "$T/out" 2>&1
	[ "$_rc" = 0 ] && [ ! -f "$T/record" ] && [ -z "$(destroyed)" ] && grep 'no record of the boot environments' "$T/out" > /dev/null \
		|| echo "FAILED note-late: rc $_rc, record $([ -f "$T/record" ] && echo written || echo absent), destroyed '$(destroyed)'"
	# no usable BE list at boot (the installer's live media): no record, and the service does not fail
	fake 'solnix-1;;;;1;static;1'; rm -f "$T/record"; : > "$FAKE/list-fails"
	reap note 2> /dev/null; _rc=$?
	[ "$_rc" = 0 ] && [ ! -f "$T/record" ] || echo "FAILED note-nolist: rc $_rc"
	profile "$P" 1 2 3
	fake 'solnix-1;;;;1;static;1' 'solnix-2;;R;;1;static;2' 'solnix-3;;N;/;1;static;3' 'openindiana;;;;1;static;0' '1;;;;1;static;0'
	mkdir -p "$T/roots"; ln -s /nix/store/gone "$T/roots/solnix-9"		# a root whose BE is gone
	reap roots > "$T/out" 2>&1; _rc=$?
	[ "$_rc" = 0 ] && [ "$(echo $(ls "$T/roots"))" = 'solnix-1 solnix-2 solnix-3' ] && [ "$(_readlink "$T/roots/solnix-2")" = /nix/store/top-2 ] \
		|| echo "FAILED roots-write: rc $_rc, roots '$(echo $(ls "$T/roots"))', solnix-2 -> '$(_readlink "$T/roots/solnix-2")'"
	# The hazard: the boot default (2) is older than the current generation (3), and a collection deletes every link but 3.
	rm -f "$P/system-1-link" "$P/system-2-link"
	reap > "$T/out" 2>&1; _rc=$?
	[ "$_rc" = 0 ] && [ "$(destroyed)" = solnix-1 ] && [ "$(_readlink "$T/roots/solnix-2")" = /nix/store/top-2 ] && [ ! -h "$T/roots/solnix-1" ] \
		|| echo "FAILED roots-keep: rc $_rc, destroyed '$(destroyed)', roots '$(echo $(ls "$T/roots"))'; $(head -2 "$T/out")"
	grep -e ' -f' -e 'destroy -[a-zA-Z]*f' "$FAKE/log" > /dev/null && echo "FAILED destroy-args: -f passed"
	# a generation number used again: the root follows the link
	ln -s /nix/store/top-2b "$P/system-2-link"
	reap roots > /dev/null 2>&1
	[ "$(_readlink "$T/roots/solnix-2")" = /nix/store/top-2b ] || echo "FAILED roots-retarget: solnix-2 -> '$(_readlink "$T/roots/solnix-2")'"

	# a BE that boots next with neither link nor root: say so, rc 1
	rm -r "$T/roots"; profile "$P" 3
	fake 'solnix-2;;R;;1;static;2' 'solnix-3;;N;/;1;static;3'
	reap roots > "$T/out" 2>&1; _rc=$?
	[ "$_rc" = 1 ] && grep 'solnix-2 boots next' "$T/out" > /dev/null || echo "FAILED roots-warn: rc $_rc; $(head -1 "$T/out")"
	# the same for a default that is not a solnix-<N> BE; a root written by hand for it is kept and settles it
	fake 'known-good;;R;;1;static;2' 'solnix-3;;N;/;1;static;3'
	reap roots > "$T/out" 2>&1; _rc=$?
	[ "$_rc" = 1 ] && grep 'known-good boots next' "$T/out" > /dev/null || echo "FAILED roots-warn-other: rc $_rc; $(head -1 "$T/out")"
	ln -s /nix/store/top-kg "$T/roots/known-good"
	reap roots > "$T/out" 2>&1; _rc=$?
	[ "$_rc" = 0 ] && [ -h "$T/roots/known-good" ] || echo "FAILED roots-byhand: rc $_rc; $(head -1 "$T/out")"
	# the running BE needs neither: gcroots/booted-system has it
	rm -r "$T/roots"; fake 'solnix-2;;NR;/;1;static;2'
	reap roots > "$T/out" 2>&1; _rc=$?
	[ "$_rc" = 0 ] || echo "FAILED roots-running: rc $_rc; $(head -1 "$T/out")"
	# a list that makes no sense (no running BE) must not cost a root
	mkdir -p "$T/roots"; ln -s /nix/store/top-7 "$T/roots/solnix-7"
	fake 'solnix-2;;NR;/;1;static;2'; now 'solnix-2;;R;;1;static;2'
	reap roots > "$T/out" 2>&1; _rc=$?
	[ "$_rc" = 2 ] && [ -h "$T/roots/solnix-7" ] || echo "FAILED roots-sane: rc $_rc, solnix-7 root $([ -h "$T/roots/solnix-7" ] && echo kept || echo removed)"

	# libbe refuses a BE (here: mounted since the list was read): it stays, and so does its root
	rm -r "$T/roots"; profile "$P" 1 3
	fake 'solnix-1;;;;1;static;1' 'solnix-3;;NR;/;1;static;3'; echo solnix-1 > "$FAKE/refuse"
	reap roots > /dev/null 2>&1; rm -f "$P/system-1-link"
	reap > "$T/out" 2>&1; _rc=$?
	[ "$_rc" = 0 ] && grep 'kept solnix-1: Unable to destroy' "$T/out" > /dev/null && [ "$(_readlink "$T/roots/solnix-1")" = /nix/store/top-1 ] \
		|| echo "FAILED refused: rc $_rc, root '$(_readlink "$T/roots/solnix-1")'; $(head -1 "$T/out")"

	# Snapshots.  solnix-1 has one a person made, next to one of beadm's: kept, and no destroy is tried.
	# solnix-2 has only beadm's (the origin of solnix-4): destroyed, with -s.  solnix-3 has none: no -s.
	profile "$P" 4 5
	fake 'solnix-1;;;;1;static;1' 'solnix-2;;;;1;static;2' 'solnix-3;;;;1;static;3' 'solnix-4;;;;1;static;4' 'solnix-5;;NR;/;1;static;5'
	printf '%s\n' 'tpool/ROOT/solnix-1@2026-11-22-10:00:00' 'tpool/ROOT/solnix-1@known-good-20261122' 'tpool/ROOT/solnix-2@2026-12-26-07:16:09' \
		'tpool/ROOT/solnix-5@2026-12-27-01:02:03' 'tpool/ROOT/solnix-5@keep' > "$FAKE/snaps"
	reap > "$T/out" 2>&1; _rc=$?
	[ "$_rc" = 0 ] && [ "$(destroyed)" = '-s solnix-2 solnix-3' ] && grep 'kept solnix-1: it has the snapshot tpool/ROOT/solnix-1@known-good-20261122' "$T/out" > /dev/null \
		|| echo "FAILED snapshot: rc $_rc, destroy calls '$(destroyed)'; $(grep kept "$T/out" | head -1)"
	reap -n > "$T/out" 2>&1		# -n says the same, and destroys nothing more
	grep 'kept solnix-1: it has the snapshot' "$T/out" > /dev/null && ! grep 'would destroy solnix-1' "$T/out" > /dev/null && [ "$(destroyed)" = '-s solnix-2 solnix-3' ] \
		|| echo "FAILED snapshot-dry: $(head -1 "$T/out")"
	# names that only look like beadm's are a person's
	for _n in 2026-12-26 2026-12-26-07:16 2026-12-26-07:16:09-mine x2026-12-26-07:16:09 zfs-auto-snap_daily-2026-12-26-0716; do
		fake 'solnix-1;;;;1;static;1' 'solnix-5;;NR;/;1;static;5'; echo "tpool/ROOT/solnix-1@$_n" > "$FAKE/snaps"
		reap > "$T/out" 2>&1
		[ -z "$(destroyed)" ] || echo "FAILED snapshot-name: solnix-1@$_n was taken for beadm's: '$(destroyed)'"
	done
	# zfs cannot list the snapshots: kept
	fake 'solnix-1;;;;1;static;1' 'solnix-5;;NR;/;1;static;5'; : > "$FAKE/snaps-fail"
	reap > "$T/out" 2>&1
	[ -z "$(destroyed)" ] && grep 'kept solnix-1: cannot list' "$T/out" > /dev/null || echo "FAILED snapshot-list: '$(destroyed)'; $(head -1 "$T/out")"
	# libbe destroys a BE's origin snapshot with it.  solnix-1's origin was named by a person: kept.
	# solnix-2's was made by beadm, solnix-3 has none: both go.  solnix-4: zfs cannot say, so kept.
	profile "$P" 5
	fake 'solnix-1;;;;1;static;1' 'solnix-2;;;;1;static;2' 'solnix-3;;;;1;static;3' 'solnix-4;;;;1;static;4' 'solnix-5;;NR;/;1;static;5'
	printf '%s\n' 'tpool/ROOT/solnix-1 tpool/ROOT/recovery@known-good' 'tpool/ROOT/solnix-2 tpool/ROOT/solnix-5@2026-12-26-07:16:09' 'tpool/ROOT/solnix-3 -' > "$FAKE/origins"
	reap > "$T/out" 2>&1
	[ "$(destroyed)" = 'solnix-2 solnix-3' ] && grep "kept solnix-1: its origin 'tpool/ROOT/recovery@known-good'" "$T/out" > /dev/null && grep "kept solnix-4: its origin ''" "$T/out" > /dev/null \
		|| echo "FAILED origin: destroyed '$(destroyed)'; $(grep kept "$T/out" | head -2 | tr '\n' ' ')"

	# solnix-2 is staged boot-once while solnix-1 is being destroyed: the second look must spare it
	profile "$P" 3
	fake 'solnix-1;;;;1;static;1' 'solnix-2;;;;1;static;2' 'solnix-3;;NR;/;1;static;3'
	printf '%s\n' 'solnix-1;;;;1;static;1' 'solnix-2;;T;;1;static;2' 'solnix-3;;NR;/;1;static;3' > "$FAKE/list2"; echo 4 > "$FAKE/switch-after"
	reap > "$T/out" 2>&1
	[ "$(destroyed)" = solnix-1 ] || echo "FAILED recheck: destroyed '$(destroyed)', want 'solnix-1'"

	# What went wrong on the test instance.  At boot the default is solnix-2, older than the running
	# solnix-5, and its generation link is gone.  A rebuild makes solnix-6 the default; then a second
	# rebuild, or the collector, runs reap-be while solnix-2 shows no flag.  It must still be there to
	# be made the default again.  After a reboot with solnix-6 as the default it goes.
	profile "$P" 5
	fake 'solnix-2;;R;;1;static;2' 'solnix-5;;N;/;1;static;5'
	reap > /dev/null 2>&1
	profile "$P" 5 6; now 'solnix-2;;;;1;static;2' 'solnix-5;;N;/;1;static;5' 'solnix-6;;R;;1;static;6'
	reap roots > /dev/null 2>&1; reap > "$T/out" 2>&1
	[ -z "$(destroyed)" ] || echo "FAILED stage: the previous default was destroyed: '$(destroyed)'"
	fake 'solnix-2;;;;1;static;2' 'solnix-5;;;;1;static;5' 'solnix-6;;NR;/;1;static;6'
	reap > "$T/out" 2>&1
	[ "$(destroyed)" = solnix-2 ] || echo "FAILED stage-reboot: after a reboot destroyed '$(destroyed)', want 'solnix-2'"

	# The default was moved by hand since boot, to a BE whose generation is gone (solnix-3).  The run
	# before do_boot sees it flagged and remembers; after do_boot moved the default on, it is kept.
	profile "$P" 5
	fake 'solnix-3;;;;1;static;3' 'solnix-5;;NR;/;1;static;5' 'solnix-1;;;;1;static;1'
	now 'solnix-3;;R;;1;static;3' 'solnix-5;;N;/;1;static;5' 'solnix-1;;;;1;static;1'
	reap > /dev/null 2>&1
	profile "$P" 5 6; now 'solnix-3;;;;1;static;3' 'solnix-5;;N;/;1;static;5' 'solnix-6;;R;;1;static;6'
	reap > "$T/out" 2>&1
	[ "$(destroyed)" = solnix-1 ] || echo "FAILED handmove: destroyed '$(destroyed)', want 'solnix-1' only"

	# -n changes nothing, the record included
	profile "$P" 3
	fake 'solnix-1;;;;1;static;1' 'solnix-3;;NR;/;1;static;3'; cp "$T/record" "$T/before"
	now 'solnix-1;;;;1;static;1' 'solnix-3;;N;/;1;static;3' 'solnix-4;;R;;1;static;4'
	reap -n > "$T/out" 2>&1
	grep 'would destroy solnix-1' "$T/out" > /dev/null && [ -z "$(destroyed)" ] && cmp -s "$T/record" "$T/before" \
		|| echo "FAILED dry: destroyed '$(destroyed)'; $(head -1 "$T/out")"
}

# notes <script>: what `reap-be note` does when beadm is slow.  These wait for real seconds, so they are kept
# out of cases, which runs once for every tagged line.
notes() {
	# The bound is set by plain assignments to an exported variable: ksh93, which is illumos /sbin/sh, does not
	# hand `VAR=value reap` on to what the function runs.  4 is what a copy that sits out the bound pays in fake.
	R=$1; P=$T/p; REAP_NOTE_SECS=4; export REAP_NOTE_SECS
	# beadm hangs (a pool whose I/O hangs).  Init waits for the note without bound, so the note gives up
	# after $REAP_NOTE_SECS and leaves beadm behind: no record, and so nothing is destroyed until the next boot.
	profile "$P" 2
	fake 'solnix-1;;;;1;static;1' 'solnix-2;;NR;/;1;static;2'; rm -f "$T/record"; echo 3 > "$FAKE/list-sleeps"
	REAP_NOTE_SECS=1; _s=$(date +%s); reap note 2> /dev/null; _rc=$?; _s=$(($(date +%s) - _s))
	_w=$([ -f "$FAKE/listed" ] && echo 'waited for' || echo abandoned); reap > "$T/out" 2>&1
	[ "$_rc" = 0 ] && [ "$_s" -le 2 ] && [ "$_w" = abandoned ] && [ ! -f "$T/record" ] && [ -z "$(destroyed)" ] \
		&& grep 'no record of the boot environments' "$T/out" > /dev/null \
		|| echo "FAILED note-bound: rc $_rc after $_s s, listing $_w, record $([ -f "$T/record" ] && echo written || echo absent), destroyed '$(destroyed)'"
	# the abandoned listing ends later: its output becomes no record and is left nowhere
	_n=0; while [ ! -f "$FAKE/listed" ] && [ "$_n" -lt 10 ]; do sleep 1; _n=$((_n + 1)); done; sleep 1
	[ -f "$FAKE/listed" ] && [ -z "$(left)" ] || echo "FAILED note-abandoned: after the late listing: $(left)"
	# a slow listing inside the bound is the record, and the note ends when the listing does, not at the bound
	fake 'solnix-1;;;;1;static;1' 'solnix-2;;NR;/;1;static;2'; rm -f "$T/record" "$FAKE/listed"; echo 1 > "$FAKE/list-sleeps"
	REAP_NOTE_SECS=5; _s=$(date +%s); reap note 2> /dev/null; _s=$(($(date +%s) - _s))
	[ "$_s" -le 3 ] && [ "$(cat "$T/record" 2>/dev/null)" = "$(cat "$FAKE/list")" ] && [ "$(left)" = record ] \
		|| echo "FAILED note-wakes: $_s s, record $([ -f "$T/record" ] && echo written || echo absent), left: $(left)"
	# the record cannot be written at all: the note does not sit out the bound
	_s=$(date +%s); REAP_RECORD=$T/nodir/record BEADM=$T/beadm REAP_SMF_DOOR=$FAKE/door REAP_NOTE_SECS=4 sh "$R" note 2> /dev/null; _rc=$?; _s=$(($(date +%s) - _s))
	[ "$_rc" = 0 ] && [ "$_s" -le 2 ] || echo "FAILED note-nodir: rc $_rc after $_s s"
}

fails=$(cases "$S"; notes "$S")
if [ -z "$fails" ]; then ok "all cases pass on $(basename "$S")"; else no "cases on the script:"; echo "$fails"; fi

# NEG: delete one tagged line, and the case that exclusion exists for must fail.
neg() {	# neg <tag> <case> [notes]
	grep -v "$1\$" "$S" > "$T/mutant.sh"
	# illumos grep rejects an empty pattern, so count lines with wc
	_cut=$(($(wc -l < "$S") - $(wc -l < "$T/mutant.sh")))
	[ "$_cut" = 1 ] || { no "NEG $1: the tag marks $_cut lines, not 1"; return; }
	sh -n "$T/mutant.sh" 2> /dev/null || { no "NEG $1: the copy without it does not parse"; return; }
	_f=$(${3:-cases} "$T/mutant.sh")
	if echo "$_f" | grep "^FAILED $2:" > /dev/null; then ok "NEG without $1: case $2 fails ($(echo "$_f" | grep -c .) failing)"
	else no "NEG without $1: case $2 still passes"; fi
}
neg excl:name name
neg excl:N N
neg excl:R R
neg excl:T T
neg excl:flag flag
neg excl:mounted mounted
neg excl:link link
neg excl:atboot lixi-stage
neg excl:seen handmove
neg guard:profile noprofile
neg guard:nogen nogen
neg guard:fields fields
neg guard:running norunning
neg guard:default nodefault
neg guard:atboot note-late
neg guard:abandon note-abandoned notes
neg guard:look handmove
neg guard:roots-sane roots-sane
neg root:write roots-write
neg guard:recheck recheck
neg guard:origin origin
neg guard:snapshot snapshot
# more of what the copies without excl:atboot and excl:R get wrong
for c in excl:atboot:new excl:atboot:norecord excl:atboot:badrecord excl:atboot:stage excl:R:lixi-d; do
	grep -v "${c%:*}\$" "$S" > "$T/mutant.sh"; _f=$(cases "$T/mutant.sh")
	if echo "$_f" | grep "^FAILED ${c##*:}:" > /dev/null; then ok "NEG without ${c%:*}: case ${c##*:} fails"; else no "NEG without ${c%:*}: case ${c##*:} still passes"; fi
done

# The bound and the wake-up are not lines of their own (no \t in these: illumos sed has none).  A copy
# that runs beadm in the foreground, as do_note did before, takes as long as beadm does; a copy whose listing
# does not stop the timer pays the bound at every boot.
for c in 's/ 2>&1 & } 3>/ 2>\&1; } 3>/:note-bound' 's/ && kill "\$_s" )/ )/:note-wakes' 's/ || kill "\$_s"$//:note-nodir'; do
	sed "${c%:*}" "$S" > "$T/mutant.sh"; _f=$(notes "$T/mutant.sh")
	if ! cmp -s "$S" "$T/mutant.sh" && echo "$_f" | grep "^FAILED ${c##*:}:" > /dev/null; then ok "NEG with ${c%:*}: case ${c##*:} fails"; else no "NEG with ${c%:*}: case ${c##*:} still passes"; fi
done

# The laptop's pattern on the copy without excl:atboot: say what it selects.
grep -v 'excl:atboot$' "$S" > "$T/mutant.sh"
profile "$T/p" $(grep -v -x -e 3 -e 50 -e 105 "$FX/lixi-system-generations-20261226.txt") 108
_sel=$({ sed 's/^solnix-105;;R;/solnix-105;;;/' "$FX/lixi-beadm-list-H-20261226.txt"; echo 'solnix-108;;R;;40000000;static;1798270000'; } \
	| sh "$T/mutant.sh" --select "$T/p" "$FX/lixi-beadm-list-H-20261226.txt" 2> /dev/null)
if echo "$_sel" | grep -x solnix-105 > /dev/null; then ok "NEG without excl:atboot: the laptop's default solnix-105 IS selected ($(echo $_sel))"
else no "NEG without excl:atboot: solnix-105 not selected ($(echo $_sel))"; fi

# Is the record at boot enough by itself, with reap-be run only AFTER do_boot (the first wiring)?  For
# the default at boot, yes (lixi-stage and stage above do not depend on the order).  Not for a default
# moved by hand since boot: no run sees solnix-3 flagged, and it goes.  Hence the order checked below.
R=$S; P=$T/p; profile "$P" 5 6
fake 'solnix-3;;;;1;static;3' 'solnix-5;;NR;/;1;static;5'
now 'solnix-3;;;;1;static;3' 'solnix-5;;N;/;1;static;5' 'solnix-6;;R;;1;static;6'	# hand-activated solnix-3, then do_boot
reap > /dev/null 2>&1
[ "$(destroyed)" = solnix-3 ] && ok "NEG reap-be only after do_boot: a default moved by hand since boot is destroyed" \
	|| no "NEG reap-be only after do_boot: destroyed '$(destroyed)'"

# switch-to-configuration must run reap-be BEFORE do_boot moves the boot default (case handmove is why).
D=$HERE/../modules/system/activation/default.nix
if [ -f "$D" ]; then
	awk '/^      (switch|boot)\)$/ { blk = $1; r = 0 }
		blk != "" && /^        reap_bes$/ { r = 1 }
		blk != "" && /^        do_boot "\$target"$/ { n++; if (!r) late = late " " blk; blk = "" }
		END { if (n != 2 || late != "") { print "n=" n " late:" late; exit 1 } }' "$D" > "$T/order" \
		&& ok "switch-to-configuration: reap_bes comes before do_boot in switch and in boot" || no "switch-to-configuration order: $(cat "$T/order")"
fi

[ $bad = 0 ] && echo "PASS test-reap-be" || echo "FAILED test-reap-be"
exit $bad

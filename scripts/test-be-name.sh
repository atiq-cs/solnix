#!/bin/sh
# test-be-name.sh [repo]: what modules/system/activation/be-name.sh answers about a boot environment
# whose name the next generation would get, and that do_boot (default.nix) asks it before it registers
# the generation and never forces a destroy.  beadm and zfs are fakes; POSIX sh, runs anywhere.
#
#   sh scripts/test-be-name.sh        # exits 0 on pass, 1 on any FAIL
# shellcheck disable=SC2015,SC2016 # `a && ok || no` reports either way; the patterns name do_boot's own $be and $1
set -u
F=${1:-$(cd "$(dirname "$0")/.." && pwd)}
S=$F/modules/system/activation/be-name.sh; D=$F/modules/system/activation/default.nix
T=$(mktemp -d); trap 'rm -r "$T"' EXIT
bad=0
ok() { echo "ok   $*"; }
no() { echo "FAIL $*"; bad=1; }

# Fakes: beadm prints $FAKE/list and fails when there is none; `mount` puts a run/booted-system that
# names $HOLDS at the mountpoint (none when $HOLDS is empty) and logs, `unmount` logs; either fails when
# $BREAK names it; zfs names the root dataset and $ORIGIN.
cat > "$T/beadm" <<'EOF2'
#!/bin/sh
case "$1" in
	list) [ "$2" = -H ] && [ -f "$FAKE/list" ] && cat "$FAKE/list" ;;
	mount) [ "${BREAK:-}" != mount ] || exit 1
		echo "mount $2" >> "$FAKE/log"; mkdir -p "$3/run"; rm -f "$3/run/booted-system"
		[ -z "$HOLDS" ] || ln -s "$HOLDS" "$3/run/booted-system" ;;
	unmount) [ "${BREAK:-}" != unmount ] || exit 1
		echo "unmount $2" >> "$FAKE/log" ;;
	*) exit 1 ;;
esac
EOF2
cat > "$T/zfs" <<'EOF2'
#!/bin/sh
case "$*" in
	"list -H -o name /") echo rpool/ROOT/solnix-1 ;;
	"list -H -o origin rpool/ROOT/"*) echo "$ORIGIN" ;;
	*) exit 1 ;;
esac
EOF2
chmod +x "$T/beadm" "$T/zfs"
A=/nix/store/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-solnix-system-a
B=/nix/store/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb-solnix-system-b
C=/nix/store/cccccccccccccccccccccccccccccccc-solnix-system-c
BYBEADM=rpool/ROOT/solnix-1@2026-12-26-21:50:31
# Profiles: P23 has generations 2 (A) and 3 (B); P2 has lost 3, so the next new one is 3 again.
mkdir "$T/P23" "$T/P2"
ln -s $A "$T/P23/system-2-link"; ln -s $B "$T/P23/system-3-link"; ln -s system-3-link "$T/P23/system"
ln -s $A "$T/P2/system-2-link"; ln -s system-2-link "$T/P2/system"

# ask <script> <profile> <toplevel> <flags of solnix-3, or "no"> <what solnix-3 holds> [origin]: the
# verdict, or why not.  With flags NR solnix-3 is the running BE, mounted at $T/root.
ask() {
	printf 'solnix-1;;%s;%s;1;static;1\n' "$([ "$4" = NR ] || echo N)" "$([ "$4" = NR ] || echo /)" > "$T/list"
	[ "$4" = no ] || printf 'solnix-3;;%s;%s;1;static;3\n' "$4" "$([ "$4" != NR ] || echo "$T/root")" >> "$T/list"
	[ "$4" != nolist ] || rm "$T/list"
	mkdir -p "$T/root/run"; rm -f "$T/root/run/booted-system"; [ -z "$5" ] || ln -s "$5" "$T/root/run/booted-system"
	_o=$(FAKE=$T BEADM=$T/beadm ZFS=$T/zfs BE_PROFILES=$T/$2 BE_PEEK=$T/peek HOLDS=$5 ORIGIN=${6:-$BYBEADM} BREAK=${BREAK:-} \
		sh "$1" "$3" 2> "$T/err"); _rc=$?
	case $_rc in 0) echo "$_o" ;; 1) echo "refused: $(head -1 "$T/err" | cut -c1-70)" ;; *) echo "rc=$_rc" ;; esac
}

# cases <script>: one line "FAILED <case>: ..." for each case that does not get the wanted answer.
cases() {
	c() { case "$3" in "$2"*) ;; *) echo "FAILED $1: got '$3', want '$2'" ;; esac; }
	c absent      "none"                 "$(ask "$1" P23 $C R $B)"	# C would be generation 4: no BE solnix-4
	c nobe        "none"                 "$(ask "$1" P23 $B no '')"	# generation 3 again, its BE is gone
	c default     "keep solnix-3"        "$(ask "$1" P23 $B R $B)"	# generation 3 again, its BE is the boot default
	c bootonce    "keep solnix-3"        "$(ask "$1" P23 $B T $B)"
	c running     "keep solnix-3"        "$(ask "$1" P23 $B NR $B)"
	c flag        "keep solnix-3"        "$(ask "$1" P23 $B x $B)"	# a flag nobody here knows
	c idle        "recreate solnix-3"    "$(ask "$1" P23 $B '' $B)"
	c idle-first  "recreate solnix-3"    "$(ask "$1" P23 $B '' $B -)"	# not a clone
	c origin      "refused: FATAL: the"  "$(ask "$1" P23 $B '' $B rpool/ROOT/solnix-1@before-upgrade)"
	# A reused number.  B is to be generation 3 and BE solnix-3 holds A, before solnix-rebuild has
	# registered B (P2) and after (P23): the answer must be the same.
	c reuse-R     "refused: FATAL: gen"  "$(ask "$1" P2 $B R $A)"
	c way-free    "1"                    "$(grep -c "nix-env -p $T/P2/system --set $A" "$T/err")"	# number 3 is free: offered
	c reuse-late  "refused: FATAL: gen"  "$(ask "$1" P23 $B R $A)"
	c way-taken   "0"                    "$(grep -c "nix-env -p" "$T/err")"	# 3 is B already: not offered
	c reuse-T     "refused: FATAL: gen"  "$(ask "$1" P23 $B T $A)"
	c reuse-idle  "refused: FATAL: gen"  "$(ask "$1" P23 $B '' $A)"
	c reuse-N     "refused: FATAL: gen"  "$(ask "$1" P23 $B NR $A)"	# the running BE has the number
	c unfinished  "refused: FATAL: gen"  "$(ask "$1" P23 $B '' '')"	# no run/booted-system in it
	# What the BE holds cannot be found out: no verdict, so do_boot activates and destroys nothing.
	# The mount fails while the mountpoint shows another BE's files, which name this very toplevel.
	mkdir -p "$T/peek/run"; rm -f "$T/peek/run/booted-system"; ln -s $B "$T/peek/run/booted-system"
	c nomount     "refused: FATAL: cannot mount" "$(BREAK=mount ask "$1" P23 $B R $A)"
	c nounmount   "refused: FATAL: solnix-3 is left" "$(BREAK=unmount ask "$1" P23 $B R $B)"
	c nolist      "refused: FATAL: beadm" "$(ask "$1" P23 $B nolist $B)"
	: > "$T/log"; ask "$1" P23 $B R $B > /dev/null	# a look into a BE leaves it unmounted
	c unmounts    "mount solnix-3 unmount solnix-3" "$(tr '\n' ' ' < "$T/log" | sed 's/ $//')"
	c usage       "rc=64"                "$(FAKE=$T BEADM=$T/beadm sh "$1" 2> /dev/null; echo "rc=$?")"
}

fails=$(cases "$S")
if [ -z "$fails" ]; then ok "all 22 cases pass on $(basename "$S")"; else no "cases on the script:"; echo "$fails"; fi

# NEG: delete one tagged line, and the case that guard exists for must fail.
neg() {	# neg <tag> <case>
	grep -v "$1\$" "$S" > "$T/mutant.sh"
	_cut=$(($(wc -l < "$S") - $(wc -l < "$T/mutant.sh")))
	[ "$_cut" = 1 ] || { no "NEG $1: the tag marks $_cut lines, not 1"; return; }
	sh -n "$T/mutant.sh" 2> /dev/null || { no "NEG $1: the copy without it does not parse"; return; }
	_f=$(cases "$T/mutant.sh")
	if echo "$_f" | grep "^FAILED $2:" > /dev/null; then ok "NEG without $1: case $2 fails ($(echo "$_f" | grep -c .) failing)"
	else no "NEG without $1: case $2 still passes"; fi
}
neg guard:holds reuse-late
neg guard:flag default
neg guard:origin origin
neg guard:holds unfinished
neg guard:mount nomount
neg guard:unmount nounmount

# do_boot: the two guards that are libbe's own refusal hold only while no destroy there is forced,
# and a refusal protects the profile only while be-name is asked before the generation is registered.
body() { awk '/^    do_boot\(\) \{/ { on = 1 } on { print } on && /^    }$/ { exit }' "$1"; }
doboot() {	# doboot <default.nix>: one line "FAILED <check>" for each that does not hold
	_b=$(body "$1")
	[ -n "$_b" ] || { echo "FAILED found: no do_boot in $1"; return; }
	echo "$_b" | grep 'beadm destroy' | grep -v 'beadm destroy -F "\$be"' > /dev/null && echo "FAILED noforce: a destroy in do_boot is not plain -F"
	[ "$(echo "$_b" | grep -c 'beadm destroy')" = 1 ] || echo "FAILED noforce: do_boot does not have exactly one destroy"
	_n=$(echo "$_b" | grep -n 'beName' | head -1 | cut -d: -f1); _r=$(echo "$_b" | grep -n 'register_generation "\$1"' | head -1 | cut -d: -f1)
	[ -n "$_n" ] && [ -n "$_r" ] && [ "$_n" -lt "$_r" ] || echo "FAILED order: be-name is not asked before register_generation"
	echo "$_b" | grep 'beName' | grep '|| exit 1' > /dev/null || echo "FAILED fatal: a refusal by be-name does not end do_boot"
}
fails=$(doboot "$D")
if [ -z "$fails" ]; then ok "do_boot asks be-name first, stops on a refusal, and forces no destroy"; else no "do_boot:"; echo "$fails"; fi
# NEG: the do_boot this replaces, and one that registers first.
sed 's/beadm destroy -F "\$be"/beadm destroy -f -F "$be"/' "$D" > "$T/forced.nix"
doboot "$T/forced.nix" | grep '^FAILED noforce' > /dev/null && ok "NEG a forced destroy in do_boot is caught" || no "NEG a forced destroy in do_boot is not caught"
sed 's/beadm destroy -F "\$be"/beadm destroy -F -s "$be"/' "$D" > "$T/snaps.nix"
doboot "$T/snaps.nix" | grep '^FAILED noforce' > /dev/null && ok "NEG a destroy that takes snapshots along (-s) in do_boot is caught" || no "NEG a destroy with -s in do_boot is not caught"
awk '/_v=\$\(\/sbin\/sh \$\{beName\}/ { held = $0; next } { print } held != "" && /register_generation "\$1"/ { print held; held = "" }' "$D" > "$T/late.nix"
doboot "$T/late.nix" | grep '^FAILED order' > /dev/null && ok "NEG be-name asked after register_generation is caught" || no "NEG be-name asked after register_generation is not caught"

# solnix-rebuild registers the generation itself, before do_boot runs: it must ask be-name first.
rebuild() {	# rebuild <default.nix>: prints "ok" when be-name is asked right before that nix-env --set
	awk '/nix-env -p "\$PROFILES\/system" --set "\$out"/ { if (prev ~ /\$\{beName\} "\$out".*\|\| exit 1/) print "ok"; else print "late" } { prev = $0 }' "$1"
}
[ "$(rebuild "$D")" = ok ] && ok "solnix-rebuild asks be-name before it registers the generation" \
	|| no "solnix-rebuild registers the generation without asking be-name first"
grep -v 'beName} "\$out"' "$D" > "$T/unasked.nix"
[ "$(rebuild "$T/unasked.nix")" = late ] && ok "NEG solnix-rebuild without that line is caught" \
	|| no "NEG solnix-rebuild without that line is not caught"

[ $bad -eq 0 ] && echo "PASS test-be-name" || echo "FAILED test-be-name"
exit $bad

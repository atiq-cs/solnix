#!/bin/sh
# test-tmp-age.sh [repo]: /var/tmp aging (modules/config/tmp-age.{nix,pl}).  Each rule of the walker has a
# case on a scratch directory and a negative control: the same case against a copy of the script with
# the rule's "# guard:<name>" line deleted must come out the other way.  --now shifts the clock, since
# ctime cannot be set back.  POSIX sh and perl; runs on illumos and Linux.  The eval checks need nix
# with flakes and a committed tree, and are skipped with TMP_AGE_NO_EVAL=1.
#
#   sh scripts/test-tmp-age.sh       # exits 0 on pass, 1 on any FAIL
# shellcheck disable=SC2015,SC2016,SC2086 # `a && ok || no` reports either way; perl keeps its $VARs; the epochs are digits
set -u
F=${1:-$(cd "$(dirname "$0")/.." && pwd)}; S=$F/modules/config/tmp-age.pl
T=$(mktemp -d) || exit 1
trap 'rm -r "$T"' EXIT
bad=0
ok() { echo "ok   $*"; }
no() { echo "FAIL $*"; bad=1; }
DAY=86400
AGE=$((30 * DAY))
NOW=$(perl -e 'print time')
LATER=$((NOW + 40 * DAY))     # seen from here, everything made now is 40 days old
OLD=$(perl -e 'print time - 40 * 86400')
# stamp <a|m> <epoch> <file>: set one timestamp, portably (no touch -d on illumos)
stamp() { perl -e '($w,$t,$f)=@ARGV; @s=lstat $f; utime($w eq "a" ? $t : $s[8], $w eq "m" ? $t : $s[9], $f) or die' "$@"; }
fresh() { [ -d "$T/d" ] && rm -r "$T/d"; mkdir "$T/d"; }
age() { perl "$1" --now "$2" "$T/d" "$AGE" > "$T/log" 2>&1; }
mutant() { grep -v "guard:$1\$" "$S" > "$T/mutant.pl"; cmp -s "$S" "$T/mutant.pl" && no "no guard:$1 line in $S"; }
gone() { [ ! -e "$T/d/$1" ] && [ ! -L "$T/d/$1" ]; }
kept() { [ -e "$T/d/$1" ] || [ -L "$T/d/$1" ]; }

# 1. age: all three times old -> removed; any one young -> kept
for g in atime mtime ctime; do
	for s in "$S" mutant; do
		fresh; : > "$T/d/old"; : > "$T/d/young"; when=$LATER
		case $g in
		atime) stamp a $LATER "$T/d/young" ;;
		mtime) stamp m $LATER "$T/d/young" ;;
		ctime) stamp a $OLD "$T/d/young"; stamp m $OLD "$T/d/young"; stamp a $OLD "$T/d/old"; stamp m $OLD "$T/d/old"; when=$NOW ;;
		esac
		if [ "$s" = mutant ]; then
			mutant "$g"; age "$T/mutant.pl" "$when"
			gone young && ok "NEG without guard:$g: the file young by $g alone is removed" || no "NEG without guard:$g: still kept"
		else
			age "$s" "$when"
			kept young && ok "a file young by $g alone is kept" || no "a file young by $g alone was removed"
			[ "$g" = ctime ] || { gone old && ok "a file old by all three times is removed ($g run)" || no "old file kept ($g run)"; }
		fi
	done
done

# A tree outside the aged directory that no run of the unmodified script may change.
mkdir "$T/outside" "$T/outside/sub"; : > "$T/outside/f"; : > "$T/outside/sub/g"
manifest() { (cd "$1" && find . | sort | perl -ne 'chomp; @s = lstat $_; print "$_ $s[1] $s[2] $s[7] $s[9]\n"'); }
manifest "$T/outside" > "$T/outside.before"

# 2. directories: removed only when empty and old by the times read before the descent
for s in "$S" mutant; do
	fresh; mkdir -p "$T/d/empty" "$T/d/a/b/c" "$T/d/full" "$T/d/youngdir"
	: > "$T/d/full/old"; : > "$T/d/full/keep"; stamp m $LATER "$T/d/full/keep"; stamp m $LATER "$T/d/youngdir"
	if [ "$s" = mutant ]; then
		mutant dirage; age "$T/mutant.pl" $LATER
		gone youngdir && ok "NEG without guard:dirage: the young empty directory is removed" || no "NEG without guard:dirage: still kept"
	else
		age "$s" $LATER
		gone empty && ok "an empty old directory is removed" || no "empty old directory kept"
		gone a && ok "nested empty old directories go in one pass" || no "nested empty directories kept"
		kept full/keep && gone full/old && ok "a non-empty directory stays, its old file goes" || no "non-empty directory: wrong result"
		kept youngdir && ok "an empty directory with a young mtime is kept" || no "young empty directory removed"
		fresh; mkdir "$T/d/newdir"; stamp m $OLD "$T/d/newdir"; age "$s" $NOW
		kept newdir && ok "an empty directory with an old mtime and a young ctime is kept" || no "directory young by ctime removed"
	fi
done

# 3. symlinks are aged and unlinked as themselves, never followed
for s in "$S" mutant; do
	fresh; mkdir "$T/victim"; : > "$T/victim/f"
	ln -s "$T/victim" "$T/d/vlink"
	if [ "$s" = mutant ]; then
		sed 's/= lstat(\$name)/= stat($name)/' "$S" > "$T/mutant.pl"; cmp -s "$S" "$T/mutant.pl" && no "no lstat to replace in $S"
		age "$T/mutant.pl" $LATER
		[ ! -e "$T/victim/f" ] && ok "NEG with stat for lstat: a file behind a directory symlink is removed" || no "NEG with stat for lstat: target survived"
	else
		ln -s "$T/outside/f" "$T/d/flink"; ln -s "$T/outside" "$T/d/dlink"; ln -s /nonexistent "$T/d/dangling"
		age "$s" $LATER
		gone flink && gone dlink && gone vlink && gone dangling && ok "old symlinks (to a file, to a directory, dangling) are unlinked" || no "an old symlink was kept"
		[ -e "$T/victim/f" ] && ok "the directory a symlink points to is not entered" || no "symlink target removed"
	fi
	rm -r "$T/victim"
done

# 4. a directory replaced by a symlink between the lstat and the chdir is not acted in
for g in "" cwd; do
	fresh; mkdir "$T/d/sub" "$T/victim"; : > "$T/d/sub/f"; : > "$T/victim/f"
	sed "s|^ *# test:swap.*|rename(\$name, \"\$name.real\") \\&\\& symlink(\"$T/victim\", \$name) or die;|" "$S" > "$T/swap.pl"
	cmp -s "$S" "$T/swap.pl" && no "no test:swap line in $S"
	[ -n "$g" ] && { grep -v "guard:$g\$" "$T/swap.pl" > "$T/mutant.pl"; mv "$T/mutant.pl" "$T/swap.pl"; }
	age "$T/swap.pl" $LATER
	[ -L "$T/d/sub" ] || no "the swap did not happen"
	if [ -z "$g" ]; then
		[ -e "$T/victim/f" ] && ok "swapped directory: nothing is removed where the symlink leads" || no "swapped directory: file outside removed"
	else
		[ ! -e "$T/victim/f" ] && ok "NEG without guard:cwd: the file where the symlink leads is removed" || no "NEG without guard:cwd: file survived"
	fi
	rm -r "$T/victim"
done

# 5. sockets and sticky-bit files are left alone however old
for g in type sticky; do
	for s in "$S" mutant; do
		fresh
		case $g in
		type) perl -MSocket -e 'socket(S, PF_UNIX, SOCK_STREAM, 0) && bind(S, sockaddr_un($ARGV[0])) or die "bind: $!"' "$T/d/keep" ;;
		sticky) : > "$T/d/keep"; chmod 1644 "$T/d/keep" ;;
		esac
		if [ "$s" = mutant ]; then
			mutant "$g"; age "$T/mutant.pl" $LATER
			gone keep && ok "NEG without guard:$g: it is removed" || no "NEG without guard:$g: still kept"
		else
			age "$s" $LATER
			kept keep && ok "an old entry protected by guard:$g (socket / sticky file) is kept" || no "guard:$g: entry removed"
		fi
	done
done
fresh; mkfifo "$T/d/fifo"; age "$S" $LATER
gone fifo && ok "an old FIFO is removed" || no "old FIFO kept"

# 6. a file under a BSD lock is kept; a file that is only held open is not
for s in "$S" mutant; do
	fresh; : > "$T/d/locked"; : > "$T/d/open"; : > "$T/d/shared"
	perl -e 'use Fcntl ":flock"; open(F, "+<", $ARGV[0]) && flock(F, LOCK_EX) or die; open(G, "<", $ARGV[1]) or die;
		open(H, "<", $ARGV[2]) && flock(H, LOCK_SH) or die; print "held\n"; $| = 1; sleep 60' \
		"$T/d/locked" "$T/d/open" "$T/d/shared" > "$T/held" & holder=$!
	while [ ! -s "$T/held" ]; do sleep 1; done
	if [ "$s" = mutant ]; then
		mutant lock; age "$T/mutant.pl" $LATER
		gone locked && ok "NEG without guard:lock: the locked file is removed" || no "NEG without guard:lock: still kept"
	else
		age "$s" $LATER
		kept locked && ok "an old file under a BSD lock is kept" || no "locked file removed"
		kept shared && ok "an old file under a shared lock, taken on a read-only descriptor, is kept" || no "file under a shared lock removed"
		gone open && ok "an old file that is only held open is removed" || no "open file kept"
		sed 's/LOCK_EX | LOCK_NB/LOCK_SH | LOCK_NB/' "$S" > "$T/mutant.pl"; cmp -s "$S" "$T/mutant.pl" && no "no LOCK_EX probe in $S"
		: > "$T/d/locked"; age "$T/mutant.pl" $LATER
		kept locked && gone shared && ok "NEG probing with a shared lock: the file under a shared lock is removed" || no "NEG probing with a shared lock: wrong result"
	fi
	kill $holder; wait $holder 2>/dev/null; rm "$T/held"
done

# 7. another file system mounted below the directory is not entered.  Needs the right to mount:
# root on illumos, or `unshare -Urm sh scripts/test-tmp-age.sh` on Linux; skipped otherwise.
fresh; mkdir "$T/d/mnt"
if mount -F tmpfs swap "$T/d/mnt" 2> /dev/null || mount -t tmpfs none "$T/d/mnt" 2> /dev/null; then
	: > "$T/d/mnt/f"; age "$S" $LATER
	kept mnt/f && ok "an old file on a file system mounted below is kept" || no "file on the mounted file system removed"
	mutant mount; age "$T/mutant.pl" $LATER
	gone mnt/f && ok "NEG without guard:mount: it is removed" || no "NEG without guard:mount: still kept"
	umount "$T/d/mnt"
else
	echo "skip the mount case: cannot mount here"
fi

manifest "$T/outside" > "$T/outside.after"
cmp -s "$T/outside.before" "$T/outside.after" && ok "nothing outside the aged directory changed" || no "the tree outside changed"
: > "$T/outside/extra"; manifest "$T/outside" > "$T/outside.after"
cmp -s "$T/outside.before" "$T/outside.after" && no "NEG: the outside comparison misses a change" || ok "NEG: the outside comparison sees a change"

# --- the module ---
if [ "${TMP_AGE_NO_EVAL:-0}" != 1 ]; then
ev() { nix eval --json --impure --expr "let f = builtins.getFlake \"git+file://$F\";
  c = (f.lib.solnixSystem { system = \"x86_64-solaris\"; pkgs = f.lib.mkPkgs { };
    modules = [ ($2) ]; }).config; in $1" 2>&1; }
want() { # want <name> <expect-regex> <expr> <module>
  out=$(ev "$3" "$4" | tail -1)
  if echo "$out" | grep -qE "$2"; then ok "$1"; else no "$1: got: $(echo "$out" | cut -c1-300)"; fi; }
P='/nix/store/[a-z0-9]{32}-perl-[0-9.]+/bin/perl /nix/store/[a-z0-9]{32}-tmp-age.pl --delay 900 --every 86400 /var/tmp'
want "on by default: a contract loop, 15 minutes after start then daily, 30 days" "^\\[\"$P 2592000 &\",\":kill\",\"contract\",\"svc:/site/solnix-tmp-age:default\"\\]\$" \
  'with c.smf.services.solnix-tmp-age; [ start.exec stop.exec model fmri ]' "$F/configurations/base.nix"
want "maxAgeDays sets the age" "^\"$P 604800 &\"\$" 'c.smf.services.solnix-tmp-age.start.exec' "{ imports = [ $F/configurations/base.nix ]; solnix.varTmp.prune.maxAgeDays = 7; }"
want "enable = false: no service" '^false$' 'c.smf.services ? solnix-tmp-age' "{ imports = [ $F/configurations/base.nix ]; solnix.varTmp.prune.enable = false; }"
ev 'c.smf.services.solnix-tmp-age.start.exec' "{ imports = [ $F/configurations/base.nix ]; solnix.varTmp.prune.maxAgeDays = 0; }" | grep -q 'solnix.varTmp.prune.maxAgeDays.* is not of type' \
  && ok "NEG maxAgeDays = 0 is refused" || no "NEG maxAgeDays = 0 is accepted"
want "the live installer, which has no perl, has no service" '^false$' 'c.smf.services ? solnix-tmp-age' "$F/configurations/installer-live.nix"
fi

[ $bad = 0 ] && echo "PASS test-tmp-age" || echo "FAILED test-tmp-age"
exit $bad

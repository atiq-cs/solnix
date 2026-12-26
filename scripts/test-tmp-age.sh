#!/bin/sh
# Test modules/config/tmp-age.pl on a scratch directory.  Each rule has a case,
# and a negative control: the same case run against a copy of the script with
# the rule's "# guard:<name>" line deleted must come out the other way.
# Run from the repo root: sh scripts/test-tmp-age.sh
S=${TMP_AGE:-modules/config/tmp-age.pl}
T=$(mktemp -d) || exit 1
trap 'chmod -R u+rwx "$T"; rm -r "$T"' EXIT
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
fresh() { [ -d "$T/d" ] && { chmod -R u+rwx "$T/d"; rm -r "$T/d"; }; mkdir "$T/d"; }
age() { perl "$1" --now "$2" "$T/d" $AGE > "$T/log" 2>&1; }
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
			mutant $g; age "$T/mutant.pl" $when
			gone young && ok "NEG without guard:$g: the file young by $g alone is removed" || no "NEG without guard:$g: still kept"
		else
			age "$s" $when
			kept young && ok "a file young by $g alone is kept" || no "a file young by $g alone was removed"
			[ $g = ctime ] || { gone old && ok "a file old by all three times is removed ($g run)" || no "old file kept ($g run)"; }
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

manifest "$T/outside" > "$T/outside.after"
cmp -s "$T/outside.before" "$T/outside.after" && ok "nothing outside the aged directory changed" || no "the tree outside changed"
: > "$T/outside/extra"; manifest "$T/outside" > "$T/outside.after"
cmp -s "$T/outside.before" "$T/outside.after" && no "NEG: the outside comparison misses a change" || ok "NEG: the outside comparison sees a change"

[ $bad = 0 ] && echo "ALL PASS" || echo "SOME FAILED"
exit $bad

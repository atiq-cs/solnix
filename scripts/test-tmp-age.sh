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

[ $bad = 0 ] && echo "ALL PASS" || echo "SOME FAILED"
exit $bad

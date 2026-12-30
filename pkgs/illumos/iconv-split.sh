#!/usr/bin/bash
# iconv-split.sh <out> <iconv> <keep-list> -- run by mk-proto-world.nix (iconvKeep set) as the world's LAST step: every
# usr/lib/iconv entry that <keep-list> does not name moves from <out> to <iconv> under the same relative path; <out> keeps
# exactly the list. Fails closed: a listed entry missing from the world, a link that would cross the split, an entry left
# unaccounted, or a converter libc needs for UTF-8 <-> UTF-16 not kept.
# Only illumos /usr/bin tools (the world builder's PATH; a solnix host has no /usr/gnu): no readlink(1), no grep -a.
set -eu
OUT=$1 IC=$2 KEEP=$3
D=usr/lib/iconv
cd "$OUT"
[ -d "$D" ] || { echo "FATAL: iconv-split: $OUT has no $D" >&2; exit 1; }
[ -s "$KEEP" ] || { echo "FATAL: iconv-split: keep list $KEEP is empty" >&2; exit 1; }
T=$(mktemp -d "${TMPDIR:-/tmp}/iconv-split.XXXXXX")
grep -v '^#' "$KEEP" | grep . | LC_ALL=C sort -u > "$T/keep"
( cd "$D" && find . ! -type d | sed 's,^\./,,' ) | LC_ALL=C sort > "$T/all"
LC_ALL=C comm -23 "$T/keep" "$T/all" > "$T/missing"
[ ! -s "$T/missing" ] || { echo "FATAL: iconv-split: $(wc -l < "$T/missing" | tr -d ' ') listed entries are not in the world:" >&2; head "$T/missing" >&2; exit 1; }
LC_ALL=C comm -13 "$T/keep" "$T/all" > "$T/move"
# a relative link must resolve on its own side of the split (absolute links: only the store links into the libc slice, which stay in out; refuse any other)
lt() { ls -ld "$D/$1" | sed 's/.* -> //'; }
side() { if grep -qxF "$1" "$T/keep"; then echo keep; else echo move; fi; }
norm() { echo "$1" | sed -e ':a' -e 's,[^/][^/]*/\.\./,,' -e 'ta' -e 's,^\./,,'; }
while read -r f; do
  [ -h "$D/$f" ] || continue
  t=$(lt "$f"); case "$t" in /nix/store/*) continue ;; /*) echo "FATAL: iconv-split: absolute link $D/$f -> $t" >&2; exit 1 ;; esac
  dd=$(dirname "$f"); [ "$dd" = . ] && r=$(norm "$t") || r=$(norm "$dd/$t")
  [ "$(side "$f")" = "$(side "$r")" ] || { echo "FATAL: iconv-split: link $D/$f -> $t crosses the split" >&2; exit 1; }
done < "$T/all"
mkdir -p "$IC/$D"
( cd "$D" && cpio -pdm "$IC/$D" < "$T/move" ) 2> "$T/cpio.err" || { cat "$T/cpio.err" >&2; echo "FATAL: iconv-split: cpio" >&2; exit 1; }
while read -r f; do rm -f "$D/$f"; done < "$T/move"
find "$D" -depth -type d -exec rmdir {} \; 2>/dev/null || true
# accounting: out has exactly the list, iconv exactly the rest, nothing lost
( cd "$D" && find . ! -type d | sed 's,^\./,,' ) | LC_ALL=C sort > "$T/out-after"
( cd "$IC/$D" && find . ! -type d | sed 's,^\./,,' ) | LC_ALL=C sort > "$T/ic-after"
cmp -s "$T/out-after" "$T/keep" || { echo "FATAL: iconv-split: out's $D is not the keep list" >&2; exit 1; }
cmp -s "$T/ic-after" "$T/move" || { echo "FATAL: iconv-split: the iconv output is not the moved set" >&2; exit 1; }
for m in UTF-8%UTF-16.so amd64/UTF-8%UTF-16.so UTF-16%UTF-8.so amd64/UTF-16%UTF-8.so; do
  [ -f "$D/$m" ] && [ "$(od -An -tx1 -N4 "$D/$m" | tr -d ' \n')" = 7f454c46 ] || { echo "FATAL: iconv-split: out lost $D/$m" >&2; exit 1; }
done
# no link anywhere in either output may now dangle (a link elsewhere in the world into usr/lib/iconv would)
for r in "$OUT" "$IC"; do
  ( cd "$r" && find . -type l | while read -r l; do [ -e "$l" ] || echo "$l"; done ) > "$T/dang"
  [ ! -s "$T/dang" ] || { echo "FATAL: iconv-split: dangling links in $r:" >&2; head "$T/dang" >&2; exit 1; }
done
printf 'iconv_kept=%s iconv_moved=%s\n' "$(wc -l < "$T/keep" | tr -d ' ')" "$(wc -l < "$T/move" | tr -d ' ')" > .world/iconv-split
cat .world/iconv-split >&2
rm -f "$T"/*; rmdir "$T"

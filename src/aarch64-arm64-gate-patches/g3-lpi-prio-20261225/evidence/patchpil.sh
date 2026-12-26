#!/bin/sh
# a64g3 remote: change the level (av_prilevel) of the autovect entries whose handler matches $1
# from $2 to $3 on the LIVE kernel (mdb -kw).  Only the level the handler runs at changes (and so
# the PMR do_interrupt sets); the interrupt's programmed GIC priority is left alone.  A reboot
# undoes it.  Prints the entries before and after.
PAT=$1; OLD=$2; NEW=$3
Z=$(find /nix/store/dq7l9qnm60zh7hwzab0329wifwad4var-zlib-1.4 -name 'libz.so.1' | head -1)
LIBCTF_DECOMPRESSOR=$Z; export LIBCTF_DECOMPRESSOR
list() {
  for i in 0 1 2 3 4 5 6 7; do
    echo "autovect+0t$((i*16))::print struct av_head avh_link | ::list struct autovec av_link | ::print -at struct autovec av_vector av_vecnum av_prilevel" | mdb -k 2>/dev/null
  done | awk '/av_vector =/ {h=$NF} /av_vecnum =/ {v=$NF} /av_prilevel =/ {print $1, h, v, $NF}'
}
echo "before:"; list | egrep "$PAT"
n=0
for a in $(list | awk -v p="$PAT" -v o="$OLD" '$2 ~ p && $4 == o {print $1}'); do
  echo "$a/W $NEW" | mdb -kw >/dev/null 2>&1 && n=$((n+1))
done
echo "wrote $n entries"
echo "after:"; list | egrep "$PAT"

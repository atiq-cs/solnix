#!/usr/bin/env bash
# test-iconv-split.sh -- self-check for pkgs/illumos/iconv-split.sh (the world's usr/lib/iconv split) and install-be's
# usr/lib/iconv farm. A fake world: kept converters (both ABIs, a kept link, the UTF-16 four), moved ones (a moved link),
# a geniconvtbl table each side. Wants: out keeps exactly the list, the iconv output exactly the rest, the four UTF-16
# converters stay, and refusals (listed-but-missing, a link crossing the split, a lost UTF-16 converter) fail the build.
# Then install-be's farm: off = one link to the world's usr/lib/iconv; on = per-file links to both outputs.
# No illumos, no nix: bash + coreutils + cpio.
set -u
H=$(cd "$(dirname "$0")/.." && pwd)
SPLIT="${1:-$H/pkgs/illumos/iconv-split.sh}"; IBE="${2:-$H/modules/system/activation/install-be.sh}"
W=$(mktemp -d /tmp/icsplit.XXXXXX); trap 'chmod -R u+w "$W" 2>/dev/null; find "$W" -mindepth 1 -delete 2>/dev/null; rmdir "$W" 2>/dev/null' EXIT
FAILED=; ok() { echo "PASS  $1"; }; bad() { echo "FAIL  $1"; FAILED=1; }
elf() { printf '\177ELF fake\n' > "$1"; }
mkworld() {   # mkworld <dir>: a fake world out with usr/lib/iconv
  local d=$1/usr/lib/iconv; mkdir -p "$d/amd64" "$d/geniconvtbl/binarytables" "$1/.world"
  for f in UTF-8%UTF-16.so UTF-16%UTF-8.so UTF-8%8859-1.so ko_KR-euc%UTF-8.so PCK%UTF-8.so; do elf "$d/$f"; elf "$d/amd64/$f"; done
  ln -s UTF-8%8859-1.so "$d/UTF-8%ISO8859-1.so"; ln -s ko_KR-euc%UTF-8.so "$d/ko_KR.euc%UTF-8.so"
  echo t > "$d/geniconvtbl/binarytables/IBM-037%UTF-8.bt"; echo t > "$d/geniconvtbl/binarytables/IBM-930%UTF-8.bt"
  echo alias > "$d/alias"
}
cat > "$W/keep" <<'EOF'
# a comment line
UTF-8%UTF-16.so
UTF-16%UTF-8.so
UTF-8%8859-1.so
UTF-8%ISO8859-1.so
amd64/UTF-8%UTF-16.so
amd64/UTF-16%UTF-8.so
amd64/UTF-8%8859-1.so
geniconvtbl/binarytables/IBM-037%UTF-8.bt
alias
EOF
run() { ( export TMPDIR=$W; bash "$SPLIT" "$1" "$2" "$3" ) > "$W/run.out" 2>&1; }
lst() { ( cd "$1/usr/lib/iconv" && find . ! -type d | sed 's,^\./,,' | LC_ALL=C sort ); }

# 1. the split itself
mkworld "$W/o1"; mkdir "$W/i1"
if run "$W/o1" "$W/i1" "$W/keep"; then ok "split runs"; else bad "split failed: $(head -2 "$W/run.out")"; fi
[ "$(lst "$W/o1")" = "$(grep -v '^#' "$W/keep" | LC_ALL=C sort)" ] && ok "out = the keep list" || bad "out != keep list: $(lst "$W/o1" | tr '\n' ' ')"
want="PCK%UTF-8.so amd64/PCK%UTF-8.so amd64/ko_KR-euc%UTF-8.so geniconvtbl/binarytables/IBM-930%UTF-8.bt ko_KR-euc%UTF-8.so ko_KR.euc%UTF-8.so"
[ "$(lst "$W/i1" | tr '\n' ' ' | sed 's/ $//')" = "$(echo $want | tr ' ' '\n' | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')" ] && ok "iconv = the rest" || bad "iconv output: $(lst "$W/i1" | tr '\n' ' ')"
[ -h "$W/i1/usr/lib/iconv/ko_KR.euc%UTF-8.so" ] && [ -e "$W/i1/usr/lib/iconv/ko_KR.euc%UTF-8.so" ] && ok "a moved link moves with its target and resolves" || bad "moved link"
grep -q 'iconv_kept=9 iconv_moved=6' "$W/o1/.world/iconv-split" && ok "summary iconv_kept=9 iconv_moved=6" || bad "summary: $(cat "$W/o1/.world/iconv-split" 2>/dev/null)"

# 2. refusals (each must exit non-zero)
mkworld "$W/o2"; mkdir "$W/i2"; { cat "$W/keep"; echo "UTF-8%NOPE.so"; } > "$W/keep2"
run "$W/o2" "$W/i2" "$W/keep2" && bad "a listed entry missing from the world was accepted" || { grep -q 'not in the world' "$W/run.out" && ok "refuses a listed entry the world lacks" || bad "wrong refusal: $(head -1 "$W/run.out")"; }
mkworld "$W/o3"; mkdir "$W/i3"; grep -v '^UTF-8%8859-1.so$' "$W/keep" > "$W/keep3"
run "$W/o3" "$W/i3" "$W/keep3" && bad "a kept link to a moved file was accepted" || { grep -q 'crosses the split' "$W/run.out" && ok "refuses a link that crosses the split" || bad "wrong refusal: $(head -1 "$W/run.out")"; }
mkworld "$W/o4"; mkdir "$W/i4"; grep -v '^amd64/UTF-16%UTF-8.so$' "$W/keep" > "$W/keep4"
run "$W/o4" "$W/i4" "$W/keep4" && bad "losing amd64/UTF-16%UTF-8.so was accepted" || { grep -q 'out lost' "$W/run.out" && ok "refuses to move a UTF-16 converter" || bad "wrong refusal: $(head -1 "$W/run.out")"; }
mkworld "$W/o5"; mkdir "$W/i5"; ln -s ../lib/iconv/PCK%UTF-8.so "$W/o5/usr/lib/pck-link"
run "$W/o5" "$W/i5" "$W/keep" && bad "a link elsewhere in the world into a moved file was accepted" || { grep -q 'dangling' "$W/run.out" && ok "refuses a world link left dangling by the move" || bad "wrong refusal: $(head -1 "$W/run.out")"; }

# 3. install-be's usr/lib/iconv farm (the real farm/rl/relink, extracted)
{ grep '^rl() ' "$IBE"; grep '^relink() ' "$IBE"; awk '/^farm\(\) \{/,/^\}/' "$IBE"; } > "$W/fn.sh"
grep -q 'usr/lib/iconv' "$W/fn.sh" && bash -n "$W/fn.sh" || { bad "extract: farm() has no usr/lib/iconv case"; echo "SOME FAILED"; exit 1; }
. "$W/fn.sh"
R=$W/sr; WORLD=/nix/store/wwww-illumos-userland; XS=/nix/store/xxxx-illumos-userland-iconv
mkdir -p "$R/nix/store"; cp -a "$W/o1" "$R$WORLD"; cp -a "$W/i1" "$R$XS"
for v in off on; do
  TOP=/nix/store/tttt-$v; mkdir -p "$R$TOP"; [ $v = on ] && ln -s "$XS" "$R$TOP/iconv-extra"
  BE=$W/be-$v; mkdir -p "$BE"; ( cd "$BE" && . "$W/fn.sh" && farm usr/lib ) > "$W/farm-$v.out" 2>&1
  d=$BE/usr/lib/iconv; res() { local t; t=$(rl "$1"); case $t in /nix/*) echo "$R$t";; *) echo "$(dirname "$1")/$t";; esac; }
  if [ $v = off ]; then
    [ -h "$d" ] && [ "$(rl "$d")" = "$WORLD/usr/lib/iconv" ] && ok "off: usr/lib/iconv is one link to the world's" || bad "off: $(ls -ld "$d" 2>&1 | sed 's/.* -> //')"
  else
    [ -d "$d" ] && [ ! -h "$d" ] && ok "on: usr/lib/iconv is a real dir" || bad "on: not a real dir"
    [ "$(rl "$d/UTF-8%UTF-16.so")" = "$WORLD/usr/lib/iconv/UTF-8%UTF-16.so" ] && [ "$(rl "$d/amd64/PCK%UTF-8.so")" = "$XS/usr/lib/iconv/amd64/PCK%UTF-8.so" ] \
      && ok "on: kept files link to the world, extra files to the iconv output (both ABIs)" || bad "on: wrong targets"
    n=$( (cd "$d" && find . -type l) | wc -l | tr -d ' '); [ "$n" = 15 ] && ok "on: 15 entries = 9 kept + 6 extra" || bad "on: $n entries"
    [ -e "$(res "$d/ko_KR.euc%UTF-8.so")" ] && ok "on: the moved link resolves" || bad "on: moved link does not resolve"
    # re-run over the previous generation's farm, now off: back to one link, no stale extra link left
    rm -f "$R$TOP/iconv-extra"; ( cd "$BE" && . "$W/fn.sh" && farm usr/lib ) > /dev/null 2>&1
    [ -h "$d" ] && [ "$(rl "$d")" = "$WORLD/usr/lib/iconv" ] && ok "on -> off over the old farm: one link again" || bad "on -> off: $(ls -ld "$d" 2>&1 | cut -c1-80)"
  fi
done
# 4. usr/lib/brand on a BE cloned from a generation without brands: one link into the old world. The new farm must
# replace the link and leave the old world's store path as it was (lx9: the farm wrote into it on lx6-kt-m5).
OLDW=/nix/store/oooo-illumos-userland; mkdir -p "$R$OLDW/usr/lib/brand/shared" "$R$WORLD/usr/lib/brand/shared" "$R/nix/store/bbbb-brand-lx"
echo old > "$R$OLDW/usr/lib/brand/shared/common.ksh"; echo new > "$R$WORLD/usr/lib/brand/shared/common.ksh"
TOP=/nix/store/tttt-brand; mkdir -p "$R$TOP/brand"; ln -s /nix/store/bbbb-brand-lx "$R$TOP/brand/lx"
BE=$W/be-brand; mkdir -p "$BE/usr/lib"; ln -s "$R$OLDW/usr/lib/brand" "$BE/usr/lib/brand"
( cd "$BE" && . "$W/fn.sh" && farm usr/lib ) > "$W/farm-brand.out" 2>&1
[ "$(ls -A "$R$OLDW/usr/lib/brand")" = shared ] && [ "$(ls -A "$R$OLDW/usr/lib/brand/shared")" = common.ksh ] \
  && ok "brand: the old world's usr/lib/brand is untouched" || bad "brand: farm wrote into the old world: $(ls -A "$R$OLDW/usr/lib/brand" | tr '\n' ' ')"
[ -d "$BE/usr/lib/brand" ] && [ ! -h "$BE/usr/lib/brand" ] && [ "$(rl "$BE/usr/lib/brand/lx")" = /nix/store/bbbb-brand-lx ] \
  && ok "brand: a real dir with the generation's lx brand" || bad "brand: $(ls -ld "$BE/usr/lib/brand" | sed 's/.* -> //')"

# 5. lx_brand.so.1 from the world's `lx` output (install-be's block after the farms): linked when the toplevel has
# lx-brand-libs, removed when a cloned BE kept the links but the new generation has no lx zones.
awk '/^LX=\$\(rl /,/^done$/' "$IBE" > "$W/lx.sh"; grep -q lx-brand-libs "$W/lx.sh" || bad "lx: no lx-brand-libs block in install-be"
XL=/nix/store/llll-illumos-userland-lx; mkdir -p "$R$XL/usr/lib/amd64"; elf "$R$XL/usr/lib/lx_brand.so.1"; elf "$R$XL/usr/lib/amd64/lx_brand.so.1"
TOP=/nix/store/tttt-lx; mkdir -p "$R$TOP"; ln -s "$XL" "$R$TOP/lx-brand-libs"
BE=$W/be-lx; mkdir -p "$BE/usr/lib/amd64"; ( cd "$BE" && . "$W/fn.sh" && . "$W/lx.sh" ) > /dev/null 2>&1
[ "$(rl "$BE/usr/lib/lx_brand.so.1")" = "$XL/usr/lib/lx_brand.so.1" ] && [ "$(rl "$BE/usr/lib/amd64/lx_brand.so.1")" = "$XL/usr/lib/amd64/lx_brand.so.1" ] \
  && ok "lx: both lx_brand.so.1 link to the lx output" || bad "lx: $(ls -l "$BE/usr/lib/lx_brand.so.1" 2>&1 | sed 's/.* -> //')"
rm -f "$R$TOP/lx-brand-libs"; ( cd "$BE" && . "$W/fn.sh" && . "$W/lx.sh" ) > /dev/null 2>&1
[ ! -e "$BE/usr/lib/lx_brand.so.1" ] && [ ! -h "$BE/usr/lib/amd64/lx_brand.so.1" ] && ok "lx: no lx zones, the old links are gone" || bad "lx: stale links left"

[ -z "$FAILED" ] && echo "ALL ICONV-SPLIT CHECKS PASS" || { echo "ICONV-SPLIT CHECKS FAILED"; exit 1; }

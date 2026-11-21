#!/usr/bin/env bash
# test-install-be-compat-links.sh -- self-check for the stock tree's compatibility links and login PATH.
# The stock store path (illumos-stock-etc-var) carries neither the gate's SVR4 compatibility links (etc/cron ->
# ../usr/sbin/cron, ...: they point into the live tree) nor a PATH=/SUPATH= line in etc/default/login; it lists the
# links in compat-links.tsv. This extracts the REAL lay_compat_links and lay_login_path from install-be.sh and the
# REAL link block from community/zone-install.sh, and runs them against a fake BE and zone root that hold a fake live
# tree (usr/sbin/cron, sbin/init, lib/ld.so.1, usr/lib/lp/{bin,model}). Wants: the links resolve, an admin's own file
# at a link's path survives, a re-run is a no-op, PATH and SUPATH are set when absent and replaced when present.
# Controls: the lay before this change (the stock tree copied with no links laid; the sed-only PATH rule) must FAIL.
# With STOCK_OUT=<a built illumos-stock-etc-var> it also checks that store path: no dangling link, no PATH line, and
# its compat-links.tsv laid into a fake BE resolves. Runs anywhere with bash (ksh93 for the zone block when present).
set -u
here=$(dirname "$0")
IBE="$here/../modules/system/activation/install-be.sh"
ZI="$here/../modules/config/community/zone-install.sh"
W=$(mktemp -d "${TMPDIR:-/tmp}/compatchk.XXXXXX")
trap 'find "$W" -mindepth 1 -delete 2>/dev/null; rmdir "$W" 2>/dev/null' EXIT
FAILED=
fail() { echo "FAIL  $*"; FAILED=1; }

# The functions under test, taken from the scripts as they stand.
{ echo 'die() { echo "FATAL: $*" >&2; exit 1; }'; grep '^rl() ' "$IBE"
  awk '/^lay_compat_links\(\) \{/,/^\}/' "$IBE"; awk '/^lay_login_path\(\) \{/,/^\}/' "$IBE"; } > "$W/ibe.sh"
grep -q '^lay_compat_links() ' "$W/ibe.sh" && grep -q '^lay_login_path() ' "$W/ibe.sh" \
  || { echo "FAIL  extract: lay_compat_links or lay_login_path not in $IBE"; exit 1; }
grep -q '^lay_compat_links "\$STOCK"$' "$IBE" && grep -q '^lay_login_path$' "$IBE" \
  || { echo "FAIL  install-be does not call lay_compat_links \"\$STOCK\" and lay_login_path"; exit 1; }
awk '/^# the SVR4 compatibility links the stock store path lists/,/^done \|\| die "laying the compatibility links"$/' "$ZI" \
  > "$W/zone.ksh"
grep -q 'compat-links.tsv' "$W/zone.ksh" || { echo "FAIL  extract: the link block not in $ZI"; exit 1; }
grep -q "^print 'PATH=" "$ZI" || { echo "FAIL  zone-install writes no PATH= line"; exit 1; }
bash -n "$W/ibe.sh" || { echo "FAIL  extracted install-be block is not valid shell"; exit 1; }

# A fake stock store path (read through R, as install-be reads it) and the live tree its links point into.
R="$W/sr"; STOCK=/nix/store/ssss-illumos-stock-etc-var
mkdir -p "$R$STOCK/etc/default" "$R$STOCK/var/spool/lp"
printf 'CONSOLE=/dev/console\nPASSREQ=YES\n' > "$R$STOCK/etc/default/login"
printf '# a comment\netc/cron\t../usr/sbin/cron\netc/init\t../sbin/init\netc/lib/ld.so.1\t../../lib/ld.so.1\n' \
  > "$R$STOCK/compat-links.tsv"
printf 'var/spool/lp/bin\t../../../usr/lib/lp/bin\nvar/spool/lp/model\t../../../usr/lib/lp/model\n' \
  >> "$R$STOCK/compat-links.tsv"
LINKS="etc/cron etc/init etc/lib/ld.so.1 var/spool/lp/bin var/spool/lp/model"
live() {   # $1 = a BE or zone root: the live tree the links name, and the stock files copied in
  mkdir -p "$1/usr/sbin" "$1/sbin" "$1/lib" "$1/usr/lib/lp/bin" "$1/usr/lib/lp/model"
  : > "$1/usr/sbin/cron"; : > "$1/sbin/init"; : > "$1/lib/ld.so.1"
  ( cd "$R$STOCK" && tar cf - etc var ) | ( cd "$1" && tar xf - )
}
check_links() {   # $1 = label, $2 = root; every link resolves inside the root
  local l bad=
  for l in $LINKS; do [ -h "$2/$l" ] && [ -e "$2/$l" ] || bad="$bad $l"; done
  echo "$bad"
}

# 1. install-be: a fresh BE, then a re-run, then an admin's own /etc/init.
BE="$W/be"; live "$BE"
( cd "$BE" && . "$W/ibe.sh" && lay_compat_links "$STOCK" && lay_login_path ) || fail "install-be lay exited non-zero"
bad=$(check_links be "$BE"); [ -z "$bad" ] && echo "PASS  install-be: the links resolve" || fail "install-be: links not laid:$bad"
grep -qx 'PATH=/run/wrappers/bin:/run/current-system/sw/bin:/usr/bin:/usr/sbin:/sbin:/usr/gnu/bin' "$BE/etc/default/login" \
  && grep -q '^SUPATH=/run/wrappers/bin:' "$BE/etc/default/login" && grep -q '^PASSREQ=YES$' "$BE/etc/default/login" \
  && echo "PASS  install-be: PATH and SUPATH written into a login without them" || fail "install-be: PATH/SUPATH not written"
( cd "$BE" && . "$W/ibe.sh" && lay_compat_links "$STOCK" && lay_login_path ) || fail "install-be re-run exited non-zero"
[ "$(grep -c '^PATH=' "$BE/etc/default/login")" = 1 ] && [ "$(grep -c '^SUPATH=' "$BE/etc/default/login")" = 1 ] \
  && echo "PASS  install-be re-run: one PATH, one SUPATH" || fail "install-be re-run: PATH lines duplicated"
BE2="$W/be2"; live "$BE2"; rm -f "$BE2/etc/init"; echo admin > "$BE2/etc/init"
printf 'PATH=/usr/bin\n#SUPATH=/sbin\n' >> "$BE2/etc/default/login"
( cd "$BE2" && . "$W/ibe.sh" && lay_compat_links "$STOCK" && lay_login_path ) || fail "install-be (old BE) exited non-zero"
[ "$(cat "$BE2/etc/init")" = admin ] && [ ! -h "$BE2/etc/init" ] && echo "PASS  install-be: an admin's own file survives" \
  || fail "install-be: replaced the admin's /etc/init"
[ "$(grep -c 'PATH=' "$BE2/etc/default/login")" = 2 ] && grep -q '^PATH=/run/wrappers/bin:' "$BE2/etc/default/login" \
  && echo "PASS  install-be: an old BE's PATH and #SUPATH lines are replaced" || fail "install-be: old PATH lines kept"

# 2. zone-install's block, under ksh93 as the hook runs.
ZR="$W/zone"; live "$ZR"
ZSH=$(command -v ksh93 || command -v bash)   # the hook is ksh93; bash runs the same block where there is none
"$ZSH" -c 'die() { echo "FATAL: $*" >&2; exit 1; }; cd "$1" && S=$2 && . "$3"' zone "$ZR" "$R$STOCK" "$W/zone.ksh" \
  || fail "zone-install link block exited non-zero"
bad=$(check_links zone "$ZR"); [ -z "$bad" ] && echo "PASS  zone-install: the links resolve" || fail "zone-install: links not laid:$bad"

# 3. Controls: the stock tree copied with no links laid, and the sed-only PATH rule on a login without PATH.
C="$W/ctl"; live "$C"
bad=$(check_links ctl "$C"); [ -n "$bad" ] && echo "PASS  control (no lay) fails: missing$bad" \
  || fail "control: links resolve without any lay (the check proves nothing)"
_p=/run/wrappers/bin:/run/current-system/sw/bin:/usr/bin:/usr/sbin:/sbin:/usr/gnu/bin
sed -e "s,^#*PATH=.*,PATH=$_p," "$C/etc/default/login" > "$C/login.sed"
grep -q '^PATH=' "$C/login.sed" && fail "control: the sed-only rule wrote a PATH line" \
  || echo "PASS  control (sed-only PATH rule) fails: no PATH line in a login without one"

# 4. A built stock store path, when given.
if [ -n "${STOCK_OUT:-}" ]; then
  d=$(cd "$STOCK_OUT" && find etc var -type l | while read -r l; do [ -e "$l" ] || echo "$l"; done)
  [ -z "$d" ] && echo "PASS  $STOCK_OUT: no dangling link" || fail "$STOCK_OUT: dangling: $(echo "$d" | head -c 200)"
  grep -q -e '^PATH=' -e '^SUPATH=' "$STOCK_OUT/etc/default/login" && fail "$STOCK_OUT: login has a PATH line" \
    || echo "PASS  $STOCK_OUT: login has no PATH or SUPATH line"
  B="$W/real"; mkdir -p "$B"; ( cd "$STOCK_OUT" && tar cf - etc var ) | ( cd "$B" && tar xf - )
  grep -v '^#' "$STOCK_OUT/compat-links.tsv" | while IFS=$'\t' read -r p t; do
    mkdir -p "$B/$(dirname "$p")/$(dirname "$t")"; [ -e "$B/$(dirname "$p")/$t" ] || : > "$B/$(dirname "$p")/$t"; done
  ( cd "$B" && R= && . "$W/ibe.sh" && lay_compat_links "$STOCK_OUT" ) || fail "lay of the real compat-links.tsv exited non-zero"
  n=$(grep -vc '^#' "$STOCK_OUT/compat-links.tsv")
  d=$(grep -v '^#' "$STOCK_OUT/compat-links.tsv" | cut -f1 | while read -r p; do [ -h "$B/$p" ] && [ -e "$B/$p" ] || echo "$p"; done)
  [ -z "$d" ] && echo "PASS  $STOCK_OUT: all $n listed links laid and resolve" || fail "real list: not resolved: $d"
fi

[ -z "$FAILED" ] && echo "ALL PASS" || { echo "SOME FAILED"; exit 1; }

#!/usr/bin/env bash
# test-install-be-etc-stock.sh -- self-check for install-be's stale /etc link cleanup (drop_stale_etc).
# A BE cloned from a generation that generated a file the stock tree also has (etc/project from the queue builder,
# etc/security/exec_attr, etc/inet/services) holds a link into etc/static for it.  When the new generation no longer
# generates the file, the cleanup removes the link, and the stock file must come back: the stock tree is merged only
# into a fresh BE.  Extracts the REAL drop_stale_etc (and its rl, say and die helpers) from install-be.sh and runs it, under
# /sbin/sh when there is one (install-be's shell) and bash otherwise, against a fake cloned BE, generation and stock tree.
# Wants: each stale link at a stock path is the stock file again (a real file, its bytes), a stale link at a path the
# stock tree lacks is gone, a link the new generation still has and an admin's own link are kept, and a re-run is a no-op.
# The control is the cleanup install-be had before (remove only): it must FAIL the check.  Runs anywhere (no illumos, no nix).
set -u
IBE="${1:-$(dirname "$0")/../modules/system/activation/install-be.sh}"
SH=/sbin/sh; [ -x $SH ] || SH=bash
W=$(mktemp -d "${TMPDIR:-/tmp}/etcstock.XXXXXX")
trap 'chmod -R u+w "$W" 2>/dev/null; find "$W" -mindepth 1 -delete 2>/dev/null; rmdir "$W" 2>/dev/null' EXIT
FAILED=

# --- extract ---------------------------------------------------------------
{ grep '^rl() ' "$IBE"; grep '^say() ' "$IBE"; grep '^die() ' "$IBE"; awk '/^drop_stale_etc\(\) \{/,/^\}/' "$IBE"; } > "$W/fn.sh"
grep -q '^drop_stale_etc() ' "$W/fn.sh" || { echo "FAIL  extract: drop_stale_etc not found in $IBE"; exit 1; }
# shellcheck disable=SC2016 # the literal call line, not an expansion
grep -q '^drop_stale_etc "\$ETC" "\$STOCK"$' "$IBE" || { echo "FAIL  install-be does not call drop_stale_etc \"\$ETC\" \"\$STOCK\""; exit 1; }
$SH -n "$W/fn.sh" || { echo "FAIL  extracted block is not valid shell"; exit 1; }

# the cleanup install-be had before: the control.
cat > "$W/old.sh" <<'OLD'
rl() { ls -ld "$1" 2>/dev/null | sed -n 's/.* -> //p'; }
drop_stale_etc() {
  find etc -type l ! -name static | while read -r l; do
    case "$(rl "$l")" in *static/"${l#etc/}") [ -e "$R$1/${l#etc/}" ] || [ -h "$R$1/${l#etc/}" ] || rm -f "$l" ;; esac
  done
}
OLD

# --- fixture -----------------------------------------------------------------
# stock: the gate's files, read-only as in the store.  gen1: the generation the BE was cloned from (it generated project,
# exec_attr and a file the stock tree lacks).  gen2: the new one (it generates motd only).
mk() {   # mk <name>: a fresh cloned BE at $W/<name>/be, laid by gen1
  local d=$W/$1
  mkdir -p "$d/stock/etc/security" "$d/gen1/etc/security" "$d/gen2/etc" "$d/be/etc/security"
  printf 'system:0::::\ndefault:3::::\n' > "$d/stock/etc/project"
  printf 'stock exec_attr\n' > "$d/stock/etc/security/exec_attr"
  printf 'stock motd\n' > "$d/stock/etc/motd"
  chmod -R a-w "$d/stock"
  printf 'gen1 project\n' > "$d/gen1/etc/project"; printf 'gen1 exec_attr\n' > "$d/gen1/etc/security/exec_attr"
  printf 'gen1 only\n' > "$d/gen1/etc/gen1only.conf"; printf 'gen1 motd\n' > "$d/gen1/etc/motd"
  printf 'gen2 motd\n' > "$d/gen2/etc/motd"
  # install-be has already laid gen2 (relink etc/static, then its own files) when the cleanup runs
  ln -s "$d/gen2/etc" "$d/be/etc/static"
  ln -s static/motd "$d/be/etc/motd"
  ln -s static/project "$d/be/etc/project"; ln -s ../static/security/exec_attr "$d/be/etc/security/exec_attr"
  ln -s static/gen1only.conf "$d/be/etc/gen1only.conf"
  ln -s /var/adm/mine "$d/be/etc/mine"   # an admin's own link
}
# check <name> <impl file>: lay, then compare
check() {
  local name=$1 d=$W/$1 got="" f
  mk "$name"
  ( cd "$d/be" && R="" $SH -c ". '$2'; drop_stale_etc '$d/gen2/etc' '$d/stock'" ) 2>/dev/null
  for f in project security/exec_attr; do
    [ -f "$d/be/etc/$f" ] && [ ! -h "$d/be/etc/$f" ] && cmp -s "$d/be/etc/$f" "$d/stock/etc/$f" || got="$got $f:not-stock"
    [ -w "$d/be/etc/$f" ] || got="$got $f:read-only"
  done
  { [ -e "$d/be/etc/gen1only.conf" ] || [ -h "$d/be/etc/gen1only.conf" ]; } && got="$got gen1only.conf:kept"
  # shellcheck disable=SC2012 # install-be's own rl(): illumos has no readlink(1)
  [ "$(ls -ld "$d/be/etc/motd" | sed -n 's/.* -> //p')" = static/motd ] || got="$got motd:changed"
  [ -h "$d/be/etc/mine" ] || got="$got mine:removed"
  if [ -z "$got" ]; then
    # a re-run changes nothing
    ( cd "$d/be" && ls -lR etc ) > "$d/before"
    ( cd "$d/be" && R="" $SH -c ". '$2'; drop_stale_etc '$d/gen2/etc' '$d/stock'" ) 2>/dev/null
    ( cd "$d/be" && ls -lR etc ) > "$d/after"
    cmp -s "$d/before" "$d/after" || got=" re-run:changed"
  fi
  if [ -z "$got" ]; then echo "PASS  $name"; return 0; fi
  echo "FAIL  $name:$got"; return 1
}

# --- the fix -----------------------------------------------------------------
echo "shell: $SH"
check fix "$W/fn.sh" || FAILED=1

# --- negative control: the old cleanup must FAIL the check --------------------
if check control-old "$W/old.sh" > "$W/ctl.out"; then
  echo "FAIL  control: the check passed the old cleanup, so it cannot see a lost stock file"; FAILED=1
else
  echo "PASS  control: the old cleanup loses the stock files ($(sed 's/^FAIL  control-old://' "$W/ctl.out"))"
fi

[ -z "$FAILED" ] && { echo "ALL PASS"; exit 0; }
echo "FAILED"; exit 1

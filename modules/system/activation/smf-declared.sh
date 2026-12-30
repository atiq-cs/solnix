#!/bin/sh
# smf-declared -- the toplevel's declared SMF state wins over the state the repository kept, as on NixOS, where a unit's
# state is the generation's: /etc/systemd/system comes from the store, `systemctl disable` of a declared unit cannot
# persist, and only runtime changes (`--runtime`, gone at reboot) can.
#
#   smf-declared <declared-list> [<profile>...]
#     <declared-list>  one "<fmri> true|false" line per smf.services instance of the toplevel (its enable)
#     <profile>        a profile's path as booted (/etc/svc/profile/site/solnix.xml): forget its hash, so the next
#                      manifest-import applies it again
#   live: activate runs it after the import (and applies the site profile itself). Offline, on a cloned BE's repository
#   (install-be): SVCCFG_REPOSITORY=<repo> SVCCFG_CONFIGD_PATH=<svc.configd> SVCCFG=<svccfg>. SMF_DECLARED_DRY=1 only logs.
#
# illumos SMF has no admin layer to delete: Solaris 11's svccfg listcust/delcust came after the fork, and illumos svccfg
# has neither (the X1E5, 2026-11-11: "Unknown command"). `svcadm enable/disable` writes general/enabled into the repository,
# `svccfg setprop/setenv` the property itself, and a beadm clone copies the repository. Then nothing the new generation
# declares replaces them:
#  - manifest-import never re-applies a profile it holds a hash for, whatever the file now says (manifest_hash.c
#    mhash_test_file: "we do not reread a profile"), so a new site profile's enables never land on a cloned BE;
#  - import never changes general/enabled of an existing instance, and keeps the current value of a property that
#    differs from the last import ("Conflict upgrading ... has different values": site/solnix-builder on the X1 Extreme Gen 5 kept an
#    old BUILDER_GATES store path across generations).
# So, per declared instance that exists: log what differs from its last-import snapshot (the manifest the toplevel
# ships), `svccfg revert last-import`, set general/enabled to the declaration, refresh. revert skips NONPERSISTENT
# property groups (svccfg_libscf.c lscf_revert), so general_ovr, i.e. `svcadm disable -t`, lasts until reboot as a
# --runtime change does. The state before the revert is the instance's "previous" snapshot. Undeclared services are
# not touched, except as the site profile names them.
set -u
PATH=/usr/sbin:/usr/bin:/sbin:$PATH
LIST=${1:?usage: smf-declared <declared-list> [<profile>...]}
shift
SVCCFG=${SVCCFG:-/usr/sbin/svccfg}
unset SVCCFG_CHECKHASH
T=$(mktemp -d /tmp/smf-declared.XXXXXX) || exit 1
trap 'rm -rf "$T"' EXIT
say() { echo "smf-declared: $*"; }
rc=0
# `svccfg -s <fmri>` fails the same way for an instance that isn't there and for a repository svccfg can't reach (a
# private svc.configd that dies at start), and the loops below skip the instance on either. Read the repository once
# first, so an unreachable one fails the run instead of making every step below a silent no-op.
"$SVCCFG" list >/dev/null </dev/null || { say "FAILED to read the repository ${SVCCFG_REPOSITORY:-(live)}" >&2; exit 1; }

# persistent properties and groups of an instance and its service, one per line; general/enabled is handled apart.
# general/comment is left out: `svcadm enable` and `disable` write it next to general/enabled every time, a manifest
# never has it, and a revert for it alone is not harmless. The revert deletes and re-adds the general group, svc.startd
# then takes the instance from its restarter and hands it back, and inetd does not bind a returned instance's socket
# again (the local cache proxy on the X1 Extreme Gen 5, 2026-12-30: online with no listener after the second live
# switch of a boot, and every nix build failed on that substituter).
# shortcut: a revert that IS needed still costs an inetd-run service its listener until `svcadm restart`; restart
# such an instance here when a second inetd service is declared, or when one is reverted for a real difference.
props() {   # $1 = instance fmri, $2 = snapshot name, or "" for the editing view
  if [ -n "$2" ]; then printf 'select %s\nselectsnap %s\nlistprop\nunselect\nlistprop\n' "$1" "$2"
  else printf 'select %s\nlistprop\nselect %s\nlistprop\n' "$1" "${1%:*}"; fi | "$SVCCFG" 2>/dev/null |
    awk '{ g = $1; sub(/\/.*/, "", g) }
         $1 !~ /\// { np[g] = ($NF == "NONPERSISTENT") }
         np[g] || $1 == "general/enabled" || $1 == "general/comment" { next }
         { $1 = $1; print }' | sort
}

# The revert copies an SMF <dependent> back as a dependency OF THE SERVICE ON ITSELF: a manifest's <dependent> becomes
# a dependency pg on the TARGET (milestone/network gets "<svc>-dep0" -> <svc>), and the last-import snapshot also holds
# that pg on the service, so `revert last-import` restores it there with the service's own fmri as its entity
# (zones1-b1, 2026-11-16: a throwaway site/zprobe5 with one <dependent>: 0 such pgs after import, 1 after revert;
# svcs -x then reports a dependency cycle and the service never starts). Delete exactly those pgs; every dependency pg
# naming another service is left alone. $1 = the instance fmri.
selfdeps() {   # $1 = instance fmri, $2 = "" (the editing view) or a snapshot name; prints the pg names
  _s=${1%:*}
  if [ -n "$2" ]; then _v=$(printf 'select %s\nselectsnap %s\nunselect\n' "$1" "$2"); else _v="select $_s"; fi
  for _pg in $(printf '%s\nlistpg\n' "$_v" | "$SVCCFG" 2>/dev/null | awk '$2 == "dependency" {print $1}'); do
    printf '%s\nlistprop %s/entities\n' "$_v" "$_pg" | "$SVCCFG" 2>/dev/null |
      awk -v pg="$_pg" -v s="$_s" -v i="$1" '{for (f = 3; f <= NF; f++) {n++; if ($f != s && $f != i) o = 1}} END {if (n && !o) print pg}'
  done
}

while read -r fmri want; do
  case "$fmri" in svc:/*:*) ;; *) continue ;; esac
  case "$want" in true|false) ;; *) say "bad line for $fmri: '$want'" >&2; rc=1; continue ;; esac
  # not in the repository yet: its import creates it as declared
  "$SVCCFG" -s "$fmri" listpg >/dev/null 2>&1 </dev/null || continue
  rev=""
  if "$SVCCFG" -s "$fmri" listsnap 2>/dev/null </dev/null | grep -x last-import >/dev/null; then
    props "$fmri" "" > "$T/cur"; props "$fmri" last-import > "$T/li"
    [ -s "$T/li" ] || { say "FAILED to read the last-import snapshot of $fmri" >&2; rc=1; continue; }
    if ! cmp -s "$T/cur" "$T/li"; then
      comm -23 "$T/cur" "$T/li" | sed "s|^|smf-declared: $fmri: drop |"
      comm -13 "$T/cur" "$T/li" | sed "s|^|smf-declared: $fmri: back |"
      rev="revert last-import"
    fi
  else
    say "$fmri: no last-import snapshot, its properties are left as they are"
  fi
  cur=$("$SVCCFG" -s "$fmri" listprop general/enabled 2>/dev/null </dev/null | awk '{print $3}')
  [ "$cur" = "$want" ] || say "$fmri: general/enabled ${cur:-unset} -> $want"
  [ -n "$rev" ] || [ "$cur" != "$want" ] || continue
  [ -z "${SMF_DECLARED_DRY:-}" ] || continue
  # the self-dependencies the revert will restore (from the snapshot), deleted in the same session, before the refresh
  # makes svc.startd read them (a later session lost that race: the service went to maintenance, zones1-b1)
  sd=""; [ -z "$rev" ] || sd=$(selfdeps "$fmri" last-import)
  for pg in $sd; do say "$fmri: delete $pg after the revert, a dependency on itself (a reverted <dependent>)"; done
  # one session: revert drops general/enabled (last-import never has it), setprop puts the declared value back.
  { echo "select $fmri"; [ -z "$rev" ] || echo "$rev"
    [ -z "$sd" ] || { echo "select ${fmri%:*}"; for pg in $sd; do echo "delpg $pg"; done; echo "select $fmri"; }
    echo "setprop general/enabled = boolean: $want"; echo refresh; } \
    | "$SVCCFG" || { say "FAILED on $fmri" >&2; rc=1; }
done < "$LIST"
# every declared service, reverted now or not: a repository cloned from a BE where an earlier smf-declared reverted
# keeps the self-dependency, and this run reverts nothing when the instance already matches its snapshot
while read -r fmri want; do
  case "$fmri" in svc:/*:*) ;; *) continue ;; esac
  "$SVCCFG" -s "$fmri" listpg >/dev/null 2>&1 </dev/null || continue
  sd=$(selfdeps "$fmri" "")
  [ -n "$sd" ] || continue
  for pg in $sd; do say "${fmri%:*}: delete $pg, a dependency on itself (a reverted <dependent>)"; done
  [ -z "${SMF_DECLARED_DRY:-}" ] || continue
  { echo "select ${fmri%:*}"; for pg in $sd; do echo "delpg $pg"; done; echo "select $fmri"; echo refresh; } | "$SVCCFG" \
    || { say "FAILED to delete the self-dependencies of $fmri" >&2; rc=1; }
done < "$LIST"

# manifest-import keys a profile's hash by its path (manifest_hash.c mhash_filename_to_propname: no leading /, every
# character but [A-Za-z0-9_-] becomes _). With no hash it reads the file again, as on a fresh install.
for p in "$@"; do
  pg=$(echo "${p#/}" | sed 's/[^A-Za-z0-9_-]/_/g')
  "$SVCCFG" -s smf/manifest listpg "$pg" 2>/dev/null </dev/null | grep "^$pg " >/dev/null || continue
  say "$p: forget its hash ($pg), manifest-import applies it again"
  [ -n "${SMF_DECLARED_DRY:-}" ] || "$SVCCFG" -s smf/manifest delpg "$pg" </dev/null || { say "FAILED to delete $pg" >&2; rc=1; }
done
exit $rc

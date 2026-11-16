#!/usr/bin/env bash
# test-smf-declared-selfdep.sh <smf-declared.sh> [<unfixed smf-declared.sh>] (root on an illumos host; throwaway services
# site/zsdtest and site/zsdtarget, deleted at the end). A service with one <dependent> on site/zsdtarget and one real
# dependency on site/zsdreal is imported, its property changed (so smf-declared reverts it), then smf-declared runs.
#   fixed:   0 dependency pgs naming the service itself; the service goes online; the target still depends on it
#            (its <dependent> works: zsdtarget lists site/zsdtest) and the real dependency pg is kept.
#   unfixed (the negative control, if given): the self-dependency pg exists and svcs -x reports the cycle.
set -u
FIXED=$1 UNFIXED=${2:-}
export PATH=/usr/sbin:/usr/bin:/sbin
T=$(mktemp -d); bad=0
ok() { echo "ok: $1"; }; fail() { echo "FAIL: $1"; bad=1; }
mf() { # $1 service, $2 extra xml
  cat <<X
<?xml version="1.0"?>
<!DOCTYPE service_bundle SYSTEM "/usr/share/lib/xml/dtd/service_bundle.dtd.1">
<service_bundle type="manifest" name="$1">
<service name="site/$1" type="service" version="1">
<create_default_instance enabled="false"/>
<single_instance/>
$2
<exec_method type="method" name="start" exec=":true" timeout_seconds="30"/>
<exec_method type="method" name="stop" exec=":true" timeout_seconds="30"/>
<property_group name="startd" type="framework"><propval name="duration" type="astring" value="transient"/></property_group>
<property_group name="zsd" type="application"><propval name="v" type="astring" value="manifest"/></property_group>
</service>
</service_bundle>
X
}
# no `svcadm disable -s`: it waits for the state, and the unfixed case leaves zsdtest offline in a cycle forever
# the self-dependency also makes `svccfg delete -f` a silent no-op (rc 0, the service stays; zones1-b1): drop it first
cleanup() { svccfg -s site/zsdtest delpg zsdtest-dep0 2> /dev/null
  for i in 1 2; do for s in zsdtest zsdtarget zsdreal; do svcadm disable site/$s 2> /dev/null; svccfg delete -f site/$s 2> /dev/null; done; done
  [ -z "$(svccfg list 'site/zsd*' 2> /dev/null)" ] || { echo "FATAL: leftover test services: $(svccfg list 'site/zsd*' | tr '\n' ' ')"; exit 1; }; }
selfpgs() { for pg in $(svccfg -s site/zsdtest listpg | awk '$2=="dependency"{print $1}'); do
  svccfg -s site/zsdtest listprop $pg/entities | awk -v pg=$pg '$3 == "svc:/site/zsdtest" || $3 == "svc:/site/zsdtest:default" {print pg}'; done; }
one() { # $1 = smf-declared.sh to run; prints the self-dep pgs after it
  cleanup
  mf zsdreal "" > $T/real.xml; mf zsdtarget "" > $T/target.xml
  mf zsdtest '<dependency name="realdep" grouping="require_all" restart_on="none" type="service"><service_fmri value="svc:/site/zsdreal"/></dependency>
<dependent name="zsdtest-dep0" grouping="optional_all" restart_on="none"><service_fmri value="svc:/site/zsdtarget"/></dependent>' > $T/test.xml
  svccfg import $T/real.xml && svccfg import $T/target.xml && svccfg import $T/test.xml || { echo "import failed"; return 1; }
  svcadm enable site/zsdreal site/zsdtarget
  # a local change, so the instance differs from last-import and smf-declared reverts it (as on a cloned BE)
  svccfg -s site/zsdtest:default setprop general/comment = astring: local || return 1
  printf 'svc:/site/zsdtest:default true\n' > $T/list
  sh "$1" $T/list > $T/out 2>&1; echo "smf-declared rc=$?" >> $T/out
  svcadm enable site/zsdtest; sleep 4
}
[ -n "$UNFIXED" ] && {
  one "$UNFIXED"
  s=$(selfpgs)
  [ -n "$s" ] && ok "NEG (unfixed): self-dependency pg after the revert: $s" || fail "NEG (unfixed): no self-dependency (repro failed)"
  svcs -x site/zsdtest 2>&1 | grep -q "dependency cycle" && ok "NEG (unfixed): svcs -x reports the dependency cycle" || fail "NEG (unfixed): no cycle reported: $(svcs -H -o state site/zsdtest)"
}
one "$FIXED"
s=$(selfpgs)
[ -z "$s" ] && ok "fixed: 0 self-dependency pgs" || fail "fixed: self-dependency left: $s"
grep -q "delete zsdtest-dep0 after the revert, a dependency on itself" $T/out && ok "fixed: smf-declared logged the deletion" || fail "fixed: no deletion logged: $(tr '\n' '|' < $T/out)"
[ "$(svcs -H -o state site/zsdtest)" = online ] && ok "fixed: the service is online" || fail "fixed: state $(svcs -H -o state site/zsdtest); $(svcs -x site/zsdtest | head -3 | tr '\n' ' ')"
svccfg -s site/zsdtest listprop realdep/entities | awk '$3 == "svc:/site/zsdreal" {f = 1} END {exit !f}' && ok "fixed: the real dependency pg (on site/zsdreal) is kept" || fail "fixed: realdep gone"
svccfg -s site/zsdtarget listprop zsdtest-dep0/entities | awk '$3 == "svc:/site/zsdtest" {f = 1} END {exit !f}' && ok "fixed: the <dependent> still works (site/zsdtarget depends on site/zsdtest)" || fail "fixed: target lost the dependent"
grep -q "drop general/comment" $T/out && [ -z "$(svccfg -s site/zsdtest:default listprop general/comment | awk '$3 == "local"')" ] \
  && ok "fixed: the revert itself still happened (general/comment 'local' dropped)" || fail "fixed: no revert: $(tr '\n' '|' < $T/out)"
# a repository that is already corrupt (cloned from a BE an older smf-declared reverted) and needs no revert now
printf 'select site/zsdtest:default\nrevert last-import\n' | svccfg; s=$(selfpgs)
[ -n "$s" ] || fail "setup: no self-dependency after a manual revert"
sh "$FIXED" $T/list > $T/out2 2>&1; s=$(selfpgs)
[ -z "$s" ] && grep -q "delete zsdtest-dep0" $T/out2 && ok "fixed: an already-corrupt repository is repaired without a revert" || fail "fixed: corrupt repo kept $s: $(tr '\n' '|' < $T/out2)"
cleanup; rm -rf "$T"
exit $bad

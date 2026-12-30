#!/usr/bin/env bash
# test-zones-live.sh <solnix-tree> <phase> (root on an EC2 solnix host; KVM not needed: zones are OS-level).
# Builds a toplevel = configurations/cloud-ec2.nix + one zone, stages it as a boot-once BE (switch-to-configuration boot,
# then beadm activate -t; the running BE stays the permanent default), and after the operator's reboot checks:
#   up:   the zone is running; zlogin works; inside: the declared address on its VNIC, the GZ's store read-only, its
#         service ran and fetched https://cache.solnix.io/nix-cache-info through the GZ's NAT; from the zone the GZ's
#         sshd (its etherstub address) is NOT reachable (ipf); caps in effect (prctl zone.cpu-cap).
#   down: the same config without the zone, staged and booted the same way: the reconciler (still in the generation,
#         solnix.enableZones) halts, uninstalls and deletes the zone at boot; its VNIC is not re-made.
# Phases: build | stage-with | up (after reboot) | stage-without | down (after reboot). A live `test` switch is not used:
# it reconciles SMF but does not re-lay /etc (install-be does, per BE), so the generation's ipf.conf/ipnat.conf
# never reach /etc (measured on zones1-b1: ipf had no zgw0 rules after `test`).
set -u
S=$1 PH=$2; O=/var/tmp/zones1/live; mkdir -p $O
export PATH=/run/current-system/sw/bin:/usr/bin:/usr/sbin:/sbin
rl() { ls -ld "$1" | sed 's/.* -> //'; }	# no readlink(1) on solnix
ok() { echo "ok: $1" | tee -a $O/result; }; fail() { echo "FAIL: $1" | tee -a $O/result; }
cfg() { # $1 = with|without
  cat > $O/live-$1.nix <<EOF
{ ... }: { imports = [ $S/configurations/cloud-ec2.nix ];
  networking.hostName = "zones1-live";
  # cloud-ec2 names no interface (useDHCP takes any NIC), so the NAT uplink is named here, as NixOS's
  # networking.nat.externalInterface must be
  solnix.zonesNetwork.uplinks = [ "ena0" ];
  $( [ "$1" = with ] && cat <<'Z'
  solnix.zones.zt1 = {
    address = "10.231.0.2/24"; cpuCap = 150; memCap = "2g"; maxbw = "200M";
    services.probe = "/usr/bin/curl -sS -m 20 -o /var/tmp/cache-info https://cache.solnix.io/nix-cache-info; echo rc=$? > /var/tmp/probe.rc; sleep 86400";
  };
Z
  ) }
EOF
  nix build --out-link $O/top-$1 --impure --expr "let f = builtins.getFlake \"git+file://$S\"; in (f.lib.solnixSystem { system = \"x86_64-solaris\"; pkgs = f.lib.mkPkgs { }; modules = [ $O/live-$1.nix ]; }).config.system.build.toplevel" > $O/build-$1.log 2>&1
}
case $PH in
build)
  rl /run/current-system > $O/orig-system
  cfg with && echo "built with: $(rl $O/top-with)" || { tail -5 $O/build-with.log; exit 1; }
  cfg without && echo "built without: $(rl $O/top-without)" || { tail -5 $O/build-without.log; exit 1; } ;;
stage-with|stage-without)
  # the permanent default (R; the running BE may itself be a boot-once test BE) stays the default
  t=$O/top-${PH#stage-}; cur=$(beadm list -H | awk -F';' '$3 ~ /R/ {print $1}' | head -1)
  $t/bin/switch-to-configuration boot $(rl $t) > $O/$PH.log 2>&1; r=$?
  new=$(beadm list -H | awk -F';' '$3 ~ /R/ {print $1}' | head -1)
  # boot-once: the new BE for the next boot only, the running one stays the permanent default (a bad BE falls back)
  [ $r = 0 ] && [ -n "$new" ] && [ "$new" != "$cur" ] && beadm activate "$cur" && beadm activate -t "$new" && echo "$PH: staged $new boot-once (default $cur)" \
    || { echo "$PH FAILED rc=$r cur=$cur new=$new"; tail -5 $O/$PH.log; exit 1; } ;;
up)
  : > $O/result
  echo "booted $(rl /run/current-system) BE $(beadm list -H | awk -F';' '$3 ~ /N/ {print $1}')" >> $O/result
  [ "$(rl /run/current-system)" = "$(rl $O/top-with)" ] && ok "running the with-zone generation" || fail "not running top-with"
  svcs -H -o state site/solnix-crossbow site/solnix-zones network/ipfilter | tr '\n' ' ' >> $O/result; echo >> $O/result
  for i in $(seq 1 60); do [ "$(zoneadm -z zt1 list -p 2>/dev/null | cut -d: -f3)" = running ] && break; sleep 5; done
  [ "$(zoneadm -z zt1 list -p | cut -d: -f3)" = running ] && ok "zone zt1 running" || { fail "zone zt1 not running: $(zoneadm list -cp | tr '\n' ' ')"; tail -20 /var/svc/log/site-solnix-zones:default.log >> $O/result; }
  [ "$(zlogin zt1 /usr/bin/echo inzone 2>&1)" = inzone ] && ok "zlogin zt1 runs a command" || fail "zlogin"
  zlogin zt1 /usr/sbin/ipadm show-addr -p -o addrobj,addr 2>&1 | grep -q "^zzt10/v4:10.231.0.2/24" && ok "zone address 10.231.0.2/24 on zzt10" || fail "zone address: $(zlogin zt1 /usr/sbin/ipadm show-addr -p -o addrobj,addr 2>&1 | tr '\n' ' ')"
  zlogin zt1 /usr/bin/touch /nix/store/zones1-write-test > $O/rotest 2>&1; [ -e /nix/store/zones1-write-test ] && { rm -f /nix/store/zones1-write-test; fail "the zone wrote into the GZ store"; } || ok "GZ store read-only in the zone ($(head -c 80 $O/rotest))"
  for i in $(seq 1 30); do zlogin zt1 /usr/bin/test -s /var/tmp/probe.rc && break; sleep 2; done
  zlogin zt1 /usr/bin/cat /var/tmp/probe.rc /var/tmp/cache-info > $O/probe.out 2>&1
  grep -q "^rc=0" $O/probe.out && grep -q "StoreDir: /nix/store" $O/probe.out && ok "zone service fetched cache.solnix.io over its VNIC + NAT" || fail "network from the zone: $(tr '\n' ' ' < $O/probe.out | head -c 200)"
  # negative control: the GZ's sshd on its etherstub address must be unreachable from the zone (ipf blocks zone -> GZ)
  # first bytes from host:port by bash /dev/tcp, killed after 8 s (no timeout(1) on solnix; curl telnet:// waits for EOF)
  zlogin zt1 /usr/bin/bash -c '(sleep 8; kill $$) & exec 3<>/dev/tcp/10.231.0.1/22 && head -c 7 <&3' > $O/gz22.out 2>&1 < /dev/null; r=$?
  grep -q "SSH-" $O/gz22.out && fail "zone reached the GZ sshd (10.231.0.1:22)" || ok "NEG: GZ sshd 10.231.0.1:22 unreachable from the zone (rc $r)"
  ua=$(ipadm show-addr -p -o addr ena0/ 2>/dev/null | head -1 | cut -d/ -f1); [ -n "$ua" ] || ua=$(ifconfig ena0 | awk '/inet /{print $2}')
  zlogin zt1 /usr/bin/bash -c "(sleep 8; kill \$\$) & exec 3<>/dev/tcp/$ua/22 && head -c 7 <&3" > $O/gzu22.out 2>&1 < /dev/null; r=$?
  grep -q "SSH-" $O/gzu22.out && fail "zone reached the GZ sshd on its uplink address $ua" || ok "NEG: GZ sshd $ua:22 (uplink) unreachable from the zone (rc $r)"
  # positive control for the two NEGs: the GZ's sshd answers on that address from the GZ itself
  bash -c "(sleep 8; kill \$\$) & exec 3<>/dev/tcp/$ua/22 && head -c 7 <&3" < /dev/null 2>&1 | grep -q SSH && ok "control: GZ sshd answers on $ua:22 from the GZ" || fail "control: no sshd banner on $ua:22 from the GZ"
  prctl -n zone.cpu-cap -i zone zt1 2>/dev/null | grep -q "150" && ok "capped-cpu 1.50 in effect (zone.cpu-cap 150)" || fail "cpu cap: $(prctl -n zone.cpu-cap -i zone zt1 2>&1 | tail -2 | tr '\n' ' ')"
  dladm show-linkprop -c -o value -p maxbw zzt10 | grep -q 200 && ok "VNIC zzt10 maxbw 200M" || fail "maxbw: $(dladm show-linkprop -c -o value -p maxbw zzt10)"
  ;;
down)
  echo "booted $(rl /run/current-system) BE $(beadm list -H | awk -F';' '$3 ~ /N/ {print $1}')" >> $O/result
  [ "$(rl /run/current-system)" = "$(rl $O/top-without)" ] && ok "running the zone-less generation" || fail "not running top-without"
  svcs -H -o state site/solnix-zones | grep -q online && ok "site/solnix-zones online with an empty spec" || fail "solnix-zones: $(svcs -H -o state site/solnix-zones)"
  grep "removed zone" /var/svc/log/site-solnix-zones:default.log | tail -1 >> $O/result
  zoneadm list -cp | grep -q ":zt1:" && fail "zone zt1 still configured after removal: $(zoneadm list -cp | grep zt1)" || ok "zone zt1 removed (halted, uninstalled, deleted)"
  dladm show-vnic zzt10 > /dev/null 2>&1 && fail "VNIC zzt10 still there" || ok "VNIC zzt10 deleted"
  ;;
restore)	# boot-once: an EC2 reboot without staging returns to the permanent default; this only reports it
  beadm list -H | cut -d';' -f1,3 ;;
esac

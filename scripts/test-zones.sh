#!/usr/bin/env bash
# test-zones.sh -- solnix.zones.<name> (modules/config/zones.nix). Eval checks (floki); then zones.sh against stub
# zoneadm/zonecfg (any host with ksh93: configure+install+boot, idempotent re-run, reinstall on a new generation, removal
# of an undeclared managed zone, a foreign zone left alone). The live boot test is scripts/test-zones-live.sh (illumos).
set -u
F=$(cd "$(dirname "$0")/.." && pwd); bad=0
ok() { echo "ok: $1"; }; fail() { echo "FAIL: $1"; bad=1; }
if command -v nix > /dev/null && [ "$(uname -s)" = Linux ]; then
  ev() { nix eval --json --impure --expr "let f = builtins.getFlake \"git+file://$F\";
    c = (f.lib.solnixSystem { system = \"x86_64-solaris\"; pkgs = f.lib.mkPkgs { };
      modules = [ $F/configurations/base.nix ($2) ]; }).config; in $1" 2>&1 | tail -1; }
  want() { out=$(ev "$3" "$4"); if echo "$out" | grep -qE "$2"; then ok "$1"; else fail "$1: got: $out"; fi; }
  Z='solnix.zones.web = { address = "10.231.0.2/24"; cpuCap = 150; memCap = "2g"; services.http = "/usr/bin/true"; bindMounts."/srv" = { hostPath = "/var/tmp/srv"; isReadOnly = false; }; }'
  want "default (as NixOS boot.enableContainers): reconciler + brand, empty spec, no links" '^\[true,true,"",\[\],\{\}\]$' \
    '[ (c.smf.services ? solnix-zones) (c.system.zoneBrands ? solnix) c.system.build.zonesSpec c.networking.etherstubs c.networking.vnics ]' '{ }'
  want "enableZones = false: neither" '^\[false,false\]$' '[ (c.smf.services ? solnix-zones) (c.system.zoneBrands ? solnix) ]' '{ solnix.enableZones = false; }'
  want "NEG zones declared with enableZones = false" 'solnix.enableZones is false' 'c.system.assertionsChecked' "{ $Z; solnix.enableZones = false; }"
  want "declared: service, brand, etherstub + gateway VNIC + zone VNIC" '^\[true,true,\["zstub0"\],\["zgw0","zweb0"\]\]$' \
    '[ (c.smf.services ? solnix-zones) (c.system.zoneBrands ? solnix) c.networking.etherstubs (builtins.attrNames c.networking.vnics) ]' "{ $Z; }"
  want "spec: name, zonecfg, install env, autostart" '^"web /nix/store/[a-z0-9]+-solnix-zone-web.cfg /nix/store/[a-z0-9]+-solnix-zone-web-install.env true\\n"$' 'c.system.build.zonesSpec' "{ $Z; }"
  want "zonecfg: exclusive IP, allowed-address, ro store, rw bind, caps, managed + install attrs" \
    'allowed-address=10.231.0.2/24.*set dir=/nix/store\\nset special=/nix/store\\nset type=lofs\\nadd options \[ro,nodevices\].*set dir=/srv\\nset special=/var/tmp/srv\\nset type=lofs\\nadd options \[nodevices\].*ncpus=1.50.*swap=2g.*value=managed.*name=solnix-install' \
    'c.system.build.zonecfgs.web' "{ $Z; }"
  want "ipnat: the zones subnet out of each uplink" '^"map ena0 10.231.0.1/24 -> 0/32 portmap tcp/udp auto\\nmap ena0 10.231.0.1/24 -> 0/32\\n"$' \
    'c.environment.generatedEtc."ipf/ipnat.conf"' "{ $Z; }"
  want "sysevent: an EC_datalink handler that refreshes zones when an uplink appears" \
    '^"EC_datalink ESC_datalink_phys_add SOLNIX - - - - /nix/store/[a-z0-9]+-solnix-zones-uplink-sysevent \$link\\nEC_datalink ESC_datalink_link_state SOLNIX - - - - /nix/store/[a-z0-9]+-solnix-zones-uplink-sysevent \$link\\n"$' \
    'c.environment.generatedEtc."sysevent/config/SOLNIX,EC_datalink,sysevent.conf"' "{ $Z; }"
  want "sysevent: no handler for a physical-link (non-NATed) zone" '^false$' \
    '(c.environment.generatedEtc ? "sysevent/config/SOLNIX,EC_datalink,sysevent.conf")' \
    '{ solnix.zones.web = { address = "192.0.2.50/24"; link = "ena0"; }; }'
  want "ipf: zones may not reach the GZ" 'block in log quick on zgw0 from any to 10.231.0.1/32\\nblock in log quick on zgw0,ena0 from any to ena0/32' 'c.solnix.firewall.extraRules' "{ $Z; }"
  want "a zone on a physical link: no NAT, no etherstub, no gateway" '^\[\[\],\{"zweb0":"ena0"\},false\]$' \
    '[ c.networking.etherstubs (builtins.mapAttrs (_: v: v.link) c.networking.vnics) (c.environment.generatedEtc ? "ipf/ipnat.conf") ]' \
    '{ solnix.zones.web = { address = "192.0.2.50/24"; link = "ena0"; }; }'
  want "builder zone and solnix.zones share one brand path" '^true$' \
    'c.system.zoneBrands.solnix == c.system.build.solnixZoneBrand' \
    "{ $Z; solnix.community.enable = true; solnix.builder.enable = true; solnix.builder.isolation = \"zone\"; solnix.builder.shortId = \"abcd1234\"; solnix.cache.build.zone.dataset = \"spool/zones/b\"; }"
  want "nameservers: public ones when the host declares none (DHCP)" '^\["1.1.1.1","9.9.9.9"\]$' 'c.solnix.zones.web.nameservers' "{ $Z; }"
  want "nameservers: the host's when it declares some" '^\["10.0.0.53"\]$' 'c.solnix.zones.web.nameservers' "{ $Z; networking.nameservers = [ \"10.0.0.53\" ]; }"
  want "NEG empty nameservers" 'the zone would have no DNS' 'c.system.assertionsChecked' "{ $Z; solnix.zones.web.nameservers = [ ]; }"
  want "NEG zone name too long" 'at most 12 characters' 'c.system.assertionsChecked' '{ solnix.zones.abcdefghijklm = { address = "10.231.0.2/24"; }; }'
  want "NEG NAT zones without the firewall" 'need solnix.firewall.enable' 'c.system.assertionsChecked' "{ $Z; solnix.firewall.enable = false; }"
  want "a switch reconciles: refresh = start, for zones and crossbow" '^\[true,true\]$' \
    'let r = n: c.smf.services.${n}.refresh.exec == c.smf.services.${n}.start.exec; in [ (r "solnix-zones") (r "solnix-crossbow") ]' "{ $Z; }"
  want "assertions pass when declared" '^true$' 'c.system.assertionsChecked' "{ $Z; }"
  L='solnix.zones.lnx = { brand = "lx"; address = "10.231.0.3/24"; }'
  want "lx zonecfg: brand lx, no limitpriv, defrouter, kernel-version, ro store, install env" \
    '^"create -F -b\\nset brand=lx\\n[^"]*set ip-type=exclusive\\nadd net\\nset physical=zlnx0\\nset allowed-address=10.231.0.3/24\\nset defrouter=10.231.0.1\\nend\\nadd attr\\nset name=kernel-version\\nset type=string\\nset value=4.4.0\\nend\\nadd fs\\nset dir=/nix/store\\n.*-solnix-zone-lnx-install.env\\n' \
    'c.system.build.zonecfgs.lnx' "{ $L; }"
  want "lx: the lx brand and its drivers with an lx zone" '^\[true,true,true\]$' \
    '[ (c.system.zoneBrands ? lx) c.solnix.lxDrivers (c.system.zoneBrands ? solnix) ]' "{ $L; }"
  want "lx: neither with solnix zones only" '^\[false,false\]$' '[ (c.system.zoneBrands ? lx) c.solnix.lxDrivers ]' "{ $Z; }"
  want "lx: install env names the Alpine FOD" '^"/nix/store/lmcvpvai0319mfdkx0c9x44qkg058xm3-alpine-minirootfs-3.22.8-x86_64.tar"$' \
    'c.solnix.zones.lnx.lxRootfs.outPath' "{ $L; }"
  want "NEG lx zone with services" 'an lx zone runs its own Linux init' 'c.system.assertionsChecked' "{ $L; solnix.zones.lnx.services.x = \"true\"; }"
  want "allowedDevices: one add device per node" \
    'add device\\nset match=\\"/dev/nvidiactl\\"\\nend\\nadd device\\nset match=\\"/dev/dri/\*\\"\\nend\\nadd attr\\nset name=solnix-zone' \
    'c.system.build.zonecfgs.lnx' "{ $L; solnix.zones.lnx.allowedDevices = [ { node = \"/dev/nvidiactl\"; } { node = \"/dev/dri/*\"; } ]; }"
  want "allowedDevices: none by default" '^false$' 'builtins.match ".*add device.*" c.system.build.zonecfgs.lnx != null' "{ $L; }"
  N="$L; solnix.zones.lnx.nvidia.enable = true"; U='nixpkgs.config.allowUnfreePredicate = p: p.pname == "nvidia-linux-userspace"'
  want "nvidia.enable: NVIDIA's five nodes, Debian, the userspace in the install env" \
    '^\["/dev/nvidiactl /dev/nvidia\[0-9\]\* /dev/nvidia-uvm /dev/nvidia-uvm-tools /dev/nvidia-modeset","debian-trixie-20261104-amd64-rootfs.tar",true\]$' \
    '[ (toString (map (d: d.node) c.solnix.zones.lnx.allowedDevices)) c.solnix.zones.lnx.lxRootfs.name (builtins.match ".*LX_NVIDIA=/nix/store/[a-z0-9]+-nvidia-linux-userspace-615.71.09\n" c.system.build.zoneInstallEnvs.lnx != null) ]' "{ $N; $U; }"
  want "NEG nvidia.enable without allowUnfree" 'unfree\): set nixpkgs.config.allowUnfree' 'c.system.assertionsChecked' "{ $N; }"
  want "NEG nvidia.enable on a solnix-brand zone" 'the zone needs brand = .*lx' 'c.system.assertionsChecked' "{ $Z; solnix.zones.web.nvidia.enable = true; $U; }"
  want "nvidia.enable off: no device, no userspace" '^\[\[\],false\]$' \
    '[ c.solnix.zones.lnx.allowedDevices (builtins.match ".*nvidia.*" c.system.build.zoneInstallEnvs.lnx != null) ]' "{ $L; $U; }"
fi
K=$(command -v ksh93) || { echo "no ksh93: skipping the script checks"; exit $bad; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
P=$T/bin; Z=$T/z; mkdir -p "$P" "$Z" "$T/root"
# stub zoneadm/zonecfg: a zone is $Z/<name>.{state,cfg}; every call is logged
cat > "$P/zonecfg" <<'S'
#!/bin/sh
echo "zonecfg $*" >> "$ZS/../log"; n=$2; shift 2
case "$1" in
-f) cp "$2" "$ZS/$n.cfg"; [ -f "$ZS/$n.state" ] || echo configured > "$ZS/$n.state" ;;
info) [ -f "$ZS/$n.cfg" ] || exit 1; v=$(sed -n "/^set name=${3#name=}\$/,/^end/s/^set value=//p" "$ZS/$n.cfg"); [ -n "$v" ] && echo "	value: $v" ;;
delete) rm -f "$ZS/$n.cfg" "$ZS/$n.state" ;;
*) exit 2 ;; esac
S
cat > "$P/zoneadm" <<'S'
#!/bin/sh
echo "zoneadm $*" >> "$ZS/../log"
if [ "$1" = list ]; then echo "0:global:running:/::ipkg:shared"; for f in "$ZS"/*.state; do [ -f "$f" ] || continue; n=$(basename "$f" .state); echo "-:$n:$(cat "$f"):/z/$n::solnix:excl"; done; exit 0; fi
n=$2; shift 2; [ -f "$ZS/$n.state" ] || exit 1
case "$1" in
list) echo "-:$n:$(cat "$ZS/$n.state"):/z/$n::solnix:excl" ;;
install) echo installed > "$ZS/$n.state" ;; boot) echo running > "$ZS/$n.state" ;; halt) echo installed > "$ZS/$n.state" ;;
uninstall) echo configured > "$ZS/$n.state" ;; mark) echo configured > "$ZS/$n.state" ;;
*) exit 2 ;; esac
S
chmod +x "$P/zonecfg" "$P/zoneadm"
mkcfg() { printf 'create -F -b\nset brand=solnix\nadd attr\nset name=solnix-zone\nset type=string\nset value=managed\nend\nadd attr\nset name=solnix-install\nset type=string\nset value=%s\nend\ncommit\n' "$2" > "$T/$1.cfg"; }
run() { printf '%s' "$1" > "$T/spec"; : > "$T/log"; ZS=$Z ZONES_PATH=$P ZONES_ROOT=$T/root $K "$F/modules/config/zones.sh" "$T/spec" start - - "" > "$T/out" 2>&1; }
mkcfg a /nix/store/env-a1; mkcfg b /nix/store/env-b1
run "a $T/a.cfg /nix/store/env-a1 true
b $T/b.cfg /nix/store/env-b1 false
"; rc=$?
[ $rc = 0 ] && [ "$(cat $Z/a.state)" = running ] && [ "$(cat $Z/b.state)" = installed ] && ok "configure + install both, boot only the autostart one" || fail "first run (rc $rc): $(tr '\n' '|' < $T/out)"
run "a $T/a.cfg /nix/store/env-a1 true
b $T/b.cfg /nix/store/env-b1 false
"; rc=$?
[ $rc = 0 ] && ! grep -q "install\|halt\|boot\|delete" "$T/log" && ok "re-run: nothing re-installed, booted or removed" || fail "re-run (rc $rc): $(tr '\n' '|' < $T/log)"
mkcfg a /nix/store/env-a2
run "a $T/a.cfg /nix/store/env-a2 true
b $T/b.cfg /nix/store/env-b1 false
"; rc=$?
[ $rc = 0 ] && grep -q "zoneadm -z a halt" "$T/log" && grep -q "zoneadm -z a install" "$T/log" && [ "$(cat $Z/a.state)" = running ] && ! grep -q "zoneadm -z b install" "$T/log" \
  && ok "a new generation (install env) re-installs and boots that zone only" || fail "reinstall (rc $rc): $(tr '\n' '|' < $T/log)"
echo configured > "$Z/c.state"; printf 'create -b\n' > "$Z/c.cfg"	# a zone made by hand: no solnix-zone attr
run "a $T/a.cfg /nix/store/env-a2 true
"; rc=$?
[ $rc = 0 ] && grep -q "removed zone b" "$T/out" && [ ! -f "$Z/b.state" ] && [ -f "$Z/c.state" ] && ok "undeclared managed zone removed; a foreign zone left alone" || fail "removal (rc $rc): $(tr '\n' '|' < $T/out)"
run "c $T/a.cfg /nix/store/env-a2 true
a $T/a.cfg /nix/store/env-a2 true
"; rc=$?
[ $rc = 1 ] && grep -q "zone c exists and was not made by solnix.zones" "$T/out" && ! grep -q "zonecfg -z c -f" "$T/log" && ok "NEG: declaring over a foreign zone: refused, rc 1" || fail "NEG foreign (rc $rc): $(tr '\n' '|' < $T/out)"
run ""; rc=$?
[ $rc = 0 ] && [ ! -f "$Z/a.state" ] && [ -f "$Z/c.state" ] && ok "empty config removes every managed zone" || fail "teardown (rc $rc): $(tr '\n' '|' < $T/out)"
# another boot environment: a stamped zone root with no zone of that name in this BE's index is removed; unstamped dirs stay
mkdir -p "$T/root/old/root/etc" "$T/root/mine"; echo x > "$T/root/old/solnix-stamp"; echo keep > "$T/root/mine/f"
run ""; rc=$?
[ $rc = 0 ] && [ ! -e "$T/root/old" ] && [ -f "$T/root/mine/f" ] && grep -q "removed the leftover root of zone old" "$T/out" \
  && ok "a leftover stamped root (zone not in this BE) is removed; an unstamped dir is kept" || fail "leftover (rc $rc): $(tr '\n' '|' < $T/out)"
# the zone gateway + uplink forwarding (FIX: a missing uplink must degrade, not send the service to maintenance).
# Extra stubs: svcs/ipfstat/ipf satisfy the gateway preconditions; ifconfig records "router" calls and FAILS for a NIC
# named "absent0" (SIOCGLIFFLAGS: no such interface), as illumos does for an uplink the host does not have.
cat > "$P/svcs" <<'S'
#!/bin/sh
echo online
S
cat > "$P/ipfstat" <<'S'
#!/bin/sh
echo "0 pass out on zgw0 ..."
S
cat > "$P/ipf" <<'S'
#!/bin/sh
exit 0
S
cat > "$P/ifconfig" <<'S'
#!/bin/sh
echo "ifconfig $*" >> "$ZS/../log"
for a in "$@"; do
  [ "$a" = absent0 ] && { echo "ifconfig: setifflags: SIOCGLIFFLAGS: absent0: no such interface" >&2; exit 1; }
done
exit 0
S
chmod +x "$P/svcs" "$P/ipfstat" "$P/ipf" "$P/ifconfig"
run_gw() { printf '%s' "$1" > "$T/spec"; : > "$T/log"; ZS=$Z ZONES_PATH=$P ZONES_ROOT=$T/root $K "$F/modules/config/zones.sh" "$T/spec" start zgw0 10.231.0.1/24 "$2" > "$T/out" 2>&1; }
mkcfg a /nix/store/env-a2
run_gw "a $T/a.cfg /nix/store/env-a2 true
" "present0,absent0"; rc=$?
[ $rc = 0 ] && grep -q "ifconfig zgw0 router" "$T/log" && grep -q "ifconfig present0 router" "$T/log" \
  && grep -q "uplink absent0 absent: skipping forwarding" "$T/out" && ! grep -q "ifconfig absent0 router" "$T/log" \
  && ok "a missing uplink is skipped (no maintenance); present uplink + gateway get forwarding" \
  || fail "uplink degrade (rc $rc): $(tr '\n' '|' < $T/out) :: log $(tr '\n' '|' < $T/log)"
# NEG: the gateway VNIC itself cannot be made a router (we plumbed it, so this is a real failure) -> rc 95, maintenance.
cat > "$P/ifconfig" <<'S'
#!/bin/sh
echo "ifconfig $*" >> "$ZS/../log"
for a in "$@"; do [ "$a" = router ] && { echo "ifconfig: router fails" >&2; exit 1; }; done
exit 0
S
chmod +x "$P/ifconfig"
run_gw "a $T/a.cfg /nix/store/env-a2 true
" "present0"; rc=$?
[ $rc = 95 ] && grep -q "FATAL: forwarding on zgw0" "$T/out" \
  && ok "NEG: forwarding on the gateway VNIC fails -> rc 95 (maintenance), as before" \
  || fail "NEG gateway forwarding (rc $rc): $(tr '\n' '|' < $T/out)"
# the uplink sysevent handler (zones-uplink-sysevent.sh): a configured uplink that appears refreshes site/solnix-zones;
# any other datalink event, or no uplinks, is a no-op. Stub svcadm records a refresh; the handler gets <uplink,...> <link>.
cat > "$P/svcadm" <<'S'
#!/bin/sh
echo "svcadm $*" >> "$ZS/../log"
exit 0
S
chmod +x "$P/svcadm"
hrun() { : > "$T/log"; ZS=$Z ZUS_PATH=$P $K "$F/modules/config/zones-uplink-sysevent.sh" "$1" "$2" > "$T/out" 2>&1; }
hrun "iwx0,usbecm3" usbecm3
grep -q "svcadm refresh svc:/site/solnix-zones:default" "$T/log" && ok "uplink handler: a configured uplink appearing refreshes solnix-zones" || fail "uplink handler match: $(tr '\n' '|' < $T/log) :: $(tr '\n' '|' < $T/out)"
hrun "iwx0,usbecm3" net0
! grep -q svcadm "$T/log" && ok "uplink handler: a non-uplink datalink event is a no-op" || fail "uplink handler non-uplink: $(tr '\n' '|' < $T/log)"
hrun "usbecm3" usbecm30
! grep -q svcadm "$T/log" && ok "uplink handler: an exact match only (usbecm3 != usbecm30)" || fail "uplink handler prefix: $(tr '\n' '|' < $T/log)"
hrun "-" usbecm3
! grep -q svcadm "$T/log" && ok "uplink handler: no uplinks (no NATed zone) is a no-op" || fail "uplink handler no-uplinks: $(tr '\n' '|' < $T/log)"
exit $bad

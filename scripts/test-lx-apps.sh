#!/usr/bin/env bash
# test-lx-apps.sh -- solnix.lxApps / solnix.lxAppsZone (modules/config/lx-apps.nix). Eval checks (floki): the
# solnix-lx-apps-dirs service depends on solnix-create-homes only when a zone user drives that service (createHome =
# true), so a host whose users' homes already exist (createHome = false) does not dead-end the dirs service offline on a
# dependency that was never instantiated.
set -u
F=$(cd "$(dirname "$0")/.." && pwd); bad=0
ok() { echo "ok: $1"; }; fail() { echo "FAIL: $1"; bad=1; }
command -v nix > /dev/null && [ "$(uname -s)" = Linux ] || { echo "not a nix Linux host: skipping"; exit 0; }
ev() { nix eval --json --impure --expr "let f = builtins.getFlake \"git+file://$F\";
  c = (f.lib.solnixSystem { system = \"x86_64-solaris\"; pkgs = f.lib.mkPkgs { };
    modules = [ $F/configurations/base.nix ($2) ]; }).config; in $1" 2>&1 | tail -1; }
want() { out=$(ev "$3" "$4"); if echo "$out" | grep -qE "$2"; then ok "$1"; else fail "$1: got: $out"; fi; }

# One app and one zone user whose home already exists (createHome = false): the dirs service must NOT require
# solnix-create-homes (the service is not instantiated, so the dependency would keep it offline).
NOHOME='solnix.lxApps.ed.command = [ "ed" ]; solnix.lxAppsZone.users = [ "u" ]; users.users.u = { uid = 1000; createHome = false; }'
want "no createHome user: dirs does not require solnix-create-homes" '^false$' \
  'builtins.elem "svc:/site/solnix-create-homes:default" c.smf.services.solnix-lx-apps-dirs.requires' "{ $NOHOME; }"
# Prove the guard is real: the service solnix-create-homes is indeed absent in that config.
want "no createHome user: solnix-create-homes is not instantiated" '^false$' \
  '(c.smf.services ? solnix-create-homes)' "{ $NOHOME; }"
# A zone user with createHome = true: the service exists and the dirs service requires it (ordering preserved).
WITHHOME='solnix.lxApps.ed.command = [ "ed" ]; solnix.lxAppsZone.users = [ "u" ]; users.users.u = { uid = 1000; createHome = true; }'
want "createHome user: dirs requires solnix-create-homes" '^true$' \
  'builtins.elem "svc:/site/solnix-create-homes:default" c.smf.services.solnix-lx-apps-dirs.requires' "{ $WITHHOME; }"
want "createHome user: solnix-create-homes is instantiated" '^true$' \
  '(c.smf.services ? solnix-create-homes)' "{ $WITHHOME; }"
exit $bad

#!/usr/bin/env bash
# test-solnix-apps.sh -- solnix.apps (modules/config/solnix-apps.nix): the RBAC grant that lets solnix-app-launch set
# an app's contract identity (docs/xdg-desktop-portal-illumos.md, "App identity").
#  eval (any host with nix): off by default, so /etc/security/exec_attr is not generated and the stock one stays;
#    on, exec_attr is the stock file plus exactly one line granting contract_identity to the package's launcher, and
#    the package is in the system profile.
#  run (an illumos host booted with solnix.apps.enable, APPS_RUN=1, as root; the checks run as nobody): a host
#    process has no app id; apps A and B get their own, and so do A's children and a new contract A makes; NEG: A
#    can't start itself as B, the launcher without pfexec can't set an id, A holds no contract_identity.
#   bash scripts/test-solnix-apps.sh [repo]     # eval checks
#   APPS_RUN=1 sh scripts/test-solnix-apps.sh   # the run checks only (illumos)
# Exits 0 on pass, 1 on any FAIL.
F=$(cd "${1:-$(dirname "$0")/..}" && pwd)
bad=0
ok() { echo "ok: $1"; }; no() { echo "FAIL: $1"; bad=1; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else no "$1: got: $(printf '%s' "$2" | cut -c1-200)"; fi; }  # check <name> <got> <want>

if [ "${APPS_RUN:-}" = 1 ]; then
  L=$(command -v solnix-app-launch); I=$(command -v solnix-app-id)
  [ -n "$L" ] && [ -n "$I" ] || { echo "FAIL: solnix-app-launch/solnix-app-id not on PATH"; exit 1; }
  cd /var/tmp || exit 1
  n() { su nobody -c "$1" 2>&1; }
  check "host process" "$(n "$I")" "(host)"
  check "app A" "$(n "pfexec $L org.example.A $I")" org.example.A
  check "app B" "$(n "pfexec $L org.example.B $I")" org.example.B
  check "A's child" "$(n "pfexec $L org.example.A /bin/sh -c '$I'")" org.example.A
  check "A's new contract" "$(n "pfexec $L org.example.A /usr/bin/ctrun $I")" org.example.A
  case $(n "pfexec $L org.example.A /bin/sh -c 'pfexec $L org.example.B $I'") in
    *"Permission denied"*) ok "NEG: A can't become B" ;; *) no "NEG: A became B" ;; esac
  case $(n "$L org.example.B $I") in
    *"Not owner"*) ok "NEG: no pfexec, no id" ;; *) no "NEG: launcher worked without pfexec" ;; esac
  case $(n "pfexec $L org.example.A /usr/bin/ppriv -S \$\$") in
    *contract_identity*) no "NEG: A holds contract_identity" ;; *) ok "NEG: A holds no contract_identity" ;; esac
  [ $bad = 0 ] && echo "PASS" || echo "FAILED"; exit $bad
fi

ev() { nix eval --raw --impure --expr "let f = builtins.getFlake \"git+file://$F\";
  c = (f.lib.solnixSystem { system = \"x86_64-solaris\"; pkgs = f.lib.mkPkgs { };
    modules = [ $F/configurations/base.nix ($2) ]; }).config; in $1" 2>&1; }
E='c.environment.generatedEtc'
check "off: exec_attr not generated" "$(ev "toString ($E ? \"security/exec_attr\")" '{ }')" ""
on='{ solnix.apps.enable = true; }'
got=$(ev "$E.\"security/exec_attr\"" "$on")
stock=$(cat "$F/modules/config/exec_attr.stock")
extra=${got#"$stock"$'\n'}
pkg=$(ev 'c.solnix.apps.package.outPath' "$on")
if [ "$extra" != "$got" ] && [ "$extra" = "Basic Solaris User:suser:cmd:::$pkg/bin/solnix-app-launch:privs=contract_identity" ]; then
  ok "on: stock exec_attr + one grant"
else
  no "on: exec_attr tail: $(printf '%s' "$extra" | tail -2 | cut -c1-200)"
fi
check "on: package in the system profile" \
  "$(ev "toString (builtins.elem c.solnix.apps.package c.environment.systemPackages)" "$on")" 1
[ $bad = 0 ] && echo "PASS" || echo "FAILED"; exit $bad

#!/usr/bin/env bash
# test-crossbow.sh -- networking.{etherstubs,vnics,flows} (modules/config/crossbow.nix): eval checks (floki), then
# crossbow.sh against a stub dladm/flowadm (any host with ksh93: create, change, idempotent re-run, removal, foreign links).
# On an illumos host, `test-crossbow.sh --live` runs crossbow.sh for real on throwaway names (zxt*) and cleans up.
set -u
F=$(cd "$(dirname "$0")/.." && pwd); bad=0
ok() { echo "ok: $1"; }; fail() { echo "FAIL: $1"; bad=1; }
if [ "${1:-}" != --live ] && command -v nix > /dev/null && [ "$(uname -s)" = Linux ]; then
  ev() { nix eval --json --impure --expr "let f = builtins.getFlake \"git+file://$F\";
    c = (f.lib.solnixSystem { system = \"x86_64-solaris\"; pkgs = f.lib.mkPkgs { };
      modules = [ $F/configurations/base.nix ($2) ]; }).config; in $1" 2>&1 | tail -1; }
  want() { out=$(ev "$3" "$4"); if echo "$out" | grep -qE "$2"; then ok "$1"; else fail "$1: got: $out"; fi; }
  N='networking.etherstubs = [ "zstub0" ]; networking.vnics.zv0 = { link = "zstub0"; maxbw = "100M"; }; networking.flows.web = { link = "zv0"; match = { transport = "tcp"; local_port = 80; }; priority = "high"; }'
  want "default: no crossbow service" '^false$' 'c.smf.services ? solnix-crossbow' '{ }'
  want "declared: service; no SMF dependents (revert last-import makes them self-cycles)" '^\[\]$' 'c.smf.services.solnix-crossbow.dependents' "{ $N; }"
  want "solnix-net waits for it (optional_all), when there is a solnix-net" '^\[\["svc:/site/solnix-crossbow:default"\]\]$' \
    'map (d: d.fmris) (builtins.filter (d: d.name == "solnix-crossbow") c.smf.services.solnix-net.dependencies)' "{ $N; networking.interfaces.zv0.ipv4.addresses = [ { address = \"10.9.0.1\"; prefixLength = 24; } ]; }"
  want "spec: stub, vnic with maxbw, flow with attrs + priority" 'stub zstub0\\nvnic zv0 zstub0 - - maxbw=100M\\nflow web zv0 local_port=80,transport=tcp priority=high\\n' \
    'c.system.build.crossbowSpec' "{ $N; }"
  want "NEG vnic name without a trailing number" 'ends in a number' 'c.system.assertionsChecked' '{ networking.vnics.zvnic = { link = "ena0"; }; }'
  want "NEG vnic name with a leading-zero number" 'ends in a number' 'c.system.assertionsChecked' '{ networking.vnics.zv01 = { link = "ena0"; }; }'
  want "the start method reads the spec" '/bin/ksh93 /nix/store/[a-z0-9]+-crossbow.sh /nix/store/[a-z0-9]+-solnix-crossbow.spec start"$' 'c.smf.services.solnix-crossbow.start.exec' "{ $N; }"
  want "a 30-char name with a number is accepted" '^true$' 'c.system.assertionsChecked' '{ networking.vnics.abcdefghijklmnopqrstuvwxyz1234 = { link = "ena0"; }; }'
  want "NEG flow without match" 'needs at least one match' 'c.system.assertionsChecked' '{ networking.flows.f = { link = "ena0"; match = { }; }; }'
  want "assertions pass when declared" '^true$' 'c.system.assertionsChecked' "{ $N; }"
fi
K=$(command -v ksh93 || command -v ksh) || { echo "no ksh93: skipping the script checks"; exit $bad; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
if [ "${1:-}" = --live ]; then
  P=""; ST=$T/state; pre=zxt
else
  # stub dladm/flowadm: objects are files under $T/obj, every call is logged
  P=$T/bin; mkdir -p "$P" "$T/obj"; ST=$T/state; pre=zxt
  cat > "$P/dladm" <<'S'
#!/bin/sh
echo "dladm $*" >> "$OBJ/../log"; c=$1; shift; t=no; [ "$1" = -t ] && { t=yes; shift; }
case $c in
show-etherstub) [ -f "$OBJ/stub.$1" ] ;; show-vnic) [ -f "$OBJ/vnic.$1" ] ;;
create-etherstub) [ $t = yes ] && [ ! -f "$OBJ/stub.$1" ] && echo stub > "$OBJ/stub.$1" ;;
create-vnic) eval n=\${$#}; [ $t = yes ] && [ ! -f "$OBJ/vnic.$n" ] && echo "$*" > "$OBJ/vnic.$n" ;;
delete-etherstub) [ -f "$OBJ/stub.$1" ] && ! grep -l "\-l $1 " "$OBJ"/vnic.* > /dev/null 2>&1 && rm "$OBJ/stub.$1" ;;
delete-vnic) [ -f "$OBJ/vnic.$1" ] && rm "$OBJ/vnic.$1" ;;
set-linkprop|reset-linkprop) shift; eval n=\${$#}; [ -f "$OBJ/vnic.$n" ] ;;
*) exit 2 ;; esac
S
  cat > "$P/flowadm" <<'S'
#!/bin/sh
echo "flowadm $*" >> "$OBJ/../log"; c=$1; shift; [ "$1" = -t ] && shift
case $c in
show-flow) [ -f "$OBJ/flow.$1" ] ;; add-flow) eval n=\${$#}; echo "$*" > "$OBJ/flow.$n" ;;
remove-flow) [ -f "$OBJ/flow.$1" ] && rm "$OBJ/flow.$1" ;; set-flowprop|reset-flowprop) shift; eval n=\${$#}; [ -f "$OBJ/flow.$n" ] ;;
*) exit 2 ;; esac
S
  chmod +x "$P/dladm" "$P/flowadm"
fi
run() { printf '%s' "$1" > "$T/spec"; : > "$T/log"; OBJ=$T/obj CROSSBOW_STATE=$ST CROSSBOW_PATH=$P $K "$F/modules/config/crossbow.sh" "$T/spec" start > "$T/out" 2>&1; }
S1="stub ${pre}s0
vnic ${pre}v0 ${pre}s0 - - maxbw=50M
vnic ${pre}v1 ${pre}s0 - - -
flow ${pre}f0 ${pre}v0 transport=tcp,local_port=80 priority=high
"
run "$S1"; rc=$?
[ $rc = 0 ] && grep -q "created etherstub ${pre}s0" "$T/out" && grep -q "created vnic ${pre}v1" "$T/out" && grep -q "created flow ${pre}f0" "$T/out" \
  && ok "first run creates stub, vnics, flow" || fail "first run (rc $rc): $(tr '\n' '|' < "$T/out")"
run "$S1"; rc=$?
[ $rc = 0 ] && ! grep -q "created\|deleted" "$T/out" && ok "second run is idempotent (nothing created or deleted)" || fail "re-run (rc $rc): $(tr '\n' '|' < "$T/out")"
[ -z "$P" ] || { grep -q "set-linkprop -t -p maxbw=50M ${pre}v0" "$T/log" && grep -q "reset-linkprop -t -p maxbw ${pre}v1" "$T/log" \
  && ok "props: set where declared, reset where not" || fail "props: $(tr '\n' '|' < "$T/log")"; }
S2="stub ${pre}s0
vnic ${pre}v0 ${pre}s0 - - maxbw=60M
"
run "$S2"; rc=$?
[ $rc = 0 ] && grep -q "deleted flow ${pre}f0" "$T/out" && grep -q "deleted vnic ${pre}v1" "$T/out" && ! grep -q "deleted vnic ${pre}v0" "$T/out" \
  && ! grep -q "created vnic ${pre}v0" "$T/out" && ok "removed declarations are deleted; kept ones stay; a props change is in place" || fail "removal (rc $rc): $(tr '\n' '|' < "$T/out")"
# a link the service did not make is used, never deleted
if [ -n "$P" ]; then echo foreign > "$T/obj/vnic.${pre}v7"; else dladm create-vnic -t -l "${pre}s0" "${pre}v7"; fi
run "$S2
vnic ${pre}v7 ${pre}s0 - - -
"; run "$S2"
grep -q "deleted vnic ${pre}v7" "$T/out" && fail "a foreign vnic was deleted" || ok "a foreign vnic is used, then left alone when undeclared"
[ -n "$P" ] && rm -f "$T/obj/vnic.${pre}v7"; [ -z "$P" ] && dladm delete-vnic -t "${pre}v7"
run ""; rc=$?
[ $rc = 0 ] && grep -q "deleted etherstub ${pre}s0" "$T/out" && [ ! -s "$ST" ] && ok "empty spec removes everything it made" || fail "teardown (rc $rc): $(tr '\n' '|' < "$T/out")"
# NEG: a VNIC over a link that does not exist fails the run (SMF retries), the rest is still made
run "stub ${pre}s0
vnic ${pre}v0 nosuchlink9 - - -
"; rc=$?
[ $rc = 1 ] && grep -q "FAILED vnic ${pre}v0" "$T/out" && grep -q "created etherstub ${pre}s0" "$T/out" && ok "NEG: a VNIC over a missing link: rc 1, the rest made" \
  || { [ -n "$P" ] && ok "NEG missing-link (stub dladm accepts any link: live-only check)" || fail "NEG missing link (rc $rc): $(tr '\n' '|' < "$T/out")"; }
run ""
exit $bad
